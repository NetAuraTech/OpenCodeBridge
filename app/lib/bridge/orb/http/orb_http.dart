/// The orb domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #462, ADR-0010): the routes, request handlers, and path definitions
/// of the orb endpoints — the image rebuild retargeted to every preset
/// (issues #92, #879), the orphaned orb images' read and confirmed cleanup
/// (issue #934), the catalogue read (issue #847), the image presets
/// (issue #850) and the eager builds they kick with their status read
/// (issue #935), the per-project image defaults (issue #855), the stack
/// detection (issue #867), the orb create/list (issue #93), the spawn
/// surface (issues #99, #143), the agent-facing orb controls (issue #100),
/// the protected deletion (issue #98), and the orb lifecycle actions
/// (issues #97, #98, #102) — live
/// together in the domain's own HTTP module — the route and what it serves
/// live together.
/// The composition root (the bridge's start wiring) splices this table into
/// the dispatch order; the order is pinned by the route shape test and is
/// unchanged by the move.
///
/// Issue #819: the management endpoints (`/api/orb/spawn`,
/// `/api/orb/stop|delete|export`, `/api/orb/message`, `/api/orb/sessions`)
/// refuse an **orb-hosted** caller with 403 `orb_host_only` — the in-orb
/// surface is host-contact only (`orb_notify` + the question flow); the
/// guard runs in the handlers through [OrbTaskService.refuseOrbHostedCaller],
/// before any work.
library;

import 'dart:convert';
import 'dart:io';

import '../../../sessions/model/command.dart';
import '../../core/http/router.dart';
import '../../core/opencode/opencode_service.dart';
import '../../docker/docker_repository_contract.dart';
import '../../sessions/sessions_repository_contract.dart';
import '../orb_catalogue.dart';
import '../orb_image_builder.dart';
import '../orb_image_default_store.dart';
import '../orb_preset_dockerfile.dart';
import '../orb_preset_store.dart';
import '../orb_project_resolver.dart';
import '../orb_session_resolver.dart';
import '../orb_service.dart';
import '../orb_stack_detection.dart';
import '../orb_sessions_composition.dart';
import '../orb_task_service.dart';

/// The explicit image rebuild (spec §5.3, §9.5; issues #92, #879):
/// `POST /api/orb/image/rebuild` rebuilds **every preset's expected
/// image** — the sweep iterates the preset tier and rebuilds each
/// `orb:<slug>-<hash>` from its generated context (issue #851), the
/// mechanism base built once at the ensure chain's head (issue #849),
/// never per preset — so a catalogue bump reaches all projects on demand.
/// Success is a 200 with `{"tags": […]}` — every rebuilt image's tag — the
/// build logs streaming onto the unified event stream.
const String orbImageRebuildPath = '/api/orb/image/rebuild';

/// The orphan-image read (issue #934): `GET /api/orb/image/orphans` answers
/// 200 with `{"orphans": [{"tag": …, "sizeBytes": …}]}` — every `orb:*`
/// image that is neither the current expected base tag, nor the expected tag
/// of a stored preset, nor referenced by a stored orb record (running **or**
/// stopped) — the set the Orbs tab's cleanup confirmation lists **before**
/// anything is deleted (the destructive action's two-step: read, confirm,
/// delete — the cleanup endpoint re-validates against the current orphan set
/// at delete time). No docker CLI on the host is 503 `docker_unavailable`; a
/// daemon failure is 502 `docker_unreachable`.
const String orbImageOrphansPath = '/api/orb/image/orphans';

/// The orphan-image cleanup (issue #934): `POST /api/orb/image/cleanup`
/// with the body `{"tags": […]}` deletes exactly the **confirmed** tags —
/// the dialog's list — and answers 200 with `{"deleted": […]}`, the tags
/// actually removed. The keep rule is absolute at delete time: each
/// confirmed tag is re-validated against the CURRENT orphan set, and a tag
/// that stopped being orphaned (kept, or gone) is skipped, never deleted.
/// The first daemon refusal stops the sweep and surfaces its named error
/// (409 `image_delete_refused` with the refused tag and the CLI's real
/// reason — docker refusing because an image is in use — never swallowed).
/// No docker CLI on the host is 503 `docker_unavailable`; a daemon failure
/// is 502 `docker_unreachable`.
const String orbImageCleanupPath = '/api/orb/image/cleanup';

/// The catalogue read (spec #846, issue #847): `GET /api/orb/catalogue`
/// answers `{"entries": [...]}` — the app's Catalogue: every installable
/// image entry (toolchain or service) with its name and its resolved
/// pinned version, the pins the shipped image carries (the embedded
/// Dockerfile's ARG defaults — [OrbCatalogue]). Read-only: what an image
/// preset can pick and at which version; the catalogue grows with app
/// releases (python joined with issue #857, mysql with #859, go with
/// #858), never with a rolling `latest`.
const String orbCataloguePath = '/api/orb/catalogue';

/// The image presets (spec #846, issues #850/#864): `POST /api/orb/presets`
/// creates one — the body is `{"name": "my-preset", "toolchains"?: […],
/// "services"?: […], "packages"?: […], "sources"?: […]}` (the pick fields
/// optional — an absent field is an empty list) — `PUT /api/orb/presets`
/// replaces a stored descriptor in full (issue #864: the same body shape;
/// the name is the immutable reference key, an edit never renames, and an
/// absent pick field becomes an empty list — no merge), `DELETE
/// /api/orb/presets` removes one (issue #864: the body is `{"name": …}` —
/// it succeeds while referenced, answering `{"name": …, "usedBy": […]}`,
/// the projects whose image default names it), and `GET
/// /api/orb/presets` answers `{"presets": […]}`, the stored descriptors by
/// name, each row carrying its `usedBy` (issue #864 — composed here from
/// the image-default store; the descriptor files stay pure). Create and
/// edit kick the preset's image build **in the background** (issue #935 —
/// fire-and-forget: the build takes minutes and must not block the
/// answer; a failed build keeps the preset, the lazy path re-tries at the
/// next spawn), and the builds' status reads through
/// [orbPresetBuildsPath]. The store
/// behind them ([OrbPresetStore]) validates the name
/// (globally-unique, path-safe lowercase slug, ≤64 chars, the `base` prefix
/// reserved for the base tag) and the picks against the Catalogue
/// ([OrbCatalogue]), and writes the descriptor atomically under the
/// app-owned config dir. The failure family is named: `invalid_preset`
/// (invalid descriptor), `toolchain_unknown` (a pick the catalogue does not
/// carry), `preset_name_taken` (a taken name), `preset_not_found` (the
/// edit/delete surface's). Issue #863: the
/// `orb_presets` agent tool carries the caller session on every action (the
/// body's `session`, the list's `?session=` query) — the #819 guard refuses
/// an orb-hosted caller with 403 `orb_host_only` (the host-only management
/// boundary); the UI's calls carry none (the human is unrestricted).
const String orbPresetsPath = '/api/orb/presets';

/// The preset image builds' status (issue #935): `GET /api/orb/preset-builds`
/// answers `{"builds": […]}` — one row per preset whose image build is in
/// flight (`{"preset": …, "state": "building"}`) or whose last eager build
/// failed (`{"preset": …, "state": "failed", "reason": …}`) — the eager
/// builds the create/edit kick (fire-and-forget, [OrbImageBuilder.
/// kickPresetBuild]) tracked by the image builder. The UI reads it once on
/// load and polls it **only while a build is in flight** (the
/// loader/failure indicator's event-driven read — never a standing poll).
/// No docker CLI on the host answers the empty list: nothing can build, and
/// the create/edit surface still stores descriptors (the lazy path stays
/// the build route). The rows name the presets by their reference key (the
/// tag → preset mapping the builder's slug vocabulary owns —
/// [OrbBuildContext.presetSlugOf]).
const String orbPresetBuildsPath = '/api/orb/preset-builds';

/// The per-project image defaults (spec #846, issue #855): `POST
/// /api/orb/image-defaults` sets one project's image default — the body is
/// `{"project": "<project id>", "preset": "<preset name>"}`, a reference to
/// a **stored** preset: the store resolves the name against the preset tier
/// ([OrbPresetStore.require]) before it stores it, an unknown name answering
/// the family's named 404 `preset_not_found`. The read is `GET` on the same
/// path with the `project=<id>` query — it answers `{"project": …,
/// "preset": …}`, the stored preset name, or `preset: null` when the project
/// has no default (the invitation state — GLOSSARY: Image default /
/// Invitation: a fact the UI renders, never an error). The default is what
/// a spawn that names no image falls back to (the fallback itself rides
/// with the spawn ticket, #856); the wizard and the agent tooling read it
/// through these two — the same API in every mode, the One boundary.
const String orbImageDefaultsPath = '/api/orb/image-defaults';

/// The stack detection (spec #846, issue #867): `GET /api/orb/stacks` with
/// the `project=<id>` query answers 200 with `{"project": …, "stacks": […]}`
/// — the stacks the project's checkout declares, read fresh from the host
/// **working tree** at every open (no caching): the root-level manifests
/// mapped to catalogue picks (pubspec→flutter, package.json→node,
/// composer→php, go.mod→go, Cargo.toml→rust, src-tauri→rust,
/// requirements/pyproject→python) and the `.env` services the entrypoint's
/// exact detection set declares with a local host (the local-host rule — a
/// non-local host is never proposed). Every detection answers **pre-selected**
/// (the human prunes in the wizard); the scan is **root only** (the monorepo
/// gap is accepted — stacks can be added manually). The project resolves to
/// its canonical checkout through the sessions contract (the same rule the
/// orb create reads): an unknown project is the family's 404, a missing
/// `project` query a 400 `invalid_body`, no sessions backend a 503
/// `opencode_unavailable`.
const String orbStacksPath = '/api/orb/stacks';

/// The orbs (issue #93): `GET` composes the orb list from the `ocb.*`
/// labels (spec §2.2); `POST` creates one — the body is
/// `{"project": "<project id>", "name": "<orb name>"}` (spec §2.3).
const String orbsPath = '/api/orbs';

/// The spawn surface's dispatch (issue #99, spec §8.2): `POST` with the
/// body `{"task": …, "model"?: …, "session"?: …,
/// "directory"?: …, "image"?: …}` — the wake-or-create + task dispatch
/// behind the global `orb_spawn` tool. `image` (issue #853, spec #846) is
/// the image preset's name the new orb is created on — the preset's image
/// is ensured lazily before the create; absent falls back to the project's
/// image default (issue #856), and a project without one is refused 400
/// `image_required` carrying the available preset list (issue #880,
/// contract A — there is no implicit fallback image).
const String orbSpawnPath = '/api/orb/spawn';

/// The spawn surface's recent tasks (issue #143): `POST` with the body
/// `{"directory"?: "…", "project"?: "<project id>", "limit"?: <n>}` — the
/// project's tasks, newest first, behind the timeout-aware `orb_spawn`
/// tool.
const String orbTasksPath = '/api/orb/tasks';

/// The fleet-health read (issue #496): `POST` with the body `{"project"?: "prj_1", "session"?: "seq_…", "directory"?: "…", "limit"?: <n>}` — the
/// caller's in-flight orb tasks (not yet settled) with their orb's
/// **current** container state (`running` / `dead` / `stopped` /
/// `unknown`), so the coordinator can see which of its dispatched orbs are
/// alive and which went silent — and a task whose orb died before settling
/// is surfaced as the distinct `died` state (with its last known state) in
/// the same read, instead of sitting `running` for the life of the bridge.
/// The project filters the rows to the caller's project (resolved from the
/// `project`/`session`/`directory` pair, as the recent-tasks read does);
/// omitted is the human's read, unfiltered.
const String orbFleetPath = '/api/orb/fleet';

/// The spawn surface's per-orb model-availability probe (ticket #495):
/// `POST` with the body carrying the `orb` reference (a name or id), the
/// `model` reference (its id + provider id, optional variant), and the
/// caller's `session` / `directory` — whether the named orb's own opencode
/// service can run the model, read from the orb's registry (never the
/// host's) through its live-upstream descriptor. The orchestrator's recovery
/// path: before re-dispatching a task whose settle came back
/// `model_unavailable` (or to check a model an orb is expected to serve),
/// ask whether the orb will actually run it.
const String orbModelAvailabilityPath = '/api/orb/model-availability';

/// The spawn surface's agent-facing orb controls (issue #100, spec §8.4):
/// `POST` with the body `{"orb": "<name>", "session"?: "…", "directory"?: "…", "force"?: true}`
/// — the stop / delete / export of the orbs inside the calling agent's
/// spawn tree, behind the global `orb_stop`/`orb_delete`/`orb_export`
/// tools.
const String orbStopPath = '/api/orb/stop';
const String orbDeletePath = '/api/orb/delete';
const String orbExportPath = '/api/orb/export';

/// The spawn surface's pending-question answer (issue #613, Part 2 of
/// #587 — the notification, Part 1, shipped in #597): `POST` with the body
/// `{"orb_session": "ses_…", "form_id": "frm_…", "answers": [[…]],
/// "session"?: "…"}` — answers a pending question form on an orb session
/// through the composite routing (the orb's own service, not the host's),
/// behind the global `orb_answer_question` tool. Spawn-tree-scoped like the
/// agent-facing controls (issue #100, spec §8.4): a call carrying a
/// `session` (the tool always sends its own) may only answer a question on
/// an orb of that session's spawn tree; a call without one is the human's,
/// unrestricted.
const String orbAnswerQuestionPath = '/api/orb/answer-question';

/// The spawn surface's host → orb message (issue #672): `POST` with the body
/// `{"orb_session": "ses_…", "text": "…", "session"?: "…"}` — sends a prompt
/// to an existing orb session through the composite session service's
/// `prompt` (the same path `orb_spawn`'s task delivery uses: a mid-turn
/// steer when the orb is running, a new turn when idle), behind the global
/// `orb_message` tool. Spawn-tree-scoped like the answer-question endpoint
/// (issue #100, spec §8.4): a call carrying a `session` (the tool always
/// sends its own) may only message an orb of that session's spawn tree; a
/// call without one is the human's, unrestricted.
const String orbMessagePath = '/api/orb/message';

/// The spawn surface's orb → host notify (issue #672, the extension's
/// symmetrical direction): `POST` with the body `{"message": "…",
/// "session": "ses_…"}` — an orb's agent flags something to the host
/// **before its run ends**, behind the global `orb_notify` tool. Here
/// `session` is the **notifying orb's own session** (the tool's context id):
/// the route rides the orb's task identity — the task service resolves the
/// **calling session** (the one that dispatched the task via `orb_spawn`)
/// from the running task whose session is the notifying one, and injects
/// the message into it (the `handleQuestionAsked` mechanism). Best-effort:
/// a failing injection never breaks the orb's run.
const String orbNotifyPath = '/api/orb/notify';

/// The spawn surface's orb-session discovery read (issue #726): `POST` with
/// the body `{"session"?: "ses_…"}` answers `{"orbs": {…}, "sessions": [row…]}`
/// — the sessions of the caller's orbs (an agent's own spawn tree, the same
/// `canControl` scope as the answer/message controls; the human sees every
/// orb's sessions), each row carrying the session id, the orb it lives on,
/// and its active/waiting facts. Behind the global `orb_sessions` tool: the
/// discovery surface that lets the orchestrator name a session for
/// `orb_message` / `orb_answer_question` (issue #726 — the ids the
/// notification carries, and the listing that finds them).
const String orbSessionsPath = '/api/orb/sessions';

/// The orb domain's route table (v1.0.0, ticket #462): the image rebuild
/// retargeted to every preset (issues #92, #879), the orphaned orb images'
/// read and confirmed cleanup (issue #934), the catalogue read, the
/// image presets (create/list/edit/delete, issues #850/#864) with the
/// eager builds they kick and the builds' status read (issue #935), the
/// per-project image defaults (set/get, issue #855),
/// the stack detection (issue #867), the orb create and list, the spawn
/// surface (dispatch,
/// recent tasks, the fleet-health read, the model-availability probe), the
/// agent-facing orb controls (stop, delete, export), the protected deletion,
/// and the orb lifecycle actions, in dispatch order.
/// Built over the domain's live components — the image [OrbImageBuilder]
/// (`null` when this machine has no docker CLI, in which case the rebuild
/// endpoint reports `docker_unavailable`), the [SessionsRepositoryContract] (the
/// create's project resolution; `null` when this machine has no shared
/// opencode service), the [OrbService] (create/list/delete/actions), the
/// preset descriptor store [OrbPresetStore] (the preset endpoints — pure
/// filesystem, always wired: the default is the app-owned config dir's
/// preset tier), the image-default store [OrbImageDefaultStore] (the
/// image-default endpoints — pure filesystem, always wired: the default is
/// the app-owned state file), and the task service (the spawn surface) read per request
/// through [tasks] (the task-service re-arm, issue #211: a running bridge
/// re-arms the service the moment the backend resolves, so the live value is
/// read per request — not snapshotted at build time) — so a wiring change is
/// visible to a running bridge without re-building the table.
RouteTable orbRouteTable(
  OrbImageBuilder? orb,
  SessionsRepositoryContract? sessions,
  OrbService? orbs,
  OrbTaskService? Function() tasks,
  OrbPresetStore presets,
  OrbImageDefaultStore imageDefaults,
) => RouteTable([
  // The orb image rebuild (issues #92, #879 — retargeted to every
  // preset), before the session matchers (a bare list path would
  // otherwise read as a session id to them).
  RouteEntry.fixed(
    'POST',
    orbImageRebuildPath,
    (request) => _handleOrbImageRebuild(request, orb, presets),
  ),
  // The orphan-image read and the confirmed cleanup (issue #934): the
  // cleanup action beside the rebuild control — the read answers the
  // orphan set the confirmation dialog lists, the delete removes exactly
  // the confirmed tags, re-validated against the current orphan set. Both
  // ride the image builder and the preset tier (keep-case (b)), before the
  // session matchers like the other bare paths.
  RouteEntry.fixed(
    'GET',
    orbImageOrphansPath,
    (request) => _handleOrbImageOrphans(request, orb, presets),
  ),
  RouteEntry.fixed(
    'POST',
    orbImageCleanupPath,
    (request) => _handleOrbImageCleanup(request, orb, presets),
  ),
  // The catalogue read (spec #846, issue #847): the app's Catalogue — what
  // an image preset can pick, at which version — a bare fixed path, before
  // the session matchers like the other bare paths (the session detail
  // matcher would otherwise read the path's tail as a session id).
  RouteEntry.fixed(
    'GET',
    orbCataloguePath,
    (request) => _handleOrbCatalogue(request),
  ),
  // The image presets (spec #846, issues #850/#864): `POST` creates a
  // descriptor, `GET` lists the stored ones (each carrying its usedBy),
  // `PUT` replaces one in full (no rename), `DELETE` removes one — bare
  // fixed paths, before the session matchers like the other bare paths.
  // The store is pure filesystem (no docker, no service): the endpoints are
  // always wired. The #863 agent tool's calls carry the caller session (the
  // body's `session`, the list's `?session=` query) — the #819 guard refuses
  // an orb-hosted caller through it (the host-only management boundary).
  RouteEntry.fixed(
    'POST',
    orbPresetsPath,
    (request) => _handleOrbPresetCreate(request, presets, tasks(), orb),
  ),
  RouteEntry.fixed(
    'GET',
    orbPresetsPath,
    (request) => _handleOrbPresetList(request, presets, imageDefaults, tasks()),
  ),
  RouteEntry.fixed(
    'PUT',
    orbPresetsPath,
    (request) => _handleOrbPresetEdit(request, presets, tasks(), orb),
  ),
  RouteEntry.fixed(
    'DELETE',
    orbPresetsPath,
    (request) =>
        _handleOrbPresetDelete(request, presets, imageDefaults, tasks()),
  ),
  // The preset builds' status (issue #935): the eager builds the
  // create/edit kick (fire-and-forget) and every other build the builder
  // tracks, per preset — a bare fixed path, before the session matchers
  // like the other bare paths. The UI's event-driven read (its poll runs
  // only while a build is in flight).
  RouteEntry.fixed(
    'GET',
    orbPresetBuildsPath,
    (request) => _handleOrbPresetBuilds(request, orb),
  ),
  // The per-project image defaults (spec #846, issue #855): `POST` sets one
  // project's default — a reference the preset tier resolves before it is
  // stored — `GET ?project=…` reads it back — bare fixed paths, before the
  // session matchers like the other bare paths. Both stores are pure
  // filesystem (no docker, no service): the endpoints are always wired.
  RouteEntry.fixed(
    'POST',
    orbImageDefaultsPath,
    (request) => _handleOrbImageDefaultSet(request, presets, imageDefaults),
  ),
  RouteEntry.fixed(
    'GET',
    orbImageDefaultsPath,
    (request) => _handleOrbImageDefaultGet(request, imageDefaults),
  ),
  // The stack detection (spec #846, issue #867): `GET ?project=…` answers the
  // stacks the project's checkout declares — the working tree read fresh at
  // every open — before the session matchers like the other bare paths (the
  // session detail matcher would otherwise read the path's tail as a session
  // id). The detection is pure filesystem (no docker, no service): the
  // endpoint is always wired; the project→checkout resolution rides the
  // sessions contract (its unavailability is the family's 503).
  RouteEntry.fixed(
    'GET',
    orbStacksPath,
    (request) => _handleOrbStacks(request, sessions),
  ),
  // The orbs (issue #93): `POST` creates, `GET` composes the list.
  RouteEntry.fixed(
    'POST',
    orbsPath,
    (request) => _handleOrbCreate(request, sessions, orbs),
  ),
  // The spawn surface (issue #99, spec §8.2/§8.3), before the session
  // matchers like the other bare paths. The live task service is read per
  // request (the task-service re-arm, issue #211).
  RouteEntry.fixed(
    'POST',
    orbSpawnPath,
    (request) => _handleOrbSpawn(request, tasks()),
  ),
  RouteEntry.fixed(
    'POST',
    orbTasksPath,
    (request) => _handleOrbTasks(request, tasks()),
  ),
  // The fleet-health read (issue #496): the caller's in-flight orb tasks with
  // their current container state, before the session matchers like the other
  // bare paths (the live task service is read per request, as the tasks read).
  RouteEntry.fixed(
    'POST',
    orbFleetPath,
    (request) => _handleOrbFleet(request, tasks()),
  ),
  // The spawn surface's per-orb model-availability probe (ticket #495):
  // the orchestrator's recovery path before re-dispatching a task whose
  // settle came back `model_unavailable`.
  RouteEntry.fixed(
    'POST',
    orbModelAvailabilityPath,
    (request) => _handleOrbModelAvailability(request, tasks()),
  ),
  // The spawn surface's agent-facing orb controls (issue #100, spec §8.4):
  // the same lifecycle operations as the human's `/api/orbs/…` routes,
  // scoped to the caller's spawn tree.
  RouteEntry.fixed(
    'POST',
    orbStopPath,
    (request) => _handleOrbControl(request, tasks(), orbs, 'stop'),
  ),
  RouteEntry.fixed(
    'POST',
    orbDeletePath,
    (request) => _handleOrbControl(request, tasks(), orbs, 'delete'),
  ),
  RouteEntry.fixed(
    'POST',
    orbExportPath,
    (request) => _handleOrbControl(request, tasks(), orbs, 'export'),
  ),
  // The spawn surface's pending-question answer (issue #613, Part 2 of
  // #587): answers a pending question form on an orb session through the
  // composite routing, spawn-tree-scoped like the agent-facing controls
  // (issue #100, spec §8.4). Routed to the orb domain because the orb is
  // resolved from the session through the domain's session-ownership
  // resolver (ticket #733) and the call is scoped to the caller's spawn
  // tree (the task service owns that); the answer itself goes through the
  // sessions composite service's answerQuestion.
  RouteEntry.fixed(
    'POST',
    orbAnswerQuestionPath,
    (request) => _handleOrbAnswerQuestion(request, sessions, tasks()),
  ),
  // The spawn surface's host → orb message (issue #672): a prompt to an
  // existing orb session through the composite routing, spawn-tree-scoped
  // like the answer-question endpoint (issue #100, spec §8.4).
  RouteEntry.fixed(
    'POST',
    orbMessagePath,
    (request) => _handleOrbMessage(request, sessions, tasks()),
  ),
  // The spawn surface's orb → host notify (issue #672, the extension's
  // symmetrical direction): the orb's agent flags something to the host
  // mid-task; the route delegates to the task service's injection (the
  // handleQuestionAsked mechanism — the caller resolved from the running
  // task whose session is the notifying orb's).
  RouteEntry.fixed(
    'POST',
    orbNotifyPath,
    (request) => _handleOrbNotify(request, tasks()),
  ),
  // The spawn surface's orb-session discovery read (issue #726): the
  // sessions of the caller's orbs, so orb_message / orb_answer_question can
  // target one by name.
  RouteEntry.fixed(
    'POST',
    orbSessionsPath,
    (request) => _handleOrbSessions(request, tasks()),
  ),
  RouteEntry.fixed('GET', orbsPath, (request) => _handleOrbList(request, orbs)),
  // The per-orb session list (issue #722): the orb's sessions with their
  // id, state, turn count, and token usage — the orb tab's detail view and
  // the agent tooling's one read. `GET` only (the `sessions` action word
  // below is the POST-only session create), before the protected deletion
  // and the lifecycle actions so a `/api/orbs/<id>/sessions` path is never
  // read as an orb id or an action.
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _orbSessionsIn(uri.path),
    handler: (request, params) =>
        _handleOrbSessionsForOrb(request, params as String, sessions, tasks()),
  ),
  // The protected deletion (`DELETE /api/orbs/{id}`, issue #98).
  RouteEntry(
    methods: {'DELETE'},
    match: (uri) => _orbIdIn(uri.path),
    handler: (request, params) =>
        _handleOrbDelete(request, params as String, orbs),
  ),
  // The orb lifecycle actions (`/api/orbs/{id}/{action}`, issues #97, #98,
  // #102), before the session matchers (a bare path would otherwise read
  // as a session id to them).
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _orbActionIn(uri.path),
    handler: (request, params) {
      final (id, action) = params! as (String, String);
      return _handleOrbAction(request, id, action, orbs);
    },
  ),
]);

/// The request's JSON object body, or `null` when it is absent or not a
/// JSON object (a body-less command is fine on the body-less endpoints).
Future<Map<String, Object?>?> _jsonBody(HttpRequest request) async {
  try {
    final raw = await utf8.decodeStream(request);
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    return decoded is Map<String, Object?> ? decoded : null;
  } catch (_) {
    return null; // A non-JSON body is not a body.
  }
}

/// A string field of a command body, or `null` when absent or not a string.
String? _stringField(Map<String, Object?>? body, String key) {
  final value = body?[key];
  return value is String ? value : null;
}

/// A string-list field of a body (issue #850): `null` when malformed (not a
/// list, or a non-string entry — a malformed body), an empty list when
/// absent (the field is optional — an absent field carries no picks).
List<String>? _stringListField(Map<String, Object?>? body, String key) {
  final value = body?[key];
  if (value == null) return const [];
  if (value is! List) return null;
  final items = <String>[];
  for (final entry in value) {
    if (entry is! String) return null;
    items.add(entry);
  }
  return items;
}

/// The `model` field of a set-model body as the service's `Model.Ref`, or
/// `null` when the body carries none.
ModelRef? _modelRef(Map<String, Object?>? body) {
  final model = body?['model'];
  return model is Map<String, Object?> ? ModelRef.fromJson(model) : null;
}

Future<void> _invalidBody(HttpResponse response) async {
  response.statusCode = HttpStatus.badRequest;
  response.write(jsonEncode({'error': 'invalid_body'}));
  await response.close();
}

Future<void> _notFound(HttpResponse response) async {
  response.statusCode = HttpStatus.notFound;
  response.write(jsonEncode({'error': 'not_found'}));
  await response.close();
}

void _unavailable(HttpResponse response) {
  response.statusCode = HttpStatus.serviceUnavailable;
  response.write(jsonEncode({'error': 'opencode_unavailable'}));
  response.close();
}

/// No docker CLI on this host (issue #21).
void _dockerUnavailable(HttpResponse response) {
  response.statusCode = HttpStatus.serviceUnavailable;
  response.write(jsonEncode({'error': 'docker_unavailable'}));
  response.close();
}

/// The orb error family's one mapping (ticket #736, spec #732 candidate 4):
/// the status + body each family member answers, the hand-written catch
/// ladders the orb routes carried collapsed onto this one adapter. The
/// handler's body runs inside [handler]; a family member that propagates out
/// of it is mapped here — the status + body written, the response closed.
/// The success path is the handler's own: it writes and closes its response
/// and returns, and the adapter returns with it. Any error not mapped above
/// is a catch-all 500 `internal_error` (the exception type only, no task
/// claim): an unmapped failure must never fall through to a default 200
/// with an empty body, which would look like a successful dispatch.
Future<void> _withOrbErrorMapping(
  HttpResponse response,
  Future<void> Function() handler,
) async {
  try {
    await handler();
    return;
  } on OrbPermissionError catch (e) {
    _writeOrbError(response, HttpStatus.forbidden, {
      'error': 'permission_denied',
      'orb': e.orb,
    });
  } on OrbHostOnlyError catch (e) {
    // Issue #819: the caller lives on an orb — the management surface is
    // host-only. 403 with the task-steering refusal in `details`: the tool
    // renders it, and a stale plugin's generic fallback appends it too (the
    // refusal holds regardless of the plugin version on the caller's side).
    _writeOrbError(response, HttpStatus.forbidden, {
      'error': 'orb_host_only',
      'tool': e.tool,
      'details': e.message,
    });
  } on OrbNotFoundError {
    _writeOrbError(response, HttpStatus.notFound, {'error': 'not_found'});
  } on OrbOrphanNotFoundError {
    _writeOrbError(response, HttpStatus.notFound, {'error': 'not_found'});
  } on OrbDeletionRefusedError catch (e) {
    _writeOrbError(response, HttpStatus.conflict, {
      'error': 'deletion_refused',
      'id': e.id,
      'reasons': e.guard.reasons,
      'dirty': e.guard.dirty,
      'unpushedCount': e.guard.unpushedCount,
    });
  } on OrbSpawnProjectError {
    // The caller context resolves to no known project (the task module's
    // project-unknown refusal; resolveOrb already swallows it for a global
    // lookup, a leak here is an unresolvable caller context).
    _writeOrbError(response, HttpStatus.badRequest, {
      'error': 'project_unknown',
    });
  } on OrbAmbiguousError catch (e) {
    // The targeting argument is issue #100's; the tool reports the list.
    _writeOrbError(response, HttpStatus.conflict, {
      'error': 'orb_ambiguous',
      'orbs': e.names,
    });
  } on OrbNameTakenError catch (e) {
    _writeOrbError(response, HttpStatus.conflict, {
      'error': 'name_taken',
      'name': e.name,
    });
  } on OrbPresetNameTakenError catch (e) {
    // Issue #850: the preset name is the globally-unique reference key — a
    // create against a taken descriptor is a conflict, never an overwrite.
    _writeOrbError(response, HttpStatus.conflict, {
      'error': 'preset_name_taken',
      'name': e.name,
    });
  } on OrbPresetNotFoundError catch (e) {
    // Issue #850: the edit/delete surface's named 404 (the family joins the
    // endpoints that resolve a preset by name).
    _writeOrbError(response, HttpStatus.notFound, {
      'error': 'preset_not_found',
      'name': e.name,
    });
  } on OrbPresetInvalidError catch (e) {
    // Issue #850: an invalid descriptor (the name is not a valid slug, a
    // pick sits in the wrong catalogue-kind field) — 400 with the reason,
    // the refusal family's code+details shape.
    _writeOrbError(response, HttpStatus.badRequest, {
      'error': 'invalid_preset',
      'details': e.message,
    });
  } on OrbToolchainUnknownError catch (e) {
    // Issue #850: a pick the catalogue does not carry — 400 naming the
    // pick, so the caller can fix the composition deterministically.
    _writeOrbError(response, HttpStatus.badRequest, {
      'error': 'toolchain_unknown',
      'pick': e.pick,
      'details': e.message,
    });
  } on OrbPresetRecipeMissingError catch (e) {
    // Spec #846 §5.1 / issue #851, narrowed by #910 / ADR-0017: a pick the
    // app carries no install recipe for is the family's named refusal — 400
    // naming the pick and the reason (the recipe lands with the entry's
    // recipe ticket; the base carries mechanism only), never a silently
    // dropped pick and never the generic 500. The generator's refusal trio
    // beside `invalid_preset` / `toolchain_unknown` — the code is the
    // family-consistent `preset_recipe_missing` (no code is promised for
    // this edge in the spec, the glossary, or the ticket). The
    // create/bind and image-default surfaces raise it too (issue #907) —
    // one rule, one code.
    _writeOrbError(response, HttpStatus.badRequest, {
      'error': 'preset_recipe_missing',
      'pick': e.pick,
      'details': e.message,
    });
  } on OrbImageRequiredError catch (e) {
    // Issue #880 (contract A): the spawn names no image and the project
    // carries no image default — the all-in-one fallback is retired. The
    // refusal carries the preset tier's available names so the caller
    // answers it; an empty tier names the create path instead of the list.
    _writeOrbError(response, HttpStatus.badRequest, {
      'error': 'image_required',
      'details': e.presets.isEmpty
          ? 'the spawn names no image and the project carries no image '
                'default, and the preset tier holds none — create a '
                "preset first (the app's Orbs tab wizard, or the "
                'orb_presets tool), then name one via the spawn\'s '
                '"image" parameter or bind one as the project\'s image '
                'default; there is no implicit fallback image.'
          : 'the spawn names no image and the project carries no image '
                "default — name one via the spawn's \"image\" parameter, "
                "or bind one as the project's image default (the app's "
                'Orbs tab wizard); there is no implicit fallback image.',
      'presets': e.presets,
    });
  } on OrbRefusalError catch (e) {
    _writeOrbError(response, HttpStatus.badRequest, {
      'error': e.code,
      'details': e.message,
    });
  } on OrbBootError catch (e) {
    _writeOrbError(response, HttpStatus.badGateway, {
      'error': 'orb_boot_failed',
      'details': e.detail,
      'logTail': e.logTail,
    });
  } on OrbSessionMoveError catch (e) {
    _writeOrbError(response, HttpStatus.badGateway, {
      'error': 'session_move_failed',
      'session': e.session,
      'details': e.detail,
    });
  } on OrbSessionsUnavailableError {
    _writeOrbError(response, HttpStatus.serviceUnavailable, {
      'error': 'opencode_unavailable',
    });
  } on DockerUnavailableError {
    _writeOrbError(response, HttpStatus.badGateway, {
      'error': 'docker_unreachable',
    });
  } on OrbImageBuildError catch (e) {
    // Issue #854: the refusal names the cause — the failed build's tag and
    // exit code, the streamed build log as the full reason, and the retry
    // (the failure is never cached: the next spawn rebuilds). Distinct from
    // the boot family's `orb_boot_failed`: a build failure strikes at spawn
    // (the image build), a boot failure at boot (the entrypoint).
    _writeOrbError(response, HttpStatus.badGateway, {
      'error': 'docker_build_failed',
      'details':
          'the image build for ${e.tag} failed (docker build exited '
          '${e.exitCode}) — the streamed build log carries the reason; the '
          'next spawn retries the build',
    });
  } on OrbImageDeleteRefusedError catch (e) {
    // Issue #934: the daemon refused the removal (the image is in use by a
    // container, running or stopped, or has dependent child images) — the
    // real error surfaces, never swallowed: 409 naming the refused tag and
    // the CLI's reason, so the cleanup's snackbar can carry it.
    _writeOrbError(response, HttpStatus.conflict, {
      'error': 'image_delete_refused',
      'tag': e.tag,
      'details': e.detail,
    });
  } on OpencodeServiceError catch (e) {
    // The service's status code decides the mapping: a 404 from the service
    // is a 404; anything else is a 502 — the rule the service-error routes
    // carried as their own `_serviceError` helper before the collapse.
    if (e.statusCode == HttpStatus.notFound) {
      _writeOrbError(response, HttpStatus.notFound, {'error': 'not_found'});
    } else {
      _writeOrbError(response, HttpStatus.badGateway, {
        'error': 'opencode_unreachable',
      });
    }
  } catch (e) {
    // Catch-all (issue #798): an unmapped failure must never fall through to
    // a default 200 with an empty body — that would look like a successful
    // dispatch. The exception type only, no task claim.
    _writeOrbError(response, HttpStatus.internalServerError, {
      'error': 'internal_error',
      'type': e.runtimeType.toString(),
    });
  }
  await response.close();
}

/// Writes one orb error family member's mapped status + body (the adapter's
/// single write; the adapter closes the response after it).
void _writeOrbError(
  HttpResponse response,
  int status,
  Map<String, Object?> body,
) {
  response.statusCode = status;
  response.write(jsonEncode(body));
}

/// The explicit image rebuild (spec §5.3, §9.5; issues #92, #879): the
/// sweep rebuilds **every preset's expected image** — the preset tier is
/// iterated (by name) and each `orb:<slug>-<hash>` rebuilds from its
/// generated context, the mechanism base built once at the ensure chain's
/// head (issue #849), never per preset — so a catalogue bump reaches all
/// projects on demand. The build logs stream as events. No docker CLI on
/// the host is a 503 `docker_unavailable`; a daemon failure or a failed
/// build is a 502 (`docker_unreachable` / `docker_build_failed` naming the
/// failed build — the first failed build stops the sweep); success is a 200
/// with `{"tags": […]}` — every rebuilt image's tag. An empty preset tier
/// answers the empty list: the sweep is over the preset tier, nothing else.
Future<void> _handleOrbImageRebuild(
  HttpRequest request,
  OrbImageBuilder? orb,
  OrbPresetStore presets,
) async {
  final response = request.response;
  if (orb == null) {
    _dockerUnavailable(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // The sweep (issue #879): the stored presets by name, each one's
    // expected image rebuilt from its generated context. The first failed
    // build stops the sweep and surfaces the named error through the
    // family adapter (issue #854's `docker_build_failed`).
    final descriptors = await presets.list();
    final tags = <String>[];
    for (final descriptor in descriptors) {
      tags.add(await orb.rebuildPresetImage(descriptor));
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'tags': tags}));
    await response.close();
  });
}

/// The orphan-image read (issue #934): `GET /api/orb/image/orphans` answers
/// 200 with `{"orphans": [{"tag": …, "sizeBytes": …}]}` — the orphan set
/// by the settled rule (neither the current expected base tag, nor the
/// expected tag of a stored preset, nor referenced by a stored orb record,
/// running or stopped), each row carrying its size on disk. This is the
/// confirmation dialog's list: the destructive cleanup reads before it
/// deletes, and the human confirms what the read answers. No docker CLI on
/// the host is 503 `docker_unavailable`; a daemon failure is 502
/// `docker_unreachable` (the family adapter).
Future<void> _handleOrbImageOrphans(
  HttpRequest request,
  OrbImageBuilder? orb,
  OrbPresetStore presets,
) async {
  final response = request.response;
  if (orb == null) {
    _dockerUnavailable(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // The keep rule needs the preset tier: every stored preset's expected
    // tag is a keep-case (the tier is read here, exactly as the rebuild's
    // sweep reads it).
    final descriptors = await presets.list();
    final orphans = await orb.orphanImages(descriptors: descriptors);
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'orphans': [for (final orphan in orphans) orphan.toJson()],
      }),
    );
    await response.close();
  });
}

/// The orphan-image cleanup (issue #934): `POST /api/orb/image/cleanup`
/// with the body `{"tags": […]}` — the tags the confirmation dialog
/// confirmed — deletes exactly them and answers 200 with `{"deleted": […]}`,
/// the tags actually removed. The keep rule is absolute at delete time: the
/// orphan set is recomputed and each confirmed tag re-validated against it
/// — a tag that stopped being orphaned (kept by the rule, or gone) is
/// skipped, never deleted, so a confirm cannot race the rule into a
/// deletion. The first daemon refusal stops the sweep and surfaces the
/// named error through the family adapter (409 `image_delete_refused`
/// carrying the refused tag and the CLI's real reason — docker refusing
/// because an image is in use is never swallowed). A malformed body (no
/// `tags` list) is 400 `invalid_body`; no docker CLI is 503
/// `docker_unavailable`; a daemon failure is 502 `docker_unreachable`.
Future<void> _handleOrbImageCleanup(
  HttpRequest request,
  OrbImageBuilder? orb,
  OrbPresetStore presets,
) async {
  final response = request.response;
  if (orb == null) {
    _dockerUnavailable(response);
    return;
  }
  final body = await _jsonBody(request);
  final tags = _stringListField(body, 'tags');
  if (tags == null) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // The re-validation: the CURRENT orphan set — a confirmed tag that is
    // no longer orphaned (or no longer exists) is skipped, never deleted.
    final descriptors = await presets.list();
    final orphans = await orb.orphanImages(descriptors: descriptors);
    final orphanTags = {for (final orphan in orphans) orphan.tag};
    final deleted = <String>[];
    for (final tag in tags) {
      if (!orphanTags.contains(tag)) continue;
      // The first refusal stops the sweep and surfaces through the family
      // adapter (issue #934: the real error, never swallowed) — the same
      // stop-on-first-failure posture the rebuild's sweep carries.
      await orb.removeImage(tag);
      deleted.add(tag);
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'deleted': deleted}));
    await response.close();
  });
}

/// The catalogue read (spec #846, issue #847): `GET /api/orb/catalogue`
/// answers 200 with `{"entries": [...]}` — every catalogue entry with its
/// name, its kind (`toolchain` or `service`), its resolved pinned version,
/// and the additive `satisfiable` field (issue #907, narrowed to
/// recipe-only by #910: whether the app ships an install recipe for the
/// entry, [OrbCatalogue.isSatisfiable]) — resolved from the Catalogue's own
/// Dart pins ([OrbCatalogue], ADR-0017's single source: the base Dockerfile
/// carries no catalogue-entry ARGs). A pure read of the app's shipped pins:
/// no docker, no build, no mutation — the surface an image preset picks
/// from. The error shape is the orb family's.
Future<void> _handleOrbCatalogue(HttpRequest request) async {
  final response = request.response;
  await _withOrbErrorMapping(response, () async {
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'entries': OrbCatalogue.resolved()}));
    await response.close();
  });
}

/// The preset create (spec #846, issue #850): `POST /api/orb/presets` with
/// the body `{"name": "my-preset", "toolchains"?: […], "services"?: […],
/// "packages"?: […], "sources"?: […], "session"?: "…"}` — the pick fields
/// optional (an absent field is an empty list). The store validates the
/// whole descriptor: the name (globally-unique, path-safe lowercase slug,
/// ≤64 chars, the `base` prefix reserved for the base tag) and the picks
/// against the Catalogue ([OrbCatalogue]), then writes the descriptor
/// atomically under the app-owned config dir's preset tier
/// ([OrbPresetStore]).
///
/// Success is a 201 with the stored row — the same JSON the descriptor file
/// holds. The named errors: 400 `invalid_body` (a malformed body — no
/// `name`, a non-string pick field, a non-string list entry), 400
/// `invalid_preset` (an invalid descriptor — the name is not a valid slug,
/// a catalogue entry in the wrong field), 400 `toolchain_unknown` (a pick
/// the catalogue does not carry), 400 `preset_recipe_missing` (a pick the
/// app carries no install recipe for — issue #907, narrowed by #910, the
/// same refusal the generator answers), 409 `preset_name_taken` (the name is
/// taken — the name is the globally-unique reference key).
///
/// Issue #863's host-only management boundary: the `orb_presets` agent tool
/// carries the caller's session in `session` — an orb-hosted caller is
/// refused 403 `orb_host_only` before the tier is written (the #819 guard,
/// the authoritative layer behind the plugin's in-orb registration policy).
/// The UI's create carries no session: the human is unrestricted (the
/// guard's null/empty rule). The guard rides the task service — the
/// caller-session resolver it needs; without one wired (the bridge's start
/// window, issue #211) the endpoint stays the always-built pure-filesystem
/// surface.
///
/// Issue #935's eager build: once the descriptor is stored, the handler
/// kicks the preset's image build **in the background**
/// ([OrbImageBuilder.kickPresetBuild] — fire-and-forget, like the orb
/// tasks: the build takes minutes, flutter clones its SDK, it must not
/// block the answer) and answers immediately. A failed build keeps the
/// preset — the descriptor is valid, the lazy path is the safety net (the
/// next spawn re-tries [OrbImageBuilder.ensurePresetImage] and surfaces the
/// real error); no rollback. No docker CLI on the host (the builder `null`):
/// nothing kicks, the descriptor stands and the lazy path stays the only
/// build route.
Future<void> _handleOrbPresetCreate(
  HttpRequest request,
  OrbPresetStore presets,
  OrbTaskService? tasks,
  OrbImageBuilder? orb,
) async {
  final response = request.response;
  final body = await _jsonBody(request);
  final name = _stringField(body, 'name');
  final toolchains = _stringListField(body, 'toolchains');
  final services = _stringListField(body, 'services');
  final packages = _stringListField(body, 'packages');
  final sources = _stringListField(body, 'sources');
  if (name == null ||
      toolchains == null ||
      services == null ||
      packages == null ||
      sources == null) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // Issue #863: host-only — an orb-hosted caller is refused before the
    // tier is written (no descriptor lands).
    if (tasks != null) {
      await tasks.refuseOrbHostedCaller(
        _stringField(body, 'session'),
        tool: 'orb_presets',
      );
    }
    final row = await presets.create(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    // Issue #935: the eager background build — kicked fire-and-forget
    // (the handler never awaits it: the build takes minutes), tracked for
    // the status surface from the kick to the settle. A failed build keeps
    // the preset (the descriptor is valid; the lazy path re-tries at the
    // next spawn).
    if (orb != null) {
      orb.kickPresetBuild(row['name']! as String, row);
    }
    response.statusCode = HttpStatus.created;
    response.write(jsonEncode(row));
    await response.close();
  });
}

/// The preset list (spec #846, issues #850/#864): `GET /api/orb/presets`
/// answers 200 with `{"presets": […]}` — the stored preset descriptors
/// ([OrbPresetStore]'s rows), by name, each row carrying its `usedBy`
/// (issue #864: the projects whose image default names the preset —
/// composed here from the image-default store, the descriptor files staying
/// pure: usedBy is derived state, never stored). A pure read of the
/// app-owned config dir's preset tier:
/// no docker, no build, no mutation — the surface the UI's Image presets
/// section and the agent's `orb_presets` tool list from. The error shape is
/// the orb family's: an unreadable tier is a 500 `internal_error` through
/// the adapter, never a silently empty list.
///
/// Issue #863's host-only management boundary: the GET has no body, so the
/// `orb_presets` tool's list read carries the caller's session as a
/// `?session=` query — an orb-hosted caller is refused 403 `orb_host_only`
/// (the #819 guard; the UI's read carries none: the human is unrestricted).
/// The guard rides the task service — without one wired the endpoint stays
/// the always-built pure-filesystem surface.
Future<void> _handleOrbPresetList(
  HttpRequest request,
  OrbPresetStore presets,
  OrbImageDefaultStore imageDefaults,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  final callerSession = request.uri.queryParameters['session'];
  await _withOrbErrorMapping(response, () async {
    // Issue #863: host-only — an orb-hosted caller is refused before the
    // tier is read.
    if (tasks != null) {
      await tasks.refuseOrbHostedCaller(callerSession, tool: 'orb_presets');
    }
    final rows = await presets.list();
    // Issue #864: each row carries its references — the projects whose
    // image default names this preset (the delete surface's warning and
    // the list's usedBy render read it here).
    final answered = [
      for (final row in rows)
        {...row, 'usedBy': imageDefaults.usedBy('${row['name']}')},
    ];
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'presets': answered}));
    await response.close();
  });
}

/// The preset builds' status read (issue #935): `GET /api/orb/preset-builds`
/// answers 200 with `{"builds": […]}` — one row per preset whose image build
/// is in flight (`{"preset": …, "state": "building"}` — the eager kicks the
/// create/edit fired, the spawns' lazy ensures and the rebuild surface's
/// sweep included, every build the image builder tracks) and one row per
/// preset whose last eager build failed (`{"preset": …, "state": "failed",
/// "reason": …}` — the reason the UI's red badge carries on tap). A preset
/// with a build in flight answers `building` only — the loader supersedes
/// its stale failure while its build runs. Sorted by preset name (the
/// deterministic answer, the tier's order). A pure read of the image
/// builder's trackers: no docker, no filesystem, no mutation — the error
/// shape is the orb family's. The UI reads it once on load and polls it
/// **only while a build is in flight** (the event-driven read — never a
/// standing poll, the repo's anti-polling culture). No docker CLI on the
/// host answers the empty list: nothing can build, and the create/edit
/// surface still stores descriptors (the lazy path stays the build route).
Future<void> _handleOrbPresetBuilds(
  HttpRequest request,
  OrbImageBuilder? orb,
) async {
  final response = request.response;
  await _withOrbErrorMapping(response, () async {
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'builds': _presetBuildRows(orb)}));
    await response.close();
  });
}

/// The status rows (issue #935): the building rows and the failed rows —
/// each `{"preset": …, "state": …}`, the failed rows carrying their
/// `reason` — sorted by preset name. A building preset never also answers a
/// failed row (the loader supersedes its stale failure while its build
/// runs). No builder wired (no docker CLI on the host): no rows — nothing
/// can build.
List<Map<String, Object?>> _presetBuildRows(OrbImageBuilder? orb) {
  if (orb == null) return const [];
  final building = orb.presetsBuilding;
  final rows = <Map<String, Object?>>[
    for (final name in building) {'preset': name, 'state': 'building'},
  ];
  orb.presetBuildFailures.forEach((name, reason) {
    if (!building.contains(name)) {
      rows.add({'preset': name, 'state': 'failed', 'reason': reason});
    }
  });
  rows.sort((a, b) => '${a['preset']}'.compareTo('${b['preset']}'));
  return rows;
}

/// The preset edit (spec #846, issue #864): `PUT /api/orb/presets` with the
/// body `{"name": "my-preset", "toolchains"?: […], "services"?: […],
/// "packages"?: […], "sources"?: […], "session"?: "…"}` — a **full
/// replacement with no rename**: the name is the immutable reference key,
/// the descriptor is resolved by it ([OrbPresetStore.require]) and replaced
/// whole — an absent pick field becomes an empty list (no merge), and the
/// written row carries the key's name. The picks validate against the
/// Catalogue exactly as the create's do, bridge-side authoritative.
///
/// Success is a 200 with the replaced row — the same JSON the descriptor
/// file holds. The named errors: 400 `invalid_body` (a malformed body — no
/// `name`, a non-string pick field, a non-string list entry), 404
/// `preset_not_found` (the name is not a stored preset — edit never
/// creates, and a "rename" resolves under a name the tier does not carry),
/// 400 `invalid_preset` / 400 `toolchain_unknown` / 400
/// `preset_recipe_missing` (the same descriptor refusals the create answers;
/// the stored descriptor stays untouched by a refused edit).
///
/// Issue #863's host-only management boundary: the `orb_presets` tool
/// carries the caller's session in `session` — an orb-hosted caller is
/// refused 403 `orb_host_only` before the tier is written (the #819 guard).
/// The UI's edit carries no session: the human is unrestricted.
///
/// Issue #935's edit symmetry: the edit kicks the same eager background
/// build the create kicks ([OrbImageBuilder.kickPresetBuild] — the
/// descriptor move changes the expected tag, so the image follows without
/// waiting for a spawn), fire-and-forget and after the descriptor is
/// replaced. A failed build keeps the preset (the lazy path re-tries at the
/// next spawn); no docker CLI on the host kicks nothing.
Future<void> _handleOrbPresetEdit(
  HttpRequest request,
  OrbPresetStore presets,
  OrbTaskService? tasks,
  OrbImageBuilder? orb,
) async {
  final response = request.response;
  final body = await _jsonBody(request);
  final name = _stringField(body, 'name');
  final toolchains = _stringListField(body, 'toolchains');
  final services = _stringListField(body, 'services');
  final packages = _stringListField(body, 'packages');
  final sources = _stringListField(body, 'sources');
  if (name == null ||
      toolchains == null ||
      services == null ||
      packages == null ||
      sources == null) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // Issue #863: host-only — an orb-hosted caller is refused before the
    // tier is written (no descriptor is replaced).
    if (tasks != null) {
      await tasks.refuseOrbHostedCaller(
        _stringField(body, 'session'),
        tool: 'orb_presets',
      );
    }
    final row = await presets.edit(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    // Issue #935's edit symmetry: the same eager background build the
    // create kicks — the descriptor move changes the expected tag, so the
    // image follows the edit without waiting for a spawn. Fire-and-forget;
    // a failed build keeps the preset (the lazy path re-tries at the next
    // spawn).
    if (orb != null) {
      orb.kickPresetBuild(row['name']! as String, row);
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(row));
    await response.close();
  });
}

/// The preset delete (spec #846, issue #864): `DELETE /api/orb/presets`
/// with the body `{"name": "my-preset", "session"?: "…"}` — the descriptor
/// is resolved by name ([OrbPresetStore.require]) and removed. The delete
/// **succeeds while the preset is referenced**: the answer carries `usedBy`
/// — the projects whose image default names it (the warning the tool
/// renders; the project-side fallout is the invitation, and a spawn that
/// falls back to the deleted name refuses with `preset_not_found`). The
/// references stay stored (the image-default store keeps them; the
/// consumer-side fallout is the referencing tickets').
///
/// Success is a 200 with `{"name": …, "usedBy": […]}`. The named errors:
/// 400 `invalid_body` (a malformed body — no `name`), 404
/// `preset_not_found` (the name is not a stored preset).
///
/// Issue #863's host-only management boundary: the `orb_presets` tool
/// carries the caller's session in `session` — an orb-hosted caller is
/// refused 403 `orb_host_only` before the tier is touched (the #819
/// guard). The UI's delete carries no session: the human is unrestricted.
Future<void> _handleOrbPresetDelete(
  HttpRequest request,
  OrbPresetStore presets,
  OrbImageDefaultStore imageDefaults,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  final body = await _jsonBody(request);
  final name = _stringField(body, 'name');
  if (name == null) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // Issue #863: host-only — an orb-hosted caller is refused before the
    // tier is touched (no descriptor is deleted).
    if (tasks != null) {
      await tasks.refuseOrbHostedCaller(
        _stringField(body, 'session'),
        tool: 'orb_presets',
      );
    }
    // The references are read before the delete (the same fact after it —
    // the references stay stored — but the warning is the delete's answer,
    // read as it stands).
    final usedBy = imageDefaults.usedBy(name);
    await presets.delete(name);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'name': name, 'usedBy': usedBy}));
    await response.close();
  });
}

/// The image-default set (spec #846, issue #855): `POST
/// /api/orb/image-defaults` with the body
/// `{"project": "<project id>", "preset": "<preset name>"}` — the project's
/// image default is the preset-name reference a spawn that names no image
/// falls back to (the fallback rides with the spawn ticket, #856; this is
/// the surface that stores and answers it, GLOSSARY: Image default). The
/// reference must resolve to a **stored** preset
/// ([OrbPresetStore.require]): a name the preset tier does not carry —
/// unknown, malformed, the reserved `base` prefix — is the family's named
/// 404 `preset_not_found`, never a dangling reference stored silently. The
/// stored descriptor's picks run through the store's satisfiability rule
/// (issue #907, narrowed by #910) before the reference binds — a pick the
/// app carries no install recipe for is the family's named 400
/// `preset_recipe_missing`, never a reference to a preset that could never
/// build an image.
///
/// Success is a 200 with the stored fact — `{"project": …, "preset": …}`;
/// a set replaces the project's previous reference (one per project; there
/// is no clear-default action, spec #846). The named errors: 400
/// `invalid_body` (a malformed body — a missing, non-string, or empty
/// `project`/`preset`), 404 `preset_not_found` (the name is not a stored
/// preset), 400 `preset_recipe_missing` (the stored descriptor carries a
/// pick the app has no install recipe for, issue #907/#910). The project
/// itself is **not**
/// resolved here: the default is stored for the id as given (a reference of
/// an unknown project is inert — no spawn resolves it), keeping the
/// endpoints pure filesystem like the preset ones.
Future<void> _handleOrbImageDefaultSet(
  HttpRequest request,
  OrbPresetStore presets,
  OrbImageDefaultStore imageDefaults,
) async {
  final response = request.response;
  final body = await _jsonBody(request);
  final project = _stringField(body, 'project');
  final preset = _stringField(body, 'preset');
  if (project == null || project.isEmpty || preset == null || preset.isEmpty) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // The reference resolves against the preset tier before it is stored —
    // the named `preset_not_found` refusal, mapped by the family adapter.
    final descriptor = await presets.require(preset);
    // Issue #907: the reference cannot bind to a preset whose picks no
    // image could satisfy — the stored descriptor's picks run through the
    // store's satisfiability rule (the create/bind validation's), so the
    // set refuses with the family's named `preset_recipe_missing` rather
    // than storing a reference to an image that could never build.
    presets.validateDescriptor(descriptor);
    await imageDefaults.set(project, preset);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'project': project, 'preset': preset}));
    await response.close();
  });
}

/// The image-default get (spec #846, issue #855): `GET` on the path with
/// the `project=<id>` query answers 200 with `{"project": …,
/// "preset": …}` — the stored preset name, or `null` when the project has
/// no default: the absence is the invitation state (GLOSSARY: Image default
/// / Invitation — a project without a default shows the invitation), a fact
/// the UI renders, never an error. A missing `project` query is a 400
/// `invalid_body` (the read names what it reads). The stored reference is
/// answered as stored — a default whose preset was later deleted keeps
/// answering its name (the consumer-side fallout — the invitation, the
/// update refusal — is the referencing tickets').
Future<void> _handleOrbImageDefaultGet(
  HttpRequest request,
  OrbImageDefaultStore imageDefaults,
) async {
  final response = request.response;
  final project = request.uri.queryParameters['project'];
  if (project == null || project.isEmpty) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({'project': project, 'preset': imageDefaults.get(project)}),
    );
    await response.close();
  });
}

/// The stack detection (spec #846, issue #867): `GET /api/orb/stacks` with
/// the `project=<id>` query answers 200 with `{"project": …, "stacks": […]}`
/// — the stacks the project's checkout declares, read **fresh from the host
/// working tree at every open** (no caching): the root-level manifests mapped
/// to catalogue picks and the `.env` services the entrypoint's exact
/// detection set declares with a local host (the local-host rule — a
/// non-local host is never proposed). Every detection answers **pre-selected**
/// (the human prunes in the wizard) and the scan is **root only** (the
/// monorepo gap is accepted — stacks can be added manually).
///
/// The project id resolves to its canonical checkout through the sessions
/// contract — the same raw read the orb create rides (a 404 service error is
/// a 404, any other a 502; the family's adapter maps it). The named errors:
/// 400 `invalid_body` (a missing or empty `project` query), 404 `not_found`
/// (the project is unknown), 503 `opencode_unavailable` (no sessions
/// backend — the resolution needs one). A checkout gone from the host answers
/// an empty list: nothing is detected, the wizard's composition starts empty.
Future<void> _handleOrbStacks(
  HttpRequest request,
  SessionsRepositoryContract? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  final project = request.uri.queryParameters['project'];
  if (project == null || project.isEmpty) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // The project id → the project row (the same raw read the orb create
    // rides — the 404/502 mapping through the family adapter).
    final row = await projectRow(sessions, project);
    if (row == null) {
      await _notFound(response);
      return;
    }
    // The working tree read, fresh at every open (no caching, issue #867).
    final stacks = OrbStackDetection.detect(row.canonical);
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'project': project,
        'stacks': [for (final stack in stacks) stack.toJson()],
      }),
    );
    await response.close();
  });
}

/// The orb create (issue #93, spec §2.3): the body's project id resolves
/// to the project's canonical checkout (the `.env*` source and the git
/// remote probe), then the full bridge-owned creation sequence runs,
/// waiting for the boot. The service password is derived and verified
/// internally (ADR-0001 — it never rides the bridge); the 201 record
/// carries the ephemeral-URL descriptor.
Future<void> _handleOrbCreate(
  HttpRequest request,
  SessionsRepositoryContract? sessions,
  OrbService? orbs,
) async {
  final response = request.response;
  if (orbs == null) {
    _dockerUnavailable(response);
    return;
  }
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  final body = await _jsonBody(request);
  final projectId = _stringField(body, 'project');
  final name = _stringField(body, 'name');
  if (projectId == null || name == null) {
    await _invalidBody(response);
    return;
  }
  // The project id → the project row (the orb domain's resolver module,
  // spec #617 F5, issue #623 — the one copy of the project-list rule the
  // root's construction and the task module read). The raw read propagates
  // the service error so the adapter maps it: a 404 service error is a 404,
  // any other a 502.
  await _withOrbErrorMapping(response, () async {
    final project = await projectRow(sessions, projectId);
    if (project == null) {
      await _notFound(response);
      return;
    }
    final record = await orbs.create(
      project: projectId,
      name: name,
      checkout: project.canonical,
    );
    response.statusCode = HttpStatus.created;
    response.write(jsonEncode(record.toJson()));
    await response.close();
  });
}

/// The spawn surface's dispatch (issue #99, spec §8.2): `POST` with the
/// body `{"task": "free text", "model"?: {"id", "providerID", "variant"?},
/// "session"?: the calling session id,
/// "directory"?: the calling working directory, "branch"?: the named
/// branch the task's work lands on (issue #353 — the one branch contract;
/// absent keeps the internal `orb/<id>` default), "image"?: the image
/// preset's name the new orb is created on (issue #853, spec #846 — the
/// preset's image is ensured lazily before the create; absent falls back to
/// the project's image default, issue #856 — a project without one is
/// refused 400 `image_required` with the available preset list, issue #880,
/// contract A), "dispatchId"?: the caller's own id for this dispatch —
/// a retry repeats it and returns the running task, a new id dispatches anew
/// (issue #147)}. The session/directory pair identifies the caller (the tool's
/// context): the project is resolved from them — never an argument — and the
/// session is the completion-injection target. The answer is always the
/// dispatched task immediately (issue #887 — no blocking wait: the
/// completion notification is the only wake path, spec §8.3). A failing
/// image build refuses the spawn with
/// the cause named (issue #854 — `docker_build_failed` carrying the failed
/// build's tag and exit code; the build retries at the next spawn), distinct
/// from a boot failure's `orb_boot_failed` (the entrypoint's verdict, spec
/// §6.4/§6.5).
Future<void> _handleOrbSpawn(HttpRequest request, OrbTaskService? tasks) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final task = _stringField(body, 'task');
  if (task == null || task.trim().isEmpty) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    // Issue #819: the management surface is host-only — an orb-hosted
    // caller is refused before any dispatch (no container, no session).
    await tasks.refuseOrbHostedCaller(
      _stringField(body, 'session'),
      tool: 'orb_spawn',
    );
    final dispatched = await tasks.spawn(
      task: task,
      model: _modelRef(body),
      orb: _stringField(body, 'orb'),
      seed: _stringField(body, 'seed'),
      branch: _stringField(body, 'branch'),
      image: _stringField(body, 'image'),
      callerSession: _stringField(body, 'session'),
      callerDirectory: _stringField(body, 'directory'),
      dispatchId: _stringField(body, 'dispatchId'),
    );
    response.statusCode = HttpStatus.created;
    response.write(jsonEncode(dispatched.toJson()));
    await response.close();
  });
}

/// The spawn surface's recent tasks (issue #143): `POST /api/orb/tasks`
/// with the body `{"directory"?: "…", "project"?: "prj_1",
/// "session"?: "seq_…", "limit"?: number}` answers
/// `{"project": "prj_1", "tasks": [task…]}`, newest first (at most `limit`,
/// 1..50, default 20), or `{"tasks": []}` when no project resolves (a
/// directory unknown to the host). A `session` keeps only that
/// session's own dispatches (issue #147): another session's task on the same
/// orb is never reported as this one's — a retry filters by it before
/// calling `orb_spawn` again. The timeout-aware `orb_spawn` tool reads it
/// before reporting the bridge unreachable, so a dispatch that landed is
/// reported, not lost.
Future<void> _handleOrbTasks(HttpRequest request, OrbTaskService? tasks) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final limitField = body?['limit'];
  final requested = limitField is num ? limitField.toInt() : 20;
  final limit = requested < 1 || requested > 50 ? 20 : requested;
  // The caller's own task filter (issue #147; optional — the human's read
  // carries no session and sees the whole project).
  final caller = _stringField(body, 'session');
  await _withOrbErrorMapping(response, () async {
    final project = await tasks.recentProject(
      project: _stringField(body, 'project'),
      directory: _stringField(body, 'directory'),
    );
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'project': project,
        'tasks': project == null
            ? const []
            : tasks.tasks
                  .where((task) => task.project == project)
                  .where(
                    (task) =>
                        caller == null ||
                        caller.isEmpty ||
                        task.callerSession == caller,
                  )
                  .take(limit)
                  .map((task) => task.toJson())
                  .toList(),
      }),
    );
    await response.close();
  });
}

/// The fleet-health read (issue #496): `POST /api/orb/fleet` with the body
/// `{"project"?: "prj_1", "session"?: "seq_…", "directory"?: "…",
/// "limit"?: number}` answers `{"project": "prj_1", "tasks": [row…]}`, where
/// each row is an **in-flight** task (not yet settled) of the caller's
/// project with its orb's **current** container state — the coordinator's
/// one read for "which of my orbs are alive, and which went silent?".
///
/// A task whose orb died before it settling is surfaced in this read as the
/// distinct `died` status (the settle the read forces) carrying its last
/// known state — the caller can act (re-dispatch or report) instead of
/// waiting on `running` forever. The project filter (as the recent-tasks
/// read's) narrows to the caller's project; a `session` keeps only that
/// session's own dispatches; `limit` (1..50, default 50) bounds the rows.
/// No project resolves answers `{"project": null, "tasks": []}`.
Future<void> _handleOrbFleet(HttpRequest request, OrbTaskService? tasks) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final limitField = body?['limit'];
  final requested = limitField is num ? limitField.toInt() : 50;
  final limit = requested < 1 || requested > 50 ? 50 : requested;
  final caller = _stringField(body, 'session');
  await _withOrbErrorMapping(response, () async {
    final project = await tasks.recentProject(
      project: _stringField(body, 'project'),
      directory: _stringField(body, 'directory'),
    );
    // The live fleet read (in-flight tasks + their current container state,
    // forcing the latest completion check so a death is settled, not
    // reported stale).
    final rows = await tasks.fleet();
    final visible = [
      for (final row in rows)
        if ((project == null || row.task.project == project) &&
            (caller == null ||
                caller.isEmpty ||
                row.task.callerSession == caller))
          row,
    ].take(limit);
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'project': project,
        'tasks': [for (final row in visible) row.toJson()],
      }),
    );
    await response.close();
  });
}

/// The spawn surface's per-orb model-availability probe (ticket #495):
/// `POST /api/orb/model-availability` with the body carrying the `orb`
/// reference (a name or id), the `model` reference (its id + provider id,
/// optional variant), and the caller's `session` / `directory` answers
/// `{"available": bool, "cause"?: "…", "recovery"?: "…"}` — 200 with the
/// verdict when the named orb can (or cannot) run the model, reading the
/// **orb's own** registry through its live-upstream descriptor (the
/// orchestrator must never be told the host's models for an orb). The `orb`
/// reference resolves through the task service the same way the agent-facing
/// controls do (the caller's project first, global on an unresolvable
/// project; a `session` scopes the project lookup, a `directory` is the
/// caller-lookup fallback).
///
/// Error shape: 503 `opencode_unavailable` when the task service is not
/// armed; 400 `invalid_body` when the body carries no `orb` or no `model`;
/// 404 `not_found` when the reference resolves to no orb; 409
/// `orb_ambiguous` when a project-less name is taken in several projects;
/// 502 `docker_unreachable` when the orb list read fails (docker down).
Future<void> _handleOrbModelAvailability(
  HttpRequest request,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final ref = _stringField(body, 'orb');
  final model = _modelRef(body);
  // ModelRef.fromJson is permissive (absent halves stay empty): an empty
  // id or provider is not a reference the registry can match, so it is an
  // invalid body, not a guaranteed-miss probe.
  if (ref == null ||
      ref.isEmpty ||
      model == null ||
      model.id.isEmpty ||
      model.providerId.isEmpty) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    final record = await tasks.resolveOrb(
      ref,
      callerSession: _stringField(body, 'session'),
      callerDirectory: _stringField(body, 'directory'),
    );
    if (record == null) {
      await _notFound(response);
      return;
    }
    final verdict = await tasks.modelAvailability(record.id, model);
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'available': verdict.available,
        if (verdict.cause != null) 'cause': verdict.cause,
        if (verdict.recovery != null) 'recovery': verdict.recovery,
      }),
    );
    await response.close();
  });
}

/// The spawn surface's agent-facing orb controls (issue #100, spec §8.4):
/// `POST /api/orb/stop|delete|export` with the body `{"orb": "<name or
/// id>", "session"?: …, "directory"?: …}` (+ `"force": true` on the
/// delete). The orb reference resolves through the task service (the
/// caller's project first); the operation then runs on the same lifecycle
/// services the human's `/api/orbs/…` routes use — the deletion guard
/// applies exactly as it does to the human, with the explicit `force`
/// override (the intended discard-without-committing case). The scoping:
/// a call carrying a `session` (the agent tools always send their own id)
/// may only act inside that session's spawn tree ([OrbPermissionError] →
/// 403); a call without one is the human's, unrestricted — the same
/// self-identification contract as the spawn endpoint (#99). A 200/204 on
/// success; an unknown orb a 404; a refused deletion a 409
/// `deletion_refused` with the guard's reasons.
Future<void> _handleOrbControl(
  HttpRequest request,
  OrbTaskService? tasks,
  OrbService? orbs,
  String action,
) async {
  final response = request.response;
  if (tasks == null || orbs == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final ref = _stringField(body, 'orb');
  if (ref == null || ref.isEmpty) {
    await _invalidBody(response);
    return;
  }
  final callerSession = _stringField(body, 'session');
  await _withOrbErrorMapping(response, () async {
    // Issue #819: host-only — an orb-hosted caller is refused before the
    // lifecycle operation (no orb is stopped/deleted/exported).
    await tasks.refuseOrbHostedCaller(callerSession, tool: 'orb_$action');
    final record = await tasks.resolveOrb(
      ref,
      callerSession: callerSession,
      callerDirectory: _stringField(body, 'directory'),
    );
    if (record == null) {
      await _notFound(response);
      return;
    }
    if (callerSession != null &&
        callerSession.isNotEmpty &&
        !await tasks.canControl(
          callerSession: callerSession,
          orbId: record.id,
        )) {
      throw OrbPermissionError(record.id);
    }
    switch (action) {
      case 'stop':
        await orbs.stop(record.id);
        response.statusCode = HttpStatus.noContent;
      case 'delete':
        await orbs.delete(record.id, force: body?['force'] == true);
        response.statusCode = HttpStatus.noContent;
      default: // 'export'
        final path = await orbs.export(record.id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode({'path': path}));
    }
    await response.close();
  });
}

/// The spawn surface's pending-question answer (issue #613, Part 2 of
/// #587 — the notification, Part 1, shipped in #597): `POST /api/orb/
/// answer-question` with the body `{"orb_session": "ses_…", "form_id":
/// "frm_…", "answers": [[…], …], "session"?: "…"}`. The agent-facing
/// counterpart to the human's sessions answer endpoint
/// (`POST /api/sessions/{id}/questions/{form}/answer`), the one behind the
/// global `orb_answer_question` tool (Part 1's notification tells the
/// agent which session and form to answer; this is how it does).
///
/// - **orb resolution**: the orb the `orb_session` lives on is resolved
///   through the orb domain's session-ownership resolver ([OrbSessionResolver],
///   ticket #733) — the transient home-list stamp first, the durable
///   task-records registry fallback second — so a pending form is answerable
///   whenever the orb is running, including inside the degraded-list window
///   (issue #726). A session neither branch knows (a host session, an unknown
///   id) has no orb to scope to: a 404 `not_found`, mirroring the "unknown
///   session" answer of the human endpoint.
/// - **spawn-tree scoping** (issue #100, spec §8.4, the design note's
///   default): a call carrying a `session` (the tool always sends its own
///   id) may only answer a question on an orb of that session's spawn tree —
///   the same `canControl` the stop/delete/export controls use (the orb the
///   caller spawned, transitively); a call without one is the human's,
///   unrestricted. Out of tree → 403 `permission_denied`.
/// - **form validation**: the form must exist **and** be pending on the
///   session's service before answering (a missing or already-answered form
///   is a 404 `not_found`, the same shape the human endpoint answers); the
///   answers are then routed through
///   `sessions.service.answerQuestion(orbSessionId, formId, answers)` —
///   the composite resolves the session's owner (the orb's service, not the
///   host's), which re-validates the form on the orb's own service and
///   submits it there.
///
/// A 204 on success; the error shape mirrors the human endpoint (400
/// `invalid_body` for a malformed body, 404 `not_found` for a missing
/// session/form, 502 `opencode_unreachable` for a service failure).
Future<void> _handleOrbAnswerQuestion(
  HttpRequest request,
  SessionsRepositoryContract? sessions,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  if (sessions == null || tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final orbSession = _stringField(body, 'orb_session');
  final formId = _stringField(body, 'form_id');
  final answers = _answersField(body);
  if (orbSession == null ||
      orbSession.isEmpty ||
      formId == null ||
      formId.isEmpty ||
      answers == null) {
    await _invalidBody(response);
    return;
  }
  final callerSession = _stringField(body, 'session');
  await _withOrbErrorMapping(response, () async {
    // The orb the session lives on — the orb domain's session-ownership
    // resolver (ticket #733): transient stamp first, durable task-records
    // registry fallback second, so a pending form is answerable whenever the
    // orb is running even inside the degraded-list window (issue #726). A
    // session neither branch knows — a host session, an unknown id — is not
    // an orb session: there is nothing here to answer for it.
    final orbId = await OrbSessionResolver(
      sessions: sessions,
      tasks: tasks,
    ).orbOf(orbSession);
    if (orbId == null) {
      await _notFound(response);
      return;
    }
    // The spawn-tree scope (issue #100, spec §8.4): a caller session may
    // only answer a question on an orb of its own spawn tree.
    if (callerSession != null &&
        callerSession.isNotEmpty &&
        !await tasks.canControl(callerSession: callerSession, orbId: orbId)) {
      throw OrbPermissionError(orbId);
    }
    // The form must exist and be pending on the session's service before
    // answering (a missing or already-answered form is a 404 — the human
    // endpoint's shape). The read is routed through the composite, so it
    // reaches the orb's own service.
    final forms = await sessions.service.pendingQuestions(orbSession);
    if (!forms.any((f) => f.id == formId)) {
      await _notFound(response);
      return;
    }
    await sessions.service.answerQuestion(orbSession, formId, answers);
    response.statusCode = HttpStatus.noContent;
    await response.close();
  });
}

/// The `answers` field of an answer-question body as `List<List<String>>`
/// (one entry per question, in the form's field order), or `null` when the
/// field is absent or malformed. Accepts each entry as a list of option
/// labels or a bare string (a free-text answer), mirroring the sessions
/// endpoint's [`_answersBody` leniency](../sessions/http/sessions_http.dart).
List<List<String>>? _answersField(Map<String, Object?>? body) {
  final value = body?['answers'];
  final list = value is List ? value : null;
  if (list == null) return null;
  final answers = <List<String>>[];
  for (final entry in list) {
    if (entry is String) {
      answers.add([entry]);
      continue;
    }
    if (entry is List) {
      final labels = <String>[];
      for (final item in entry) {
        if (item is! String) return null;
        labels.add(item);
      }
      answers.add(labels);
      continue;
    }
    return null;
  }
  return answers;
}

/// The spawn surface's host → orb message (issue #672): `POST /api/orb/
/// message` with the body `{"orb_session": "ses_…", "text": "…",
/// "session"?: "…"}` — the agent-facing counterpart to the human's sessions
/// prompt endpoint (`POST /api/sessions/{id}/messages`), the one behind the
/// global `orb_message` tool: the tool-shaped way to resume a settled orb
/// with its context (or steer a running one) instead of a fresh `orb_spawn`
/// that loses the session's exploration.
///
/// The shape mirrors the answer-question endpoint's (the prior art):
/// - **orb resolution**: the orb the `orb_session` lives on is resolved
///   through the orb domain's session-ownership resolver ([OrbSessionResolver],
///   ticket #733) — the transient home-list stamp first, the durable
///   task-records registry fallback second ([OrbTaskService.orbOfSession]),
///   so a running orb's session is never refused just because the live list
///   is blind (issue #726 — the degraded-list window). A session neither
///   branch knows (a host session, an unknown id) has no orb to scope to: a
///   404 `not_found` — the same "unknown session" answer.
/// - **spawn-tree scoping** (issue #100, spec §8.4): a call carrying a
///   `session` (the tool always sends its own id) may only message an orb of
///   that session's spawn tree — the same `canControl` the answer-question
///   endpoint and the stop/delete/export controls use; a call without one is
///   the human's, unrestricted. Out of tree → 403 `permission_denied`.
/// - **routing**: the text goes through
///   `sessions.service.prompt(orbSession, text)` — the composite resolves
///   the session's owner (the orb's service, not the host's), so the message
///   queues as a mid-turn prompt (`delivery: steer`) when the orb is running
///   and starts a new turn when idle (the sessions prompt endpoint's
///   contract).
///
/// A 202 on success (the sessions prompt endpoint's answer — the prompt is
/// accepted, not yet processed); the error shape mirrors it (400
/// `invalid_body` for a malformed body, 404 `not_found` for a missing
/// session, 502 `opencode_unreachable` for a service failure).
Future<void> _handleOrbMessage(
  HttpRequest request,
  SessionsRepositoryContract? sessions,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  if (sessions == null || tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final orbSession = _stringField(body, 'orb_session');
  final text = _stringField(body, 'text');
  if (orbSession == null ||
      orbSession.isEmpty ||
      text == null ||
      text.trim().isEmpty) {
    await _invalidBody(response);
    return;
  }
  final callerSession = _stringField(body, 'session');
  await _withOrbErrorMapping(response, () async {
    // Issue #819: host-only — an orb-hosted caller is refused before any
    // orb session is messaged (orb_message is the continuation channel of
    // delegation, not host contact; the orb's host contact is orb_notify).
    await tasks.refuseOrbHostedCaller(callerSession, tool: 'orb_message');
    // The orb the session lives on — the orb domain's session-ownership
    // resolver (ticket #733): transient stamp first, durable task-records
    // registry fallback second (issue #726 — the degraded-list window must
    // not refuse a running orb's session).
    final orbId = await OrbSessionResolver(
      sessions: sessions,
      tasks: tasks,
    ).orbOf(orbSession);
    if (orbId == null) {
      await _notFound(response);
      return;
    }
    // The spawn-tree scope (issue #100, spec §8.4): a caller session may
    // only message an orb of its own spawn tree.
    if (callerSession != null &&
        callerSession.isNotEmpty &&
        !await tasks.canControl(callerSession: callerSession, orbId: orbId)) {
      throw OrbPermissionError(orbId);
    }
    await sessions.service.prompt(orbSession, text);
    // The prompt landed: arm the session's task record so the watcher
    // settles this turn and delivers its completion (issue #798, re-shaped
    // by issue #928 — a new message is a new spawn lifecycle). A running
    // task is kept unchanged (a steer); a settled one gets a fresh record
    // minted beside it (the settled record stays as it is); an idle session
    // with no record gets a fresh record bound to the caller.
    await tasks.startMessageLifecycle(
      orbId: orbId,
      session: orbSession,
      text: text,
      callerSession: callerSession,
    );
    // The sessions prompt endpoint's answer: accepted (202), not processed —
    // the service queues a mid-turn steer when the orb is running.
    response.statusCode = HttpStatus.accepted;
    await response.close();
  });
}

/// The spawn surface's orb → host notify (issue #672, the extension's
/// symmetrical direction): `POST /api/orb/notify` with the body
/// `{"message": "…", "session": "ses_…"}` — the route behind the global
/// `orb_notify` tool, an orb's agent's way to flag something to the host
/// **before its run ends** ("the commit is done but the push failed", "the
/// ticket is ambiguous, I'm proceeding with an assumption").
///
/// The scoping rides the orb's own task identity: here `session` is the
/// **notifying orb's own session** (the tool's context id — unlike the
/// other orb endpoints' `session`, the *calling agent's* id), and the task
/// service resolves the **calling session** (the one that dispatched the
/// task via `orb_spawn`) from the running task whose session is the
/// notifying one — the [OrbTaskService.handleNotify] lookup, the
/// `handleQuestionAsked` mechanism. The message is injected into the calling
/// session (`"Orb <name> reports: <message>"`); the orb continues its task.
///
/// The error shape: 400 `invalid_body` for a malformed body; 404
/// `not_found` when no running task matches the session (an unknown session,
/// a manual session, or a settled task — the notify owes no notification,
/// the question path's early return); 502 `opencode_unreachable` when the
/// injection failed (a dead caller session — the notification is dropped
/// best-effort, the orb's run continues and its completion still arrives at
/// the settle). A 204 when the message was injected.
Future<void> _handleOrbNotify(
  HttpRequest request,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final message = _stringField(body, 'message');
  final session = _stringField(body, 'session');
  if (message == null ||
      message.trim().isEmpty ||
      session == null ||
      session.isEmpty) {
    await _invalidBody(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    final outcome = await tasks.handleNotify(
      session: session,
      message: message,
    );
    switch (outcome) {
      case OrbNotifyOutcome.delivered:
        response.statusCode = HttpStatus.noContent;
      case OrbNotifyOutcome.notOwed:
        await _notFound(response);
      case OrbNotifyOutcome.injectionFailed:
        // The caller session is unreachable (a dead session): the same
        // service-failure shape the bridge answers a dead upstream with — the
        // notification is dropped best-effort, the orb's run continues.
        response.statusCode = HttpStatus.badGateway;
        response.write(jsonEncode({'error': 'opencode_unreachable'}));
    }
    await response.close();
  });
}

/// The spawn surface's orb-session discovery read (issue #726): `POST
/// /api/orb/sessions` with the body `{"session"?: "ses_…"}` answers
/// `{"orbs": {orb id → name}, "sessions": [row…]}` — 200 with the sessions
/// of the caller's orbs, each row carrying the session id, the orb it lives
/// on (id + name), and its active/waiting facts. The `session` is the
/// caller's own id (the tool's context): an agent sees only the sessions of
/// the orbs inside its spawn tree (the same `canControl` scope the
/// answer/message/stop controls use, issue #100, spec §8.4); a call without
/// one is the human's, unrestricted — every orb's sessions.
///
/// This is the discovery surface behind the `orb_sessions` tool: the ids the
/// "orb is asking" notification carries (issue #726) and the listing that
/// finds them, so `orb_message` / `orb_answer_question` can target a session
/// by name instead of guessing it. The read degrades to an empty list (never
/// a failure) when the home list or the orb list is unreadable — a degraded
/// read must never claim a session is gone.
Future<void> _handleOrbSessions(
  HttpRequest request,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final callerSession = _stringField(body, 'session');
  await _withOrbErrorMapping(response, () async {
    // Issue #819: host-only — an orb-hosted caller is refused before the
    // discovery read (the management surface's listing).
    await tasks.refuseOrbHostedCaller(callerSession, tool: 'orb_sessions');
    final rows = await tasks.orbSessions(callerSession: callerSession);
    // The orb id → name map the rows' orbNames resolve through (the tool
    // renders it once; the rows already carry the name per row).
    final orbNames = <String, String?>{};
    for (final row in rows) {
      final orb = row.orb;
      if (orb != null) orbNames.putIfAbsent(orb, () => row.orbName);
    }
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'orbs': {
          for (final entry in orbNames.entries)
            if (entry.value != null) entry.key: entry.value,
        },
        'sessions': [for (final row in rows) row.toJson()],
      }),
    );
    await response.close();
  });
}

/// (no registry file) — the labeled containers (running with their
/// ephemeral URL, or stopped/broken) plus the labeled volumes without a
/// container (orphans). `?pr=1` asks for the PR state of each row's branch
/// (issue #96, spec §9.1 — the Orbs tab's badge); without it the list
/// costs nothing for the PR (the composite services' hot path).
Future<void> _handleOrbList(HttpRequest request, OrbService? orbs) async {
  final response = request.response;
  if (orbs == null) {
    _dockerUnavailable(response);
    return;
  }
  final includePr = request.uri.queryParameters['pr'] == '1';
  await _withOrbErrorMapping(response, () async {
    final rows = await orbs.list(includePr: includePr);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final row in rows) row.toJson()]));
    await response.close();
  });
}

/// The per-orb session list (issue #722): `GET /api/orbs/<id>/sessions`
/// answers `{"sessions": [row…]}` — every session of the orb with its id,
/// state (`running` / `idle` / `settled` / `dead`), turn count, and token
/// usage (input / output / reasoning). The one read both the Orbs tab's
/// detail view and the agent tooling consume.
///
/// The route is a pure adapter (issue #734, spec #732 candidate 2): the
/// orb id is parsed by the route matcher, the rows are composed by the
/// orb-domain composition module ([composeOrbSessionRows] — the state
/// words, the history-derived turn counts, the token folding, the task-
/// record union, and the row-union's discrimination rule all live there),
/// and the route encodes them. Its degradation and error postures are
/// documented there.
///
/// Error shape: 503 `opencode_unavailable` when no sessions backend is
/// wired; a service failure of the list read the orb error adapter maps
/// (404 / 502).
Future<void> _handleOrbSessionsForOrb(
  HttpRequest request,
  String id,
  SessionsRepositoryContract? sessions,
  OrbTaskService? tasks,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    final rows = await composeOrbSessionRows(
      orb: id,
      service: sessions.service,
      tasks: tasks,
    );
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'sessions': [for (final row in rows) row.toJson()],
      }),
    );
    await response.close();
  });
}

/// The protected deletion (issue #98, spec §2.7): `DELETE /api/orbs/<id>`
/// — with the optional JSON body `{"force": true}` (no body is
/// non-forced) — evaluates the deletion guard first (an `orphan` record
/// goes through the explicit orphan cleanup) and removes the container,
/// the workspace and data volumes, and the state dir. A guard refusal is
/// a 409 `deletion_refused` carrying the guard's reasons (the human's
/// force-delete overrides it — the automated path never forces,
/// §2.10.2); a missing orb or orphan is a 404; a daemon failure is a 502.
Future<void> _handleOrbDelete(
  HttpRequest request,
  String id,
  OrbService? orbs,
) async {
  final response = request.response;
  if (orbs == null) {
    _dockerUnavailable(response);
    return;
  }
  final body = await _jsonBody(request);
  final force = body?['force'] == true;
  await _withOrbErrorMapping(response, () async {
    await orbs.delete(id, force: force);
    response.statusCode = HttpStatus.noContent;
    await response.close();
  });
}

/// The orb lifecycle actions (issues #97, #98): `stop` (the single
/// trigger for every orb death path — every session exported to the host
/// and deleted from the orb only after its import, the container stopped
/// last, the `ocb.stopped` marker set; a re-issue while stopped is a safe
/// no-op) answers 204; `wake` (the full start path re-run, the marker
/// off) answers 200 with the running record; `sessions` (a new session in
/// the orb workspace, its row stamped with the orb) answers 201 with the
/// row; `update` (the per-orb image update, spec §2.8 — the container
/// recreated on the current image over the same volumes, never forced)
/// answers 200 with the record (a stopped orb stays stopped); `export`
/// (the `docker cp` tar.gz of the whole workspace, spec §3.4) answers 200
/// with `{'path': <the export file>}`; `fresh-state` (issue #102, spec
/// §9.4 — the broken orb's wake over a recreated state dir: keeps the
/// workspace, loses the in-orb sessions) answers 200 with the running
/// record. The error mapping: a missing orb a
/// 404; a named refusal a 400 with its code and message; a failed boot a
/// 502 `orb_boot_failed` with the log tail; a missing session
/// prerequisite (no host CLI, no host service, no checkout, no orb
/// password) a 503 `opencode_unavailable`; a failed session move a 502
/// `session_move_failed`; a service error the orb error adapter maps; a
/// daemon failure a 502 `docker_unreachable`.
Future<void> _handleOrbAction(
  HttpRequest request,
  String id,
  String action,
  OrbService? orbs,
) async {
  final response = request.response;
  if (orbs == null) {
    _dockerUnavailable(response);
    return;
  }
  await _withOrbErrorMapping(response, () async {
    switch (action) {
      case 'stop':
        await orbs.stop(id);
        response.statusCode = HttpStatus.noContent;
      case 'wake':
        final record = await orbs.wake(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode(record.toJson()));
      case 'update':
        final updated = await orbs.update(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode(updated.toJson()));
      case 'export':
        final path = await orbs.export(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode({'path': path}));
      case 'fresh-state':
        // The broken orb's start-with-fresh-state (issue #102, spec
        // §9.4): the full wake over a recreated state dir; the error
        // mapping is the wake's.
        final fresh = await orbs.startWithFreshState(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode(fresh.toJson()));
      default: // 'sessions'
        final session = await orbs.createSessionOnOrb(id);
        response.statusCode = HttpStatus.created;
        response.write(jsonEncode(session.toJson()));
    }
    await response.close();
  });
}

/// The orb id behind an orb-detail path (`/api/orbs/<id>`), or `null`
/// when [path] is not one (the bare list path has no id segment, and a
/// multi-segment path is not an orb detail either).
String? _orbIdIn(String path) {
  const prefix = '/api/orbs/';
  if (!path.startsWith(prefix)) return null;
  final id = path.substring(prefix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return id;
}

/// The (orb id, action) behind an orb lifecycle path
/// `/api/orbs/<id>/<action>` (issue #97, #98, #102), or `null` when
/// [path] is not one (the bare orb-detail path has no action segment, and
/// any word outside [_orbActions] is not an action).
(String, String)? _orbActionIn(String path) {
  const prefix = '/api/orbs/';
  if (!path.startsWith(prefix)) return null;
  final rest = path.substring(prefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0) return null;
  final id = rest.substring(0, slash);
  final action = rest.substring(slash + 1);
  if (id.isEmpty || id.contains('/') || action.contains('/')) return null;
  if (!_orbActions.contains(action)) return null;
  return (id, action);
}

/// The action words of `/api/orbs/<id>/<action>` (issues #97, #98, #102).
const Set<String> _orbActions = {
  'stop',
  'wake',
  'sessions',
  'update',
  'export',
  'fresh-state',
};

/// The orb id behind a per-orb session-list path (`GET
/// /api/orbs/{id}/sessions`, issue #722), or `null` when [path] is not
/// one. Distinct from [_orbActionIn]: the action matcher answers POST only
/// (the `sessions` action is the session **create**), this one answers GET
/// (the session **list**), and the two never meet on one request.
String? _orbSessionsIn(String path) {
  const prefix = '/api/orbs/';
  if (!path.startsWith(prefix)) return null;
  final rest = path.substring(prefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0) return null;
  final id = rest.substring(0, slash);
  final tail = rest.substring(slash + 1);
  if (id.isEmpty || id.contains('/') || tail != 'sessions') return null;
  return id;
}
