/// The tailnet lifecycle state the bridge's tunnel endpoints report
/// (ADR-0014, ticket #654): where remote access stands along the full
/// Tailscale lifecycle.
enum TunnelStatus {
  /// Tailscale is not installed on this host.
  notInstalled,

  /// Tailscale is installed, but the `tailscaled` daemon does not run.
  installedNotRunning,

  /// The `tailscaled` daemon runs, but this node is not connected to the
  /// tailnet (no login, or disconnected).
  runningNotConnected,

  /// The node is connected to the tailnet: the report carries the node's
  /// MagicDNS name and tailnet IP — the raw material for the serve URL.
  connected,

  /// This host does not run a tunnel (the bridge has no tunnel support).
  notConfigured,
}

extension TunnelStatusJson on TunnelStatus {
  String toWire() => switch (this) {
    TunnelStatus.notInstalled => 'not_installed',
    TunnelStatus.installedNotRunning => 'installed_not_running',
    TunnelStatus.runningNotConnected => 'running_not_connected',
    TunnelStatus.connected => 'connected',
    TunnelStatus.notConfigured => 'not_configured',
  };

  static TunnelStatus fromWire(Object? value) => switch (value) {
    'not_installed' => TunnelStatus.notInstalled,
    'installed_not_running' => TunnelStatus.installedNotRunning,
    'running_not_connected' => TunnelStatus.runningNotConnected,
    'connected' => TunnelStatus.connected,
    'not_configured' => TunnelStatus.notConfigured,
    _ => TunnelStatus.notInstalled,
  };
}

/// The guided-setup step ids, in the order the guided setup shows them
/// (one-time manual setup, issue #22).
///
/// **Cloudflared-era vocabulary, dead since the Tailscale pivot
/// (ADR-0014, ticket #654):** the report no longer carries missing steps;
/// the ids survive only because the precondition checker
/// (`tunnel_preconditions.dart`) still names them. The whole class dies with
/// the cloudflared path in the cleanup ticket #659.
class TunnelSetupStep {
  const TunnelSetupStep._();

  /// The tunnel has not been created yet (no `~/.cloudflared/<uuid>.json`).
  static const String credentials = 'credentials';

  /// The app-owned config `~/.config/opencodebridge/cloudflared.yml` is
  /// missing or invalid.
  static const String config = 'config';

  /// The DNS route of the ingress hostname has not been created.
  static const String dnsRoute = 'dns_route';

  /// The Cloudflare Access application for the hostname has not been
  /// created (or is not enforcing).
  static const String access = 'access';

  /// The app-managed cloudflared binary is unavailable (download failed).
  static const String binary = 'binary';

  /// Every step, in display order.
  static const List<String> all = [
    credentials,
    config,
    dnsRoute,
    access,
    binary,
  ];
}

/// The payload of the bridge's tunnel endpoints (`GET /api/tunnel`, and the
/// `POST /api/tunnel/check` / `POST /api/tunnel/start` responses): the
/// tailnet lifecycle state, and — when connected — the node's MagicDNS name
/// and tailnet IP (the raw material for the serve URL, ADR-0014 / #654).
class TunnelReport {
  const TunnelReport({required this.status, this.magicDnsName, this.tailnetIp});

  /// The tailnet lifecycle state.
  final TunnelStatus status;

  /// The node's MagicDNS name (`<host>.<tailnet>.ts.net`), `null` unless
  /// [status] is [TunnelStatus.connected].
  final String? magicDnsName;

  /// The node's tailnet IP (the `100.x.y.z` address), `null` unless
  /// [status] is [TunnelStatus.connected].
  final String? tailnetIp;

  Map<String, Object?> toJson() => {
    'status': status.toWire(),
    'magic_dns_name': magicDnsName,
    'tailnet_ip': tailnetIp,
  };

  factory TunnelReport.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const <String, Object?>{};
    return TunnelReport(
      status: TunnelStatusJson.fromWire(map['status']),
      magicDnsName: map['magic_dns_name'] is String
          ? map['magic_dns_name'] as String
          : null,
      tailnetIp: map['tailnet_ip'] is String
          ? map['tailnet_ip'] as String
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TunnelReport &&
      other.status == status &&
      other.magicDnsName == magicDnsName &&
      other.tailnetIp == tailnetIp;

  @override
  int get hashCode => Object.hash(status, magicDnsName, tailnetIp);

  @override
  String toString() =>
      'TunnelReport(${status.toWire()}, magicDnsName: $magicDnsName, '
      'tailnetIp: $tailnetIp)';
}
