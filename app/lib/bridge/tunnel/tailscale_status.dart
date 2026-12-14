/// Tailscale state detection through the injectable process seam
/// (ADR-0014, ticket #654): the bridge detects the Tailscale lifecycle
/// state and reports it through the existing tunnel endpoints.
///
/// The detection rides the existing process-spawn seam (the same
/// `ProcessSpawner`/`TunnelProcess` types the cloudflared supervisor uses),
/// driving the tailscale CLI (`tailscale status --json` or equivalent) to
/// determine: installed (binary present), daemon running, connected,
/// MagicDNS name, tailnet IP.
///
/// No direct `Process.start` in the domain logic — the spawner is injected,
/// so the detection is fakeable in tests exactly like the cloudflared
/// supervisor tests.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../tunnel/model/tunnel_report.dart';
import 'tunnel_cli.dart';

/// The detected Tailscale state: the lifecycle position plus the node's
/// identity facts (MagicDNS name, tailnet IP) when connected.
class TailscaleState {
  const TailscaleState({
    required this.status,
    this.magicDnsName,
    this.tailnetIp,
  });

  /// The lifecycle state.
  final TunnelStatus status;

  /// The node's MagicDNS name (`<host>.<tailnet>.ts.net`), `null` unless
  /// [status] is [TunnelStatus.connected].
  final String? magicDnsName;

  /// The node's tailnet IP (the `100.x.y.z` address), `null` unless
  /// [status] is [TunnelStatus.connected].
  final String? tailnetIp;

  /// The report shape the bridge's tunnel endpoints answer. The serve
  /// fields (ADR-0014, #655) are applied by the caller that holds the serve
  /// state (the tunnel HTTP layer's report composition); the defaults are
  /// the not-fronted state.
  TunnelReport toReport({
    TunnelServeState serve = TunnelServeState.inactive,
    String? serveUrl,
    String? serveGuidance,
  }) => TunnelReport(
    status: status,
    magicDnsName: magicDnsName,
    tailnetIp: tailnetIp,
    serve: serve,
    serveUrl: serveUrl,
    serveGuidance: serveGuidance,
  );
}

/// Detects the Tailscale lifecycle state by driving the tailscale CLI
/// through the injectable spawner seam (ADR-0014, #654).
class TailscaleStatusDetector {
  TailscaleStatusDetector({
    this.spawner = hostCliSpawn,
    this.timeout = const Duration(seconds: 5),
  });

  /// Spawns the CLI child (tests inject a fake).
  final CliSpawner spawner;

  /// How long one invocation may run.
  final Duration timeout;

  /// Detects the current Tailscale state by running `tailscale status
  /// --json` (or equivalent) and parsing its output.
  ///
  /// The four lifecycle states are:
  /// - **not installed**: the binary is not on the PATH, or the CLI reports
  ///   an error that indicates no installation.
  /// - **installed but not running**: the binary exists, but the daemon
  ///   (`tailscaled`) does not run (the CLI cannot reach it).
  /// - **running but not connected**: the daemon runs, but the node is not
  ///   connected to the tailnet (no login, or disconnected).
  /// - **connected**: the node is connected; the report carries the node's
  ///   MagicDNS name and tailnet IP (the raw material for the serve URL).
  Future<TailscaleState> detect() async {
    // Try to run `tailscale status --json`.
    CliRun run;
    try {
      run = await _run(['tailscale', 'status', '--json']);
    } catch (_) {
      // The binary is not on the PATH or cannot be spawned: not installed.
      return const TailscaleState(status: TunnelStatus.notInstalled);
    }

    // A non-zero exit or malformed output means the daemon is not running
    // or the node is not connected.
    if (!run.success) {
      // When the CLI itself runs but exits non-zero, the binary exists but
      // the daemon is either down or unreachable. The exact distinction
      // between "installed-not-running" and "running-not-connected" comes
      // from the error message:
      // - "cannot connect to tailscaled" → installed-not-running
      // - "not logged in" or "Tailscale is stopped" → running-not-connected
      // For simplicity, a non-zero exit with any output suggests the binary
      // exists; the absence of output (or a spawn failure) is not-installed.
      final hasOutput = run.firstOutputLine.isNotEmpty;
      if (!hasOutput) {
        return const TailscaleState(status: TunnelStatus.notInstalled);
      }
      // The CLI ran and reported an error: the binary exists, but the
      // daemon is not reachable or the node is not connected. Without a
      // successful `status --json`, we cannot tell which; report the state
      // as "installed-not-running" (the conservative answer — the user must
      // check Tailscale's own status).
      return const TailscaleState(status: TunnelStatus.installedNotRunning);
    }

    // Parse the JSON output.
    final Map<String, Object?> decoded;
    try {
      final value = jsonDecode(run.stdout);
      if (value is! Map<String, Object?>) {
        return const TailscaleState(status: TunnelStatus.notInstalled);
      }
      decoded = value;
    } catch (_) {
      // Malformed JSON: treat as not-installed (a conservative fallback).
      return const TailscaleState(status: TunnelStatus.notInstalled);
    }

    // The `Self` block carries the local node's identity when connected.
    // A missing `Self` (or an empty one) means the node is not connected.
    final self = decoded['Self'];
    if (self is! Map<String, Object?> || self.isEmpty) {
      return const TailscaleState(status: TunnelStatus.runningNotConnected);
    }

    // Extract the MagicDNS name and tailnet IP.
    final dnsName = self['DNSName'];
    final addresses = self['Addresses'];
    if (dnsName is! String || dnsName.isEmpty) {
      // No MagicDNS name: the node is running but not fully connected
      // (or MagicDNS is disabled — an edge case; report as not-connected).
      return const TailscaleState(status: TunnelStatus.runningNotConnected);
    }
    if (addresses is! List || addresses.isEmpty) {
      return const TailscaleState(status: TunnelStatus.runningNotConnected);
    }

    // The first address is the tailnet IP (the `100.x.y.z` v4 address).
    final tailnetIp = addresses.first;
    if (tailnetIp is! String || tailnetIp.isEmpty) {
      return const TailscaleState(status: TunnelStatus.runningNotConnected);
    }

    return TailscaleState(
      status: TunnelStatus.connected,
      magicDnsName: dnsName,
      tailnetIp: tailnetIp,
    );
  }

  /// Runs the CLI with [argv] and returns its captured output and exit code.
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
      throw const CloudflaredCliError('the tailscale command timed out');
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
