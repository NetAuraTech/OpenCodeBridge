import '../../core/host/host_path_join.dart';
import '../docker/docker_repository_contract.dart';
import '../events/bridge_event.dart';
import '../events/event_publisher.dart';
import 'orb_build_context.dart';
import 'orb_move_contract.dart';
import 'orb_preset_dockerfile.dart';

// The move-to-orb seam and the orb domain's cross-domain error taxonomy now
// live in the contract (ticket #463, ADR-0010). Re-export so the orb domain's
// own surface (and its tests) keep resolving them through this file.
export 'orb_move_contract.dart';

/// The bridge-side builder of the orb images (spec §5.3, issue #92; the
/// two-tier structure, issues #849/#852, spec #846): the **mechanism base**
/// — the mandatory set every orb image carries (git, gh, the opencode CLI,
/// openssh-client, curl/ca-certificates, the entrypoint and the boot
/// stages) — builds once as its own image `orb:base-<hash>` from the base
/// tier's context, and every **preset image** — `FROM` the base plus the
/// catalogue layers of its generated Dockerfile (`images/<slug>/`, issue
/// #851) — builds as `orb:<slug>-<hash>` from its own generated context,
/// lazily at need ([ensurePresetImage], issue #852). The ensure chain
/// builds the base before any image on top of it: the preset images build
/// `FROM` the base, and their ensure goes through this builder's base step
/// first. The docker CLI invocations go through the same
/// [DockerRunner]/[DockerSpawner] seams as the Docker backend, and the
/// build logs stream onto the unified event stream as
/// [BridgeEventType.orbImageBuild] events, like container logs.
class OrbImageBuilder {
  OrbImageBuilder({
    required this.context,
    required this.run,
    required this.spawn,
    this.emit,
  });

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

  /// The expected image tag for what is on disk right now:
  /// `orb:base-<hash>` — the mechanism base image's tag (issue #849;
  /// [OrbBuildContext.expectedTag]).
  String get expectedTag => context.expectedTag();

  /// The per-tag build lock (issue #849): the in-flight `docker build` per
  /// tag. Concurrent callers asking for the same tag join the in-flight
  /// build instead of spawning a duplicate — two orb creations, or a
  /// rebuild racing a create, never run two builds of one tag. The lock is
  /// per tag: a build of another tag is never serialized behind it.
  final Map<String, Future<String>> _inFlightBuilds = {};

  /// Ensure the mechanism base image exists — the ensure chain's head
  /// (issue #849; the auto path, spec §5.3, the first step of orb
  /// creation): when the image for [expectedTag] (`orb:base-<hash>`) is
  /// missing, build it (the logs stream as events); when it is present,
  /// reuse it without touching it. Every image build goes through this step
  /// first: the preset images (#851/#852) build `FROM` the base, so their
  /// ensure builds the base before the preset. Returns the tag.
  Future<String> ensureImage() async {
    final tag = expectedTag;
    if (await imageExists(tag)) return tag;
    return _build(tag, context.baseDir.path);
  }

  /// Always rebuild the base image (the explicit path, spec §5.3: the
  /// "rebuild" action for when the user bumped the pins and wants the image
  /// without creating an orb). A rebuild never deletes the previous image —
  /// it tags the freshly built one under the current expected tag. Returns
  /// the tag.
  Future<String> rebuild() => _build(expectedTag, context.baseDir.path);

  /// Ensure the preset image for [descriptor] exists — the lazy build at
  /// need (spec #846, issue #852, the first preset image's tracer bullet):
  /// the ensure chain builds the mechanism base first ([ensureImage], issue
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
    await ensureImage();
    // The generated context (issue #851): the descriptor + the catalogue
    // recipes materialize under `images/<slug>/` — the `docker build`
    // context the preset image builds from.
    final dir = await OrbPresetDockerfile.materialize(
      context: context,
      descriptor: descriptor,
    );
    // The tag's slug is the built context's slug — the store validates the
    // descriptor's name as a path-safe slug at create (#850), so the tag
    // names the context the build consumes, by construction.
    final tag = context.expectedPresetTag(hostPathBasename(dir.path));
    if (await imageExists(tag)) return tag;
    return _build(tag, dir.path);
  }

  /// Always rebuild the preset image for [descriptor] — the explicit path
  /// retargeted to the preset tier (spec #846, issue #879): the generated
  /// context is re-materialized and the image `orb:<slug>-<hash>` is
  /// rebuilt under its expected tag, never reused — the ensure chain's
  /// [ensurePresetImage] reuses a present image, while a rebuild answers
  /// the human's on-demand sweep (a catalogue bump reaches all projects),
  /// one call per preset. The ensure chain's head runs first ([ensureImage]):
  /// the mechanism base builds once, only when missing — never per preset
  /// (issue #849). A failing build propagates as [OrbImageBuildError] with
  /// its tag and exit code. Returns the tag.
  Future<String> rebuildPresetImage(Map<String, Object?> descriptor) async {
    // The ensure chain's head: the base exists before any image on top of
    // it (issue #849) — built once, only when missing, never per preset.
    await ensureImage();
    // The generated context (issue #851): re-materialized at every rebuild,
    // so the sweep builds what the descriptor + the catalogue carry today.
    final dir = await OrbPresetDockerfile.materialize(
      context: context,
      descriptor: descriptor,
    );
    // The tag's slug is the built context's slug — the same derivation
    // [ensurePresetImage] rides, so the rebuild and the ensure agree on
    // the tag by construction.
    final tag = context.expectedPresetTag(hostPathBasename(dir.path));
    // A rebuild never probes ([imageExists]) — it always builds, the
    // explicit contract (issue #92's, retargeted by #879).
    return _build(tag, dir.path);
  }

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
  Future<String> _build(String tag, String contextDir) {
    final inFlight = _inFlightBuilds[tag];
    if (inFlight != null) return inFlight;
    final build = _runBuild(tag, contextDir).whenComplete(() {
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
