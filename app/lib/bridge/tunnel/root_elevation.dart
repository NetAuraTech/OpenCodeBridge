/// The on-demand root-elevation seam (ADR-0014, ticket #655): the reusable
/// "ask for root, with explicit consent" mechanism the tailscale-serve
/// configuration drives and the install flow (#657) reuses.
///
/// The model (ADR-0014, *On-demand root elevation*): serve configuration
/// changes and daemon control need root on Linux (`tailscaled` is a root
/// system service; the probe measured the "Access denied: serve config
/// denied" path). The app **never holds root silently and never requires it
/// up front** — elevation happens at the action that needs it, behind an
/// explicit user consent. This seam is that mechanism: the action that needs
/// root names what it is for and the command to run elevated; the fulfilled
/// seam obtains the consent and runs it.
///
/// The platform mechanism is injectable: the default fulfillment is
/// [PkexecRootElevator] (Linux — `pkexec`'s polkit dialog **is** the
/// explicit consent: the user authenticates, the app never sees or holds
/// the root credential, and a `sudo` is never run silently). macOS/Windows
/// fulfill it with their own platform mechanism where one is needed; the
/// seam stays platform-abstract — the domain depends on the [RootElevator]
/// contract, never on a platform binary.
library;

import 'dart:async';
import 'dart:io';

import 'tunnel_cli.dart';

/// Why root is needed and what to run elevated: one elevation request, the
/// unit the fulfilled seam acts on.
class RootElevationRequest {
  const RootElevationRequest({required this.reason, required this.argv});

  /// The human-readable reason the action needs root (shown to the user, or
  /// carried to the platform mechanism's dialog): e.g.
  /// `configure tailscale serve for the bridge (port 48201)`.
  final String reason;

  /// The command to run elevated, **without** the elevation wrapper (the
  /// fulfillment prepends its own: `pkexec` on Linux). E.g.
  /// `['tailscale', 'serve', '--https=443', '--yes', '48201']`.
  final List<String> argv;
}

/// How an elevation request settled.
enum RootElevationOutcome {
  /// The user gave explicit consent and the command ran under it — [run]
  /// carries the command's own exit code and output (the consent was given;
  /// the command may still have failed on its own merits).
  granted,

  /// The user withheld the consent (the platform dialog was dismissed or the
  /// authentication failed).
  denied,

  /// The platform mechanism is not available on this host (no `pkexec` on a
  /// non-Linux host, the elevation helper missing): the action falls back to
  /// its guidance path.
  unavailable,
}

/// The result of one elevation request: the [outcome], plus the elevated
/// command's [run] when consent was granted (the caller parses the run's own
/// outcome — the elevation only mediates the consent, it does not interpret
/// the command).
class RootElevationResult {
  const RootElevationResult({required this.outcome, this.run});

  /// How the request settled.
  final RootElevationOutcome outcome;

  /// The elevated command's run — present exactly when [outcome] is
  /// [RootElevationOutcome.granted].
  final CliRun? run;
}

/// The root-elevation contract: request root for [request] with explicit
/// consent. The domain depends on this interface; the composition root
/// fulfils it with the platform mechanism ([PkexecRootElevator] on Linux,
/// the platform mechanism on macOS/Windows), and the tests inject a fake.
///
/// An interface (not a function typedef) so a class fulfills it with
/// [RootElevator.request] — the install flow (#657) receives the same
/// instance the serve controller drives.
abstract interface class RootElevator {
  /// Requests root for [request] with explicit consent: the fulfilled
  /// mechanism obtains the user's consent (the platform dialog) and runs
  /// [RootElevationRequest.argv] elevated under it.
  Future<RootElevationResult> request(RootElevationRequest request);
}

/// The Linux fulfillment of [RootElevator]: runs the command under `pkexec`,
/// whose polkit dialog **is** the explicit consent (ADR-0014: the app never
/// holds root silently — `pkexec` authenticates the user, runs the command
/// as root, and returns; the app never sees the credential and never runs a
/// silent `sudo`).
///
/// The exit-code mapping is pkexec's own contract: `126` — the user dismissed
/// the authentication dialog; `127` — the authentication failed. Both are
/// [RootElevationOutcome.denied] (the consent was withheld). Any other exit
/// ran the command under the granted consent: [RootElevationOutcome.granted]
/// with the command's own [CliRun] attached. A spawn failure (no `pkexec` on
/// this host) is [RootElevationOutcome.unavailable].
class PkexecRootElevator implements RootElevator {
  PkexecRootElevator({
    this.spawner = hostCliSpawn,
    this.timeout = const Duration(minutes: 2),
  });

  /// Spawns the CLI child (tests inject a fake — the same seam as the
  /// detection and the serve configuration).
  final CliSpawner spawner;

  /// How long one elevated run may take: generous, because the polkit dialog
  /// waits for the user (the default is two minutes; the tests shorten it).
  final Duration timeout;

  /// Runs [request]'s command under `pkexec` and maps the exit codes to the
  /// [RootElevationOutcome] vocabulary (the [RootElevator] fulfillment —
  /// the seam calls it as a function).
  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    CliRun run;
    try {
      run = await _run(['pkexec', ...request.argv]);
    } catch (_) {
      // The spawn failed (no pkexec on this host) or the run timed out (the
      // user never answered the dialog): the mechanism is unavailable here —
      // the caller falls back to its guidance path.
      return const RootElevationResult(
        outcome: RootElevationOutcome.unavailable,
      );
    }
    // pkexec's own contract: 126 = the authentication dialog was dismissed,
    // 127 = the authentication failed — the consent was withheld.
    if (run.exitCode == 126 || run.exitCode == 127) {
      return const RootElevationResult(outcome: RootElevationOutcome.denied);
    }
    // Any other exit ran the command under the granted consent; the run
    // carries the command's own outcome for the caller to parse.
    return RootElevationResult(outcome: RootElevationOutcome.granted, run: run);
  }

  Future<CliRun> _run(List<String> argv) async {
    final child = await spawner(argv);
    final stdout = child.stdout
        .transform(const SystemEncoding().decoder)
        .join();
    final stderr = child.stderr
        .transform(const SystemEncoding().decoder)
        .join();
    int code;
    try {
      code = await child.exitCode.timeout(timeout);
    } on TimeoutException {
      child.kill();
      throw const CloudflaredCliError('the elevation request timed out');
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
