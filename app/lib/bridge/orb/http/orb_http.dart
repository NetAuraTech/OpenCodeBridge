/// The orb domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #462, ADR-0010): the routes, request handlers, and path definitions
/// of the orb endpoints — the shared-base-image rebuild (issue #92), the orb
/// create/list (issue #93), the spawn surface (issues #99, #143), the
/// agent-facing orb controls (issue #100), the protected deletion (issue #98),
/// and the orb lifecycle actions (issues #97, #98, #102) — live together in
/// the domain's own HTTP module — the route and what it serves live together.
/// The composition root (the bridge's start wiring) splices this table into
/// the dispatch order; the order is pinned by the route shape test and is
/// unchanged by the move.
library;

import 'dart:convert';
import 'dart:io';

import '../../../orbs/model/orb.dart';
import '../../../sessions/model/command.dart';
import '../../../sessions/model/message.dart';
import '../../../sessions/model/session_detail.dart';
import '../../core/http/router.dart';
import '../../core/opencode/opencode_service.dart';
import '../../docker/docker_repository_contract.dart';
import '../../sessions/sessions_repository_contract.dart';
import '../orb_image_builder.dart';
import '../orb_project_resolver.dart';
import '../orb_service.dart';
import '../orb_task.dart';
import '../orb_task_service.dart';

/// The explicit shared-base-image rebuild (spec §5.3, §9.5; issue #92):
/// always rebuilds the image for the expected tag, the build logs streaming
/// onto the unified event stream.
const String orbImageRebuildPath = '/api/orb/image/rebuild';

/// The orbs (issue #93): `GET` composes the orb list from the `ocb.*`
/// labels (spec §2.2); `POST` creates one — the body is
/// `{"project": "<project id>", "name": "<orb name>"}` (spec §2.3).
const String orbsPath = '/api/orbs';

/// The spawn surface's dispatch (issue #99, spec §8.2): `POST` with the
/// body `{"task": …, "model"?: …, "wait"?: bool, "session"?: …,
/// "directory"?: …}` — the wake-or-create + task dispatch behind the
/// global `orb_spawn` tool.
const String orbSpawnPath = '/api/orb/spawn';

/// The spawn surface's wait (issue #99, spec §8.3): `POST` with the body
/// `{"id": "<task id>"}` — blocks until the task completes and answers the
/// structured result (behind the global `orb_wait` tool).
const String orbWaitPath = '/api/orb/wait';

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

/// The orb domain's route table (v1.0.0, ticket #462): the shared-base-image
/// rebuild, the orb create and list, the spawn surface (dispatch, wait,
/// recent tasks, the fleet-health read, the model-availability probe), the
/// agent-facing orb controls (stop, delete, export), the protected deletion,
/// and the orb lifecycle actions, in dispatch order.
/// Built over the domain's live components — the image [OrbImageBuilder]
/// (`null` when this machine has no docker CLI, in which case the rebuild
/// endpoint reports `docker_unavailable`), the [SessionsRepositoryContract] (the
/// create's project resolution; `null` when this machine has no shared
/// opencode service), the [OrbService] (create/list/delete/actions), and the
/// task service (the spawn surface) read per request through [tasks] (the
/// task-service re-arm, issue #211: a running bridge re-arms the service the
/// moment the backend resolves, so the live value is read per request — not
/// snapshotted at build time) — so a wiring change is visible to a running
/// bridge without re-building the table.
RouteTable orbRouteTable(
  OrbImageBuilder? orb,
  SessionsRepositoryContract? sessions,
  OrbService? orbs,
  OrbTaskService? Function() tasks,
) => RouteTable([
  // The orb shared-base-image rebuild (issue #92), before the session
  // matchers (a bare list path would otherwise read as a session id to
  // them).
  RouteEntry.fixed(
    'POST',
    orbImageRebuildPath,
    (request) => _handleOrbImageRebuild(request, orb),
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
    orbWaitPath,
    (request) => _handleOrbWait(request, tasks()),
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
  // resolved from the session's orb stamp and the call is scoped to the
  // caller's spawn tree (the task service owns that); the answer itself
  // goes through the sessions composite service's answerQuestion.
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

/// Maps a service failure to the bridge contract: a 404 from the service is
/// a 404; anything else is a 502.
void _serviceError(HttpResponse response, OpencodeServiceError e) {
  if (e.statusCode == HttpStatus.notFound) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } else {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'opencode_unreachable'}));
  }
}

/// The explicit shared-base-image rebuild (spec §5.3, §9.5; issue #92):
/// always rebuilds the image for the expected tag, the build logs streaming
/// as events. No docker CLI on the host is a 503 `docker_unavailable`; a
/// daemon failure or a failed build is a 502 (`docker_unreachable` /
/// `docker_build_failed`); success is a 200 with the tag.
Future<void> _handleOrbImageRebuild(
  HttpRequest request,
  OrbImageBuilder? orb,
) async {
  final response = request.response;
  if (orb == null) {
    _dockerUnavailable(response);
    return;
  }
  try {
    final tag = await orb.rebuild();
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'tag': tag}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  } on OrbImageBuildError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_build_failed'}));
  }
  await response.close();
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
  // the service error so this surface keeps its mapping: a 404 service error
  // is a 404, any other a 502.
  OpencodeProject? project;
  try {
    project = await projectRow(sessions, projectId);
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
    await response.close();
    return;
  }
  if (project == null) {
    _notFound(response);
    return;
  }
  try {
    final record = await orbs.create(
      project: projectId,
      name: name,
      checkout: project.canonical,
    );
    response.statusCode = HttpStatus.created;
    response.write(jsonEncode(record.toJson()));
  } on OrbNameTakenError {
    response.statusCode = HttpStatus.conflict;
    response.write(jsonEncode({'error': 'name_taken', 'name': name}));
  } on OrbRefusalError catch (e) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': e.code, 'details': e.message}));
  } on OrbBootError catch (e) {
    response.statusCode = HttpStatus.badGateway;
    response.write(
      jsonEncode({
        'error': 'orb_boot_failed',
        'details': e.detail,
        'logTail': e.logTail,
      }),
    );
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  } on OrbImageBuildError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_build_failed'}));
  }
  await response.close();
}

/// The spawn surface's dispatch (issue #99, spec §8.2): `POST` with the
/// body `{"task": "free text", "model"?: {"id", "providerID", "variant"?},
/// "wait"?: bool (default true), "session"?: the calling session id,
/// "directory"?: the calling working directory, "branch"?: the named
/// branch the task's work lands on (issue #353 — the one branch contract;
/// absent keeps the internal `orb/<id>` default), "dispatchId"?: the
/// caller's own id for this dispatch — a retry repeats it and returns the
/// running task, a new id dispatches anew (issue #147)}. The
/// session/directory pair identifies the caller (the tool's context): the
/// project is resolved from them — never an argument — and the session is
/// the completion-injection target. `wait: true` blocks until the task
/// completes and answers the structured result; `wait: false` answers the
/// dispatched task immediately.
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
  final waitField = body?['wait'];
  final wait = waitField is bool ? waitField : true;
  try {
    final dispatched = await tasks.spawn(
      task: task,
      model: _modelRef(body),
      wait: wait,
      orb: _stringField(body, 'orb'),
      seed: _stringField(body, 'seed'),
      branch: _stringField(body, 'branch'),
      callerSession: _stringField(body, 'session'),
      callerDirectory: _stringField(body, 'directory'),
      dispatchId: _stringField(body, 'dispatchId'),
    );
    response.statusCode = wait ? HttpStatus.ok : HttpStatus.created;
    response.write(jsonEncode(dispatched.toJson()));
  } on OrbSpawnProjectError {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'project_unknown'}));
  } on OrbAmbiguousError catch (e) {
    // The targeting argument is issue #100's; the tool reports the list.
    response.statusCode = HttpStatus.conflict;
    response.write(jsonEncode({'error': 'orb_ambiguous', 'orbs': e.names}));
  } on OrbTaskNotFoundError catch (e) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found', 'id': e.id}));
  } on OrbNameTakenError catch (e) {
    response.statusCode = HttpStatus.conflict;
    response.write(jsonEncode({'error': 'name_taken', 'name': e.name}));
  } on OrbRefusalError catch (e) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': e.code, 'details': e.message}));
  } on OrbBootError catch (e) {
    response.statusCode = HttpStatus.badGateway;
    response.write(
      jsonEncode({
        'error': 'orb_boot_failed',
        'details': e.detail,
        'logTail': e.logTail,
      }),
    );
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  } on OrbImageBuildError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_build_failed'}));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The spawn surface's wait (issue #99, spec §8.3): `POST` with the body
/// `{"id": "<task id>"}` — holds briefly (the bounded grace, issue #169) and
/// answers the structured result (status, summary, results, branch, PR once
/// it exists), or the task as `running` when the hold ran out: never a
/// response held past the caller's own transport timeout, which reads as an
/// unreachable bridge. An unknown task id is a 404.
Future<void> _handleOrbWait(HttpRequest request, OrbTaskService? tasks) async {
  final response = request.response;
  if (tasks == null) {
    _unavailable(response);
    await response.close();
    return;
  }
  final body = await _jsonBody(request);
  final id = _stringField(body, 'id');
  if (id == null || id.isEmpty) {
    await _invalidBody(response);
    return;
  }
  try {
    final settled = await tasks.wait(
      id,
      callerSession: _stringField(body, 'session'),
    );
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(settled.toJson()));
  } on OrbTaskNotFoundError catch (e) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found', 'id': e.id}));
  } on OrbPermissionError catch (e) {
    response.statusCode = HttpStatus.forbidden;
    response.write(jsonEncode({'error': 'permission_denied', 'orb': e.orb}));
  }
  await response.close();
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
  try {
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
  } on OrbSpawnProjectError {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'project_unknown'}));
  }
  await response.close();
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
  try {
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
  } on OrbSpawnProjectError {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'project_unknown'}));
  }
  await response.close();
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
  try {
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
  } on OrbSpawnProjectError {
    // resolveOrb already swallowed the project error for a global lookup;
    // a leak here is a 400 for an unresolvable caller context.
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'project_unknown'}));
  } on OrbAmbiguousError catch (e) {
    response.statusCode = HttpStatus.conflict;
    response.write(jsonEncode({'error': 'orb_ambiguous', 'orbs': e.names}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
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
  try {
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
  } on OrbPermissionError catch (e) {
    response.statusCode = HttpStatus.forbidden;
    response.write(jsonEncode({'error': 'permission_denied', 'orb': e.orb}));
  } on OrbSpawnProjectError {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'project_unknown'}));
  } on OrbAmbiguousError catch (e) {
    response.statusCode = HttpStatus.conflict;
    response.write(jsonEncode({'error': 'orb_ambiguous', 'orbs': e.names}));
  } on OrbDeletionRefusedError catch (e) {
    response.statusCode = HttpStatus.conflict;
    response.write(
      jsonEncode({
        'error': 'deletion_refused',
        'id': e.id,
        'reasons': e.guard.reasons,
        'dirty': e.guard.dirty,
        'unpushedCount': e.guard.unpushedCount,
      }),
    );
  } on OrbNotFoundError {
    await _notFound(response);
  } on OrbSessionsUnavailableError {
    _unavailable(response);
  } on OrbSessionMoveError catch (e) {
    response.statusCode = HttpStatus.badGateway;
    response.write(
      jsonEncode({
        'error': 'session_move_failed',
        'session': e.session,
        'details': e.detail,
      }),
    );
  } on OrbRefusalError catch (e) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': e.code, 'details': e.message}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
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
/// - **orb resolution**: the `orb_session`'s home-list row carries the orb
///   id when the session lives on a running orb (the composite stamps it),
///   so the route resolves the orb from the session itself — the "session →
///   orb" resolution the spawn-tree scoping needs. A session that is not on
///   an orb (a host session, an unknown id, or a session whose orb has
///   stopped) has no orb to scope to: a 404 `not_found`, mirroring the
///   "unknown session" answer of the human endpoint.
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
  try {
    // The orb the session lives on (the row's orb stamp, set by the
    // composite for a running orb's session). A session with no orb stamp —
    // a host session, an unknown id, or a session whose orb has stopped —
    // is not an orb session: there is nothing here to answer for it.
    String? orbId;
    for (final row in await sessions.list()) {
      if (row.id == orbSession) {
        orbId = row.orb;
        break;
      }
    }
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
  } on OrbPermissionError catch (e) {
    response.statusCode = HttpStatus.forbidden;
    response.write(jsonEncode({'error': 'permission_denied', 'orb': e.orb}));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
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
/// - **orb resolution**: the `orb_session`'s home-list row carries the orb id
///   when the session lives on a running orb (the composite stamps it), so
///   the route resolves the orb from the session itself. A session that is
///   not on an orb (a host session, an unknown id, or a session whose orb
///   has stopped) has no orb to scope to: a 404 `not_found` — the same
///   "unknown session" answer. The stamp is a **transient** read (a degraded
///   docker-list window drops the orb's rows while the container is alive —
///   the #726 registry-purge symptom): the resolution falls back to the task
///   records' durable `session → orb` pair ([OrbTaskService.orbOfSession]),
///   so a running orb's session is never refused just because the live list
///   is blind (issue #726).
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
  try {
    // The orb the session lives on (the row's orb stamp, set by the
    // composite for a running orb's session) — the answer-question
    // endpoint's resolution. The stamp is a **transient** read: a degraded
    // docker-list window (or a reconcile during one) drops the orb's rows
    // while the container is still alive — the #726 registry-purge symptom
    // (the UI still shows the orb `running`). The task records carry the
    // durable `session → orb` pair the spawn recorded, so the resolution
    // falls back to them and the message reaches a running orb even when
    // the live list is blind (issue #726).
    String? orbId;
    for (final row in await sessions.list()) {
      if (row.id == orbSession) {
        orbId = row.orb;
        break;
      }
    }
    orbId ??= tasks.orbOfSession(orbSession);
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
    // The sessions prompt endpoint's answer: accepted (202), not processed —
    // the service queues a mid-turn steer when the orb is running.
    response.statusCode = HttpStatus.accepted;
  } on OrbPermissionError catch (e) {
    response.statusCode = HttpStatus.forbidden;
    response.write(jsonEncode({'error': 'permission_denied', 'orb': e.orb}));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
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
  final outcome = await tasks.handleNotify(session: session, message: message);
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
  try {
    final rows = await orbs.list(includePr: includePr);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final row in rows) row.toJson()]));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The per-orb session list (issue #722): `GET /api/orbs/<id>/sessions`
/// answers `{"sessions": [row…]}` — every session of the orb with its id,
/// state (`running` / `idle` / `settled` / `dead`), turn count, and token
/// usage (input / output / reasoning). The one read both the Orbs tab's
/// detail view and the agent tooling consume.
///
/// The composition is over the seams the bridge already has (the issue's
/// "composes data that already exists"): the composite session service's
/// orb-stamped list (the orb's own sessions, stamped by the aggregate), the
/// per-session detail read folded with the service's active set (the state
/// word), the session history (the turn count — the `idle` markers, one per
/// closed turn, plus the open turn), and — for the orb's **task records** —
/// the sessions the spawn surface dispatched onto it that the orb's service
/// no longer lists: those read as `dead` (a gone container, a session moved
/// to the host on stop, a fresh-state restart). The task service is read
/// per request through [tasks] (the re-arm, issue #211) and is optional: a
/// bridge without it serves the live sessions only.
///
/// Error shape: 503 `opencode_unavailable` when no sessions backend is
/// wired; a service failure of the list read the [_serviceError] mapping
/// (404 / 502). A per-session detail or history read that fails degrades
/// **that row only** (the degraded-orb posture the composite takes): the
/// state falls back to the active membership, the usage and turn count read
/// as zero — a degraded read is "cannot conclude", never "dead".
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
  final rows = <OrbSessionRow>[];
  try {
    final service = sessions.service;
    // The orb's live sessions: the composite's orb-stamped list, filtered
    // to this orb. A host session never carries the stamp, so it is not a
    // candidate; a degraded orb contributes no rows for this pass (the
    // composite's posture) and its task-record sessions read as dead below.
    final all = await service.listSessions();
    final live = [
      for (final session in all)
        if (session.orb == id && !session.archived) session.id,
    ];
    // The task records' sessions (the spawn surface's dispatch record):
    // every session the bridge ever dispatched onto this orb, live or not —
    // the ones the orb's service no longer lists are the `dead` rows (the
    // incident this read exists for: which sessions ran on this orb).
    final taskSessions = <String>[
      for (final task in tasks?.tasks ?? <OrbTask>[])
        if (task.orb == id && task.session.isNotEmpty) task.session,
    ];
    // De-duplicated (live first): a session both live and dispatched is one
    // row; a task record of a session the service no longer lists is the
    // `dead` row below.
    final seen = <String>{};
    final candidates = <String>[
      for (final candidate in [...live, ...taskSessions])
        if (seen.add(candidate)) candidate,
    ];
    // The state word's active fact, read once for the whole list (the
    // composite merges the host and every orb's active ids; a degraded orb
    // contributes none — the same pass the home-list rows read).
    final active = await _activeIdsOf(service);
    for (final candidate in candidates) {
      rows.add(await _orbSessionRow(service, candidate, active));
    }
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'sessions': [for (final row in rows) row.toJson()],
      }),
    );
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
    await response.close();
    return;
  }
  await response.close();
}

/// The service's active-session set, degrading to empty on a failed read
/// (the composite's own posture for a degraded orb: it contributes no ids
/// for this pass — the state word then falls back to the detail's outcome,
/// never to a wrong "running").
Future<Set<String>> _activeIdsOf(OpencodeService service) async {
  try {
    return await service.activeSessionIds();
  } on OpencodeServiceError {
    return const <String>{};
  }
}

/// One row of the per-orb session list (issue #722): [id]'s state, turn
/// count, and token usage, read through the composite (the per-session
/// reads route by the session id). The state word: `dead` on a 404 (the
/// service no longer has the session); `running` while the service lists
/// it active; `settled` when its detail carries an outcome; `idle`
/// otherwise. A detail read that fails for any other reason degrades the
/// row to its list facts (the active membership decides `running` vs
/// `idle`, the usage and turns read as zero) — the degraded-orb posture,
/// per session, never the whole read.
Future<OrbSessionRow> _orbSessionRow(
  OpencodeService service,
  String id,
  Set<String> active,
) async {
  SessionDetail? detail;
  var dead = false;
  try {
    detail = await service.getDetail(id);
  } on OpencodeServiceError catch (e) {
    if (e.statusCode == HttpStatus.notFound) {
      dead = true;
    }
    // Any other failure: the row degrades to its list facts below.
  }
  if (dead) {
    return OrbSessionRow(
      session: id,
      state: 'dead',
      turns: 0,
      tokens: const OrbSessionTokens(input: 0, output: 0, reasoning: 0),
    );
  }
  final state = active.contains(id)
      ? 'running'
      : (detail?.outcome != null ? 'settled' : 'idle');
  final turns = await _turnCountOf(service, id);
  final tokens = detail?.tokens;
  return OrbSessionRow(
    session: id,
    state: state,
    turns: turns,
    tokens: OrbSessionTokens(
      input: tokens?.input ?? 0,
      output: tokens?.output ?? 0,
      reasoning: tokens?.reasoning ?? 0,
    ),
  );
}

/// The turn count of session [id] (issue #722): the `idle` markers its
/// history holds (each closes a turn — the marker the turn's end writes),
/// plus one while the history ends on an open turn (a prompt after the
/// newest marker: the turn the session is running now, or one queued behind
/// it). A history that cannot be read counts zero — "cannot conclude",
/// never a guessed number.
Future<int> _turnCountOf(OpencodeService service, String id) async {
  final List<SessionMessage> history;
  try {
    history = await service.getMessages(id);
  } on OpencodeServiceError {
    return 0;
  }
  var closed = 0;
  var open = false;
  for (final message in history) {
    if (message.role == 'idle') {
      closed++;
      open = false;
    } else if (message.role == 'user' || message.role == 'synthetic') {
      open = true;
    }
  }
  return closed + (open ? 1 : 0);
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
  try {
    await orbs.delete(id, force: force);
    response.statusCode = HttpStatus.noContent;
  } on OrbDeletionRefusedError catch (e) {
    response.statusCode = HttpStatus.conflict;
    response.write(
      jsonEncode({
        'error': 'deletion_refused',
        'id': e.id,
        'reasons': e.guard.reasons,
        'dirty': e.guard.dirty,
        'unpushedCount': e.guard.unpushedCount,
      }),
    );
  } on OrbNotFoundError {
    await _notFound(response);
    return;
  } on OrbOrphanNotFoundError {
    await _notFound(response);
    return;
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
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
/// `session_move_failed`; a service error the [_serviceError] mapping; a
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
  try {
    switch (action) {
      case 'stop':
        await orbs.stop(id);
        response.statusCode = HttpStatus.noContent;
        break;
      case 'wake':
        final record = await orbs.wake(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode(record.toJson()));
        break;
      case 'update':
        final updated = await orbs.update(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode(updated.toJson()));
        break;
      case 'export':
        final path = await orbs.export(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode({'path': path}));
        break;
      case 'fresh-state':
        // The broken orb's start-with-fresh-state (issue #102, spec
        // §9.4): the full wake over a recreated state dir; the error
        // mapping is the wake's.
        final fresh = await orbs.startWithFreshState(id);
        response.statusCode = HttpStatus.ok;
        response.write(jsonEncode(fresh.toJson()));
        break;
      default: // 'sessions'
        final session = await orbs.createSessionOnOrb(id);
        response.statusCode = HttpStatus.created;
        response.write(jsonEncode(session.toJson()));
    }
  } on OrbNotFoundError {
    await _notFound(response);
    return;
  } on OrbRefusalError catch (e) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': e.code, 'details': e.message}));
  } on OrbBootError catch (e) {
    response.statusCode = HttpStatus.badGateway;
    response.write(
      jsonEncode({
        'error': 'orb_boot_failed',
        'details': e.detail,
        'logTail': e.logTail,
      }),
    );
  } on OrbSessionsUnavailableError {
    _unavailable(response);
    return;
  } on OrbSessionMoveError catch (e) {
    response.statusCode = HttpStatus.badGateway;
    response.write(
      jsonEncode({
        'error': 'session_move_failed',
        'session': e.session,
        'details': e.detail,
      }),
    );
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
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
