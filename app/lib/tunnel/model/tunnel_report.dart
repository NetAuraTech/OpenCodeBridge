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

/// The `tailscale serve` state the tunnel report carries (ADR-0014, ticket
/// #655): where the serve configuration stands for the bridge's loopback
/// port. The serve config is tailnet state that outlives the app — the
/// report re-probes it (`tailscale serve status`), it never remembers an
/// app-owned copy.
enum TunnelServeState {
  /// No serve config: remote access is not fronted yet.
  inactive,

  /// Serve is configured for the bridge's loopback port: the report carries
  /// the tailnet HTTPS URL (`https://<magicDnsName>` — the probe verified
  /// the serve edge serves TLS with a Let's Encrypt cert for the MagicDNS
  /// name).
  active,

  /// The serve config was denied on this host (the Linux operator gating):
  /// the report carries the one-time-fix guidance — the exact command the
  /// user runs (`sudo tailscale set --operator=$USER`) — instead of a raw
  /// error.
  denied,
}

extension TunnelServeStateJson on TunnelServeState {
  String toWire() => switch (this) {
    TunnelServeState.inactive => 'inactive',
    TunnelServeState.active => 'active',
    TunnelServeState.denied => 'denied',
  };

  static TunnelServeState fromWire(Object? value) => switch (value) {
    'active' => TunnelServeState.active,
    'denied' => TunnelServeState.denied,
    _ => TunnelServeState.inactive,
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
/// `POST /api/tunnel/check` / `POST /api/tunnel/start` / `POST
/// /api/tunnel/serve` / `POST /api/tunnel/serve/reset` responses): the
/// tailnet lifecycle state, and — when connected — the node's MagicDNS name
/// and tailnet IP (the raw material for the serve URL, ADR-0014 / #654),
/// plus the `tailscale serve` state (inactive / active + the tailnet HTTPS
/// URL / denied + the operator-elevation guidance, ADR-0014 / #655).
class TunnelReport {
  const TunnelReport({
    required this.status,
    this.magicDnsName,
    this.tailnetIp,
    this.serve = TunnelServeState.inactive,
    this.serveUrl,
    this.serveGuidance,
  });

  /// The tailnet lifecycle state.
  final TunnelStatus status;

  /// The node's MagicDNS name (`<host>.<tailnet>.ts.net`), `null` unless
  /// [status] is [TunnelStatus.connected].
  final String? magicDnsName;

  /// The node's tailnet IP (the `100.x.y.z` address), `null` unless
  /// [status] is [TunnelStatus.connected].
  final String? tailnetIp;

  /// The `tailscale serve` state (ADR-0014, #655): [TunnelServeState.active]
  /// carries [serveUrl] (`https://<magicDnsName>`), [TunnelServeState.denied]
  /// carries [serveGuidance] (the one-time operator-elevation fix).
  final TunnelServeState serve;

  /// The tailnet HTTPS URL of the serve edge (`https://<magicDnsName>`),
  /// `null` unless [serve] is [TunnelServeState.active].
  final String? serveUrl;

  /// The one-time-fix guidance for the Linux operator-elevation denial
  /// (the exact command: `sudo tailscale set --operator=$USER`), `null`
  /// unless [serve] is [TunnelServeState.denied].
  final String? serveGuidance;

  Map<String, Object?> toJson() => {
    'status': status.toWire(),
    'magic_dns_name': magicDnsName,
    'tailnet_ip': tailnetIp,
    'serve': serve.toWire(),
    'serve_url': serveUrl,
    'serve_guidance': serveGuidance,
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
      serve: TunnelServeStateJson.fromWire(map['serve']),
      serveUrl: map['serve_url'] is String ? map['serve_url'] as String : null,
      serveGuidance: map['serve_guidance'] is String
          ? map['serve_guidance'] as String
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TunnelReport &&
      other.status == status &&
      other.magicDnsName == magicDnsName &&
      other.tailnetIp == tailnetIp &&
      other.serve == serve &&
      other.serveUrl == serveUrl &&
      other.serveGuidance == serveGuidance;

  @override
  int get hashCode => Object.hash(
    status,
    magicDnsName,
    tailnetIp,
    serve,
    serveUrl,
    serveGuidance,
  );

  @override
  String toString() =>
      'TunnelReport(${status.toWire()}, magicDnsName: $magicDnsName, '
      'tailnetIp: $tailnetIp, serve: ${serve.toWire()}, '
      'serveUrl: $serveUrl, serveGuidance: $serveGuidance)';
}
