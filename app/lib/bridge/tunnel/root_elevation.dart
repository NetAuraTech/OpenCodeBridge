/// The on-demand root-elevation fulfillment (ADR-0014, ticket #655): the
/// Linux `pkexec` mechanism — the reusable "ask for root, with explicit
/// consent" mechanism the tailscale-serve configuration (#655) and the
/// install flow (#657) reuse.
///
/// The contract types ([RootElevator], [RootElevationRequest],
/// [RootElevationResult], [RootElevationOutcome]) live in
/// `root_elevation_contract.dart`; they are imported here **and** re-exported
/// (the repo's convention — `docker_repository.dart` re-exports its
/// contract): every existing consumer keeps importing this file unchanged,
/// while the client half imports the contract file only, never this
/// fulfillment (the two-halves guard's shared-contract rule).
///
/// The model (ADR-0014, *On-demand root elevation*): serve configuration
/// changes and daemon control need root on Linux (`tailscaled` is a root
/// system service; the probe measured the "Access denied: serve config
/// denied" path). The app **never holds root silently and never requires it
/// up front** — elevation happens at the action that needs it, behind an
/// explicit user consent. This file is that mechanism: the action that needs
/// root names what it is for and the command to run elevated; the fulfilled
/// seam obtains the consent and runs it.
///
/// The platform mechanism is injectable: the default fulfillment is
/// [PkexecRootElevator] (Linux — `pkexec`'s polkit dialog **is** the
/// explicit consent: the user authenticates, the app never sees or holds
/// the root credential, and a `sudo` is never run silently). macOS/Windows
/// fulfill it with their own platform mechanism where one is needed; the
/// seam stays platform-abstract — consumers depend on the [RootElevator]
/// contract, never on a platform binary.
library;

import 'dart:async';
import 'dart:io';

import 'root_elevation_contract.dart';
import 'tunnel_cli_contract.dart';

export 'root_elevation_contract.dart';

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
  /// waits for the user (the default is two minutes; the tests shorten it). A
  /// request may override it per action ([RootElevationRequest.timeout] — the
  /// install action #681 sets a longer one: a repo add + download can exceed
  /// the default on a slow link).
  final Duration timeout;

  /// Runs [request]'s command under `pkexec` and maps the exit codes to the
  /// [RootElevationOutcome] vocabulary (the [RootElevator] fulfillment —
  /// the seam calls it as a function).
  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    CliRun run;
    try {
      run = await _run(['pkexec', ...request.argv], request.timeout ?? timeout);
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

  Future<CliRun> _run(List<String> argv, Duration timeout) async {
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
      throw const CliError('the elevation request timed out');
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
