/// The tunnel domain's CLI contract (ADR-0014, tickets #654/#655/#657): the
/// driven-CLI seam the tunnel domain and the client-half install flow
/// (#657's `tailscale_setup.dart`) share — a `*_contract.dart` file, the
/// two-halves guard's shared-contract rule.
///
/// The types are the seam material — the type plus its meaning, not the
/// shell-out that produces it (the same convention as
/// `docker_repository_contract.dart`'s run/spawn seam): the one CLI
/// invocation's result ([CliRun]), the live CLI child ([CliProcess]) and its
/// spawner ([CliSpawner], with the host default [hostCliSpawn]), and the CLI
/// failure ([CliError]) that crosses the HTTP wire into the client half.
/// The detection, the serve controller, the daemon control, and the elevation
/// fulfillment all drive the same seam.
library;

import 'dart:io';

/// One driven CLI invocation's result: the exit code plus the captured
/// output.
class CliRun {
  const CliRun({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  /// The child's exit code.
  final int exitCode;

  /// The child's captured stdout.
  final String stdout;

  /// The child's captured stderr.
  final String stderr;

  /// Whether the child exited 0.
  bool get success => exitCode == 0;

  /// The first non-blank output line (stderr first, then stdout), `''`
  /// when both are empty: the line to show the user.
  String get firstOutputLine {
    for (final line in [...stderr.split('\n'), ...stdout.split('\n')]) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }
}

/// Driving the CLI failed: the invocation timed out (the child was killed),
/// or the binary could not be run at all.
class CliError implements Exception {
  const CliError(this.message);

  /// The human-readable explanation, shown as-is.
  final String message;

  @override
  String toString() => 'CliError: $message';
}

/// A live CLI child. `Process` from `dart:io` is adapted to this (the
/// repo's process-seam pattern).
abstract class CliProcess {
  /// The child's pid.
  int get pid;

  /// Completes with the exit code when the child exits.
  Future<int> get exitCode;

  /// The child's stdout bytes.
  Stream<List<int>> get stdout;

  /// The child's stderr bytes.
  Stream<List<int>> get stderr;

  /// Terminates the child; true when the signal was delivered.
  bool kill();
}

/// Spawns the CLI child with the given argv.
typedef CliSpawner = Future<CliProcess> Function(List<String> argv);

/// Adapts a `dart:io` [Process] to [CliProcess].
class _CliProcessAdapter implements CliProcess {
  _CliProcessAdapter(this._process);

  final Process _process;

  @override
  int get pid => _process.pid;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  bool kill() => _process.kill();
}

/// Spawns the CLI child on the host with `Process.start`. The contract's
/// default fulfillment of [CliSpawner] — the same seam the domain's
/// detectors, the serve controller, the daemon control, and the install flow
/// (#657) default to.
///
/// The child's **stdin is closed** right after the spawn: `Process.start`
/// otherwise inherits the parent's stdin (a terminal, when the app runs
/// from one), and a CLI that reads stdin blocks forever — `tailscale serve`
/// hangs on the inherited terminal stdin (measured: the command exits only
/// when stdin is `/dev/null`). The driven commands never read stdin, so
/// closing it is safe for every consumer of this seam.
Future<CliProcess> hostCliSpawn(List<String> argv) async {
  final process = await Process.start(argv.first, argv.sublist(1));
  // Close the child's stdin: an inherited terminal stdin makes stdin-reading
  // CLIs (tailscale serve, up) hang — the driven commands never read it.
  await process.stdin.close();
  return _CliProcessAdapter(process);
}
