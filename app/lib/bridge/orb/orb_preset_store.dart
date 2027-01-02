/// The image-preset descriptor store (spec #846, issue #850): the preset
/// tier of the app-owned config dir ([OrbBuildContext.presetsDir]) — one
/// descriptor file per preset, the name the filename — mutated **only**
/// through this store: the bridge HTTP API is the one boundary (ADR-0001/
/// ADR-0010), the UI and the agent tool thin clients of it.
///
/// A preset is a catalogue-composed description (GLOSSARY: Image preset):
/// toolchain and service picks from the app's Catalogue ([OrbCatalogue]),
/// plus free apt packages and apt sources. [OrbPresetStore.create] validates
/// the whole descriptor — the name (globally-unique, path-safe lowercase
/// slug, ≤64 chars, the `base` prefix reserved for the base tag) and the
/// picks (an entry the catalogue does not carry is refused, an entry in the
/// wrong catalogue-kind field with it, a pick the app carries no install
/// recipe for is refused with the generator's named reason — issue #907,
/// narrowed to recipe-only by #910) — and writes atomically: a sibling
/// staging file renamed over the target (the staging contract,
/// issue #418), so a reader mid-write sees either no descriptor or the
/// complete one, never a torn file. [OrbPresetStore.list] answers the stored
/// presets by name; [OrbPresetStore.edit] (issue #864) replaces a stored
/// descriptor in full — the name the immutable reference key, no rename —
/// and [OrbPresetStore.delete] (issue #864) removes one, succeeding while
/// referenced (the image-default references stay stored; the answer warns);
/// a file in the tier that is not a parseable descriptor
/// named after its preset is not a preset (the tier is API-mutated; a file
/// that got there any other way is not the store's).
///
/// [OrbPresetStore.validateDescriptor] applies the pick rule to a row the
/// store did not itself validate (issue #907): the image-default set
/// surface resolves a reference through [OrbPresetStore.require], which
/// answers the stored row as-is, so the check runs on it before the
/// reference binds — one rule, the same reason the generator and the
/// create/bind validation refuse.
///
/// The failure family is the orb domain's named errors (the
/// [OrbRefusalError]/[OrbImageBuildError] pattern): [OrbPresetNameTakenError],
/// [OrbPresetInvalidError], [OrbToolchainUnknownError],
/// [OrbPresetNotFoundError], [OrbPresetRecipeMissingError] — the HTTP
/// surface renders each with its named error (issue #850's `preset_name_taken`,
/// `invalid_preset`, `toolchain_unknown`, `preset_not_found`; #907's
/// `preset_recipe_missing`).
library;

import 'dart:convert';
import 'dart:io';

import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import 'orb_build_context.dart';
import 'orb_catalogue.dart';
import 'orb_preset_dockerfile.dart';

/// The preset name is already taken (issue #850): the name is the globally
/// unique reference key — the descriptor filename — and a create against an
/// existing descriptor is refused, never an overwrite (edit — issue #864 —
/// is a full replacement with no rename: it replaces the descriptor under
/// its own name, never creating one under another).
class OrbPresetNameTakenError implements Exception {
  const OrbPresetNameTakenError(this.name);

  /// The taken preset name.
  final String name;

  @override
  String toString() => 'OrbPresetNameTakenError($name)';
}

/// No preset with the name exists (issue #850): the edit/delete surface's
/// refusal. The create/list endpoints never raise it — it joins the family
/// now so the named error exists once, for the endpoints that resolve a
/// preset by name.
class OrbPresetNotFoundError implements Exception {
  const OrbPresetNotFoundError(this.name);

  /// The missing preset name.
  final String name;

  @override
  String toString() => 'OrbPresetNotFoundError($name)';
}

/// The preset descriptor is invalid (issue #850): [message] carries the
/// clear reason for the app/tool — the name is not a valid slug, a pick sits
/// in the wrong catalogue-kind field — the same code+details shape the orb
/// refusal family answers (400 `invalid_preset`).
class OrbPresetInvalidError implements Exception {
  const OrbPresetInvalidError(this.message);

  /// The clear message for the app.
  final String message;

  @override
  String toString() => 'OrbPresetInvalidError($message)';
}

/// A pick is outside the catalogue (issue #850): the descriptor picked a
/// name the Catalogue ([OrbCatalogue]) does not carry. [pick] is the name
/// that was picked; [message] the clear reason — the endpoint answers 400
/// `toolchain_unknown` with both.
class OrbToolchainUnknownError implements Exception {
  const OrbToolchainUnknownError(this.pick, this.message);

  /// The catalogue-unknown pick.
  final String pick;

  /// The clear message for the app.
  final String message;

  @override
  String toString() => 'OrbToolchainUnknownError($pick)';
}

/// The image-preset descriptor store (spec #846, issue #850): descriptor
/// files under the app-owned config dir's preset tier, one per preset, the
/// name the filename. The store is the only writer — the bridge HTTP API is
/// the one boundary, and this module is what sits behind it.
class OrbPresetStore {
  OrbPresetStore({
    required this.dir,
    bool Function(String pick)? pickSatisfiable,
  }) : _pickSatisfiable = pickSatisfiable ?? OrbCatalogue.isSatisfiable;

  /// The preset tier — the descriptor files' directory: every descriptor
  /// lives directly under it, named after its preset (issue #848's
  /// two-tier layout's `presets/`).
  final Directory dir;

  /// The satisfiability oracle (issue #907, narrowed to recipe-only by
  /// #910 / ADR-0017): whether a pick resolves — the app ships an install
  /// recipe for the entry ([OrbCatalogue.isSatisfiable]); the base image
  /// carries mechanism only, so the recipe is the whole rule. The seam
  /// replaces it: a tightening seam is the tests' route to the refusal (the
  /// real oracle already refuses the recipe-less entries).
  final bool Function(String pick) _pickSatisfiable;

  /// The host store: the preset tier of the app-owned config dir
  /// (`~/.config/opencodebridge/orb/presets/`, issue #848's two-tier
  /// layout). [host] is the host-platform adapter (issue #537) the home
  /// resolves through; when absent, the ambient adapter (issue #605, the
  /// #596 pattern) — never the raw `$HOME` env read.
  factory OrbPresetStore.host([HostPlatformAdapter? host]) =>
      OrbPresetStore(dir: OrbBuildContext(host: host).presetsDir);

  /// The slug a preset name must be (issue #850): a lowercase letter or
  /// digit first, then lowercase letters, digits or hyphens — path-safe on
  /// every host (no separator, no dot, no metacharacter), so the name is
  /// the descriptor filename with nothing to escape.
  static final RegExp _slug = RegExp(r'^[a-z0-9][a-z0-9-]*$');

  /// The name's maximum length (issue #850): the descriptor stays a sane
  /// path segment.
  static const int maxNameLength = 64;

  /// The reserved prefix (spec #846): the base tag's vocabulary — a preset
  /// slug starting with `base` is refused, so a preset name can never be
  /// confused with the base image's tag.
  static const String reservedPrefix = 'base';

  /// The descriptor serializer: the stored file and the create's answer are
  /// the same JSON, indented so the descriptor stays a readable user-owned
  /// artefact (the on-disk file is inspectable — the spec's file-as-config
  /// philosophy).
  static final JsonEncoder _encoder = JsonEncoder.withIndent('  ');

  /// The per-instance sequence for the staging file names [_writeAtomic]
  /// creates (a crash mid-write never collides with a concurrent instance's
  /// staging file — issue #418's contract).
  int _tempSequence = 0;

  /// Create the preset [name]: validates the whole descriptor (the slug,
  /// the catalogue picks), refuses a name the tier already holds, and writes
  /// the descriptor atomically. Returns the stored row — the same JSON the
  /// descriptor file holds (name, picks, packages, sources).
  ///
  /// The picks are catalogue names ([OrbCatalogue]): every [toolchains]
  /// entry must be a catalogue toolchain and every [services] entry a
  /// catalogue service; a name the catalogue does not carry raises
  /// [OrbToolchainUnknownError], a catalogue entry in the wrong field raises
  /// [OrbPresetInvalidError], and a pick the app carries no install recipe
  /// for raises [OrbPresetRecipeMissingError] (issue #907, narrowed to
  /// recipe-only by #910 — the same reason the generator refuses, so a
  /// descriptor never stores a pick no image could satisfy). [packages] and
  /// [sources] are the user's free
  /// additions outside the catalogue (GLOSSARY: Catalogue) — stored as
  /// given; their content rules (bare Debian tokens, the https `deb` shape)
  /// ride with the build that consumes them.
  Future<Map<String, Object?>> create({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    _validateName(name);
    _validatePicks(toolchains, services);
    final file = _descriptorFile(name);
    if (file.existsSync()) {
      throw OrbPresetNameTakenError(name);
    }
    final row = <String, Object?>{
      'name': name,
      'toolchains': toolchains,
      'services': services,
      'packages': packages,
      'sources': sources,
    };
    await _writeAtomic(file, '${_encoder.convert(row)}\n');
    return row;
  }

  /// Every stored preset, by name order. A file that is not a descriptor
  /// named after its preset is skipped — the tier holds the store's
  /// descriptors, nothing else.
  Future<List<Map<String, Object?>>> list() async {
    if (!dir.existsSync()) return const [];
    final rows = <Map<String, Object?>>[];
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final row = _readDescriptor(entity);
      if (row != null) rows.add(row);
    }
    rows.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    return rows;
  }

  /// The descriptor stored for [name] — the resolve-by-name the family's
  /// named error anticipated (issue #850: [OrbPresetNotFoundError] "joins
  /// the family now so the named error exists once, for the endpoints that
  /// resolve a preset by name"): the image-default set surface (issue #855)
  /// resolves its reference through it, so a default can never point at a
  /// preset the tier does not carry.
  ///
  /// A name that is not a stored preset raises [OrbPresetNotFoundError] —
  /// a malformed slug, the reserved `base` prefix, an over-long name, a
  /// missing file, or a file that is not a descriptor named after itself
  /// (the [list] semantics: such a file is not a preset) — the HTTP surface
  /// answers the family's named 404 `preset_not_found`. The malformed-name
  /// guard keeps the resolution path-safe: a name that could never be a
  /// descriptor filename never reaches the filesystem.
  Future<Map<String, Object?>> require(String name) async {
    if (name.isEmpty ||
        name.length > maxNameLength ||
        !_slug.hasMatch(name) ||
        name.startsWith(reservedPrefix)) {
      throw OrbPresetNotFoundError(name);
    }
    final file = _descriptorFile(name);
    final row = file.existsSync() ? _readDescriptor(file) : null;
    if (row == null) {
      throw OrbPresetNotFoundError(name);
    }
    return row;
  }

  /// Replace the descriptor stored for [name] in full (spec #846, issue
  /// #864): the name is the immutable reference key — an edit never
  /// renames. The resolve-by-name gate runs first ([require]): an unknown,
  /// malformed or reserved name is the family's named 404, and edit never
  /// creates. The whole row is then replaced — no merge: a pick field the
  /// edit does not carry becomes an empty list (the descriptor is what the
  /// edit says it is), and the written row carries the key's name (the
  /// descriptor file stays named after it). The picks validate against the
  /// Catalogue exactly as [create]'s do; the write is atomic (the same
  /// staging contract), so a reader mid-edit sees the previous descriptor
  /// or the new one, never a torn file. Returns the replaced row — the
  /// same JSON the descriptor file holds.
  ///
  /// An edit changes the descriptor only: running orbs keep their image
  /// (spec #846). The image build itself is the mutation surface's concern
  /// — the preset endpoints kick it in the background on create and edit
  /// (issue #935), and the lazy path (the next spawn that needs it) remains
  /// the safety net.
  Future<Map<String, Object?>> edit({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    // The gate every edit rides: the preset must exist under its name.
    await require(name);
    _validatePicks(toolchains, services);
    final row = <String, Object?>{
      'name': name,
      'toolchains': toolchains,
      'services': services,
      'packages': packages,
      'sources': sources,
    };
    await _writeAtomic(_descriptorFile(name), '${_encoder.convert(row)}\n');
    return row;
  }

  /// Delete the descriptor stored for [name] (spec #846, issue #864): the
  /// resolve-by-name gate runs first ([require] — an unknown, malformed or
  /// reserved name is the family's named 404), then the descriptor file is
  /// removed. The delete succeeds while the preset is **referenced**: the
  /// image-default references stay stored (the store keeps references —
  /// [OrbImageDefaultStore.usedBy] answers them), and the consumer-side
  /// fallout is the referencing tickets': a spawn that falls back to a
  /// deleted default refuses with the family's named `preset_not_found`,
  /// built orbs keep their image, and their update refuses with a named
  /// reason.
  Future<void> delete(String name) async {
    await require(name);
    final file = _descriptorFile(name);
    if (file.existsSync()) {
      await file.delete();
    }
  }

  /// The descriptor file for [name]: the name is the filename (issue #850 —
  /// the validated slug is path-safe, so nothing escapes the tier).
  File _descriptorFile(String name) => File(joinUnderHome(dir.path, name));

  /// The slug validation (issue #850): non-empty, ≤ [maxNameLength], the
  /// `^[a-z0-9][a-z0-9-]*$` slug, and no [reservedPrefix] start. Every
  /// failure is an [OrbPresetInvalidError] carrying the reason.
  void _validateName(String name) {
    if (name.isEmpty) {
      throw const OrbPresetInvalidError('the preset name is empty');
    }
    if (name.length > maxNameLength) {
      throw OrbPresetInvalidError(
        'the preset name is longer than $maxNameLength characters',
      );
    }
    if (!_slug.hasMatch(name)) {
      // Issue #915: the regex is the contract, never the message — the
      // refusal states the rule in words, not the raw pattern.
      throw const OrbPresetInvalidError(
        'the preset name must start with a lowercase letter or a digit and '
        'contain only lowercase letters, digits and dashes — no capitals, '
        'no spaces, no other characters',
      );
    }
    if (name.startsWith(reservedPrefix)) {
      throw const OrbPresetInvalidError(
        'the "base" prefix is reserved for the base tag',
      );
    }
  }

  /// The catalogue validation (issue #850, extended by #907, narrowed by
  /// #910): every pick against the Catalogue ([OrbCatalogue]) — the app's
  /// installable entries, the only vocabulary a preset picks from — and
  /// against the recipe rule ([_validateSatisfiable]): a pick the app
  /// carries no install recipe for is refused with the generator's named
  /// reason.
  void _validatePicks(List<String> toolchains, List<String> services) {
    final catalogue = {
      for (final entry in OrbCatalogue.entries) entry.name: entry,
    };
    for (final pick in toolchains) {
      _validatePick(pick, OrbCatalogueKind.toolchain, catalogue);
      _validateSatisfiable(pick);
    }
    for (final pick in services) {
      _validatePick(pick, OrbCatalogueKind.service, catalogue);
      _validateSatisfiable(pick);
    }
  }

  /// Validate a resolved descriptor's picks (issue #907, narrowed by
  /// #910): the rule [create]/[edit]'s validation applies to a row the
  /// store did not itself validate — the resolve-by-name surface
  /// ([require]) answers the stored row as-is, so the image-default set
  /// surface runs the check before the reference binds. A malformed pick
  /// field raises [OrbPresetInvalidError] (the generator's pick-list rule,
  /// mirrored in [_pickField]), a pick outside the catalogue
  /// [OrbToolchainUnknownError], a pick in the wrong kind field
  /// [OrbPresetInvalidError], a pick the app carries no install recipe for
  /// [OrbPresetRecipeMissingError] — one rule, the same reason the
  /// generator and the create/bind validation refuse.
  void validateDescriptor(Map<String, Object?> descriptor) {
    final catalogue = {
      for (final entry in OrbCatalogue.entries) entry.name: entry,
    };
    for (final pick in _pickField(descriptor, 'toolchains')) {
      _validatePick(pick, OrbCatalogueKind.toolchain, catalogue);
      _validateSatisfiable(pick);
    }
    for (final pick in _pickField(descriptor, 'services')) {
      _validatePick(pick, OrbCatalogueKind.service, catalogue);
      _validateSatisfiable(pick);
    }
  }

  /// The satisfiability check (issue #907, narrowed to recipe-only by
  /// #910 / ADR-0017): the pick resolves only when the app ships an
  /// install recipe for the entry ([OrbCatalogueRecipes]) — the base image
  /// carries mechanism only, so there is no other carrier — the same rule
  /// [OrbPresetDockerfile.generate] applies at generation, refused here
  /// with the generator's named reason so a descriptor can never store a
  /// pick no image could ever satisfy.
  void _validateSatisfiable(String pick) {
    if (_pickSatisfiable(pick)) return;
    throw OrbPresetRecipeMissingError(
      pick,
      'the catalogue entry "$pick" carries no install recipe — its recipe '
      'lands with the entry\'s recipe ticket (the base carries mechanism '
      'only, ADR-0017)',
    );
  }

  /// One pick against the catalogue: a name the catalogue does not carry is
  /// [OrbToolchainUnknownError]; a catalogue entry of the other kind is an
  /// [OrbPresetInvalidError] (it belongs in the other field).
  void _validatePick(
    String pick,
    OrbCatalogueKind kind,
    Map<String, OrbCatalogueEntry> catalogue,
  ) {
    final entry = catalogue[pick];
    if (entry == null) {
      throw OrbToolchainUnknownError(pick, 'the catalogue carries no "$pick"');
    }
    if (entry.kind != kind) {
      throw OrbPresetInvalidError(
        '"$pick" is a ${entry.kind.wire}, not a ${kind.wire}',
      );
    }
  }

  /// One list field of the descriptor row — the generator's pick-list rule
  /// (issue #850, mirrored for the row-shaped [validateDescriptor]):
  /// absent is an empty list (the field is optional); a field that is not
  /// a list of strings is an invalid descriptor ([OrbPresetInvalidError]) —
  /// never a silently dropped pick.
  static List<String> _pickField(Map<String, Object?> descriptor, String key) {
    final value = descriptor[key];
    if (value == null) return const [];
    if (value is! List) {
      throw OrbPresetInvalidError(
        'the descriptor\'s "$key" field is not a list',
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

  /// The descriptor row [file] holds, or `null` when it is not one: the file
  /// must parse as a JSON object carrying a string `name` that matches the
  /// filename — the name is the reference key and the filename, so a file
  /// holding another name is not an addressable preset (and neither is a
  /// staging file a crashed write left behind).
  Map<String, Object?>? _readDescriptor(File file) {
    final Object? decoded;
    try {
      decoded = jsonDecode(file.readAsStringSync());
    } on FormatException {
      return null; // Not a descriptor: not a preset.
    }
    if (decoded is! Map<String, Object?>) return null;
    if (decoded['name'] is! String) return null;
    if (hostPathBasename(file.path) != decoded['name']) return null;
    return decoded;
  }

  /// The atomic write (issue #850, the staging contract of issue
  /// #418): the content is staged in a sibling temp file and moved over the
  /// target with a single rename, so a synchronous reader mid-write always
  /// sees either the previous state or the new descriptor — never a torn
  /// file. The staging file is removed best-effort after a failed write (the
  /// delete never masks the original error).
  Future<void> _writeAtomic(File file, String contents) async {
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    final temp = File('${file.path}.preset-tmp.$pid.${_tempSequence++}');
    try {
      await temp.writeAsString(contents);
      await temp.rename(file.path);
    } on Object {
      await _deleteQuietly(temp);
      rethrow;
    }
  }

  /// Best-effort removal of a staging file after a failed write: the delete
  /// is swallowed so it can never mask the original error (issue #418's
  /// contract).
  static Future<void> _deleteQuietly(File temp) async {
    try {
      if (temp.existsSync()) {
        await temp.delete();
      }
    } catch (_) {
      // A leftover staging file is harmless: the original error is rethrown.
    }
  }
}
