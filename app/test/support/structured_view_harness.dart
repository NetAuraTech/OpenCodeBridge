// The structured view's shared test harness (issue #712's split of the
// 9,083-line structured_view_test.dart): the fakes, the pump helpers, and the
// fixture constants every structured-view test file shares.
//
// The event-window extraction moved the event-stream and bounded-window test
// groups out of structured_view_test.dart into their own files; both the
// original and the extracted files drive the same fakes, so the harness lives
// here once (the repo's `test/support/` convention, cf. posix_skip.dart)
// instead of being duplicated.
//
// The symbols are public (k-prefixed) because library-private names do not
// cross files: `_FakeClient` becomes `FakeClient`, `_pump` becomes `pump`,
// and so on — one mechanical rename, no behavior change.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_http_service.dart';
import 'package:opencodebridge/core/app/app_providers.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_panel.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_screen.dart';
import 'package:opencodebridge/settings/settings_providers.dart';

const zeroTokenUsage = TokenUsage(
  input: 0,
  output: 0,
  reasoning: 0,
  cacheRead: 0,
  cacheWrite: 0,
);
const detailIdle = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
);

/// The second session of the two-panel routing test (issue #534): the fake
/// client serves details per call, so the second panel's read lands here.
const detailSecond = SessionDetail(
  id: 'ses_2',
  title: 'second',
  location: '/y',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
);

/// A detail whose service cannot cancel the turn (no interrupt route — an old
/// binary, issue #165 / ticket #2): the structured view hides the Stop on an
/// Active turn rather than offer a control that would only fail with a 502.
const detailNoCancel = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  canCancel: false,
);

/// A detail carrying a fixed [outcome] (issue #157's header-chip tests): the
/// service's session-level outcome, which can lag the newest turn's verdict.
SessionDetail detailOutcome(String? outcome) => SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: outcome,
);
const detailCtx = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  contextLimit: 100,
);
const detailModel = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  model: ModelRef(
    id: 'flint-40b-free',
    providerId: 'opencode',
    variant: 'medium',
  ),
  agent: 'plan',
);
const detailAgentPlan = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  agent: 'plan',
);
const detailAgentBuild = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  agent: 'build',
);
const detailVarNone = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  model: ModelRef(id: 'mod1', providerId: 'prov1'),
);
const detailVarLow = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  model: ModelRef(id: 'mod1', providerId: 'prov1', variant: 'low'),
);
const detailVarMedium = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  model: ModelRef(id: 'mod1', providerId: 'prov1', variant: 'medium'),
);
const detailVarHigh = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: zeroTokenUsage,
  outcome: null,
  model: ModelRef(id: 'mod1', providerId: 'prov1', variant: 'high'),
);

/// A long, uneven history (a short first half, a long second half): enough
/// to be far longer than the viewport, so the anchor (the newest message)
/// is well clear of the oldest, and the lazy list only builds the tail that
/// is actually on screen. It ends in an `idle` marker, so the conversation is
/// complete (idle) and the live-turn footer (and its ticking timer) is not in
/// play for these scroll tests.
final List<SessionMessage> longHistory = [
  for (var i = 0; i < 400; i++)
    SessionMessage(
      role: i.isEven ? 'user' : 'assistant',
      text: i < 200
          ? 'message $i'
          : 'message $i ${List.filled(12, 'lorem ipsum dolor sit amet').join(' ')}',
    ),
  const SessionMessage(id: 'i-end', role: 'idle'),
];

/// A scripted [SessionsRepository] for the structured view tests.
class FakeClient extends SessionsRepository {
  FakeClient({
    this.details = const [],
    this.messages = const [],
    this.messageLists = const [],
    this.permissionLists = const [],
    this.promptError,
    this.promptGate,
    this.questionLists = const [],
    this.commands = const [],
    this.models = const [],
    this.skills = const [],
    this.filesFound = const [],
    this.runCommandError,
    this.currentModels = const <ModelRef?>[null],
  }) : super(Uri.parse('http://bridge.test/'));

  /// The project's custom commands (`listCommands`), for the `/` menu.
  final List<OpencodeCommand> commands;

  /// The session's skills (`listSkills`), for the `@` menu (issue #58).
  final List<SkillOption> skills;

  /// The files `findFiles` returns for every token, unless [fileResults]
  /// holds per-call lists.
  final List<String> filesFound;

  /// Per-call file lists (issue #58): the n-th call returns the n-th list,
  /// the last repeats — to hold a search in flight.
  List<List<String>> fileResults = const [];

  /// When set, `findFiles` awaits it before returning (the search held in
  /// flight).
  Completer<void>? findFilesGate;

  /// When set, `listCommands` awaits it before returning (the commands fetch
  /// held in flight, to sequence it against the file search — issue #202).
  Completer<void>? commandsGate;

  /// The file searches (issue #58): (sessionId, token) pairs.
  final List<(String, String)> fileQueries = [];

  int skillCalls = 0;

  /// Per-call skill lists (issue #201): the n-th call returns the n-th list,
  /// the last repeats — to script a failure (the earlier slot) followed by a
  /// success (the later one).
  List<List<SkillOption>> skillResults = const [];

  /// Thrown from `listSkills` when set (the transient service failure the
  /// `@` menu's fetch must survive, issue #201).
  Object? skillError;

  /// When set, `listSkills` awaits it before returning (the fetch held in
  /// flight, issue #201).
  Completer<void>? skillGate;

  @override
  Future<List<SkillOption>> listSkills(String id) async {
    skillCalls++;
    final error = skillError;
    if (error is Object) throw error;
    final gate = skillGate;
    if (gate != null) await gate.future;
    if (skillResults.isEmpty) return skills;
    final index = skillCalls - 1 < skillResults.length
        ? skillCalls - 1
        : skillResults.length - 1;
    return skillResults[index];
  }

  @override
  Future<List<String>> findFiles(String id, String query) async {
    final index = fileQueries.length;
    fileQueries.add((id, query));
    final gate = findFilesGate;
    if (gate != null) await gate.future;
    if (fileResults.isEmpty) return filesFound;
    return fileResults[index < fileResults.length
        ? index
        : fileResults.length - 1];
  }

  /// The model registry (`listModels`), for the `/models` picker.
  final List<ModelOption> models;

  /// Thrown from `runCommand` when set.
  Object? runCommandError;

  final List<(String, String, String)> commandsRun = [];

  final List<(String, String)> renames = [];

  final List<ModelRef> setModels = [];

  /// The agents set (the Tab mode toggle): (sessionId, agentId) pairs.
  final List<(String, String)> agents = [];

  /// Per-call current models (the Ctrl+T variant cycle): the n-th call
  /// returns the n-th ref, the last ref repeats.
  final List<ModelRef?> currentModels;

  int currentModelCalls = 0;

  int compacts = 0;
  int mcpsCalls = 0;
  int commandCalls = 0;

  @override
  Future<List<OpencodeCommand>> listCommands(String id) async {
    commandCalls++;
    final gate = commandsGate;
    if (gate != null) await gate.future;
    return commands;
  }

  @override
  Future<void> runCommand(String id, String name, String text) async {
    final error = runCommandError;
    if (error is Object) throw error;
    commandsRun.add((id, name, text));
  }

  @override
  Future<void> rename(String id, String title) async {
    renames.add((id, title));
  }

  @override
  Future<void> compact(String id) async {
    compacts++;
  }

  /// The cancel calls (`cancel`), in order (issue #160's Stop control).
  final List<String> cancelCalls = [];

  /// When set, `cancel` throws it (the 502 the bridge maps an unsupported
  /// service's cancel to).
  Object? cancelError;

  /// When set, `cancel` awaits it before returning (the cancel POST held in
  /// flight, to sequence it against the Stop control's busy state — issue
  /// #163's one-request-per-turn).
  Completer<void>? cancelGate;

  @override
  Future<void> cancel(String id) async {
    final gate = cancelGate;
    if (gate != null) await gate.future;
    cancelCalls.add(id);
    final error = cancelError;
    if (error is Object) throw error;
  }

  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async {
    if (read == OpencodeRead.mcpServers) {
      mcpsCalls++;
      return '{"servers":[]}';
    }
    if (read == OpencodeRead.serviceInfo) {
      final error = statusError;
      if (error is Object) throw error;
      return statusPayload;
    }
    return '{}';
  }

  /// The service's status payload (the `/debug` command's Service section).
  final String statusPayload = '{"ok":true}';

  /// Thrown from `read(serviceInfo)` when set (the unreachable/unavailable
  /// cases).
  Object? statusError;

  @override
  Future<List<ModelOption>> listModels(String id) async => models;

  @override
  Future<void> setModel(String id, ModelRef model) async {
    setModels.add(model);
  }

  @override
  Future<void> setAgent(String id, String agentId) async {
    agents.add((id, agentId));
  }

  @override
  Future<ModelRef?> currentModel(String id) async {
    currentModelCalls++;
    final index = currentModelCalls - 1 < currentModels.length
        ? currentModelCalls - 1
        : currentModels.length - 1;
    return currentModels[index];
  }

  /// Per-call details: the n-th call returns the n-th detail, the last
  /// detail repeats.
  final List<SessionDetail> details;

  /// The history when [messageLists] is empty.
  final List<SessionMessage> messages;

  /// Per-call histories: the n-th call returns the n-th list, the last
  /// repeats.
  final List<List<SessionMessage>> messageLists;

  /// Per-call pending lists: the n-th call returns the n-th list, the last
  /// repeats.
  final List<List<PermissionRequest>> permissionLists;

  /// When set, `prompt` awaits it before returning (the send POST held in
  /// flight, to sequence it against the events).
  Completer<void>? promptGate;

  final List<
    (String, String, List<Map<String, Object?>>?, List<Map<String, Object?>>?)
  >
  prompts = [];

  final List<(String, String, PermissionReply)> replies = [];

  int detailCalls = 0;
  int messageCalls = 0;
  int permissionCalls = 0;

  Object? promptError;
  Object? replyError;

  @override
  Future<SessionDetail> getDetail(String id) async {
    detailCalls++;
    final index = detailCalls - 1 < details.length
        ? detailCalls - 1
        : details.length - 1;
    return details[index];
  }

  @override
  Future<List<SessionMessage>> getMessages(String id) async {
    messageCalls++;
    if (messageLists.isEmpty) return messages;
    final index = messageCalls - 1 < messageLists.length
        ? messageCalls - 1
        : messageLists.length - 1;
    return messageLists[index];
  }

  /// The paged read (issue #124): the scripted history served as a single
  /// newest page (no older page), so the view's bounded turn read takes it in
  /// one fetch. Mirrors [getMessages]' per-call behaviour and call count.
  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    messageCalls++;
    final index = messageCalls - 1 < messageLists.length
        ? messageCalls - 1
        : messageLists.length - 1;
    final list = messageLists.isEmpty ? messages : messageLists[index];
    return MessagePage(messages: list, nextCursor: null);
  }

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {
    final gate = promptGate;
    if (gate != null) await gate.future;
    final error = promptError;
    if (error is Object) throw error;
    prompts.add((id, text, files, skills));
  }

  @override
  Future<List<PermissionRequest>> getPermissions(String id) async {
    permissionCalls++;
    if (permissionLists.isEmpty) return const [];
    final index = permissionCalls - 1 < permissionLists.length
        ? permissionCalls - 1
        : permissionLists.length - 1;
    return permissionLists[index];
  }

  @override
  Future<void> replyPermission(
    String id,
    String requestID,
    PermissionReply reply,
  ) async {
    final error = replyError;
    if (error is Object) throw error;
    replies.add((id, requestID, reply));
  }

  /// Per-call pending question forms (issue #50): the n-th call returns the
  /// n-th list, the last repeats.
  final List<List<QuestionForm>> questionLists;

  int questionCalls = 0;

  final List<(String, String, List<List<String>>)> questionAnswers = [];

  final List<(String, String)> questionDismissals = [];

  Object? questionError;

  @override
  Future<List<QuestionForm>> getQuestions(String id) async {
    questionCalls++;
    if (questionLists.isEmpty) return const [];
    final index = questionCalls - 1 < questionLists.length
        ? questionCalls - 1
        : questionLists.length - 1;
    return questionLists[index];
  }

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) async {
    final error = questionError;
    if (error is Object) throw error;
    questionAnswers.add((id, formID, answers));
  }

  @override
  Future<void> dismissQuestion(String id, String formID) async {
    final error = questionError;
    if (error is Object) throw error;
    questionDismissals.add((id, formID));
  }
}

/// A [SessionsRepository] double returning different data per session id, for the
/// in-place session-switching test (issue #131).
class SessionSwitchClient extends SessionsRepository {
  SessionSwitchClient() : super(Uri.parse('http://bridge.test/'));

  @override
  Future<SessionDetail> getDetail(String id) async => SessionDetail(
    id: id,
    title: id,
    location: '/$id',
    cost: 0,
    tokens: const TokenUsage(
      input: 0,
      output: 0,
      reasoning: 0,
      cacheRead: 0,
      cacheWrite: 0,
    ),
    outcome: null,
  );

  @override
  Future<List<SessionMessage>> getMessages(String id) async => [
    SessionMessage(
      role: 'assistant',
      text: id == 'ses_a' ? 'alpha says hi' : 'beta says hi',
    ),
    // The Turn is closed: the panel shows the title, not the Active-turn
    // indicator (issue #161).
    const SessionMessage(id: 'i1', role: 'idle'),
  ];

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async => MessagePage(messages: await getMessages(id), nextCursor: null);

  @override
  Future<List<PermissionRequest>> getPermissions(String id) async => const [];

  @override
  Future<List<QuestionForm>> getQuestions(String id) async => const [];
}

/// A [SessionsRepository] double serving a history newest-first in fixed pages
/// (issue #124's paged read): the view's bounded turn read and lazy older
/// loads walk the real cursor chain, counting every fetch.
class PagedClient extends FakeClient {
  PagedClient({required this.history}) : super(details: const [detailIdle]);

  final List<SessionMessage> history;

  /// Page size the history is served in.
  static const int pageSize = 4;

  /// Every `getMessagesPage` call, newest page first.
  int pageCalls = 0;

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    pageCalls++;
    final offset = cursor == null ? 0 : int.parse(cursor);
    final newestFirst = history.reversed.toList();
    final slice = newestFirst.skip(offset).take(pageSize).toList();
    final next = offset + pageSize < history.length
        ? '${offset + pageSize}'
        : null;
    // The page is chronological within itself (the real endpoint's contract).
    return MessagePage(messages: slice.reversed.toList(), nextCursor: next);
  }
}

/// The paged client at the view's real page size (the bounded-window tests,
/// issue #468): the same pagination as the #124 `PagedClient`
/// (newest-first, int-parsed cursor, the page reversed to chronological),
/// recording every fetch — (cursor, page length, the page's oldest id) — so
/// a test can assert WHICH page a fetch served.
class WindowedClient extends FakeClient {
  WindowedClient(this.history) : super(details: const [detailIdle]);

  final List<SessionMessage> history;

  static const int pageSize = 50;

  /// Every `getMessagesPage` call, in order.
  final List<(String?, int, String?)> fetches = [];

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    final offset = cursor == null ? 0 : int.parse(cursor);
    final newestFirst = history.reversed.toList();
    final slice = newestFirst.skip(offset).take(pageSize).toList();
    final next = offset + pageSize < history.length
        ? '${offset + pageSize}'
        : null;
    fetches.add((cursor, slice.length, slice.last.id));
    // The page is chronological within itself (the real endpoint's contract).
    return MessagePage(messages: slice.reversed.toList(), nextCursor: next);
  }
}

/// Replays the captured fixture [path] (issue #154's probe) through the REAL
/// bridge parser (`OpencodeHttpService`), so the view under test reads exactly
/// what the bridge would serve from the opencode service's raw `/message` read
/// (issue #157's "durable first" contract). A throwaway [HttpServer] stands in
/// for the service, serving the fixture body verbatim; the parse runs in
/// `runAsync` (real I/O), so it finishes before the pump.
Future<List<SessionMessage>> parseFixture(
  WidgetTester tester,
  String path,
) async {
  final raw = (await tester.runAsync(() => File(path).readAsString()))!;
  final parsed = await tester.runAsync<List<SessionMessage>>(() async {
    // The test binding stubs every HttpClient in the suite; restore real
    // networking just for this parse so the fixture replays through the real
    // bridge parser (the widget test otherwise cannot make an HTTP request).
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      final server = await HttpServer.bind('127.0.0.1', 0);
      final base = Uri.parse('http://127.0.0.1:${server.port}/');
      final decoded = jsonDecode(raw);
      final data = decoded is Map<String, Object?>
          ? (decoded['data'] as List)
          : <Object?>[];
      final expected = 'Basic ${base64Encode(utf8.encode('opencode:secret'))}';
      server.listen((req) async {
        final resp = req.response;
        resp.headers.contentType = ContentType.json;
        if (req.headers.value(HttpHeaders.authorizationHeader) != expected) {
          resp.statusCode = HttpStatus.unauthorized;
          await resp.close();
          return;
        }
        if (req.uri.path == '/api/session/ses_1/message') {
          resp.write(
            jsonEncode({
              'data': data,
              'cursor': {'next': null, 'previous': null},
            }),
          );
          await resp.close();
        } else {
          resp.statusCode = HttpStatus.notFound;
          await resp.close();
        }
      });
      final service = OpencodeHttpService(baseUrl: base, password: 'secret');
      try {
        return await service.getMessages('ses_1');
      } finally {
        await server.close(force: true);
      }
    } finally {
      HttpOverrides.global = previousOverrides;
    }
  });
  return parsed!;
}

/// A [SessionsRepository] double whose current history is mutable (issue #156's
/// live-retry replay): every read (the initial load, the retry poll, and the
/// turn-end normalize) returns [current]. Making it mutable — instead of a
/// per-call list — keeps the tests robust to how many times the 1s retry poll
/// fires (each poll reads the same [current]), so the replay is driven by
/// changing [current] and advancing the clock to fire a poll, not by counting
/// reads. The detail is the plain idle one: the Active state is decided by
/// the history itself (the in-flight step on open, the closing `idle` on the
/// end read), so no separate "active" detail is needed.
class RetryReplayClient extends FakeClient {
  List<SessionMessage> current = const [];

  @override
  Future<SessionDetail> getDetail(String id) async => detailIdle;

  @override
  Future<List<SessionMessage>> getMessages(String id) async {
    messageCalls++;
    return current;
  }

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    messageCalls++;
    return MessagePage(messages: current, nextCursor: null);
  }
}

/// A fake shared event source for the view tests (ADR-0011: the old panel
/// constructor's `events`/`gaps` streams map onto the app-level
/// [eventsSourceProvider]): the notifier subscribes to its [events] /
/// [gaps]; [connect] / [disconnect] / [reconnect] are no-ops (the test's
/// StreamController owns the stream's lifetime).
class FakeEventsSource implements EventSource {
  FakeEventsSource(this._events, [this._gaps, this._reconnected]);

  final Stream<BridgeEvent> _events;
  final Stream<SessionGap>? _gaps;
  final Stream<void>? _reconnected;

  @override
  Stream<BridgeEvent> get events => _events;

  @override
  Stream<SessionGap> get gaps => _gaps ?? const Stream.empty();

  @override
  Stream<void> get reconnected => _reconnected ?? const Stream.empty();

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> reconnect() async {}
}

Future<StreamController<BridgeEvent>> pump(
  WidgetTester tester, {
  required FakeClient client,
  Stream<SessionGap>? gaps,
  Stream<void>? reconnected,
  ClipboardImageReader? imageReader,
  DateTime Function()? clock,
  void Function()? exitApp,
  String Function()? osLabel,
  bool wireEvents = true,
  SettingsRepository? settings,
  bool onOrb = false,
}) async {
  final events = StreamController<BridgeEvent>.broadcast();
  await tester.pumpWidget(
    ProviderScope(
      // The app-level data-layer providers (ADR-0011): the fake repository
      // and the fake shared SSE source map one-to-one onto the
      // constructor-injection fakes the old panel took. [wireEvents] false is
      // the durable-first render path (issue #157): a source that emits
      // NOTHING (the old `events: null`), so the state comes from the initial
      // reads alone. The override set is constant across re-pumps (riverpod
      // forbids changing its length on a live ProviderScope; a test that
      // re-pumps with a different source updates it in place, and the
      // notifier's ref.listen re-subscribes to the new one).
      overrides: [
        sessionsProvider.overrideWithValue(client),
        eventsSourceProvider.overrideWithValue(
          wireEvents
              ? FakeEventsSource(events.stream, gaps, reconnected)
              : FakeEventsSource(const Stream.empty()),
        ),
        if (settings != null) appSettingsProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(
        home: StructuredSessionScreen(
          sessionId: 'ses_1',
          // The orb-session render path (issue #761): the opener that knows
          // the home-list row's orb stamp passes it, and the panel
          // attributes the user-role rows to the host.
          onOrb: onOrb,
          title: 'external session',
          imageReader: imageReader,
          clock: clock,
          exitApp: exitApp,
          osLabel: osLabel,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return events;
}

/// The panel in the right-hand pane of a `Row` (the two-pane layout's
/// shape, issue #131): no route is pushed for it, and `onNewSession` /
/// `onClose` are wired through a host that records the calls.
/// [hideWhenClosed] makes the host drop the pane when the panel asks to
/// close, like the future layout's selection clear; [wired] `false` leaves
/// `onClose` unwired.
Future<StreamController<BridgeEvent>> pumpEmbedded(
  WidgetTester tester, {
  required FakeClient client,
  List<String>? calls,
  bool hideWhenClosed = false,
  bool wired = true,
}) async {
  final events = StreamController<BridgeEvent>.broadcast();
  var visible = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionsProvider.overrideWithValue(client),
        eventsSourceProvider.overrideWithValue(FakeEventsSource(events.stream)),
      ],
      child: MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: Row(
              children: [
                const SizedBox(width: 200, child: Text('list pane')),
                if (visible || !hideWhenClosed)
                  Expanded(
                    child: StructuredSessionPanel(
                      sessionId: 'ses_1',
                      title: 'external session',
                      onNewSession: () => calls?.add('new-session'),
                      onClose: wired
                          ? () {
                              calls?.add('close');
                              if (hideWhenClosed) {
                                setState(() => visible = false);
                              }
                            }
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return events;
}

/// The app's root (issue #49): the MaterialApp follows the persisted theme
/// choice and re-themes in place when the choice changes — the callback
/// re-runs this build, exactly like `OpenCodeBridgeApp`.
class ThemedRoot extends StatefulWidget {
  const ThemedRoot({
    super.key,
    required this.client,
    required this.settings,
    required this.events,
    required this.onThemeModeChanged,
  });

  final SessionsRepository client;
  final SettingsRepository settings;
  final Stream<BridgeEvent> events;
  final VoidCallback onThemeModeChanged;

  @override
  State<ThemedRoot> createState() => ThemedRootState();
}

class ThemedRootState extends State<ThemedRoot> {
  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: ThemeData.light(),
    darkTheme: ThemeData.dark(),
    themeMode: widget.settings.themeMode,
    home: ProviderScope(
      overrides: [
        sessionsProvider.overrideWithValue(widget.client),
        eventsSourceProvider.overrideWithValue(FakeEventsSource(widget.events)),
        appSettingsProvider.overrideWithValue(widget.settings),
        // The /themes re-theme goes through the app-level actions (issue
        // #469 — no bound callback): the override's callback records the
        // call and re-runs this build, exactly like OpenCodeBridgeApp.
        appActionsProvider.overrideWithValue(
          AppActionsBag(
            onThemeModeChanged: () {
              widget.onThemeModeChanged();
              setState(() {});
            },
          ),
        ),
      ],
      child: const StructuredSessionScreen(
        sessionId: 'ses_1',
        title: 'external session',
      ),
    ),
  );
}

BridgeEvent event(
  String type, {
  String? aggregateID,
  Map<String, Object?>? data,
  int created = 1,
}) => BridgeEvent(
  id: 'evt_$type',
  created: created,
  type: type,
  data: data ?? const {},
  durable: aggregateID == null
      ? null
      : Durable(aggregateID: aggregateID, seq: 1),
);

const promptInput = ValueKey('structured-prompt-input');

Finder menuFinder() => find.byKey(const ValueKey('structured-command-menu'));

/// The chat list: the only [ListView] on screen in the in-flow panel tests
/// (the command menu is closed, so its rows' list is not built).
Finder chatListFinder() => find.byType(ListView);

/// The in-flow pending-panels wrapper (the question panel and the permission
/// banner, stacked, between the list and the prompt bar) — issue #205.
Finder pendingPanelsFinder() =>
    find.byKey(const ValueKey('structured-pending-panels'));

/// The prompt bar's content (its top edge is the bottom of the region the
/// list + panels fill).
Finder promptBarFinder() => find.byKey(const ValueKey('structured-prompt'));

/// The menu list's scroll offset in pixels.
double menuScrollPixels(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: menuFinder(), matching: find.byType(Scrollable)),
    )
    .position
    .pixels;

Finder commandRowFinder(String name) =>
    find.byKey(ValueKey('structured-command-row-$name'));

Future<void> typePrompt(WidgetTester tester, String text) =>
    tester.enterText(find.byKey(promptInput), text);

/// Moves the field's caret to [offset] without changing the text.
void setCaret(WidgetTester tester, int offset) {
  tester.widget<TextField>(find.byKey(promptInput)).controller!.selection =
      TextSelection.collapsed(offset: offset);
}

/// The field's caret offset.
int caret(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(promptInput))
    .controller!
    .selection
    .baseOffset;

Future<void> pressEnter(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pump();
  await tester.pump();
}

/// The mobile keyboard's IME send action (issue #203): the `TextField`'s
/// `onSubmitted` fires for the send action exactly as it does for the done
/// action. The platform the test runs on is irrelevant to the *behavior*
/// (the trim/empty/busy rules and the clear all live in [_sendPrompt]); it
/// only decides which action the IME toolbar advertises (see the
/// `textInputAction` assertions in the send-action group).
Future<void> pressSend(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.send);
  await tester.pump();
  await tester.pump();
}

String promptText(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(promptInput)).controller!.text;

/// A faked clipboard image reader (issue #72): the n-th read returns the
/// n-th queued image, the last repeats; [error], when set, is thrown
/// instead. [failureMessage], when set, is reported on the no-image read.
/// Pass [read] to the screen as its [ClipboardImageReader].
class FakeImageReader {
  FakeImageReader(this.images);

  final List<ClipboardImage?> images;

  /// Thrown from the read when set.
  Object? error;

  /// The no-image read's [ClipboardImageRead.failureMessage] when set.
  String? failureMessage;

  int calls = 0;

  Future<ClipboardImageRead> read() async {
    calls++;
    final error = this.error;
    if (error is Object) throw error;
    return ClipboardImageRead(
      image: images.isEmpty
          ? null
          : images[calls - 1 < images.length ? calls - 1 : images.length - 1],
      failureMessage: failureMessage,
    );
  }
}

/// Mocks the platform clipboard's text (issue #72): `Clipboard.getData`
/// reads `{'text': text}`; the mock is cleared after the test.
void setClipboardText(WidgetTester tester, String text) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.getData') {
      return <String, String>{'text': text};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

/// Ctrl+V on the focused prompt field (issue #72): the screen reads the
/// clipboard and inserts; the pumps flush the async read and the insertion.
Future<void> pasteControlV(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await tester.pump();
}

// --- Text selection and copy (issue #197) ----------------------------------

/// The rendered paragraph of the `Text` with [text] (inside the message
/// list's `SelectionArea`): the `Text`'s `RichText` is a `RenderParagraph`.
RenderParagraph paragraph(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(text), matching: find.byType(RichText)),
    );

/// The global point of character [offset] in [paragraph] (the offset's caret
/// position, mapped through the paragraph's transform).
Offset paragraphPosition(RenderParagraph paragraph, int offset) {
  const caret = Rect.fromLTWH(0.0, 0.0, 2.0, 20.0);
  return paragraph.localToGlobal(
    paragraph.getOffsetForCaret(TextPosition(offset: offset), caret),
  );
}

/// Runs the region's copy the way a user would (the selection toolbar's Copy /
/// Ctrl+C): it invokes the region's `CopySelectionTextIntent` action, which
/// writes the region's selected plain text to the clipboard — the
/// `SelectionArea`'s content concatenated across every `Text` the selection
/// spans. [anchorText] is any message body inside the region: the action lives
/// on the region's `Actions`, which is reached by walking up from it.
Future<void> copySelection(WidgetTester tester, String anchorText) async {
  Actions.invoke(
    tester.element(find.text(anchorText)),
    CopySelectionTextIntent.copy,
  );
  // The copy is async (it awaits the clipboard write).
  await tester.pump();
  await tester.pump();
}

/// Records every `Clipboard.setData` the region makes (the standard
/// flutter_test way to simulate the platform clipboard): each write's text is
/// added to the returned [Set] so a test can assert the exact plain text copied.
Set<String> watchClipboard(WidgetTester tester) {
  final clipboard = <String>{};
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboard.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}

/// The full selection on [paragraph] as a single `TextSelection` (empty when
/// the paragraph is not part of the current selection).
TextSelection? selectionOf(RenderParagraph paragraph) =>
    paragraph.selections.isEmpty ? null : paragraph.selections.first;
