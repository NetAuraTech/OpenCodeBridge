import 'dart:async';
import 'dart:convert';

import '../../core/host/host_path_join.dart';
import '../docker/docker_repository_contract.dart';
import '../events/bridge_event.dart';
import '../events/event_publisher.dart';
import 'orb_build_context.dart';
import 'orb_catalogue.dart';
import 'orb_move_contract.dart';
import 'orb_preset_dockerfile.dart';

// The move-to-orb seam and the orb domain's cross-domain error taxonomy now
// live in the contract (ticket #463, ADR-0010). Re-export so the orb domain's
// own surface (and its tests) keep resolving them through this file.
export 'orb_move_contract.dart';

/// The bridge-side builder of the orb images (spec §5.3, issue #92; the
/// two-tier structure, issues #849/#852, spec #846; the all-in-one
/// retirement, issue #881 — contract B of spec #846): every orb image is a
/// **preset image** — `orb:<slug>-<hash>`, `FROM` the **mechanism base**
/// `orb:base-<hash>` plus the catalogue layers of its generated Dockerfile
/// (`images/<slug>/`, issue #851) — ensured lazily at need
/// ([ensurePresetImage], issue #852) and rebuilt on demand
/// ([rebuildPresetImage], issue #879). The mechanism base — the mandatory
/// set every orb image carries (git, gh, the opencode CLI, openssh-client,
/// curl/ca-certificates, the entrypoint and the boot stages) — builds from
/// the base tier's context as its own image and is the ensure chain's head:
/// it builds once, only when missing, before any preset image builds `FROM`
/// it (issue #849). The retired all-in-one image — the base tier as an
/// orb's image (`orb:<hash>`, issue #103) — is never built again (#881):
/// the base tier survives only as the preset chain's `FROM` tier, and no
/// orb is created on a non-preset image again (GLOSSARY: Orb image — "no
/// implicit all-in-one image exists"). The docker CLI invocations go
/// through the same [DockerRunner]/[DockerSpawner] seams as the Docker
/// backend, and the build logs stream onto the unified event stream as
/// [BridgeEventType.orbImageBuild] events, like container logs.
class OrbImageBuilder {
  OrbImageBuilder({
    required this.context,
    required this.run,
    required this.spawn,
    this.emit,
    bool Function(String pick)? pickSatisfiable,
  }) : _pickSatisfiable = pickSatisfiable ?? OrbCatalogue.isSatisfiable;

  /// The orb build context (issue #848): the image is built from its base
  /// tier ([OrbBuildContext.baseDir]) — the on-disk base context is the
  /// single source of truth for image content.
  final OrbBuildContext context;

  /// The docker CLI runner (`docker image inspect`).
  final DockerRunner run;

  /// The docker CLI spawner (`docker build`, long-running).
  final DockerSpawner spawn;

  /// Where the build-log events go (the event hub's `emit`); `null` when
  /// this machine has no event hub, in which case the build output is only
  /// drained.
  final EventPublisher? emit;

  /// The satisfiability oracle (issue #907, narrowed to recipe-only by
  /// #910 / ADR-0017), threaded into the generated Dockerfile
  /// ([OrbPresetDockerfile.materialize] → [OrbPresetDockerfile.generate]):
  /// whether a pick resolves — the app ships an install recipe for the
  /// entry ([OrbCatalogue.isSatisfiable]); the base carries mechanism only.
  /// The seam replaces it for the tests' route to the refusal (a tightening
  /// seam — the real oracle already refuses the recipe-less entries): a
  /// pick the oracle says is unsatisfiable makes the generation refuse,
  /// before any build spawns.
  final bool Function(String pick) _pickSatisfiable;

  /// The expected image tag for what is on disk right now:
  /// `orb:base-<hash>` — the mechanism base image's tag (issue #849;
  /// [OrbBuildContext.expectedTag]). Since #881 the base is never an orb's
  /// image: the tag names the preset chain's `FROM` tier, and the
  /// throwaway-container substrate resolves against it (resolve-only).
  String get expectedTag => context.expectedTag();

  /// The per-tag build lock (issue #849): the in-flight `docker build` per
  /// tag. Concurrent callers asking for the same tag join the in-flight
  /// build instead of spawning a duplicate — two orb creations, or a
  /// rebuild racing a create, never run two builds of one tag. The lock is
  /// per tag: a build of another tag is never serialized behind it.
  final Map<String, Future<String>> _inFlightBuilds = {};

  /// The eager builds in flight (issue #935): the preset name → the
  /// create/edit kick's ensure-chain future. The kick's window covers the
  /// **whole** ensure chain — the base build and the generation included —
  /// so the status surface reports the loader from the kick until the
  /// settle, not only once the preset tag's own `docker build` starts (the
  /// [_inFlightBuilds] lock only holds the tag's build). A kick settles
  /// success or failure and drops its entry (a newer kick replacing it
  /// keeps its own entry until its own settle).
  final Map<String, Future<void>> _eagerBuilds = {};

  /// The last failed eager build per preset (issue #935): the preset name →
  /// the failure's reason — the status surface's `failed` row, the UI's red
  /// badge with its reason on tap. Recorded by the eager kicks only (the
  /// lazy path's failures surface at the spawn that hits them); retired by
  /// **any** successful build of the preset ([_build]'s settle — the lazy
  /// spawn's or the sweep's included): the badge is the failed build's, and
  /// a success retires it — the image exists, nothing failed anymore.
  final Map<String, String> _buildFailures = {};

  /// The ensure chain's head (issue #849) — private since #881 (contract B
  /// of spec #846): the mechanism base `orb:base-<hash>` is ensured when
  /// missing and reused when present, before any preset image builds `FROM`
  /// it. The base is never an orb's image again — the all-in-one build path
  /// is retired (GLOSSARY: Legacy image — "the app never builds it again")
  /// — so it survives only as the preset chain's tier, ensured by the two
  /// preset entry points ([ensurePresetImage], [rebuildPresetImage]).
  /// Returns the tag.
  Future<String> _ensureBase() async {
    final tag = expectedTag;
    if (await imageExists(tag)) return tag;
    return _build(tag, context.baseDir.path);
  }

  /// Ensure the preset image for [descriptor] exists — the lazy build at
  /// need (spec #846, issue #852, the first preset image's tracer bullet):
  /// the ensure chain builds the mechanism base first ([_ensureBase], issue
  /// #849 — every preset image builds `FROM` the base), then materializes
  /// the generated context ([OrbPresetDockerfile.materialize]: the preset's
  /// Dockerfile under `images/<slug>/`, issue #851) and builds the preset
  /// image `orb:<slug>-<hash>` from that context when the image is missing
  /// — the tag is the 12-hex content hash of the generated context
  /// ([OrbBuildContext.expectedPresetTag]) — or reuses it when it is
  /// present. The build logs stream like the base's, a failing build
  /// propagates as [OrbImageBuildError] with its tag and exit code.
  /// Returns the tag.
  Future<String> ensurePresetImage(Map<String, Object?> descriptor) async {
    // The ensure chain's head: the base builds before any image on top of
    // it (issue #849) — the preset image builds `FROM` it.
    await _ensureBase();
    // The generated context (issue #851): the descriptor + the catalogue
    // recipes materialize under `images/<slug>/` — the `docker build`
    // context the preset image builds from. The satisfiability oracle
    // rides along (issue #907, narrowed by #910): the generation refuses
    // a pick the app carries no install recipe for before any build spawns.
    final dir = await OrbPresetDockerfile.materialize(
      context: context,
      descriptor: descriptor,
      satisfiable: _pickSatisfiable,
    );
    // The tag's slug is the built context's slug — the store validates the
    // descriptor's name as a path-safe slug at create (#850), so the tag
    // names the context the build consumes, by construction.
    final tag = context.expectedPresetTag(hostPathBasename(dir.path));
    if (await imageExists(tag)) return tag;
    return _build(tag, dir.path);
  }

  /// Kick the eager background build for [presetName] (issue #935): the
  /// create/edit surface's fire-and-forget [ensurePresetImage] — the caller
  /// does **not** await it (the build takes minutes — flutter clones its
  /// SDK — it must never block the HTTP answer, like the orb tasks), and
  /// the answer names the stored descriptor regardless. The whole ensure
  /// chain's window is tracked under [presetName] ([_eagerBuilds]) so the
  /// status surface reports the loader from the kick until the settle.
  ///
  /// **A failed eager build keeps the preset** — the descriptor is valid,
  /// the failure is environmental (stale base, docker down, network); the
  /// failure is recorded under the preset ([_buildFailures], the badge's
  /// reason) and the lazy path remains the safety net: the next spawn
  /// re-tries [ensurePresetImage] and surfaces the real error there. No
  /// rollback.
  void kickPresetBuild(String presetName, Map<String, Object?> descriptor) {
    // A new kick retires the previous eager failure: the loader supersedes
    // it while the build runs, and this kick's settle records afresh if it
    // fails (the last failure is the one the badge carries).
    _buildFailures.remove(presetName);
    final kick = Future<void>(() async {
      try {
        await ensurePresetImage(descriptor);
      } catch (error) {
        // The failure never escapes the kick: it is fire-and-forget by
        // contract (an unawaited failure would surface as an unhandled
        // zone error), and the status surface carries it instead.
        _buildFailures[presetName] = _failureReason(error);
      }
    });
    _eagerBuilds[presetName] = kick;
    unawaited(
      kick.whenComplete(() {
        // Drop the entry only when it is still this kick's (a newer kick
        // replaced it — its own settle drops its own).
        if (_eagerBuilds[presetName] == kick) {
          _eagerBuilds.remove(presetName);
        }
      }),
    );
  }

  /// The presets whose image build is in flight (issue #935): the eager
  /// kicks' window (the whole ensure chain — the base build included) and
  /// the per-tag lock's in-flight preset builds (the spawns' lazy ensures
  /// and the rebuild sweep's included). [OrbBuildContext.presetSlugOf]
  /// maps a preset tag to its preset — the slug IS the preset's immutable
  /// name (#850) — and the mechanism base's tag names none, so a base
  /// build alone surfaces no preset row.
  Set<String> get presetsBuilding {
    final names = _eagerBuilds.keys.toSet();
    for (final tag in _inFlightBuilds.keys) {
      final slug = OrbBuildContext.presetSlugOf(tag);
      if (slug != null) names.add(slug);
    }
    return names;
  }

  /// The last failed eager build per preset (issue #935): the preset name →
  /// the failure's reason (the status surface's `failed` row, the UI's red
  /// badge's tap text). A read-only copy — the tracker's own state stays
  /// private.
  Map<String, String> get presetBuildFailures =>
      Map.unmodifiable(_buildFailures);

  /// The eager failure's reason (issue #935) — the badge's tap text: the
  /// build failure's tag and exit code for the family's named error, the
  /// error's own text for anything else (the daemon-unreachable detail,
  /// the generation's refusal).
  static String _failureReason(Object error) => error is OrbImageBuildError
      ? 'the image build for ${error.tag} failed (docker build exited '
            '${error.exitCode})'
      : '$error';

  /// Always rebuild the preset image for [descriptor] — the explicit path
  /// retargeted to the preset tier (spec #846, issue #879): the generated
  /// context is re-materialized and the image `orb:<slug>-<hash>` is
  /// rebuilt under its expected tag, never reused — the ensure chain's
  /// [ensurePresetImage] reuses a present image, while a rebuild answers
  /// the human's on-demand sweep (a catalogue bump reaches all projects),
  /// one call per preset. The ensure chain's head runs first ([_ensureBase]):
  /// the mechanism base builds once, only when missing — never per preset
  /// (issue #849). A failing build propagates as [OrbImageBuildError] with
  /// its tag and exit code. Returns the tag.
  Future<String> rebuildPresetImage(Map<String, Object?> descriptor) async {
    // The ensure chain's head: the base exists before any image on top of
    // it (issue #849) — built once, only when missing, never per preset.
    await _ensureBase();
    // The generated context (issue #851): re-materialized at every rebuild,
    // so the sweep builds what the descriptor + the catalogue carry today —
    // the satisfiability oracle rides along (issue #907, narrowed by #910).
    final dir = await OrbPresetDockerfile.materialize(
      context: context,
      descriptor: descriptor,
      satisfiable: _pickSatisfiable,
    );
    // The tag's slug is the built context's slug — the same derivation
    // [ensurePresetImage] rides, so the rebuild and the ensure agree on
    // the tag by construction.
    final tag = context.expectedPresetTag(hostPathBasename(dir.path));
    // A rebuild never probes ([imageExists]) — it always builds, the
    // explicit contract (issue #92's, retargeted by #879).
    return _build(tag, dir.path);
  }

  /// The orphaned orb images (issue #934): every `orb:*` image on the host
  /// that the rule settles as orphaned — an image that is **neither**
  ///
  /// - (a) the current expected base tag ([expectedTag]) — the mechanism
  ///   base the next build lands on (#932 moves the tag on every app update
  ///   that changes the base content, stranding the old image),
  /// - (b) the expected tag of an existing preset — [descriptors] are the
  ///   preset tier's stored descriptors; each one's generated context is
  ///   materialized here and its expected tag computed exactly as
  ///   [ensurePresetImage] computes it, so a preset's image is never
  ///   touched while the preset exists. A preset carrying a pick the app
  ///   has no install recipe for ([OrbPresetRecipeMissingError] — the
  ///   transitional state, spec #846 §5.1 / issue #907) has no computable
  ///   expected tag, so **every** image of its slug is kept until the
  ///   recipe lands — conservative, never deleting what a preset could
  ///   need,
  /// - (c) referenced by a stored orb record — the `ocb.image` label of the
  ///   labeled containers, running **or** stopped (restarting an orb on a
  ///   deleted image would fail). A legacy orb (no label) references no tag
  ///   this way; docker's in-use refusal is the backstop for those and
  ///   surfaces as [OrbImageDeleteRefusedError].
  ///
  /// The orphan volumes (no container) are not images and never ride here.
  /// Each orphan answers with its size on disk (`docker image inspect`'s
  /// `{{.Size}}`, bytes). A daemon failure surfaces as
  /// [DockerUnavailableError], like every other docker call here.
  Future<List<OrbOrphanImage>> orphanImages({
    required List<Map<String, Object?>> descriptors,
  }) async {
    // The host's orb images: every listed image in the `orb` repo
    // ([OrbBuildContext.tagPrefix]) — the client-side filter keeps the
    // sweep to the app's own images, whatever else the daemon holds.
    final listed = await run([
      'image',
      'ls',
      '--format',
      '{{.Repository}}:{{.Tag}}',
    ]);
    if (listed.exitCode != 0) {
      throw DockerUnavailableError(listed.stderr.trim());
    }
    final tags = <String>{
      for (final line in _lines(listed.stdout))
        if (line.startsWith(OrbBuildContext.tagPrefix)) line,
    };
    if (tags.isEmpty) return const [];

    // The keep set — the rule's keep-cases, absolute: (a) the current
    // expected base tag, (b) every stored preset's expected tag.
    final keep = <String>{expectedTag};
    for (final descriptor in descriptors) {
      final name = descriptor['name'];
      if (name is! String || name.isEmpty) continue;
      try {
        // The generated context (issue #851): materialized exactly as the
        // ensure chain does, so the tag rides the same computation — the
        // preset's expected tag is the one [ensurePresetImage] would build.
        final dir = await OrbPresetDockerfile.materialize(
          context: context,
          descriptor: descriptor,
          satisfiable: _pickSatisfiable,
        );
        keep.add(context.expectedPresetTag(hostPathBasename(dir.path)));
      } on OrbPresetRecipeMissingError {
        // The transitional state: the preset carries a pick the app has no
        // recipe for yet, so its expected tag cannot be computed — every
        // image of its slug is kept until the recipe lands (the slug is
        // the descriptor's name, #850's validation mirrored by
        // [OrbBuildContext.presetSlugOf]).
        for (final tag in tags) {
          if (OrbBuildContext.presetSlugOf(tag) == name) keep.add(tag);
        }
      }
    }
    // Keep-case (c): the stored orb records' image references — the
    // `ocb.image` label of the labeled containers, running OR stopped. A
    // container without the label (a legacy orb) answers an empty line —
    // skipped; docker's in-use refusal is the backstop for those.
    final labeled = await run([
      'ps',
      '-a',
      '--filter',
      'label=ocb.orb=true',
      '--format',
      '{{.Label "ocb.image"}}',
    ]);
    if (labeled.exitCode != 0) {
      throw DockerUnavailableError(labeled.stderr.trim());
    }
    for (final line in _lines(labeled.stdout)) {
      keep.add(line);
    }

    // The orphans, sorted by tag (the answer is deterministic), each with
    // its size on disk. An image gone between the list and the inspect
    // (a race with another cleanup or a manual prune) is not an orphan to
    // delete — skipped; any other inspect failure is the daemon's and
    // surfaces.
    final orphans = <OrbOrphanImage>[];
    for (final tag in tags.toList()..sort()) {
      if (keep.contains(tag)) continue;
      final inspected = await run([
        'image',
        'inspect',
        tag,
        '--format',
        '{{.Size}}',
      ]);
      if (inspected.exitCode != 0) {
        final stderr = inspected.stderr.toLowerCase();
        if (stderr.contains('no such image') ||
            stderr.contains('no such object') ||
            stderr.contains('image not found')) {
          continue;
        }
        throw DockerUnavailableError(inspected.stderr.trim());
      }
      orphans.add(
        OrbOrphanImage(
          tag: tag,
          sizeBytes: int.tryParse(inspected.stdout.trim()) ?? 0,
        ),
      );
    }
    return orphans;
  }

  /// Delete one orb image (`docker image rm`) — the cleanup's delete path
  /// (issue #934). An image already gone answers silently (nothing to
  /// delete — the goal state, not a refusal); a refusal (the image is in
  /// use by a container, running or stopped, or has dependent child
  /// images) surfaces as [OrbImageDeleteRefusedError] with the CLI's real
  /// error — never swallowed. A daemon failure surfaces as
  /// [DockerUnavailableError], like every other docker call here.
  Future<void> removeImage(String tag) async {
    final result = await run(['image', 'rm', tag]);
    if (result.exitCode == 0) return;
    final stderr = result.stderr.toLowerCase();
    if (stderr.contains('no such image') ||
        stderr.contains('no such object') ||
        stderr.contains('image not found')) {
      return;
    }
    throw OrbImageDeleteRefusedError(tag, result.stderr.trim());
  }

  /// The non-empty trimmed lines of a docker CLI's stdout — the same
  /// reading the orb service's label reads ride.
  List<String> _lines(String output) => [
    for (final line in const LineSplitter().convert(output))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  /// Whether the image [tag] exists on the host (`docker image inspect`). A
  /// daemon failure surfaces as [DockerUnavailableError], not as "missing".
  Future<bool> imageExists(String tag) async {
    final result = await run(['image', 'inspect', tag]);
    if (result.exitCode == 0) return true;
    final stderr = result.stderr.toLowerCase();
    if (stderr.contains('no such image') ||
        stderr.contains('no such object') ||
        stderr.contains('image not found')) {
      return false;
    }
    throw DockerUnavailableError(result.stderr.trim());
  }

  /// Build [tag] from the context at [contextDir] under the per-tag lock
  /// (issue #849): a build for [tag] already in flight is joined, not
  /// duplicated. The lock releases when the build settles — success or
  /// failure — so a failed build is retried by the next caller, never
  /// cached as failed. [contextDir] is the tier the image builds from: the
  /// base tier ([OrbBuildContext.baseDir]) for the base image, the
  /// generated `images/<slug>/` context for a preset image (issue #852).
  /// A successful build also retires the preset's recorded eager failure
  /// (issue #935 — the badge is the failed build's, and any success of the
  /// preset retires it: the lazy spawn's or the sweep's included); the
  /// mechanism base's tag names no preset, so a base build never touches
  /// the preset tier's failures.
  Future<String> _build(String tag, String contextDir) {
    final inFlight = _inFlightBuilds[tag];
    if (inFlight != null) return inFlight;
    final build = _runBuild(tag, contextDir)
        .then((built) {
          final slug = OrbBuildContext.presetSlugOf(tag);
          if (slug != null) _buildFailures.remove(slug);
          return built;
        })
        .whenComplete(() {
          _inFlightBuilds.remove(tag);
        });
    _inFlightBuilds[tag] = build;
    return build;
  }

  /// Run `docker build -t <tag> <contextDir>` (issue #848: the `docker
  /// build` context is the tier the image builds from — the base tier for
  /// the base image, the generated `images/<slug>/` context for a preset
  /// image, issue #852), streaming the build's stdout and stderr lines onto
  /// the event stream as [BridgeEventType.orbImageBuild] events.
  Future<String> _runBuild(String tag, String contextDir) async {
    final process = await spawn(['build', '-t', tag, contextDir]);
    void line(String l) {
      final emitter = emit;
      if (emitter == null) return;
      emitter.emit(
        bridgeEvent(
          type: BridgeEventType.orbImageBuild,
          data: {'tag': tag, 'line': l},
        ),
      );
    }

    // Both streams are drained unconditionally (a full pipe would stall the
    // build); the lines only become events when there is a hub.
    final out = process.stdout.listen(line).asFuture<void>();
    final err = process.stderr.listen(line).asFuture<void>();
    await out;
    await err;
    final code = await process.exitCode;
    if (code != 0) throw OrbImageBuildError(tag, code);
    return tag;
  }
}

/// One orphaned orb image (issue #934's cleanup answer row): the image tag
/// (`orb:<…>`) and its size on disk in bytes (`docker image inspect`'s
/// `{{.Size}}`) — the set the Orbs tab's confirmation dialog lists before
/// the cleanup deletes anything.
class OrbOrphanImage {
  const OrbOrphanImage({required this.tag, required this.sizeBytes});

  /// The image tag (`orb:<…>`).
  final String tag;

  /// The image's size on disk, in bytes.
  final int sizeBytes;

  /// The wire row (the orphans read's `{"tag": …, "sizeBytes": …}` entry).
  Map<String, Object?> toJson() => {'tag': tag, 'sizeBytes': sizeBytes};
}
