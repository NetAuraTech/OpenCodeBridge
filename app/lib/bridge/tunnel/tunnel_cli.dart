/// The tunnel CLI implementation (issue #37, ADR-0003): driving the
/// app-managed cloudflared binary.
///
/// The contract types ([CliRun], [CliProcess], [CliSpawner],
/// [CloudflaredCliError], [hostCliSpawn]) live in `tunnel_cli_contract.dart`
/// — re-exported here, the repo's convention (`docker_repository.dart`
/// re-exports its contract): every existing consumer keeps importing this
/// file unchanged.
library;

import 'dart:async';
import 'dart:io';

import 'cloudflared_binary.dart';
import 'tunnel_cli_contract.dart';

export 'tunnel_cli_contract.dart';

/// Drives the app-managed cloudflared binary as a CLI (issue #37,
/// ADR-0003): `tunnel login` opens the default browser on Cloudflare's
/// OAuth consent page, and `tunnel create` creates the tunnel and writes
/// `~/.cloudflared/<uuid>.json` — both by cloudflared itself, into the
/// user's own home directory. The app only spawns the process and reads
/// its exit status: it never sees a Cloudflare token.
class TunnelCli {
  TunnelCli({
    required this.binary,
    this.spawner = hostCliSpawn,
    this.timeout = const Duration(minutes: 5),
  });

  /// The app-managed binary the CLI runs (the same file the tunnel child
  /// runs).
  final CloudflaredBinary binary;

  /// Spawns the CLI child (tests inject a fake).
  final CliSpawner spawner;

  /// How long one invocation may run (the login waits for the user's
  /// browser consent).
  final Duration timeout;

  /// Runs `cloudflared tunnel login`: cloudflared opens the browser on
  /// Cloudflare's consent page, waits for the callback, and stores the
  /// session in the user's own `~/.cloudflared/`.
  Future<CliRun> login() => _run(['tunnel', 'login']);

  /// Runs `cloudflared tunnel create <name>`: creates the tunnel in the
  /// account (the [login] session is required) and writes
  /// `~/.cloudflared/<uuid>.json`.
  Future<CliRun> createTunnel(String name) => _run(['tunnel', 'create', name]);

  Future<CliRun> _run(List<String> args) async {
    File binaryFile;
    try {
      binaryFile = await binary.ensure();
    } on CloudflaredBinaryError catch (e) {
      throw CloudflaredCliError(e.message);
    }
    final child = await spawner([binaryFile.path, ...args]);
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
      throw const CloudflaredCliError(
        'the cloudflared command timed out: complete the Cloudflare flow '
        'in the browser, then try again',
      );
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
