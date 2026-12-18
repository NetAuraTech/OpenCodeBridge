/// The CLI run-to-completion module's shared contract (ADR-0014, tickets
/// #699/#700): the completion half of the tunnel domain's CLI seam — the
/// runner's interface ([CliRunContract]) plus its narrow factory
/// ([cliRunRunner]), extracted as a `*_contract.dart` file so the client-half
/// install flow (#657) can drive the completion half without crossing the
/// two-halves boundary (ADR-0010's shared-contract rule).
///
/// Pure types only (#737): the behavior — join, timeout, kill — lives in the
/// runner module (`cli_run_runner.dart`), which this file's factory
/// constructs. The bridge half's consumers drive the runner class directly;
/// the client half goes through [cliRunRunner], the same types-plus-host-
/// default pattern as `tunnel_cli_contract.dart`'s [CliSpawner] and
/// [hostCliSpawn].
///
/// No new seam: the contract sits on the existing `CliSpawner` seam
/// (`tunnel_cli_contract.dart`) and is tested through the fake-process seam
/// (the `FakeCliProcess` pattern of the tunnel tests). The host default
/// spawner ([hostCliSpawn], which closes stdin per #693) is preserved
/// untouched.
library;

import 'cli_run_runner.dart';
import 'tunnel_cli_contract.dart';

/// The run-to-completion interface: runs a CLI invocation over the
/// [CliSpawner] seam to completion — joins the child's output streams,
/// enforces the timeout, and produces the [CliRun].
///
/// The fulfilled-by side is the runner module (`cli_run_runner.dart`); the
/// client half reaches the behavior through [cliRunRunner] below.
abstract interface class CliRunContract {
  /// Runs the CLI with [argv] to completion and returns its captured output
  /// and exit code as a [CliRun].
  ///
  /// Throws [CliError] when the invocation times out (the child is killed
  /// first, unless the runner was built with `killOnTimeout: false`). A spawn
  /// failure (the binary vanished) propagates from the spawner — the caller's
  /// conservative answer (the detection reads "not installed", the serve
  /// probe reads "not configured").
  Future<CliRun> run(List<String> argv);

  /// Runs the CLI with [argv] to completion while streaming the output
  /// through [onStdout] and [onStderr] as it arrives, and returns its
  /// captured output and exit code as a [CliRun].
  ///
  /// The mid-run-capture variant used by the install-flow login (#686): the
  /// callbacks observe the output as it streams in, so the first `https://`
  /// URL can be opened the moment it appears on either stream.
  Future<CliRun> runStreaming(
    List<String> argv, {
    void Function(String chunk)? onStdout,
    void Function(String chunk)? onStderr,
  });
}

/// The narrow factory: builds the run-to-completion runner over [spawner]
/// with the given [timeout], killing (or not, [killOnTimeout]) the child on
/// timeout — the client-reachable construction path for the client-half
/// install flow (#657), mirroring `tunnel_cli_contract.dart`'s types-plus-
/// host-default pattern.
///
/// The bridge half's consumers (the status detector, the daemon control, the
/// serve controller, the elevation fulfillment — the last with a custom
/// timeout message) construct the runner class directly: same-domain imports
/// are always legal.
CliRunContract cliRunRunner({
  required CliSpawner spawner,
  required Duration timeout,
  required bool killOnTimeout,
}) => CliRunRunner(
  spawner: spawner,
  timeout: timeout,
  killOnTimeout: killOnTimeout,
);
