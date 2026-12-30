import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../sessions/model/command.dart';
import '../../orbs/model/orb.dart';
import '../../sessions/model/message.dart';
import '../../sessions/model/session.dart';
import '../../sessions/model/session_detail.dart';
import '../../notify/deep_link.dart';
import '../../notify/notify_kind.dart';
import '../afk/afk_spawn_gate.dart';
import '../notify/delivery_policy.dart';
import '../notify/notify_service_contract.dart';
import '../sessions/sessions_repository_contract.dart';
import '../core/opencode/opencode_service.dart';
import 'orb_embedded.dart';
import 'orb_image_builder.dart';
import 'orb_image_default_store.dart';
import 'orb_injection.dart';
import 'orb_model_availability.dart';
import 'orb_preset_dockerfile.dart';
import 'orb_preset_store.dart';
import 'orb_project_resolver.dart';
import 'orb_service.dart';
import 'orb_settle_table.dart';
import '../../orbs/model/orb_state_machine.dart';
import '../events/orb_upstream_source.dart';
import 'orb_task.dart';
import 'orb_upstreams.dart';

/// The caller could not be resolved to a known session or project directory,
/// so the task's project is unknown (`orb_spawn` takes no project — the
/// session knows it, spec §8.2).
class OrbSpawnProjectError implements Exception {
  const OrbSpawnProjectError();
  @override
  String toString() => 'OrbSpawnProjectError()';
}

/// Several orbs exist in the project and none was targeted (spec §8.2's
/// targeting refusal — the tool lists them and retries with an explicit
/// name).
class OrbAmbiguousError implements Exception {
  const OrbAmbiguousError(this.project, this.names);

  final String project;
  final List<String> names;

  @override
  String toString() => 'OrbAmbiguousError($project: $names)';
}

/// The spawn names no image and the project carries no image default (issue
/// #880, contract A of spec #846): the expand phase's all-in-one fallback is
/// retired — the refusal is the caller's typed answer (issue #841's window
/// rule: it settles no record), carrying the preset tier's available names so
/// the caller answers it: name one via the spawn's `image` parameter, or bind
/// one as the project's image default (the app's Orbs tab wizard). There is
/// no implicit fallback image.
class OrbImageRequiredError implements Exception {
  const OrbImageRequiredError(this.presets);

  /// The available preset names — the store's list order (sorted by name);
  /// empty when the tier holds none, and the refusal then names the create
  /// path instead of the list.
  final List<String> presets;

  @override
  String toString() => 'OrbImageRequiredError($presets)';
}

/// No task with this id (the persisted tasks.json is the single source).
class OrbTaskNotFoundError implements Exception {
  const OrbTaskNotFoundError(this.id);

  final String id;

  @override
  String toString() => 'OrbTaskNotFoundError($id)';
}

/// The caller is an agent and the orb is outside its spawn tree (issue
/// #100, spec §8.4): the agent may only control the orbs it spawned itself
/// or had its subagents spawn — never another agent's orb, never the orb it
/// itself runs inside, never a human-created orb.
class OrbPermissionError implements Exception {
  const OrbPermissionError(this.orb);

  final String orb;

  @override
  String toString() => 'OrbPermissionError($orb)';
}

/// The caller lives on an orb (issue #819): the whole management surface
/// (`orb_spawn`, `orb_wait`, `orb_stop`, `orb_delete`, `orb_export`,
/// `orb_sessions`, `orb_message`) is **host-only** — an orb's agent does not
/// manage orbs (it would delegate its own task instead of doing it); it
/// keeps contacting its host through `orb_notify` and the question flow
/// (the orb raises a question, the bridge relays it, the host answers with
/// `orb_answer_question`). This is the runtime refusal — the authoritative
/// layer behind the plugin's in-orb tool policy: the plugin config can drift
/// (stale copies exist), the bridge refuses regardless.
class OrbHostOnlyError implements Exception {
  const OrbHostOnlyError(this.tool);

  /// The management tool the orb-hosted caller tried (the refusal names it).
  final String tool;

  /// The canonical refusal the answer carries in `details`: the identity
  /// steer (you are the dispatched orb — two real incidents showed agents
  /// stopping to ask *who owns this task*), the task steer (do it here, on
  /// your contract branch), and the host-contact steer (orb_notify / the
  /// question tool). Never a bare permission error.
  String get message =>
      'You are the dispatched orb — this task is yours: do it here, on your '
      'contract branch (commit and push; a post-commit hook pushes). '
      '$tool is host-only — an orb does not manage orbs, and delegating your '
      'own task costs the context handoff and confuses the branch artifact. '
      'To reach your host: orb_notify (mid-task flags to the calling '
      'session), or your question tool (the bridge relays the question to '
      'the host, which answers it).';

  @override
  String toString() => 'OrbHostOnlyError($tool)';
}

/// The outcome of an orb's mid-task notify (issue #672, the orb → host
/// direction): what [OrbTaskService.handleNotify] resolved the notifying
/// session to, and whether the message reached the calling session.
enum OrbNotifyOutcome {
  /// The message was injected into the calling session (the one that
  /// dispatched the orb's task via `orb_spawn`).
  delivered,

  /// No running task matches the notifying session (an unknown session, a
  /// manual session, or a settled task): the notify rides the orb's task
  /// identity, so there is no caller to notify — the same early return the
  /// question path ([OrbTaskService.handleQuestionAsked]) takes.
  notOwed,

  /// The task and its caller resolved, but the injection failed (a dead
  /// caller session): the notification is dropped best-effort — the same
  /// contract the question notification keeps (the orb's run continues; the
  /// task's completion is still delivered when it settles).
  injectionFailed,
}

/// The outcome of the settle's push verification (issue #352): [ok] whether
/// the turn may settle `succeeded` (the push is verified), [sha] the
/// remote-verified tip (the artifact's sha, set only when [ok]), and [note]
/// the `ls-remote` evidence — the `push_unverified` settle's summary — that
/// names the positive path (re-dispatch the same task to re-verify and
/// re-push) when the push is not verified.
class _PushVerdict {
  const _PushVerdict({required this.ok, this.sha, this.note = ''});

  /// Whether the turn may settle `succeeded`.
  final bool ok;

  /// The remote-verified tip sha (the report's artifact), or `null`.
  final String? sha;

  /// The `ls-remote` evidence for a failed verification (the settle's
  /// summary), naming the positive path.
  final String note;
}

/// One in-flight task's live state for the fleet-health read (issue #496):
/// the task's record (its `status`, `summary`, branch, …) plus [state] — the
/// task's orb's **current** container state as the fleet read observed it.
///
/// [state] is one of:
///
/// - `running` — the orb's container is up (`running`, or still booting
///   `created`): the task is in flight.
/// - `dead` — the orb's container is `exited`/`dead` and the orb carries no
///   clean-stop marker: the container crashed and the task settled `died` on
///   this read (its [task] is already terminal — the row is included so the
///   caller sees the death in the same read that reported it).
/// - `stopped` — the orb was deliberately stopped (the clean-stop marker is
///   set): the task's work moved to the host and the task stays `running`
///   (not lost, not a death).
/// - `unknown` — the container state could not be read (docker down, or the
///   orb is gone from the list): no conclusion, the task stays `running`.
class OrbTaskFleetRow {
  const OrbTaskFleetRow({required this.task, required this.state});

  /// The task's record (read through its live fields; a `dead` row's task is
  /// the just-settled `died` record).
  final OrbTask task;

  /// The task's orb's current container state (see the class doc).
  final String state;

  Map<String, Object?> toJson() => {
    'id': task.id,
    'orb': task.orb,
    'orbName': task.orbName,
    'project': task.project,
    'branch': task.branch,
    'status': task.status,
    'state': state,
    'summary': task.summary,
    if (task.lastKnown != null) 'lastKnown': task.lastKnown,
    if (task.lastKnownAt != null) 'lastKnownAt': task.lastKnownAt,
    'created': task.created,
    if (task.completed != null) 'completed': task.completed,
  };
}

/// The spawn surface's task service (issue #99 + #100, spec §8): what the
/// bridge does behind the global `orb_spawn`/`orb_wait`/`orb_stop`/
/// `orb_delete`/`orb_export` tools.
///
/// - **Targeting + wake-or-create** (spec §8.2): an explicit orb name wakes
///   or uses that orb, an unused name creates the additional orb (optionally
///   **seeded** from another orb's pushed branch tip, §3.3); no name → the
///   project's single orb: none → create (name derived from the task), one →
///   wake (idempotent — a running orb is returned as-is), several →
///   [OrbAmbiguousError].
/// - **Dispatch**: a fresh session on the orb's service (one session per
///   task), the calling session's model by default, then the task prompt.
/// - **Completion**: the orb session's turn outcome polled on [pollInterval]
///   (spec §7.2: the bridge aggregates the orb's opencode session, so the
///   session detail routes to the orb through the composite). At completion
///   the record takes the status, the agent's summary, the branch, and the
///   PR URL if the branch has one, is persisted, and the completion delivery
///   goes out **through the delivery-policy module** (issue #259's
///   [DeliveryPlan], #260): the in-app injection is the primary channel,
///   retried until it lands (a landed task never re-injects), and the push
///   (the FCM path, issue #24) is the once-sent fallback, armed on the
///   primary's first failure and sent at most once for the delivery's whole
///   life (issue #212, #244). The task record owns the delivery's explicit
///   **owed** / **fallback-sent** facts ([OrbTask.deliveryOwed],
///   [OrbTask.fallbackSent]) — persisted, so a restart resumes the retry
///   without re-sending the fallback — and the plan is rebuilt from them.
/// - **The spawn tree** ([canControl], spec §8.4): the creating-task records
///   are the tree's edges, keyed by session id; every agent-facing orb right
///   is scoped to the caller's tree, the human is unrestricted.
/// - **Persistence**: every task lives in one JSON file (the tasks file,
///   next to the bridge's other app-owned state), rewritten on every change.
///   A restarted bridge resumes watching the tasks that were still running.
///
/// **Outbound dependencies (v1.0.0, ticket #460, ADR-0010)** — every outgoing
/// edge of the orb domain is a sibling's contract or a pure data type, never
/// a sibling's implementation:
///
/// - **sessions** → the [SessionsRepositoryContract] (ticket #458) — done in
///   that phase; the composition root wires the concrete repository. The
///   spawn's model read/set goes through its [SessionsRepositoryContract
///   .service] seam, and the per-orb **model registry** the
///   [modelAvailability] probe reads (ticket #495) is built through the
///   [modelService] function seam — typed on the [OpencodeService] contract,
///   the same contract the repository exposes; the composition root wires
///   the concrete client (the orb's own, from its live-upstream descriptor),
///   never a host-only registry.
/// - **events** → the [OrbUpstreamSource] contract (ticket #456): this
///   service *asks* the source for the per-orb verdict, and the orb domain's
///   own [LiveOrbUpstreams] (`orb_upstreams.dart`) `implements` it — the
///   composition root wires the one shared instance.
/// - **orb lifecycle** → the [OrbTaskContract] seam (spec #617 F1, issue
///   #619): the orb dependency is the narrow contract's eight verbs plus
///   `lastPassword` (the default live-upstreams construction reads), never
///   the [OrbService] concrete; the composition root injects the concrete
///   (`OrbService implements OrbTaskContract`) — its only
///   concrete-injection site.
/// - **docker** → function-typed seams only: the `DockerRunner` /
///   `DockerSpawner` typedefs the image builder and the orb service take by
///   injection (declared in the docker domain, consumed as function types —
///   no `DockerRepository` value ever crosses this domain; the composition
///   root's `DockerRepository.hostCli()` is the only production wiring that
///   touches the implementation, which it may do). The typedefs' value types
///   (`DockerCliResult`, `DockerProcess`) stay imported from the docker
///   domain: they are data types — no behavior, no implementation surface.
///   The `hostDockerHostIp` helper the seam map flagged as a "remaining
///   docker import" was evaluated and found to live in the orb domain
///   itself (`orb_service.dart` — the composition root reads it); there is
///   no cross-domain helper import to move.
/// - **notify** → the [NotifyServiceContract] (ticket #459): the push
///   fallback's [notifyProvider] closure is typed on the contract (see its
///   docs). `delivery_policy.dart` stays a shared value-type module (no
///   notify implementation types, no behavior — pure plan/channel/outcome
///   values the policy's own contract defines the semantics of).
/// - **AFK** → the [AfkSpawnGate] value type only (see [afkGate]).
///
/// The route/handler/path surface (`orbSpawnPath` et al. and their handlers)
/// is intentionally NOT part of this ticket: it moves to the orb domain's own
/// `http/` module in #462 (P8a).
class OrbTaskService {
  OrbTaskService({
    required this.orbs,
    required this.sessions,
    required this.file,
    required this.modelService,
    this.pollInterval = const Duration(seconds: 2),
    this.waitGrace = defaultWaitGrace,
    this.settleIdleWindow = defaultSettleIdleWindow,
    this.settleMissingWindow = defaultSettleMissingWindow,
    this.settleStalledWindow = defaultSettleStalledWindow,
    this.settleResumeIdleWindow = defaultSettleResumeIdleWindow,
    this.notifyProvider = _noNotify,
    this.afkGate = _noAfkGate,
    this.presets,
    this.presetImages,
    this.imageDefaults,
    OrbUpstreamSource? upstreams,
    Random? random,
  }) : _random = random ?? Random(),
       // The task service does not re-derive the composite's routing fact:
       // it takes the live-upstream source and *asks* it for the per-orb
       // verdict (issue #276). The bridge passes its shared module instance
       // (wired once by the composition root, issue #278); a library consumer
       // that does not inject one builds it from the orb service here — the
       // closure seams are the same two facts the composites read (the orb
       // list and the password read), torn off the [OrbTaskContract] the
       // field is typed on: the same two the `orbService` branch of
       // [LiveOrbUpstreams] resolves on the concrete.
       upstreams =
           upstreams ??
           LiveOrbUpstreams(
             orbList: orbs.list,
             orbPassword: orbs.lastPassword,
           ) {
    // The shared injection module method (ticket #735): wired from the two
    // seams the three delivery paths used before — the live task list (the
    // closure reads [_tasks] at call time; the list is `final` and mutated
    // in place) and the sessions service's prompt (read lazily through the
    // closure, so a deferred re-arm is never a captured direct reference).
    _injection = OrbInjection(
      () => _tasks,
      (id, text) => sessions.service.prompt(id, text),
    );
    _load();
    unawaited(_resume());
  }

  /// The orb lifecycle service (wake-or-create, the PR read through the
  /// orb list) — the domain's narrow [OrbTaskContract] seam (spec #617 F1,
  /// issue #619), not the [OrbService] concrete: the task module depends on
  /// the eight verbs it calls plus the `lastPassword` its default
  /// live-upstreams construction reads. The composition root injects the
  /// concrete (`OrbService implements OrbTaskContract`) — the only
  /// concrete-injection site.
  final OrbTaskContract orbs;

  /// The live-upstream facts (issue #274, owned by [orb_upstreams]): the
  /// per-orb reachability verdict this service consults for a missing-read's
  /// conclusiveness (issue #211/#276). The bridge injects its shared module
  /// instance (wired once by the composition root, issue #278); a library
  /// consumer that does not pass one gets a source built from [orbs] — the
  /// same list and password seams the composites read — so the task service
  /// *asks* the module instead of re-deriving the composite's routing fact
  /// itself.
  final OrbUpstreamSource upstreams;

  /// The per-orb model client builder (ticket #495): from the orb's live
  /// upstream descriptor (its ephemeral service url, its derived password)
  /// the builder returns an [OpencodeService] the probe's [modelAvailability]
  /// reads the **per-orb** model registry through — `listModels()` on the
  /// orb's own service, never the composite's host-only registry (which would
  /// silently report the host's models for an orb). The composition root wires
  /// the same HTTP client the composite uses (`OpencodeHttpService`), pointed
  /// at the orb's url/password; the seam is typed on the [OpencodeService]
  /// contract (v1.0.0, ADR-0010) so the orb domain never imports the
  /// concrete HTTP implementation. Required: a spawn without it cannot settle
  /// a `setModel` failure with its own per-orb cause, and the probe cannot be
  /// answered at all.
  final OpencodeService Function(Uri, String) modelService;

  /// The sessions backend (host and orb sessions alike, spec §7.2) — the
  /// domain's narrow [SessionsRepositoryContract] (ticket #458, ADR-0010),
  /// not the [SessionsRepository] implementation the composition root wires
  /// in: the home-list composition ([SessionsRepositoryContract.list], the
  /// completion check's [SessionsRepositoryContract.detailWithActive]) is
  /// its; the raw operations (the project lookup, the model read/set, the
  /// task prompt, the completion injection) are read through its
  /// [SessionsRepositoryContract.service] seam.
  final SessionsRepositoryContract sessions;

  /// The tasks file (`~/.config/opencodebridge/tasks.json`).
  final File file;

  /// The push fallback's live [NotifyServiceContract], read at push time
  /// (issue #212, #260): the out-of-band push a settled task sends when its
  /// caller cannot be reached in-app. The bridge injects this
  /// [NotifyServiceContract? Function()] closure at construction, so the task
  /// service holds **no mutable notify field** for the bridge to re-point on a
  /// reload (issue #260, acceptance #3). The closure reads the bridge's live
  /// notify at push time, so a settle after a `reloadNotify` (the Settings
  /// service-account save) pushes through the current sender; a closure that
  /// returns `null` (push not configured, the default [_noNotify]) leaves the
  /// in-app retry to stand alone.
  ///
  /// The seam is typed on the notify domain's **contract** (v1.0.0, ticket
  /// #459, ADR-0010 — the domain-based rearchitecture), not the
  /// `NotifyService` implementation: the push fallback dispatches its
  /// "Orb X done" push through [NotifyServiceContract.send], and nothing else
  /// of the notify surface is a sibling's business. The composition root
  /// keeps wiring the concrete (`() => _notify`) — the concrete implements
  /// the contract, and the closure's re-read-on-push behavior is unchanged.
  final NotifyServiceContract? Function() notifyProvider;

  /// The default [notifyProvider]: push is not configured, so the closure
  /// returns `null` and the in-app retry owns the delivery alone.
  static NotifyServiceContract? _noNotify() => null;

  /// The AFK spawn-boundary gate (issue #379, reshaped to the set by spec
  /// #407 T5): a closure the bridge wires to the AFK subsystem. It is read
  /// **live** at each spawn — returning the current [AfkSpawnGate] (the set
  /// of AFK session ids — the attribution anchor, the store's
  /// disarming-stable one — and the global cap from the current settings) or
  /// `null` (no repo armed, or no stored AFK session — the cap never
  /// applies, so a library consumer that does not wire the AFK subsystem,
  /// or a disarmed bridge, caps nothing). The default [_noAfkGate] leaves
  /// the cap disengaged.
  ///
  /// The seam is on the AFK domain's **exposed spawn-gate contract**
  /// (v1.0.0, ticket #461, ADR-0010): the orb domain imports ONLY that
  /// file — the [AfkSpawnGate] value type (session ids + cap +
  /// [AfkSpawnGate.isAfk]), a pure data class with no AFK-implementation
  /// dependency — and no AFK implementation (component, run service,
  /// store) ever crosses into it. The closure the composition root wires
  /// (`() => afkComponent.spawnGate()`) is the AFK domain's own read over
  /// the concrete; the edge is typed on the contract, not the concrete, so
  /// no AFK implementation crosses the boundary (the seam was already a
  /// data-type seam in #460; #461 formalizes it as the exposed contract).
  final AfkSpawnGate? Function() afkGate;

  /// The default [afkGate]: the AFK subsystem is not wired, so the cap never
  /// applies (no AFK orbs to count).
  static AfkSpawnGate? _noAfkGate() => null;

  /// The image-preset descriptor store (spec #846, issue #853): the spawn's
  /// `image` parameter resolves through it — the descriptor feeds the create
  /// path (the preset's image is ensured lazily before it, and the answer
  /// stamps the preset's resolved toolchain pins). The composition root
  /// wires it (the bridge's preset store, issue #850); a consumer that does
  /// not inject one cannot serve the parameter — the named
  /// `image_unavailable` refusal answers instead.
  final OrbPresetStore? presets;

  /// The orb image builder (issue #853): the named preset's image is built
  /// lazily before the create ([OrbImageBuilder.ensurePresetImage] — the
  /// two-tier ensure chain, issues #849/#852). The composition root wires
  /// it (the bridge's orb builder); unwired + `image` named → the named
  /// `image_unavailable` refusal.
  final OrbImageBuilder? presetImages;

  /// The per-project image-default store (spec #846, issue #856): the image
  /// default (GLOSSARY: Image default) a spawn that names no `image` falls
  /// back to — a preset-name reference per project, read at the spawn's
  /// expand phase. The composition root wires it (the bridge's
  /// image-default store, issue #855); unwired — or the project carries no
  /// default — the spawn is refused with the available preset list (issue
  /// #880, contract A: the all-in-one fallback is retired).
  final OrbImageDefaultStore? imageDefaults;

  /// The completion poll pace; also the test seam (tests drive completion
  /// with a scripted session detail rather than wall time).
  final Duration pollInterval;

  /// How long a blocking `orb_spawn` (`wait: true`) or an `orb_wait` holds its
  /// response before answering the task as running (issue #143, bounded wait
  /// extended to `orb_wait` by issue #169): the caller's transport (the agent
  /// tool's fetch through Code Mode hop) has its own timeout, and a call that
  /// outlives it looks *unreachable* — the agent retries, and the retry must
  /// not (and now cannot) duplicate the task. The grace window sits under
  /// those timeouts; the caller then polls again, or simply ends its turn and
  /// lets the completion injection wake it (spec §8.3's async path).
  final Duration waitGrace;

  /// [waitGrace]'s default: a long task is normal (a blocking spawn commonly
  /// runs for many minutes), but the agent tool's fetch gives up well before
  /// that, so a bounded answer must come first.
  static const Duration defaultWaitGrace = Duration(seconds: 20);

  /// How long an **idle session without an outcome** must stay that way, on
  /// the completion reads, before the task settles (issue #169): opencode
  /// persists no `outcome` for a turn whose session was migrated to the host
  /// when its orb stopped, so such a session answers 200 without one forever
  /// — without this, the task would run (and the watcher poll) for the life
  /// of the bridge. Time-based, not read-count-based: the watcher and a
  /// concurrent waiter poll the same task, so only wall time distinguishes a
  /// settled turn from a dispatch whose agent has not started its first step.
  final Duration settleIdleWindow;

  /// [settleIdleWindow]'s default: comfortably past any prompt-to-execution
  /// latency, still noise against a task's minutes-long life.
  static const Duration defaultSettleIdleWindow = Duration(seconds: 15);

  /// How long a **missing session** (a 404 — the session is gone) must stay
  /// missing, on the completion reads, before the task settles as failed
  /// (issue #169). Transient service failures (a transport error, a 5xx, a
  /// degraded orb pass routing the read to the host) are not counted: only
  /// the service's own 404 is, and the window absorbs the routing settling.
  final Duration settleMissingWindow;

  /// [settleMissingWindow]'s default: a session the service has reported
  /// gone for a full minute of polling can never report a turn outcome.
  static const Duration defaultSettleMissingWindow = Duration(seconds: 60);

  /// How long an **incomplete step** (the newest non-compaction history row
  /// is an assistant message without a `completed` timestamp — the step is
  /// mid-stream, or waiting out a scheduled provider retry) must stay
  /// incomplete before the task settles the distinct `stalled` status
  /// (issue #673, scenario 3): the in-flight-step check that replaces the
  /// premature idle settle would otherwise hang the task `running` for the
  /// life of the bridge when a stream is orphaned (the message never
  /// completes and no error is ever persisted). The window is comfortably
  /// past any legitimate long generation — a Qwen-class step with heavy
  /// reasoning runs for minutes (the observed 12,954-reasoning-token step
  /// streamed for 218s) — so it fires only on a stream that is genuinely
  /// dead, and the settle names the orphaned-stream cause.
  final Duration settleStalledWindow;

  /// [settleStalledWindow]'s default: ten minutes — well past the longest
  /// observed legitimate generation (a single step streaming for ~4 minutes)
  /// and past any scheduled provider retry's backoff, still bounded against
  /// the life of the bridge.
  static const Duration defaultSettleStalledWindow = Duration(minutes: 10);

  /// How long a **settled** task's orb session must stay active again before
  /// the re-arm fires (issue #673's second gap): a settled task whose session
  /// goes active again (a new turn — resumed via `orb_message`, a steer,
  /// anything) is re-armed back to `running` and re-enters the watcher's
  /// surface, so the resumed turn settles again through the same push gate
  /// when the orb genuinely finishes. The window absorbs the read races
  /// around the settle (a detail read that lands just after the session was
  /// listed active, a restart that reloads a just-settled record): only a
  /// session that stays active for the full window is a real new turn. The
  /// re-arm is **single-shot per resume burst** — once re-armed the record
  /// stays running (the watcher's surface keeps it), and a second burst
  /// (active again after the re-settle) re-arms again.
  final Duration settleResumeIdleWindow;

  /// [settleResumeIdleWindow]'s default: a short window — the resume burst
  /// is a live signal (the session is active), not a slow one; the window
  /// only needs to outlast the settle's own read races, which are on the
  /// order of one or two polls.
  static const Duration defaultSettleResumeIdleWindow = Duration(seconds: 5);

  final Random _random;

  /// The settle verdict decision table (issue #715, spec #698 candidate 12):
  /// the six-path settle decision — facts in, verdict + settle + window
  /// bookkeeping out — the watcher's [_check] is the thin driver of. The
  /// module owns the precedence, the window arithmetic, and the summaries;
  /// the service owns the reads that build the facts and the settle's
  /// effects. Stateless by construction (one const instance is enough).
  final OrbSettleTable _settleTable = const OrbSettleTable();

  /// When each running task's session was first read idle-without-outcome
  /// (issue #169's settle window); any other read clears the entry.
  final Map<String, DateTime> _idleSince = {};

  /// When each running task's session was first read missing (404).
  final Map<String, DateTime> _missingSince = {};

  /// When each running task's session was first read **mid-step** (its
  /// newest non-compaction history row an incomplete assistant message —
  /// issue #673's stalled valve): the wall time the incomplete step was
  /// first seen, measured against [settleStalledWindow]. Any other read
  /// (a completed step, an idle marker, an error) clears the entry, so the
  /// window only ever measures one continuous incomplete step.
  final Map<String, DateTime> _stalledSince = {};

  /// When each **settled** task's session was first read active again after
  /// the settle (issue #673's resume re-arm): the wall time the new turn was
  /// first seen, measured against [settleResumeIdleWindow]. Any non-active
  /// read clears the entry, so only a session that stays active for the full
  /// window re-arms — a read race around the settle (or a restart reloading
  /// a just-settled record) never does.
  final Map<String, DateTime> _resumeActiveSince = {};

  /// The settled tasks under **resume watch** (issue #673's second gap): a
  /// settled task whose orb session may still go active again (a new turn —
  /// resumed via `orb_message`, a steer, anything). The watcher keeps these
  /// on its surface ([_owesWork]) and polls them through [_rearmIfResumed],
  /// so the re-arm fires automatically instead of the host never learning
  /// the orb resumed and finished. A task leaves the watch when its session
  /// is confirmed **gone** (a 404 — the orb was deleted or the session
  /// cleaned up, so no new turn can ever start), or when it is re-armed (the
  /// record is running again — the ordinary surface takes over). The watch
  /// is bounded by the session's own life, not by the bridge's: a deleted
  /// orb's task drops out on the first 404 read.
  final Set<String> _resumeWatched = {};

  /// The retention policy's recency bound (approved behavior change #2,
  /// ticket #449's resolution finding #3, ticket #460): how many **settled**
  /// records per project the task log keeps beyond the liveness buckets (the
  /// running/owed records and the live orbs' creating-task edges — those are
  /// kept regardless of age). Public so the bound can be observed (and the
  /// retention's tests can size their fixtures against it): it is a policy
  /// fact, fixed in #449 — 50, because the AFK `recentTasks` tool reads only
  /// `tasks.slice(0, 5)` per project/caller and the `recentProject` fallback
  /// walks only not-done records, so a settled record past the window is
  /// read by no one.
  static const int recentSettledPerProject = 50;

  /// The live task records, newest first — **bounded by the retention
  /// policy** (approved behavior change #2, ticket #449's resolution finding
  /// #3, ticket #460): every record the bridge keeps is either still owed
  /// work, still a spawn-tree edge of a live orb, or among the project's
  /// [recentSettledPerProject] most recent settled records. Everything else
  /// is pruned from the heap and from `tasks.json` on [_persist] — a
  /// long-lived bridge no longer grows its task log with its lifetime.
  ///
  /// The consumers this bound keeps exactly right (verified in #449, not
  /// re-verified here — no consumer reads the pruned tail):
  ///
  /// - the **completion watcher** operates on the running/owed surface
  ///   ([_owesWork]) — every record it can ever act on is kept by the
  ///   running/owed bucket;
  /// - the **spawn tree** ([_creatingTask] / [canControl]) walks the
  ///   `createdOrb` edges — every edge of a still-alive orb is kept by the
  ///   live-orb-edge bucket, so a pruned record can never break a tree walk;
  /// - the **AFK agent tool** (`recentTasks`) slices the five most recent
  ///   per project/caller from the HTTP read — five is far under
  ///   [recentSettledPerProject];
  /// - the **`/api/orb/tasks` read** serves at most 50 per request, the
  ///   `recentProject` fallback walks only not-done records (the
  ///   running/owed bucket), and the AFK liveness read
  ///   ([_afkOrbsInFlight]) needs only the creating-task edges (the
  ///   live-orb-edge bucket) and their running tasks (the running/owed
  ///   bucket).
  final List<OrbTask> _tasks = [];

  /// The shared injection module method (ticket #735, spec #732 candidate 3):
  /// the running-task-by-session lookup plus the best-effort caller prompt,
  /// owned by [orb_injection.dart] — the three delivery paths (the completion
  /// injection [_sendOn], the question-asked notification, the orb's mid-task
  /// notify) all deliver through it, so the duplicated lookup loops they
  /// carried are gone. Wired from the two seams the paths used before: the
  /// live [_tasks] list and the sessions service's prompt.
  late final OrbInjection _injection;

  /// Per-project spawn serialization: two concurrent spawns of one project
  /// must not both decide "no orb — create".
  final Map<String, Future<void>> _spawningByProject = {};

  /// The delivery plans of the settled tasks, keyed by task id (issue #260):
  /// one [DeliveryPlan] per settled task, the owner of its **owed** /
  /// **once-sent** decisions. Built at settle (a fresh plan), restored after a
  /// restart from the record's persisted facts ([OrbTask.deliveryOwed] /
  /// [OrbTask.fallbackSent]) — the plan itself is never serialized; the record
  /// owns the durable state, and [planFor] rebuilds the plan from it. A
  /// restored plan never re-sends the fallback (the policy's **once-sent**
  /// decision, issue #259).
  final Map<String, DeliveryPlan> _plans = {};

  /// The task ids whose delivery step is in flight (issue #260): the settle's
  /// first delivery and the watcher's retry share the one plan per task, so
  /// exactly one of them may drive a task's delivery at a time — otherwise two
  /// interleaved [DeliveryPlan.attempt] passes could both reach the once-sent
  /// fallback and push twice. The watcher's retry skips a task another pass is
  /// already delivering; the next pass retries it if it is still owed.
  final Set<String> _delivering = {};

  bool _watching = false;
  bool _closed = false;

  /// The persisted + live tasks, newest first.
  List<OrbTask> get tasks => List.unmodifiable(_tasks);

  /// The task with [id], or `null`.
  OrbTask? task(String id) {
    for (final task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  /// Dispatch [task] on the project's orb (spec §8.2) and return it.
  ///
  /// [callerSession] (the calling session id) and [callerDirectory] (its
  /// working directory, as the tool's context reports it) identify the
  /// caller: the project is resolved from the session row, falling back to
  /// the directory; [callerSession] is also the completion-injection target
  /// and the **spawn tree** parent of an orb this call creates (issue #100,
  /// spec §8.4). [orb] (issue #100, spec §8.2) targets by orb **name**: an
  /// existing orb's name wakes-or-uses it, an unused name creates that
  /// additional orb, omitted keeps the single-orb wake-or-create (several
  /// orbs → [OrbAmbiguousError]). [seed] names the orb whose pushed branch
  /// tip the new clone starts from (spec §3.3); it parameterizes a creation
  /// only — with an existing target or no seed orb it is refused.
  /// [model] defaults to the calling session's model. [wait] true (the
  /// tool-facing default) blocks until the task completes; false returns the
  /// dispatched record immediately — the completion watcher then persists
  /// the result and injects the completion message.
  ///
  /// [branch] (issue #353, the one branch contract) is the named branch the
  /// task's work lands on: threaded to [OrbTaskContract.create] when this call
  /// creates the orb (an existing orb keeps its own branch — a wake never
  /// re-names it). `null` keeps the internal `orb/<id>` default.
  ///
  /// [image] (issue #853, spec #846) is the image preset's NAME the new orb
  /// is created on: the descriptor resolves up front (an unknown name is the
  /// family's named 404 `preset_not_found`), its image is ensured lazily
  /// before the create, and the answer stamps the preset's resolved
  /// toolchain pins. A failing build refuses the spawn with the cause named
  /// (issue #854): the refusal settles no record, and the build retries at
  /// the next spawn — a boot/health-gate failure stays distinct (it strikes
  /// at boot, the entrypoint's verdict). Like [branch], it parameterizes a
  /// creation only — a wake keeps the targeted orb's own image. `null` falls
  /// back to the project's image default (issue #856, spec #846) — the preset
  /// name the project carries in [imageDefaults] — when it has one, riding
  /// the very same resolution; a project without one is refused (issue
  /// #880, contract A) with the available preset list — there is no implicit
  /// fallback image.
  ///
  /// [task] is delivered to the orb's agent exactly as given (trimmed, issue
  /// #147) — no prompt text is prepended or appended. [callerSession] and
  /// [dispatchId] are the dispatch identity ([OrbTaskService._retriedTaskOn]).
  Future<OrbTask> spawn({
    required String task,
    ModelRef? model,
    bool wait = true,
    String? orb,
    String? seed,
    String? branch,
    String? image,
    String? callerSession,
    String? callerDirectory,
    String? dispatchId,
  }) async {
    final trimmed = task.trim();
    if (trimmed.isEmpty) {
      throw const OrbSpawnProjectError();
    }
    final projectId = await _resolveProject(callerSession, callerDirectory);
    // Serialize per project so concurrent spawns wake-or-create one orb.
    final previous = _spawningByProject[projectId] ?? Future<void>.value();
    final gate = previous.then((_) {}, onError: (_) {});
    final done = Completer<void>();
    final result = gate.then((_) async {
      try {
        return await _spawnLocked(
          projectId: projectId,
          task: trimmed,
          model: model,
          orb: orb?.trim(),
          seed: seed?.trim(),
          branch: branch?.trim(),
          image: image?.trim(),
          callerSession: callerSession,
          callerDirectory: callerDirectory,
          dispatchId: dispatchId,
        );
      } finally {
        done.complete();
        if (_spawningByProject[projectId] == done.future) {
          _spawningByProject.remove(projectId);
        }
      }
    });
    _spawningByProject[projectId] = done.future;
    final dispatched = await result;
    if (!wait) return dispatched;
    return _awaitCompletion(dispatched, grace: waitGrace);
  }

  Future<OrbTask> _spawnLocked({
    required String projectId,
    required String task,
    ModelRef? model,
    String? orb,
    String? seed,
    String? branch,
    String? image,
    String? callerSession,
    String? callerDirectory,
    String? dispatchId,
  }) async {
    // The AFK parallel-orbs cap (issue #379, spec #376 T4) is admitted
    // **before** any orb is created — a refusal must not leak a container.
    // The idempotent retry (issue #143, tightened by #147) is answered first,
    // so a re-send of a running task returns that task, never a cap refusal:
    // the retry needs the target orb, resolved here **without creating it**
    // (a fresh clone has no running task, so a new-orb spawn is never a
    // retry).
    final gate = afkGate();
    // The pre-record window (issue #841, closing #757's gap): the targeting
    // runs before any record exists — a throw here used to escape to the
    // #798 catch-all 500 with no durable fact of the attempt (the EMFILE
    // spawn failure the incident showed). A real failure (not the caller's
    // typed answer) settles a best-effort `failed` record here, then
    // rethrows; the typed answers stay unrecorded — they are the answer the
    // caller acts on, never a failed task.
    String? existingOrbId;
    final Map<String, Object?>? preset;
    final OrbRecord record;
    final bool created;
    try {
      existingOrbId = await _existingTargetOrbId(projectId, orb);
      if (existingOrbId != null) {
        // A retry of a dispatch that is already running on the target orb
        // returns that task — a retried spawn (the caller's transport timed out
        // or the agent repeats the same call) is not a second task. The identity
        // is the raw caller text (exactly what was delivered) plus the calling
        // session and, when the caller sends one, its dispatch id — never a
        // lossy normalization. The per-project serialization above makes
        // check-then-dispatch race-free.
        final retried = _retriedTaskOn(
          existingOrbId,
          task,
          callerSession,
          dispatchId,
        );
        if (retried != null) return retried;
      }

      // The AFK cap itself (spec #376 T4, reshaped by #407 T5): an
      // AFK-attributed spawn (its caller session is **any** AFK session in the
      // gate's set — the bridge's own persisted facts) that would put AFK orbs
      // in flight above the cap is refused, the answer carrying the counter (in
      // flight vs cap) and the positive path (wait for a slot, then
      // re-dispatch). The refusal does not end the agent's turn: it has
      // already read the issue and composed the orb prompt; it waits for a
      // slot and re-dispatches. The counter is the **host total** — all
      // AFK-attributed orbs in flight across all repos (arming two repos never
      // doubles orbs in flight) — and a developer spawn (a caller session in
      // no AFK session) is never capped; with no AFK session there are no AFK
      // orbs to count.
      if (gate != null && gate.isAfk(callerSession)) {
        final inFlight = _afkOrbsInFlight(gate.sessionIds);
        if (inFlight >= gate.cap) {
          throw OrbRefusalError(
            OrbRefusalError.afkCap,
            'the AFK parallel-orbs cap is reached: $inFlight in flight of '
            '${gate.cap}. Wait for a slot to free up, then re-dispatch this '
            'task.',
          );
        }
      }

      // Issue #853: the `image` parameter resolves up front — the preset's
      // descriptor (an unknown name is the family's named 404
      // `preset_not_found`, settled no record: it is the caller's typed
      // answer), and the seams the create path needs (unwired + an image
      // named → the named `image_unavailable` refusal). The descriptor
      // feeds the create path only — like [branch], a wake keeps the
      // targeted orb's own image — and the ensure runs inside the create
      // ([_createOrb]/[_createSeeded]), so a wake never builds. Issue #856
      // (spec #846): a spawn that names none falls back to the project's
      // image default (the preset-name reference [imageDefaults] holds per
      // project) — the very same resolution rides it, and so does everything
      // downstream (the lazy ensure inside the create, the `ocb.image`
      // label, the stamp). Issue #880 (contract A): a spawn that resolves to
      // no image — no `image` parameter, no project default — is refused
      // with the preset tier's available names: the all-in-one fallback is
      // retired, and the refusal settles no record (the caller's typed
      // answer).
      var imageName = image;
      final defaults = imageDefaults;
      if ((imageName == null || imageName.isEmpty) && defaults != null) {
        final fallback = defaults.get(projectId);
        if (fallback != null && fallback.isNotEmpty) {
          imageName = fallback;
        }
      }
      if (imageName != null && imageName.isNotEmpty) {
        final store = presets;
        final imageBuilder = presetImages;
        if (store == null || imageBuilder == null) {
          throw const OrbRefusalError(
            OrbRefusalError.imageUnavailable,
            'the bridge has no preset image pipeline wired — an image '
            "spawn (a named image or the project's image default) needs "
            'the preset store and the image builder',
          );
        }
        preset = await store.require(imageName);
      } else {
        // Issue #880 (contract A): name one, or bind one — there is no
        // implicit fallback image. The refusal carries the tier's available
        // names, so it needs the preset store; the unwired bridge answers
        // the pipeline family's named refusal instead (the list would be
        // unreadable there).
        final store = presets;
        final imageBuilder = presetImages;
        if (store == null || imageBuilder == null) {
          throw const OrbRefusalError(
            OrbRefusalError.imageUnavailable,
            'the bridge has no preset image pipeline wired — a spawn that '
            'names no image and a project that carries no image default '
            'needs the preset store and the image builder',
          );
        }
        throw OrbImageRequiredError([
          for (final row in await store.list()) '${row['name']}',
        ]);
      }

      (record, created) = await _targetOrCreateOrb(
        projectId,
        task,
        orb,
        seed,
        branch: branch,
        preset: preset,
      );
    } catch (e) {
      // The typed answers are the caller's, never recorded (issue #841): a
      // refusal, an ambiguity, a project refusal, an unknown preset name
      // (issue #853's `preset_not_found`), a missing image (issue #880's
      // `image_required`), or a failed image build (issue #854's
      // `docker_build_failed`) is the answer the caller acts on;
      // only a real failure (the spawn could not proceed — a boot failure,
      // the entrypoint's verdict, spec §6.4/§6.5) settles the pre-window
      // record. The build refusal names its cause and settles nothing: the
      // build retries at the next spawn — the failure is never cached (the
      // per-tag build lock releases when the failed build settles). The
      // caller-orb lookup inside is best-effort.
      if (e is! OrbRefusalError &&
          e is! OrbAmbiguousError &&
          e is! OrbSpawnProjectError &&
          e is! OrbPresetNotFoundError &&
          e is! OrbImageRequiredError &&
          e is! OrbImageBuildError) {
        await _settleSpawnPreFailure(
          projectId: projectId,
          task: task,
          orb: orb,
          existingOrbId: existingOrbId,
          error: e,
          callerSession: callerSession,
          callerDirectory: callerDirectory,
        );
      }
      rethrow;
    }
    // Issue #853/#880: the answer stamps the image the orb runs on — the
    // preset's resolved pins when this spawn created an orb (issue #880:
    // every create resolves a descriptor up front — the named `image` or
    // the project's default; the all-in-one's null case is retired), the
    // embedded toolchain on a wake (a wake keeps the targeted orb's own
    // image, issue #354 — never the default's pins).
    final toolchain = created
        ? OrbPresetDockerfile.toolchainPins(preset)
        : OrbEmbedded.toolchain;
    if (created) {
      // The retention's liveness fact: this spawn just created the orb —
      // the spawn's own list read predates the create, so the id is added
      // here (its edge record is the spawn tree's edge into the new orb).
      _knownAliveOrbs?.add(record.id);
    }

    // The orphan adoption (issue #757, part 2): when the targeting resolved
    // an **existing** orb (`created` false) yet no durable record carries a
    // creating edge into it — the orphan state (the record a failed spawn
    // lost before it landed, or a container created outside this path) —
    // this spawn ADOPTS it: its records carry the creating edge (this
    // spawn's callerSession/callerOrb), so `canControl` walks back to the
    // spawning agent instead of ending the chain at "human-created" (the
    // orb permanently outside every spawn tree, #757's cascade). Computed
    // once, before any record is written: an existing creating record ends
    // the check `false`, so the edge is never fabricated over an existing
    // one and a second spawn never duplicates it (idempotent).
    final adopted = _creatingTask(record.id) == null;

    // The spawn atomicity (issue #757, part 1): from here on, every throw
    // must not leave the created orb without a record — the record IS the
    // spawn tree's edge (an unrecorded created container is an orphan every
    // `canControl` walk refuses forever: the #757 cascade — HTTP 200 with no
    // task row, the orb permanently outside every spawn tree). A settled
    // record this spawn already wrote (`refused`, `model_unavailable`) is
    // terminal and carries its own edge; only a still-running one — the
    // spawned record between its insert and its settle — settles `failed`
    // here, carrying the cause, and persists.
    OrbTask? spawnedRecord;
    var recordSettled = false;
    try {
      // The orb's busy-orb refusal (issue #351): the target orb already runs a
      // task, and this dispatch is not its idempotent retry (checked above).
      // The dispatch is refused up front — never stacked behind the running
      // task (which would serialize the "parallel" work onto one orb's single
      // `orb/<id>` branch) and never answered as a plain "running". A spawn
      // that just created its orb (a fresh clone) has no task yet, so it is
      // unaffected — a distinct `orb` name stays the parallel path.
      final busy = _busyTaskOn(record.id);
      if (busy != null) {
        throw OrbRefusalError(
          OrbRefusalError.orbBusy,
          'the orb ${record.name} already runs task ${busy.id}. Dispatch with a '
          'distinct "orb" name for parallel work, or wait for the task to '
          'complete.',
        );
      }

      // The orb's boot proved the agent cannot execute (issue #149, spec §6.8):
      // an existing orb's refusal already fired in the targeting, and an orb
      // this spawn just created can boot straight into `broken:shell`. The
      // surface's answer is a settled `refused` record — nothing is dispatched
      // onto it, and `orb_wait`/the card carry the boot's own reason.
      if (OrbState.parse(record.state).isBrokenShell) {
        final refused = OrbTask(
          id: 'task_${_token()}',
          orb: record.id,
          project: record.project,
          orbName: record.name,
          branch: record.branch,
          session: '',
          callerSession: callerSession,
          callerDirectory: callerDirectory,
          callerOrb: await _hostOrbOf(callerSession ?? ''),
          createdOrb: created,
          task: task,
          created: DateTime.now().millisecondsSinceEpoch,
          status: 'refused',
          summary: record.bootReason ?? 'no usable shell',
          completed: DateTime.now().millisecondsSinceEpoch,
          // The image's toolchain (issue #354): the answer carries it even on a
          // refusal — it is a property of the image, not of the run. Issue
          // #853: the preset's resolved pins when this spawn created the orb
          // on a named preset (the stamp variable above).
          toolchain: toolchain,
        );
        _tasks.insert(0, refused);
        _persist();
        return refused;
      }

      // The task's session on the orb's service (one session per task, so the
      // turn outcome is unambiguous for completion detection).
      final session = await orbs.createSessionOnOrb(record.id);

      // The model: the caller's explicit one, else the calling session's
      // (spec §8.2's default). A `setModel` failure used to be swallowed here
      // (the session kept its default) — the orchestrator then found out the
      // work ran on the wrong model, if at all. Now it settles the spawn
      // `model_unavailable` (ticket #495): the task is never dispatched onto a
      // model the orb's service will not run, and the summary carries the
      // probe's own per-orb cause + recovery path, so the answer is actionable
      // instead of a silent default-model run.
      final effective = model ?? await _callerModel(callerSession);
      if (effective != null) {
        try {
          await sessions.service.setModel(session.id, effective);
        } catch (_) {
          final availability = await modelAvailability(record.id, effective);
          // The registry says the model is served but the set still failed
          // (a transient application failure): the cause/recovery are the
          // probe's null pair, so name the transient fact directly. The
          // dispatch can never run on the requested model, so it still
          // settles — never re-dispatched onto the default.
          final cause = availability.available
              ? 'the model could not be applied to the orb\'s session (the '
                    'registry serves it, but the set failed)'
              : availability.cause!;
          final recovery = availability.available
              ? 're-dispatch the task'
              : availability.recovery!;
          final unavailable = OrbTask(
            id: 'task_${_token()}',
            orb: record.id,
            project: record.project,
            orbName: record.name,
            branch: record.branch,
            // The session WAS created: it stays idle on the orb's default
            // model (an accepted minor leak — the task is not dispatched
            // onto it, so nothing runs).
            session: session.id,
            callerSession: callerSession,
            callerDirectory: callerDirectory,
            callerOrb: await _hostOrbOf(callerSession ?? ''),
            // The adoption (issue #757, part 2): the edge exists from this
            // spawn on — the spawn targeted the orb and created its session
            // on it, so the settled record carries the creating edge too
            // (an orphan adopted here stays adopted when the model fails).
            createdOrb: created || adopted,
            task: task,
            created: DateTime.now().millisecondsSinceEpoch,
            status: 'model_unavailable',
            summary: '$cause. To recover, $recovery.',
            completed: DateTime.now().millisecondsSinceEpoch,
            // The image's toolchain (issue #354): the answer carries it even
            // on a refusal — it is a property of the image, not of the run.
            // Issue #853: the preset's resolved pins when this spawn created
            // the orb on a named preset (the stamp variable above).
            toolchain: toolchain,
          );
          _tasks.insert(0, unavailable);
          _persist();
          return unavailable;
        }
      }

      final dispatched = OrbTask(
        id: 'task_${_token()}',
        orb: record.id,
        project: record.project,
        orbName: record.name,
        branch: record.branch,
        session: session.id,
        callerSession: callerSession,
        callerDirectory: callerDirectory,
        callerOrb: await _hostOrbOf(callerSession ?? ''),
        // The orphan adoption (issue #757, part 2): `created || adopted` —
        // the create made the edge, or the spawn adopted an orphan
        // container the targeting resolved with no creating record (the
        // check ran once, before any record was written: an existing edge
        // is never fabricated over, a second spawn never duplicates it).
        createdOrb: created || adopted,
        task: task,
        textHash: _textHash(task),
        dispatchId: dispatchId?.trim(),
        created: DateTime.now().millisecondsSinceEpoch,
        // The sandbox image's toolchain (issue #354, acceptance #1): the
        // driver reads the toolchain off the spawn answer instead of spending
        // a probe orb. It is the image definition's own pins —
        // `OrbEmbedded.toolchain` parses the Dockerfile's ARG defaults — so a
        // pin that moves there moves the answer with it (never a prose copy).
        // Issue #853: the preset's resolved pins when this spawn created the
        // orb on a named preset (the stamp variable above).
        toolchain: toolchain,
      );
      spawnedRecord = dispatched;
      _tasks.insert(0, dispatched);
      _persist();

      try {
        await sessions.service.prompt(session.id, task);
      } catch (e) {
        // The dispatch itself failed: the task can never run, so it settles
        // failed right here (and the caller sees the error).
        spawnedRecord = null;
        dispatched.status = 'failed';
        dispatched.summary = 'the task prompt could not be delivered: $e';
        dispatched.completed = DateTime.now().millisecondsSinceEpoch;
        _persist();
        // A record exists for this spawn (settled failed) — the outer
        // atomicity guard must not write a second one.
        recordSettled = true;
        rethrow;
      }
      // The dispatch landed: the record is dispatched, not a spawn failure —
      // the atomicity guard no longer owns it (the watcher settles it).
      spawnedRecord = null;
      _startWatching();
      return dispatched;
    } catch (e) {
      // The record this spawn wrote and no settle claimed yet settles
      // `failed` here — the edge exists (the spawn tree walks back to the
      // spawning agent), the caller sees the failure, and a re-dispatch
      // retries onto the recorded orb. The already-settled shapes
      // (`refused`, `model_unavailable`) returned above and are never
      // touched.
      final orphan = spawnedRecord;
      if (orphan != null) {
        orphan.status = 'failed';
        orphan.summary = 'the spawn failed before it dispatched the task: $e';
        orphan.completed = DateTime.now().millisecondsSinceEpoch;
        _persist();
      } else if ((created || adopted) &&
          !recordSettled &&
          !(e is OrbRefusalError && e.code == OrbRefusalError.orbBusy)) {
        // The spawn's window before the record was written (the session
        // create on the orb, the model probe): the throw left the created
        // orb without a record — exactly the unrecorded-container state
        // part 2's adoption repairs, but a settled record written here
        // makes the edge exist from the start (no adoption window, no
        // window where a concurrent `canControl` answers "human-created").
        // The wake path (issue #798): a woken orphan's failure must leave the
        // same failed/adoption record, carrying the creating edge — only the
        // `orbBusy` refusal is excluded, since the orb already runs a task
        // whose own record owns its edge. The caller-orb lookup is
        // best-effort: it must never lose the fallback record.
        String? callerOrb;
        try {
          callerOrb = await _hostOrbOf(callerSession ?? '');
        } catch (_) {
          // Best-effort: the record still carries the creating edge.
        }
        final failed = OrbTask(
          id: 'task_${_token()}',
          orb: record.id,
          project: record.project,
          orbName: record.name,
          branch: record.branch,
          session: '',
          callerSession: callerSession,
          callerDirectory: callerDirectory,
          callerOrb: callerOrb,
          createdOrb: created || adopted,
          task: task,
          created: DateTime.now().millisecondsSinceEpoch,
          status: 'failed',
          summary: 'the spawn failed before it dispatched the task: $e',
          completed: DateTime.now().millisecondsSinceEpoch,
          // Issue #853: the preset's resolved pins when this spawn created
          // the orb on a named preset (the stamp variable above).
          toolchain: toolchain,
        );
        _tasks.insert(0, failed);
        _persist();
      }
      rethrow;
    }
  }

  /// The pre-record window's failed settlement (issue #841, closing #757's
  /// gap): the targeting window before the spawned record exists — a throw
  /// that is **not** the caller's typed answer (a refusal, an ambiguity, a
  /// project refusal) settles a best-effort `failed` record here, so the
  /// caller sees a settled task instead of only the HTTP 500 (the #798
  /// catch-all), and the spawn surface keeps a durable fact of the attempt.
  ///
  /// The record carries no creating edge ([createdOrb] false) and the
  /// target's id only when the list read resolved one: the window never
  /// resolved the created orb's id with certainty — an orb the create left
  /// behind is adopted by the next spawn (#757 part 2), never fabricated
  /// over here. The caller-orb lookup is best-effort: it must never lose the
  /// record.
  Future<void> _settleSpawnPreFailure({
    required String projectId,
    required String task,
    required String? orb,
    required String? existingOrbId,
    required Object error,
    required String? callerSession,
    required String? callerDirectory,
  }) async {
    String? callerOrb;
    try {
      callerOrb = await _hostOrbOf(callerSession ?? '');
    } catch (_) {
      // Best-effort: the record still settles the attempt.
    }
    final failed = OrbTask(
      id: 'task_${_token()}',
      orb: existingOrbId ?? '',
      project: projectId,
      orbName: orb ?? '',
      branch: '',
      session: '',
      callerSession: callerSession,
      callerDirectory: callerDirectory,
      callerOrb: callerOrb,
      createdOrb: false,
      task: task,
      created: DateTime.now().millisecondsSinceEpoch,
      status: 'failed',
      summary: 'the spawn failed before it dispatched the task: $error',
      completed: DateTime.now().millisecondsSinceEpoch,
      // The image's toolchain (issue #354): the answer carries it even on a
      // failure — it is a property of the image, not of the run.
      toolchain: OrbEmbedded.toolchain,
    );
    _tasks.insert(0, failed);
    _persist();
  }

  /// Block until the task completes; returns the settled record (an
  /// already-completed task returns immediately). Used by `wait: true` and
  /// by the tool-facing `orb_wait`.
  ///
  /// [grace] (the bounded blocking wait, issue #143) caps how long the call
  /// holds: when set and the task is still running at the deadline, the task
  /// is returned **as it stands** (`status: running`) — the watcher keeps
  /// polling, so a later call still sees the task through, and the
  /// completion injection (spec §8.3) wakes the caller when it settles.
  ///
  /// Every caller passes [waitGrace] (issue #169): an unbounded wait holds the
  /// HTTP response past the agent tool's own fetch timeout, and the caller
  /// reads the killed connection as "the bridge is unreachable" — the bridge
  /// is up, only its answer came too late. A long task is the norm; the wait
  /// is bounded to match.
  ///
  /// [dispatchId] (issue #147) is the caller's own id for this dispatch, when
  /// it sends one: a retry carries the same id and returns the running task
  /// whatever its text, and a dispatch under a new id is always a new task.
  ///
  /// [callerSession] (issue #100, spec §8.4) scopes the wait right to the
  /// caller's spawn tree: an agent waits for the tasks of its own tree —
  /// and always for a task it dispatched itself (the `wait: false` →
  /// `orb_wait` flow); `null` is the human, unrestricted.
  Future<OrbTask> wait(String taskId, {String? callerSession}) async {
    final found = task(taskId);
    if (found == null) throw OrbTaskNotFoundError(taskId);
    if (callerSession != null &&
        callerSession.isNotEmpty &&
        found.callerSession != callerSession &&
        !await canControl(callerSession: callerSession, orbId: found.orb)) {
      throw OrbPermissionError(found.orb);
    }
    return _awaitCompletion(found, grace: waitGrace);
  }

  Future<OrbTask> _awaitCompletion(OrbTask target, {Duration? grace}) async {
    if (target.isDone) return target;
    // Poll the shared record — any path that completes the task (this call,
    // the watcher, a concurrent waiter) settles this one too. A closed
    // service ends the wait with the record as it stands.
    final deadline = grace == null ? null : DateTime.now().add(grace);
    while (!target.isDone && !_closed) {
      try {
        await _check(target);
      } catch (_) {
        // A transient service failure: the next pass retries.
      }
      if (target.isDone) break;
      if (deadline != null && !DateTime.now().isBefore(deadline)) break;
      await Future<void>.delayed(pollInterval);
    }
    return target;
  }

  /// The running task of orb [orbId] that this dispatch retries, or `null`
  /// (issue #143, tightened by #147): the idempotent dispatch's already-running
  /// match.
  ///
  /// A dispatch is identified by the **raw caller text** [task] (trimmed —
  /// exactly what was delivered to the agent, never a normalized or partial
  /// form), the **caller identity** [callerSession], and [dispatchId] when the
  /// caller sent one. So:
  /// - two different texts are two tasks, even when one contains the other,
  ///   differs only by punctuation, or a retyped variant dedups against the
  ///   running one (the #147 bug bound a later follow-up to an earlier task and
  ///   the bridge ran the wrong work);
  /// - different callers are different tasks — a reply to caller B is never
  ///   dropped because caller A's task is running;
  /// - a transport retry of the *same* dispatch repeats the raw text and the
  ///   same caller session (#143) and so returns the running task, and a
  ///   caller-sent [dispatchId] narrows that further: the same id retries,
  ///   a different id is a new task.
  ///
  /// A record that still says `running` is trusted: the watcher settles
  /// completions on its own pace (the poll interval), while a retry arrives
  /// within the caller's timeout — so shrinking the window on the live
  /// session listing is unnecessary.
  OrbTask? _retriedTaskOn(
    String orbId,
    String task,
    String? callerSession,
    String? dispatchId,
  ) {
    final id = dispatchId?.trim() ?? '';
    final textHash = _textHash(task);
    for (final running in _tasks) {
      if (running.orb != orbId || running.isDone) continue;
      // The text hash compares the raw bytes the agent was given — no
      // normalization, so nothing but an identical text can collide.
      if (running.textHash != textHash) continue;
      if (id.isNotEmpty && running.dispatchId != id) continue;
      // No caller (the human): the raw text is the whole identity.
      if (running.callerSession == null) return running;
      if (callerSession == null || callerSession.isEmpty) continue;
      if (running.callerSession == callerSession) return running;
    }
    return null;
  }

  /// The first not-done task running on orb [orbId], or `null` (issue #351):
  /// the busy-orb refusal's running task.
  ///
  /// A fresh orb this spawn just created has no task yet, so it is never
  /// busy; a wake-or-create target is. The check is keyed by the orb **id**,
  /// so a dispatch to a *different* orb is unaffected — parallelism still
  /// works, the refusal only stops a second task stacking on *this* orb's
  /// single `orb/<id>` branch.
  ///
  /// The idempotent retry check ([_retriedTaskOn]) runs first and returns
  /// early (issue #143/#147): by the time this check runs, the dispatch
  /// cannot be the retry of the orb's running task, so no exclusion is
  /// needed — any running task found here is a *different* task, and the
  /// refusal is correct.
  OrbTask? _busyTaskOn(String orbId) {
    for (final running in _tasks) {
      if (running.orb != orbId || running.isDone) continue;
      return running;
    }
    return null;
  }

  /// The id of the target orb **if it already exists** (issue #379, spec
  /// #376 T4): the idempotent-retry check runs before the AFK cap and before
  /// any orb is created, so it resolves the target without creating it.
  /// `null` when the spawn would create a new orb — a fresh clone has no
  /// running task, so there is nothing to retry against. The resolution
  /// mirrors [_targetOrCreateOrb]'s targeting (an explicit name, else the
  /// project's single orb) minus the create; the ambiguous and the error
  /// cases are left to [_targetOrCreateOrb] to answer.
  Future<String?> _existingTargetOrbId(String projectId, String? orb) async {
    final rows = await _listOrbs();
    final inProject = [
      for (final row in rows)
        if (row.project == projectId && !OrbState.parse(row.state).isOrphan)
          row,
    ];
    if (orb != null && orb.isNotEmpty) {
      final named = [
        for (final row in inProject)
          if (row.name == orb) row,
      ];
      if (named.length == 1) return named.single.id;
      return null; // New name (would create) or ambiguous (let it throw).
    }
    if (inProject.length == 1) return inProject.single.id;
    return null; // None (would create) or several (let it throw).
  }

  /// The number of **AFK-attributed orbs in flight** (issue #379, spec
  /// #376 T4; reshaped to the host total by spec #407 T5): the counter the
  /// parallel-orbs cap is enforced against.
  ///
  /// An orb is AFK-attributed when the task that **created** it was
  /// dispatched by **any** AFK session (the bridge's own persisted facts —
  /// the creating task record's caller session, held against the passed
  /// [afkSessionIds], the store's disarming-stable set); it is
  /// **in flight** while it runs a task (a settled orb is free again — the
  /// cap counts orbs in flight, not cumulative spawns). Developer orbs (a
  /// different creating caller) never count. One counter across all repos:
  /// the cap is the host total by decision, so arming two repos never
  /// doubles orbs in flight. The attribution is the creating task's caller
  /// — a persisted fact, not the current arming: a repo disarmed while its
  /// orb is in flight keeps counting that orb until it settles (the
  /// disarming-stable set never drops the repo's id on a disarm).
  int _afkOrbsInFlight(Set<String> afkSessionIds) {
    final afkOrbs = <String>{
      for (final task in _tasks)
        if (task.createdOrb &&
            task.callerSession != null &&
            afkSessionIds.contains(task.callerSession))
          task.orb,
    };
    var inFlight = 0;
    for (final orb in afkOrbs) {
      for (final task in _tasks) {
        if (task.orb == orb && !task.isDone) {
          inFlight++;
          break;
        }
      }
    }
    return inFlight;
  }

  /// The number of **AFK-attributed orbs in flight** (issue #379, spec
  /// #376 T6; reshaped by #407 T5): the liveness fact the startup
  /// reconciliation reads (a `dispatched` run is live while an
  /// AFK-attributed orb it can attribute is running a task) — and the same
  /// counter the parallel-orbs cap is enforced against (T4).
  ///
  /// [afkSessionIds] is the set of AFK session ids the attribution is held
  /// against — the armed repos' stored ids, read live from the AFK store
  /// (the bridge's composition root reads this at reconciliation time).
  /// The orb's attribution itself is the **persisted** fact: the creating
  /// task's caller session — so an orb whose repo was disarmed while in
  /// flight still counts against any set that carried its AFK session. An
  /// empty set attributes nothing, so the answer is `0`.
  int afkOrbsInFlight(Set<String> afkSessionIds) =>
      _afkOrbsInFlight(afkSessionIds);

  /// The dispatch text's identity in the tasks file: a SHA-256 of the raw
  /// caller text (exactly what was delivered, issue #147), so the file
  /// carries no instruction text twice and no lossy comparison can make two
  /// different instructions collide.
  static String _textHash(String task) =>
      sha256.convert(utf8.encode(task)).toString();

  /// The project's orb for the spawn (spec §8.2's targeting + §3.3's seed),
  /// as `(record, created)` — [created] true when this call created the orb
  /// (the spawn-tree attachment fact, spec §8.4).
  ///
  /// - explicit [orb] name taken → that orb (woken when stopped);
  /// - explicit name not yet taken → the additional orb, a fresh clone
  ///   (from the default branch, or from [seed]'s pushed branch tip when
  ///   given) on the branch the task names ([branch], issue #353) — or the
  ///   fresh `orb/<id>` default when none is named;
  /// - name omitted → the single-orb wake-or-create: one orb (wake),
  ///   several ([OrbAmbiguousError] with the project's names), none
  ///   (create, name derived from the task).
  ///
  /// [seed] parameterizes a creation only: with an existing target it is
  /// refused ([OrbRefusalError.seedConflict]), and so is a seed with no
  /// target name to create under — a seed never changes a wake.
  ///
  /// [branch] (issue #353) is the named branch the new orb's work lands on —
  /// it threads to the create (the orb's git state lives on it, the hook
  /// pushes it, the report carries it). Like the seed, it parameterizes a
  /// creation only: a wake keeps the targeted orb's own branch.
  ///
  /// [preset] (issue #853, spec #846) is the resolved descriptor of the
  /// named image preset: it parameterizes a creation only too — a wake keeps
  /// the targeted orb's own image — and feeds [_createOrb]/[_createSeeded],
  /// which ensure the preset's image and hand the resolved tag to the
  /// create. `null` is the default path.
  Future<(OrbRecord, bool)> _targetOrCreateOrb(
    String projectId,
    String task,
    String? orb,
    String? seed, {
    String? branch,
    Map<String, Object?>? preset,
  }) async {
    final rows = await _listOrbs();
    final inProject = [
      for (final row in rows)
        if (row.project == projectId && !OrbState.parse(row.state).isOrphan)
          row,
    ];
    if (orb != null && orb.isNotEmpty) {
      final existing = [
        for (final row in inProject)
          if (row.name == orb) row,
      ];
      if (existing.length > 1) {
        throw OrbAmbiguousError(projectId, [orb]);
      }
      if (existing.length == 1) {
        if (seed != null && seed.isNotEmpty) {
          throw const OrbRefusalError(
            OrbRefusalError.seedConflict,
            'the seed only parameterizes a new orb — the targeted orb '
            'already exists (spec §3.3)',
          );
        }
        return (await _wakeOrUse(existing.single), false);
      }
      // The additional orb (spec §8.2): a fresh clone under the name.
      if (seed != null && seed.isNotEmpty) {
        return (
          await _createSeeded(
            projectId,
            orb,
            seed,
            branch: branch,
            preset: preset,
          ),
          true,
        );
      }
      return (
        await _createOrb(projectId, orb, branch: branch, preset: preset),
        true,
      );
    }
    // No target name: the single-orb wake-or-create (#99's contract).
    if (seed != null && seed.isNotEmpty) {
      throw const OrbRefusalError(
        OrbRefusalError.seedConflict,
        'the seed parameterizes a new orb — pass it with a new orb name '
        'to spawn (spec §3.3)',
      );
    }
    if (inProject.length > 1) {
      throw OrbAmbiguousError(projectId, [
        for (final row in inProject) row.name,
      ]);
    }
    if (inProject.length == 1) {
      return (await _wakeOrUse(inProject.single), false);
    }
    return (
      await _createOrb(
        projectId,
        _derivedName(task, {for (final row in rows) row.name}),
        branch: branch,
        preset: preset,
      ),
      true,
    );
  }

  /// The existing-orb branch of the targeting (spec §8.2): a running orb is
  /// used as-is (idempotent wake), a stopped one is woken, any other state
  /// refuses.
  Future<OrbRecord> _wakeOrUse(OrbRecord row) async {
    // A shell-less orb is refused before the wake: waking it cannot help
    // (the probe fails on every start — the entrypoint's stage §6.8), and
    // the refusal must carry the boot's own reason (issue #149).
    final s = OrbState.parse(row.state);
    if (s.isBrokenShell) throw _noShellRefusal(row);
    if (s.isRunning) return row;
    if (s.isWakeable) return orbs.wake(row.id); // == isSpawable, non-running
    throw OrbRefusalError(
      OrbRefusalError.notRunning,
      'the project orb ${row.name} is ${row.state} — spawn refused',
    );
  }

  /// The spawn refusal of an orb whose agent cannot run a command (issue
  /// #149, spec §6.8): the caller gets "spawned, works nowhere" said with
  /// the cause, never a dispatch that buys a well-written "I can't".
  OrbRefusalError _noShellRefusal(OrbRecord row) => OrbRefusalError(
    OrbRefusalError.noShell,
    row.bootReason ??
        'the orb ${row.name} failed its boot shell probe: its agent cannot '
            'run a command, so no code task can land on it',
  );

  /// The additional orb (fresh clone of the project's default branch).
  /// [branch] (issue #353) is the named branch the work lands on, threaded
  /// to the create; `null` keeps the internal `orb/<id>` default.
  /// [preset] (issue #853, spec #846) is the resolved descriptor of the
  /// named image preset: its image is ensured lazily here — the two-tier
  /// ensure chain ([OrbImageBuilder.ensurePresetImage], issues #849/#852) —
  /// and the resolved tag is handed to the create. A failing ensure
  /// propagates as [OrbImageBuildError]: the spawn's typed refusal naming
  /// the cause, settling no record, the build retried at the next spawn
  /// (issue #854). `null` is the default path (the orb service ensures the
  /// base image itself — the same build-failure refusal rides it).
  Future<OrbRecord> _createOrb(
    String projectId,
    String name, {
    String? branch,
    Map<String, Object?>? preset,
  }) async {
    final checkout = await _checkoutOf(projectId);
    // The seam guard fired up front in [_spawnLocked]: a preset named means
    // the builder is wired.
    final image = preset == null
        ? null
        : await presetImages!.ensurePresetImage(preset);
    return orbs.create(
      project: projectId,
      name: name,
      checkout: checkout,
      branch: branch,
      image: image,
    );
  }

  /// The seeded clone (spec §3.3): the seed's branch tip, read from the
  /// remote through [OrbTaskContract.seedBranch] — the seed parent may be
  /// stopped, and its uncommitted working tree is never part of the seed.
  /// The clone's base label carries the seed's branch: the orb's PR stacks
  /// on the parent's branch, not the default.
  /// [branch] (issue #353) is the named branch the work lands on; `null`
  /// keeps the internal `orb/<id>` default.
  /// [preset] (issue #853, spec #846) is the resolved descriptor of the
  /// named image preset — the same lazy ensure and resolved tag as
  /// [_createOrb]; `null` is the default path.
  Future<OrbRecord> _createSeeded(
    String projectId,
    String name,
    String seed, {
    String? branch,
    Map<String, Object?>? preset,
  }) async {
    final checkout = await _checkoutOf(projectId);
    final base = await orbs.seedBranch(
      project: projectId,
      seed: seed,
      checkout: checkout,
    );
    if (base == null) {
      final names = [
        for (final row in await _listOrbs())
          if (row.project == projectId && !OrbState.parse(row.state).isOrphan)
            row.name,
      ];
      throw OrbRefusalError(
        OrbRefusalError.seedNotFound,
        'no orb named $seed in this project — seed with one of: '
        '${names.join(', ').isEmpty ? '(none yet)' : names.join(', ')}',
      );
    }
    // The seam guard fired up front in [_spawnLocked]: a preset named means
    // the builder is wired.
    final image = preset == null
        ? null
        : await presetImages!.ensurePresetImage(preset);
    return orbs.create(
      project: projectId,
      name: name,
      checkout: checkout,
      base: base,
      branch: branch,
      image: image,
    );
  }

  /// The project's canonical checkout (the create's clone source and the
  /// seed's remote probe): the orb domain's resolver module (spec #617 F5,
  /// issue #623 — the one copy of the project-list rule the root's
  /// construction and the orb HTTP create read), with this module's own
  /// error mapping: an unreachable service leaves the checkout unknown and
  /// answers the spawn's project refusal.
  Future<String> _checkoutOf(String projectId) async {
    String? checkout;
    try {
      final project = await projectRow(sessions, projectId);
      checkout = project?.canonical;
    } on OpencodeServiceError {
      // The service is unreachable: the checkout stays unknown.
    }
    if (checkout == null) throw const OrbSpawnProjectError();
    return checkout;
  }

  /// A short kebab name derived from the task (lowercase, at most three
  /// words, a numeric suffix when taken in the project).
  String _derivedName(String task, Set<String> existing) {
    final words = task
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim()
        .split(' ')
        .where((w) => w.isNotEmpty)
        .take(3)
        .join('-');
    final base = words.length > 32 ? words.substring(0, 32) : words;
    if (base.isEmpty) return _unique('orb', existing);
    return _unique(base, existing);
  }

  String _unique(String base, Set<String> existing) {
    if (!existing.contains(base)) return base;
    for (var i = 2; ; i++) {
      if (!existing.contains('$base-$i')) return '$base-$i';
    }
  }

  /// Resolve the task's project id (spec §8.2: the session knows its
  /// project): the calling session's project row first, the caller's working
  /// directory against the project list second. An orb-session caller (a
  /// nested spawn, spec §1.4) carries its ORB-side project id, which the
  /// host does not know: it translates through the orb's own record to the
  /// host project the orb belongs to.
  Future<String> _resolveProject(
    String? callerSession,
    String? callerDirectory,
  ) async {
    if (callerSession != null && callerSession.isNotEmpty) {
      try {
        final rows = await sessions.list();
        for (final row in rows) {
          if (row.id != callerSession) continue;
          final orbId = row.orb;
          if (orbId == null) return row.project.id;
          for (final orb in await _listOrbs()) {
            if (orb.id == orbId) return orb.project;
          }
          throw const OrbSpawnProjectError();
        }
      } on OpencodeServiceError {
        // The service is unreachable: fall through to the directory.
      }
    }
    final directory = callerDirectory?.trim();
    if (directory != null && directory.isNotEmpty) {
      try {
        final projects = await sessions.service.projects();
        for (final project in projects) {
          if (project.canonical == directory) return project.id;
        }
      } catch (_) {
        // Same: unknown below.
      }
    }
    throw const OrbSpawnProjectError();
  }

  Future<ModelRef?> _callerModel(String? callerSession) async {
    if (callerSession == null || callerSession.isEmpty) return null;
    try {
      return await sessions.service.currentModel(callerSession);
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------------
  // Model availability (ticket #495)

  /// The per-orb model-availability verdict (ticket #495): can [orbId]'s own
  /// opencode service run [model]?
  ///
  /// The derivation lives in the orb domain's model-availability module
  /// ([modelAvailabilityFor], `orb_model_availability.dart`): it reads the
  /// orb's own registry through the live-upstream descriptor and the per-orb
  /// client [modelService] builds — never the composite's host-only
  /// `listModels` (which would silently report the host's models for the
  /// orb). The spawn's `setModel` settle and the HTTP probe both read this
  /// one verdict; the probe settles nothing and throws nothing.
  Future<ModelAvailability> modelAvailability(String orbId, ModelRef model) =>
      modelAvailabilityFor(upstreams, modelService, orbId, model);

  // ------------------------------------------------------------------------
  // The spawn tree & permissions (issue #100, spec §8.4)

  /// The orb an agent-facing control call refers to: [ref] is an orb
  /// **name** within the caller's project (the same resolution the spawn
  /// targeting uses), or an orb **id** when no name matches. `null` when
  /// neither resolves. When the caller's project cannot be resolved (a
  /// human call without a session), the name resolves across all projects —
  /// a name taken in several of them is [OrbAmbiguousError] (the id always
  /// disambiguates).
  Future<OrbRecord?> resolveOrb(
    String ref, {
    String? callerSession,
    String? callerDirectory,
  }) async {
    String? projectId;
    try {
      projectId = await _resolveProject(callerSession, callerDirectory);
    } on OrbSpawnProjectError {
      projectId = null; // No project context: resolve globally.
    }
    final rows = await _listOrbs();
    final named = [
      for (final row in rows)
        if (!OrbState.parse(row.state).isOrphan &&
            row.name == ref &&
            (projectId == null || row.project == projectId))
          row,
    ];
    if (named.length > 1) {
      throw OrbAmbiguousError(projectId ?? '', [ref]);
    }
    if (named.length == 1) return named.single;
    for (final row in rows) {
      if (row.id == ref) return row;
    }
    return null;
  }

  /// Whether the caller may act on the orb [orbId] (stop, delete, export):
  /// the agent's rights are **scoped to its spawn tree** — the orbs it
  /// spawned itself or had its subagents spawn — while the human (a caller
  /// that is none of these) is unrestricted (spec §8.4).
  ///
  /// The tree is derived from the persisted task records: a task that
  /// created its orb is the edge from the caller's session id to that orb,
  /// recorded with the orb the caller ran inside at the time ([OrbTask
  /// .callerOrb]) — all of it **keyed by session id and durable**, so it
  /// **survives moves**: a session moved to the host keeps the id the edges
  /// are keyed by (spec §7.2/§8.4). The walk goes up the target orb's
  /// creating-edge chain: the caller is in the tree when it is an edge's
  /// spawner, transitively, with no depth limit (A spawns B, B spawns C ⇒ C
  /// is in A's tree). The chain ends at a human-created orb (no creating
  /// record — out of every agent's reach), and the orb the caller itself
  /// runs inside is outside its own tree (B's agent cannot stop B).
  ///
  /// [callerSession] is the caller as the tool request presents it: an
  /// agent's session id (host or orb side); `null`/empty is the human.
  Future<bool> canControl({
    required String? callerSession,
    required String orbId,
  }) async {
    if (callerSession == null || callerSession.isEmpty) return true;
    // An agent never controls the orb it itself runs inside: its own orb
    // is outside its tree (spec §8.4 — B's agent cannot stop B).
    if (await _hostOrbOf(callerSession) == orbId) return false;
    String? hop = orbId;
    final visited = <String>{};
    while (hop != null && visited.add(hop)) {
      final edge = _creatingTask(hop);
      if (edge == null) return false; // human-created: out of every tree
      if (edge.callerSession == callerSession) return true;
      hop = edge.callerOrb;
    }
    return false;
  }

  /// Whether the session [session] lives on an orb (issue #819) — the
  /// resolver rule the orb routes read ([OrbSessionResolver]), in its two
  /// branches: the transient home-list stamp first ([_hostOrbOf], which
  /// swallows a degraded service error), the durable task-records registry
  /// second ([orbOfSession] — the degraded-list window must not let an
  /// orb-hosted caller slip through as a "host" session).
  Future<bool> isOrbHosted(String session) async {
    if (session.isEmpty) return false;
    if (await _hostOrbOf(session) != null) return true;
    return orbOfSession(session) != null;
  }

  /// The #819 guard: refuse a management-surface call whose caller session
  /// lives on an orb. A `null`/empty caller is the human (unrestricted); a
  /// host session passes untouched; an orb-hosted caller throws
  /// [OrbHostOnlyError] — the route maps it to the 403 `orb_host_only`
  /// refusal carrying [OrbHostOnlyError.message] as `details` (the tool
  /// renders it; a stale plugin's generic fallback appends it too). The
  /// guard runs **before** any work: no container is created, no session is
  /// messaged, no orb is stopped/deleted/exported.
  Future<void> refuseOrbHostedCaller(
    String? callerSession, {
    required String tool,
  }) async {
    final session = callerSession ?? '';
    if (session.isEmpty) return; // No caller: the human's own call.
    if (await isOrbHosted(session)) throw OrbHostOnlyError(tool);
  }

  /// The orb the session [session] runs inside, resolved from the task
  /// records (issue #726's registry-purge fallback): the durable
  /// `session → orb` fact the spawn recorded, read back when the live
  /// resolution (the home list's orb stamp) comes up empty.
  ///
  /// The live stamp is a **transient** read — it rides the home list, whose
  /// orb rows only exist while the composite's live-upstream pass sees the
  /// orb (a docker-list degradation or a reconcile during a degraded window
  /// drops the orb's rows and clears its table entries). The container can
  /// be alive throughout (the app UI still shows the orb `running`), and the
  /// #726 symptom is exactly this: `orb_message` refusing a session the UI
  /// shows running, right after a settle. The task record — the bridge's
  /// only durable state for the spawn surface — carries the `session → orb`
  /// pair from the dispatch, so the route falls back to it and answers what
  /// the durable registry knows even when the live list is blind.
  ///
  /// The newest matching record wins (a session's orb never moves — the
  /// pair is dispatch-fixed — so any record answers, and the newest is the
  /// current dispatch when a record was ever re-dispatched onto the same
  /// session). `null` when no record matches (a manual session, never
  /// dispatched via `orb_spawn`).
  String? orbOfSession(String session) {
    if (session.isEmpty) return null;
    for (final task in _tasks) {
      if (task.session == session) return task.orb;
    }
    return null;
  }

  /// Arm (or re-arm) the task record bound to [session] after an
  /// `orb_message` prompt landed (issue #798): the prompt alone leaves an
  /// idle session with no watcher surface — a settled record's re-arm only
  /// fires on a live active read, and a session never dispatched via
  /// `orb_spawn` has no record at all — so the turn would never settle or
  /// deliver its completion.
  ///
  /// - A **running** task for the session is a steer: returned unchanged, no
  ///   duplicate record.
  /// - A **settled** task is re-armed in place: back to `running`, the resume
  ///   marker stamped, the caller / text / text-hash updated to this message,
  ///   the window stamps cleared, and the watcher restarted.
  /// - **No task** for the session: a fresh running record is written bound to
  ///   the session and caller (orb row / caller-orb lookups best-effort), so
  ///   the watcher settles the turn through the same `_check` → `_settle`
  ///   path and delivers its completion to the caller.
  Future<OrbTask> armMessageTurn({
    required String orbId,
    required String session,
    required String text,
    String? callerSession,
  }) async {
    for (final existing in _tasks) {
      if (existing.session != session) continue;
      if (!existing.isDone) return existing;
      // Re-arm by replacing the record with the same id (the dispatch
      // identity fields are final): the new turn's text / hash / caller ride
      // on the replacement, the delivery facts carry over, and the id — the
      // caller's handle — does not change.
      final reArmed = OrbTask(
        id: existing.id,
        orb: existing.orb,
        project: existing.project,
        orbName: existing.orbName,
        branch: existing.branch,
        session: existing.session,
        callerSession: callerSession != null && callerSession.isNotEmpty
            ? callerSession
            : existing.callerSession,
        callerDirectory: existing.callerDirectory,
        callerOrb: existing.callerOrb,
        createdOrb: existing.createdOrb,
        task: text,
        textHash: _textHash(text),
        dispatchId: existing.dispatchId,
        created: existing.created,
        status: 'running',
        summary: '',
        pr: null,
        sha: null,
        completed: null,
        deliveryOwed: existing.deliveryOwed,
        fallbackSent: existing.fallbackSent,
        toolchain: existing.toolchain,
        resumed: true,
        resumedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _tasks.remove(existing);
      _tasks.insert(0, reArmed);
      _idleSince.remove(reArmed.id);
      _missingSince.remove(reArmed.id);
      _stalledSince.remove(reArmed.id);
      _resumeActiveSince.remove(reArmed.id);
      _resumeWatched.remove(reArmed.id);
      _persist();
      _startWatching();
      return reArmed;
    }
    OrbRecord? row;
    try {
      for (final candidate in await _listOrbs()) {
        if (candidate.id == orbId) {
          row = candidate;
          break;
        }
      }
    } catch (_) {
      // Best-effort: the record still binds session + caller without the row.
    }
    String? callerOrb;
    try {
      callerOrb = await _hostOrbOf(callerSession ?? '');
    } catch (_) {
      // Best-effort: an unknown caller orb never blocks the arm.
    }
    final armed = OrbTask(
      id: 'task_${_token()}',
      orb: orbId,
      project: row?.project ?? '',
      orbName: row?.name ?? '',
      branch: row?.branch ?? 'orb/$orbId',
      session: session,
      callerSession: callerSession,
      callerOrb: callerOrb,
      createdOrb: false,
      task: text,
      textHash: _textHash(text),
      created: DateTime.now().millisecondsSinceEpoch,
      toolchain: OrbEmbedded.toolchain,
    );
    _tasks.insert(0, armed);
    _persist();
    _startWatching();
    return armed;
  }

  /// The orb the session [session] runs inside, or `null` when it is a host
  /// session (its row is not stamped with an orb) or unknown (a dead
  /// session: no hosting chain).
  Future<String?> _hostOrbOf(String session) async {
    if (session.isEmpty) return null;
    try {
      for (final row in await sessions.list()) {
        if (row.id == session) return row.orb;
      }
    } on OpencodeServiceError {
      // The service is unreachable: unknown, like a host session.
    }
    return null;
  }

  /// The creating task of the orb [orbId] (the spawn-tree edge into it), or
  /// `null` when no record created it — a human-created orb ends every
  /// agent's chain (spec §8.4: an agent never touches those).
  OrbTask? _creatingTask(String orbId) {
    for (final task in _tasks) {
      if (task.createdOrb && task.orb == orbId) return task;
    }
    return null;
  }

  // ------------------------------------------------------------------------
  // Completion watching, persistence, injection

  /// Re-watch the persisted tasks the bridge (or the service) still owes
  /// work on (issue #212): the ones still running (their completion is not
  /// yet detected) and the settled ones whose completion has not been
  /// delivered to the caller (the record's **owed** fact — the injection was
  /// attempted and failed, the push went out once, and the in-app retry is
  /// owed until the caller is reachable again). Their orb sessions live on,
  /// and the injection target a possibly-dead caller (dropped then, spec
  /// §8.3). The settled tasks' delivery plans are also restored here, from
  /// the records' persisted facts, so the retry resumes and the once-sent
  /// fallback is never re-sent (issue #260, the policy's **durable**
  /// decision).
  ///
  /// A settled task whose orb session went active again after the settle is
  /// re-armed through [_rearmIfResumed] on the watcher's own pace (issue
  /// #673's second gap): the restart reloads the settled record, the watcher
  /// re-enters its surface, and the resume window (fresh after the restart —
  /// [_resumeActiveSince] is not persisted) measures the new turn from the
  /// first active read. Every settled task with a session re-enters the
  /// resume watch here (the watch set is not persisted — it is rebuilt from
  /// the records), so a restart never loses the re-arm.
  Future<void> _resume() async {
    for (final task in _tasks) {
      if (task.isDone) {
        planFor(task);
        if (task.session.isNotEmpty) _resumeWatched.add(task.id);
      }
    }
    if (_tasks.any(_owesWork)) _startWatching();
  }

  void _startWatching() {
    if (_watching || _closed) return;
    _watching = true;
    unawaited(_watch());
  }

  /// Stops the completion watcher (the bridge's [BridgeServer.stop]).
  void close() => _closed = true;

  /// Whether the watcher still owes [task] work (issue #212, #260): it is
  /// running (its completion is not yet detected), it settled while its
  /// caller was unreachable and still owes the completion delivery — the
  /// record's explicit **owed** fact ([OrbTask.deliveryOwed], true only for a
  /// settled task with a reachable-in-principle caller that has not landed)
  /// — or it is a **settled task under resume watch** (issue #673's second
  /// gap: its orb session may still go active again, so the watcher keeps
  /// polling it through [_rearmIfResumed] to catch the re-arm).
  bool _owesWork(OrbTask task) =>
      !task.isDone || task.deliveryOwed || _resumeWatched.contains(task.id);

  /// The tasks the watcher still owes, for the loop's stop condition.
  List<OrbTask> _owed() => _tasks.where(_owesWork).toList();

  /// The retention policy (approved behavior change #2, ticket #449's
  /// resolution finding #3): prune the settled records no kept consumer can
  /// read, in place on [_tasks].
  ///
  /// **Kept** (regardless of age):
  ///
  /// - (a) every task that is running or still delivery-owed — the
  ///   completion watcher's surface ([_owesWork]);
  /// - (b) the `createdOrb` record of every orb that is still alive — the
  ///   spawn-tree edges [_creatingTask] walks (an agent's control rights over
  ///   its orbs must not evaporate with the record's age). "Alive" means
  ///   present in the orb domain's list (any state — a stopped orb can be
  ///   woken, its edge is still walked); only an orb absent from the list
  ///   (deleted) retires its edge; and
  ///
  /// - (c) the [recentSettledPerProject] most recent **settled** records per
  ///   project — the recency the agent-facing reads (`recentTasks` slices
  ///   five, the HTTP read serves at most 50) ever reach.
  ///
  /// **Pruned**: the rest — settled, not owed, not a live orb's edge, and
  /// outside the project's recency window. Nothing here is best-effort:
  /// pruned records are gone from the heap and (through the [_persist] that
  /// applies this) from `tasks.json` alike, and a restart loads the pruned
  /// set (the file is the single source — it carries no more than the heap
  /// does).
  ///
  /// The verified consumer facts that make the prune safe (fixed in #449,
  /// cited here rather than re-verified against the app): no consumer reads
  /// the unbounded tail — the AFK agent tool slices the five most recent per
  /// project/caller, the completion watcher operates only on running/owed,
  /// and the `recentProject` fallback walks only not-done records.
  ///
  /// The liveness fact the creating-task-edge bucket reads is
  /// [_knownAliveOrbs], refreshed by [_listOrbs] (every orb-list read this
  /// service makes) and by the spawn's create (whose list read predates the
  /// creation). When it has not been established yet (docker down, no read),
  /// the bucket keeps **every** edge: the liveness fact is unknown, so the
  /// prunable set shrinks, never grows, on a degraded fact.
  void _pruneTasks() {
    final alive = _knownAliveOrbs;
    // The keep predicate, shared by the keep-set and the window's skip: a
    // record is kept when it is still owed work (bucket a — running or
    // delivery-owed, the **retention** sense of owed: the resume watch is a
    // watcher concern, not a retention one, so it does not keep the old tail
    // alive) or it is the creating-task edge of an orb the liveness fact says
    // is still alive (bucket b; unknown liveness keeps every edge).
    bool keep(OrbTask task) {
      if (!task.isDone || task.deliveryOwed) return true;
      if (!task.createdOrb) return false;
      return alive == null || alive.contains(task.orb);
    }

    final kept = <OrbTask>{
      for (final task in _tasks)
        if (keep(task)) task,
    };
    final settledByProject = <String, int>{};
    // _tasks is newest first, so a plain pass counts each project's window
    // from its newest record down. A kept record (owed, or a live-orb edge)
    // does not count against its project's window (bucket c bounds the
    // settled, non-kept records).
    for (final task in _tasks) {
      if (keep(task)) continue;
      final project = task.project;
      final count = settledByProject[project] ?? 0;
      if (count < recentSettledPerProject) {
        kept.add(task);
        settledByProject[project] = count + 1;
      }
    }
    _tasks.removeWhere((task) => !kept.contains(task));
  }

  Future<void> _watch() async {
    while (!_closed && _owed().isNotEmpty) {
      for (final task in List.of(_tasks)) {
        if (task.isDone) {
          // Settled but still owed (issue #212, #260): the caller was
          // unreachable when it settled — retry the in-app injection on this
          // pass through the delivery plan (the once-sent fallback is never
          // re-sent; the policy owns that, not the retry step).
          //
          // Issue #833: both settled-branch calls are guarded like the
          // running branch's `_check` below — a per-task failure is
          // transient, the next pass retries. The watcher runs `unawaited`
          // ([_startWatching]), so an escape here reached the zone's
          // unhandled-error handler and killed the whole bridge child (the
          // #833 crash: the resume watch's detail read died on the
          // composite's ConcurrentModificationError — not an
          // OpencodeServiceError, so [_rearmIfResumed]'s own catch did not
          // cover it — and the settled branch guarded neither call). No
          // per-task failure may ever reach the process boundary from an
          // unawaited loop.
          if (_owesWork(task)) {
            try {
              await _retryDelivery(task);
            } catch (_) {
              // A transient failure: the next pass retries.
            }
          }
          // Issue #673's second gap: a settled task whose orb session goes
          // active again (a new turn — resumed via orb_message, a steer,
          // anything) is re-armed back to running and re-settled through the
          // same push gate. The resume watch runs on the settled task's own
          // pace (its own window, its own read), independent of the delivery
          // retry above — so its guard is its own: a delivery failure must
          // not suppress the resume read on this pass, nor vice versa.
          try {
            await _rearmIfResumed(task);
          } catch (_) {
            // A transient failure: the next pass retries.
          }
        } else {
          try {
            await _check(task);
          } catch (_) {
            // A transient service failure: the next pass retries.
          }
        }
      }
      if (_owed().isEmpty) break;
      await Future<void>.delayed(pollInterval);
    }
    _watching = false;
  }

  /// The host project id behind the recent tasks an agent-facing spawn is
  /// asking about (issue #143): the explicit [project] id, else the project
  /// whose canonical checkout is [directory] — or the project of the task
  /// dispatched from that directory and still running (a directory the
  /// service no longer lists still names its project through the record).
  /// `null` when neither resolves (the tool answers "nothing recent").
  /// [project] wins over [directory].
  Future<String?> recentProject({String? project, String? directory}) async {
    final id = project?.trim();
    if (id != null && id.isNotEmpty) return id;
    final dir = directory?.trim();
    if (dir != null && dir.isNotEmpty) {
      try {
        for (final row in await sessions.service.projects()) {
          if (row.canonical == dir) return row.id;
        }
      } on OpencodeServiceError {
        // The service is unreachable: fall through to the records.
      }
      for (final row in _tasks) {
        if (!row.isDone && row.callerDirectory == dir) {
          return row.project.isEmpty ? null : row.project;
        }
      }
    }
    return null;
  }

  /// The fleet-health read (issue #496): every **in-flight** task (not yet
  /// settled) with its orb's **current** container state — the coordinator's
  /// one answer to "which of my dispatched orbs are alive, and which went
  /// silent?".
  ///
  /// Each row's [state] is the live read the fleet read makes of the orb's
  /// container (the raw `docker inspect State.Status`, not the composed orb
  /// state, which collapses a dead container to `stopped`): `running` (the
  /// container is up), `dead` (it crashed — `exited`/`dead` with no
  /// clean-stop marker), `stopped` (a deliberate stop — the work moved to the
  /// host, the task keeps running), or `unknown` (the state could not be
  /// read).
  ///
  /// The read is also the death-settle's **point**: a task whose container
  /// died before it settling is settled `died` here (conclusively — a gone
  /// container is not a transient 404, so no missing window), and the row
  /// reports the just-settled `died` record with `state: dead` — the caller
  /// learns of the death in the same read, instead of of the task sitting
  /// `running` for the life of the bridge. The watcher settles the same way
  /// on its own pace, so the settle is not exclusive to this read; this read
  /// just forces the latest check so it never reports a death it has already
  /// observed. A container that is up (`running`/`created`) is never settled
  /// by this path — only a gone, unmarked one is.
  Future<List<OrbTaskFleetRow>> fleet() async {
    final rows = <OrbTaskFleetRow>[];
    for (final task in List.of(_tasks)) {
      if (task.isDone) continue; // In-flight only.
      // Force the latest completion check — this is the death-settle's point
      // (and runs the ordinary outcome/idle/missing checks too): a container
      // that died before settling settles `died` here. A transient service
      // failure leaves the task as it stands (the watcher retries).
      try {
        await _check(task);
      } catch (_) {
        // A transient service failure: report the task as it stands.
      }
      if (task.isDone && task.status != 'died') {
        // It settled the ordinary way during this check (an outcome, the
        // idle window, or the missing window): it is no longer in flight —
        // the completion injection reports it, so the fleet read does not.
        continue;
      }
      // In flight, or just died on this read (the death is the signal):
      // report it with the orb's current container state.
      rows.add(OrbTaskFleetRow(task: task, state: await _fleetStateOf(task)));
    }
    return rows;
  }

  /// The current container state of [task]'s orb for the fleet read (issue
  /// #496), as a fleet state word. It reads the **raw** container status
  /// (`OrbTaskContract.containerState`) — not the composed orb state — and
  /// consults the clean-stop marker to separate a crash (`dead`) from a
  /// deliberate stop (`stopped`). `unknown` when the state cannot be read
  /// (docker down) or the orb has no container (an orphan — absent from the
  /// list): a degraded or gone read must never claim the orb is up, and never
  /// claim it dead either (that is the death settle's call).
  Future<String> _fleetStateOf(OrbTask task) async {
    String? status;
    try {
      status = await orbs.containerState(task.orb);
    } catch (_) {
      return 'unknown'; // Docker down (or a torn read): no conclusion.
    }
    if (status == null) {
      return 'unknown'; // No container (an orphan): gone.
    }
    if (status == 'exited' || status == 'dead') {
      // A gone container is conclusive: it is a death unless the stop marked
      // it clean (the work then moved to the host, not lost).
      return orbs.stoppedMarker(task.orb) ? 'stopped' : 'dead';
    }
    // `running`, `created` (booting), or any other up-but-not-gone status:
    // the task is in flight.
    return 'running';
  }

  /// The completion check (issue #169/#211/#496/#673, decomposed by issue
  /// #260 and the settle verdict table of issue #715): the **thin driver**
  /// of the settle verdict decision table (`orb_settle_table.dart` — the
  /// six-path decision lives there, tested as a table).
  ///
  /// The driver's whole job is the fact loop and the settle's effects:
  ///
  /// 1. Resolve the [SettleFacts] the table asks for, through the service's
  ///    existing seams — the container state and the clean-stop marker
  ///    ([OrbTaskContract.containerState] / `.stoppedMarker`, issue #496),
  ///    the session detail folded with its live Active fact
  ///    ([SessionsRepositoryContract.detailWithActive]), the session history
  ///    (the in-flight-step check's source, issue #673), the pending
  ///    permissions (the idle settle's gate, issue #169), the per-orb 404
  ///    conclusiveness verdict (the live-upstream module, issue #274/#276),
  ///    and the three windows' elapsed wall times (the driver's own stamp
  ///    maps).
  /// 2. Ask the table ([OrbSettleTable.decide]) — one pass, the six-path
  ///    precedence, the window arithmetic, the window bookkeeping, the
  ///    summaries.
  /// 3. Apply the [SettleDecision]: the window stamps (start = create if
  ///    absent, clear = remove), the `died` record stamp, and — when the
  ///    verdict settles — the task's terminal fields through [_settle] (the
  ///    push gate #352, the persistence, the delivery, the re-arm).
  ///
  /// A detail read that fails with a non-[OpencodeServiceError] (a
  /// programming error, a torn fake) **propagates**, exactly as the original
  /// did: the watcher's and the bounded wait's `catch (_)` treat it as a
  /// transient failure and retry on the next pass. The service failures the
  /// table *models* (the 404, the transient transport error) are facts
  /// handed to it, never escapes — the original's rethrow was only ever
  /// caught by those same `catch (_)` arms.
  Future<void> _check(OrbTask target) async {
    if (target.isDone) return;
    final now = DateTime.now();
    // The container state and the clean-stop marker (issue #496's death
    // gate): a degraded read (docker down, an orphan) is "cannot conclude",
    // never "dead" — the table's dead-container path only fires on a raw
    // `exited`/`dead` status without the marker.
    final containerState = await _containerStateForDeath(target);
    final cleanStop = orbs.stoppedMarker(target.orb);

    // The session detail read, folded with the service's live Active fact
    // (issues #124/#169): the 404 (a missing session) and every other
    // service failure are facts the table reads; anything else rethrows.
    SessionDetail? detail;
    OpencodeServiceError? detailError;
    try {
      detail = await sessions.detailWithActive(target.session);
    } on OpencodeServiceError catch (e) {
      detailError = e;
    }

    // The history (issue #673's in-flight-step check) and the pending
    // permissions (issue #169's idle-settle gate) are read only when the
    // detail answered and the turn reports no outcome — the reads the table
    // would use. A failed history read reads as **empty** ("cannot
    // conclude", never "mid-step"); a failed permissions read is
    // "permissions unknown" (the idle settle waits for the next pass).
    var history = const <SessionMessage>[];
    var permissionsRead = false;
    var pendingPermissions = 0;
    if (detail != null && detail.outcome == null && !detail.active) {
      history = await _readHistory(target);
      try {
        pendingPermissions = (await sessions.service.pendingPermissions(
          target.session,
        )).length;
        permissionsRead = true;
      } on OpencodeServiceError {
        // Permissions unknown: the next pass retries the settle.
      }
    }

    // The 404's conclusiveness (issues #211/#276): asked of the
    // live-upstream module (issue #274) only when the read 404'd — the
    // verdict is the table's fact, never re-derived here.
    var missingReadConclusive = false;
    if (detailError != null && detailError.statusCode == HttpStatus.notFound) {
      missingReadConclusive = await _missingReadConclusive(target);
    }

    // The table's one pass over the resolved facts.
    final decision = _settleTable.decide(
      SettleFacts(
        orbName: target.orbName,
        containerState: containerState,
        cleanStop: cleanStop,
        detailReadError: detailError,
        missingReadConclusive: missingReadConclusive,
        detail: detail,
        history: history,
        pendingPermissionsRead: permissionsRead,
        pendingPermissions: pendingPermissions,
        idleElapsed: _elapsedSince(_idleSince, target.id, now),
        missingElapsed: _elapsedSince(_missingSince, target.id, now),
        stalledElapsed: _elapsedSince(_stalledSince, target.id, now),
        idleWindow: settleIdleWindow,
        missingWindow: settleMissingWindow,
        stalledWindow: settleStalledWindow,
      ),
    );

    // The window bookkeeping: start = create the stamp if absent, clear =
    // remove it (the table owns which window a verdict touches; the clock
    // is the driver's).
    if (decision.startMissing) {
      _missingSince.putIfAbsent(target.id, () => now);
    }
    if (decision.startStalled) {
      _stalledSince.putIfAbsent(target.id, () => now);
    }
    if (decision.startIdle) {
      _idleSince.putIfAbsent(target.id, () => now);
    }
    if (decision.clearMissing) _missingSince.remove(target.id);
    if (decision.clearStalled) _stalledSince.remove(target.id);
    if (decision.clearIdle) _idleSince.remove(target.id);

    // The settle the verdict answers with (the task still open — the reads
    // above crossed the event loop, and a concurrent settler may have
    // completed it in the meantime).
    final settle = decision.settle;
    if (settle == null || target.isDone) return;
    if (decision.stampDied) {
      // The `died` settle's record stamp (issue #496): the last-known
      // container state and when it was read — only a `died` settle stamps
      // it, and the summary already carries the state.
      target.lastKnown = containerState;
      target.lastKnownAt = now.millisecondsSinceEpoch;
    }
    await _settle(
      target,
      settle.status,
      settle.summary ?? await _outcomeSummary(target),
    );
  }

  /// The wall time [target]'s window stamp has been running (the driver's
  /// stamp map read for the table's elapsed facts), or `null` when the
  /// window is not open.
  Duration? _elapsedSince(
    Map<String, DateTime> stamps,
    String id,
    DateTime now,
  ) {
    final since = stamps[id];
    return since == null ? null : now.difference(since);
  }

  /// The outcome-present settle's summary (issue #169's completion
  /// evidence): the agent's final message — the newest assistant message
  /// carrying text, read newest-first. A history that cannot be read is a
  /// fine degraded completion (an empty summary), never a settle failure.
  Future<String> _outcomeSummary(OrbTask target) async {
    try {
      final messages = await sessions.service.getMessages(target.session);
      for (final message in messages.reversed) {
        if (message.role == 'assistant' && (message.text ?? '').isNotEmpty) {
          return message.text!;
        }
      }
    } catch (_) {
      // No summary is a fine degraded completion.
    }
    return '';
  }

  /// Whether [target]'s missing-session 404 is conclusive (issue #211/#276):
  /// whether the session is actually gone, or merely unreadable for now.
  ///
  /// The task service does **not** re-derive anything — it *asks* the
  /// live-upstream module (issue #274) for the per-orb verdict and reads the
  /// answer off the module's own derivation,
  /// [UpstreamVerdictAgreement.missingReadConclusive] (issue #277): the same
  /// single reachability predicate (`OrbUpstream.reachable`) the composites
  /// read, so a change to it moves every consumer's answer together, not
  /// independently, and the structural contract
  /// (`test/bridge/orb/orb_upstream_contract.dart`) pins that this service
  /// reads it. The per-verdict semantics (which verdicts settle, which hold
  /// the window open) are documented with the derivation itself — this
  /// method is the read, nothing else.
  Future<bool> _missingReadConclusive(OrbTask target) async =>
      (await upstreams.verdict(target.orb)).missingReadConclusive;

  /// The task's session history for the in-flight-step check (issue #673):
  /// the newest page, oldest-first as the reads serve it. A history that
  /// cannot be read (a transient service failure) reads as **empty** —
  /// "cannot conclude", never "mid-step": the settle path then falls through
  /// to the windows, which pace themselves on wall time, and the next pass
  /// retries the read. The empty-history case matters: the in-flight check
  /// must never turn an unreadable history into a settled task.
  Future<List<SessionMessage>> _readHistory(OrbTask target) async {
    try {
      return await sessions.service.getMessages(target.session);
    } catch (_) {
      return const [];
    }
  }

  /// The raw container status of [target]'s orb for the death gate, or `null`
  /// when it cannot be read (docker down, a torn read, or an orphan): a
  /// degraded read is "cannot conclude", never "dead". Reading through
  /// [OrbTaskContract.containerState] (the one raw-status read, issue #496) so the
  /// gate is testable without a docker daemon and is keyed on the **raw**
  /// status, not the composed orb state.
  Future<String?> _containerStateForDeath(OrbTask target) async {
    try {
      return await orbs.containerState(target.orb);
    } catch (_) {
      return null; // Docker down (or a torn read): no conclusion.
    }
  }

  /// The resume re-arm (issue #673's second gap): a **settled** task whose
  /// orb session goes **active again** after the settle (a new turn — resumed
  /// via `orb_message`, a steer, anything) is re-armed back to `running` and
  /// re-enters the watcher's surface, so the resumed turn settles again
  /// through the same push gate when the orb genuinely finishes.
  ///
  /// This is the t672 recovery made automatic: the task settled prematurely
  /// (or stalled, or failed), the operator resumed the orb, the orb finished
  /// and pushed — and nothing re-notified the host, because a settled task
  /// left the watcher's surface (`_owesWork` covered only `!isDone ||
  /// deliveryOwed`). The re-arm closes that: the session going active again
  /// is the signal that work resumed, and the record comes back.
  ///
  /// The re-arm is **single-shot per resume burst**: once re-armed the record
  /// is `running` again (the watcher's surface keeps it through `_check`), so
  /// it is never re-armed on every pass while the turn is in flight. A
  /// **second** burst (the session goes active again after the re-settle)
  /// re-arms again — each burst is one re-arm, dated by [OrbTask.resumedAt].
  ///
  /// The window ([settleResumeIdleWindow]) absorbs the read races around the
  /// settle (a detail read that lands just after the session was listed
  /// active, a restart reloading a just-settled record): only a session that
  /// stays active for the full window re-arms. A session that cannot be read
  /// (a transient failure, a 404) is "cannot conclude" — the window restarts
  /// and the next pass retries.
  Future<void> _rearmIfResumed(OrbTask target) async {
    if (!target.isDone) return; // Only a settled task can be re-armed.
    final now = DateTime.now();
    final SessionDetail detail;
    try {
      detail = await sessions.detailWithActive(target.session);
    } on OpencodeServiceError catch (e) {
      if (e.statusCode == HttpStatus.notFound) {
        // The session is gone (the orb was deleted, or the session was
        // cleaned up): no new turn can ever start — the task leaves the
        // resume watch. A transient read (a transport failure, a degraded
        // orb pass) is "cannot conclude": the watch stays, the next pass
        // retries.
        _resumeWatched.remove(target.id);
        _resumeActiveSince.remove(target.id);
        return;
      }
      _resumeActiveSince.remove(target.id);
      return;
    }
    if (!detail.active) {
      // Not active: no new turn. The window clears — a later burst starts
      // fresh.
      _resumeActiveSince.remove(target.id);
      return;
    }
    // Active again: a new turn is in flight (or starting). Single-shot per
    // burst: the window measures how long the session has stayed active;
    // only the full window re-arms (absorbing the settle's read races).
    final since = _resumeActiveSince.putIfAbsent(target.id, () => now);
    if (now.difference(since) < settleResumeIdleWindow) return;
    _resumeActiveSince.remove(target.id);
    // Re-arm: back to running, the resume marker stamped, the watcher's
    // surface re-entered. The resumed turn then settles through the same
    // `_check` → `_settle` path (and the same push gate, #352) when the orb
    // genuinely finishes. The delivery facts are left as they stand: a
    // re-armed task that still owed its first settle's delivery keeps owing
    // it (the re-settle's delivery policy re-decides from the record).
    target.status = 'running';
    target.summary =
        'the orb session went active again after the task settled — the '
        'resumed turn is being watched; the task will settle again through '
        'the same push gate when the orb finishes.';
    target.sha = null;
    target.completed = null;
    target.resumed = true;
    target.resumedAt = now.millisecondsSinceEpoch;
    // The task leaves the resume watch: it is running again, and the
    // ordinary surface (`!isDone`) keeps it watched.
    _resumeWatched.remove(target.id);
    _persist();
    _startWatching();
  }

  /// The single settle path (issue #169, decomposed by issue #260): the
  /// terminal fields, a persist, **one named delivery step**, a persist, and
  /// the re-arm. Guarded: a concurrent pass may have settled the task across
  /// the event loop.
  ///
  /// The settled state is persisted **before** the delivery (issue #212): a
  /// process that dies mid-delivery leaves a settled, still-owed record that
  /// a restart resumes as a retry (never a re-settle — so the push, sent once
  /// by the policy inside the delivery, can never be re-sent), not a
  /// re-settle.
  Future<void> _settle(OrbTask target, String status, String summary) async {
    _idleSince.remove(target.id);
    _missingSince.remove(target.id);
    _stalledSince.remove(target.id);
    _resumeActiveSince.remove(target.id);
    // Issue #673's second gap: a settled task whose orb session may still
    // go active again (a new turn — resumed via orb_message, a steer,
    // anything) enters the resume watch, so the watcher keeps polling it
    // through [_rearmIfResumed] and the re-arm fires automatically instead
    // of the host never learning the orb resumed and finished. The watch is
    // bounded by the session's own life: a 404 read (the orb was deleted,
    // or the session was cleaned up) drops the task out of it.
    _resumeWatched.add(target.id);
    if (target.isDone) return;
    // (a) The terminal fields: the status, the summary (or the settle's own
    // reason when there is none to report), and the PR.
    //
    // The push gate (issue #352): a turn the agent reported `succeeded`
    // settles `succeeded` only once the harness has verified the push itself
    // — the report's artifact (branch, sha) is what the remote shows, not the
    // agent's claim. A push that never reached the remote (or a sha mismatch)
    // settles a distinct `push_unverified` with the `ls-remote` evidence and
    // the positive path named (re-dispatch). A turn that already failed (or a
    // session gone) is not re-gated: it is already a failure for its own
    // reason, and re-gating it would lose that cause.
    var effectiveStatus = status;
    var effectiveSummary = summary;
    String? verifiedSha;
    if (status == 'succeeded') {
      final verdict = await _verifyPush(target);
      if (!verdict.ok) {
        effectiveStatus = 'push_unverified';
        effectiveSummary = effectiveSummary.isEmpty
            ? verdict.note
            : '$effectiveSummary\n\n${verdict.note}';
      } else {
        verifiedSha = verdict.sha;
      }
    }
    target.status = effectiveStatus;
    target.summary = effectiveSummary;
    target.sha = verifiedSha;
    target.pr = await _prUrl(target);
    // The read above crossed the event loop: a concurrent settler (the
    // watcher and a waiter poll the same task) may have completed it in the
    // meantime. The settle below is single-shot — it delivers the completion
    // once — so re-guard on the task still being open.
    if (target.isDone) return;
    target.completed = DateTime.now().millisecondsSinceEpoch;
    // (b) Persist the settled state **before** the delivery (issue #212): the
    // delivery is freshly owed (for a task with a caller), so a process that
    // dies before the delivery resumes the retry on restart (never a
    // re-settle) — the same "persist not-yet-notified before delivery" the
    // original relied on. A no-caller task is not owed (nothing to deliver).
    final caller = target.callerSession;
    target.applyDeliveryState(
      owed: caller != null && caller.isNotEmpty,
      fallbackSent: false,
    );
    _persist();
    // (c) The named delivery step (issue #260): the in-app injection as the
    // primary channel and the push as the once-sent fallback, decided by the
    // delivery-policy module. The record's explicit delivery facts are the
    // plan's resulting state — the record is the truth, not a return value
    // of a delivery call.
    await _deliverCompletion(target);
    // (d) Persist the delivery facts (owed / fallback-sent): a restart reads
    // them back and resumes the retry without re-sending the fallback.
    _persist();
    // (e) Re-arm: the delivery is still owed (the record's explicit fact) —
    // make sure the watcher is alive to retry the injection on the next
    // chance the caller is reachable (issue #212). A no-op when the watcher
    // already runs.
    if (target.deliveryOwed) _startWatching();
  }

  /// The settle's push gate (issue #352, acceptance #1–#3): the harness reads
  /// the pushed state **itself** — `git ls-remote <origin> refs/heads/<branch>`
  /// from the project checkout through the public [OrbTaskContract.remoteBranchTip]
  /// seam — and decides whether a `succeeded` turn may stay that way.
  ///
  /// The agent carries no sha to the harness (its turn outcome is a word,
  /// never a sha), so the sha-mismatch signal is the orb-side push-failed
  /// marker ([OrbRecord.pushFailing], fed by the entrypoint's post-commit
  /// hook): a branch the remote carries while the hook says the push failed is
  /// settled `push_unverified` too (acceptance #3), not a silent success.
  /// A branch that is simply not on the remote (acceptance #2) — the #346
  /// observation: the agent reported "pushed", the remote has no branch — and
  /// a probe that cannot answer at all (no GitHub origin, the CLI failing)
  /// are all failures: the verification never upgrades to `succeeded`.
  ///
  /// The recovery path every unverified-push note names (issue #352 —
  /// [kReDispatchRecovery], owned by the settle verdict table, which the
  /// premature-end and stalled summaries share): the caller re-dispatches
  /// the very same task (the idempotent retry returns it if still running)
  /// so the push is re-verified and re-pushed.
  Future<_PushVerdict> _verifyPush(OrbTask target) async {
    final row = await _orbRow(target);
    final pushFailing = row?.pushFailing ?? false;
    // The remote's tip of the task's branch: the probe resolution itself
    // (the project checkout read, the `ls-remote`) is best-effort — **any**
    // failure to run it (no usable checkout, no GitHub origin, the CLI
    // failing) is "cannot verify", never a silent success.
    String? sha;
    try {
      sha = await orbs.remoteBranchTip(
        await _checkoutOf(target.project),
        target.branch,
      );
    } catch (_) {
      return const _PushVerdict(
        ok: false,
        note:
            'the push could not be verified — the remote probe failed '
            '(the project checkout or its origin is unavailable). '
            'To recover, $kReDispatchRecovery',
      );
    }
    if (sha == null) {
      return _PushVerdict(
        ok: false,
        note:
            'the push was not verified — branch ${target.branch} is not on '
            'the remote (git ls-remote found no such branch). '
            'To recover, $kReDispatchRecovery',
      );
    }
    if (pushFailing) {
      return _PushVerdict(
        ok: false,
        note:
            'the push was not verified — the orb\'s post-commit hook '
            'reported its push to the remote failed (push-failed marker), so '
            'the remote tip is not the work this turn ended with. '
            'To recover, $kReDispatchRecovery',
      );
    }
    return _PushVerdict(ok: true, sha: sha);
  }

  /// The task's orb row from the live list (`null` when the list cannot be
  /// read or the orb is not in it): the push-failed badge is read off it.
  Future<OrbRecord?> _orbRow(OrbTask target) async {
    try {
      for (final row in await _listOrbs()) {
        if (row.id == target.orb) return row;
      }
    } catch (_) {
      // The list cannot be read (docker down): no badge, no conclusion.
    }
    return null;
  }

  /// The branch's PR URL (the return channel, spec §3.2), read through the
  /// orb list's PR state; `null` when the branch has no PR (yet) or gh
  /// cannot answer.
  Future<String?> _prUrl(OrbTask target) async {
    try {
      final rows = await _listOrbs(includePr: true);
      for (final row in rows) {
        if (row.id == target.orb) return row.pr?.url;
      }
    } catch (_) {
      // Docker or gh unreachable: no PR for this completion.
    }
    return null;
  }

  /// The delivery channels of a settle (issue #260): the in-app injection as
  /// the **primary** (retried until it lands) and the push as the **fallback**
  /// (sent at most once), in the policy's order (the primary first).
  List<DeliveryChannel> _deliveryChannels() => [
    const DeliveryChannel(ChannelRole.primary, name: 'in-app'),
    const DeliveryChannel(ChannelRole.fallback, name: 'push'),
  ];

  /// The plan a freshly-settled task is delivered through (issue #260): a
  /// [DeliveryPlan] built on the settle's first delivery step, when the
  /// delivery is newly owed. The same channels, the same send, and durable —
  /// the plan is never itself serialized; the record owns the durable state
  /// (its [OrbTask.deliveryOwed] / [OrbTask.fallbackSent] facts), and
  /// [planFor] rebuilds a restarted bridge's plan from them.
  DeliveryPlan _newPlan(OrbTask target) {
    final plan = DeliveryPlan(
      channels: _deliveryChannels(),
      send: (channel) => _sendOn(channel, target),
      durable: true,
    );
    _plans[target.id] = plan;
    return plan;
  }

  /// The delivery plan of [target] (issue #260): the owner of its **owed** /
  /// **once-sent** decisions, one per settled task. Returns the in-memory plan
  /// when one exists (the settle built it), and otherwise **restores** one
  /// from the record's persisted facts ([OrbTask.deliveryOwed] /
  /// [OrbTask.fallbackSent]) — the restart path, where a restored plan resumes
  /// the retry and never re-sends the once-sent fallback (the policy's
  /// **durable** decision). The record owns the durable state; the plan is
  /// rebuilt from it.
  DeliveryPlan planFor(OrbTask target) {
    final existing = _plans[target.id];
    if (existing != null) return existing;
    final plan = DeliveryPlan.restore(
      channels: _deliveryChannels(),
      send: (channel) => _sendOn(channel, target),
      durable: true,
      state: DeliveryState(
        owed: target.deliveryOwed,
        fallbackSent: target.fallbackSent,
      ),
    );
    _plans[target.id] = plan;
    return plan;
  }

  /// The one named delivery step (issue #260, acceptance #2): build the
  /// settled task's plan fresh, then drive the task's delivery while it is the
  /// only pass allowed to (the settle holds the lock; the watcher's retry skips
  /// a task the settle is still delivering — see [_delivering]).
  Future<void> _deliverCompletion(OrbTask target) async {
    final plan = _newPlan(target);
    _delivering.add(target.id);
    try {
      await plan.attempt();
    } finally {
      _delivering.remove(target.id);
    }
    target.applyDeliveryState(
      owed: plan.state.owed,
      fallbackSent: plan.state.fallbackSent,
    );
  }

  /// The watcher's retry of a settled task's delivery (issue #212, #260): the
  /// caller became reachable (it woke, the host service came up, the app
  /// reopened) — attempt the plan again. It goes **through the same plan** the
  /// settle used (or the restored one after a restart), so "push exactly once"
  /// is the policy's **once-sent** fact (the restored plan never re-sends the
  /// fallback), not the retry step happening not to call the push. A task
  /// another pass (the settle) is still delivering is skipped here — its
  /// delivery is in flight, and the next pass retries it if it is still owed.
  Future<void> _retryDelivery(OrbTask target) async {
    if (_delivering.contains(target.id)) return; // the settle is delivering it
    final plan = planFor(target);
    if (!plan.isOwed) return; // nothing owed (a landed delivery): no re-send
    _delivering.add(target.id);
    try {
      await plan.attempt();
    } finally {
      _delivering.remove(target.id);
    }
    target.applyDeliveryState(
      owed: plan.state.owed,
      fallbackSent: plan.state.fallbackSent,
    );
    if (!plan.isOwed) _persist(); // landed: persist the now-not-owed fact
  }

  /// The [DeliveryPlan.send] this service hands its plan (issue #260): the
  /// producer's sender, mapping each channel to its real send and the send's
  /// real outcome to the policy's [SendOutcome]. The policy never sees a
  /// throw (a throwing send is a [SendOutcome.failed] to it); the producer's
  /// own error handling is below. The primary is the in-app injection, the
  /// fallback the out-of-band push.
  Future<SendOutcome> _sendOn(DeliveryChannel channel, OrbTask target) async {
    final caller = target.callerSession;
    if (channel.role == ChannelRole.primary) {
      // The in-app injection is owed on; it lands only when the caller can be
      // reached. A settled task always has a caller (a no-caller task is not
      // owed, so its plan never sends the primary).
      if (caller == null || caller.isEmpty) return SendOutcome.landed;
      final landed = await _injectInto(target);
      return landed ? SendOutcome.landed : SendOutcome.failed;
    }
    // The out-of-band push fallback: dispatched exactly once (the policy's
    // once-sent decision, "never re-sent — not even re-sent after its own
    // failure"); a no-caller or unconfigured push is a no-op the policy
    // records as sent (the delivery is owed on the injection, not the push).
    // The fallback-sent fact is persisted the moment the fallback send is
    // made (issue #212): a crash between the send and the settle's own
    // persist can then never re-arm a second push on a restart — the durable
    // once-sent fact on the record, not a retry step that happens not to push.
    final dispatched = await _pushCompletion(target);
    target.fallbackSent = true; // the policy marks it sent after any send
    _persist();
    return dispatched ? SendOutcome.landed : SendOutcome.failed;
  }

  /// The in-app completion injection (spec §8.3): the message into the
  /// calling session, delivered through the shared injection module method
  /// (ticket #735). The settled task is handed to it directly — the
  /// running-by-session lookup it owns would miss this task (a settled task
  /// is `isDone`, and the lookup matches only running tasks). Returns whether
  /// it landed (a refusing service answers false — the notification is then
  /// owed, not dropped).
  Future<bool> _injectInto(OrbTask target) async {
    final verdict = await _injection.inject(
      task: target,
      message: (task) {
        final buffer = StringBuffer()
          ..write('Orb ${task.orbName} done — work on branch `${task.branch}`')
          ..write('\nStatus: ${task.status}');
        if (task.summary.isNotEmpty) buffer.write('\n\n${task.summary}');
        final pr = task.pr;
        if (pr != null) buffer.write('\n\nPR: $pr');
        return buffer.toString();
      },
    );
    return verdict.outcome == OrbInjectionOutcome.delivered;
  }

  /// The out-of-band push fallback (issue #212): "Orb X done — work on branch
  /// `<the orb's branch>`" (the PR link once it exists) through the existing
  /// FCM path
  /// (issue #24), deep-linked to the calling session — the same place the
  /// in-app injection targets, where the completion message lands when the
  /// app reopens. Returns whether a push was actually dispatched, so the
  /// delivery plan maps the fallback send to a real outcome (issue #260):
  /// `false` when push is not configured (the closure's [notifyProvider]
  /// returns `null` — the in-app retry still owns the delivery then) or the
  /// dispatch throws (a delivery failure never fails the settle).
  Future<bool> _pushCompletion(OrbTask target) async {
    final service = notifyProvider();
    final caller = target.callerSession;
    if (service == null || caller == null || caller.isEmpty) return false;
    final pr = target.pr;
    final body = pr == null
        ? 'work on branch ${target.branch}'
        : 'work on branch ${target.branch} — PR: $pr';
    try {
      await service.send(
        NotifyKind.turnEnded,
        title: 'Orb ${target.orbName} done',
        body: body,
        link: DeepLink.sessionUri(caller).toString(),
      );
      return true;
    } catch (_) {
      // Push is best-effort out-of-band: a delivery failure never fails the
      // settle — the in-app retry keeps owning the delivery.
      return false;
    }
  }

  /// The question-asked notification (issue #587): when an orb's agent asks a
  /// question via the `question` tool, notify the calling session (the one
  /// that dispatched the task via `orb_spawn`) with a push + injected message,
  /// the same way the completion path does.
  ///
  /// [session] is the orb session the `form.created` event carries (a running
  /// task's [OrbTask.session]); the task is looked up by it — the orb has at
  /// most one running task (the busy-orb refusal, issue #351), so the match is
  /// unique. A session with no running task is a manual session (never
  /// dispatched via `orb_spawn`), so no notification is owed and this returns.
  ///
  /// [formId] is the pending question form's id (`frm_…`, issue #726): the
  /// route reads it off the `form.created` payload and the injected message
  /// names it **machine-readably** alongside the orb session id, so the
  /// orchestrator can call `orb_answer_question` (its `orb_session` /
  /// `form_id` inputs) directly instead of asking a human to answer in the UI.
  /// `null` when the event carried no form id (a trimmed payload) — the
  /// notification then keeps the prose-only shape.
  ///
  /// The push deep-links to the **orb's session** (where the question panel
  /// is) — the caller navigates straight to answer it — while the injected
  /// message lands in the calling session:
  /// `"Orb <name> is asking: <question> — answer in its session"` plus the
  /// machine-readable id block (issue #726). Both halves are best-effort (a
  /// failing push or a dead caller session never breaks the event that
  /// triggered this).
  Future<void> handleQuestionAsked({
    required String session,
    required String question,
    String? formId,
  }) async {
    // The in-app injection into the calling session, through the shared
    // injection module method (ticket #735): the running task is looked up
    // by session there. The machine-readable id block (issue #726) names the
    // orb session and the pending form id in the exact key names the
    // `orb_answer_question` tool takes, so the orchestrator can answer
    // directly instead of routing a human.
    final verdict = await _injection.inject(
      session: session,
      message: (task) {
        final buffer = StringBuffer(
          'Orb ${task.orbName} is asking: $question — answer in its session',
        );
        if (formId != null && formId.isNotEmpty) {
          buffer
            ..write('\n\n[orb question — answer with orb_answer_question]')
            ..write('\norb_session: $session')
            ..write('\nform_id: $formId');
        }
        return buffer.toString();
      },
    );

    // No running task for this session (or no caller on it): the question is
    // for a manual session (never dispatched via orb_spawn), so no push is
    // owed either.
    final task = verdict.task;
    if (task == null) return;

    // The push deep-links to the orb's session (where the question panel is)
    // — the caller navigates straight to answer it. It follows the injection
    // now (the module method owns the lookup and the prompt together, ticket
    // #735): the two halves are independent best-effort operations on
    // different seams, so the order is behaviorally invisible — a failing
    // push or a dead caller session never breaks the event that triggered
    // this.
    final service = notifyProvider();
    if (service != null) {
      try {
        await service.send(
          NotifyKind.permissionAsked,
          title: 'Orb ${task.orbName} asking',
          body: question,
          link: DeepLink.sessionUri(session).toString(),
        );
      } catch (_) {
        // Push is best-effort out-of-band: a delivery failure never fails
        // the notification — the in-app injection already owns the delivery.
      }
    }
  }

  /// The orb's mid-task notify (issue #672, the orb → host direction): an
  /// orb's agent flags something to the host **before its run ends** — the
  /// symmetrical direction to [handleQuestionAsked]'s question notification,
  /// and to the `orb_message` tool's host → orb direction.
  ///
  /// [session] is the **notifying orb's own session** (the tool's context
  /// session id — the session the orb's agent runs in): the task is looked up
  /// by it exactly like the question path does (the orb has at most one
  /// running task — the busy-orb refusal, issue #351 — so the match is
  /// unique), and the message is injected into that task's **calling session**
  /// (the one that dispatched the task via `orb_spawn`):
  /// `"Orb <name> reports: <message>"`. The orb continues its task; the host
  /// is notified mid-run.
  ///
  /// The outcome (the [OrbNotifyOutcome] the HTTP route maps):
  /// - [OrbNotifyOutcome.notOwed] — no running task matches the session (an
  ///   unknown session, a manual session never dispatched via `orb_spawn`, or
  ///   a settled task), or the task carries no caller: the same early return
  ///   the question path takes — no notification is owed.
  /// - [OrbNotifyOutcome.injectionFailed] — the task and its caller resolved,
  ///   but `sessions.service.prompt` threw (a dead caller session): the
  ///   notification is dropped **best-effort** — the same contract the
  ///   question notification keeps (the task continues to run; its completion
  ///   is still delivered when it settles).
  /// - [OrbNotifyOutcome.delivered] — the injection landed.
  Future<OrbNotifyOutcome> handleNotify({
    required String session,
    required String message,
  }) async {
    // The lookup and the best-effort caller prompt, through the shared
    // injection module method (ticket #735) — the question path's lookup,
    // owned in one place. No running task (a manual session, an unknown
    // session, a settled task) or no caller answers notOwed; a dead caller
    // session (a prompt failure) answers injectionFailed — the notification
    // is dropped best-effort, the orb's run continues and its completion is
    // still delivered when the task settles.
    final verdict = await _injection.inject(
      session: session,
      message: (task) => 'Orb ${task.orbName} reports: $message',
    );
    return switch (verdict.outcome) {
      OrbInjectionOutcome.delivered => OrbNotifyOutcome.delivered,
      OrbInjectionOutcome.notOwed => OrbNotifyOutcome.notOwed,
      OrbInjectionOutcome.injectionFailed => OrbNotifyOutcome.injectionFailed,
    };
  }

  void _persist() {
    // The retention policy (behavior change #2) applies on every persist:
    // the pruned settled tail is dropped from the heap and from the file at
    // the same moment, so the tasks file never carries what the heap does not
    // hold anymore.
    _pruneTasks();
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        const JsonEncoder.withIndent('  ')
            .convert([for (final task in _tasks) task.toJson()]),
      );
    } catch (_) {
      // Persistence is best-effort: the live bridge still serves the task.
    }
  }

  /// The ids the orb domain says are alive (every `orbs.list` call goes
  /// through [_listOrbs], and a creation adds its orb's id in the spawn
  /// path): the liveness fact the retention's creating-task-edge bucket
  /// reads off. Replaced — never unioned — by each successful list read, so
  /// a deleted orb drops out on the next read (its edge becomes prunable),
  /// and a freshly created orb's id is added by the creation itself (the
  /// list read of the spawn that created it predates the creation).
  /// `null` until the first successful read — then every edge is kept: the
  /// liveness fact is unknown, so the prunable set shrinks, never grows.
  ///
  /// "Alive" means "in the list" (any state, orphan included): an orb that
  /// exists (even stopped, even orphaned) still owns its spawn-tree edge —
  /// a stopped orb can be woken, its agent's control rights survive its
  /// stops — only a deleted one (gone from the list) retires its edge.
  Set<String>? _knownAliveOrbs;

  /// The orb list, refreshed for the retention's liveness read: a successful
  /// read replaces [_knownAliveOrbs] with the list's ids (the list is the
  /// truth of which orbs exist); a failed read keeps the last good fact,
  /// which can only linger an edge (keep the record of an orb that has since
  /// died), never prune a live one.
  Future<List<OrbRecord>> _listOrbs({bool includePr = false}) async {
    final rows = await orbs.list(includePr: includePr);
    _knownAliveOrbs = {for (final row in rows) row.id};
    return rows;
  }

  /// The caller's orb sessions (issue #726): the discovery surface behind the
  /// `orb_sessions` tool — "list the sessions of my orbs so `orb_message` /
  /// `orb_answer_question` can target one". The sessions come from the home
  /// list's **orb-stamped** rows (the composite stamps every session of a
  /// running orb with its orb id, spec §7.2), joined with the orb list for
  /// each row's orb name, and scoped to the caller:
  ///
  /// - an **agent** (a non-empty [callerSession]) sees only the sessions of
  ///   the orbs inside its spawn tree — the same `canControl` the answer,
  ///   message, and stop/delete/export endpoints scope on (issue #100, spec
  ///   §8.4);
  /// - the **human** (no caller) sees every orb's sessions, unrestricted.
  ///
  /// A row carries the session id, the orb it lives on (id + name), whether
  /// its turn is active, and its waiting fact (a pending question or
  /// permission). A degraded orb read (docker down) drops its rows — the
  /// read never fails on it; a failed home-list read answers an empty list
  /// (the same degradation posture the route takes).
  Future<List<OrbSessionRow>> orbSessions({String? callerSession}) async {
    List<Session> rows;
    try {
      rows = await sessions.list();
    } on OpencodeServiceError {
      return const []; // A degraded home list: no sessions to list.
    }
    final stamped = [
      for (final row in rows)
        if (row.orb != null && row.orb!.isNotEmpty) row,
    ];
    // The discovery agreement (issue #757, part 3): the durable task
    // registry's dispatched sessions of the orbs the orb list says are
    // alive — the resolver's two-branch rule (transient stamp first,
    // durable registry second, ticket #733) applied to this read's orb
    // filtering. A degraded live-upstream window drops an orb's stamped
    // rows while the container is alive; the registry knows the session
    // the bridge dispatched onto it, so it must not be missed (the #757
    // disagreement: `orb_sessions` not listing a session the registry
    // knows as dispatched onto a live orb). The liveness gate is the orb
    // LIST (the same truth the spawn surface's retention reads), not the
    // stamped rows — a degraded window drops the rows but the list still
    // names the orb; an unreadable list concludes nothing, so the
    // registry branch stays off rather than guess. Sessions the home list
    // already carries are not duplicated — the stamped pass keeps their
    // live `active` / `waiting` facts.
    final registrySessions = <(String, String)>[];
    List<OrbRecord> orbList = const [];
    try {
      orbList = await _listOrbs();
    } catch (_) {
      // The orb list is unreadable (docker down): the liveness fact is
      // unknown, the registry branch cannot conclude — the stamped pass
      // still answers, its names stay null.
    }
    if (orbList.isNotEmpty) {
      final liveOrbs = <String>{for (final orb in orbList) orb.id};
      final listed = <String>{for (final row in rows) row.id};
      for (final task in _tasks) {
        if (task.isDone || task.session.isEmpty) continue;
        if (!liveOrbs.contains(task.orb)) continue;
        if (listed.contains(task.session)) continue;
        registrySessions.add((task.session, task.orb));
      }
    }
    if (stamped.isEmpty && registrySessions.isEmpty) return const [];
    final names = <String, String>{};
    for (final orb in orbList) {
      names[orb.id] = orb.name;
    }
    final caller = callerSession?.trim();
    final hasCaller = caller != null && caller.isNotEmpty;
    final result = <OrbSessionRow>[];
    for (final row in stamped) {
      final orbId = row.orb!;
      if (hasCaller && !await canControl(callerSession: caller, orbId: orbId)) {
        continue; // Outside the caller's spawn tree: not its session to see.
      }
      result.add(
        OrbSessionRow(
          session: row.id,
          orb: orbId,
          orbName: names[orbId],
          active: row.active,
          waiting: row.waiting,
        ),
      );
    }
    // The registry branch's rows: a session the live list does not carry
    // (the degraded window dropped its stamp) — its `active` / `waiting`
    // facts are the composite's live reads the list would have carried, so
    // they read false here ("cannot conclude", the read's own posture: the
    // session is listed because the registry knows it dispatched, never
    // with a guessed liveness).
    for (final (session, orbId) in registrySessions) {
      if (hasCaller && !await canControl(callerSession: caller, orbId: orbId)) {
        continue; // Outside the caller's spawn tree: not its session to see.
      }
      result.add(
        OrbSessionRow(
          session: session,
          orb: orbId,
          orbName: names[orbId],
          active: false,
          waiting: false,
        ),
      );
    }
    return result;
  }

  /// Loads the persisted task log.
  ///
  /// The file carries exactly what the heap holds (the retention policy is
  /// applied on every [_persist], so it never outlives the heap's bound): a
  /// restarted bridge loads the pruned set, resumes the running/owed tasks,
  /// and re-walks the still-alive orbs' spawn-tree edges from the records
  /// the prune kept — a record that was pruned while running the previous
  /// process is simply gone, by design (the retention's verified consumer
  /// facts: no consumer reads it).
  void _load() {
    try {
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! List) return;
      for (final row in decoded) {
        _tasks.add(OrbTask.fromJson(row));
      }
      _tasks.sort((a, b) => b.created.compareTo(a.created));
    } catch (_) {
      // A corrupt tasks file starts the surface fresh.
    }
  }

  String _token() {
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(
      8,
      (_) => alphabet[_random.nextInt(alphabet.length)],
    ).join();
  }
}
