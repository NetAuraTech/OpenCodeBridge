import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../sessions/model/command.dart';
import '../../../sessions/model/message.dart';
import '../../../sessions/model/permission.dart';
import '../../../sessions/model/question.dart';
import '../../../sessions/model/session_detail.dart';
import '../../../core/host/host_platform_adapter.dart';
import 'opencode_descriptor_bootstrap.dart';
import 'opencode_service.dart';
import 'opencode_wire_codec.dart';

/// One request the client hands to its [OpencodeHttpTransport] seam
/// (issue #622): the HTTP [method] and [uri], the JSON-encoded [body] for a
/// write (`null` for a read), the service's Basic [auth] header value, and
/// an optional [timeout] after which the request is aborted (the wait-idle
/// long-poll bounds the service's hold client-side).
typedef OpencodeTransportRequest = ({
  String method,
  Uri uri,
  String? body,
  String auth,
  Duration? timeout,
});

/// One reply the client's [OpencodeHttpTransport] seam answers: the HTTP
/// [statusCode] and the raw response [body], plus [timedOut] — `true` when
/// the request's [OpencodeTransportRequest.timeout] aborted it before any
/// reply arrived (only possible when a timeout was given).
typedef OpencodeTransportReply = ({int statusCode, String body, bool timedOut});

/// The client's **internal transport seam** (issue #622, spec #617 F4): the
/// one place a request leaves the client, as an injectable per-request
/// function. It is private to the client's implementation per the design
/// vocabulary — NOT part of the [OpencodeService] interface — so no consumer
/// of the service sees it; its tests inject a fake to exercise endpoint
/// behavior (auth, pagination, the interrupt-route probe, the wait-idle
/// long-poll) without binding a real socket. The default adapter is the
/// service's pooled client (issue #812): one [HttpClient] per service
/// instance, reused across requests, closed only on [OpencodeHttpService
/// .dispose].
typedef OpencodeHttpTransport = Future<OpencodeTransportReply> Function(
  OpencodeTransportRequest request,
);

/// The real [OpencodeService]: HTTP over the shared opencode service, using
/// the service's Basic auth. The bridge holds these credentials and never
/// exposes them (ADR-0001).
///
/// Maps the service's endpoints to the operations the sessions slice
/// needs (spec §5, §6, §7):
/// - `GET /api/session` (cursor-paginated) -> the session list;
/// - `GET /api/project` -> the project list (names + canonical dirs);
/// - `GET /api/session/active` -> the TUI-attached / agent-working set;
/// - `POST /api/session` -> create a session in a project;
/// - `DELETE /api/session/{id}` -> deletion.
///
/// The wire decode of the message / tool / question shapes is the pure
/// [opencode_wire_codec] module (issue #622); every request leaves through
/// the one internal [OpencodeHttpTransport] seam, defaulting to the pooled
/// client — one [HttpClient] per service instance, reused across requests
/// (issue #812: a per-request client exhausted the bridge's
/// file-descriptor budget under reconcile load) and closed only by
/// [dispose].
class OpencodeHttpService implements OpencodeService {
  OpencodeHttpService({
    required Uri baseUrl,
    required String password,
    OpencodeHttpTransport? transport,
    HttpClient? httpClient,
  }) : _base = baseUrl,
       _auth =
           'Basic ${base64Encode(utf8.encode("$kOpencodeBasicUser:$password"))}',
       _injectedTransport = transport,
       _injectedClient = httpClient {
    if (!_base.isScheme('http')) {
      throw ArgumentError('baseUrl must be http, got $_base');
    }
  }

  final Uri _base;
  final String _auth;

  /// The injected transport seam (the tests'), `null` for the default
  /// pooled adapter below.
  final OpencodeHttpTransport? _injectedTransport;

  /// The injected [HttpClient] (a test counting the pool's opens and
  /// closes), `null` for the service-owned client — created lazily on the
  /// first request, never before (issue #812).
  final HttpClient? _injectedClient;
  HttpClient? _ownedClient;
  bool _disposed = false;

  /// The one internal seam (issue #622): the injected transport, else the
  /// service's pooled default (issue #812).
  OpencodeHttpTransport get _transport =>
      _injectedTransport ?? _pooledHttpTransport;

  /// The pooled client (issue #812): the service's ONE [HttpClient],
  /// created on first use and reused by every request — the reconcile load
  /// no longer opens a client (and burns a file descriptor) per request.
  HttpClient get _client => _injectedClient ?? (_ownedClient ??= HttpClient());

  /// The pooled default adapter: the service's one [_client], reused
  /// across requests and never closed per call — the close is the
  /// disposal's (below). A timeout aborts the request and answers
  /// `timedOut: true`; a transport failure is rethrown for the client's
  /// helpers to map to the status-0 [OpencodeServiceError] taxonomy.
  Future<OpencodeTransportReply> _pooledHttpTransport(
    OpencodeTransportRequest request,
  ) async {
    final req = await _client.openUrl(request.method, request.uri);
    req.headers.set(HttpHeaders.authorizationHeader, request.auth);
    final body = request.body;
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(body);
    }
    var timedOut = false;
    final timer = request.timeout == null
        ? null
        : Timer(request.timeout!, () {
            timedOut = true;
            req.abort();
          });
    try {
      final response = await req.close();
      final responseBody = await response.transform(const Utf8Decoder()).join();
      return (
        statusCode: response.statusCode,
        body: responseBody,
        timedOut: false,
      );
    } catch (_) {
      // The abort's error reads as "timed out"; anything else propagates.
      if (timedOut) {
        return (statusCode: 0, body: '', timedOut: true);
      }
      rethrow;
    } finally {
      timer?.cancel();
    }
  }

  /// Closes the service's pooled client (issue #812) — the one place the
  /// [HttpClient] is closed, `force: true` dropping any idle keep-alive
  /// connection still held. Idempotent: a second call is a no-op. An
  /// injected client is closed here too (its lifecycle stays with the
  /// injecter).
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final client = _ownedClient ?? _injectedClient;
    _ownedClient = null;
    client?.close(force: true);
  }

  /// Builds the service client from the shared-service descriptor the opencode
  /// service publishes at `~/.local/state/opencode/service.json` (`url` +
  /// `password`), so a co-resident tool can reach it without config of its own.
  /// The descriptor read/parse is the one descriptor bootstrap (issue #620) —
  /// including the wildcard→loopback connect rule (issue #591). A missing or
  /// malformed descriptor throws [OpencodeServiceError]; callers degrade on it.
  static Future<OpencodeHttpService> fromHost({
    String? statePath,
    HostPlatformAdapter? host,
  }) async {
    final credentials = await readHostOpencodeDescriptor(
      statePath: statePath,
      host: host,
    );
    return OpencodeHttpService(
      baseUrl: Uri.parse(credentials.url),
      password: credentials.password,
    );
  }

  /// A hard cap so a misbehaving cursor can never loop forever.
  static const int _maxPages = 1000;

  @override
  Future<List<OpencodeSession>> listSessions() async {
    final sessions = <OpencodeSession>[];
    String? cursor;
    for (var page = 0; page < _maxPages; page++) {
      final params = <String, String>{'order': 'desc'};
      if (cursor != null) params['cursor'] = cursor;
      final body = await _get(
        _base.replace(path: '/api/session', queryParameters: params),
      );
      sessions.addAll(_sessionsFrom(jsonDecode(body)));
      final next = _nextCursor(jsonDecode(body));
      if (next == null) break;
      cursor = next;
    }
    return sessions;
  }

  @override
  Future<Map<String, String>> projectNames() async {
    final list = await projects();
    return {for (final p in list) p.id: p.name};
  }

  @override
  Future<List<OpencodeProject>> projects() async {
    final body = await _get(_base.replace(path: '/api/project'));
    final decoded = jsonDecode(body);
    final list = decoded is List ? decoded : const <Object?>[];
    return [
      for (final item in list)
        if (item is Map<String, Object?>) _projectFrom(item),
    ].where((p) => p.id.isNotEmpty).toList();
  }

  @override
  Future<OpencodeSession> createSession(
    String projectId, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) async {
    OpencodeProject? project;
    for (final p in await projects()) {
      if (p.id == projectId) {
        project = p;
        break;
      }
    }
    if (project == null) {
      throw const OpencodeServiceError(404, 'no such project');
    }
    final body = await _post(
      _base.replace(path: '/api/session'),
      jsonEncode(
        _createBody(
          project.canonical,
          model: model,
          agent: agent,
          permissions: permissions,
        ),
      ),
    );
    final decoded = jsonDecode(body);
    final outer = decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
    // The service wraps single-object responses in `{ "data": … }` (the same
    // envelope as the list endpoint); unwrap it. The top-level fallback keeps
    // a shape change from degrading to a silently-empty id.
    final data = outer['data'];
    final map = data is Map<String, Object?> ? data : outer;
    return _sessionFrom(map);
  }

  @override
  Future<OpencodeSession> createSessionInDirectory(
    String directory, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) async {
    final body = await _post(
      _base.replace(path: '/api/session'),
      jsonEncode(
        _createBody(
          directory,
          model: model,
          agent: agent,
          permissions: permissions,
        ),
      ),
    );
    final decoded = jsonDecode(body);
    final outer = decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
    // The service wraps single-object responses in `{ "data": … }` (the same
    // envelope as the list endpoint); unwrap it. The top-level fallback keeps
    // a shape change from degrading to a silently-empty id.
    final data = outer['data'];
    final map = data is Map<String, Object?> ? data : outer;
    return _sessionFrom(map);
  }

  /// The `POST /api/session` body for a new session at [directory]. [model]
  /// and [agent], when provided, are applied on creation so the session
  /// carries its model and thinking level (variant) — matching a session
  /// created directly in opencode — instead of starting with no model.
  /// [permissions], when non-empty, are the session's per-session permission
  /// rules applied at creation (the service's `permissions` field, spec
  /// #420): absent/empty sends no key (an ordinary session).
  static Map<String, Object?> _createBody(
    String directory, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) => {
    'location': {'directory': directory},
    if (model != null) 'model': model.toJson(),
    if (agent != null && agent.isNotEmpty) 'agent': agent,
    if (permissions != null && permissions.isNotEmpty)
      'permissions': permissions,
  };

  @override
  Future<Set<String>> activeSessionIds() async {
    final body = await _get(_base.replace(path: '/api/session/active'));
    final decoded = jsonDecode(body);
    final map = decoded is Map<String, Object?> ? decoded : const {};
    final data = map['data'];
    return data is Map<String, Object?>
        ? Set<String>.of(data.keys)
        : <String>{};
  }

  @override
  Future<void> deleteSession(String id) async {
    try {
      final reply = await _transport((
        method: 'DELETE',
        uri: _base.replace(path: '/api/session/${Uri.encodeComponent(id)}'),
        body: null,
        auth: _auth,
        timeout: null,
      ));
      if (reply.statusCode != HttpStatus.noContent &&
          reply.statusCode != HttpStatus.ok) {
        throw OpencodeServiceError(
          reply.statusCode,
          'delete of $id was not accepted',
        );
      }
    } on OpencodeServiceError {
      rethrow;
    } catch (error) {
      throw OpencodeServiceError(0, '$error');
    }
  }

  /// Endpoint 5 (spec §5): the session's detail — state plus costs and token
  /// usage. The service's `Session.Info` flattens to the bridge contract.
  @override
  Future<SessionDetail> getDetail(String id) async {
    final body = await _get(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}'),
    );
    final outer = jsonDecode(body);
    final data = outer is Map<String, Object?> ? outer['data'] : null;
    final map = data is Map<String, Object?> ? data : const <String, Object?>{};
    final title = map['title'] is String ? map['title'] as String : null;
    final outcome = map['outcome'] is String ? map['outcome'] as String : null;
    final model = map['model'] is Map<String, Object?>
        ? map['model'] as Map<String, Object?>
        : null;
    return SessionDetail(
      id: map['id'] as String? ?? '',
      title: title ?? '',
      location: _nestedString(map, 'location', 'directory'),
      cost: (map['cost'] as num?)?.toDouble() ?? 0,
      tokens: TokenUsage.fromEventTokens(map['tokens']),
      outcome: outcome,
      contextLimit: await _contextLimitFor(model),
      model: model == null ? null : ModelRef.fromJson(model),
      agent: map['agent'] is String ? map['agent'] as String : null,
    );
  }

  /// The light identity read (issue #272): the same `GET /api/session/{id}`
  /// the detail answers from, without composing the detail — the costs, the
  /// token usage, and the model registry's context limit are not fetched.
  /// One request: the pin write's existence check (the [OpencodeService.probe]
  /// the backend's `exists` composes) no longer walks the paginated session
  /// list. An unknown id answers the service's 404, like [getDetail].
  @override
  Future<OpencodeSession> probe(String id) async {
    final map = await _sessionData(id);
    return OpencodeSession(
      id: map['id'] is String ? map['id'] as String : id,
      title: map['title'] is String ? map['title'] as String : '',
      projectId: map['projectID'] is String ? map['projectID'] as String : '',
      created: _nestedInt(map, 'time', 'created'),
      location: _nestedString(map, 'location', 'directory'),
      archived: _archivedFrom(map),
    );
  }

  /// The session's **per-session permission rules** as the service reports
  /// them (the `Session.Info.permissions` of the same `GET /api/session/{id}`
  /// the [probe] answers from — one request, the session's `data` map): an
  /// absent or `null` field answers an empty list (an ordinary session). A
  /// non-2xx (the service's 404 for an unknown session) propagates as the
  /// typed [OpencodeServiceError], like the other reads.
  @override
  Future<List<Map<String, Object?>>> sessionPermissions(String id) async {
    final map = await _sessionData(id);
    final raw = map['permissions'];
    final list = raw is List ? raw : const <Object?>[];
    return [
      for (final item in list)
        if (item is Map<String, Object?>) item,
    ];
  }

  /// The model registry's context limits, keyed by model id (and by
  /// `providerID/modelID` when the registry carries a provider), cached for
  /// the life of this service: the registry is static for a running service,
  /// and the detail is the only consumer.
  final Map<String, int> _contextLimits = {};

  /// True once the registry fetch has run (a failed fetch leaves it false so
  /// the next detail retries; the registry is optional, never fatal).
  var _limitsLoaded = false;

  Future<void> _ensureModelLimits() async {
    if (_limitsLoaded) return;
    try {
      final body = await _get(_base.replace(path: '/api/model'));
      final decoded = jsonDecode(body);
      final data = decoded is Map<String, Object?> ? decoded['data'] : null;
      final list = data is List
          ? data
          : decoded is List
          ? decoded
          : const <Object?>[];
      for (final item in list) {
        if (item is! Map<String, Object?>) continue;
        final limit = _nestedInt(item, 'limit', 'context');
        if (limit <= 0) continue;
        final id = item['modelID'] is String
            ? item['modelID'] as String
            : item['id'] is String
            ? item['id'] as String
            : null;
        if (id == null) continue;
        _contextLimits.putIfAbsent(id, () => limit);
        final provider = item['providerID'] is String
            ? item['providerID'] as String
            : null;
        if (provider != null) {
          _contextLimits.putIfAbsent('$provider/$id', () => limit);
        }
      }
      _limitsLoaded = true;
    } catch (_) {
      // The registry is optional: the detail just carries no limit.
    }
  }

  /// The session's model's context window in tokens (the registry's
  /// `limit.context` for its `model.id`, preferring the `model.providerID`
  ///-keyed entry when the registry carries providers), or `null`.
  Future<int?> _contextLimitFor(Map<String, Object?>? model) async {
    final id = model?['id'] is String ? model!['id'] as String : null;
    final provider = model?['providerID'] is String
        ? model!['providerID'] as String
        : null;
    if (id == null) return null;
    await _ensureModelLimits();
    if (provider != null) {
      final keyed = _contextLimits['$provider/$id'];
      if (keyed != null) return keyed;
    }
    return _contextLimits[id];
  }

  /// Endpoint 6 (spec §5): the session's full history as structured-view
  /// messages, oldest first. The history (not the context: after a
  /// compaction the service's `/context` view drops the compacted
  /// messages, which used to wipe the whole screen) — the service
  /// paginates it newest-first by cursor (at most 200 per page), so the
  /// client walks every page and sorts back to chronological.
  /// `user` and `assistant` turns are conversational; `compaction` items
  /// carry the summary the compaction wrote (the structured view renders
  /// them as a divider in the history); `idle` items mark a turn's end (the
  /// turn stats read them as boundaries); the other message kinds (system,
  /// synthetic, shell, …) carry no display content.
  @override
  Future<List<SessionMessage>> getMessages(String id) async {
    const limit = 200;
    final items = <Object?>[];
    String? cursor;
    for (var page = 0; page < _maxPages; page++) {
      final result = await _messagePage(id, limit: limit, cursor: cursor);
      items.addAll(result.items);
      cursor = result.nextCursor;
      if (cursor == null) break;
    }
    items.sort(messageOrder);
    final messages = <SessionMessage>[];
    for (final item in items) {
      if (item is Map<String, Object?>) {
        final message = sessionMessageFromItem(item);
        if (message != null) messages.add(message);
      }
    }
    return messages;
  }

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    final result = await _messagePage(id, limit: limit, cursor: cursor);
    final items = result.items;
    items.sort(messageOrder);
    final messages = <SessionMessage>[];
    for (final item in items) {
      if (item is Map<String, Object?>) {
        final message = sessionMessageFromItem(item);
        if (message != null) messages.add(message);
      }
    }
    return MessagePage(messages: messages, nextCursor: result.nextCursor);
  }

  /// One newest-first page of the session's history: the raw service items
  /// (unsorted, the kinds the structured view renders) and the cursor to the
  /// next (older) page.
  Future<({List<Object?> items, String? nextCursor})> _messagePage(
    String id, {
    required int limit,
    String? cursor,
  }) async {
    final params = <String, String>{'limit': '$limit'};
    if (cursor != null) params['cursor'] = cursor;
    final body = await _get(
      _base.replace(
        path: '/api/session/${Uri.encodeComponent(id)}/message',
        queryParameters: params,
      ),
    );
    final decoded = jsonDecode(body);
    final map = decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
    final data = map['data'];
    final list = data is List ? data : const <Object?>[];
    return (items: list, nextCursor: _nextCursor(decoded));
  }

  /// Endpoint 7 (spec §5): send a prompt. `delivery: steer` is the verified
  /// mid-turn delivery — the service accepts it at any time and runs turns
  /// sequentially. [files] and [skills] are the service's `PromptInput`
  /// attachments (the TUI's `@` file/skill mentions), forwarded as-is in the
  /// same request — the service reads the file content and prepares the
  /// skill text; omitted or empty sends exactly the text, as before.
  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {
    final body = <String, Object?>{'text': text, 'delivery': 'steer'};
    if (files != null && files.isNotEmpty) body['files'] = files;
    if (skills != null && skills.isNotEmpty) body['skills'] = skills;
    await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/prompt'),
      jsonEncode(body),
    );
  }

  /// The session's idle-wait (the service's
  /// `POST /api/experimental/session/{id}/wait`): a long-poll — the service
  /// answers `204` at idle and **holds the request** while a turn runs
  /// (`503` when it can answer running at once), so the hold is bounded
  /// client-side by [timeout]. A timeout (the request aborted) and a `503`
  /// both answer `false` — "still running, ask again later" (the default
  /// seam's contract); only a `204` answers `true`.
  @override
  Future<bool> waitIdle(
    String id, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    try {
      final reply = await _transport((
        method: 'POST',
        uri: _base.replace(
          path: '/api/experimental/session/${Uri.encodeComponent(id)}/wait',
        ),
        body: null,
        auth: _auth,
        timeout: timeout,
      ));
      if (reply.timedOut) return false; // The hold expired: still running.
      if (reply.statusCode == HttpStatus.noContent) return true; // 204
      if (reply.statusCode == HttpStatus.serviceUnavailable) {
        return false; // 503: still running.
      }
      throw OpencodeServiceError(
        reply.statusCode,
        'unexpected idle-wait status',
      );
    } on OpencodeServiceError {
      rethrow;
    } catch (error) {
      throw OpencodeServiceError(0, '$error');
    }
  }

  /// Endpoint 8 (spec §5): the session's pending permission requests. The
  /// service's `Permission.Request` flattens to the bridge contract.
  @override
  Future<List<PermissionRequest>> pendingPermissions(String id) async {
    final body = await _get(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/permission'),
    );
    final outer = jsonDecode(body);
    final map = outer is Map<String, Object?>
        ? outer
        : const <String, Object?>{};
    final data = map['data'];
    final list = data is List ? data : const <Object?>[];
    return [
      for (final item in list)
        if (item is Map<String, Object?>)
          PermissionRequest(
            id: item['id'] as String? ?? '',
            action: item['action'] as String? ?? '',
            resources: _stringList(item['resources']),
          ),
    ];
  }

  /// Endpoint 9 (spec §5): reply to a pending permission request. The bridge
  /// contract's `reply` becomes the service's `decision`.
  @override
  Future<void> replyPermission(
    String id,
    String requestID,
    PermissionReply reply,
  ) async {
    await _post(
      _base.replace(
        path:
            '/api/session/${Uri.encodeComponent(id)}'
            '/permission/${Uri.encodeComponent(requestID)}/reply',
      ),
      jsonEncode({'decision': reply.wire}),
    );
  }

  // The structured view's question forms (issue #50): the agent's `question`
  // tool surfaces its questions as service forms with
  // `metadata.kind == "question"`. The bridge filters those forms, hides the
  // service's internal `q0`/`q1` field keys, and rebuilds them on answer —
  // the app only ever sees per-question answers in the form's field order.

  /// The session's pending question forms: its `GET /api/session/{id}/form`,
  /// filtered to `metadata.kind == "question"` and flattened to the
  /// [QuestionForm] contract (no `q0`/`q1` keys).
  @override
  Future<List<QuestionForm>> pendingQuestions(String id) async {
    final forms = await _questionFormsRaw(id);
    return [for (final form in forms) questionFormFrom(form)];
  }

  /// Submit the answers to a pending question form [formID]. [answers] has one
  /// entry per question, in the form's field order; the bridge re-fetches the
  /// form to recover the field order and types, then rebuilds the service's
  /// `q0`/`q1` `answer` record (the keys never cross the bridge).
  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) async {
    final forms = await _questionFormsRaw(id);
    Map<String, Object?>? form;
    for (final candidate in forms) {
      if (candidate['id'] == formID) {
        form = candidate;
        break;
      }
    }
    if (form == null) {
      throw const OpencodeServiceError(404, 'unknown question form');
    }
    final fields = form['fields'] is List
        ? [
            for (final f in form['fields'] as List)
              if (f is Map<String, Object?>) f,
          ]
        : const <Map<String, Object?>>[];
    await _post(
      _base.replace(
        path:
            '/api/session/${Uri.encodeComponent(id)}'
            '/form/${Uri.encodeComponent(formID)}/reply',
      ),
      jsonEncode({'answer': questionAnswerRecord(fields, answers)}),
    );
  }

  /// Dismiss a pending question form [formID] (the agent continues without an
  /// answer): the service's `DELETE /api/session/{id}/form/{formID}`.
  @override
  Future<void> dismissQuestion(String id, String formID) async {
    await _deleteVoid(
      _base.replace(
        path:
            '/api/session/${Uri.encodeComponent(id)}'
            '/form/${Uri.encodeComponent(formID)}',
      ),
    );
  }

  /// The raw pending question-form maps (the service's `GET /form`, its
  /// `data` envelope, kept to `metadata.kind == "question"`), in service
  /// order. The kind filter is the codec's [isQuestionForm].
  Future<List<Map<String, Object?>>> _questionFormsRaw(String id) async {
    final body = await _get(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/form'),
    );
    final list = _dataList(jsonDecode(body));
    final forms = <Map<String, Object?>>[];
    for (final item in list) {
      if (item is! Map<String, Object?>) continue;
      if (isQuestionForm(item)) forms.add(item);
    }
    return forms;
  }

  // The structured view's `/` command menu (issue #46): the service-backed
  // commands, each a thin mapping over one shared-service endpoint.

  /// The open session's project's custom commands (the service's
  /// `GET /api/command`). The registries resolve against the service's
  /// DEFAULT location — the directory it was started in — not the open
  /// session's working directory, so the read carries the session's
  /// `location.directory` as the deepObject query param (the same mechanism
  /// [findFiles] uses); the service returns that project's commands with no
  /// reload, without changing its global default. An empty directory falls
  /// back to the unscoped GET (the service's default location).
  @override
  Future<List<OpencodeCommand>> listCommands(String id) async {
    final session = await _sessionData(id);
    final directory = _nestedString(session, 'location', 'directory');
    final params = <String, String>{};
    if (directory.isNotEmpty) {
      // The `location` query param is a deepObject; its `directory` field is
      // the bracketed key the service decodes to the deepObject form.
      params['location[directory]'] = directory;
    }
    final body = await _get(
      _base.replace(path: '/api/command', queryParameters: params),
    );
    return _listItems(body, OpencodeCommand.fromJson);
  }

  /// Run one of the project's custom commands (the service's
  /// `POST /api/session/{id}/command`): [name] is the command name (no
  /// leading slash) and [text] the text typed after the command name.
  /// Runs with `delivery: steer`, so it queues mid-turn like a prompt.
  @override
  Future<void> runCommand(String id, String name, String text) async {
    await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/command'),
      jsonEncode({'name': name, 'text': text, 'delivery': 'steer'}),
    );
  }

  /// The model registry (the service's `GET /api/model`).
  @override
  Future<List<ModelOption>> listModels() async {
    final body = await _get(_base.replace(path: '/api/model'));
    return _listItems(body, ModelOption.fromJson);
  }

  /// The session's current model (its detail's `model` ref), or `null` when
  /// the service reports none yet.
  @override
  Future<ModelRef?> currentModel(String id) async {
    final session = await _sessionData(id);
    final model = session['model'];
    return model is Map<String, Object?> ? ModelRef.fromJson(model) : null;
  }

  /// Set the session's model (the service's `POST /api/session/{id}/model`).
  @override
  Future<void> setModel(String id, ModelRef model) async {
    await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/model'),
      jsonEncode({'model': model.toJson()}),
    );
  }

  /// The agent registry (the service's `GET /api/agent`).
  @override
  Future<List<AgentOption>> listAgents() async {
    final body = await _get(_base.replace(path: '/api/agent'));
    return _listItems(body, AgentOption.fromJson);
  }

  /// Set the session's agent (the service's `POST /api/session/{id}/agent`).
  @override
  Future<void> setAgent(String id, String agentId) async {
    await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/agent'),
      jsonEncode({'agent': agentId}),
    );
  }

  /// The open session's project's skills (the service's `GET /api/skill`).
  /// Scoped by the session's `location.directory` exactly as [listCommands]
  /// (the deepObject query param), so the `@` menu lists the open project's
  /// skills instead of the service's default location's.
  @override
  Future<List<SkillOption>> listSkills(String id) async {
    final session = await _sessionData(id);
    final directory = _nestedString(session, 'location', 'directory');
    final params = <String, String>{};
    if (directory.isNotEmpty) {
      // The `location` query param is a deepObject; its `directory` field is
      // the bracketed key the service decodes to the deepObject form.
      params['location[directory]'] = directory;
    }
    final body = await _get(
      _base.replace(path: '/api/skill', queryParameters: params),
    );
    return _listItems(body, SkillOption.fromJson);
  }

  /// Activate a skill in the session (the service's
  /// `POST /api/experimental/session/{id}/skill`).
  @override
  Future<void> activateSkill(String id, String skillId) async {
    await _post(
      _base.replace(
        path: '/api/experimental/session/${Uri.encodeComponent(id)}/skill',
      ),
      jsonEncode({'id': skillId}),
    );
  }

  /// Compact the session's context (the service's
  /// `POST /api/session/{id}/compact`).
  @override
  Future<void> compact(String id) async {
    await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/compact'),
      jsonEncode({}),
    );
  }

  /// Cancel the session's running turn (the service's
  /// `POST /api/session/{id}/interrupt`).
  ///
  /// Issue #160: the service may be an older binary with no interrupt route,
  /// which answers such an unknown route with a plain 404 — the same status
  /// a real route answers for an unknown session. So the first cancel
  /// against an unproven client treats its own POST as the probe: a 2xx
  /// proves the route and is remembered for this client's lifetime (never
  /// re-probed); a 404 is disambiguated by reading the session — a session
  /// that exists means the route is the missing piece, and the cancel
  /// refuses with the typed [CancelUnsupportedError] (the bridge maps it to
  /// 502, never 500). `unsupported` is remembered only until the next
  /// cancel, which re-probes by trying again: a service restart may have
  /// upgraded the route in.
  @override
  Future<void> cancelTurn(String id) async {
    final uri = _base.replace(
      path: '/api/session/${Uri.encodeComponent(id)}/interrupt',
    );
    try {
      await _post(uri, jsonEncode({}));
      // The probe answered: supported for this client's lifetime.
      _interruptRoute = true;
      return;
    } on OpencodeServiceError catch (e) {
      // Only a 404 is ambiguous; every other status (including the
      // transport's unreachable 0) propagates as the service failure the
      // bridge maps to 502.
      if (e.statusCode != HttpStatus.notFound) rethrow;
      // A route proven supported 404s only for an unknown session: that is
      // the service's own 404 (the bridge's not_found), no probe cost.
      if (_interruptRoute == true) rethrow;
      if (!await _sessionExists(id)) rethrow; // Unknown session: nothing
      // was learned about the route; its absence is the reportable fact.
      _interruptRoute = false;
      throw const CancelUnsupportedError('the service has no interrupt route');
    }
  }

  /// The remembered interrupt-route probe (issue #160): `null` until the
  /// first cancel proves it, `true` for the client's lifetime once served,
  /// `false` until the next cancel re-probes it by trying the interrupt
  /// again (a restart may have upgraded the service).
  bool? _interruptRoute;

  /// The capability read (issue #165): answers from the remembered probe
  /// without side effect — `false` only when this client has actually proven
  /// the service lacks the route (`false`); an unproven (`null`) or proven
  /// (`true`) route reads as capable. This is the view's single check for
  /// whether to offer Stop, so it never triggers the destructive probe of
  /// [cancelTurn].
  @override
  Future<bool> canCancelTurn(String id) async => _interruptRoute != false;

  /// Whether the service knows the session (its detail read answers): the
  /// disambiguation of an interrupt 404 between "no such session" and "no
  /// such route".
  Future<bool> _sessionExists(String id) async {
    try {
      await _get(
        _base.replace(path: '/api/session/${Uri.encodeComponent(id)}'),
      );
      return true;
    } on OpencodeServiceError catch (e) {
      if (e.statusCode == HttpStatus.notFound) return false;
      rethrow; // The session check itself failed: the bridge maps it.
    }
  }

  /// Undo the previous message: stage a revert at the session's last user
  /// message (the service's `POST /api/session/{id}/revert/stage`). A no-op
  /// when the session has no user message yet.
  @override
  Future<void> undo(String id) async {
    String? lastUser;
    for (final message in await getMessages(id)) {
      if (message.role == 'user' && message.id != null) lastUser = message.id;
    }
    if (lastUser == null) return;
    await _post(
      _base.replace(
        path: '/api/session/${Uri.encodeComponent(id)}/revert/stage',
      ),
      jsonEncode({'messageID': lastUser}),
    );
  }

  /// Redo: discard the staged revert (the service's
  /// `DELETE /api/session/{id}/revert`).
  @override
  Future<void> redo(String id) async {
    await _deleteVoid(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/revert'),
    );
  }

  /// Fork the session (the service's `POST /api/session/{id}/fork`),
  /// returning the new session's id.
  @override
  Future<String> fork(String id) async {
    final body = await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/fork'),
      jsonEncode({}),
    );
    final decoded = jsonDecode(body);
    final data = decoded is Map<String, Object?> ? decoded['data'] : null;
    final map = data is Map<String, Object?> ? data : const <String, Object?>{};
    return map['id'] is String ? map['id'] as String : '';
  }

  /// Rename the session (the service's `PATCH /api/session/{id}` with a
  /// `title`).
  @override
  Future<void> rename(String id, String title) async {
    await _patch(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}'),
      jsonEncode({'title': title}),
    );
  }

  /// Archive or unarchive the session (issue #234): the service's single
  /// `PATCH /api/session/{id}` verb with the `{"archived": bool}` body — one
  /// call each way, `204` on success. A non-2xx (the service's 404 for an
  /// unknown session) propagates as the typed [OpencodeServiceError].
  @override
  Future<void> archive(String id, bool archived) async {
    await _patch(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}'),
      jsonEncode({'archived': archived}),
    );
  }

  /// The JSON-passthrough family (ticket #716): one member carrying the
  /// service reads with no bridge-side transformation. The per-session
  /// reads carry [sessionId]; each value's endpoint is documented on its
  /// [OpencodeRead]. The answers go through [_payloadString] exactly as
  /// the operations they replace did — the `{location, data}` envelope
  /// unwrap, a bare payload passing through as-is.
  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async {
    switch (read) {
      case OpencodeRead.exportTranscript:
        return _payloadString(
          _base.replace(
            path:
                '/api/experimental/session/${Uri.encodeComponent(sessionId!)}'
                '/export',
          ),
        );
      case OpencodeRead.fileDiffs:
        return _payloadString(
          _base.replace(
            path: '/api/session/${Uri.encodeComponent(sessionId!)}/diff',
          ),
        );
      case OpencodeRead.usageStatistics:
        return _payloadString(
          _base.replace(
            path: '/api/experimental/session/stats',
            queryParameters: {'sessionID': sessionId!},
          ),
        );
      case OpencodeRead.projectWorktrees:
        // The project id is resolved from the session on the service (the
        // group's one per-read resolution: the worktree endpoint is keyed
        // by project, not session).
        final session = await _sessionData(sessionId!);
        final projectId = session['projectID'] is String
            ? session['projectID'] as String
            : '';
        if (projectId.isEmpty) return '[]';
        return _payloadString(
          _base.replace(
            path: '/api/worktree',
            queryParameters: {'projectID': projectId},
          ),
        );
      case OpencodeRead.usageLimits:
        return _payloadString(
          _base.replace(path: '/api/experimental/usage/limits'),
        );
      case OpencodeRead.mcpServers:
        return _payloadString(_base.replace(path: '/api/mcp'));
      case OpencodeRead.integrations:
        return _payloadString(_base.replace(path: '/api/integration'));
      case OpencodeRead.serviceInfo:
        return _payloadString(_base.replace(path: '/api/info'));
      case OpencodeRead.pairing:
        final body = await _post(
          _base.replace(path: '/api/pair'),
          jsonEncode({}),
        );
        return _unwrapData(body);
      case OpencodeRead.plugins:
        return _payloadString(_base.replace(path: '/api/plugin'));
    }
  }

  /// Change the session's working directory (the service's
  /// `POST /api/session/{id}/move`).
  @override
  Future<void> move(String id, String directory) async {
    await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/move'),
      jsonEncode({'directory': directory}),
    );
  }

  /// Ask a one-shot side question (the service's
  /// `POST /api/session/{id}/generate`), returning the generated text.
  /// The operation transforms the answer (the unwrapped `text` field), so
  /// it stays an individual member — not a JSON-passthrough read.
  @override
  Future<String> generate(String id, String prompt) async {
    final body = await _post(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}/generate'),
      jsonEncode({'prompt': prompt}),
    );
    final decoded = jsonDecode(body);
    final data = decoded is Map<String, Object?> ? decoded['data'] : null;
    return data is Map<String, Object?> && data['text'] is String
        ? data['text'] as String
        : '';
  }

  /// The session's data from the service (`GET /api/session/{id}`), the
  /// `{location, data}` envelope unwrapped; `null` fields stay absent.
  Future<Map<String, Object?>> _sessionData(String id) async {
    final body = await _get(
      _base.replace(path: '/api/session/${Uri.encodeComponent(id)}'),
    );
    final decoded = jsonDecode(body);
    final data = decoded is Map<String, Object?> ? decoded['data'] : null;
    return data is Map<String, Object?> ? data : const <String, Object?>{};
  }

  /// The files the session's working directory offers for the `@` mention
  /// menu (issue #58): the service's `GET /api/fs/find` over the session's
  /// working directory, re-queried per typed token (server-side fuzzy rank,
  /// the TUI behavior). The operation transforms the answer (the matched
  /// paths), so it stays an individual member — not a JSON-passthrough read.
  @override
  Future<List<String>> findFiles(String id, String query) async {
    final session = await _sessionData(id);
    final directory = _nestedString(session, 'location', 'directory');
    final params = <String, String>{'query': query, 'type': 'file'};
    if (directory.isNotEmpty) {
      // The `location` query param is a deepObject; its `directory` field is
      // the bracketed key the service decodes to the deepObject form.
      params['location[directory]'] = directory;
    }
    final body = await _get(
      _base.replace(path: '/api/fs/find', queryParameters: params),
    );
    final list = _dataList(jsonDecode(body));
    return [
      for (final item in list)
        if (item is Map<String, Object?> && item['path'] is String)
          item['path'] as String,
    ];
  }

  /// Connect an integration via OAuth (the service's
  /// `POST /api/integration/{id}/connect/oauth`), as decoded JSON. The
  /// operation carries a request body (the method id), so it stays an
  /// individual member — not a JSON-passthrough read.
  @override
  Future<String> connectIntegration(
    String integrationId,
    String methodId,
  ) async {
    final body = await _post(
      _base.replace(
        path:
            '/api/integration/${Uri.encodeComponent(integrationId)}'
            '/connect/oauth',
      ),
      jsonEncode({'methodID': methodId}),
    );
    return _unwrapData(body);
  }

  /// Reload the service's configuration (the service's
  /// `POST /api/location/reload`). The operation answers no JSON (a bare
  /// `204`), so it stays an individual member — not a JSON-passthrough read.
  @override
  Future<void> reload() async {
    await _post(_base.replace(path: '/api/location/reload'), jsonEncode({}));
  }

  /// A GET to [uri] with the service auth, returning the raw body. Non-200 ->
  /// [OpencodeServiceError] carrying the status; a transport failure -> status 0.
  Future<String> _get(Uri uri) => _send((
    method: 'GET',
    uri: uri,
    body: null,
    auth: _auth,
    timeout: null,
  ), ok: (status) => status == HttpStatus.ok);

  /// A POST to [uri] with the service auth and a JSON [body], returning the raw
  /// response body. Non-2xx -> [OpencodeServiceError]; a transport failure ->
  /// status 0.
  Future<String> _post(Uri uri, String body) => _send((
    method: 'POST',
    uri: uri,
    body: body,
    auth: _auth,
    timeout: null,
  ), ok: _is2xx);

  /// A `PATCH` to [uri] with the service auth and a JSON [body], returning the
  /// raw response body (the command menu's `rename`).
  Future<String> _patch(Uri uri, String body) => _send((
    method: 'PATCH',
    uri: uri,
    body: body,
    auth: _auth,
    timeout: null,
  ), ok: _is2xx);

  /// A bare `DELETE` that accepts any 2xx (the command menu's `redo`):
  /// non-2xx -> [OpencodeServiceError]; a transport failure -> status 0.
  Future<void> _deleteVoid(Uri uri) async {
    await _send((
      method: 'DELETE',
      uri: uri,
      body: null,
      auth: _auth,
      timeout: null,
    ), ok: _is2xx);
  }

  static bool _is2xx(int status) => status >= 200 && status < 300;

  /// One request through the transport seam: a reply [ok] does not accept ->
  /// [OpencodeServiceError] carrying the status and the raw body; a
  /// transport failure -> status 0 (the existing taxonomy).
  Future<String> _send(
    OpencodeTransportRequest request, {
    required bool Function(int statusCode) ok,
  }) async {
    try {
      final reply = await _transport(request);
      if (!ok(reply.statusCode)) {
        throw OpencodeServiceError(reply.statusCode, reply.body);
      }
      return reply.body;
    } on OpencodeServiceError {
      rethrow;
    } catch (error) {
      throw OpencodeServiceError(0, '$error');
    }
  }

  /// GET [uri] and return its payload as a JSON string for the view to display:
  /// the service's `{location, data}` envelope is unwrapped to its `data`
  /// (re-encoded), a bare list/object passes through as-is.
  Future<String> _payloadString(Uri uri) async {
    return _unwrapData(await _get(uri));
  }

  /// Unwrap the service's `{location, data}` envelope to its `data` and re-encode
  /// it; a bare list/object (or a body with no `data`) passes through.
  static String _unwrapData(String body) {
    final decoded = jsonDecode(body);
    if (decoded is Map<String, Object?> && decoded.containsKey('data')) {
      return jsonEncode(decoded['data']);
    }
    return body;
  }

  /// The items of a service list response (its `data` envelope, or a bare
  /// list), mapped through [from].
  static List<T> _listItems<T>(String body, T Function(Object? json) from) {
    final decoded = jsonDecode(body);
    final list = _dataList(decoded);
    return [
      for (final item in list)
        if (item is Map<String, Object?>) from(item),
    ];
  }

  static List<Object?> _dataList(Object? decoded) {
    final map = decoded is Map<String, Object?> ? decoded : null;
    final data = map?['data'];
    if (data is List) return data;
    return decoded is List ? decoded : const <Object?>[];
  }

  static List<String> _stringList(Object? json) {
    final list = json is List ? json : const <Object?>[];
    return [
      for (final item in list)
        if (item is String) item,
    ];
  }

  static List<OpencodeSession> _sessionsFrom(Object? decoded) {
    final map = decoded is Map<String, Object?> ? decoded : const {};
    final data = map['data'];
    final list = data is List ? data : const <Object?>[];
    return [
      for (final item in list)
        if (item is Map<String, Object?>) _sessionFrom(item),
    ];
  }

  /// The session's archived fact (issue #234): its `time.archived` is set
  /// (a number) while archived; absent or `null` when not (the v2.2.7 shape
  /// is an explicit `null` after an unarchive — either way, not archived).
  static bool _archivedFrom(Map<String, Object?> item) {
    final time = item['time'];
    return time is Map<String, Object?> && time['archived'] != null;
  }

  /// One session object (the service's `Session`), from a list item or the
  /// create response.
  static OpencodeSession _sessionFrom(Map<String, Object?> item) {
    return OpencodeSession(
      id: item['id'] as String? ?? '',
      title: item['title'] as String? ?? '',
      projectId: item['projectID'] as String? ?? '',
      created: _nestedInt(item, 'time', 'created'),
      location: _nestedString(item, 'location', 'directory'),
      archived: _archivedFrom(item),
      model: item['model'] is Map<String, Object?>
          ? ModelRef.fromJson(item['model'])
          : null,
    );
  }

  /// One project object (`GET /api/project` item).
  static OpencodeProject _projectFrom(Map<String, Object?> item) {
    final id = item['id'] as String? ?? '';
    final canonical = item['canonical'] as String? ?? '';
    final name = item['name'] is String && (item['name'] as String).isNotEmpty
        ? item['name'] as String
        : _basename(canonical.isEmpty ? id : canonical);
    return OpencodeProject(id: id, name: name, canonical: canonical);
  }

  static String? _nextCursor(Object? decoded) {
    final map = decoded is Map<String, Object?> ? decoded : const {};
    final cursor = map['cursor'];
    final next = cursor is Map<String, Object?> ? cursor['next'] : null;
    return next is String && next.isNotEmpty ? next : null;
  }

  static int _nestedInt(Map<String, Object?> map, String outer, String inner) {
    final o = map[outer];
    if (o is Map<String, Object?>) return (o[inner] as num?)?.toInt() ?? 0;
    return 0;
  }

  static String _nestedString(
    Map<String, Object?> map,
    String outer,
    String inner,
  ) {
    final o = map[outer];
    if (o is Map<String, Object?>) return o[inner] as String? ?? '';
    return '';
  }

  /// The last path component, for deriving a project display name from its
  /// canonical directory when the service gives no explicit `name`.
  static String _basename(String path) {
    var trimmed = path;
    while (trimmed.endsWith('/') && trimmed.length > 1) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final i = trimmed.lastIndexOf('/');
    if (i < 0) return trimmed;
    final name = trimmed.substring(i + 1);
    return name.isEmpty ? trimmed : name;
  }
}
