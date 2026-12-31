// The catalogue rows the client half reads over the bridge (spec #846):
// the Catalogue's entries (`GET /api/orb/catalogue`, issue #847) and the
// project's detected stacks (`GET /api/orb/stacks`, issue #867). The
// boundary is HTTP in every mode (ADR-0001/0010): the bridge's own
// catalogue classes never cross into the client half — these are the wire
// rows as the client decodes them, the same surface the agent tooling's
// `orb_presets` list renders from. The preset wizard's COMPOSITION section
// (issue #869) renders its chips from the catalogue rows and pre-selects
// them from the detected stacks.

/// The kind a catalogue entry is (spec #846, GLOSSARY: Catalogue,
/// Toolchain): a **toolchain** — a language/runtime stack an orb image
/// installs (node, php, flutter, rust, python, go) — or a **service** — a
/// container-local service an image can carry (postgres, redis, typesense,
/// mailhog, mysql). The wire word is the GLOSSARY term itself; the wizard's
/// COMPOSITION groups its chips by it.
enum OrbCatalogueKind {
  toolchain('toolchain'),
  service('service');

  const OrbCatalogueKind(this.wire);

  /// The wire word (the GLOSSARY term, lowercase).
  final String wire;

  /// The kind from its wire word — `null` for anything the catalogue does
  /// not answer (the row degrades to what is there, never a guess).
  static OrbCatalogueKind? fromWire(Object? value) {
    for (final kind in values) {
      if (kind.wire == value) return kind;
    }
    return null;
  }
}

/// One Catalogue entry as the client reads it — the wire row
/// `GET /api/orb/catalogue` answers (issue #847): the entry's name (the key
/// a preset picks it by), its kind, its resolved pinned version, and the
/// additive `satisfiable` statement (issue #907, narrowed to recipe-only by
/// #910) — whether the app ships an install recipe for the entry: the
/// client surfaces the unsatisfiable entries as disabled chips. The
/// descriptor never freezes a version — the build
/// installs the catalogue's
/// current pin (spec §5.1, no rolling `latest`); the wizard's PREVIEW
/// (#870) is where the version renders.
class OrbCatalogueRow {
  const OrbCatalogueRow({
    required this.name,
    required this.kind,
    required this.version,
    this.satisfiable = true,
  });

  /// The entry's name — the vocabulary a preset picks by.
  final String name;

  /// The entry's kind: a toolchain or a service (GLOSSARY) — `null` when
  /// the wire row carries no kind the client knows.
  final OrbCatalogueKind? kind;

  /// The resolved pinned version (the catalogue's explicit pin).
  final String version;

  /// Whether a pick of the entry resolves (issue #907, narrowed to
  /// recipe-only by #910): the bridge's statement — the app ships an
  /// install recipe for the entry (the base image carries mechanism only,
  /// ADR-0017). `true` when the row degrades (an older bridge answers
  /// no field): the chips stay as they were, and the bridge's own
  /// validation is the arbiter.
  final bool satisfiable;

  /// The wire row: a non-string field degrades to what is there — the row
  /// is data, never a validation point (the endpoint resolves every entry's
  /// pin from the catalogue's own constants).
  factory OrbCatalogueRow.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbCatalogueRow(
      name: map['name'] as String? ?? '',
      kind: OrbCatalogueKind.fromWire(map['kind']),
      version: map['version'] as String? ?? '',
      satisfiable: map['satisfiable'] is bool
          ? map['satisfiable'] as bool
          : true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrbCatalogueRow &&
      other.name == name &&
      other.kind == kind &&
      other.version == version &&
      other.satisfiable == satisfiable;

  @override
  int get hashCode => Object.hash(name, kind, version, satisfiable);
}

/// One detected stack as the client reads it — the wire row
/// `GET /api/orb/stacks` answers (issue #867): a catalogue pick the
/// project's checkout declares, read **fresh from the host working tree at
/// every open** (no caching). Every detection answers **pre-selected** (the
/// wire's `selected` is the endpoint's statement of that fact — the
/// wizard's pre-fill is its client half): the COMPOSITION (#869) proposes
/// them for the human to prune. The kind mirrors the Catalogue's own kind
/// for the name — the detection never proposes a pick the catalogue does
/// not carry.
class OrbStackRow {
  const OrbStackRow({required this.name, this.kind});

  /// The catalogue entry's name — the pick the detection proposes.
  final String name;

  /// The entry's kind (toolchain or service) — `null` when the wire row
  /// carries no kind the client knows.
  final OrbCatalogueKind? kind;

  /// The wire row: a non-string field degrades to what is there — the row
  /// is data, never a validation point (the store detected it).
  factory OrbStackRow.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbStackRow(
      name: map['name'] as String? ?? '',
      kind: OrbCatalogueKind.fromWire(map['kind']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrbStackRow && other.name == name && other.kind == kind;

  @override
  int get hashCode => Object.hash(name, kind);
}
