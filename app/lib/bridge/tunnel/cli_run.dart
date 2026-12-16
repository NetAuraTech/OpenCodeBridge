/// The CLI run-to-completion module (ADR-0014, ticket #699): the completion
/// half of the tunnel domain's CLI seam.
///
/// The `CliSpawner` seam (`tunnel_cli_contract.dart`) owns only the spawn
/// half — obtaining a live child. This module owns the completion half: join
/// the child's stdout/stderr, enforce the timeout, kill the child on
/// timeout, and produce the [CliRun] the callers parse. The six hand-written
/// spawn→join→timeout-kill→`CliRun` copies (the serve controller, the daemon
/// control, the status detector, the elevation fulfillment, the client
/// install flow, and the install-flow login) collapse onto this one module,
/// so the timeout rule and the recent bug classes (#693 stdin close, #695
/// serve needs `--bg`) gain locality.
///
/// No new seam: the module sits on the existing `CliSpawner` seam and is
/// tested through the fake-process seam (the `FakeCliProcess` pattern of the
/// tunnel tests). The host default spawner ([hostCliSpawn], which closes
/// stdin per #693) is preserved untouched.
library;

import 'dart:async';
import 'dart:io';

import 'tunnel_cli_contract.dart';

/// Runs a CLI invocation to completion over the [CliSpawner] seam: spawns
/// through [spawner], joins the child's output streams, enforces the
/// timeout, and produces the [CliRun].
///
/// The spawner is injected (tests inject a fake — the same seam as every
/// tunnel CLI consumer). The [timeout] bounds how long one invocation may
/// run; on timeout the child is killed and a [CliError] is thrown (the
/// caller's conservative answer — the detection reads "not installed", the
/// serve probe reads "not configured").
class CliRunRunner {
  /// Creates a runner over [spawner] with the given [timeout].
  CliRunRunner({
    required this.spawner,
    this.timeout = const Duration(seconds: 10),
  });

  /// Spawns the CLI child (tests inject a fake — the same seam as every
  /// tunnel CLI consumer).
  final CliSpawner spawner;

  /// How long one invocation may run. On timeout the child is killed and a
  /// [CliError] is thrown.
  final Duration timeout;

  /// Runs the CLI with [argv] to completion and returns its captured output
  /// and exit code as a [CliRun].
  ///
  /// Throws [CliError] when the invocation times out (the child is killed
  /// first). A spawn failure (the binary vanished) propagates from the
  /// spawner — the caller's conservative answer (the detection reads "not
  /// installed", the serve probe reads "not configured").
  Future<CliRun> run(List<String> argv) async {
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
      throw const CliError('the tailscale command timed out');
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
