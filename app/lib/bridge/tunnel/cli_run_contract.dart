/// The CLI run-to-completion module's shared contract (ADR-0014, tickets
/// #699/#700): the completion half of the tunnel domain's CLI seam — the
/// runner class plus its configuration, extracted as a `*_contract.dart`
/// file so the client-half install flow (#657) can drive the completion half
/// without crossing the two-halves boundary (ADR-0010's shared-contract
/// rule).
///
/// The `CliSpawner` seam (`tunnel_cli_contract.dart`) owns only the spawn
/// half — obtaining a live child. This module owns the completion half: join
/// the child's stdout/stderr, enforce the timeout, kill the child on
/// timeout (optional), and produce the [CliRun] the callers parse. The six
/// hand-written spawn→join→timeout-kill→`CliRun` copies (the serve
/// controller, the daemon control, the status detector, the elevation
/// fulfillment, the client install flow, and the install-flow login) collapse
/// onto this one module, so the timeout rule and the recent bug classes (#693
/// stdin close, #695 serve needs `--bg`) gain locality.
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
///
/// The [killOnTimeout] parameter controls whether the child is killed on
/// timeout (default: true). When false, a hung child survives (the install-
/// flow login path: `tailscale up` blocks until the user signs in — killing
/// it would cancel the sign-in mid-flight). The [timeoutMessage] customizes
/// the error message thrown on timeout (default: "the tailscale command
/// timed out"; the elevation path sets "the elevation request timed out").
class CliRunRunner {
  /// Creates a runner over [spawner] with the given [timeout].
  CliRunRunner({
    required this.spawner,
    this.timeout = const Duration(seconds: 10),
    this.killOnTimeout = true,
    this.timeoutMessage = 'the tailscale command timed out',
  });

  /// Spawns the CLI child (tests inject a fake — the same seam as every
  /// tunnel CLI consumer).
  final CliSpawner spawner;

  /// How long one invocation may run. On timeout the child is killed and a
  /// [CliError] is thrown.
  final Duration timeout;

  /// Whether to kill the child on timeout. When false, a hung child survives
  /// (the install-flow login path: `tailscale up` blocks until the user
  /// signs in — killing it would cancel the sign-in mid-flight).
  final bool killOnTimeout;

  /// The error message thrown on timeout. Customize per call site (the
  /// elevation path uses "the elevation request timed out"; the default is
  /// the tailscale command's generic message).
  final String timeoutMessage;

  /// Runs the CLI with [argv] to completion and returns its captured output
  /// and exit code as a [CliRun].
  ///
  /// Throws [CliError] when the invocation times out (the child is killed
  /// first, unless [killOnTimeout] is false). A spawn failure (the binary
  /// vanished) propagates from the spawner — the caller's conservative answer
  /// (the detection reads "not installed", the serve probe reads "not
  /// configured").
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
      if (killOnTimeout) child.kill();
      throw CliError(timeoutMessage);
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }

  /// Runs the CLI with [argv] to completion while streaming the output
  /// through [onStdout] and [onStderr] as it arrives, and returns its
  /// captured output and exit code as a [CliRun].
  ///
  /// This is the mid-run-capture variant used by the install-flow login
  /// (#686): `tailscale up` **blocks until the user signs in**, so the login
  /// URL must be captured **mid-run** — the callbacks observe the output as
  /// it streams in, and the first `https://` URL can be opened through the
  /// app's browser-opener seam the moment it appears on either stream.
  ///
  /// Throws [CliError] when the invocation times out (the child is killed
  /// first, unless [killOnTimeout] is false — the login path disables the
  /// kill: a hung login child survives until the user completes the browser
  /// sign-in). A spawn failure propagates from the spawner.
  Future<CliRun> runStreaming(
    List<String> argv, {
    void Function(String chunk)? onStdout,
    void Function(String chunk)? onStderr,
  }) async {
    final child = await spawner(argv);
    final stdoutBuffer = StringBuffer();
    final stderrBuffer = StringBuffer();
    final stdoutDone = child.stdout
        .transform(const SystemEncoding().decoder)
        .listen((chunk) {
          stdoutBuffer.write(chunk);
          onStdout?.call(chunk);
        }, onError: (_) {})
        .asFuture<void>();
    final stderrDone = child.stderr
        .transform(const SystemEncoding().decoder)
        .listen((chunk) {
          stderrBuffer.write(chunk);
          onStderr?.call(chunk);
        }, onError: (_) {})
        .asFuture<void>();
    int code;
    try {
      code = await child.exitCode.timeout(timeout);
    } on TimeoutException {
      if (killOnTimeout) child.kill();
      throw CliError(timeoutMessage);
    }
    await stdoutDone;
    await stderrDone;
    return CliRun(
      exitCode: code,
      stdout: stdoutBuffer.toString(),
      stderr: stderrBuffer.toString(),
    );
  }
}
