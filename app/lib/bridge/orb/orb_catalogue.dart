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
/// Eight of the entries are **base-carried** — the mechanism base image
/// installs them ([OrbEmbedded]'s base Dockerfile layers: php, flutter,
/// rust, postgres, redis, typesense, mailhog, and node, whose recipe also
/// carries it); python, mysql and go are recipe-only — the base carries
/// only their pins, for the catalogue's single source. A pick resolves
/// through either carrier (issue #907): [OrbCatalogue.isSatisfiable]
/// answers it, the generator emits no layer for a base-carried pick, and
/// the create/bind validation refuses a pick neither carrier resolves.
///
/// The pins resolve from the embedded Dockerfile — the single source of
/// truth, the same ARG parse [OrbEmbedded.toolchain] rides (issue #354) —
/// so a pin that moves there (an ARG bump) moves the catalogue with it:
/// there is no hand-maintained copy to drift. Every entry answers an
/// explicit version; no rolling `latest` anywhere (spec §5.1).
library;

import 'orb_catalogue_recipes.dart';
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

/// One Catalogue entry: the name a preset picks it by, its kind, the
/// embedded Dockerfile `ARG` whose default is its pin, and the carrier the
/// base image provides it through (issue #907).
class OrbCatalogueEntry {
  const OrbCatalogueEntry({
    required this.name,
    required this.kind,
    required this.arg,
    required this.baseCarried,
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

  /// Whether the base image carries the entry's install itself
  /// ([OrbEmbedded]'s base Dockerfile layers install it — issue #907): a
  /// generated Dockerfile adds no layer for a pick of a base-carried
  /// entry, the base resolves it. `false` for the entries the base image
  /// carries only their pins and the install recipe lands with a ticket
  /// ([OrbCatalogueRecipes]). The declaration is data, not a derivation:
  /// an entry added here says which way it is carried.
  final bool baseCarried;
}

/// The app's Catalogue (spec #846, issue #847).
abstract class OrbCatalogue {
  /// The catalogue's entries — the eight whose install recipes ship in the
  /// image, then the entries whose recipes land in a preset: mysql (issue
  /// #859, the first), python (issue #857, the second — a toolchain, among
  /// the toolchains) and go (issue #858, the third — also a toolchain) —
  /// in the catalogue's order: the toolchains first, then the services
  /// (the issue #847 enumeration). Every entry declares how it is carried
  /// (issue #907): the base image's layers install eight of them (node is
  /// dual-carried — its recipe also ships, and still wins at generation);
  /// python, go and mysql carry only their pins, their installs landing
  /// with their recipe tickets.
  static const List<OrbCatalogueEntry> entries = [
    // node — dual-carried (issue #907): the base image installs it, and
    // the node recipe also ships (#851's layer — it wins at generation).
    OrbCatalogueEntry(
      name: 'node',
      kind: OrbCatalogueKind.toolchain,
      arg: 'NODE_VERSION',
      baseCarried: true,
    ),
    // php — base-carried: the base image's sury repository install layer
    // (#907), so a php-only preset resolves without an install recipe.
    OrbCatalogueEntry(
      name: 'php',
      kind: OrbCatalogueKind.toolchain,
      arg: 'PHP_VERSION',
      baseCarried: true,
    ),
    // flutter — base-carried: the base image's git-clone layer (#907).
    OrbCatalogueEntry(
      name: 'flutter',
      kind: OrbCatalogueKind.toolchain,
      arg: 'FLUTTER_VERSION',
      baseCarried: true,
    ),
    // rust — base-carried: the base image's rustup layer (#907).
    OrbCatalogueEntry(
      name: 'rust',
      kind: OrbCatalogueKind.toolchain,
      arg: 'RUST_VERSION',
      baseCarried: true,
    ),
    // python — recipe-only (issue #857): the base image carries only the
    // pin, the install lands with the recipe.
    OrbCatalogueEntry(
      name: 'python',
      kind: OrbCatalogueKind.toolchain,
      arg: 'PYTHON_VERSION',
      baseCarried: false,
    ),
    // go — recipe-only (issue #858): the base image carries only the pin.
    OrbCatalogueEntry(
      name: 'go',
      kind: OrbCatalogueKind.toolchain,
      arg: 'GO_VERSION',
      baseCarried: false,
    ),
    // postgres — base-carried: the base image's pgdg layer (#907).
    OrbCatalogueEntry(
      name: 'postgres',
      kind: OrbCatalogueKind.service,
      arg: 'POSTGRES_VERSION',
      baseCarried: true,
    ),
    // redis — base-carried: the base image's source-build layer (#907).
    OrbCatalogueEntry(
      name: 'redis',
      kind: OrbCatalogueKind.service,
      arg: 'REDIS_VERSION',
      baseCarried: true,
    ),
    // typesense — base-carried: the base image's static-binary layer (#907).
    OrbCatalogueEntry(
      name: 'typesense',
      kind: OrbCatalogueKind.service,
      arg: 'TYPESENSE_VERSION',
      baseCarried: true,
    ),
    // mailhog — base-carried: the base image's release-binary layer (#907).
    OrbCatalogueEntry(
      name: 'mailhog',
      kind: OrbCatalogueKind.service,
      arg: 'MAILHOG_VERSION',
      baseCarried: true,
    ),
    // mysql — recipe-only (issue #859): the base image carries only the
    // pin, the install lands with the recipe.
    OrbCatalogueEntry(
      name: 'mysql',
      kind: OrbCatalogueKind.service,
      arg: 'MYSQL_VERSION',
      baseCarried: false,
    ),
  ];

  /// The resolved catalogue: every entry with its name, its kind and its
  /// resolved pinned version — the rows `GET /api/orb/catalogue` answers
  /// (issue #847), each row carrying the additive `satisfiable` field
  /// (issue #907) the client surfaces. The versions are read from the
  /// embedded Dockerfile's ARG defaults ([OrbEmbedded.toolchain]'s parse,
  /// issue #354): one parse per read, one lookup per entry. An entry whose
  /// ARG the definition no longer carries is an app bug — it throws (the
  /// endpoint's error adapter answers a 500), never a silently
  /// version-less row.
  static List<Map<String, Object?>> resolved() {
    final pins = _pins();
    return [
      for (final entry in entries)
        {
          'name': entry.name,
          'kind': entry.kind.wire,
          'version': _pinOf(pins, entry),
          'satisfiable': isSatisfiable(entry.name),
        },
    ];
  }

  /// Whether a pick of [name] resolves: the base image carries the
  /// install ([OrbCatalogueEntry.baseCarried], issue #907) or the app
  /// ships an install recipe ([OrbCatalogueRecipes]) — either answers the
  /// pick. A name outside the catalogue is unsatisfiable (the defensive
  /// twin of the generator's catalogue validation).
  static bool isSatisfiable(String name) {
    for (final entry in entries) {
      if (entry.name == name) {
        return entry.baseCarried || OrbCatalogueRecipes.recipeFor(name) != null;
      }
    }
    return false;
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
