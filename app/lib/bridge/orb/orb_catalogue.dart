/// The app's Catalogue (spec #846, issue #847): the installable image
/// entries an image preset picks — toolchains and services, each pinned to
/// an explicit version by the app (GLOSSARY: Catalogue, Toolchain).
///
/// The catalogue carries the eleven entries: node+npm, php, flutter, rust,
/// python, go, postgres, redis, typesense, mailhog, and mysql — the eight
/// whose install recipes shipped in the orb image, plus python, mysql and
/// go, which joined with their own recipe tickets (issues #857/#859/#858 —
/// the python-build-standalone install_only tarball, the 8.4 LTS minimal
/// generic tarball, and the official dl.google.com/go tarball with its
/// pinned sha256 — the entries whose recipes land in a preset image rather
/// than the shipped one; go's mechanism is the research #830 settled on
/// `research/orb-catalog-recipes`); extending the catalogue is an app
/// release, never a runtime edit.
///
/// Since ADR-0017 (issue #910) the base image carries **mechanism only** —
/// no catalogue-entry install layers remain in it — so every entry installs
/// through a preset-layer recipe ([OrbCatalogueRecipes]): flutter landed
/// first (#912), the six remaining — php, rust, postgres, redis, typesense,
/// mailhog — with #914, so every entry is pickable now. A pick resolves
/// through the recipe alone ([OrbCatalogue.isSatisfiable] answers it): a
/// pick whose entry carries no install recipe yet is a named refusal
/// ([OrbPresetRecipeMissingError]), never a silently dropped pick.
///
/// The pins live as **Dart constants** here — the single source (spec
/// §5.1/§5.2, ADR-0017): the base Dockerfile no longer carries the
/// catalogue entries' ARG defaults, so #354's embedded-Dockerfile parse is
/// deprecated for catalogue entries. The catalogue is app-release-controlled,
/// and there is no hand-maintained copy to drift. Every entry answers an
/// explicit version; no rolling `latest` anywhere (spec §5.1).
library;

import 'orb_catalogue_recipes.dart';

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
/// Dockerfile `ARG` name its install recipe pins it under, and the pins
/// that recipe emits — the entry's own pin and the companions its mechanism
/// pins beside it.
class OrbCatalogueEntry {
  const OrbCatalogueEntry({
    required this.name,
    required this.kind,
    required this.arg,
    required this.pin,
    this.companions = const {},
  });

  /// The entry's name — the key a preset picks it by (the catalogue's
  /// vocabulary: `node`, `php`, `flutter`, `rust`, `python`, `go`,
  /// `postgres`, `redis`, `typesense`, `mailhog`, `mysql`).
  final String name;

  /// The entry's kind: a toolchain or a service (GLOSSARY).
  final OrbCatalogueKind kind;

  /// The entry's own pin `ARG` name — the vocabulary the generated
  /// Dockerfile emits it under (`NODE_VERSION` for the node+npm recipe, …).
  /// The version resolves from [pin] at read time, never frozen beside it.
  final String arg;

  /// The entry's pinned version — the app-release-controlled Dart constant,
  /// the single source for the ARG the generated Dockerfile emits (ADR-0017:
  /// the base Dockerfile carries no catalogue-entry ARGs, so #354's
  /// embedded-Dockerfile parse is deprecated for catalogue entries).
  final String pin;

  /// The companion `ARG`s the entry's recipe pins beside [arg], arg → pin:
  /// node pins `NPM_VERSION` beside `NODE_VERSION` (the npm the node
  /// tarball's install pins), go pins `GO_SHA256` beside `GO_VERSION` (the
  /// download's pinned checksum, the typesense checksum idiom). Every
  /// emitted ARG has one source: the companion's pin lives here, beside the
  /// entry's — not in the recipe, not in the base image.
  final Map<String, String> companions;
}

/// The app's Catalogue (spec #846, issue #847).
abstract class OrbCatalogue {
  /// The catalogue's entries — the eleven, in the catalogue's order: the
  /// toolchains first, then the services (the issue #847 enumeration).
  /// Since ADR-0017 (issue #910) every entry installs through a
  /// preset-layer recipe ([OrbCatalogueRecipes]); the base image carries
  /// mechanism only.
  static const List<OrbCatalogueEntry> entries = [
    // node — the first recipe (#851): the official tarball install, npm
    // pinned beside it as the recipe's companion ARG.
    OrbCatalogueEntry(
      name: 'node',
      kind: OrbCatalogueKind.toolchain,
      arg: 'NODE_VERSION',
      pin: '22.14.0',
      companions: {'NPM_VERSION': '10.9.2'},
    ),
    // php — recipe #914: the sury.org archive (noble's repos stop at 8.3 —
    // the pin is not in them), the keyring + sources.list + the four php
    // packages at the pin.
    OrbCatalogueEntry(
      name: 'php',
      kind: OrbCatalogueKind.toolchain,
      arg: 'PHP_VERSION',
      pin: '8.5',
    ),
    // flutter — recipe #912: the first recipe to land after the slimming
    // (ADR-0017's sequencing — flutter first, the repo is a Flutter app);
    // the SDK pinned to a git tag, shallow-cloned under /opt/flutter.
    OrbCatalogueEntry(
      name: 'flutter',
      kind: OrbCatalogueKind.toolchain,
      arg: 'FLUTTER_VERSION',
      pin: '3.50.1',
    ),
    // rust — recipe #914: rustup at the pinned toolchain (minimal profile)
    // under CARGO_HOME/RUSTUP_HOME, plus the Tauri 2 prerequisites and the
    // C build deps re-installed in the recipe's own RUN.
    OrbCatalogueEntry(
      name: 'rust',
      kind: OrbCatalogueKind.toolchain,
      arg: 'RUST_VERSION',
      pin: '1.100.1',
    ),
    // python — recipe #857: the python-build-standalone install_only
    // tarball. The pin is the immutable release's full identity: the
    // version + the build date (`3.13.18+20261215` — the release tag is the
    // build date), no rolling latest.
    OrbCatalogueEntry(
      name: 'python',
      kind: OrbCatalogueKind.toolchain,
      arg: 'PYTHON_VERSION',
      pin: '3.13.18+20261215',
    ),
    // go — recipe #858: the official dl.google.com/go tarball. The pin is
    // the bare version the tarball's file name carries — no `v` prefix —
    // and its published sha256 rides beside it as the pinned companion.
    OrbCatalogueEntry(
      name: 'go',
      kind: OrbCatalogueKind.toolchain,
      arg: 'GO_VERSION',
      pin: '1.27.5',
      companions: {
        'GO_SHA256':
            '174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91',
      },
    ),
    // postgres — recipe #914: the official pgdg repo (keyring +
    // sources.list) at the pinned major.
    OrbCatalogueEntry(
      name: 'postgres',
      kind: OrbCatalogueKind.service,
      arg: 'POSTGRES_VERSION',
      pin: '16',
    ),
    // redis — recipe #914: the source build at the pinned tag (make
    // install), the build deps re-installed in the recipe's own RUN.
    OrbCatalogueEntry(
      name: 'redis',
      kind: OrbCatalogueKind.service,
      arg: 'REDIS_VERSION',
      pin: '7.4.0',
    ),
    // typesense — recipe #914: the official static-binary tarball with the
    // pinned md5 verified before install.
    OrbCatalogueEntry(
      name: 'typesense',
      kind: OrbCatalogueKind.service,
      arg: 'TYPESENSE_VERSION',
      pin: '28.0',
    ),
    // mailhog — recipe #914: the official release binary at the pinned
    // version.
    OrbCatalogueEntry(
      name: 'mailhog',
      kind: OrbCatalogueKind.service,
      arg: 'MAILHOG_VERSION',
      pin: '1.0.1',
    ),
    // mysql — recipe #859: the 8.4 LTS minimal generic tarball; the pin is
    // the three-component version the binaries' --version answers.
    OrbCatalogueEntry(
      name: 'mysql',
      kind: OrbCatalogueKind.service,
      arg: 'MYSQL_VERSION',
      pin: '8.4.13',
    ),
  ];

  /// The resolved catalogue: every entry with its name, its kind and its
  /// resolved pinned version — the rows `GET /api/orb/catalogue` answers
  /// (issue #847), each row carrying the additive `satisfiable` field
  /// (issue #907, narrowed to recipe-only by #910) the client surfaces.
  /// The versions read straight from the entries' Dart pins
  /// ([OrbCatalogueEntry.pin]) — the single source (ADR-0017): one lookup
  /// per entry, no Dockerfile parse, no throw path.
  static List<Map<String, Object?>> resolved() {
    return [
      for (final entry in entries)
        {
          'name': entry.name,
          'kind': entry.kind.wire,
          'version': entry.pin,
          'satisfiable': isSatisfiable(entry.name),
        },
    ];
  }

  /// Whether a pick of [name] resolves: the app ships an install recipe for
  /// the entry ([OrbCatalogueRecipes]) — since ADR-0017 (issue #910) the
  /// base image carries mechanism only, so the recipe is the whole rule. A
  /// pick whose entry carries no recipe yet is a named refusal
  /// ([OrbPresetRecipeMissingError]), never a silently dropped pick. A name
  /// outside the catalogue is unsatisfiable (the defensive twin of the
  /// generator's catalogue validation).
  static bool isSatisfiable(String name) {
    for (final entry in entries) {
      if (entry.name == name) {
        return OrbCatalogueRecipes.recipeFor(name) != null;
      }
    }
    return false;
  }
}
