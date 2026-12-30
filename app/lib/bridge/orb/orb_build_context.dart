import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import '../../core/host/host_platform_adapter_selector.dart';
import 'orb_embedded.dart';

/// The app-embedded orb build context (spec §5.2, issue #92), materialized
/// on the host in the two-tier layout the preset system needs (issue #848,
/// spec #846), under the app-owned context root `~/.config/opencodebridge/
/// orb/`: `base/` — the mechanism base, the embedded Dockerfile + boot
/// scripts, the `docker build` context; `presets/` — the preset descriptor
/// files (issue #850); `images/<slug>/` — the generated per-preset contexts
/// (issues #851/#852). The preset tiers stay empty until the preset system
/// fills them. The image built from the base tier is the **mechanism base**
/// (issue #849, spec #846): `orb:base-<hash>` ([baseTagPrefix]), the image
/// every preset image builds `FROM`.
///
/// The app is a built binary — there is no OpenCodeBridge checkout on the
/// host — so the base tier's files ride in the binary ([OrbEmbedded]) and are
/// materialized at every startup, under two contracts (issue #145, see
/// [materialize]): the app's code (the boot scripts) follows the app and is
/// re-written from the embedded copy, the user's pins ([OrbEmbedded.pinnedFiles])
/// are create-if-missing and never overwritten. The on-disk base tier is the
/// single source of truth for image content *at build time*:
///
/// - an app upgrade never overwrites the user's pin edits, so the pinned
///   versions are under the user's control, never under the running app's;
/// - the tag derives from a content hash of the on-disk base tier, so the
///   image is in sync with the files by construction (no stale state);
/// - reset = the user deletes the files, and the next startup re-materializes
///   them from the embedded copy.
class OrbBuildContext {
  OrbBuildContext({Directory? dir, HostPlatformAdapter? host})
    : dir = dir ?? OrbBuildContext.hostDir(host);

  /// The app-owned context root on the host, `~/.config/opencodebridge/orb/`
  /// — the two-tier layout's root, the parent of [baseDir], [presetsDir] and
  /// [imagesDir] (issue #848); same "app-owned files" pattern as the tunnel's
  /// `cloudflared.yml` (ADR-0002). [host] is the host-platform adapter
  /// (issue #537) the home resolves through; when absent, the ambient adapter
  /// (issue #605, the #596 pattern) — never the raw `$HOME` env read. The
  /// join keeps the home's own separator (issue #545): a Windows profile
  /// joins with `\`, a POSIX home with `/`.
  static Directory hostDir([HostPlatformAdapter? host]) => Directory(
    joinUnderHome(
      (host ?? hostPlatformAdapter()).homeDirectory,
      '.config/opencodebridge/orb',
    ),
  );

  /// The context root on disk — the two-tier layout's root (issue #848).
  /// The `docker build` context is the base tier ([baseDir]), not the root.
  final Directory dir;

  /// The mechanism base tier — `base/` under [dir]: the embedded Dockerfile +
  /// boot scripts materialized by [materialize], and the `docker build`
  /// context the image is built from ([OrbImageBuilder] builds from here).
  /// [contentHash] hashes exactly these files — the tag tracks the built
  /// content, nothing else.
  Directory get baseDir => Directory(joinUnderHome(dir.path, 'base'));

  /// The preset tier — `presets/` under [dir]: the preset descriptor files
  /// (issue #850), the API-mutated user-owned artefacts. Empty until the
  /// preset system lands.
  Directory get presetsDir => Directory(joinUnderHome(dir.path, 'presets'));

  /// The generated-context tier — `images/` under [dir]: one generated
  /// per-preset context per preset slug (`images/<slug>/`, issues
  /// #851/#852). Empty until the preset system lands.
  Directory get imagesDir => Directory(joinUnderHome(dir.path, 'images'));

  /// The image tag prefix (spec §5.3): every orb image lives in the `orb`
  /// docker repo, so tags look like `orb:<tag body>`.
  static const String tagPrefix = 'orb:';

  /// The reserved base tag prefix (issue #849, spec #846): the mechanism
  /// base image is `orb:base-<hash>`. The `base` prefix is reserved — the
  /// preset slug validation (#850) rejects any slug starting with `base`, so
  /// a preset tag (`orb:<slug>-<hash>`, #852) can never collide with the
  /// base tag.
  static const String baseTagPrefix = '${tagPrefix}base-';

  /// How many leading hex characters of [contentHash] go into the tag.
  static const int tagHashLength = 12;

  /// The shape of a preset image tag (issue #852): `orb:<slug>-<hash>` —
  /// `<slug>` the preset's path-safe lowercase slug (#850's validation
  /// mirrored), `<hash>` the first [tagHashLength] hex characters of the
  /// generated context's content hash ([expectedPresetTag]).
  static final RegExp _presetTagShape = RegExp(
    '^$tagPrefix([a-z0-9][a-z0-9-]*)-[0-9a-f]{$tagHashLength}\$',
  );

  /// Materialize the embedded build context ([OrbEmbedded.files]) into the
  /// base tier ([baseDir]) of the two-tier layout (issue #848), creating
  /// [dir], [baseDir], [presetsDir] and [imagesDir] if they are missing.
  /// Safe to call at every startup.
  ///
  /// **Two classes of files, two contracts** (issue #145):
  ///
  /// - The **app's code** ([OrbEmbedded.files] minus [OrbEmbedded.pinnedFiles]
  ///   — here the entrypoint) is
  ///   re-written from the embedded copy on every startup. It is the
  ///   running app's artefact, not the user's: a copy left from an older
  ///   install is a stale binary the user never chose and cannot see. The
  ///   former create-if-missing froze the 2026-11-05 entrypoint forever
  ///   (60 lines, no `GH_CONFIG_DIR`), so every merged boot fix — #94's
  ///   services, #120's staged gh credentials, #149's shell probe —
  ///   silently never reached an orb, and the image stayed in sync with
  ///   that frozen file by construction.
  /// - The **user's pins** ([OrbEmbedded.pinnedFiles] — the Dockerfile)
  ///   stay **create-if-missing, never overwritten**: the ARG defaults are
  ///   the user's to edit, never the running app's. Reset = delete a file;
  ///   the next startup re-materializes the embedded copy.
  ///
  /// An app rewritten file whose on-disk bytes are the embedded ones writes
  /// nothing, so the tag (and the image) is stable across startups.
  Future<void> materialize() async {
    await dir.create(recursive: true);
    // The two-tier layout (issue #848): the preset tiers are created empty —
    // the descriptors (#850) and the generated per-preset contexts (#851)
    // fill them when the preset system lands; nothing builds differently
    // until then.
    await baseDir.create(recursive: true);
    await presetsDir.create(recursive: true);
    await imagesDir.create(recursive: true);
    for (final entry in OrbEmbedded.files.entries) {
      final file = File(joinUnderHome(baseDir.path, entry.key));
      if (OrbEmbedded.pinnedFiles.contains(entry.key)) {
        // The user's pins: the on-disk copy wins.
        if (file.existsSync()) continue;
      } else if (file.existsSync() && file.readAsStringSync() == entry.value) {
        // The app's code, already current: keep the bytes (and mtime) as they
        // are, so the content hash is the same.
        continue;
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(entry.value);
    }
  }

  /// The expected image tag for what is on disk right now (spec §5.3,
  /// issue #849): `orb:base-<hash>` — the mechanism base image's tag —
  /// `<hash>` the first [tagHashLength] hex characters of [contentHash].
  /// The bridge computes the *expected tag* without comparing anything —
  /// the image is missing or it is not.
  String expectedTag() {
    final hash = contentHash();
    return '$baseTagPrefix${hash.substring(0, tagHashLength)}';
  }

  /// The expected image tag for the preset image of [slug] (spec #846,
  /// issue #852): `orb:<slug>-<hash>` — `<hash>` the first
  /// [tagHashLength] hex characters of the SHA-256 content hash of the
  /// preset's generated context ([presetContextDir], issue #851's
  /// materialization). The tag tracks the generated context's content — the
  /// descriptor's composition and the base tag its `FROM` line carries — so
  /// the preset image is in sync with its context by construction, exactly
  /// like [expectedTag] tracks the base tier. The single `orb` docker repo
  /// ([tagPrefix]); the `base` prefix stays reserved (#849/#850), so a
  /// preset tag can never collide with the base tag.
  String expectedPresetTag(String slug) {
    final hash = _presetContentHash(slug);
    return '$tagPrefix$slug-${hash.substring(0, tagHashLength)}';
  }

  /// The preset slug a recorded image tag names — the inverse of
  /// [expectedPresetTag] (spec #846, issue #878): a preset tag is
  /// `orb:<slug>-<hash>` (issue #852) and the slug IS the preset's
  /// immutable name (#850: the descriptor filename, the reference key).
  /// Returns `null` for a tag that names no preset — the mechanism base's
  /// tag (`orb:base-<hash>`, the reserved [baseTagPrefix] vocabulary,
  /// #849) and any shape outside [_presetTagShape]: the per-orb update
  /// resolves its own provenance through this (issue #878), and a tag
  /// naming no preset carries nothing to resolve against the preset tier.
  static String? presetSlugOf(String tag) {
    final slug = _presetTagShape.firstMatch(tag)?.group(1);
    // The reserved `base` prefix (#849/#850): the base tag's vocabulary —
    // a slug starting with it is never a preset name, so such a tag names
    // no preset (the base tag itself included: `orb:base-<hash>` parses
    // to the slug `base`).
    if (slug == null || slug.startsWith('base')) return null;
    return slug;
  }

  /// The generated context directory for [slug] — `images/<slug>/` under
  /// [imagesDir] (issue #848's two-tier layout): [OrbPresetDockerfile.
  /// materialize]'s target (issue #851), the `docker build` context the
  /// preset image builds from (issue #852).
  Directory presetContextDir(String slug) =>
      Directory(joinUnderHome(imagesDir.path, slug));

  /// The SHA-256 hex digest over the on-disk build context — the base tier
  /// ([baseDir], what `docker build` sees; spec §5.3): every file under
  /// [baseDir], recursively, in relative-path order, each contributing its
  /// relative path, a NUL, and its raw bytes. The digest tracks *content*, so
  /// an edit to any file (e.g. the user bumping a pin) changes the tag — and
  /// a build for the new tag leaves the existing image untouched. Files
  /// outside the base tier (the preset tiers, issue #848) are not part of the
  /// built image, so they never move the tag.
  String contentHash() => _hashDirectory(baseDir);

  /// The SHA-256 hex digest over [slug]'s generated context — every file
  /// under [presetContextDir], by the same rule as [contentHash]: the
  /// digest tracks the generated Dockerfile's content (issue #851's
  /// artefact), so a composition edit or a base-tag move changes the
  /// preset tag with it (issue #852).
  String _presetContentHash(String slug) =>
      _hashDirectory(presetContextDir(slug));

  /// The SHA-256 hex digest over every file under [scope], recursively, in
  /// relative-path order — each contributing its relative path, a NUL, its
  /// raw bytes, and a NUL (the rule [contentHash] and [_presetContentHash]
  /// share): the digest tracks *content*, so an edit under [scope] changes
  /// the tag derived from it.
  String _hashDirectory(Directory scope) {
    final files = _files(scope);
    final root = scope.path;
    final bytes = BytesBuilder(copy: false);
    for (final file in files) {
      final relative = file.path.substring(root.length + 1);
      bytes.add(utf8.encode(relative));
      bytes.add(const [0]);
      bytes.add(file.readAsBytesSync());
      bytes.add(const [0]);
    }
    return sha256.convert(bytes.takeBytes()).toString();
  }

  /// Every file under [scope], recursively, in relative-path order (a dir
  /// that is not there yet is simply empty).
  List<File> _files(Directory scope) {
    if (!scope.existsSync()) return const [];
    final files = [
      for (final entity in scope.listSync(recursive: true, followLinks: false))
        if (entity is File) entity,
    ];
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }
}
