/// Tailscale state detection through the injectable process seam
/// (ADR-0014, ticket #654): the bridge detects the Tailscale lifecycle
/// state and reports it through the existing tunnel endpoints.
///
/// The detection rides the existing process-spawn seam (the same
/// `CliSpawner`/`CliProcess` types the tailscale controller family uses),
/// driving the tailscale CLI (`tailscale status --json`), to determine:
/// installed (binary present), daemon running, connected, MagicDNS name,
/// tailnet IP.
///
/// No direct `Process.start` in the domain logic — the spawner is injected,
/// so the detection is fakeable in tests through the contract's seam.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../tunnel/model/tunnel_report.dart';
import 'tunnel_cli_contract.dart';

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
  ///   (`tailscaled`) does not run (the CLI cannot reach it, or reports the
  ///   backend `Stopped`).
  /// - **running but not connected**: the daemon runs, but the node is not
  ///   connected to the tailnet (no login, or disconnected) — the measured
  ///   backend states `NeedsLogin` / `NoState` / `InUseOtherUser`.
  /// - **connected**: the backend `Running` — the node is connected; the
  ///   report carries the node's MagicDNS name and tailnet IP (the raw
  ///   material for the serve URL).
  ///
  /// The lifecycle signal is the top-level `BackendState`, **not** the
  /// presence of the `Self` block: the measured CLI (1.106.6) keeps `Self`
  /// fully populated (DNS name, IPs) even while logged out — only
  /// `BackendState` flips (`Running` vs `Stopped`/`NeedsLogin`).
  Future<TailscaleState> detect() async {
    // Try to run `tailscale status --json`.
    CliRun run;
    try {
      run = await _run(['tailscale', 'status', '--json']);
    } catch (_) {
      // The binary is not on the PATH or cannot be spawned: not installed.
      return const TailscaleState(status: TunnelStatus.notInstalled);
    }

    // A non-zero exit means the daemon is not running or unreachable.
    if (!run.success) {
      final hasOutput = run.firstOutputLine.isNotEmpty;
      if (!hasOutput) {
        return const TailscaleState(status: TunnelStatus.notInstalled);
      }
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

    // The backend state is the lifecycle signal. `Stopped` is the daemon
    // running but tailscaled not up (the conservative installed-not-running
    // answer); `NeedsLogin` / `NoState` / `InUseOtherUser` are the daemon
    // up but the node not connected (login required).
    final backendState = decoded['BackendState'];
    if (backendState == 'Stopped') {
      return const TailscaleState(status: TunnelStatus.installedNotRunning);
    }
    if (backendState != 'Running') {
      return const TailscaleState(status: TunnelStatus.runningNotConnected);
    }

    // The `Self` block carries the local node's identity when connected.
    final self = decoded['Self'];
    if (self is! Map<String, Object?> || self.isEmpty) {
      return const TailscaleState(status: TunnelStatus.runningNotConnected);
    }

    // Extract the MagicDNS name and tailnet IP. The CLI's key is
    // `TailscaleIPs` (measured on 1.106.6 — there is no `Addresses` key).
    final dnsName = self['DNSName'];
    final addresses = self['TailscaleIPs'];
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
      throw const CliError('the tailscale command timed out');
    }
    return CliRun(exitCode: code, stdout: await stdout, stderr: await stderr);
  }
}
