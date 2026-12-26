// The Compose resources contract shared by the bridge (which lists a
// project's volumes and networks from the host docker CLI) and the app
// (which renders them in the compose section). Read-only: exactly the
// names Docker reports for the project — nothing is fabricated for a
// project that has none yet.

/// One read-only listing of a compose project's volumes and networks
/// (issue #772), from `docker volume ls` / `docker network ls` filtered
/// by the `com.docker.compose.project` label.
class ComposeResources {
  const ComposeResources({this.volumes = const [], this.networks = const []});

  /// The project's volume names, in the docker CLI's order.
  final List<String> volumes;

  /// The project's network names, in the docker CLI's order.
  final List<String> networks;

  Map<String, Object?> toJson() => {'volumes': volumes, 'networks': networks};

  factory ComposeResources.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    List<String> strings(Object? value) => [
      if (value is List)
        for (final item in value)
          if (item is String && item.isNotEmpty) item,
    ];
    return ComposeResources(
      volumes: strings(map['volumes']),
      networks: strings(map['networks']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ComposeResources &&
      _listEquals(other.volumes, volumes) &&
      _listEquals(other.networks, networks);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(volumes), Object.hashAll(networks));

  @override
  String toString() =>
      'ComposeResources(volumes: $volumes, networks: $networks)';
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
