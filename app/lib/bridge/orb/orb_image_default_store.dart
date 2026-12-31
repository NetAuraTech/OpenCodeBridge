/// The per-project image-default store (spec #846, issue #855): the image
/// preset each project falls back to when a spawn names none (GLOSSARY:
/// Image default) — a **preset-name reference**, set and read through the
/// bridge HTTP API only (the One boundary, ADR-0001/ADR-0010): the UI
/// wizard and the agent tooling are thin clients of it.
///
/// **Where it lives**: the app-owned state file
/// `~/.config/opencodebridge/image-defaults.json` — the bridge's
/// persisted-state convention: the same app-owned area and file pattern as
/// `afk.json`, `tasks.json` and `session-order.json` (ADR-0002), a flat
/// JSON object mapping the project id to the stored preset name. It is
/// deliberately **not** part of the orb build-context root
/// (`~/.config/opencodebridge/orb/`, issue #848's two-tier layout): that
/// root's tiers are image artefacts (the mechanism base, the preset
/// descriptors, the generated per-preset contexts), while the image default
/// is project state — the reference a project carries, read by the spawn
/// fallback and the invitation, never baked into an image.
///
/// The map is keyed on the project id — the service's project identity, the
/// `ocb.project` vocabulary (spec §1.4: "Project" is the checkout the bridge
/// knows, so two checkouts of one repo are two projects and two defaults) —
/// so a default follows the checkout it was set for.
///
/// Reads are tolerant, the app-owned-file convention: a missing file reads
/// empty (no project has a default — the invitation state), a corrupt or
/// non-object file degrades to empty, never a throw. Writes are serialized
/// and atomic (issue #418's contract, the AFK store's pattern): every
/// mutator runs its whole read-modify-write under a single write lock — the
/// map is loaded, mutated, and written only after the previous write has
/// landed — and the write itself stages a sibling temp file renamed over
/// the target, so a reader mid-write always sees the complete previous map
/// or the complete new one, never a torn file.
///
/// The store keeps references only — it never validates a preset itself:
/// the set surface resolves the name against the preset tier
/// ([OrbPresetStore.require]) before storing it, an unknown name answering
/// the family's named `preset_not_found`. A reference whose preset was
/// later deleted stays stored; the consumer-side fallout (the invitation,
/// the update refusal) is the referencing tickets'.
library;

import 'dart:convert';
import 'dart:io';

import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import '../../core/host/host_platform_adapter_selector.dart';

/// The per-project image-default store: the `project id -> preset name`
/// map in the app-owned state file, the image-default endpoints' one
/// boundary behind the bridge HTTP API.
class OrbImageDefaultStore {
  OrbImageDefaultStore({File? file, HostPlatformAdapter? host})
    : file = file ?? OrbImageDefaultStore.host(host);

  /// The app-owned image-defaults file.
  final File file;

  /// The future chain serializing every write (issue #418): each
  /// read-modify-write — the map load, the mutation, the file write — runs
  /// only after the previous write has fully landed, so two overlapping
  /// writers never interleave and no stale map is ever written over a newer
  /// one. Readers stay unserialized: they read the file directly, and the
  /// atomic replace in [_write] guarantees they always see a complete file.
  Future<void> _writeChain = Future<void>.value();

  /// The per-instance sequence for the staging file names [_write] creates
  /// (a crash mid-write must never collide with a concurrent instance's
  /// staging file — the AFK store's pattern, issue #418).
  int _tempSequence = 0;

  /// The host path: `<home>/.config/opencodebridge/image-defaults.json`,
  /// where the home resolves through the host-platform adapter (issue #537):
  /// `$HOME` on Linux, the user profile (`C:\Users\…`) on Windows — the
  /// app-owned state keeps the same relative shape on both hosts, joined
  /// with the home's own separator (issue #545). [host] is the
  /// host-platform adapter; when absent, the ambient adapter (issue #605,
  /// the #596 pattern) — never the raw `$HOME` env read.
  static File host([HostPlatformAdapter? host]) => File(
    joinUnderHome(
      (host ?? hostPlatformAdapter()).homeDirectory,
      '.config/opencodebridge/image-defaults.json',
    ),
  );

  /// The image default stored for [projectId] — the preset name — or `null`
  /// when the project has none (the invitation state: a project without a
  /// default shows the invitation in the Orbs tab, GLOSSARY: Image default).
  String? get(String projectId) => load()[projectId];

  /// The projects whose image default names [preset] (spec #846, issue
  /// #864) — the reference side of the preset tier: which projects fall
  /// back to this preset when a spawn names none. Sorted project ids;
  /// empty when no project references it. The list and delete surfaces
  /// answer it (delete succeeds while referenced — `usedBy` warns). A
  /// reference is stored as a name only: a preset deleted after being
  /// referenced still answers here (the store keeps references; the
  /// consumer-side fallout is the referencing tickets').
  List<String> usedBy(String preset) {
    final projects = <String>[];
    load().forEach((projectId, name) {
      if (name == preset) projects.add(projectId);
    });
    projects.sort();
    return projects;
  }

  /// Every stored default, project id → preset name, re-read fresh from the
  /// file on every call (a restarted bridge, or a second instance, sees the
  /// latest). A missing file reads empty; a corrupt or non-object file
  /// degrades to empty, never a throw.
  Map<String, String> load() {
    if (!file.existsSync()) return {};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is String) entry.key as String: entry.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  /// Sets [projectId]'s image default to the preset named [preset],
  /// replacing any previous reference — one reference per project (there is
  /// no clear-default action, spec #846: a project's default changes by
  /// being set again). Other projects' defaults are kept.
  Future<void> set(String projectId, String preset) {
    return _withWriteLock(() async {
      final map = load();
      map[projectId] = preset;
      await _write(map);
    });
  }

  /// Run [action] (a mutator's load + mutation + write) only after every
  /// write queued before it has landed. The chain keeps going even when an
  /// action fails — one failure never wedges the store.
  Future<void> _withWriteLock(Future<void> Function() action) {
    final next = _writeChain.then<void>((_) => action());
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  /// Persist [map] to the app-owned file (creating the parent directory when
  /// it is missing). The write is an atomic replace (issue #418): the
  /// content is staged in a sibling temp file and moved over the target with
  /// a single rename, so a synchronous reader mid-write always sees either
  /// the previous complete map or the new one — never a torn file. The
  /// staging file is removed best-effort after a failed write (the delete
  /// never masks the original error).
  Future<void> _write(Map<String, String> map) async {
    final parent = file.parent;
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }
    final temp = File('${file.path}.defaults-tmp.$pid.${_tempSequence++}');
    try {
      await temp.writeAsString(jsonEncode(map));
      await temp.rename(file.path);
    } on Object {
      await _deleteQuietly(temp);
      rethrow;
    }
  }

  /// Best-effort removal of a staging file after a failed write: the delete
  /// is swallowed so it can never mask the original error (the AFK store's
  /// pattern, issue #418). A leftover staging file is harmless: the original
  /// error is rethrown.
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
