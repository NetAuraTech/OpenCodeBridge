/// The generated preset Dockerfile (spec #846, issue #851): a preset's
/// Dockerfile is **generated** from its descriptor plus the Catalogue's
/// recipes ([OrbCatalogueRecipes]) — `FROM` the shared mechanism base
/// ([OrbBuildContext.baseTagPrefix], the `orb:base-<hash>` image every
/// preset image builds on — mechanism only since ADR-0017, issue #910: no
/// catalogue-entry install layers remain in the base), one layer per
/// Catalogue pick (the node recipe first), the pinned version as a build
/// ARG (the Catalogue's Dart constants — the single source), and
/// build-time pin enforcement that fails the build when the produced
/// version drifts from the pin.
///
/// Generation is a **pure function** of the descriptor + the Catalogue
/// recipe: no docker, no build, no ambient state beyond the app's own
/// constants (the Catalogue's entries and pins, the recipes) — the same
/// descriptor generates the same bytes, so the output is verifiable on its
/// own, without a build ([OrbPresetDockerfile.generate]).
///
/// The generated context materializes under the build context's images
/// tier — `images/<slug>/` ([OrbBuildContext.imagesDir], issue #848's
/// two-tier layout): [OrbPresetDockerfile.materialize] writes the
/// generated Dockerfile there, the `docker build` context the preset image
/// (#852) builds from. The generated file is the **app's** artefact, not
/// the user's: it is regenerated from the descriptor + the recipes at
/// every need and overwritten (the app-code contract of the base tier,
/// issue #145 — the descriptor is the user-owned source, the generated
/// Dockerfile follows it).
///
/// The descriptor's free apt packages and sources ride here too (issue
/// #891, spec §5.1): after the Catalogue's layers, the generated Dockerfile
/// carries the apt layer — the sources register into the preset's sources
/// list, the packages install on top of them (the base image's apt idiom).
/// Their content rules (bare Debian tokens, the strict https `deb`/`deb-src`
/// shape — the build is the trust arbiter) ride with the build that consumes
/// them (issue #850's contract): the generator is where they land — a token
/// outside its rule is a named refusal ([OrbPresetInvalidError]), never a
/// silently dropped addition nor a metacharacter riding into the RUN's
/// shell.
library;

import 'dart:io';

import '../../core/host/host_path_join.dart';
import 'orb_build_context.dart';
import 'orb_catalogue.dart';
import 'orb_catalogue_recipes.dart';
import 'orb_preset_store.dart';

/// A Catalogue pick whose entry carries no install recipe (spec #846 §5.1,
/// issue #851; narrowed to recipe-only by #910 / ADR-0017): the descriptor
/// picked an entry the Catalogue carries (#847) whose install the app ships
/// no recipe for yet ([OrbCatalogue.isSatisfiable]) — generation refuses
/// with the pick named rather than silently dropping the pick (the image
/// would carry a pick it does not install). The base image carries
/// mechanism only, so there is no other carrier that could answer it. The
/// recipe lands with the entry's recipe ticket (flutter's landed with
/// #912; the remaining six land entry by entry after the slimming); the
/// refusal lifts with it.
/// [OrbPresetStore] refuses the same pick with the same reason before an
/// image is ever ensured — one rule, one code.
class OrbPresetRecipeMissingError implements Exception {
  const OrbPresetRecipeMissingError(this.pick, this.message);

  /// The catalogue-unknown-recipe pick.
  final String pick;

  /// The clear reason for the app.
  final String message;

  @override
  String toString() => 'OrbPresetRecipeMissingError($pick)';
}

/// The generated preset Dockerfile (spec #846, issue #851).
abstract class OrbPresetDockerfile {
  /// Generate the preset Dockerfile for [descriptor] on top of [baseTag] —
  /// the mechanism base image's tag (`orb:base-<hash>`,
  /// [OrbBuildContext.expectedTag]).
  ///
  /// **Pure and deterministic**: the same descriptor + the same Catalogue
  /// recipe generate the same bytes — the output is verifiable without a
  /// build. The layers follow the Catalogue's order (the toolchains
  /// first, then the services — the node recipe first), each pick's ARGs
  /// carry the Catalogue's Dart-constant pin (ADR-0017's single source —
  /// the entry's own pin or its companion pins), and the enforcement RUN
  /// fails the build when a produced version drifts from its pin (spec
  /// §5.1).
  /// The descriptor's free apt additions ride after the Catalogue's layers
  /// (issue #891): the sources register into the preset's sources list,
  /// the packages install on top of them (spec §5.1).
  ///
  /// A pick the Catalogue does not carry is [OrbToolchainUnknownError]; a
  /// pick whose entry carries no install recipe is
  /// [OrbPresetRecipeMissingError] (since ADR-0017 the recipe is the whole
  /// rule — the base carries mechanism only); a malformed pick/addition
  /// field, or a free apt package/source outside its content rule (a bare
  /// Debian token, the strict https `deb`/`deb-src` shape), is
  /// [OrbPresetInvalidError] — the descriptor store's family (issue
  /// #850), never a silently wrong Dockerfile.
  static String generate({
    required String baseTag,
    required Map<String, Object?> descriptor,
    bool Function(String pick)? satisfiable,
  }) {
    final name = _descriptorName(descriptor);
    final toolchains = _pickList(descriptor, 'toolchains');
    final services = _pickList(descriptor, 'services');
    final packages = _pickList(descriptor, 'packages');
    final sources = _pickList(descriptor, 'sources');
    final picks = <String>{...toolchains, ...services};

    // The picks are Catalogue-validated (the store's contract, #850): a
    // pick the Catalogue does not carry is refused here too, so a
    // descriptor that reached the generator any other way is never
    // silently dropped.
    final catalogue = {for (final entry in OrbCatalogue.entries) entry.name};
    for (final pick in picks) {
      if (!catalogue.contains(pick)) {
        throw OrbToolchainUnknownError(
          pick,
          'the catalogue carries no "$pick"',
        );
      }
    }

    // The free apt additions' content rules (issue #891, spec §5.1): the
    // descriptor's packages are bare Debian tokens and its sources are the
    // strict https `deb`/`deb-src` shape — the rules ride with the build
    // that consumes them (the store's #850 contract: stored as given, the
    // build is the trust arbiter), and the generator is where they land:
    // the tokens ride into the generated RUN's shell verbatim, so a
    // package that is not a bare Debian token (a pin, an option, a shell
    // metacharacter) or a source that is not the strict shape is a named
    // refusal — never a silently dropped addition nor a metacharacter
    // riding into the build (the catalogue validation above's rule).
    for (final package in packages) {
      if (!_barePackageToken.hasMatch(package)) {
        throw OrbPresetInvalidError(
          'the descriptor\'s "packages" field carries "$package" — a free '
          'apt package is a bare Debian token: no pins, options or '
          'metacharacters',
        );
      }
    }
    for (final source in sources) {
      if (!_aptSourceLine.hasMatch(source)) {
        throw OrbPresetInvalidError(
          'the descriptor\'s "sources" field carries "$source" — a free apt '
          'source is a strict https deb/deb-src line: the type (deb or '
          'deb-src), an https URI, then the suite and its components',
        );
      }
    }

    // One layer per Catalogue pick, in the Catalogue's order — the
    // toolchains first, then the services (the node recipe first, #851).
    // Since ADR-0017 (issue #910) the base image carries mechanism only,
    // so the recipe is the whole rule: a pick whose entry carries no
    // install recipe yet is the named refusal ([OrbPresetRecipeMissingError]),
    // never a silently dropped pick. The [satisfiable] seam replaces the
    // oracle: a tightening seam is the tests' route to the refusal (the
    // real oracle already refuses the recipe-less entries); a permissive
    // seam can never bypass the recipe backstop below.
    final oracle = satisfiable ?? OrbCatalogue.isSatisfiable;
    for (final pick in picks) {
      if (!oracle(pick)) throw _recipeMissing(pick);
    }
    final layers = <(OrbCatalogueEntry, OrbCatalogueRecipe)>[];
    for (final entry in OrbCatalogue.entries) {
      if (!picks.contains(entry.name)) continue;
      final recipe = OrbCatalogueRecipes.recipeFor(entry.name);
      // The backstop: a permissive seam that answers a recipe-less pick
      // satisfiable still cannot bypass the refusal — the entry's recipe
      // is what its layer is generated from.
      if (recipe == null) throw _recipeMissing(entry.name);
      layers.add((entry, recipe));
    }

    final buffer = StringBuffer();
    buffer.writeln(
      '# Generated from the image preset "$name" (spec #846, issue #851).',
    );
    buffer.writeln(
      '# The app regenerates this file from the descriptor + the catalogue '
      'recipes',
    );
    buffer.writeln(
      '# at every build — a pure function of its inputs; '
      'never edit it by hand.',
    );
    buffer.writeln('FROM $baseTag');

    if (layers.isNotEmpty) {
      buffer.writeln();
      buffer.writeln(
        '# The pinned versions (the catalogue\'s current pins — the '
        'descriptor never',
      );
      buffer.writeln(
        '# freezes a version; the build installs the catalogue\'s pin, '
        'spec #846).',
      );
      for (final (entry, recipe) in layers) {
        for (final arg in recipe.args) {
          buffer.writeln('ARG $arg=${_pinOf(entry, arg)}');
        }
      }
      for (final (_, recipe) in layers) {
        buffer.writeln();
        buffer.writeln('# --- ${recipe.comment} ---');
        buffer.writeln(recipe.install);
      }

      // Build-time pin enforcement (spec §5.1): the produced version is
      // grepped against its pin — a drift fails the build here rather than
      // shipping a drifted image (the shipped image's idiom).
      final checks = [for (final (_, recipe) in layers) ...recipe.enforce];
      buffer.writeln();
      buffer.writeln(
        '# Enforce the pins at build time (spec §5.1): if a produced '
        'version drifts',
      );
      buffer.writeln(
        '# from its pin, the build fails here rather than shipping a '
        'drifted image.',
      );
      buffer.writeln('RUN set -eux; \\');
      for (var i = 0; i < checks.length; i++) {
        // The shipped image's idiom: every check ends `; \` (the
        // continuation) except the last, which ends `;`.
        final tail = i == checks.length - 1 ? ';' : '; \\';
        buffer.writeln('    ${checks[i]}$tail');
      }
    }

    // The free apt additions (issue #891, spec §5.1): the descriptor's own
    // apt sources and packages — the user's additions outside the
    // Catalogue — ride after the Catalogue's layers (the recipe layers
    // first, then the additions). The sources register first (the strict
    // https deb/deb-src lines into the preset's sources list — the shipped
    // image's sources.list.d idiom, one file per preset), then the packages
    // install on top of them (the base image's apt idiom: update, install
    // --no-install-recommends, clean the lists). Sources alone register the
    // list without an update: the base carries no apt lists (every layer
    // cleans them), and the runtime's apt reads the registration when it
    // installs (spec §5.1: non-Catalogue installs happen at runtime).
    if (packages.isEmpty && sources.isEmpty) return buffer.toString();
    buffer.writeln();
    buffer.writeln(
      '# --- Free apt additions (spec §5.1, issue #891): the descriptor\'s '
      'own',
    );
    buffer.writeln(
      '# apt sources and packages — the user\'s additions outside the '
      'Catalogue,',
    );
    buffer.writeln(
      '# riding after the Catalogue\'s layers. The sources register first '
      '(the',
    );
    buffer.writeln(
      '# strict https deb/deb-src lines into the preset\'s sources list), '
      'then the',
    );
    buffer.writeln(
      '# packages install on top of them (the base image\'s apt idiom). '
      'Sources',
    );
    buffer.writeln(
      '# alone register the list — the runtime\'s apt reads it when it '
      'installs.',
    );
    buffer.writeln('RUN set -eux; \\');
    final steps = <String>[];
    for (var i = 0; i < sources.length; i++) {
      // The first line creates the preset's sources list, the rest append
      // to it — one file per preset, the shipped image's idiom.
      final redirect = i == 0 ? '>' : '>>';
      steps.add(
        'echo "${sources[i]}" $redirect '
        '/etc/apt/sources.list.d/orb-preset.list',
      );
    }
    if (packages.isNotEmpty) {
      steps.add('apt-get update');
      steps.add(
        'apt-get install -y --no-install-recommends ${packages.join(' ')}',
      );
      steps.add('rm -rf /var/lib/apt/lists/*');
    }
    for (var i = 0; i < steps.length; i++) {
      // The shipped image's idiom: every step ends `; \` (the continuation)
      // except the last, which ends `;`.
      final tail = i == steps.length - 1 ? ';' : '; \\';
      buffer.writeln('    ${steps[i]}$tail');
    }
    return buffer.toString();
  }

  /// The toolchain pins the preset's image installs (issue #853, spec
  /// #846): the same `ARG=version` wire shape [OrbEmbedded.toolchain]
  /// answers — one line per pinned ARG of every Catalogue pick the
  /// descriptor carries, in the Catalogue's order — so the spawn answer
  /// stamps the preset's resolved pins instead of the base image's
  /// mechanism pins when an image is used. The pins resolve from the
  /// Catalogue's Dart constants (ADR-0017's single source — the entry's own
  /// pin or its companion pins), the same resolution [generate] rides: a
  /// pin that moves in the Catalogue moves the stamp with it (never a
  /// prose copy).
  static List<String> toolchainPins(Map<String, Object?> descriptor) {
    final picks = <String>{
      ..._pickList(descriptor, 'toolchains'),
      ..._pickList(descriptor, 'services'),
    };
    final lines = <String>[];
    // The Catalogue's order — the same order [generate] emits the layers.
    for (final entry in OrbCatalogue.entries) {
      if (!picks.contains(entry.name)) continue;
      final recipe = OrbCatalogueRecipes.recipeFor(entry.name);
      // A pick the app carries no recipe for stamps no line: since #910
      // every pick installs through its recipe, so a recipe-less pick
      // cannot reach here (the descriptor's image is ensured (generated)
      // before the create, and [generate] refuses it; the store's
      // create/bind validation refuses it earlier still). The skip is the
      // defensive twin of that refusal, never a silently version-less line.
      if (recipe == null) continue;
      for (final arg in recipe.args) {
        lines.add('$arg=${_pinOf(entry, arg)}');
      }
    }
    return lines;
  }

  /// Materialize the generated context for [descriptor] under the build
  /// context's images tier ([OrbBuildContext.presetContextDir]): the
  /// generated Dockerfile lands at `images/<slug>/Dockerfile` — the
  /// `docker build` context the preset image (#852) builds from. Returns
  /// the context directory.
  ///
  /// The generated file is the app's artefact: it is regenerated from the
  /// descriptor + the recipes at every need and overwritten (the app-code
  /// contract, issue #145 — the descriptor is the user-owned source). The
  /// slug is the descriptor's name — the store validates it as a path-safe
  /// slug at create (#850), so the join never escapes the tier.
  static Future<Directory> materialize({
    required OrbBuildContext context,
    required Map<String, Object?> descriptor,
    bool Function(String pick)? satisfiable,
  }) async {
    final name = _descriptorName(descriptor);
    final dockerfile = generate(
      baseTag: context.expectedTag(),
      descriptor: descriptor,
      satisfiable: satisfiable,
    );
    final dir = context.presetContextDir(name);
    await dir.create(recursive: true);
    await File(joinUnderHome(dir.path, 'Dockerfile')).writeAsString(dockerfile);
    return dir;
  }

  /// A bare Debian package token (issue #891, spec §5.1): the descriptor's
  /// free apt packages are bare Debian tokens — no pins, options or
  /// metacharacters — the vocabulary of a Debian package name: a lowercase
  /// letter or digit first, then lowercase letters, digits, `+`, `.` or
  /// `-`. Anything else (`curl=8.5`, `-y`, a shell metacharacter) is a
  /// named refusal ([OrbPresetInvalidError]), never a token riding into the
  /// generated RUN's shell.
  static final RegExp _barePackageToken = RegExp(r'^[a-z0-9][a-z0-9+.-]*$');

  /// A free apt source line (issue #891, spec §5.1): the strict https
  /// `deb`/`deb-src` shape — the type, an https URI (host, optional path),
  /// then the suite and its components. Every token is free of shell
  /// metacharacters (the line rides into the generated RUN's echo
  /// verbatim): the charset is both apt-safe and shell-safe.
  static final RegExp _aptSourceLine = RegExp(
    r'^(deb|deb-src) https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~%+/-]*)*'
    r'( [A-Za-z0-9.-]+)+$',
  );

  /// The descriptor's preset name — the generated file's subject and the
  /// images-tier slug. A descriptor carrying no name is not a preset
  /// ([OrbPresetInvalidError], the store's family).
  static String _descriptorName(Map<String, Object?> descriptor) {
    final name = descriptor['name'];
    if (name is! String) {
      throw const OrbPresetInvalidError('the descriptor carries no name');
    }
    return name;
  }

  /// One list field of the descriptor — a pick field or a free apt
  /// addition (issues #850/#891): absent is an empty list (the field is
  /// optional); a field that is not a list of strings is an invalid
  /// descriptor ([OrbPresetInvalidError]) — never a silently dropped pick
  /// or addition.
  static List<String> _pickList(Map<String, Object?> descriptor, String key) {
    final value = descriptor[key];
    if (value == null) return const [];
    if (value is! List) {
      throw OrbPresetInvalidError(
        'the descriptor\'s "$key" field is not a '
        'list',
      );
    }
    final items = <String>[];
    for (final entry in value) {
      if (entry is! String) {
        throw OrbPresetInvalidError(
          'the descriptor\'s "$key" field carries a non-string entry',
        );
      }
      items.add(entry);
    }
    return items;
  }

  /// The pin [arg] resolves to for [entry] — the entry's own ARG
  /// ([OrbCatalogueEntry.arg]) resolves to [OrbCatalogueEntry.pin], a
  /// companion ARG to its companion pin: the Catalogue's Dart constants,
  /// the single source (ADR-0017 — the base Dockerfile carries no
  /// catalogue-entry ARGs). An ARG the entry's recipe pins that neither the
  /// entry nor its companions carries is an app bug, a [StateError], never
  /// a silently version-less ARG (the same rule [OrbCatalogue.resolved]
  /// answers).
  static String _pinOf(OrbCatalogueEntry entry, String arg) {
    if (arg == entry.arg) return entry.pin;
    final companion = entry.companions[arg];
    if (companion == null) {
      throw StateError(
        'catalogue entry ${entry.name}: the recipe pins "$arg" but the '
        'catalogue carries no pin for it',
      );
    }
    return companion;
  }

  /// The named refusal for a pick whose entry carries no install recipe
  /// (spec #846 §5.1): the recipe lands with the entry's recipe ticket —
  /// the base image carries mechanism only (ADR-0017), so no other carrier
  /// could answer the pick.
  static OrbPresetRecipeMissingError _recipeMissing(String pick) =>
      OrbPresetRecipeMissingError(
        pick,
        'the catalogue entry "$pick" carries no install recipe — its '
        'recipe lands with the entry\'s recipe ticket (the base carries '
        'mechanism only, ADR-0017)',
      );
}
