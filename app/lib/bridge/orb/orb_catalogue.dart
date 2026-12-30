/// The app's Catalogue (spec #846, issue #847): the installable image
/// entries an image preset picks — toolchains and services, each pinned to
/// an explicit version by the app (GLOSSARY: Catalogue, Toolchain).
///
/// The catalogue carries the eight entries whose install recipes ship in
/// the orb image: node+npm, php, flutter, rust (+ Tauri deps), postgres,
/// redis, typesense, mailhog — plus python, mysql and go, which joined with
/// their own recipe tickets (issues #857/#859/#858 — the
/// python-build-standalone install_only tarball, the 8.4 LTS minimal
/// generic tarball, and the official dl.google.com/go tarball with its
/// pinned sha256 — the entries whose recipes land in a preset image rather
/// than the shipped one; go's mechanism is the research #830 settled on
/// `research/orb-catalog-recipes`); extending the catalogue is an app
/// release, never a runtime edit.
///
/// The pins resolve from the embedded Dockerfile — the single source of
/// truth, the same ARG parse [OrbEmbedded.toolchain] rides (issue #354) —
/// so a pin that moves there (an ARG bump) moves the catalogue with it:
/// there is no hand-maintained copy to drift. Every entry answers an
/// explicit version; no rolling `latest` anywhere (spec §5.1).
library;

import 'orb_embedded.dart';

/// The kind a catalogue entry is (spec #846, GLOSSARY Catalogue/Toolchain):
/// a **toolchain** — a language/runtime stack an orb image installs (node,
/// php, flutter, rust) — or a **service** — a container-local service an
/// image can carry (postgres, redis, typesense, mailhog). The wire word is
/// the GLOSSARY term itself.
enum OrbCatalogueKind {
  toolchain('toolchain'),
  service('service');

  const OrbCatalogueKind(this.wire);

  /// The wire word (the GLOSSARY term, lowercase).
  final String wire;
}

/// One Catalogue entry: the name a preset picks it by, its kind, and the
/// embedded Dockerfile `ARG` whose default is its pin.
class OrbCatalogueEntry {
  const OrbCatalogueEntry({
    required this.name,
    required this.kind,
    required this.arg,
  });

  /// The entry's name — the key a preset picks it by (the catalogue's
  /// vocabulary: `node`, `php`, `flutter`, `rust`, `python`, `go`,
  /// `postgres`, `redis`, `typesense`, `mailhog`, `mysql`).
  final String name;

  /// The entry's kind: a toolchain or a service (GLOSSARY).
  final OrbCatalogueKind kind;

  /// The embedded Dockerfile `ARG` whose default pins this entry
  /// (`NODE_VERSION` for the node+npm recipe, …). The version resolves
  /// from it at read time, never frozen beside it (issue #354's
  /// single-source rule): a pin that moves in the image definition moves
  /// the catalogue with it.
  final String arg;
}

/// The app's Catalogue (spec #846, issue #847).
abstract class OrbCatalogue {
  /// The catalogue's entries — the eight whose install recipes ship in the
  /// image, then the entries whose recipes land in a preset: mysql (issue
  /// #859, the first), python (issue #857, the second — a toolchain, among
  /// the toolchains) and go (issue #858, the third — also a toolchain) —
  /// in the catalogue's order: the toolchains first, then the services
  /// (the issue #847 enumeration).
  static const List<OrbCatalogueEntry> entries = [
    OrbCatalogueEntry(
      name: 'node',
      kind: OrbCatalogueKind.toolchain,
      arg: 'NODE_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'php',
      kind: OrbCatalogueKind.toolchain,
      arg: 'PHP_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'flutter',
      kind: OrbCatalogueKind.toolchain,
      arg: 'FLUTTER_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'rust',
      kind: OrbCatalogueKind.toolchain,
      arg: 'RUST_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'python',
      kind: OrbCatalogueKind.toolchain,
      arg: 'PYTHON_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'go',
      kind: OrbCatalogueKind.toolchain,
      arg: 'GO_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'postgres',
      kind: OrbCatalogueKind.service,
      arg: 'POSTGRES_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'redis',
      kind: OrbCatalogueKind.service,
      arg: 'REDIS_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'typesense',
      kind: OrbCatalogueKind.service,
      arg: 'TYPESENSE_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'mailhog',
      kind: OrbCatalogueKind.service,
      arg: 'MAILHOG_VERSION',
    ),
    OrbCatalogueEntry(
      name: 'mysql',
      kind: OrbCatalogueKind.service,
      arg: 'MYSQL_VERSION',
    ),
  ];

  /// The resolved catalogue: every entry with its name, its kind and its
  /// resolved pinned version — the rows `GET /api/orb/catalogue` answers
  /// (issue #847). The versions are read from the embedded Dockerfile's ARG
  /// defaults ([OrbEmbedded.toolchain]'s parse, issue #354): one parse per
  /// read, one lookup per entry. An entry whose ARG the definition no
  /// longer carries is an app bug — it throws (the endpoint's error adapter
  /// answers a 500), never a silently version-less row.
  static List<Map<String, Object?>> resolved() {
    final pins = _pins();
    return [
      for (final entry in entries)
        {
          'name': entry.name,
          'kind': entry.kind.wire,
          'version': _pinOf(pins, entry),
        },
    ];
  }

  /// The Dockerfile ARG defaults, parsed once (#354's single source: the
  /// parse [OrbEmbedded.toolchain] rides).
  static Map<String, String> _pins() {
    final pins = <String, String>{};
    for (final line in OrbEmbedded.toolchain) {
      final split = line.indexOf('=');
      pins[line.substring(0, split)] = line.substring(split + 1);
    }
    return pins;
  }

  /// The entry's pin from the parsed ARG defaults — the embedded Dockerfile
  /// always carries every catalogue ARG (the v1 recipes ship in it).
  static String _pinOf(Map<String, String> pins, OrbCatalogueEntry entry) {
    final version = pins[entry.arg];
    if (version == null) {
      throw StateError(
        'catalogue entry ${entry.name}: the embedded Dockerfile carries no '
        '${entry.arg} default',
      );
    }
    return version;
  }
}
