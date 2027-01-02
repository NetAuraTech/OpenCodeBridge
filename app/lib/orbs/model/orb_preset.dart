// The image-preset row shared by the bridge (which serves it from the
// preset tier of the app-owned config dir) and the app (which renders the
// Orbs tab's Image presets section). The wire row is the stored descriptor
// (issue #850's `GET /api/orb/presets` answers `{"presets": […]}`) — the
// same JSON the descriptor file holds, the name the reference key.

/// One stored image preset (spec #846, GLOSSARY: Image preset): a named,
/// reusable definition of what an orb image installs — the Catalogue
/// toolchains and services it picks, plus the free apt packages and sources
/// on top (GLOSSARY: Catalogue, Toolchain). A project references one preset
/// as its image default; an agent picks one when spawning an orb.
class OrbPresetRecord {
  const OrbPresetRecord({
    required this.name,
    this.toolchains = const [],
    this.services = const [],
    this.packages = const [],
    this.sources = const [],
    this.usedBy = const [],
  });

  /// The preset's name — the globally-unique, path-safe lowercase slug that
  /// is the descriptor's filename and the reference key: the row's identity
  /// and what an image default or a spawn's `image` names.
  final String name;

  /// The Catalogue toolchain names the image installs (node, php, …) — the
  /// descriptor never freezes a version; the build installs the catalogue's
  /// current pin.
  final List<String> toolchains;

  /// The Catalogue service names the image carries (postgres, redis, …).
  final List<String> services;

  /// The free apt packages on top of the catalogue picks (bare Debian
  /// tokens — the user's additions outside the Catalogue).
  final List<String> packages;

  /// The free apt sources on top of the catalogue picks (strict https
  /// `deb`/`deb-src` shape; the build is the trust arbiter).
  final List<String> sources;

  /// The projects whose image default references this preset (issue #864):
  /// derived state the list composes from the image-default store (the
  /// descriptor files stay pure — usedBy is never stored), read by the
  /// delete surface's warning and the section's reference line. Empty when
  /// nothing references the preset.
  final List<String> usedBy;

  /// The wire row: the stored descriptor's JSON. A non-list or a non-string
  /// entry degrades to what is there — the row is data, never a validation
  /// point (the store validated the descriptor at create).
  factory OrbPresetRecord.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbPresetRecord(
      name: map['name'] as String? ?? '',
      toolchains: _strings(map['toolchains']),
      services: _strings(map['services']),
      packages: _strings(map['packages']),
      sources: _strings(map['sources']),
      usedBy: _strings(map['usedBy']),
    );
  }

  static List<String> _strings(Object? value) => value is List
      ? [
          for (final item in value)
            if (item is String) item,
        ]
      : const [];

  @override
  bool operator ==(Object other) =>
      other is OrbPresetRecord &&
      other.name == name &&
      _sameList(other.toolchains, toolchains) &&
      _sameList(other.services, services) &&
      _sameList(other.packages, packages) &&
      _sameList(other.sources, sources) &&
      _sameList(other.usedBy, usedBy);

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    name,
    Object.hashAll(toolchains),
    Object.hashAll(services),
    Object.hashAll(packages),
    Object.hashAll(sources),
    Object.hashAll(usedBy),
  );

  @override
  String toString() =>
      'OrbPresetRecord(name: $name, toolchains: $toolchains, '
      'services: $services, packages: $packages, sources: $sources, '
      'usedBy: $usedBy)';
}

/// One preset's eager-build status (issue #935): the status surface's row —
/// `GET /api/orb/preset-builds` answers `{"builds": […]}`, one row per
/// preset whose image build is in flight or whose last eager build failed.
/// The Image presets section renders the row's preset block's indicator
/// from it: the infinite loader while [isBuilding], the failure badge (its
/// reason on tap) while [isFailed].
class OrbPresetBuildStatus {
  const OrbPresetBuildStatus({
    required this.preset,
    required this.state,
    this.reason,
  });

  /// The wire state while the preset's image build is in flight (the
  /// create/edit kick's window — the lazy builds and the sweep included).
  static const String building = 'building';

  /// The wire state when the preset's last eager build failed — [reason]
  /// carries the cause (the badge's tap text).
  static const String failed = 'failed';

  /// The preset the row names, by its reference key (the descriptor's name).
  final String preset;

  /// The wire state ([building] / [failed]).
  final String state;

  /// The failed build's reason (the badge's tap text) — `null` outside the
  /// [failed] state.
  final String? reason;

  /// True while the preset's image build is in flight — the loader's state.
  bool get isBuilding => state == building;

  /// True when the preset's last eager build failed — the badge's state.
  bool get isFailed => state == failed;

  /// The wire row: `{"preset": …, "state": …, "reason"?: …}`. A row that is
  /// not one degrades to what is there — the row is data, never a
  /// validation point (the bridge composes it from its own trackers).
  factory OrbPresetBuildStatus.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbPresetBuildStatus(
      preset: map['preset'] as String? ?? '',
      state: map['state'] as String? ?? '',
      reason: map['reason'] as String?,
    );
  }

  @override
  String toString() =>
      'OrbPresetBuildStatus(preset: $preset, state: $state, reason: $reason)';
}
