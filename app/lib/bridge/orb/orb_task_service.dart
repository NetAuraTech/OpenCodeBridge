import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../sessions/model/command.dart';
import '../../orbs/model/orb.dart';
import '../../sessions/model/message.dart';
import '../../sessions/model/session_detail.dart';
import '../../sessions/model/turn_active.dart';
import '../../notify/deep_link.dart';
import '../../notify/notify_kind.dart';
import '../afk/afk_spawn_gate.dart';
import '../notify/delivery_policy.dart';
import '../notify/notify_service_contract.dart';
import '../sessions/sessions_repository_contract.dart';
import '../core/opencode/opencode_service.dart';
import 'orb_embedded.dart';
import 'orb_model_availability.dart';
import 'orb_project_resolver.dart';
import 'orb_service.dart';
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
    final existingOrbId = await _existingTargetOrbId(projectId, orb);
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

    final (record, created) = await _targetOrCreateOrb(
      projectId,
      task,
      orb,
      seed,
      branch: branch,
    );
    if (created) {
      // The retention's liveness fact: this spawn just created the orb —
      // the spawn's own list read predates the create, so the id is added
      // here (its edge record is the spawn tree's edge into the new orb).
      _knownAliveOrbs?.add(record.id);
    }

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
        // refusal — it is a property of the image, not of the run.
        toolchain: OrbEmbedded.toolchain,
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
          createdOrb: created,
          task: task,
          created: DateTime.now().millisecondsSinceEpoch,
          status: 'model_unavailable',
          summary: '$cause. To recover, $recovery.',
          completed: DateTime.now().millisecondsSinceEpoch,
          // The image's toolchain (issue #354): the answer carries it even
          // on a refusal — it is a property of the image, not of the run.
          toolchain: OrbEmbedded.toolchain,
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
      createdOrb: created,
      task: task,
      textHash: _textHash(task),
      dispatchId: dispatchId?.trim(),
      created: DateTime.now().millisecondsSinceEpoch,
      // The sandbox image's toolchain (issue #354, acceptance #1): the
      // driver reads the toolchain off the spawn answer instead of spending
      // a probe orb. It is the image definition's own pins —
      // `OrbEmbedded.toolchain` parses the Dockerfile's ARG defaults — so a
      // pin that moves there moves the answer with it (never a prose copy).
      toolchain: OrbEmbedded.toolchain,
    );
    _tasks.insert(0, dispatched);
    _persist();

    try {
      await sessions.service.prompt(session.id, task);
    } catch (e) {
      // The dispatch itself failed: the task can never run, so it settles
      // failed right here (and the caller sees the error).
      dispatched.status = 'failed';
      dispatched.summary = 'the task prompt could not be delivered: $e';
      dispatched.completed = DateTime.now().millisecondsSinceEpoch;
      _persist();
      rethrow;
    }
    _startWatching();
    return dispatched;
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
  Future<(OrbRecord, bool)> _targetOrCreateOrb(
    String projectId,
    String task,
    String? orb,
    String? seed, {
    String? branch,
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
          await _createSeeded(projectId, orb, seed, branch: branch),
          true,
        );
      }
      return (await _createOrb(projectId, orb, branch: branch), true);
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
  Future<OrbRecord> _createOrb(
    String projectId,
    String name, {
    String? branch,
  }) async {
    final checkout = await _checkoutOf(projectId);
    return orbs.create(
      project: projectId,
      name: name,
      checkout: checkout,
      branch: branch,
    );
  }

  /// The seeded clone (spec §3.3): the seed's branch tip, read from the
  /// remote through [OrbTaskContract.seedBranch] — the seed parent may be
  /// stopped, and its uncommitted working tree is never part of the seed.
  /// The clone's base label carries the seed's branch: the orb's PR stacks
  /// on the parent's branch, not the default.
  /// [branch] (issue #353) is the named branch the work lands on; `null`
  /// keeps the internal `orb/<id>` default.
  Future<OrbRecord> _createSeeded(
    String projectId,
    String name,
    String seed, {
    String? branch,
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
    return orbs.create(
      project: projectId,
      name: name,
      checkout: checkout,
      base: base,
      branch: branch,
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
          if (_owesWork(task)) await _retryDelivery(task);
          // Issue #673's second gap: a settled task whose orb session goes
          // active again (a new turn — resumed via orb_message, a steer,
          // anything) is re-armed back to running and re-settled through the
          // same push gate. The resume watch runs on the settled task's own
          // pace (its own window, its own read), independent of the delivery
          // retry above.
          await _rearmIfResumed(task);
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

  /// The dead-before-completion settle (issue #496), the gate that runs first
  /// in [_check]: settles [target] `died` when its orb's container is gone
  /// (the raw status `exited`/`dead`) **and** the orb carries no clean-stop
  /// marker — a crash, whose in-orb session (and any uncommitted, unpushed
  /// work) is gone, so no turn outcome can ever arrive.
  ///
  /// Returns whether the task settled on this path. It is **conclusive** —
  /// a gone container settles at once, with no missing window — unlike the
  /// session-404 window [_check] then runs, which absorbs transient 404s and
  /// the two paths are never conflated: a gone container is a death, a 404 is
  /// (at most) a lost session the window paces. A clean stop (the marker set)
  /// is **not** a death — the work moved to the host and the task keeps
  /// running — so a marked orb passes. A container that is up, or whose state
  /// cannot be read (docker down, an orphan), passes too: a degraded read must
  /// never claim the orb is dead.
  ///
  /// The settle keys on the **container status and `completed == null`** (the
  /// trap), not on the composed orb state alone: `OrbState.compose` collapses
  /// `exited`/`dead` to `stopped`, which is exactly what a *clean* stop also
  /// composes — the raw status plus the marker is what separates the two.
  Future<bool> _settleIfDead(OrbTask target) async {
    if (target.isDone) return false;
    final state = await _containerStateForDeath(target);
    if (state != 'exited' && state != 'dead') return false;
    // A clean stop (the marker set) is not a death: the work moved to the
    // host, so the task keeps running.
    if (orbs.stoppedMarker(target.orb)) {
      return false;
    }
    target.lastKnown = state;
    target.lastKnownAt = DateTime.now().millisecondsSinceEpoch;
    await _settle(
      target,
      'died',
      'the orb ${target.orbName} died (container ${target.lastKnown}) before '
          'the task settled — its session and any uncommitted, unpushed work '
          'are lost. Re-dispatch the same task to redeliver it, or report the '
          'lost work; nothing else will settle it.',
    );
    return true;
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

  /// One completion check: when the orb session reports a turn outcome, the
  /// task completes — status, summary, PR, persistence, injection.
  ///
  /// The first, conclusive step is the dead-before-completion gate (issue
  /// #496, [_settleIfDead]): a task whose orb's container is gone
  /// (`exited`/`dead`, no clean-stop marker) settles `died` at once — before
  /// any session read, because a gone container's session can never report an
  /// outcome and the 404 it would produce is the host fallback (the orb is
  /// no longer routable), which the window below would never count. The two
  /// paths are distinct: a gone **container** settles `died` immediately; a
  /// gone **session** (404) settles `failed` only after the missing window.
  ///
  /// A session that reports **no outcome** can still end its task (issue
  /// #169): opencode persists no `outcome` for a turn whose session was
  /// migrated to the host when its orb stopped, so that session answers 200
  /// without one forever. But **idle alone is not done** (issue #673): a
  /// long reasoning generation produces no messages for minutes, the
  /// session's active-list membership can drop it mid-thought, and the old
  /// idle-only window settled the task `succeeded` with a reasoning
  /// fragment as its summary while the agent was still working. The settle
  /// now reads the session's **history** first, through the same
  /// incomplete-step signal the structured view's Active decision uses
  /// ([turnActive]'s history walk — an assistant row without a `completed`
  /// timestamp is a mid-step turn):
  ///
  /// - **mid-step** (the newest non-compaction row is an incomplete
  ///   assistant message): the turn is in flight — never settle, whatever
  ///   the active list or the idle window says (scenario 1, the observed
  ///   case). The idle window never starts.
  /// - **persisted error** (the newest row carries a terminal
  ///   `Session.StructuredError` — opencode persists the exhausted retry's
  ///   error or an abort on the message row, e.g. `{"type":"aborted",
  ///   "message":"Step interrupted"}`): the turn died — settle `failed`
  ///   carrying the **real** error, not a fake `succeeded` + fragment
  ///   (scenario 2).
  /// - **orphaned stream** (the incomplete step stays incomplete past
  ///   [settleStalledWindow], comfortably past any legitimate long
  ///   generation): the stream is dead but no error was persisted —
  ///   settle the distinct `stalled` status instead of hanging the task
  ///   `running` for the life of the bridge (scenario 3).
  /// - **idle and outcome-less with a complete step** (the #169 path): the
  ///   turn is genuinely over, its outcome was simply never recorded — the
  ///   [settleIdleWindow] window settles it, now reporting the honest
  ///   `ended_prematurely` status (scenario 4: the agent stopped without
  ///   finishing, which is not a success — the status must tell the truth
  ///   and name the positive path) rather than `succeeded`.
  ///
  /// Likewise a session the service reports **gone** (404) for
  /// [settleMissingWindow] can never report an outcome again: its task
  /// settles `failed`. The windows are wall time, not read counts: the
  /// watcher and a concurrent waiter poll the same task, so only time
  /// separates a settled turn from a dispatch whose agent has not started
  /// its first step. Any other read error is transient (a transport
  /// failure, a degraded orb pass) and counts for nothing — the next pass
  /// retries.
  ///
  /// The 404 is conclusive only when the task's orb is actually **routable**
  /// (issue #211/#276). The task service does not decide that itself — it
  /// *asks* the live-upstream module (issue #274) for the per-orb verdict,
  /// and settles `failed` only on [UpstreamVerdict.reachable] (the composite
  /// has an upstream, so a session it 404s is a gone one) or
  /// [UpstreamVerdict.gone] (the orb was deleted out from under the task).
  /// On [UpstreamVerdict.unroutable] (the orb is in a readable list but has
  /// no upstream — still booting, stopped, broken) or [UpstreamVerdict.unknown]
  /// (docker down — the list cannot be read, and the composite degrades
  /// host-only), the 404 is the host fallback, not proof the session is gone,
  /// so it is inconclusive and the window restarts once the orb is routable
  /// again. Counting it would settle a mid-flight task `failed` while the
  /// work still runs: the task stays `running` until the orb is routable and
  /// the turn ends for real (or the session is genuinely lost, which the
  /// routable-orb window then settles).
  Future<void> _check(OrbTask target) async {
    if (target.isDone) return;
    // The dead-before-completion gate (issue #496), first and conclusive: a
    // gone container (the raw status `exited`/`dead`, read from the
    // container — not the composed orb state, which collapses both to
    // `stopped`) means the in-orb session and any uncommitted, unpushed work
    // are gone, and no turn outcome can ever arrive. That is conclusive at
    // once — it settles `died` immediately, with no missing window — unlike
    // a session 404, which the window below still absorbs. A clean stop is
    // not a death (its work moved to the host, and the task keeps running),
    // so the gate skips a marked orb. A container that is up — or whose
    // state cannot be read (docker down, an orphan) — passes straight to the
    // session checks, which then decide as they did before this path existed.
    if (await _settleIfDead(target)) return;
    final now = DateTime.now();
    final SessionDetail detail;
    try {
      detail = await sessions.detailWithActive(target.session);
    } on OpencodeServiceError catch (e) {
      _idleSince.remove(target.id);
      _stalledSince.remove(target.id);
      if (e.statusCode == HttpStatus.notFound) {
        if (!await _missingReadConclusive(target)) {
          // The orb is not up yet (still booting): the 404 is the composite's
          // fallback to a host that cannot know the orb session, not proof
          // the session is gone (issue #211). The window restarts once the
          // orb is running again.
          _missingSince.remove(target.id);
          return;
        }
        final since = _missingSince.putIfAbsent(target.id, () => now);
        if (now.difference(since) >= settleMissingWindow) {
          // The session itself is gone: no turn outcome can ever arrive.
          await _settle(
            target,
            'failed',
            'the orb session no longer exists — its result was lost with it',
          );
        }
        return;
      }
      rethrow;
    }
    _missingSince.remove(target.id);
    final outcome = detail.outcome;
    if (outcome == null) {
      if (detail.active) {
        _idleSince.remove(target.id);
        _stalledSince.remove(target.id);
        return;
      }
      // The in-flight-step check (issue #673): the active list is the
      // service's word, but it can drop a session mid-generation — the
      // premature-settle bug. The history's own word holds the task back:
      // an incomplete assistant row (no `completed` timestamp) is a
      // mid-step turn, whatever the active list says. Read before any
      // window starts, so the idle window never counts a mid-step turn.
      final history = await _readHistory(target);
      final error = persistedTurnError(history);
      if (error != null) {
        // The turn died with a persisted error (scenario 2): opencode
        // writes the exhausted retry's error or the abort onto the message
        // row. Settle `failed` carrying the REAL error — never the fake
        // `succeeded` + reasoning fragment the idle window used to produce.
        _idleSince.remove(target.id);
        _stalledSince.remove(target.id);
        await _settle(target, 'failed', _errorSummary(error));
        return;
      }
      if (stepActiveAt(history)) {
        // Mid-step (scenario 1): the turn is in flight — do not settle,
        // do not start the idle window. The stalled valve (scenario 3)
        // measures how long this one continuous incomplete step has been
        // incomplete; any other read clears it, so it can never span a
        // completed step. A step waiting out a **scheduled** provider retry
        // (issue #155's `retry`, with the next attempt still in the future)
        // does not count toward the valve: the service is actively working
        // the step, not orphaned — the valve fires only on a stream that is
        // genuinely dead (incomplete, no error, no retry pending).
        final row = newestHistoryRow(history)!;
        final retryPending =
            row.retry != null &&
            row.retry!.at > DateTime.now().millisecondsSinceEpoch;
        if (retryPending) {
          _stalledSince.remove(target.id);
          return;
        }
        final since = _stalledSince.putIfAbsent(target.id, () => now);
        if (now.difference(since) >= settleStalledWindow) {
          await _settle(
            target,
            'stalled',
            'the orb session\'s latest assistant step has been incomplete '
                'for over ${settleStalledWindow.inSeconds}s with no error '
                'persisted — the stream is orphaned: the work stopped mid-step '
                'and no outcome ever arrived. $_reDispatchRecovery',
          );
        }
        return;
      }
      _stalledSince.remove(target.id);
      final since = _idleSince.putIfAbsent(target.id, () => now);
      if (now.difference(since) < settleIdleWindow) return;
      // A session parked on a permission question is not done: the human
      // answering later resumes the turn, and settling now would announce a
      // completion that never happened.
      try {
        if ((await sessions.service.pendingPermissions(target.session))
            .isNotEmpty) {
          _idleSince.remove(target.id);
          return;
        }
      } on OpencodeServiceError {
        return; // Permissions unknown: the next pass retries the settle.
      }
      // Idle, outcome-less, and the step complete (the #169 path): the
      // turn ended without an outcome being recorded. That is NOT a
      // success (issue #673, scenario 4): the agent stopped without
      // finishing, and the status must tell the truth — the honest
      // `ended_prematurely` shape, not `succeeded` + a reasoning fragment.
      await _settle(
        target,
        'ended_prematurely',
        'the orb session ended its turn without reporting an outcome — '
            'the agent stopped before finishing the work (no failure was '
            'persisted either). To recover, $_reDispatchRecovery',
      );
      return;
    }
    _idleSince.remove(target.id);
    // The reads below cross the event loop, so a concurrent waiter (the
    // `wait: true` path polls too) may have completed the task in the
    // meantime: the settle below is guarded on the task still being open.
    if (target.isDone) return;
    String summary = '';
    try {
      final messages = await sessions.service.getMessages(target.session);
      for (final message in messages.reversed) {
        if (message.role == 'assistant' && (message.text ?? '').isNotEmpty) {
          summary = message.text!;
          break;
        }
      }
    } catch (_) {
      // No summary is a fine degraded completion.
    }
    await _settle(target, outcome, summary);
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

  /// The `failed`-family settle summary carrying a persisted turn error's
  /// REAL cause (issue #673, scenario 2): the error's type and message, the
  /// HTTP status when it carried one, and the row it rode — the evidence a
  /// re-dispatch or a report-and-wait decision needs, instead of the fake
  /// `succeeded` + reasoning fragment the idle window used to produce.
  String _errorSummary(SessionMessage error) {
    final cause = error.error!;
    final buffer = StringBuffer()
      ..write('the orb session\'s turn died with a persisted error — ')
      ..write('${cause.type}: ${cause.message}');
    if (cause.status != null) buffer.write(' (HTTP ${cause.status})');
    buffer.write('. The work stopped mid-turn and no outcome was reported.');
    return buffer.toString();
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
  /// The recovery path every unverified-push note names (issue #352): the
  /// caller re-dispatches the very same task (the idempotent retry returns it
  /// if still running) so the push is re-verified and re-pushed.
  static const String _reDispatchRecovery =
      're-dispatch the same task to re-verify and re-push.';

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
            'To recover, $_reDispatchRecovery',
      );
    }
    if (sha == null) {
      return _PushVerdict(
        ok: false,
        note:
            'the push was not verified — branch ${target.branch} is not on '
            'the remote (git ls-remote found no such branch). '
            'To recover, $_reDispatchRecovery',
      );
    }
    if (pushFailing) {
      return _PushVerdict(
        ok: false,
        note:
            'the push was not verified — the orb\'s post-commit hook '
            'reported its push to the remote failed (push-failed marker), so '
            'the remote tip is not the work this turn ended with. '
            'To recover, $_reDispatchRecovery',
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
      final landed = await _injectInto(caller, target);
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
  /// calling session. Returns whether it landed (a dead caller, or a
  /// refusing service, answers false — the notification is then owed, not
  /// dropped).
  Future<bool> _injectInto(String caller, OrbTask target) async {
    final buffer = StringBuffer()
      ..write('Orb ${target.orbName} done — work on branch `${target.branch}`')
      ..write('\nStatus: ${target.status}');
    if (target.summary.isNotEmpty) buffer.write('\n\n${target.summary}');
    final pr = target.pr;
    if (pr != null) buffer.write('\n\nPR: $pr');
    try {
      await sessions.service.prompt(caller, buffer.toString());
      return true;
    } catch (_) {
      return false;
    }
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
  /// The push deep-links to the **orb's session** (where the question panel
  /// is) — the caller navigates straight to answer it — while the injected
  /// message lands in the calling session:
  /// `"Orb <name> is asking: <question> — answer in its session"`. Both
  /// halves are best-effort (a failing push or a dead caller session never
  /// breaks the event that triggered this).
  Future<void> handleQuestionAsked({
    required String session,
    required String question,
  }) async {
    // Find the running task by session.
    OrbTask? task;
    for (final t in _tasks) {
      if (t.session == session && !t.isDone) {
        task = t;
        break;
      }
    }
    // No running task for this session: the question is for a manual session
    // (not dispatched via orb_spawn), so no notification is owed.
    if (task == null) return;

    final caller = task.callerSession;
    if (caller == null || caller.isEmpty) return;

    // The push deep-links to the orb's session (where the question panel is).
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
        // the notification — the in-app injection still owns the delivery.
      }
    }

    // The in-app injection into the calling session.
    final message =
        'Orb ${task.orbName} is asking: $question — answer in its session';
    try {
      await sessions.service.prompt(caller, message);
    } catch (_) {
      // The injection is best-effort: a dead caller session (a prompt failure)
      // means the notification is dropped, but the task continues to run and
      // its completion will be delivered when the caller becomes reachable.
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
    // Find the running task by session (the question path's lookup).
    OrbTask? task;
    for (final t in _tasks) {
      if (t.session == session && !t.isDone) {
        task = t;
        break;
      }
    }
    // No running task for this session: the notify is from a manual session
    // (never dispatched via orb_spawn), or the task already settled — no
    // caller to notify (the question path's early return).
    if (task == null) return OrbNotifyOutcome.notOwed;

    final caller = task.callerSession;
    if (caller == null || caller.isEmpty) return OrbNotifyOutcome.notOwed;

    // The in-app injection into the calling session — the same mechanism as
    // the completion and question notifications.
    try {
      await sessions.service.prompt(
        caller,
        'Orb ${task.orbName} reports: $message',
      );
      return OrbNotifyOutcome.delivered;
    } catch (_) {
      // The injection is best-effort: a dead caller session (a prompt
      // failure) means the notification is dropped, but the orb's run
      // continues and its completion will be delivered when the task
      // settles.
      return OrbNotifyOutcome.injectionFailed;
    }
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
