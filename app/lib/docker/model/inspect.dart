// The Docker inspect snapshot contract shared by the bridge (which parses the
// host `docker inspect` output) and the app (which renders the container
// detail). Read-only: ports, volumes, networks, environment, and command,
// exactly as Docker reports them — nothing is fabricated for a section Docker
// did not report.

/// One on-request, read-only inspect snapshot for a container (issue #769),
/// from `docker inspect`.
class DockerInspect {
  const DockerInspect({
    this.ports = const [],
    this.volumes = const [],
    this.networks = const [],
    this.environment = const [],
    this.command = const [],
  });

  /// Published/exposed ports, e.g. `80/tcp -> 0.0.0.0:8080` or `443/tcp`.
  final List<String> ports;

  /// Mounts, e.g. `web_data -> /data` (bind mounts carry a `(bind)` suffix).
  final List<String> volumes;

  /// Networks, e.g. `bridge (172.17.0.2)`.
  final List<String> networks;

  /// Environment entries, e.g. `FOO=bar`.
  final List<String> environment;

  /// Entrypoint followed by the command, e.g. `docker-entrypoint.sh nginx`.
  final List<String> command;

  Map<String, Object?> toJson() => {
    'ports': ports,
    'volumes': volumes,
    'networks': networks,
    'environment': environment,
    'command': command,
  };

  factory DockerInspect.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    List<String> strings(Object? value) => [
      if (value is List)
        for (final item in value)
          if (item is String && item.isNotEmpty) item,
    ];
    return DockerInspect(
      ports: strings(map['ports']),
      volumes: strings(map['volumes']),
      networks: strings(map['networks']),
      environment: strings(map['environment']),
      command: strings(map['command']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DockerInspect &&
      _listEquals(other.ports, ports) &&
      _listEquals(other.volumes, volumes) &&
      _listEquals(other.networks, networks) &&
      _listEquals(other.environment, environment) &&
      _listEquals(other.command, command);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(ports),
    Object.hashAll(volumes),
    Object.hashAll(networks),
    Object.hashAll(environment),
    Object.hashAll(command),
  );

  @override
  String toString() =>
      'DockerInspect(ports: $ports, volumes: $volumes, '
      'networks: $networks, environment: $environment, command: $command)';
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
