/// The `tailscale serve` configuration through the injectable process seam
/// (ADR-0014, ticket #655): once tailscaled is detected and connected, the
/// bridge configures `tailscale serve` to front the loopback bridge port,
/// and the tunnel report shows the resulting serve state.
///
/// The serve config is **tailnet state that outlives the app** — it lives in
/// the `tailscaled` daemon, like the tailnet membership itself: quitting the
/// app does not touch it, and a quit-then-relaunch returns to a configured
/// tailnet. The controller therefore never caches a serve config of its own;
/// it drives the CLI through the same injectable process seam as the
/// detection (#654's `CliSpawner`/`CliRun` pattern) and re-probes the state
/// (`tailscale serve status`) when the report asks.
///
/// The Linux operator gating (the probe's measured "Access denied: serve
/// config denied" path): the serve config changes need root unless the user
/// holds the operator role. On denial the controller offers the **on-demand
/// root elevation** ([RootElevator] — explicit consent, never a silent
/// privilege escalation; the reusable seam the install flow #657 reuses),
/// and when the elevation is not granted it records the one-time-fix
/// guidance (`sudo tailscale set --operator=$USER`) instead of failing
/// cryptically. The denial is the controller's only in-memory memory: it is
/// session knowledge (the serve config itself is tailnet state), and it
/// clears on the next applied configure or reset.
library;

import 'dart:io';

import '../../tunnel/model/tunnel_report.dart';
import 'cli_run_runner.dart';
import 'operator_denial_contract.dart';
import 'root_elevation.dart';
import 'tunnel_cli_contract.dart';

export 'operator_denial_contract.dart';

/// The serve view of one report read: the state plus the URL (when active)
/// or the guidance (when denied).
class TunnelServeView {
  const TunnelServeView(
    this.state, {
    this.serveUrl,
    this.guidance,
    this.diagnosticCategory,
    this.diagnosticGuidance,
  });

  /// The serve state.
  final TunnelServeState state;

  /// The tailnet HTTPS URL (`https://<magicDnsName>`), when [state] is
  /// [TunnelServeState.active].
  final String? serveUrl;

  /// The one-time-fix guidance, when [state] is [TunnelServeState.denied].
  final String? guidance;

  /// The stable category of a failing serve probe (#777), `null` when the
  /// probe succeeded.
  final TunnelDiagnosticCategory? diagnosticCategory;

  /// The bounded, sanitized guidance for [diagnosticCategory] (#777).
  final String? diagnosticGuidance;
}

/// A failure of a serve configuration action that is not the operator
/// denial (the CLI failed on its own merits, or timed out): the endpoint
/// answers 500 with the stable diagnostic category and its fixed guidance
/// (#777), never a raw CLI error — credentials and tokens are never returned.
class TailscaleServeError implements Exception {
  const TailscaleServeError(this.message, {this.category});

  /// The bounded, sanitized guidance for [category] (#777).
  final String message;

  /// The stable category of the failure (#777).
  final TunnelDiagnosticCategory? category;

  @override
  String toString() => 'TailscaleServeError: $message';
}

/// Configures and resets the `tailscale serve` front for the bridge's
/// loopback port, through the injectable process seam (ADR-0014, #655).
class TailscaleServeController {
  TailscaleServeController({
    this.spawner = hostCliSpawn,
    this.elevator,
    this.bridgePort = 48201,
    this.timeout = const Duration(seconds: 10),
  });

  /// Spawns the CLI child (tests inject a fake — the same seam as the
  /// detection).
  final CliSpawner spawner;

  /// The run-to-completion module (ADR-0014, #699): the completion half over
  /// the same [spawner] seam — join stdout/stderr, timeout, kill — producing
  /// the [CliRun] the controller parses.
  late final CliRunRunner _runner = CliRunRunner(
    spawner: spawner,
    timeout: timeout,
  );

  /// The on-demand root-elevation seam (ADR-0014: elevation at the action
  /// that needs it, behind explicit consent). `null` (the default) skips the
  /// elevation offer — a denied configuration goes straight to the guidance.
  /// The install flow (#657) reuses the same seam.
  final RootElevator? elevator;

  /// The bridge's loopback port the serve edge fronts (the `127.0.0.1` bind
  /// ADR-0001 preserves; the serve positional argument).
  final int bridgePort;

  /// How long one CLI invocation may run.
  final Duration timeout;

  /// The denied-configure guidance of the most recent attempt, `null` when
  /// the last attempt was applied (or none ran): the report shows it as
  /// [TunnelServeState.denied] until the next applied configure or reset.
  /// Session knowledge — the serve config itself is tailnet state, probed
  /// through [view], never remembered here.
  String? _deniedGuidance;

  /// The serve view for one report read: the probe decides active/inactive
  /// (the config is tailnet state — re-probed, never remembered); the
  /// denial memory shows only while no serve config exists (an actually
  /// configured serve outranks a stale denial).
  ///
  /// [magicDnsName] is the connected node's MagicDNS name (the trailing-dot
  /// form the CLI emits); the active URL is it over https, the dot trimmed.
  Future<TunnelServeView> view({String? magicDnsName}) async {
    final (configured, failure) = await _probe();
    if (configured) {
      _deniedGuidance = null;
      return TunnelServeView(
        TunnelServeState.active,
        serveUrl: _serveUrl(magicDnsName),
      );
    }
    final denied = _deniedGuidance;
    if (denied != null) {
      return TunnelServeView(TunnelServeState.denied, guidance: denied);
    }
    return TunnelServeView(
      TunnelServeState.inactive,
      diagnosticCategory: failure,
      diagnosticGuidance: failure?.guidance,
    );
  }

  /// Configures the serve edge: `tailscale serve --bg --https=443 --yes
  /// 48201` (the bridge port is the [bridgePort] field) — the probe's exact
  /// command shape (the flags select the edge port and scheme, the
  /// positional argument is the loopback target; a bare `tailscale serve
  /// PORT` is rejected by the CLI).
  ///
  /// The `--bg` flag is **required**: without it `tailscale serve` runs as
  /// a **foreground process** that never exits ("Press Ctrl+C to exit" —
  /// measured on 1.106.6), so the exitCode future never completes and the
  /// run times out. With `--bg` the serve starts in the background and the
  /// command exits 0 immediately (measured: "Serve started and running in
  /// the background").
  ///
  /// On the operator denial the on-demand elevation is offered first
  /// (explicit consent — [RootElevator]); when it is not granted the denial
  /// guidance is recorded and [TunnelServeState.denied] is returned — the
  /// report then says exactly what to run. A failure that is not the denial
  /// throws [TailscaleServeError].
  Future<TunnelServeState> configure() async {
    final outcome = await _runServeConfig([
      'tailscale',
      'serve',
      '--bg',
      '--https=443',
      '--yes',
      '$bridgePort',
    ], reason: 'configure tailscale serve for the bridge (port $bridgePort)');
    return outcome == _ServeConfigOutcome.applied
        ? TunnelServeState.active
        : TunnelServeState.denied;
  }

  /// Clears the serve config: `tailscale serve reset` (the CLI's reset form
  /// — the full clear; the app owns the serve config, nothing else writes
  /// it). The report returns to "no serve" ([TunnelServeState.inactive]).
  /// The denial handling is the configure's: the elevation offer first, the
  /// guidance when it is not granted.
  Future<TunnelServeState> reset() async {
    final outcome = await _runServeConfig([
      'tailscale',
      'serve',
      'reset',
    ], reason: 'reset the tailscale serve config');
    return outcome == _ServeConfigOutcome.applied
        ? TunnelServeState.inactive
        : TunnelServeState.denied;
  }

  /// The applied/denied outcome of one serve-config run (configure or
  /// reset): the denial detection first (the CLI exits non-zero on the
  /// denial — the shape match, not the exit code, is the signal), then the
  /// on-demand elevation offer, then the guidance memory.
  Future<_ServeConfigOutcome> _runServeConfig(
    List<String> argv, {
    required String reason,
  }) async {
    final CliRun run;
    try {
      run = await _run(argv);
    } on ProcessException {
      throw TailscaleServeError(
        TunnelDiagnosticCategory.cliMissing.guidance,
        category: TunnelDiagnosticCategory.cliMissing,
      );
    } on CliError {
      throw TailscaleServeError(
        TunnelDiagnosticCategory.timedOut.guidance,
        category: TunnelDiagnosticCategory.timedOut,
      );
    }
    if (isOperatorDeniedRun(run)) {
      final elevated = await _elevate(argv, reason);
      if (elevated != null) {
        // The elevated command ran under the granted consent: parse its own
        // outcome (a re-denial falls back to the guidance; a plain failure
        // is the error the user gets — the consent was given).
        if (isOperatorDeniedRun(elevated)) {
          _deniedGuidance = kServeOperatorGuidance;
          return _ServeConfigOutcome.denied;
        }
        if (!elevated.success) {
          throw TailscaleServeError(
            TunnelDiagnosticCategory.nonzeroExit.guidance,
            category: TunnelDiagnosticCategory.nonzeroExit,
          );
        }
        _deniedGuidance = null;
        return _ServeConfigOutcome.applied;
      }
      // No elevation (no seam, or the consent was withheld / unavailable):
      // record the guidance and answer denied — the report says exactly
      // what to run, instead of the raw CLI error.
      _deniedGuidance = kServeOperatorGuidance;
      return _ServeConfigOutcome.denied;
    }
    if (!run.success) {
      throw TailscaleServeError(
        TunnelDiagnosticCategory.nonzeroExit.guidance,
        category: TunnelDiagnosticCategory.nonzeroExit,
      );
    }
    _deniedGuidance = null;
    return _ServeConfigOutcome.applied;
  }

  /// Offers the on-demand elevation for [argv] (ADR-0014: elevation at the
  /// action that needs it, behind explicit consent — the fulfilled seam
  /// obtains it, the app never holds root silently). Returns the elevated
  /// command's run when the consent was granted, `null` otherwise (no seam,
  /// the consent was withheld, or the mechanism is unavailable).
  Future<CliRun?> _elevate(List<String> argv, String reason) async {
    final elevator = this.elevator;
    if (elevator == null) return null;
    final result = await elevator.request(
      RootElevationRequest(reason: reason, argv: argv),
    );
    if (result.outcome != RootElevationOutcome.granted) return null;
    return result.run;
  }

  /// Whether a serve config exists right now: `tailscale serve status` —
  /// "No serve config" (the probe's measured empty shape) or a failed probe
  /// is "not configured"; anything else the CLI reports is a configured
  /// serve. The probe is best-effort: a spawn failure (the binary vanished)
  /// reads as not configured, the conservative answer — carrying the stable
  /// failure category (#777) instead of any raw CLI output.
  Future<(bool, TunnelDiagnosticCategory?)> _probe() async {
    CliRun run;
    try {
      run = await _run(['tailscale', 'serve', 'status']);
    } on ProcessException {
      return (false, TunnelDiagnosticCategory.cliMissing);
    } on CliError {
      return (false, TunnelDiagnosticCategory.timedOut);
    } catch (_) {
      return (false, TunnelDiagnosticCategory.cliMissing);
    }
    if (!run.success) return (false, TunnelDiagnosticCategory.nonzeroExit);
    final text = '${run.stdout}\n${run.stderr}'.toLowerCase();
    return (!text.contains('no serve config'), null);
  }

  /// The tailnet HTTPS URL of the serve edge: the MagicDNS name over https
  /// (the probe verified the vhost-routed edge serves TLS with a Let's
  /// Encrypt cert for the name — the URL is the MagicDNS name, the trailing
  /// DNS-root dot trimmed).
  String? _serveUrl(String? magicDnsName) {
    if (magicDnsName == null || magicDnsName.isEmpty) return null;
    final name = magicDnsName.endsWith('.')
        ? magicDnsName.substring(0, magicDnsName.length - 1)
        : magicDnsName;
    return 'https://$name';
  }

  /// Runs the CLI with [argv] through the run-to-completion module (#699):
  /// the module owns the completion half (join stdout/stderr, timeout, kill)
  /// and returns its captured output and exit code.
  Future<CliRun> _run(List<String> argv) => _runner.run(argv);
}

/// The applied/denied outcome of one serve-config run (see
/// [_runServeConfig]).
enum _ServeConfigOutcome { applied, denied }
