import 'dart:convert';
import 'dart:io';

import '../../../core/host/host_binary_resolver.dart';
import '../../../core/host/host_platform_adapter.dart';

/// The result of one short opencode CLI invocation (the session export and
/// import of the orb stop/wake sequence, issue #97).
class OpencodeCliResult {
  const OpencodeCliResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

/// Runs one opencode CLI argv and waits for it to exit (the session export
/// and import, issue #97). [env] overlays the child's environment (the
/// export's `OPENCODE_PASSWORD`); the child's base environment is the
/// bridge's own — the runner merges it, because on Linux passing an
/// `environment:` to [Process.run] replaces the whole environment.
typedef OpencodeCliRunner = Future<OpencodeCliResult> Function(
  List<String> argv, {
  Map<String, String>? env,
});

/// Resolves the opencode CLI on this host's PATH, or `null` when it is not
/// found. The lookup names its binary on the one host-binary resolver
/// (spec #698 candidate 3, ticket #703): [resolveHostBinary] owns the
/// exec-bit PATH rule and the host-platform adapter's `findOnPath` branch
/// (issue #537's contract — the per-OS PATH shape — `:`-joined POSIX vs
/// `;`-joined Windows, the `.exe` suffix, the exec-bit rule lives in the
/// adapter alone; the domain depends on the contract, never on inline
/// `Platform` checks). [path] (with the optional [windows] flag) keeps the
/// resolver's direct scan the per-OS-internal tests pin. Mirrors
/// `findHostDocker` / `findHostGit` / `findHostGh`.
Future<String?> findHostOpencode({
  String? path,
  bool? windows,
  HostPlatformAdapter? adapter,
}) => resolveHostBinary(
  'opencode',
  path: path,
  windows: windows,
  adapter: adapter,
);

/// The host opencode CLI's [OpencodeCliRunner] seam: the same host
/// invocation the default `OrbService` uses (issue #97), like
/// `hostGitRunner` is for git.
OpencodeCliRunner hostOpencodeRunner(String binary) =>
    (argv, {env}) => _hostOpencodeRun(binary, argv, env: env);

Future<OpencodeCliResult> _hostOpencodeRun(
  String binary,
  List<String> argv, {
  Map<String, String>? env,
}) async {
  // `Process.run`'s `environment:` REPLACES the child's environment on
  // Linux: merge the overlay over the bridge's own environment, and pass
  // `null` (inherit) when there is no overlay.
  final environment = env == null ? null : {...Platform.environment, ...env};
  final result = await Process.run(
    binary,
    argv,
    environment: environment,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return OpencodeCliResult(
    exitCode: result.exitCode,
    stdout: result.stdout as String,
    stderr: result.stderr as String,
  );
}
