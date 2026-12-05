/// Reachability status of one component as reported by the bridge health
/// endpoint (`GET /api/health`).
enum ComponentStatus {
  /// The component is reachable and answering.
  ok,

  /// The component is configured but does not answer.
  unreachable,

  /// The component is not configured yet (scaffold phase).
  notConfigured,
}

extension ComponentStatusJson on ComponentStatus {
  String toWire() => switch (this) {
    ComponentStatus.ok => 'ok',
    ComponentStatus.unreachable => 'unreachable',
    ComponentStatus.notConfigured => 'not_configured',
  };

  static ComponentStatus fromWire(Object? value) => switch (value) {
    'ok' => ComponentStatus.ok,
    'unreachable' => ComponentStatus.unreachable,
    _ => ComponentStatus.notConfigured,
  };
}

/// The payload of `GET /api/health`: the reachability of the bridge itself,
/// the opencode service, and Docker. Drives the discreet connection indicator
/// in the app.
///
/// [version] is the optional build marker of the serving bridge (issue #514,
/// ADR-0013's packaging constraint): the standalone bridge child is compiled
/// with `--define=opencodebridge.version=<release version>`, so a packaged
/// bundle's health answer carries the version of the code it runs — the
/// freshness check that a bridge source change flows into the packaged
/// behavior. Absent for an in-process or dev-run bridge (nothing stamped it).
class HealthReport {
  const HealthReport({
    required this.bridge,
    required this.opencode,
    required this.docker,
    this.version,
  });

  final ComponentStatus bridge;
  final ComponentStatus opencode;
  final ComponentStatus docker;

  /// The serving bridge's build marker (issue #514): the version the release
  /// build stamped into the compiled child, `null` when the bridge was not
  /// stamped (a dev run, the in-process default). Serialized only when
  /// present, so the wire shape of an unstamped bridge is unchanged.
  final String? version;

  Map<String, Object?> toJson() => {
    'bridge': bridge.toWire(),
    'opencode': opencode.toWire(),
    'docker': docker.toWire(),
    if (version != null) 'version': version,
  };

  factory HealthReport.fromJson(Map<String, Object?> json) => HealthReport(
    bridge: ComponentStatusJson.fromWire(json['bridge']),
    opencode: ComponentStatusJson.fromWire(json['opencode']),
    docker: ComponentStatusJson.fromWire(json['docker']),
    version: json['version'] as String?,
  );

  @override
  bool operator ==(Object other) =>
      other is HealthReport &&
      other.bridge == bridge &&
      other.opencode == opencode &&
      other.docker == docker &&
      other.version == version;

  @override
  int get hashCode => Object.hash(bridge, opencode, docker, version);

  @override
  String toString() =>
      'HealthReport(bridge: ${bridge.toWire()}, opencode: ${opencode.toWire()}, docker: ${docker.toWire()}, version: $version)';
}
