/// A named bridge profile (issue #774): the client-mode connection to one
/// host on the tailnet, identified by [name] and reached at [url] (the
/// serve URL, `https://<host>.<tailnet>.ts.net`).
///
/// Profiles are persisted by [SettingsRepository] as a JSON list; the
/// repository trims names and urls on save and rejects blanks, so values
/// stored here are the trimmed ones. The name is the profile's identity:
/// renaming a profile keeps its url, and the last-used marker follows the
/// rename.
class BridgeProfile {
  const BridgeProfile({required this.name, required this.url});

  /// The profile's display name, unique among the persisted profiles.
  final String name;

  /// The serve URL of the host this profile connects to.
  final String url;

  BridgeProfile copyWith({String? name, String? url}) =>
      BridgeProfile(name: name ?? this.name, url: url ?? this.url);

  Map<String, Object?> toJson() => {'name': name, 'url': url};

  /// Parses a stored entry, or `null` when it is not a well-formed profile
  /// (not a map, or a blank/missing name or url): tolerant reads degrade
  /// per-entry rather than failing the whole list.
  static BridgeProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final url = raw['url'];
    if (name is! String || url is! String) return null;
    final trimmedName = name.trim();
    final trimmedUrl = url.trim();
    if (trimmedName.isEmpty || trimmedUrl.isEmpty) return null;
    return BridgeProfile(name: trimmedName, url: trimmedUrl);
  }

  @override
  bool operator ==(Object other) =>
      other is BridgeProfile && other.name == name && other.url == url;

  @override
  int get hashCode => Object.hash(name, url);

  @override
  String toString() => 'BridgeProfile(name: $name, url: $url)';
}
