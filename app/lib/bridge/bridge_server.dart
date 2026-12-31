import 'dart:async';
import 'dart:io';

import 'afk/afk_component.dart';
import 'afk/afk_ready_gate_poller.dart';
import 'afk/afk_run_service.dart';
import 'afk/afk_wiring.dart';
import 'afk/http/afk_http.dart';
import '../afk/model/afk_settings.dart';
import 'docker/docker_health_probe.dart';
import 'docker/docker_repository.dart';
import 'docker/http/docker_http.dart';
import 'events/bridge_event.dart';
import 'events/composite_event_service.dart';
import 'events/event_hub.dart';
import 'events/event_publisher.dart';
import 'events/http/events_http.dart';
import 'events/orb_upstream_source.dart';
import 'fs/fs_service.dart';
import 'fs/http/fs_http.dart';
import 'fs/linux_fs_service.dart';
import 'notify/fcm_sender.dart';
import 'notify/http/notify_http.dart';
import '../notify/model/firebase_service_account.dart';
import 'notify/notify_reload.dart';
import 'notify/notify_service.dart';
import 'notify/push_dispatcher.dart';
import 'notify/push_title_resolution.dart';
import 'events/opencode_http_event_service.dart';
import 'events/step_speed_feed.dart';
import 'events/turn_tracker.dart';
import 'health.dart';
import 'sessions/sessions_repository.dart';
import 'sessions/composite_service.dart';
import 'sessions/http/sessions_http.dart';
import '../core/host/host_platform_adapter.dart';
import '../core/host/host_platform_adapter_selector.dart';
import '../core/host/host_path_join.dart';
import 'core/opencode/afk_skill.dart';
import 'core/opencode/opencode_cli.dart';
import 'core/opencode/opencode_descriptor_bootstrap.dart';
import 'core/opencode/opencode_http_service.dart';
import 'core/opencode/opencode_service_boot.dart';
import 'core/opencode/opencode_service.dart';
import 'sessions/order_cleanup.dart';
import 'sessions/order_store.dart';
import 'sessions/session_lifecycle.dart';
import 'tunnel/http/tunnel_http.dart';
import 'tunnel/root_elevation.dart';
import 'tunnel/tailscale_daemon.dart';
import 'tunnel/tailscale_serve.dart';
import 'tunnel/tailscale_status.dart';
import 'orb/orb_build_context.dart';
import 'orb/orb_agent_tools.dart';
import 'orb/orb_image_builder.dart';
import 'orb/orb_image_default_store.dart';
import 'orb/orb_preset_store.dart';
import 'orb/orb_project_resolver.dart';
import 'orb/orb_question_route.dart';
import 'orb/orb_service.dart';
import 'orb/orb_task_armer.dart';
import 'orb/http/orb_http.dart';
import 'orb/orb_task_service.dart';
import 'orb/orb_upstreams.dart';
import 'core/http/bridge_server_plumbing.dart';
import 'core/http/health_http.dart';
import 'core/http/router.dart';

/// The embedded bridge (ADR-0001): a localhost-only HTTP server that is the
/// single API the app consumes, in every mode and on every machine.
///
/// The thin composition root (ADR-0010, ticket #463): it owns the server
/// plumbing, the production construction order and environment defaults of
/// every domain ([start] + the `_defaultX` statics), and the documented
/// dispatch order concatenating the per-domain route tables ([_buildRoutes]).
/// No route table, handler, or domain business logic lives here — each is in
/// its owning domain (verified: the domain `RouteTable`s, all handlers, and
/// the domain services live in their domains). "Thin" is defined by that
/// content, not a line count: the ADR-0010-mandated construction order +
/// environment defaults dominate the size (re-baselined by ticket #491 — see
/// the re-baseline note in `docs/execution/bridge-root-p8b-dag-audit.md`).
class BridgeServer {
  BridgeServer._(
    this._version,
    this._plumbing,
    this._health,
    this._sessions,
    this._fs,
    this._events,
    this._stepSpeed,
    this._docker,
    this._orb,
    this._orbs,
    this._presets,
    this._imageDefaults,
    this._tasks,
    this._tailscale,
    this._tailscaleServe,
    this._tailscaleDaemon,
    this._dockerLogKeepAlive,
    this._notify,
    this._pushDispatcher,
    this._notifyCredential,
    this._notifySenderFactory,
    this._lifecycle,
    this._opencodeBoot,
    this._afk,
  );

  /// The fixed port the bridge listens on. It is pinned so the tunnel
  /// configuration (spec section 9) can point the serve edge at it.
  static const int defaultPort = 48201;

  /// The loopback host. The bridge never listens on anything else.
  static const String loopbackHost = '127.0.0.1';

  /// The bridge server plumbing (ADR-0001): the loopback bind, the dispatch
  /// loop, and the shutdown — the transport half of the bridge's HTTP core
  /// (`bridge/core/http/`), the bridge counterpart of the client's network
  /// core. It holds no route wiring of its own: [start] hands it the
  /// per-request dispatch (a single dispatch through the route table the
  /// composition root built, issue #253, C3).
  final BridgeServerPlumbing _plumbing;

  /// The serving bridge version passed to [start] (`null` when none was
  /// given): stamped into the default health report and carried on every
  /// tunnel report (#776).
  final String? _version;

  /// The health report served on every health request (the `start`
  /// parameter, or the scaffold default).
  final FutureOr<HealthReport> Function() _health;

  /// The sessions repository (spec section 5); `null` when this machine has no
  /// shared opencode service, in which case the sessions endpoints report
  /// `opencode_unavailable`.
  final SessionsRepository? _sessions;

  /// The host filesystem seam the "New project" file-picker browses (issue
  /// #54, the Linux adapter of ADR-0002's per-OS seam).
  final FsService _fs;

  /// The unified event hub (endpoint 14); `null` when this machine has no
  /// shared opencode service, in which case the events endpoint reports
  /// `opencode_unavailable`.
  final EventHub? _events;

  /// The per-session step speed feed (issue #533, spec #532): the session's
  /// prefill/decode tok/s derived off the event stream the hub ingests and
  /// re-emitted as session-scoped `step.speed` events; `null` when this
  /// machine has no shared opencode service (no event hub), in which case the
  /// speed header stays empty.
  final StepSpeedFeed? _stepSpeed;

  /// The Docker repository (issue #21); `null` when this machine has no docker
  /// CLI, in which case the docker endpoints report `docker_unavailable`.
  final DockerRepository? _docker;

  /// The orb mechanism base image pipeline (issue #92; the two-tier base,
  /// issue #849): the materialized build context plus the docker build of
  /// the `orb:base-<hash>` image; `null` when this machine has no docker
  /// CLI, in which case the rebuild endpoint reports `docker_unavailable`.
  final OrbImageBuilder? _orb;

  /// The orb create/list service (issue #93): the bridge-owned creation
  /// sequence (spec §2.3) and the label-composed list (spec §2.2); `null`
  /// when this machine has no docker CLI, no git CLI, or no image builder,
  /// in which case the orbs endpoints report `docker_unavailable`.
  final OrbService? _orbs;

  /// The image-preset descriptor store (spec #846, issue #850): the preset
  /// endpoints' one boundary — descriptor files under the app-owned config
  /// dir's preset tier, mutated only through the bridge HTTP API. Pure
  /// filesystem (no docker, no service): never null, the default built over
  /// the host adapter's home.
  final OrbPresetStore _presets;

  /// The per-project image-default store (spec #846, issue #855): the
  /// image-default endpoints' one boundary — the app-owned state file's
  /// `project id -> preset name` map, mutated only through the bridge HTTP
  /// API. Pure filesystem (no docker, no service): never null, the default
  /// built over the host adapter's home.
  final OrbImageDefaultStore _imageDefaults;

  /// The spawn surface's task service (issue #99, spec §8.2/§8.3): the
  /// wake-or-create + dispatch + wait + completion injection behind the
  /// global `orb_spawn`/`orb_wait` tools; `null` when this machine has no
  /// orbs service or the sessions repository has not resolved yet, in which
  /// case the spawn endpoints report `opencode_unavailable` (issue #211:
  /// the re-arm sets it the moment the backend resolves, so a persisted
  /// `running` task is re-watched and its completion is not lost).
  OrbTaskService? _tasks;

  /// The deferred task-service re-arm (issue #211, the orb domain's module
  /// — ticket #705): built in [start] when the backend did not resolve at
  /// start, armed through [OrbTaskArmer.armWhenBackendResolves], stopped by
  /// [stop]. `null` when the backend resolved at start (no re-arm needed).
  OrbTaskArmer? _taskArmer;

  /// The Tailscale state detection (ADR-0014, ticket #654): the bridge
  /// answers the tunnel endpoints with the tailnet lifecycle state; `null`
  /// only for a bridge that opted out of tunnel support
  /// (`tunnelEnabled: false`), in which case the tunnel endpoints report
  /// `not_configured`.
  final TailscaleStatusDetector? _tailscale;

  /// The `tailscale serve` configuration (ADR-0014, ticket #655): the tunnel
  /// endpoints answer the serve state through it and drive the configure /
  /// reset actions on it; `null` when this bridge has no tunnel support, in
  /// which case the serve endpoints answer 404.
  final TailscaleServeController? _tailscaleServe;

  /// The `tailscaled` daemon start/stop (ADR-0014, ticket #656): the tunnel
  /// endpoints drive the daemon control through it (the lifecycle-piloting
  /// model — the app drives, never owns the daemon); `null` when this bridge
  /// has no tunnel support, in which case the daemon endpoints answer 404.
  final TailscaleDaemonController? _tailscaleDaemon;

  /// The keep-alive pacing on a followed container's log stream.
  final Duration _dockerLogKeepAlive;

  /// The push dispatch (issue #24); `null` when this machine has no
  /// Firebase service account (the setup step not done) or no shared
  /// opencode service, in which case the device-token endpoint reports
  /// `notify_unconfigured`. Replaced wholesale by [reloadNotify] (the
  /// service-account file changed under a running bridge). The task service's
  /// push fallback reads this live field at push time (issue #260), so a
  /// settle after a [reloadNotify] pushes through the current sender — no
  /// mutable field on the task service to re-point.
  NotifyService? _notify;

  /// The event-hub downstream [reloadNotify] built with [_notify] (the hub
  /// fans its push events out like any other connection); `null` without a
  /// live push dispatch or a hub.
  PushDispatcher? _pushDispatcher;

  /// The service-account path pinned at start (issue #511): the notify
  /// reload endpoint ([notifyReloadPath]) re-runs the start-time reload with
  /// it, so the endpoint drives the same reload the in-process call does.
  /// `null` in production (the standard resolution) — the endpoint then
  /// reloads over the same default the app's in-process handoff uses.
  final String? _notifyCredential;

  /// The FCM sender factory pinned at start (issue #511): same as
  /// [_notifyCredential] — the reload endpoint re-runs the start-time reload
  /// with it. `null` in production (the default FCM transport).
  final Future<FcmSender> Function(FirebaseServiceAccount)?
  _notifySenderFactory;

  /// The session-lifecycle module (issue #251, C1 of the turn-outcome
  /// series): it owns the cancel's outcome decision — composing the
  /// per-session turn state ([TurnTracker], issue #164), the service cancel,
  /// and the bridge-native `session.turn.cancelled` emission — and returns a
  /// typed decision the cancel route translates to a status code. The route
  /// no longer snapshots the turn tracker or emits. `null` without a backend.
  final SessionLifecycle? _lifecycle;

  /// The host opencode service boot (issue #153, ADR-0002/ADR-0008): the
  /// server-mode on-switch that turns opencode on before the sessions/events
  /// backends are built. `null` in client mode and in the default (library)
  /// start, where nothing is booted and the opencode component stays
  /// `not_configured`.
  final OpencodeServiceBooter? _opencodeBoot;

  /// The AFK subsystem (spec #376, T1): the arming toggle, the parallel-orbs
  /// cap, the model, and the AFK session's create/reuse + stored id. Built on
  /// the backend when one exists (a machine without a shared opencode service
  /// has no host to place the AFK session on). The app hands it the persisted
  /// settings at startup and on every change ([updateAfKSettings]); the
  /// settings-sync HTTP endpoint (issue #511) drives the same in-process call.
  final AfkComponent? _afk;

  /// The AFK Ready gate's admission poller (spec #376, "The Ready gate and
  /// the feed", T2): the bridge's GitHub-reading admission loop. Built in
  /// [start] when this bridge has an AFK component and the unified event
  /// hub; the admission events ride the same fan-out the app's SSE sees.
  /// Re-synced with the arming state by [updateAfKSettings]; stopped by
  /// [stop].
  AfkReadyGatePoller? _afkPoller;

  /// The AFK run service (spec #376, "The per-issue state machine
  /// (bridge-owned)", T3): the bridge's loop that drives every admitted run
  /// through its state machine (feed, wait, narration, transitions, retry,
  /// terminal failure). Built and started in [start] when this bridge has an
  /// AFK component and the unified event hub; the run's `afk.pr_open` /
  /// `afk.failed` events ride the same fan-out the app's SSE sees. Its pass
  /// runs for the life of the bridge — the arming gates only its new-work
  /// steps (read live through [AfkRunService.isArmed], so a disarm lets
  /// in-flight runs finish, user story #24) — and it is stopped by [stop].
  AfkRunService? _afkRuns;

  /// The route dispatch table (issue #253, C3): the ordered method→path→
  /// closure the HTTP server listens on. Built by [_buildRoutes] once at start
  /// (the composition root's route wiring), before the port is listened on.
  /// The entries' handlers read the live components ([_notify], [_tasks])
  /// through [_buildRoutes]'s closures, so [reloadNotify] and the task-service
  /// re-arm are visible to the running table without a re-build. The request
  /// path is [_route] → [RouteTable.dispatch]: it reads no wiring, only the
  /// table the root built, so a wiring change re-builds the table without
  /// churning the request path.
  late final RouteTable _routes;

  /// The route dispatch table the bridge is serving (the request path): the
  /// ordered method→path→closure the HTTP server listens on (issue #253, C3).
  /// Exposed so the dispatch can be inspected (its shape and order); it is
  /// built once by [start] through [_buildRoutes] and is not rebuilt by a
  /// wiring change that leaves the routes' shape intact.
  RouteTable get routes => _routes;

  /// Starts the bridge on [host] and [port].
  ///
  /// Pass [port] as 0 to let the OS assign a free port (tests).
  /// [health], when provided, computes the report served on every health
  /// request; the scaffold default reports the bridge as up, the opencode
  /// service as not configured yet, and the docker component through [dockerHealthProbe]
  /// (issue #759) — the real docker state when the CLI is present, `not_configured`
  /// otherwise.
  /// [version], when provided, is stamped into the default health report as
  /// its `version` marker (issue #514): the standalone bridge child is
  /// compiled with `--define=opencodebridge.version=<release version>` and
  /// passes it here, so a packaged bundle's health answer carries the
  /// version of the code it runs — the freshness check that a bridge source
  /// change flows into the packaged behavior. It only decorates the default
  /// report; an injected [health] computes its own.
  /// [sessions], when provided, serves the sessions endpoints (tests);
  /// the default builds a [SessionsRepository] over the shared opencode
  /// service.
  /// [fs], when provided, is the host filesystem seam the "New project"
  /// file-picker browses (issue #54, tests); the default is the Linux
  /// adapter (ADR-0002).
  /// [events], when provided, serves the unified event stream (14, tests);
  /// the default builds an [EventHub] over the shared opencode event
  /// service (the bridge's single upstream subscription).
  /// [docker], when provided, serves the docker endpoints (issue #21,
  /// tests); the default builds a [DockerRepository] over the host docker CLI,
  /// its container exits re-emitted onto the event stream.
  /// [dockerHealthProbe], when provided, is the docker component's verdict
  /// source for the **default** health report (issue #759, tests): the
  /// one-shot probe the report reads its `docker` status through. The default
  /// builds the host probe over the docker CLI's run seam — `null` (no docker
  /// CLI on this machine) keeps the report's docker component at
  /// `not_configured`, the honest scaffold default.
  /// [orb], when provided, serves the explicit image-rebuild endpoint
  /// (issue #92, tests); the default materializes the embedded build context
  /// into the app-owned dir (the app's code re-written, the user's pins
  /// create-if-missing — issue #145) and builds an [OrbImageBuilder] over
  /// the host docker CLI.
  /// [orbs], when provided, serves the orbs create/list endpoints (issue
  /// #93, tests); the default builds an [OrbService] over the host docker
  /// and git CLIs, the orb state under `~/.config/opencodebridge/orbs`.
  /// [presets], when provided, serves the image-preset endpoints (issue
  /// #850, tests); the default builds an [OrbPresetStore] over the
  /// app-owned config dir's preset tier (pure filesystem — the preset
  /// endpoints are always wired, never a 503 component).
  /// [imageDefaults], when provided, serves the per-project image-default
  /// endpoints (issue #855, tests); the default builds an
  /// [OrbImageDefaultStore] over the app-owned state file (pure filesystem
  /// — the image-default endpoints are always wired, never a 503
  /// component).
  /// [tunnelEnabled] is the explicit tunnel-support switch (issue #678):
  /// `true` (the default — the production bridge) builds the documented
  /// tunnel defaults; `false` (a test's bridge without tunnel support)
  /// keeps every tunnel seam null. A single Dart optional param cannot
  /// distinguish "omitted" from "explicit null", so the opt-out is a
  /// distinct flag, not a `null` argument.
  ///
  /// [tailscale], when provided, is the Tailscale state detection
  /// (ADR-0014, ticket #654): the tunnel endpoints answer the tailnet
  /// lifecycle state through it. The default (when [tunnelEnabled]) builds
  /// a [TailscaleStatusDetector] over the host CLI seam — the documented
  /// default the code honors since issue #678; a bridge without tunnel
  /// support (`tunnelEnabled: false`) reports `not_configured`.
  /// [tailscaleServe], when provided, is the `tailscale serve`
  /// configuration (ADR-0014, ticket #655): the tunnel endpoints answer the
  /// serve state through it and drive the configure / reset actions on it.
  /// The default builds a [TailscaleServeController] over the host CLI seam
  /// with the [PkexecRootElevator] as the on-demand elevation seam (the
  /// explicit-consent root request the install flow #657 reuses); the bridge
  /// without tunnel support (`tunnelEnabled: false`) keeps it null.
  /// [tailscaleDaemon], when provided, is the `tailscaled` daemon start/stop
  /// (ADR-0014, ticket #656): the tunnel endpoints drive the
  /// lifecycle-piloted daemon control through it. The default builds a
  /// [TailscaleDaemonController] over the host CLI seam with the same
  /// on-demand elevation seam; the bridge without tunnel support
  /// (`tunnelEnabled: false`) keeps it null.
  /// [dockerLogKeepAlive] paces the keep-alive comment on a followed
  /// container's log stream (20s, as on the events stream); the keep-alive
  /// write is what surfaces a client disconnect, so tests shorten it.
  /// [notify], when provided, serves the push registration endpoint
  /// (issue #24, tests); the default builds the [NotifyService] from the
  /// Firebase service account (the setup step) and taps the three push
  /// events off the event hub, or stays `null` (no service account, or no
  /// shared opencode service) in which case the endpoint reports
  /// `notify_unconfigured`. [notifyCredential] pins that account file to an
  /// explicit path (tests; the standard resolution otherwise).
  ///
  /// [hostPlatform] is the host-platform adapter (issue #537, ADR-0002's
  /// per-OS adapter decision): every host fact the defaults below build —
  /// the opencode boot's seams, the orb home — resolves through it. `null`
  /// (the default) selects the running host's adapter through
  /// [hostPlatformAdapter] (the composition root's seam); the tests inject a
  /// [FakeHostPlatformAdapter] to drive Windows-shaped behavior on Linux.
  ///
  /// [autoLifecyclePass] arms the automated lifecycle pass (issue #101,
  /// spec §2.10) on the orb service at [lifecyclePassInterval] (default the
  /// ~1-min pace). Server mode turns it on (the app's bridge start): the
  /// bridge is the single actor of orb automation, and bridge down = no
  /// automation. It stays off elsewhere so no background pass ever runs
  /// against a test's script fakes or a bare library use.
  ///
  /// The port is bound first so a port conflict (e.g. a second server-mode
  /// instance) fails fast, before any opencode service or on-disk work.
  static Future<BridgeServer> start({
    String host = loopbackHost,
    int port = defaultPort,
    FutureOr<HealthReport> Function()? health,
    String? version,
    HostPlatformAdapter? hostPlatform,
    SessionsRepository? sessions,
    FsService? fs,
    EventHub? events,
    StepSpeedFeed? stepSpeedFeed,
    DockerRepository? docker,
    DockerHealthProbe? dockerHealthProbe,
    OrbImageBuilder? orb,
    OrbService? orbs,
    OrbPresetStore? presets,
    OrbImageDefaultStore? imageDefaults,
    OrbTaskService? tasks,
    bool tunnelEnabled = true,
    TailscaleStatusDetector? tailscale,
    TailscaleServeController? tailscaleServe,
    TailscaleDaemonController? tailscaleDaemon,
    Duration dockerLogKeepAlive = const Duration(seconds: 20),
    NotifyService? notify,
    String? notifyCredential,
    Future<FcmSender> Function(FirebaseServiceAccount)? notifySenderFactory,
    bool autoLifecyclePass = false,
    Duration? lifecyclePassInterval,
    OpencodeServiceBooter? bootstrapOpencode,
    AfkComponent? afk,
  }) async {
    // The host-platform adapter (issue #537): the injected one, or the
    // running host's — the composition root's seam. Every default built
    // below (the opencode boot, the orb home) resolves its host facts
    // through it; the domains never check Platform for a host fact.
    final hostAdapter = hostPlatform ?? hostPlatformAdapter();
    final plumbing = await BridgeServerPlumbing.bind(host: host, port: port);
    // The host opencode service boot (issue #153, ADR-0002/ADR-0008): it runs
    // **after** the port is bound and **before** the sessions/events backends
    // are built, so a second server-mode instance (detected by the port
    // conflict) fails fast, before any second opencode service is spawned.
    // It is the server-mode on-switch — the app passes
    // [BridgeServer.defaultOpencodeBooter] — and a failed boot degrades to
    // `opencode_unavailable` (the descriptor stays unwritten), never to a
    // failed bridge. Client mode and the default start pass nothing.
    if (bootstrapOpencode != null) {
      await bootstrapOpencode.start();
    }
    // The orbs are built before the backend and the event hub: the
    // composite sessions/event services (issue #95) reach the orb service
    // through the live-orb-upstreams module, which wraps it (issue #278),
    // and the orb defaults need only the image builder and the host CLIs.
    // The orb's build/boot events are published through the deferred
    // [EventPublisher]: the event hub does not exist yet when the orb
    // defaults are built, so the publisher's sink — [orbEmit] — is wired to
    // the hub's `emit` once the hub is (any orb creation happens on the HTTP
    // surface, after [start] returns). Until then — or when there is no hub —
    // publishing is a no-op.
    void Function(String)? orbEmit;
    // The spawn surface's global agent tools (issue #99, spec §8.1): the
    // opencode v2 plugin registering orb_spawn/orb_wait, materialized into
    // the global opencode plugins dir at startup (a stale untouched copy is
    // refreshed, a user-tuned copy wins — issue #141), so the host opencode
    // has the tools and every orb inherits them through the config copy
    // (§6.2). A failure degrades: the spawn endpoints still serve.
    try {
      await OrbAgentTools.materialize(host: hostAdapter);
    } catch (_) {}
    // The `afk` skill (issues #888/#889): materialized into the host's
    // global opencode config skills dir (`~/.config/opencode/skills/afk`)
    // at startup with the same refresh contract (issue #141), so a host
    // opencode session discovers and invokes the skill — and every orb
    // reaches it through the §6.2 config copy (which carries
    // `~/.config/opencode`). A failure degrades: startup continues.
    try {
      await AfkSkill.materialize(host: hostAdapter);
    } catch (_) {}
    final orbBuilder =
        orb ??
        await BridgeServer._defaultOrb(
          FunctionEventPublisher((line) {
            orbEmit?.call(line);
          }),
          hostAdapter,
        );
    // The backend the orb service's PR repo resolver (issue #96) reaches:
    // it does not exist yet when the orbs default is built, so it is a
    // getter — the caller-provided [sessions] up front, the built default
    // once [backend] is assigned (the resolver runs only on the HTTP
    // surface, after [start] returns).
    SessionsRepository? orbBackend;
    // The preset descriptor store (spec #846, issue #850): the caller's, or
    // the bridge's own default over the app-owned config dir's preset tier
    // (the two-tier layout's `presets/`, issue #848). Pure path resolution —
    // no I/O at construction, no docker, no service: the preset endpoints
    // are always available. Built before the orb service (issue #877): the
    // orb service's legacy-migration seam rides this one instance.
    final presetStore = presets ?? OrbPresetStore.host(hostAdapter);
    // The per-project image-default store (spec #846, issue #855): the
    // caller's, or the bridge's own default over the app-owned state file
    // (the afk.json / tasks.json / session-order.json area — the bridge's
    // persisted-state convention). Pure path resolution — no I/O at
    // construction, no docker, no service: the image-default endpoints are
    // always available. Built before the orb service (issue #877): the
    // orb service's legacy-migration seam rides this one instance.
    final imageDefaultsStore =
        imageDefaults ?? OrbImageDefaultStore(host: hostAdapter);
    final orbService =
        orbs ??
        await BridgeServer._defaultOrbs(
          orbBuilder,
          FunctionEventPublisher((line) {
            orbEmit?.call(line);
          }),
          () => orbBackend ?? sessions,
          hostAdapter,
          presets: presetStore,
          imageDefaults: imageDefaultsStore,
        );
    // The live-orb-upstreams module (issue #274, wired once here — the
    // bridge's orb↔composite seam, issue #278): every consumer takes this
    // one instance — the sessions repository, the event hub, the task service,
    // and the backend-resolution re-arm. With no orbs service (a machine
    // without orbs) the module degrades to an empty list and a `null`
    // password — the host-only answer, exactly what the per-consumer
    // closures did.
    final orbUpstreams = LiveOrbUpstreams(orbService: orbService);
    // The session order store (issue #237): the app-owned
    // `sessionID -> position` map. Built first, before the backend, because
    // the backend the bridge builds itself is constructed with it (issue
    // #271: the store is injected at construction, never re-pointed after).
    // A caller-provided backend keeps the store it already carries (a
    // test's injected store).
    final sessionOrder = SessionOrderStore(host: hostAdapter);
    // The backend: the caller's, or the bridge's own default (the aggregate
    // composite over the host service and the running orbs).
    final backend =
        sessions ??
        await BridgeServer._defaultSessions(
          orbUpstreams,
          sessionOrder,
          hostAdapter,
        );
    orbBackend = backend;
    final fsService = fs ?? const LinuxFsService();
    final eventHub =
        events ?? await BridgeServer._defaultEvents(orbUpstreams, hostAdapter);
    orbEmit = eventHub?.emit;
    // The opencode service boot log (issue #153): the boot ran before the hub
    // existed, so its lines are buffered in the booter. Flush them onto the
    // unified stream as `opencode.boot` events (the "log surface" a failed
    // boot is visible on) and wire the booter's live emit to the hub for any
    // later line.
    final opencodeBoot = bootstrapOpencode;
    if (opencodeBoot != null && eventHub != null) {
      // Snapshot the buffered lines first, then wire the live emit: a line
      // arriving in between is emitted exactly once, not both live and in
      // the replay.
      final bootLines = opencodeBoot.bootLog;
      opencodeBoot.emit = (line) => eventHub.emit(
        bridgeEvent(type: BridgeEventType.opencodeBoot, data: {'line': line}),
      );
      for (final line in bootLines) {
        eventHub.emit(
          bridgeEvent(type: BridgeEventType.opencodeBoot, data: {'line': line}),
        );
      }
    }
    // The session-lifecycle module (issue #251, C1 of the turn-outcome
    // series): it owns the cancel's outcome decision. The module composes the
    // per-session turn state (the [TurnTracker], issue #164 — a downstream
    // connection on the hub that tracks the running turn and its in-flight
    // message from the unified stream), the service cancel, and the
    // `session.turn.cancelled` emission, and hands the cancel route a typed
    // decision (the route no longer snapshots the tracker or emits). Built
    // alongside the backend: with no hub the module has no turn state and no
    // fan-out, so a cancel performs the service cancel but reports nothing.
    SessionLifecycle? lifecycle;
    if (backend != null) {
      TurnTracker? turnTracker;
      EventPublisher? emit;
      if (eventHub != null) {
        turnTracker = TurnTracker();
        eventHub.add(turnTracker);
        emit = eventHub;
      }
      // The order store's cleanup listener (issue #292): the read no longer
      // prunes the order map, so the entry of a session the bridge observes
      // being deleted or closed is removed from the store on the event
      // (tapping the same unified stream the turn tracker does). The store
      // is the backend's own (issue #271: one home for the store).
      if (eventHub != null) {
        eventHub.add(OrderStoreCleanup(store: backend.orderStore));
      }
      lifecycle = SessionLifecycle(
        serviceCancel: (id) => backend.service.cancelTurn(id),
        turnTracker: turnTracker,
        emit: emit,
      );
    }
    // The per-session step speed feed (issue #533, spec #532): derived off
    // the event stream the hub ingests — a downstream connection on it (no
    // second upstream subscription, ADR-0001's one-subscription rule), like
    // the turn tracker. Built from the hub's emit; null when this machine
    // has no shared opencode service (no hub), in which case the app's speed
    // header stays empty.
    StepSpeedFeed? stepSpeed = stepSpeedFeed;
    if (stepSpeed == null && eventHub != null) {
      stepSpeed = StepSpeedFeed(emit: eventHub.emit);
    }
    if (stepSpeed != null && eventHub != null) {
      eventHub.add(stepSpeed);
    }
    final dockerBackend =
        docker ?? await BridgeServer._defaultDocker(eventHub, hostAdapter);
    // The docker health probe (issue #759): the default health report's docker
    // verdict, resolved through the docker CLI's run seam. Built only when the
    // report needs one (no injected [health] — an injected report computes its
    // own): the caller's probe wins, else the host probe over the resolved CLI
    // (null when this machine has no docker CLI — the report then answers
    // `not_configured`, the honest scaffold default).
    final dockerProbe =
        dockerHealthProbe ??
        (health == null
            ? await dockerHealthProbeFromHost(host: hostAdapter)
            : null);
    // The AFK subsystem (spec #376, T1): the arming toggle, the parallel-orbs
    // cap, the model, and the AFK session's create/reuse + stored id. Built on
    // the backend (a machine without a shared opencode service has no host to
    // place the AFK session on, so the component degrades to `null`); the app
    // hands it the persisted settings at startup and on every change
    // (in-process; the settings-sync HTTP endpoint of issue #511 drives the
    // same runtime). Built here — before the push dispatch,
    // whose terminal-failure push deep-links to the AFK session through it
    // (spec #376, T5) — so the dispatch's resolver reads it live.
    final afkComponent =
        afk ?? AfkComponent(backend: backend, host: hostAdapter);
    NotifyService? notifyService;
    PushDispatcher? pushDispatcher;
    if (notify != null) {
      notifyService = notify;
    } else {
      (notifyService, pushDispatcher) = await BridgeServer._defaultNotify(
        backend,
        eventHub,
        path: notifyCredential,
        senderFactory: notifySenderFactory,
        // The AFK session's id, read live (spec #376, T5; per repo by
        // spec #407, T3): the terminal-failure push's deep-link — the event
        // carries the repo identity, and the resolver reads **that repo's**
        // stored session at push time, so a (re-)arming is picked up without
        // a rebuild. `null` (no AFK session stored for the repo) ⇒ the
        // failure push is not sent (there is nowhere to go).
        afkSession: afkSessionResolver(afkComponent),
      );
    }
    // The Tailscale state detection (ADR-0014, ticket #654): the tunnel
    // endpoints answer the tailnet lifecycle state through it. The default
    // builds the detector over the host CLI seam (issue #678 — the documented
    // default the code honors; before it the production bridge never built a
    // detector and `GET /api/tunnel` always answered `not_configured`, so the
    // desktop first-launch prompt never fired). The explicit opt-out
    // (`tunnelEnabled: false`, a test's bridge without tunnel support) keeps
    // the detector — and with it the serve and daemon controllers — null, so
    // the endpoints stay at `not_configured` / 404.
    final tunnelDetector = !tunnelEnabled
        ? null
        : tailscale ?? TailscaleStatusDetector();
    // The `tailscale serve` configuration (ADR-0014, ticket #655): built
    // alongside the detector — the serve endpoints answer the serve state
    // through it and drive the configure / reset actions on it. The default
    // carries the on-demand elevation seam (the pkexec fulfillment — the
    // explicit-consent root request the install flow #657 reuses); the
    // bridge port it fronts is the fixed loopback port ADR-0001 preserves.
    // The opt-out bridge (`tunnelEnabled: false`) keeps the serve endpoints
    // at 404.
    final tunnelServeController = tunnelDetector == null
        ? null
        : tailscaleServe ??
              TailscaleServeController(
                bridgePort: defaultPort,
                elevator: PkexecRootElevator(),
              );
    // The `tailscaled` daemon start/stop (ADR-0014, ticket #656): built
    // alongside the serve controller — the daemon endpoints drive the
    // lifecycle-piloted start/stop through it. The default carries the same
    // on-demand elevation seam (the daemon control needs root on Linux); the
    // opt-out bridge (`tunnelEnabled: false`) keeps the daemon endpoints at
    // 404.
    final tunnelDaemonController = tunnelDetector == null
        ? null
        : tailscaleDaemon ??
              TailscaleDaemonController(elevator: PkexecRootElevator());
    // The task service is declared here (before the AFK run service) so the
    // run service's liveness closure can read it live at reconciliation time
    // (the AFK-attributed orbs in flight); it is assigned further below once
    // the orbs + backend exist (issue #260). A test injecting [tasks] keeps
    // its own; the default is built conditionally, then assigned.
    OrbTaskService? taskService = tasks;
    // The AFK Ready gate's admission poller (spec #407, T2, per-project): it
    // iterates the armed repo identities each pass, admitting each newly ready
    // issue through that repo's own `gh` reader (built from that repo's
    // checkout directory). The per-repo checkout directory is resolved from the
    // project list + [repoIdentityOf] (the first list-order project carrying
    // that repo identity — the same fact the session's home reads), and is
    // re-read on each pass (a closed checkout simply drops out until it
    // reappears; a repo with no resolvable directory is inert for the tick).
    // The admission events ride the same fan-out the app's SSE sees; the
    // schedule is driven by [updateAfKSettings] (start when any repo is armed,
    // stop when none is), and the pass is inert without an event hub (no SSE
    // surface for the events).
    //
    // The per-repo `gh` reader builder the AFK consumers read each repo's
    // tracker through (spec #407) — [afkReaderFor], one
    // [GhGitHubReader] per checkout directory — is shared by the Ready-gate
    // poller and the run service. The two name only their own repo-set
    // argument for [afkRepoDirectories] (the poller: the armed
    // repos — admission is new work; the run service: the armed repos plus
    // the repos that still hold rows, so a disarm never strands an in-flight
    // run).
    final afkPoller = eventHub == null
        ? null
        : AfkReadyGatePoller(
            store: afkComponent.store,
            armedRepos: () => afkComponent.settings.armedRepos,
            repoDirectories: () =>
                afkRepoDirectories(afkComponent.settings.armedRepos, backend),
            readerFor: afkReaderFor,
            emitEvent: eventHub,
          );
    // The AFK run service (spec #376, T3; **per repo** by spec #407, T4):
    // the per-repo reader wiring (the same provider/builder pair the
    // Ready-gate poller rides — each row is read through *its own* repo's
    // reader, built from that repo's checkout directory: no more bridge-cwd
    // reads, the #405 incident's class of bug), the component's run store,
    // and the session operations over the composite backend + component —
    // the run's `afk.pr_open` / `afk.failed` events (both carrying the row's
    // repo identity) ride the same fan-out the app's SSE sees. Its pass
    // runs for the life of the bridge (in-flight runs must finish through a
    // disarm, user story #24); the arming gates only its new-work steps,
    // **per the row's repo**. Its startup reconciliation (T6) reads
    // liveness — the AFK-attributed orbs in flight (the task service's
    // persisted fact — the host total, any repo's AFK orb keeps a row live)
    // + the row's repo's AFK session's active state (the sessions repository,
    // per repo) — through this closure; not the service inbox. Built only
    // when there is an event hub (no SSE surface otherwise).
    // The run service's liveness reads the two bridge-side facts live through
    // [afkLiveness]: the AFK-attributed orbs in flight (the task service's
    // persisted fact — the host total, any repo's AFK orb keeps a row live),
    // read through a closure the root supplies over the **live** task service
    // ([taskService], re-armed as the backend resolves, issue #211 — the
    // closure reads the current service, and the helper never names the orb
    // domain's task-service type), plus the row's repo's AFK session's active
    // state (the sessions repository's contract, per repo) — not the service
    // inbox. Built only when there is an event hub (no SSE surface otherwise).
    final afkRuns = eventHub == null
        ? null
        : AfkRunService(
            // In-flight work of a disarmed repo must keep resolving (spec
            // #407: a disarm holds everything — the session and the rows
            // outlive it, the run keeps going): the armed repos **plus** the
            // repos that still hold rows in the store (the poller's wiring
            // stays armed-only — admission is new work).
            repoDirectories: () => afkRepoDirectories({
              ...afkComponent.settings.armedRepos,
              for (final run in afkComponent.store.allRuns()) run.ownerRepo,
            }, backend),
            readerFor: afkReaderFor,
            store: afkComponent.store,
            sessions: CompositeAfkSessions(
              component: afkComponent,
              backend: backend,
            ),
            emitEvent: eventHub,
            // The run service's **per-repo** new-work gate (spec #407, T4):
            // the row's repo in the live armed set — arming B never feeds
            // A's idle runs, a disarm of A never strands A's in-flight runs.
            isArmed: (repo) => afkComponent.isArmed(repo),
            liveness: (repo) => afkLiveness(
              afkComponent,
              (ids) => taskService?.afkOrbsInFlight(ids) ?? 0,
              backend,
              repo,
            ),
          );
    final bridge = BridgeServer._(
      version,
      plumbing,
      health ??
          BridgeServer._defaultHealth(bootstrapOpencode, version, dockerProbe),
      backend,
      fsService,
      eventHub,
      stepSpeed,
      dockerBackend,
      orbBuilder,
      orbService,
      presetStore,
      imageDefaultsStore,
      null, // The task service; assigned below (issue #260).
      tunnelDetector,
      tunnelServeController,
      tunnelDaemonController,
      dockerLogKeepAlive,
      notifyService,
      pushDispatcher,
      // The start-time notify reload inputs (issue #511): the reload
      // endpoint re-runs the start-time reload with them (null in
      // production — the standard resolution and the default transport).
      notifyCredential,
      notifySenderFactory,
      lifecycle,
      bootstrapOpencode,
      afkComponent,
    );
    bridge._afkPoller = afkPoller;
    bridge._afkRuns = afkRuns;
    // The route dispatch table (issue #253, C3): the composition root's route
    // wiring. It is built here — at start, not in the request path — so a
    // wiring change (a new component, a re-tied closure) re-builds the table
    // without the request path churning, and the request path (the table +
    // [_route]) never references the wiring. It is built from the live
    // instance (its handler closures capture the bridge's components), so it
    // runs after the bridge exists and before the port is listened on.
    bridge._routes = bridge._buildRoutes();
    // The spawn surface's task service (issue #99): the host default wires
    // the orb lifecycle service, the composite sessions repository, and — the
    // bridge's **live** notify, read at push time — the push service the
    // completion fallback pushes through (issue #212, #260). The task service
    // holds no mutable notify field (issue #260, acceptance #3): its fallback
    // closure reads the bridge's live [_notify], so a settle after a
    // [reloadNotify] (the Settings service-account save) pushes through the
    // current sender. It is built after the bridge (the closure names it) and
    // before the server listens, so the fallback is wired before a persisted
    // task can settle (the route entries read [_tasks] live per request, so
    // the table built above picks it up). Both the orbs and the backend are
    // required, and both are only built by the bridge itself (a test faking
    // either one injects [tasks], or the spawn endpoints answer 503). The
    // construction itself is the orb domain's one copy ([OrbTaskArmer.
    // buildTaskService], ticket #705) — the deferred re-arm builds through
    // the same function, so the argument list exists once.
    if (taskService == null &&
        orbService != null &&
        backend != null &&
        orbs == null &&
        sessions == null) {
      taskService = OrbTaskArmer.buildTaskService(
        orbs: orbService,
        sessions: backend,
        notify: () => bridge._notify,
        afkGate: () => afkComponent.spawnGate(),
        upstreams: orbUpstreams,
        host: hostAdapter,
        // Issue #853: the preset tier's seams — the task service resolves
        // the spawn's `image` parameter through them (the bridge's stable
        // preset store and orb builder, issue #850).
        presets: presetStore,
        presetImages: orbBuilder,
        // Issue #856: the image-default seam — the task service falls back
        // to the project's image default when a spawn names no image (the
        // bridge's stable image-default store, issue #855).
        imageDefaults: imageDefaultsStore,
      );
    }
    bridge._tasks = taskService;
    // The orb question listener (issue #587): a downstream connection on the
    // hub that turns a `form.created` event on an orb session with a running
    // task into a question-asked notification to the calling session (push +
    // injected message — the same shape as the completion notify). It reads
    // the task service through a lazy closure: this bridge may not have built
    // one yet (no host service descriptor at start), and the re-arm
    // ([OrbTaskArmer], issue #211) builds it later — a direct reference
    // would miss the re-armed instance.
    if (eventHub != null) {
      eventHub.add(OrbQuestionRoute(() => bridge._tasks));
    }
    // The AFK run service's pass (spec #376, T3): it runs for the life of
    // the bridge, armed or not — the arming gates only its new-work steps,
    // so a disarm mid-run lets the in-flight runs finish (user story #24).
    // Stopped by [stop], below.
    afkRuns?.start();
    // The automated lifecycle pass (issue #101, spec §2.10): the bridge is
    // the single actor of orb automation — bridge down = no automation
    // (accepted by construction). Tests arm it explicitly; the pass keeps
    // running until the bridge stops.
    if (autoLifecyclePass) {
      orbService?.startLifecyclePass(interval: lifecyclePassInterval);
    }
    plumbing.listen(bridge._route);
    await bridge._listenOnHostIp();
    // The startup recovery (issue #102, spec §2.11): the bridge owns every
    // start. It runs after the port is bound and unawaited — a crashed
    // host's auto-wakes (each a full boot wait) must never hold up the
    // HTTP surface, and a failed one rides its own catch: the fleet shows
    // the boot-failure/broken states, the bridge stays up.
    if (orbService != null) {
      unawaited(
        orbService.recover().catchError((Object _) {
          // A failed recovery degrades to the boot-failure / broken states
          // (spec §2.11) — never a silent data loss, never a dead bridge.
        }),
      );
    }
    // The completion watcher's re-arm (issue #211, defect #1): when the host
    // sessions repository did not resolve at start (no readable opencode
    // descriptor), the task service was not built and a persisted `running`
    // task would not be watched — the orb auto-wakes and finishes its turn
    // with no one to detect the completion. The backend (the host service)
    // may come up after the bridge does: a failed boot a later `opencode
    // serve` replaces, a slow service, a pre-boot-order relaunch. The orb
    // domain owns the re-arm ([OrbTaskArmer], ticket #705): the root keeps
    // only the live reference (the #597 `OrbQuestionRoute` shape) and the
    // armer's handle for [stop]; the poll loop and the construction are the
    // domain's.
    if (taskService == null &&
        orbService != null &&
        backend == null &&
        orbs == null &&
        sessions == null) {
      bridge._taskArmer = OrbTaskArmer(
        orbs: orbService,
        upstreams: orbUpstreams,
        orbsOf: () => bridge._orbs,
        tasksOf: () => bridge._tasks,
        notify: () => bridge._notify,
        afkGate: () => bridge._afk?.spawnGate(),
        host: hostAdapter,
        // Issue #853: the same stable preset-tier seams the start-time
        // construction wires, so the re-armed service serves the spawn's
        // `image` parameter like it.
        presets: presetStore,
        presetImages: orbBuilder,
        // Issue #856: the same stable image-default seam, so the re-armed
        // service serves the spawn's image-default fallback like it.
        imageDefaults: imageDefaultsStore,
        // The backend resolution is the root's own default (its
        // `_defaultSessions` shape — the sessions composition is concrete
        // cross-domain construction, ADR-0010's "the root is the only
        // concrete-injection site"): the re-arm's own pass, on the same
        // pace, with the same app-owned order store the default builds.
        resolveBackend: () => BridgeServer._defaultSessions(
          orbUpstreams,
          SessionOrderStore(),
          hostAdapter,
        ),
      );
      bridge._taskArmer!.install = (service) => bridge._tasks = service;
      bridge._taskArmer!.armWhenBackendResolves();
    }
    return bridge;
  }

  /// The per-request routing (the closure the HTTP server listens on): a
  /// single dispatch through the [RouteTable] the composition root built
  /// (issue #253, C3). The table's handler closures read the live components
  /// ([_notify], [_tasks]) per request, so [reloadNotify] and the task-service
  /// re-arm are visible to a running bridge without rebinding the port or
  /// re-building the table (issue #24, the Settings save; issue #211).
  Future<void> _route(HttpRequest request) => _routes.dispatch(request);

  /// The host-IP listener (spec §8.5): the plumbing's second listener on the
  /// host's docker-bridge address, so the orb containers reach the bridge as
  /// `http://host.docker.internal:<port>` (the loopback bind never covers it;
  /// a bind failure is degraded mode — see
  /// [BridgeServerPlumbing.listenOnHostIp]).
  Future<void> _listenOnHostIp() => _plumbing.listenOnHostIp(hostDockerHostIp);

  /// The default push dispatch (issue #24): the Firebase service account
  /// from the app-owned config (or `GOOGLE_APPLICATION_CREDENTIALS`), the
  /// Admin-SDK sender (the raw FCM HTTP v1 API stays the fallback,
  /// selected with `OPENCODEBRIDGE_FCM_TRANSPORT=http`), and the three push
  /// events tapped off the event hub. The push body's session title is
  /// resolved with the light single-session identity read (the service's
  /// [OpencodeService.probe] — one targeted request), not a home-list read:
  /// a push is the cheapest of the bridge's reads, so it never re-executes
  /// the home-list composition's per-session waiting lookups (issue #288).
  /// `(null, null)` when this machine has no service account (the setup step
  /// not done), in which case the device-token endpoint reports
  /// `notify_unconfigured`.
  static Future<(NotifyService?, PushDispatcher?)> _defaultNotify(
    SessionsRepository? backend,
    EventHub? hub, {
    String? path,
    Future<FcmSender> Function(FirebaseServiceAccount)? senderFactory,
    // A repo's AFK session id, read live (spec #376, T5; per repo by
    // spec #407, T3): the terminal-failure push's deep-link — the dispatcher
    // resolves it at push time from the event's repo identity, so a
    // (re-)arming is picked up without a rebuild. `null` for the repo ⇒ no
    // AFK session to point at.
    Future<String?> Function(String repo)? afkSession,
  }) async {
    final account = FirebaseServiceAccount.tryLoad(path: path);
    if (account == null) return (null, null);
    final sender = await (senderFactory ?? defaultFcmSender)(account);
    final service = NotifyService(sender: sender);
    // The push body's label: the light identity read (issue #272's
    // [OpencodeService.probe] — the same `GET /api/session/{id}` the detail
    // answers from, without composing the costs, token usage, or the
    // model-registry context limit). One targeted request, no per-session
    // waiting lookups: resolving one id to a title must not re-execute the
    // home-list composition (the slice's most expensive read, issue #288).
    // The resolution itself is the notify domain's push-title module
    // (spec #617 F5, issue #623) — the root hands the dispatcher the
    // resolver closure, not a closure carrying domain logic. A missing
    // session (a 404) or an unreachable service degrades the label to the
    // id — the body fallback — so a push never crashes or empties out.
    final dispatcher = PushDispatcher(
      service,
      sessionLabel: pushTitleResolver(() => backend),
      afkSession: afkSession,
    );
    hub?.add(dispatcher);
    return (service, dispatcher);
  }

  /// Rebuilds the push dispatch after the service-account file changed
  /// (issue #24, the Settings save): delegates the close-old/rebuild
  /// orchestration to the notify domain ([notifyReload]) — the fresh pair
  /// comes from the root's [_defaultNotify] (ADR-0010: the default
  /// construction stays in the root, handed in as the factory) and the root
  /// swaps its two live fields. With a valid service account, push goes live
  /// on the running bridge (no restart); without one, the device-token
  /// endpoint reports `notify_unconfigured` again. [senderFactory] overrides
  /// the default FCM transport (tests). The task service's push fallback
  /// (issue #212, #260) reads [_notify] at push time through its injected
  /// closure, so a completion settling after this reload pushes through the
  /// new sender automatically — the bridge no longer re-points a mutable
  /// field on the task service.
  Future<void> reloadNotify({
    String? path,
    Future<FcmSender> Function(FirebaseServiceAccount)? senderFactory,
  }) {
    final hub = _events;
    final afk = _afk;
    return notifyReload(
      service: _notify,
      dispatcher: _pushDispatcher,
      detach: hub?.remove,
      build: () => BridgeServer._defaultNotify(
        _sessions,
        hub,
        path: path,
        senderFactory: senderFactory,
        // The failure push's deep-link (spec #376, T5; per repo by
        // spec #407, T3): read live, as at start.
        afkSession: afk == null ? null : afkSessionResolver(afk),
      ),
    ).then((result) {
      _notify = result.$1;
      _pushDispatcher = result.$2;
    });
  }

  /// The AFK subsystem's live settings (the values the app last handed the
  /// bridge): the per-repo arming (the set of armed repo identities), the
  /// parallel-orbs cap, and the model — delegated to the component's held
  /// settings.
  AfkSettings get afkSettings => _afk?.settings ?? const AfkSettings();

  /// The in-process AFK settings notification (spec #376, T1; per repo by
  /// spec #407, T3): the app calls it at bridge startup and on every AFK
  /// setting change in Settings; the settings-sync HTTP endpoint (issue
  /// #511) drives the same call, so one runtime serves both. The runtime —
  /// the arming diff, the poller's live re-sync, and the per-repo
  /// fresh-agent bootstrap — lives in the AFK domain ([afkApplySettings]);
  /// the root keeps only this call site. A no-op session-wise when this
  /// bridge has no AFK component (no shared opencode service). Returns the
  /// ensured session ids, one per newly armed repo in the new set's order
  /// (empty when nothing was newly armed, and `null` ids where a repo's
  /// checkout could not be resolved yet).
  Future<List<String?>> updateAfKSettings(AfkSettings settings) {
    final component = _afk;
    if (component == null) return Future.value(const <String?>[]);
    return afkApplySettings(
      component,
      settings,
      poller: _afkPoller,
      runs: _afkRuns,
    );
  }

  /// Where the bridge listens, e.g. `http://127.0.0.1:48201/`.
  Uri get baseUri => _plumbing.baseUri;

  /// The health endpoint, e.g. `http://127.0.0.1:48201/api/health`.
  Uri get healthUri => baseUri.replace(path: healthPath);

  Future<void> stop() async {
    _taskArmer?.stop();
    _taskArmer = null;
    _orbs?.stopLifecyclePass();
    _afkPoller?.stop();
    _afkRuns?.stop();
    _tasks?.close();
    await _plumbing.close();
    await _events?.close();
    await _stepSpeed?.close();
    await _docker?.close();
    await _notify?.close();
    // The host opencode service the app owns (issue #153, ADR-0002/ADR-0008):
    // stopped last (after the surfaces that reach it are closed). A service
    // attached to that the app does not own (the user's / a TUI's) is never
    // touched.
    await _opencodeBoot?.stop();
  }

  /// The default sessions repository: the aggregate [CompositeOpencodeService]
  /// (issue #95, spec §7.2) over the real shared opencode service and every
  /// running orb (reached through the live-orb-upstreams module, issue
  /// #278). Returns `null` when this machine has no shared opencode service
  /// (no service descriptor — the orbs cannot replace the host), in which
  /// case the sessions endpoints report `opencode_unavailable`. The
  /// [orderStore] is injected at construction (issue #271): the default
  /// backend is complete at construction, the store never re-pointed after.
  static Future<SessionsRepository?> _defaultSessions(
    OrbUpstreamSource upstreams,
    SessionOrderStore orderStore, [
    HostPlatformAdapter? hostAdapter,
  ]) async {
    try {
      // The descriptor read routes through the host adapter (issue #596): the
      // same home the booter wrote the descriptor under.
      final host = await OpencodeHttpService.fromHost(host: hostAdapter);
      return SessionsRepository(
        service: CompositeOpencodeService(host: host, upstreams: upstreams),
        orderStore: orderStore,
      );
    } catch (_) {
      return null;
    }
  }

  /// The default event hub (endpoint 14): the aggregate
  /// [CompositeOpencodeEventService] (issue #95, spec §7.3) — one
  /// self-healing upstream `GET /api/event` per live service (the host plus
  /// every running orb, reached through the live-orb-upstreams module, issue
  /// #278) — fanned out to the app SSE connections. Returns `null` when this
  /// machine has no shared opencode service (no descriptor), in which case
  /// endpoint 14 reports `opencode_unavailable`.
  static Future<EventHub?> _defaultEvents(
    OrbUpstreamSource upstreams, [
    HostPlatformAdapter? hostAdapter,
  ]) async {
    try {
      final host = await OpencodeHttpEventService.fromHost(host: hostAdapter);
      return EventHub(
        service: CompositeOpencodeEventService(
          host: host,
          upstreams: upstreams,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  /// The default Docker repository (issue #21): the host docker CLI, its
  /// container exits re-emitted onto the unified stream through the event
  /// hub when there is one. Returns `null` when this machine has no docker
  /// CLI, in which case the docker endpoints report `docker_unavailable`.
  static Future<DockerRepository?> _defaultDocker(
    EventPublisher? emit, [
    HostPlatformAdapter? host,
  ]) async {
    try {
      return await DockerRepository.host(emit: emit, adapter: host);
    } catch (_) {
      return null;
    }
  }

  /// The default orb image pipeline (issue #92; the Windows orbs port,
  /// issue #547, exposes it as the composition seam the tests drive):
  /// the embedded build context materialized into the app-owned dir at
  /// startup, and the image builder over the host docker CLI. Returns
  /// `null` when this machine has no docker CLI (the rebuild endpoint
  /// then reports `docker_unavailable`); a materialization failure
  /// likewise degrades to `null` rather than keeping the bridge from
  /// starting.
  static Future<OrbImageBuilder?> defaultOrbBuilder(
    EventPublisher? emit, [
    HostPlatformAdapter? host,
  ]) => _defaultOrb(emit, host);

  /// The default orb create/list service (issue #93; the Windows orbs
  /// port, issue #547, exposes it as the composition seam the tests
  /// drive): the host docker CLI, the host git CLI, the host user's home
  /// (the mounted `~/.ssh`/`~/.config/gh`, the opencode config+auth
  /// source), and the state root `<home>/.config/opencodebridge/orbs`.
  /// Returns `null` when this machine has no docker CLI, no git CLI, or
  /// no image builder — the orbs endpoints then report
  /// `docker_unavailable`. [presets]/[imageDefaults] are the migration
  /// seams the orb service's legacy update reads (issue #877): the
  /// composition root wires the bridge's stores here, a caller that does
  /// not inject them keeps the no-default legacy behavior.
  static Future<OrbService?> defaultOrbs(
    OrbImageBuilder? builder,
    EventPublisher? emit,
    SessionsRepository? Function()? projectBackend,
    HostPlatformAdapter host, {
    OrbPresetStore? presets,
    OrbImageDefaultStore? imageDefaults,
  }) => _defaultOrbs(
    builder,
    emit,
    projectBackend,
    host,
    presets: presets,
    imageDefaults: imageDefaults,
  );

  static Future<OrbImageBuilder?> _defaultOrb(
    EventPublisher? emit, [
    HostPlatformAdapter? host,
  ]) async {
    final context = OrbBuildContext(host: host);
    try {
      await context.materialize();
    } catch (_) {
      return null;
    }
    final cli = await DockerRepository.hostCli(adapter: host);
    if (cli == null) return null;
    return OrbImageBuilder(
      context: context,
      run: cli.run,
      spawn: cli.spawn,
      emit: emit,
    );
  }

  /// The default orb create/list service (issue #93): the host docker CLI
  /// (the creation sequence's commands) and the host git CLI (the remote
  /// probe and the identity read), the host user's home (the mounted
  /// `~/.ssh`/`~/.config/gh`, the opencode config+auth source), and the
  /// state root `~/.config/opencodebridge/orbs`. The host gh CLI, when
  /// present on the PATH, backs the PR-state read of `list(includePr: true)`
  /// (issue #96): [projectBackend] resolves the project's repo — the
  /// backend does not exist yet when this runs, so it is a getter that
  /// answers `null` until [start] has built it. Returns `null` when this
  /// machine has no docker CLI, no git CLI, or no image builder, in which
  /// case the orbs endpoints report `docker_unavailable`. [presets]/
  /// [imageDefaults] are the migration seams the orb service's legacy
  /// update reads (issue #877).
  static Future<OrbService?> _defaultOrbs(
    OrbImageBuilder? builder,
    EventPublisher? emit,
    SessionsRepository? Function()? projectBackend,
    HostPlatformAdapter host, {
    OrbPresetStore? presets,
    OrbImageDefaultStore? imageDefaults,
  }) async {
    final cli = await DockerRepository.hostCli(adapter: host);
    final gitBinary = await findHostGit(adapter: host);
    if (cli == null || gitBinary == null || builder == null) return null;
    final ghBinary = await findHostGh(adapter: host);
    final home = host.homeDirectory;
    final git = hostGitRunner(gitBinary);
    // The session-move dependencies (issue #97): the host opencode CLI, the
    // host sessions service (the shared-service descriptor), and the
    // project-checkout lookup. Each degrades to `null` — the lifecycle
    // endpoints then answer 503 `opencode_unavailable` — so a host missing
    // one of them still gets the orb list/create/delete.
    final opencodeBinary = await findHostOpencode(adapter: host);
    OpencodeService? hostService;
    try {
      // The descriptor read routes through the host adapter (issue #596).
      hostService = await OpencodeHttpService.fromHost(host: host);
    } catch (_) {
      // No shared-service descriptor on this host: the host sessions
      // service is unreachable (the stop and the move-to-orb refuse with
      // 503).
    }
    return OrbService(
      imageBuilder: builder,
      run: cli.run,
      spawn: cli.spawn,
      git: git,
      home: home,
      stateRoot: Directory(joinUnderHome(home, '.config/opencodebridge/orbs')),
      bridgePort: defaultPort,
      emit: emit,
      opencodeCli: opencodeBinary == null
          ? null
          : hostOpencodeRunner(opencodeBinary),
      hostSessions: hostService,
      // The host endpoint's CLI overlay (issue #792): the stop's import and
      // the move-to-orb's export reach the plain `serve` the bridge booted
      // through `--server` + `OPENCODE_PASSWORD` from the descriptor — the
      // CLI's default resolution would start a managed background service
      // on the already-used port. A missing descriptor degrades to `null`
      // (the moves then refuse rather than fall back to default discovery).
      hostEndpoint: () async {
        try {
          return await readHostOpencodeDescriptor(host: host);
        } catch (_) {
          return null;
        }
      },
      // The project→checkout and the remote-url→repo derivations (spec
      // #617 F5, issue #623): the orb domain's resolver module — the one
      // copy of the project-list rule (the HTTP create and the task module
      // read the same one). [projectBackend] resolves the backend lazily
      // (it does not exist yet when this runs), so the resolvers read it
      // per call.
      checkoutFor: projectBackend == null
          ? null
          : checkoutResolver(() => projectBackend()),
      gh: ghBinary == null ? null : hostGhRunner(ghBinary),
      // The migration seams (issue #877): the orb service's legacy
      // update migrates onto the project's image default through these
      // two stores (the composition root wires the bridge's instances).
      presets: presets,
      imageDefaults: imageDefaults,
      repoFor: ghBinary == null || projectBackend == null
          ? null
          : repoResolver(() => projectBackend(), git),
    );
  }

  /// The default health report (no [health] passed to [start]): the bridge is
  /// up, and the opencode component reflects the host service boot
  /// (issue #153) — `ok` when the app reached (or attached to) a live service,
  /// `unreachable` when the boot was attempted and failed (opencode missing,
  /// no free port, boot timeout), and `not_configured` when nothing was
  /// booted (the default/library start, and client mode). The docker component
  /// resolves the real state through [dockerProbe] (issue #759): the one-shot
  /// probe's verdict (`ok` / `unreachable` / `not_configured`), read once per
  /// health request from the cached verdict — the endpoint stays cheap (no
  /// shell-out per request), and the probe's failure never breaks the health
  /// read (a throw degrades through the route's own guard). A `null` [dockerProbe]
  /// (the default/library start with no docker wiring, or an injected [health])
  /// keeps the docker component at `not_configured` — the honest scaffold default.
  /// [version] (issue #514) is the build marker stamped into the report when the
  /// child was compiled with one (the release build's
  /// `--define=opencodebridge.version=...`), `null` for an unstamped bridge —
  /// the marker is then absent from the wire payload.
  static FutureOr<HealthReport> Function() _defaultHealth(
    OpencodeServiceBooter? bootstrapOpencode, [
    String? version,
    DockerHealthProbe? dockerProbe,
  ]) {
    final ComponentStatus opencode = switch (bootstrapOpencode) {
      null => ComponentStatus.notConfigured,
      _ =>
        bootstrapOpencode.result?.succeeded == true
            ? ComponentStatus.ok
            : ComponentStatus.unreachable,
    };
    return () async {
      final ComponentStatus docker = await _resolveDockerStatus(dockerProbe);
      return HealthReport(
        bridge: ComponentStatus.ok,
        opencode: opencode,
        docker: docker,
        version: version,
      );
    };
  }

  /// The docker component's verdict for the default health report (issue
  /// #759): the probe's verdict, or `not_configured` when there is no probe
  /// (the default/library start with no docker wiring — the honest scaffold
  /// default). A failing probe never breaks the health read: the endpoint
  /// answers the degraded component, never a 500.
  static Future<ComponentStatus> _resolveDockerStatus(
    DockerHealthProbe? dockerProbe,
  ) async {
    if (dockerProbe == null) return ComponentStatus.notConfigured;
    try {
      return await dockerProbe.status();
    } catch (_) {
      return ComponentStatus.unreachable;
    }
  }

  /// The default host opencode service booter (issue #153): the server-mode
  /// on-switch. The app passes it to [start] in server mode only; client mode
  /// never starts opencode. [hostPlatform] is the host-platform adapter
  /// (issue #537) the boot's host seams (the CLI resolution, the lifecycle,
  /// the port holder) resolve through; `null` selects the running host's
  /// adapter.
  static OpencodeServiceBooter defaultOpencodeBooter({
    HostPlatformAdapter? hostPlatform,
  }) => OpencodeServiceBooter(host: hostPlatform ?? hostPlatformAdapter());

  /// The route dispatch table (issue #253, C3 of the turn-outcome series):
  /// the composition root's route wiring. It flattens the previous
  /// ~440-line sequential if-chain over method+path into the thin, ordered
  /// method→path→closure table the request path dispatches through
  /// ([_route] → [RouteTable.dispatch]).
  ///
  /// **The dispatch order — the one explicit, documented sequence (v1.0.0,
  /// ticket #463, the bridge camp's final ticket).** This table concatenates
  /// the per-domain [RouteTable]s in exactly this order, and no other. The
  /// order is load-bearing, not cosmetic: a bare fixed path is matched before
  /// the parameterised session matchers, which would otherwise read it as a
  /// session id. It is pinned by the route shape test
  /// (`test/bridge/core/http/router_test.dart`, "the table has a pinned
  /// shape" — 55 entries, the no-method-filter command catch-all last):
  ///
  ///  1. **events** — the unified event stream (endpoint 14, `GET
  ///     /api/events`, spec §8): the one long-lived SSE stream every consumer
  ///     listens to; a fixed path, first in the sequence.
  ///  2. **notify** — the push registration (`POST /api/notify/device-token`,
  ///     issue #24) and the Settings-save reload (`POST /api/notify/reload`,
  ///     issue #511): bare fixed paths that must dispatch before the session
  ///     matchers (else read as a session id).
  ///  3. **afk** — the AFK settings sync (`POST /api/afk/settings`, issue
  ///     #511): bare fixed path, before the session matchers.
  ///  4. **health** — the reachability report (`GET /api/health`): cross-
  ///     domain (no owning domain), so the route lives in the HTTP core
  ///     (`core/http/health_http.dart`); a bare fixed path.
  ///  5. **fs** — the "New project" file-picker (issue #54): bare fixed
  ///     paths, before the session matchers.
  ///  6. **docker** — the container/compose endpoints (issue #21): bare list
  ///     paths, before the session matchers.
  ///  7. **orb** — the image rebuild, the orb create/list, the model-
  ///     availability probe (issue #495), the spawn surface (dispatch,
  ///     wait, recent tasks, the fleet-health read), the agent-facing orb
  ///     controls, the protected deletion, and the lifecycle actions
  ///     (issues #92/#93/#99/#496): bare fixed paths, before the session
  ///     matchers.
  ///  8. **tunnel** — the Tailscale lifecycle report + the serve
  ///     configuration + the daemon control (ADR-0014, #654–#656): bare
  ///     fixed paths, before the session matchers.
  ///  9. **sessions** — LAST (spec section 5 + the `/` command menu, issue
  ///     #46): its home-list + project reads (`GET /api/sessions`,
  ///     `GET /api/projects`) are bare list paths, so they dispatch before
  ///     the session-id matchers *within* the sessions domain; and the
  ///     per-session command catch-all (no method filter, the command menu's
  ///     fallthrough) is the very last entry — the ordering invariant the
  ///     shape test pins.
  ///
  /// Reordering, inserting, or re-splicing a domain changes the dispatch
  /// order: that is a route-shape change the pinned test will catch. Each
  /// splice below is one numbered line of this sequence (its short pointer
  /// names the domain and its place); the full rationale lives here, not
  /// nine times in the splices.
  ///
  /// Each entry captures the bridge's live components in its handler closure
  /// (the mutable ones — [_notify], [_tasks] — are read per request, so a
  /// [reloadNotify] or a task-service re-arm is visible to the running table
  /// without a re-build). Adding or renaming a route is one entry here plus
  /// its one handler — not a chain.
  RouteTable _buildRoutes() {
    // The live components the entries read. Only [_notify] and [_tasks] are
    // mutable under a running bridge (the Settings-save reload and the
    // task-service re-arm); they are referenced as fields in the closures
    // below, so the running table always sees the current value. The rest are
    // final, so a local read at build time is the value for the bridge's life.
    final health = _health;
    final sessions = _sessions;
    final fs = _fs;
    final events = _events;
    final lifecycle = _lifecycle;
    final docker = _docker;
    final orb = _orb;
    final orbs = _orbs;
    final presets = _presets;
    final imageDefaults = _imageDefaults;
    final tailscale = _tailscale;
    final tailscaleServe = _tailscaleServe;
    final tailscaleDaemon = _tailscaleDaemon;
    final dockerLogKeepAlive = _dockerLogKeepAlive;
    return RouteTable([
      // 1/9 — events (the unified event stream, endpoint 14; see the
      // dispatch-order doc on [_buildRoutes]).
      ...eventsRouteTable(events).entries,
      // 2/9 — notify (push registration, issue #24, and the Settings-save
      // reload, issue #511; before the session matchers — see the
      // dispatch-order doc on [_buildRoutes]). The reload closure re-runs
      // the start-time reload with the start-pinned inputs (issue #511).
      ...notifyRouteTable(
        () => _notify,
        () => reloadNotify(
          path: _notifyCredential,
          senderFactory: _notifySenderFactory,
        ),
      ).entries,
      // 3/9 — afk (the AFK settings sync, issue #511; before the session
      // matchers — see the dispatch-order doc on [_buildRoutes]). The
      // update closure is the bridge's in-process handoff runtime — the
      // endpoint and the app's handoff drive one runtime.
      ...afkRouteTable(updateAfKSettings).entries,
      // 4/9 — health (`GET /api/health`; cross-domain, route in the HTTP
      // core — see the dispatch-order doc on [_buildRoutes]).
      ...healthRouteTable(health).entries,

      // 5/9 — fs ("New project" file-picker, issue #54; before the session
      // matchers — see the dispatch-order doc on [_buildRoutes]).
      ...fsRouteTable(fs).entries,
      // 6/9 — docker (issue #21; before the session matchers — see the
      // dispatch-order doc on [_buildRoutes]).
      ...dockerRouteTable(docker, sessions, dockerLogKeepAlive).entries,
      // 7/9 — orb (image rebuild / catalogue / presets / image-defaults /
      // stack detection / create-list / spawn
      // / agent controls / deletion / lifecycle, issues
      // #92/#847/#850/#855/#867/#93/#99; before the session matchers — see the
      // dispatch-order doc on [_buildRoutes]). The live [_tasks] is
      // read per request (the task-service re-arm, issue #211).
      ...orbRouteTable(
        orb,
        sessions,
        orbs,
        () => _tasks,
        presets,
        imageDefaults,
      ).entries,
      // 8/9 — tunnel (the Tailscale state detection + the serve
      // configuration + the daemon start/stop, ADR-0014/#654/#655/#656;
      // before the session matchers — see the dispatch-order doc on
      // [_buildRoutes]).
      ...tunnelRouteTable(
        tailscale,
        tailscaleServe,
        tailscaleDaemon,
        bridgeVersion: _version,
      ).entries,
      // 9/9 — sessions (LAST — spec section 5 + the `/` command menu, issue
      // #46; its bare list paths precede its own session-id matchers, and the
      // command catch-all is the final entry — see the dispatch-order doc on
      // [_buildRoutes]).
      ...sessionsRouteTable(sessions, events, orbs, lifecycle).entries,
    ]);
  }
}
