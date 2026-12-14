/// The `tailscaled` daemon control through the injectable process seam
/// (ADR-0014, ticket #656): the app **pilots** the Tailscale lifecycle on
/// user request — it drives, but does not own the process (the lifecycle-
/// piloting model amending ADR-0013's supervision model).
///
/// **Stop stops only the tailscale daemon — never the bridge** (the stop
/// semantics ADR-0014 records): the bridge and the app keep running, local
/// mode is unaffected, and the tailnet goes down with the daemon (remote
/// access stops; everything local does not). Stopping may require elevation
/// — a conscious, documented action, not a silent failure and not a
/// prompt-free default: the control goes through the same on-demand root
/// elevation seam (#655's [RootElevator]) the serve configuration drives,
/// the consent behind an explicit platform dialog, never a silent `sudo`.
library;

import 'dart:async';
import 'dart:io';

import 'root_elevation.dart';
import 'tunnel_cli.dart';

/// A failure of a daemon control action (the CLI failed on its own merits,
/// or timed out): the endpoint answers 500 with the message, never a raw
/// CLI error.
class TailscaleDaemonError implements Exception {
  const TailscaleDaemonError(this.message);

  /// The human-readable explanation, shown as-is.
  final String message;

  @override
  String toString() => 'TailscaleDaemonError: $message';
}

/// Starts and stops the `tailscaled` daemon on user request, through the
/// injectable process seam (ADR-0014, ticket #656). The daemon is a piloted
/// system service, never an app-owned child: the app drives the CLI
/// (`tailscale up` / `tailscale down`), and the daemon's own lifecycle
/// belongs to the system.
///
/// The daemon control needs root on Linux (`tailscaled` is a root system
/// service), so both actions route through the on-demand elevation seam:
/// when the plain run fails, the elevation is offered with explicit consent
/// ([RootElevator]) — the same mechanism the serve controller uses (#655),
/// the one the install flow (#657) reuses.
class TailscaleDaemonController {
  TailscaleDaemonController({
    this.spawner = hostCliSpawn,
    this.elevator,
    this.timeout = const Duration(seconds: 30),
  });

  /// Spawns the CLI child (tests inject a fake — the same seam as the
  /// detection and the serve configuration).
  final CliSpawner spawner;

  /// The on-demand root-elevation seam (ADR-0014: elevation at the action
  /// that needs it, behind explicit consent). `null` (the default) skips the
  /// elevation offer — a denied action surfaces its error as-is.
  final RootElevator? elevator;

  /// How long one CLI invocation may run. Generous for `up`: the first
  /// `tailscale up` waits for the browser SSO login (the install flow,
  /// #657, drives that itself — but a user-requested start here must not
  /// time out on the login either).
  final Duration timeout;

  /// The daemon start (`tailscale up`): the app pilots the daemon's
  /// lifecycle on user request (ADR-0014) — the CLI may open the browser SSO
  /// login when the node is not signed in. The on-demand elevation is offered
  /// when the plain run fails (the daemon is a root system service on Linux),
  /// behind the explicit consent the #655 seam mediates.
  Future<void> start() =>
      _run(['tailscale', 'up'], reason: 'start the tailscale daemon');

  /// Stops the tailscale daemon (`tailscale down`): the tailnet goes down
  /// with the daemon — the bridge and the app keep running, local mode is
  /// unaffected (the stop semantics ADR-0014 records). The elevation offer
  /// is the start's: stopping may need root, and the consent is explicit.
  Future<void> stop() =>
      _run(['tailscale', 'down'], reason: 'stop the tailscale daemon');

  /// Runs the daemon-control action [argv] (the plain run), offering the
  /// on-demand elevation when the plain run fails (the daemon control needs
  /// root on Linux). Throws [TailscaleDaemonError] when the action failed
  /// without the consent being granted.
  Future<void> _run(List<String> argv, {required String reason}) async {
    CliRun run;
    try {
      run = await _exec(argv);
    } catch (error) {
      throw TailscaleDaemonError(
        error is CloudflaredCliError
            ? error.message
            : 'the tailscale command failed',
      );
    }
    if (run.success) return;
    // The plain run failed: the action needs root on Linux (or the CLI
    // failed on its own merits). Offer the on-demand elevation — explicit
    // consent, never a silent privilege escalation (ADR-0014).
    final elevated = await _elevate(argv, reason);
    if (elevated == null) {
      throw TailscaleDaemonError(
        run.firstOutputLine.isNotEmpty
            ? run.firstOutputLine
            : 'the tailscale daemon control failed',
      );
    }
    if (!elevated.success) {
      throw TailscaleDaemonError(
        elevated.firstOutputLine.isNotEmpty
            ? elevated.firstOutputLine
            : 'the elevated tailscale daemon control failed',
      );
    }
  }

  /// Offers the on-demand elevation for [argv] (the #655 seam: the
  /// fulfilled mechanism obtains the consent, the app never holds root
  /// silently). Returns the elevated command's run when the consent was
  /// granted, `null` otherwise (no seam, the consent was withheld, or the
  /// mechanism is unavailable).
  Future<CliRun?> _elevate(List<String> argv, String reason) async {
    final elevator = this.elevator;
    if (elevator == null) return null;
    final result = await elevator.request(
      RootElevationRequest(reason: reason, argv: argv),
    );
    if (result.outcome != RootElevationOutcome.granted) return null;
    return result.run;
  }

  /// Runs the CLI with [argv] and returns its captured output and exit code.
  Future<CliRun> _exec(List<String> argv) async {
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
      throw const CloudflaredCliError('the tailscale command timed out');
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
