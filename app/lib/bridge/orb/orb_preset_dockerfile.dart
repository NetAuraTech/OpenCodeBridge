/// The generated preset Dockerfile (spec #846, issue #851): a preset's
/// Dockerfile is **generated** from its descriptor plus the Catalogue's
/// recipes ([OrbCatalogueRecipes]) — `FROM` the shared mechanism base
/// ([OrbBuildContext.baseTagPrefix], the `orb:base-<hash>` image every
/// preset image builds on), one layer per Catalogue pick (the node recipe
/// first), the pinned version as a build ARG, and build-time pin
/// enforcement that fails the build when the produced version drifts from
/// the pin.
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
/// The descriptor's free apt packages and sources are **not** consumed
/// here: their content rules (bare Debian tokens, the https `deb` shape —
/// the build is the trust arbiter) ride with the build that consumes them
/// (issue #850's contract), and the apt layer lands with that ticket. What
/// this module generates is the Catalogue composition: the pick layers,
/// the pin ARGs, the enforcement.
library;

import 'dart:io';

import '../../core/host/host_path_join.dart';
import 'orb_build_context.dart';
import 'orb_catalogue.dart';
import 'orb_catalogue_recipes.dart';
import 'orb_embedded.dart';
import 'orb_preset_store.dart';

/// A Catalogue pick the app carries no install recipe for yet (issue
/// #851): the descriptor picked an entry the Catalogue carries (#847) but
/// the app ships no mechanism for — generation refuses with the pick named
/// rather than silently dropping the layer (the image would carry a pick
/// it does not install). The recipe lands with the entry's recipe ticket
/// (go's landed with #858; php's is still ahead); the refusal lifts with
/// it.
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
  /// carry the Catalogue's resolved pin (the embedded Dockerfile's ARG
  /// defaults, issue #354's single source), and the enforcement RUN fails
  /// the build when a produced version drifts from its pin (spec §5.1).
  ///
  /// A pick the Catalogue does not carry is [OrbToolchainUnknownError]; a
  /// pick whose entry carries no recipe yet is
  /// [OrbPresetRecipeMissingError]; a descriptor whose pick field is
  /// malformed is [OrbPresetInvalidError] — the descriptor store's family
  /// (issue #850), never a silently wrong Dockerfile.
  static String generate({
    required String baseTag,
    required Map<String, Object?> descriptor,
  }) {
    final name = _descriptorName(descriptor);
    final toolchains = _pickList(descriptor, 'toolchains');
    final services = _pickList(descriptor, 'services');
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

    // One layer per Catalogue pick, in the Catalogue's order — the
    // toolchains first, then the services (the node recipe first, #851).
    final recipes = <OrbCatalogueRecipe>[];
    for (final entry in OrbCatalogue.entries) {
      if (!picks.contains(entry.name)) continue;
      final recipe = OrbCatalogueRecipes.recipeFor(entry.name);
      if (recipe == null) {
        throw OrbPresetRecipeMissingError(
          entry.name,
          'the catalogue entry "${entry.name}" carries no install recipe '
          'yet — its recipe lands with the entry\'s recipe ticket',
        );
      }
      recipes.add(recipe);
    }

    final pins = _pins();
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
    if (recipes.isEmpty) return buffer.toString();

    buffer.writeln();
    buffer.writeln(
      '# The pinned versions (the catalogue\'s current pins — the descriptor '
      'never',
    );
    buffer.writeln(
      '# freezes a version; the build installs the catalogue\'s pin, '
      'spec #846).',
    );
    for (final recipe in recipes) {
      for (final arg in recipe.args) {
        buffer.writeln('ARG $arg=${_pin(pins, arg)}');
      }
    }
    for (final recipe in recipes) {
      buffer.writeln();
      buffer.writeln('# --- ${recipe.comment} ---');
      buffer.writeln(recipe.install);
    }

    // Build-time pin enforcement (spec §5.1): the produced version is
    // grepped against its pin — a drift fails the build here rather than
    // shipping a drifted image (the shipped image's idiom).
    final checks = [for (final recipe in recipes) ...recipe.enforce];
    buffer.writeln();
    buffer.writeln(
      '# Enforce the pins at build time (spec §5.1): if a produced version '
      'drifts',
    );
    buffer.writeln(
      '# from its pin, the build fails here rather than shipping a drifted '
      'image.',
    );
    buffer.writeln('RUN set -eux; \\');
    for (var i = 0; i < checks.length; i++) {
      // The shipped image's idiom: every check ends `; \` (the continuation)
      // except the last, which ends `;`.
      final tail = i == checks.length - 1 ? ';' : '; \\';
      buffer.writeln('    ${checks[i]}$tail');
    }
    return buffer.toString();
  }

  /// The toolchain pins the preset's image installs (issue #853, spec
  /// #846): the same `ARG=version` wire shape [OrbEmbedded.toolchain]
  /// answers — one line per pinned ARG of every Catalogue pick the
  /// descriptor carries, in the Catalogue's order — so the spawn answer
  /// stamps the preset's resolved pins instead of the embedded image's
  /// when an image is used. The pins resolve from the embedded Dockerfile's
  /// ARG defaults (issue #354's single source), the same parse [generate]
  /// rides: a pin that moves in the image definition moves the stamp with
  /// it (never a prose copy).
  static List<String> toolchainPins(Map<String, Object?> descriptor) {
    final picks = <String>{
      ..._pickList(descriptor, 'toolchains'),
      ..._pickList(descriptor, 'services'),
    };
    final pins = _pins();
    final lines = <String>[];
    // The Catalogue's order — the same order [generate] emits the layers.
    for (final entry in OrbCatalogue.entries) {
      if (!picks.contains(entry.name)) continue;
      final recipe = OrbCatalogueRecipes.recipeFor(entry.name);
      // A pick the app carries no recipe for cannot reach here: the
      // descriptor's image is ensured (generated) before the create, and
      // [generate] refuses a recipe-less pick — the skip is the defensive
      // twin of that refusal, never a silently version-less line.
      if (recipe == null) continue;
      for (final arg in recipe.args) {
        lines.add('$arg=${_pin(pins, arg)}');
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
  }) async {
    final name = _descriptorName(descriptor);
    final dockerfile = generate(
      baseTag: context.expectedTag(),
      descriptor: descriptor,
    );
    final dir = context.presetContextDir(name);
    await dir.create(recursive: true);
    await File(joinUnderHome(dir.path, 'Dockerfile')).writeAsString(dockerfile);
    return dir;
  }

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

  /// One pick field of the descriptor: absent is an empty list (the field
  /// is optional, issue #850); a field that is not a list of strings is an
  /// invalid descriptor ([OrbPresetInvalidError]) — never a silently
  /// dropped pick.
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

  /// The Dockerfile ARG defaults, parsed once — the single source of truth
  /// (issue #354), the same parse [OrbCatalogue.resolved] rides: a pin
  /// that moves in the image definition moves the generated ARG with it.
  static Map<String, String> _pins() {
    final pins = <String, String>{};
    for (final line in OrbEmbedded.toolchain) {
      final split = line.indexOf('=');
      pins[line.substring(0, split)] = line.substring(split + 1);
    }
    return pins;
  }

  /// The pin [arg] resolves to — the embedded Dockerfile always carries
  /// every recipe ARG (the v1 recipes ship in it); a missing one is an app
  /// bug, a [StateError], never a silently version-less ARG (the same rule
  /// [OrbCatalogue.resolved] answers).
  static String _pin(Map<String, String> pins, String arg) {
    final version = pins[arg];
    if (version == null) {
      throw StateError(
        'the embedded Dockerfile carries no $arg default — the recipe pin '
        'cannot resolve',
      );
    }
    return version;
  }
}
