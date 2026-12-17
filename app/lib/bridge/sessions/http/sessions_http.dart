/// The sessions domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #457, ADR-0010): the routes, request handlers, and path definitions
/// of the sessions endpoints (spec section 5) and the structured view's `/`
/// command menu (issue #46) live together in the domain's own HTTP module —
/// the route and what it serves live together. The composition root (the
/// bridge's start wiring) splices this table into the dispatch order; the
/// order is pinned by the route shape test and is unchanged by the move.
library;

import 'dart:convert';
import 'dart:io';

import '../../core/http/router.dart';
import '../../core/opencode/opencode_service.dart';
import '../../docker/docker_repository_contract.dart';
import '../../events/bridge_event.dart';
import '../../events/event_publisher.dart';
import '../../core/host_paths.dart';
import '../../orb/orb_move_contract.dart';
import '../../../sessions/model/command.dart';
import '../../../sessions/model/permission.dart';
import '../../../sessions/model/question.dart';
import '../session_lifecycle.dart';
import '../sessions_repository.dart';

/// The home-list endpoint (spec section 5, endpoint 1).
const String sessionsPath = '/api/sessions';

/// The project list endpoint (spec section 5, fill-in †): feeds the
/// new-session project picker.
const String projectsPath = '/api/projects';

// The structured view's `/` command menu, global commands (issue #46).
// Each reads the shared service directly through the sessions repository's
// seam (the [SessionsRepository.service]); the service is the single source
// of truth, so the effect is reflected live in any attached TUI.

/// The account's usage limits (the service's
/// `GET /api/experimental/usage/limits`).
const String usagePath = '/api/usage';

/// The MCP servers (the service's `GET /api/mcp`).
const String mcpsPath = '/api/mcp';

/// The integrations (the service's `GET /api/integration`); the OAuth
/// connect is `POST /api/integrations/{id}/connect`.
const String integrationsPath = '/api/integrations';

/// The service's info (the service's `GET /api/info`).
const String statusPath = '/api/status';

/// Pair a device (the service's `POST /api/pair`).
const String pairPath = '/api/pair';

/// Reload the service's configuration (the service's
/// `POST /api/location/reload`).
const String reloadPath = '/api/reload';

/// The worktrees (the service's `GET /api/worktree?projectID=…`, the
/// project resolved from the `sessionID` query on the service).
const String worktreesPath = '/api/worktrees';

/// The plugins (the service's `GET /api/plugin`).
const String pluginsPath = '/api/plugins';

/// The sessions domain's route table (v1.0.0, ticket #457): the home-list and
/// project reads, the create, the structured-view reads and writes (detail,
/// messages, permissions, questions), and the structured view's `/` command
/// menu (its global commands, the per-session commands, and the command
/// catch-all), in dispatch order. Built over the domain's live components —
/// the [SessionsRepository] (`null` when this machine has no shared opencode
/// service, in which case the endpoints report `opencode_unavailable`), the
/// events domain's [EventPublisher] contract (ticket #458, ADR-0010: the
/// delete and order routes emit their bridge-native events onto it — the
/// composition root wires the unified event hub in, the sessions domain
/// publishes, it never reaches the hub's implementation), the orbs service
/// (the move-to-orb route), and the [SessionLifecycle] (the cancel command's
/// outcome decision) — so a wiring change is visible to a running bridge
/// without re-building the table.
///
/// The command catch-all (the per-session command menu, which answers every
/// method) is the table's last entry, so it stays the dispatch order's final
/// fallthrough — the invariant the route shape test pins.
RouteTable sessionsRouteTable(
  SessionsRepository? sessions,
  EventPublisher? events,
  OrbMoveContract? orbs,
  SessionLifecycle? lifecycle,
) => RouteTable([
  // The home-list endpoint (spec section 5, endpoint 1).
  RouteEntry.fixed(
    'GET',
    sessionsPath,
    (request) => _listSessions(request, sessions),
  ),
  // The project list endpoint (spec section 5, fill-in †): feeds the
  // new-session project picker.
  RouteEntry.fixed(
    'GET',
    projectsPath,
    (request) => _listProjects(request, sessions),
  ),
  // The structured view's `/` command menu, global commands (issue #46),
  // before the session matchers (a bare list path would otherwise read as a
  // session id to them).
  RouteEntry.fixed(
    'GET',
    usagePath,
    (request) => _commandPayload(
      request,
      sessions,
      (s) => s.service.read(OpencodeRead.usageLimits),
    ),
  ),
  RouteEntry.fixed(
    'GET',
    mcpsPath,
    (request) => _commandPayload(
      request,
      sessions,
      (s) => s.service.read(OpencodeRead.mcpServers),
    ),
  ),
  RouteEntry.fixed(
    'GET',
    integrationsPath,
    (request) => _commandPayload(
      request,
      sessions,
      (s) => s.service.read(OpencodeRead.integrations),
    ),
  ),
  // The integration's OAuth connect (`/api/integrations/{id}/connect`).
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _integrationConnectIn(uri.path),
    handler: (request, params) =>
        _commandConnect(request, params as String, sessions),
  ),
  RouteEntry.fixed(
    'GET',
    statusPath,
    (request) => _commandPayload(
      request,
      sessions,
      (s) => s.service.read(OpencodeRead.serviceInfo),
    ),
  ),
  RouteEntry.fixed(
    'POST',
    pairPath,
    (request) => _commandPayload(
      request,
      sessions,
      (s) => s.service.read(OpencodeRead.pairing),
    ),
  ),
  RouteEntry.fixed(
    'POST',
    reloadPath,
    (request) => _commandReload(request, sessions),
  ),
  RouteEntry.fixed(
    'GET',
    worktreesPath,
    (request) => _commandWorktrees(request, sessions),
  ),
  RouteEntry.fixed(
    'GET',
    pluginsPath,
    (request) => _commandPayload(
      request,
      sessions,
      (s) => s.service.read(OpencodeRead.plugins),
    ),
  ),
  RouteEntry.fixed(
    'POST',
    sessionsPath,
    (request) => _createSession(request, sessions),
  ),
  // The structured-view reads (spec section 5, endpoint 5): the session's
  // detail (`GET /api/sessions/{id}`).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _sessionIdIn(uri.path),
    handler: (request, params) => _detail(request, params as String, sessions),
  ),
  // The paged history read (issue #124), before the plain `/messages`
  // read (the two paths are distinct, but the page path must not fall
  // through to it).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _messagesPageSessionIn(uri.path),
    handler: (request, params) =>
        _messagesPage(request, params as String, sessions),
  ),
  // The messages read/write pair (`/api/sessions/{id}/messages`): GET
  // reads, POST prompts.
  RouteEntry(
    methods: {'GET', 'POST'},
    match: (uri) => _messagesSessionIn(uri.path),
    handler: (request, params) {
      final id = params as String;
      return request.method == 'GET'
          ? _messages(request, id, sessions)
          : _prompt(request, id, sessions);
    },
  ),
  // The session's pending permission requests
  // (`GET /api/sessions/{id}/permissions`).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _permissionsSessionIn(uri.path),
    handler: (request, params) =>
        _permissions(request, params as String, sessions),
  ),
  // Endpoint 9: the permission reply
  // (`POST /api/sessions/{id}/permissions/{requestID}/reply`).
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _permissionReplyIn(uri.path),
    handler: (request, params) {
      final (id, requestID) = params! as (String, String);
      return _permissionReply(request, id, requestID, sessions);
    },
  ),
  // The structured-view question forms (issue #50), before the command
  // menu's fallthrough so the subpath wins.
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _questionsSessionIn(uri.path),
    handler: (request, params) =>
        _questions(request, params as String, sessions),
  ),
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _questionAnswerIn(uri.path),
    handler: (request, params) {
      final (id, questionID) = params! as (String, String);
      return _questionAnswer(request, id, questionID, sessions);
    },
  ),
  RouteEntry(
    methods: {'DELETE'},
    match: (uri) => _questionDismissIn(uri.path),
    handler: (request, params) {
      final (id, questionID) = params! as (String, String);
      return _questionDismiss(request, id, questionID, sessions);
    },
  ),
  // Endpoint 4: the session deletion (`DELETE /api/sessions/{id}`).
  RouteEntry(
    methods: {'DELETE'},
    match: (uri) => _sessionIdIn(uri.path),
    handler: (request, params) =>
        _deleteSession(request, params as String, sessions, events),
  ),
  // The host→orb session move (issue #97), before the command-menu
  // fallthrough (its subpath would otherwise read as a `/` command to it).
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _moveToOrbIn(uri.path),
    handler: (request, params) =>
        _handleMoveToOrb(request, params as String, sessions, orbs),
  ),
  // The session order (issue #237), before the command-menu fallthrough.
  RouteEntry(
    methods: {'PATCH'},
    match: (uri) => _sessionOrderIn(uri.path),
    handler: (request, params) =>
        _handleSessionOrder(request, params as String, sessions, events),
  ),
  // The structured view's `/` command menu, per-session commands (issue
  // #46), after the endpoint 5–9 matchers (which own messages/permissions)
  // and the single-segment detail/delete matcher, so their subpaths win.
  // It answers every method (no [RouteEntry.methods]): the subpath is the
  // command and the handler decides the verb from the method.
  RouteEntry(
    match: (uri) => _sessionCommandIn(uri.path),
    handler: (request, params) {
      final (id, sub) = params! as (String, String);
      return _handleCommand(request, id, sub, sessions, lifecycle);
    },
  ),
]);

/// The single session id in a `DELETE` path, or `null` when the path is
/// not `api/sessions/{id}` (exactly one segment, so it falls through to
/// the 404).
String? _sessionIdIn(String path) {
  if (path.length <= sessionsPath.length) return null;
  final rest = path.substring(sessionsPath.length + 1);
  if (rest.isEmpty || rest.contains('/')) return null;
  return Uri.decodeComponent(rest);
}

/// The single session id in a messages path, or `null` when [path] is not
/// `api/sessions/{id}/messages` (endpoint 6 read, endpoint 7 write).
String? _messagesSessionIn(String path) {
  const prefix = '/api/sessions/';
  const suffix = '/messages';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The single session id in a paged-messages path, or `null` when [path] is
/// not `api/sessions/{id}/messages/page` (issue #124's bounded read).
String? _messagesPageSessionIn(String path) {
  const prefix = '/api/sessions/';
  const suffix = '/messages/page';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The single session id in a permissions path, or `null` when [path] is not
/// `api/sessions/{id}/permissions` (endpoint 8).
String? _permissionsSessionIn(String path) {
  const prefix = '/api/sessions/';
  const suffix = '/permissions';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The (session id, request id) in a permission-reply path, or `null` when
/// [path] is not `api/sessions/{id}/permissions/{requestID}/reply`
/// (endpoint 9).
(String, String)? _permissionReplyIn(String path) {
  const prefix = '/api/sessions/';
  const mid = '/permissions/';
  const suffix = '/reply';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final rest = path.substring(prefix.length, path.length - suffix.length);
  final i = rest.indexOf(mid);
  if (i < 0) return null;
  final id = rest.substring(0, i);
  final requestID = rest.substring(i + mid.length);
  if (id.isEmpty ||
      id.contains('/') ||
      requestID.isEmpty ||
      requestID.contains('/')) {
    return null;
  }
  return (Uri.decodeComponent(id), Uri.decodeComponent(requestID));
}

/// The single session id in a questions path, or `null` when [path] is not
/// `api/sessions/{id}/questions` (issue #50).
String? _questionsSessionIn(String path) {
  const prefix = '/api/sessions/';
  const suffix = '/questions';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The (session id, question id) in a question-answer path, or `null` when
/// [path] is not `api/sessions/{id}/questions/{questionID}/answer`
/// (issue #50).
(String, String)? _questionAnswerIn(String path) {
  const prefix = '/api/sessions/';
  const mid = '/questions/';
  const suffix = '/answer';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final rest = path.substring(prefix.length, path.length - suffix.length);
  final i = rest.indexOf(mid);
  if (i < 0) return null;
  final id = rest.substring(0, i);
  final questionID = rest.substring(i + mid.length);
  if (id.isEmpty ||
      id.contains('/') ||
      questionID.isEmpty ||
      questionID.contains('/')) {
    return null;
  }
  return (Uri.decodeComponent(id), Uri.decodeComponent(questionID));
}

/// The (session id, question id) in a question-dismiss path, or `null` when
/// [path] is not `api/sessions/{id}/questions/{questionID}` (issue #50;
/// exactly two segments, so the answer subpath falls through).
(String, String)? _questionDismissIn(String path) {
  const prefix = '/api/sessions/';
  const mid = '/questions/';
  if (!path.startsWith(prefix)) return null;
  final rest = path.substring(prefix.length);
  final i = rest.indexOf(mid);
  if (i < 0) return null;
  final id = rest.substring(0, i);
  final questionID = rest.substring(i + mid.length);
  if (id.isEmpty ||
      id.contains('/') ||
      questionID.isEmpty ||
      questionID.contains('/')) {
    return null;
  }
  return (Uri.decodeComponent(id), Uri.decodeComponent(questionID));
}

/// The (session id, subpath) in a command-menu path (issue #46), or
/// `null` when [path] is not `api/sessions/{id}/…` with a non-empty
/// subpath (so it falls through to the 404).
(String, String)? _sessionCommandIn(String path) {
  const prefix = '/api/sessions/';
  if (!path.startsWith(prefix)) return null;
  final rest = path.substring(prefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0) return null;
  final id = rest.substring(0, slash);
  final sub = rest.substring(slash + 1);
  if (sub.isEmpty || sub.contains('//')) return null;
  return (Uri.decodeComponent(id), sub);
}

/// The session id in a session-order path (issue #237), or `null` when
/// [path] is not `api/sessions/{id}/order`.
String? _sessionOrderIn(String path) {
  const prefix = '/api/sessions/';
  const suffix = '/order';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The (integration id) in a connect path, or `null` when [path] is not
/// `api/integrations/{id}/connect` (the `/` command menu's `/connect`).
String? _integrationConnectIn(String path) {
  const prefix = '/api/integrations/';
  const suffix = '/connect';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The session id in a move-to-orb path `/api/sessions/{id}/move-to-orb`
/// (issue #97), or `null` when [path] is not one (the body carries the
/// target orb name).
String? _moveToOrbIn(String path) {
  const prefix = '/api/sessions/';
  const suffix = '/move-to-orb';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  if (id.isEmpty || id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

Future<void> _listSessions(
  HttpRequest request,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final rows = await sessions.list();
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final s in rows) s.toJson()]));
  } on OpencodeServiceError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'opencode_unreachable'}));
  }
  await response.close();
}

/// The project list (spec section 5, fill-in †): the picker's rows,
/// id + display name + canonical directory. Read directly on the seam
/// (the backend's [SessionsRepository.service]) — the backend keeps only its
/// deep core.
Future<void> _listProjects(
  HttpRequest request,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final projects = await sessions.service.projects();
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode([
        for (final p in projects)
          {'id': p.id, 'name': p.name, 'canonical': p.canonical},
      ]),
    );
  } on OpencodeServiceError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'opencode_unreachable'}));
  }
  await response.close();
}

/// Endpoint 5 (spec section 5): the session's detail — state plus costs and
/// token usage. Unknown session is a 404; a service failure is a 502.
Future<void> _detail(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    // Issue #124: the view's detail read carries the session's live
    // Active fact alongside the service's detail.
    final detail = await sessions.detailWithActive(id);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(detail.toJson()));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// Endpoint 6 (spec section 5): the session's history as structured-view
/// messages (with the tools in flight). Unknown session is a 404; a service
/// failure is a 502.
Future<void> _messages(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final messages = await sessions.service.getMessages(id);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final m in messages) m.toJson()]));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The paged history read (issue #124): one newest-first page of the
/// session's history (`?limit=…&cursor=…`), returned as
/// `{"messages": [...], "cursor": …}`. The page is chronological within
/// itself; `cursor` is the handle to the next (older) page, or `null` at the
/// oldest. Unknown session is a 404; a service failure is a 502.
Future<void> _messagesPage(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final query = request.uri.queryParameters;
    final limit = int.tryParse(query['limit'] ?? '') ?? 50;
    final cursor = query['cursor'];
    final page = await sessions.service.getMessagesPage(
      id,
      limit: limit,
      cursor: cursor,
    );
    response.statusCode = HttpStatus.ok;
    response.write(
      jsonEncode({
        'messages': [for (final m in page.messages) m.toJson()],
        'cursor': page.nextCursor,
      }),
    );
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// Endpoint 7 (spec section 5): send a prompt. The body is `{"text": "…"}`;
/// anything else is a 400. The prompt is enabled at any time — the service
/// queues a mid-turn prompt (`delivery: steer`). Unknown session is a 404;
/// a service failure is a 502.
Future<void> _prompt(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  String? text;
  List<Map<String, Object?>>? files;
  List<Map<String, Object?>>? skills;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      text = decoded['text'] as String?;
      files = _attachmentList(decoded['files']);
      skills = _attachmentList(decoded['skills']);
    }
  } catch (_) {
    text = null; // A non-JSON body or a malformed attachment array is an
    // invalid body.
  }
  if (text == null || text.trim().isEmpty) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  try {
    await sessions.service.prompt(id, text, files: files, skills: skills);
    response.statusCode = HttpStatus.accepted;
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// Endpoint 8 (spec section 5): the session's pending permission requests.
/// Unknown session is a 404; a service failure is a 502.
Future<void> _permissions(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final requests = await sessions.service.pendingPermissions(id);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final r in requests) r.toJson()]));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// Endpoint 9 (spec section 5): reply to a pending permission request. The
/// body is `{"reply": "once"|"always"|"reject"}`; anything else is a 400.
/// An unknown session or request is a 404; a service failure is a 502.
Future<void> _permissionReply(
  HttpRequest request,
  String id,
  String requestID,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  PermissionReply? reply;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    final decision = decoded is Map<String, Object?> ? decoded['reply'] : null;
    reply = PermissionReply.fromWire(decision); // throws on an unknown value
  } catch (_) {
    reply = null; // A non-JSON body or unknown decision is invalid.
  }
  if (reply == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  try {
    await sessions.service.replyPermission(id, requestID, reply);
    response.statusCode = HttpStatus.noContent;
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The session's pending question forms (issue #50): the agent's `question`
/// tool, flattened to the [QuestionForm] contract (no `q0`/`q1` keys).
/// Unknown session is a 404; a service failure is a 502.
Future<void> _questions(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final forms = await sessions.service.pendingQuestions(id);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final f in forms) f.toJson()]));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// Submit the answers to a pending question form (issue #50). The body is
/// `{"answers": [[...], [...]]}` — one entry per question, in the form's
/// field order — or a bare `[[...], [...]]`; anything else is a 400. An
/// unknown session or form is a 404; a service failure is a 502.
Future<void> _questionAnswer(
  HttpRequest request,
  String id,
  String questionID,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  final answers = await _answersBody(request);
  if (answers == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  try {
    await sessions.service.answerQuestion(id, questionID, answers);
    response.statusCode = HttpStatus.noContent;
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// Dismiss a pending question form (issue #50): the agent continues without
/// an answer. An unknown session or form is a 404; a service failure is a
/// 502.
Future<void> _questionDismiss(
  HttpRequest request,
  String id,
  String questionID,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    await sessions.service.dismissQuestion(id, questionID);
    response.statusCode = HttpStatus.noContent;
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The `/` command menu's global commands (issue #46): a service endpoint
/// that returns its decoded JSON as a string, which the bridge writes as a
/// JSON string (the client decodes it back to the string and displays or
/// re-parses it). Unknown session is n/a; a service failure is a 502.
Future<void> _commandPayload(
  HttpRequest request,
  SessionsRepository? sessions,
  Future<String> Function(SessionsRepository) call,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    final data = await call(sessions);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(data));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The `/` command menu's `reload` (issue #46): the service's
/// `POST /api/location/reload`.
Future<void> _commandReload(
  HttpRequest request,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    await sessions.service.reload();
    response.statusCode = HttpStatus.noContent;
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The `/` command menu's `/connect` (issue #46): start an integration's
/// OAuth flow. The body is `{"methodID": "…"}` (the integration's method,
/// from the service's integration list); anything else is a 400. The
/// response is the service's decoded JSON (the flow's URL, when the
/// service hands one out).
Future<void> _commandConnect(
  HttpRequest request,
  String integrationId,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  final methodId = _stringField(await _jsonBody(request), 'methodID');
  if (methodId == null || methodId.isEmpty) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  try {
    final data = await sessions.service.connectIntegration(
      integrationId,
      methodId,
    );
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(data));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The `/` command menu's `/worktrees` (issue #46): the open session's
/// project's worktrees; the service resolves the project from the
/// `sessionID` query. A missing id is a 400; a service failure is a 502.
Future<void> _commandWorktrees(
  HttpRequest request,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  final sessionId = request.uri.queryParameters['sessionID'];
  if (sessionId == null || sessionId.isEmpty) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_request'}));
    await response.close();
    return;
  }
  try {
    final data = await sessions.service.read(
      OpencodeRead.projectWorktrees,
      sessionId: sessionId,
    );
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(data));
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
  }
  await response.close();
}

/// The structured view's `/` command menu, per-session commands (issue
/// #46): each reads the shared-service command endpoint directly through
/// the backend's seam (the [SessionsRepository.service]). The service is the
/// single source of truth, so the effect is reflected live in any attached
/// TUI. Unknown session is a 404; a service failure is a 502 (the
/// [_serviceError] mapping).
Future<void> _handleCommand(
  HttpRequest request,
  String id,
  String sub,
  SessionsRepository? sessions,
  SessionLifecycle? lifecycle,
) async {
  final response = request.response;
  if (sessions == null || lifecycle == null) {
    _unavailable(response);
    return;
  }
  final method = request.method;
  final parts = sub.split('/');
  Map<String, Object?>? body;
  if (method != 'GET') {
    body = await _jsonBody(request);
  }
  try {
    switch ((method, parts)) {
      case ('GET', ['commands']):
        final commands = await sessions.service.listCommands(id);
        await _jsonOk(
          response,
          jsonEncode([for (final c in commands) c.toJson()]),
        );
        return;
      case ('POST', ['commands', final name]):
        await sessions.service.runCommand(
          id,
          name,
          _stringField(body, 'text') ?? '',
        );
        await _jsonAccepted(response);
        return;
      case ('GET', ['models']):
        final models = await sessions.service.listModels();
        await _jsonOk(
          response,
          jsonEncode([for (final m in models) m.toJson()]),
        );
        return;
      case ('GET', ['model']):
        final model = await sessions.service.currentModel(id);
        await _jsonOk(response, jsonEncode({'model': model?.toJson()}));
        return;
      case ('POST', ['models']):
        final model = _modelRef(body);
        if (model == null) {
          await _invalidBody(response);
          return;
        }
        await sessions.service.setModel(id, model);
        await _noContent(response);
        return;
      case ('GET', ['agents']):
        final agents = await sessions.service.listAgents();
        await _jsonOk(
          response,
          jsonEncode([for (final a in agents) a.toJson()]),
        );
        return;
      case ('POST', ['agents']):
        final agent = _stringField(body, 'agent');
        if (agent == null || agent.isEmpty) {
          await _invalidBody(response);
          return;
        }
        await sessions.service.setAgent(id, agent);
        await _noContent(response);
        return;
      case ('GET', ['skills']):
        final skills = await sessions.service.listSkills(id);
        await _jsonOk(
          response,
          jsonEncode([for (final s in skills) s.toJson()]),
        );
        return;
      case ('GET', ['files']):
        // The `@` mention menu's file rows (issue #58): the service's
        // file search re-queried per typed token. The token is the
        // `query` param (the TUI re-queries on every keystroke).
        final query = request.uri.queryParameters['query'] ?? '';
        final files = await sessions.service.findFiles(id, query);
        await _jsonOk(response, jsonEncode(files));
        return;
      case ('POST', ['skills', final skillId]):
        await sessions.service.activateSkill(id, skillId);
        await _noContent(response);
        return;
      case ('POST', ['compact']):
        await sessions.service.compact(id);
        await _noContent(response);
        return;
      case ('POST', ['undo']):
        await sessions.service.undo(id);
        await _noContent(response);
        return;
      case ('POST', ['cancel']):
        // The cancel's outcome decision (issue #251, C1) is the
        // session-lifecycle module's: it snapshots the turn state, runs the
        // service cancel, and — for a running turn — emits
        // `session.turn.cancelled` with the in-flight message id. This route
        // contains no outcome decision: it calls the module and translates
        // the decision/errors into the same status codes as before.
        await lifecycle.cancel(id);
        await _noContent(response);
        return;
      case ('POST', ['redo']):
        await sessions.service.redo(id);
        await _noContent(response);
        return;
      case ('POST', ['fork']):
        final forked = await sessions.service.fork(id);
        await _jsonOk(response, jsonEncode({'id': forked}));
        return;
      case ('POST', ['rename']):
        final title = _stringField(body, 'title');
        if (title == null || title.trim().isEmpty) {
          await _invalidBody(response);
          return;
        }
        await sessions.service.rename(id, title);
        await _noContent(response);
        return;
      case ('GET', ['export']):
        final data = await sessions.service.read(
          OpencodeRead.exportTranscript,
          sessionId: id,
        );
        await _jsonOk(response, jsonEncode(data));
        return;
      case ('POST', ['move']):
        final directory = _stringField(body, 'directory');
        if (directory == null || directory.trim().isEmpty) {
          await _invalidBody(response);
          return;
        }
        await sessions.service.move(id, directory);
        await _noContent(response);
        return;
      case ('POST', ['btw']):
        final prompt = _stringField(body, 'prompt');
        if (prompt == null || prompt.trim().isEmpty) {
          await _invalidBody(response);
          return;
        }
        final answer = await sessions.service.generate(id, prompt);
        await _jsonOk(response, jsonEncode({'text': answer}));
        return;
      case ('POST', ['archive']):
        // Archive / unarchive (issue #234): the service's single-verb
        // `PATCH`, read directly through the seam like the other
        // per-session commands. The service's `{"archived": bool}` body
        // maps 1:1 from the bridge's command body and answers 204. A
        // missing or non-bool `archived` is a 400; an unknown session is
        // the service's 404 (the _serviceError mapping below).
        final archived = _boolField(body, 'archived');
        if (archived == null) {
          await _invalidBody(response);
          return;
        }
        await sessions.service.archive(id, archived);
        await _noContent(response);
        return;
      case ('GET', ['diff']):
        final data = await sessions.service.read(
          OpencodeRead.fileDiffs,
          sessionId: id,
        );
        await _jsonOk(response, jsonEncode(data));
        return;
      case ('GET', ['stats']):
        final data = await sessions.service.read(
          OpencodeRead.usageStatistics,
          sessionId: id,
        );
        await _jsonOk(response, jsonEncode(data));
        return;
      default:
        await _notFound(response);
    }
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
    await response.close();
  }
}

/// Endpoint 2 (spec section 5, fill-in †): create a session on the shared
/// service, returning the session. The body is `{"project": "<id>"}` or
/// `{"directory": "<absolute path>"}` (issue #54's "New project": the
/// directory is the working directory as-is, and the service auto-creates
/// a project for one it has never seen). The app opens the session's
/// structured view. A body with neither or both is a 400; a directory
/// missing on this host is a 404; a service failure is a 502.
Future<void> _createSession(
  HttpRequest request,
  SessionsRepository? sessions,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  String? project;
  String? directory;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      final p = decoded['project'];
      project = p is String && p.trim().isNotEmpty ? p : null;
      final d = decoded['directory'];
      directory = d is String && isAbsolutePath(d) ? d : null;
    }
  } catch (_) {
    project = null; // A non-JSON body is an invalid body.
    directory = null;
  }
  final byProject = project != null;
  final byDirectory = directory != null;
  if (byProject == byDirectory) {
    // Neither (the legacy absent case) or both at once: an invalid body.
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  try {
    final row = byDirectory
        ? await sessions.createInDirectory(directory)
        : await sessions.create(project!);
    response.statusCode = HttpStatus.created;
    response.write(jsonEncode(row));
  } on OpencodeServiceError catch (e) {
    if (e.statusCode == HttpStatus.notFound) {
      response.statusCode = HttpStatus.notFound;
      response.write(jsonEncode({'error': 'not_found'}));
    } else {
      response.statusCode = HttpStatus.badGateway;
      response.write(jsonEncode({'error': 'opencode_unreachable'}));
    }
  }
  await response.close();
}

Future<void> _deleteSession(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
  EventPublisher? events,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  try {
    // The service deletion and the persistence-record removal in one
    // action (spec section 5, endpoint 4): the service read straight off
    // the seam (the backend's [SessionsRepository.service]).
    await sessions.service.deleteSession(id);
    // Bridge-native `session.closed` (spec §8): every connected app drops the
    // session from its list. Emitted after the delete succeeds.
    events?.emit(
      bridgeEvent(type: BridgeEventType.sessionClosed, data: {'sessionID': id}),
    );
    response.statusCode = HttpStatus.noContent;
  } on OpencodeServiceError catch (e) {
    if (e.statusCode == HttpStatus.notFound) {
      response.statusCode = HttpStatus.notFound;
      response.write(jsonEncode({'error': 'not_found'}));
    } else {
      response.statusCode = HttpStatus.badGateway;
      response.write(jsonEncode({'error': 'opencode_unreachable'}));
    }
  }
  await response.close();
}

/// The session order (issue #237): `PATCH /api/sessions/{id}/order` writes
/// the session's position in the bridge's app-owned order store (the home
/// list's pinned block) and emits the bridge-native
/// `session.order.changed` on the unified stream. The body is
/// `{"position": <num|null>}` — a number pins the session at that
/// position, `null` (or an absent field) clears the pin, and anything else
/// is a 400 `invalid_body`. Unknown session id is a 404 `not_found` (the
/// same "does the service still have this id" check as the reopen guard).
/// On success: 204, no body.
Future<void> _handleSessionOrder(
  HttpRequest request,
  String id,
  SessionsRepository? sessions,
  EventPublisher? events,
) async {
  final response = request.response;
  if (sessions == null) {
    _unavailable(response);
    return;
  }
  final (known, position) = await _orderBody(request);
  if (!known) {
    await _invalidBody(response);
    return;
  }
  try {
    await _orderWrite(response, sessions, events, id, position);
  } on OpencodeServiceError catch (e) {
    _serviceError(response, e);
    await response.close();
  }
}

/// The order body's tri-state: whether the request is well-formed, and the
/// position to write (`null` = clear). The body must be a JSON object whose
/// `position` is absent, `null`, or a number; anything else (a non-object
/// body, a string/bool/object/array position) is malformed.
Future<(bool, num?)> _orderBody(HttpRequest request) async {
  final body = await _jsonBody(request);
  final position = body?['position'];
  if (body == null || (position != null && position is! num)) {
    return (false, null);
  }
  return (true, position as num?);
}

/// The order write: set or clear the session's position in the backend's
/// order store (the store's one write path, issue #271 — the route writes
/// through the backend, never the store it holds), emit
/// `session.order.changed`, answer 204.
Future<void> _orderWrite(
  HttpResponse response,
  SessionsRepository sessions,
  EventPublisher? events,
  String id,
  num? position,
) async {
  if (!await sessions.exists(id)) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
    await response.close();
    return;
  }
  if (position == null) {
    await sessions.clearOrder(id);
  } else {
    await sessions.setOrder(id, position);
  }
  // Bridge-native `session.order.changed` (issue #237): every connected
  // app re-sorts the row on the event, without a refetch. `position` is
  // `null` when the pin was cleared. No durable seq (a bridge-native
  // side-effect, like `session.closed`).
  events?.emit(
    bridgeEvent(
      type: BridgeEventType.sessionOrderChanged,
      data: {'sessionID': id, 'position': position},
    ),
  );
  response.statusCode = HttpStatus.noContent;
  await response.close();
}

/// The host→orb session move (issue #97): one action, entirely through
/// the bridge. The body is `{"orb": "<name>"}`; the target orb is resolved
/// in the session's project — woken when stopped, created (the full
/// spec §2.3 sequence) when absent, otherwise refused — and the session
/// moves onto its workspace. A 204 on the move (a re-run over an already
/// moved session is the 409-idempotent success); the error mapping is the
/// lifecycle actions' plus the create's (a taken name is a 409
/// `name_taken`, a build failure a 502 `docker_build_failed`).
Future<void> _handleMoveToOrb(
  HttpRequest request,
  String session,
  SessionsRepository? sessions,
  OrbMoveContract? orbs,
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
  final orbName = _stringField(body, 'orb');
  if (orbName == null) {
    await _invalidBody(response);
    return;
  }
  try {
    await orbs.moveSessionToOrb(session: session, orbName: orbName);
    response.statusCode = HttpStatus.noContent;
  } on OrbNotFoundError {
    await _notFound(response);
    return;
  } on OrbRefusalError catch (e) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': e.code, 'details': e.message}));
  } on OrbNameTakenError {
    response.statusCode = HttpStatus.conflict;
    response.write(jsonEncode({'error': 'name_taken', 'name': orbName}));
  } on OrbBootError catch (e) {
    response.statusCode = HttpStatus.badGateway;
    response.write(
      jsonEncode({
        'error': 'orb_boot_failed',
        'details': e.detail,
        'logTail': e.logTail,
      }),
    );
  } on OrbImageBuildError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_build_failed'}));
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

void _unavailable(HttpResponse response) {
  response.statusCode = HttpStatus.serviceUnavailable;
  response.write(jsonEncode({'error': 'opencode_unavailable'}));
  response.close();
}

Future<void> _notFound(HttpResponse response) async {
  response.statusCode = HttpStatus.notFound;
  response.write(jsonEncode({'error': 'not_found'}));
  await response.close();
}

Future<void> _invalidBody(HttpResponse response) async {
  response.statusCode = HttpStatus.badRequest;
  response.write(jsonEncode({'error': 'invalid_body'}));
  await response.close();
}

Future<void> _noContent(HttpResponse response) async {
  response.statusCode = HttpStatus.noContent;
  await response.close();
}

Future<void> _jsonOk(HttpResponse response, String json) async {
  response.statusCode = HttpStatus.ok;
  response.write(json);
  await response.close();
}

Future<void> _jsonAccepted(HttpResponse response) async {
  response.statusCode = HttpStatus.accepted;
  await response.close();
}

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

/// A bool field of a command body, or `null` when absent or not a bool
/// (the archive command's `archived` fact, issue #234).
bool? _boolField(Map<String, Object?>? body, String key) {
  final value = body?[key];
  return value is bool ? value : null;
}

/// The `model` field of a set-model body as the service's `Model.Ref`, or
/// `null` when the body carries none.
ModelRef? _modelRef(Map<String, Object?>? body) {
  final model = body?['model'];
  return model is Map<String, Object?> ? ModelRef.fromJson(model) : null;
}

/// A prompt attachment array (`files` / `skills`), or `null` when the
/// field is absent: a JSON array of objects, forwarded to the service
/// as-is. Anything else (a scalar, a non-object entry) throws into the
/// caller's invalid-body path.
List<Map<String, Object?>>? _attachmentList(Object? value) {
  final list = value as List?;
  if (list == null) return null;
  return [for (final item in list) item as Map<String, Object?>];
}

/// The question-answer body, parsed leniently to one entry per question
/// (in the form's field order), each a list of selected option labels (or
/// the typed text). Accepts `{"answers": [[...], ...]}` or a bare
/// `[[...], ...]`, and a bare string entry (a free-text answer); `null`
/// when the body is none of those shapes.
Future<List<List<String>>?> _answersBody(HttpRequest request) async {
  Object? decoded;
  try {
    decoded = jsonDecode(await utf8.decodeStream(request));
  } catch (_) {
    return null;
  }
  final value = decoded is Map<String, Object?> ? decoded['answers'] : decoded;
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

/// No docker CLI on this host (issue #21).
void _dockerUnavailable(HttpResponse response) {
  response.statusCode = HttpStatus.serviceUnavailable;
  response.write(jsonEncode({'error': 'docker_unavailable'}));
  response.close();
}
