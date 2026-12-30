import 'dart:async';
import 'dart:io';

import '../../core/host/host_platform_adapter.dart';
import '../afk/afk_spawn_gate.dart';
import '../core/opencode/opencode_http_service.dart';
import '../events/orb_upstream_source.dart';
import '../notify/notify_service_contract.dart';
import '../sessions/sessions_repository_contract.dart';
import 'orb_image_builder.dart';
import 'orb_image_default_store.dart';
import 'orb_preset_store.dart';
import 'orb_task_contract.dart';
import 'orb_task_service.dart';

/// The deferred task-service arming (issue #211, defect #1 — the orb domain's
/// own module, ticket #705): the orb domain's one owner of the "the backend
/// resolves after the bridge did" re-arm.
///
/// **Why the domain owns it.** The re-arm (the poll loop + the task-service
/// construction) used to live in the bridge composition root as two inline
/// `OrbTaskService` argument lists — one at start, one in the probe loop —
/// the thin-root ADR (ADR-0010 *Amendment*) names as residual domain logic:
/// the root holds construction order, environment defaults, and the route
/// concatenation, and nothing else. It lives here now: the root keeps the
/// live reference it reads lazily (the #597 `OrbQuestionRoute` shape) and
/// the armer's handle for [stop]; the poll loop and the task-service
/// construction are the orb domain's. The backend resolution itself
/// ([resolveBackend]) stays a root-supplied closure — the sessions
/// composition (the composite over the host + the running orbs, the
/// app-owned order store) is concrete cross-domain construction, ADR-0010's
/// "the root is the only concrete-injection site".
///
/// **When it arms.** When the host sessions repository did not resolve at
/// start (no readable opencode descriptor), the task service was not built
/// and a persisted `running` task would not be watched — the orb auto-wakes
/// and finishes its turn with no one to detect the completion. The backend
/// (the host service) may come up after the bridge does: a failed boot a
/// later `opencode serve` replaces, a slow service, a pre-boot-order
/// relaunch. [armWhenBackendResolves] re-probes the descriptor on [pace]
/// through [resolveBackend] and builds the task service — which loads the
/// persisted tasks, re-watches the still-running ones, and arms the
/// completion watcher — the moment it resolves; until then the spawn surface
/// answers `opencode_unavailable` (the 503 window the reproduction locks).
class OrbTaskArmer {
  OrbTaskArmer({
    required this.orbs,
    required this.upstreams,
    required this.orbsOf,
    required this.tasksOf,
    required this.notify,
    required this.afkGate,
    required this.host,
    required this.resolveBackend,
    this.presets,
    this.presetImages,
    this.imageDefaults,
    this.pace = const Duration(seconds: 2),
  });

  /// The orb lifecycle the task service is built over (the root's live
  /// [OrbService] — the same instance the start-time construction reads).
  final OrbTaskContract orbs;

  /// The shared live-upstream module (issue #278): the re-arm's task service
  /// asks the same module the composites read.
  final OrbUpstreamSource upstreams;

  /// The orb lifecycle, re-read per probe (the root keeps it behind a
  /// getter so the armer never names a stale instance).
  final OrbTaskContract? Function() orbsOf;

  /// The root's **live** task-service field, read lazily: `null` until the
  /// re-arm installs one (the #597 `OrbQuestionRoute` shape — never a
  /// captured direct reference; a deferred-backend re-arm may build the
  /// service after `start`).
  final OrbTaskService? Function() tasksOf;

  /// The bridge's live notify, read at push time through the push fallback
  /// (issue #212, #260): the root supplies `() => _notify`, so a settle
  /// after a `reloadNotify` pushes through the current sender.
  final NotifyServiceContract? Function() notify;

  /// The AFK parallel-orbs cap, read live at each spawn (issue #379,
  /// reshaped by spec #407 T5): the root supplies `() => _afk?.spawnGate()`.
  final AfkSpawnGate? Function() afkGate;

  /// The host-platform adapter (issue #537): the home the tasks file
  /// resolves through — never a raw `$HOME` read (issue #596/#605).
  final HostPlatformAdapter host;

  /// The root's backend resolution (its `_defaultSessions` shape — the
  /// sessions composition is concrete cross-domain construction, ADR-0010):
  /// `null` when this machine has no shared opencode service (no descriptor
  /// — the orbs cannot replace the host); a torn read degrades to `null`
  /// and the next pass retries.
  final Future<SessionsRepositoryContract?> Function() resolveBackend;

  /// The image-preset descriptor store (spec #846, issue #853): the
  /// re-arm's task service resolves the spawn's `image` parameter through
  /// it. The root wires the bridge's preset store (issue #850) — the same
  /// stable instance the start-time construction reads.
  final OrbPresetStore? presets;

  /// The orb image builder (issue #853): the re-arm's task service lazily
  /// builds the named preset's image before the create. The root wires the
  /// bridge's orb builder — the same stable instance the start-time
  /// construction reads.
  final OrbImageBuilder? presetImages;

  /// The per-project image-default store (spec #846, issue #856): the
  /// re-arm's task service falls back to the project's image default when a
  /// spawn names no image. The root wires the bridge's image-default store
  /// (issue #855) — the same stable instance the start-time construction
  /// reads.
  final OrbImageDefaultStore? imageDefaults;

  /// The re-arm pace (the descriptor re-probe interval).
  final Duration pace;

  Timer? _timer;

  /// Whether [stop] has begun (the original root's `_closed`, ticket #705):
  /// the probe loop checks it, so a resolve that answers after stop is
  /// dropped — the armer never installs a task service for a bridge that is
  /// going away.
  bool _closed = false;

  /// Installs the re-armed service into the root's live field (the handoff
  /// the lazy readers see — the #597 shape). The root supplies it at
  /// construction (`bridge._tasks = $1`); the default drops the service.
  void Function(OrbTaskService) install = (_) {};

  /// Arms the deferred re-arm: the first probe runs after [pace] (the
  /// descriptor is being written — a probe now reads a torn or missing
  /// file). Idempotent: a second call replaces the pending timer.
  void armWhenBackendResolves() {
    _timer?.cancel();
    _timer = Timer(pace, _probe);
  }

  /// Stops the re-arm ([BridgeServer.stop]): the pending probe never fires
  /// again, and a resolve already in flight when stop begins is dropped when
  /// it answers — the closed-guard, the original root's `_closed`: the armer
  /// never installs a task service for a bridge that is going away.
  void stop() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
  }

  void _probe() {
    _timer = null;
    if (_closed || tasksOf() != null) return;
    unawaited(() async {
      SessionsRepositoryContract? resolved;
      try {
        resolved = await resolveBackend();
      } catch (_) {
        // A degraded read (a torn descriptor): the next pass retries.
      }
      if (_closed || tasksOf() != null) return;
      if (resolved == null) {
        // Not yet: the host service is not up (or the descriptor is still
        // being written). Retry on the next pass.
        _timer = Timer(pace, _probe);
        return;
      }
      install(
        buildTaskService(
          orbs: orbsOf()!,
          sessions: resolved,
          notify: notify,
          afkGate: afkGate,
          upstreams: upstreams,
          host: host,
          presets: presets,
          presetImages: presetImages,
          imageDefaults: imageDefaults,
        ),
      );
    }());
  }

  /// The one task-service construction (ticket #705): the start-time default
  /// and the re-arm both build through it, so the argument list exists once.
  ///
  /// The seams it wires (all read **live** at use time — the service holds
  /// no mutable field to re-point):
  ///
  /// - [notifyProvider] — the bridge's live notify as of push time (issue
  ///   #212, #260).
  /// - [modelService] (ticket #495) — the same HTTP client the composites
  ///   use, pointed at the orb's own ephemeral url with its derived password
  ///   (spec §7.1) — the probe reads the orb's registry, never the host-only
  ///   one.
  /// - [afkGate] (issue #379, reshaped by spec #407 T5) — the AFK
  ///   parallel-orbs cap, read live at each spawn from the AFK subsystem.
  /// - [file] — the app-owned tasks file
  ///   (`~/.config/opencodebridge/tasks.json`), resolved through the host
  ///   adapter's home (issue #596/#605: never a raw `$HOME` read).
  ///
  /// [notify] and [afkGate] are the root's live-read closures (typed on the
  /// notify domain's [NotifyServiceContract] and the AFK domain's
  /// [AfkSpawnGate] value type); [upstreams] is the shared module (issue
  /// #278). [sessions] is typed on the sessions domain's contract — the
  /// orb domain never names the sessions implementation (the structural
  /// guard, #501). [presets]/[presetImages] (issue #853) are the preset
  /// tier's seams — the root wires the bridge's stable instances, so the
  /// re-arm's service serves the spawn's `image` parameter like the
  /// start-time one. [imageDefaults] (issue #856) is the image-default
  /// seam — the re-arm's service falls back to the project's image default
  /// like the start-time one.
  static OrbTaskService buildTaskService({
    required OrbTaskContract orbs,
    required SessionsRepositoryContract sessions,
    required NotifyServiceContract? Function() notify,
    required AfkSpawnGate? Function() afkGate,
    required OrbUpstreamSource upstreams,
    required HostPlatformAdapter host,
    OrbPresetStore? presets,
    OrbImageBuilder? presetImages,
    OrbImageDefaultStore? imageDefaults,
  }) => OrbTaskService(
    orbs: orbs,
    sessions: sessions,
    file: File('${host.homeDirectory}/.config/opencodebridge/tasks.json'),
    notifyProvider: notify,
    upstreams: upstreams,
    modelService: (url, password) =>
        OpencodeHttpService(baseUrl: url, password: password),
    afkGate: afkGate,
    presets: presets,
    presetImages: presetImages,
    imageDefaults: imageDefaults,
  );
}
