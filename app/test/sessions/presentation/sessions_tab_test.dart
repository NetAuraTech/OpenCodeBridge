import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/bridge/events/bridge_event.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart'
    as bridge_sessions;
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/fs/fs_providers.dart';
import 'package:opencodebridge/fs/fs_repository.dart';
import 'package:opencodebridge/orbs/orbs_providers.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/orbs/model/project.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/notify/deep_link.dart';
import 'package:opencodebridge/notify/deep_link_target.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/sessions/presentation/sessions_tab.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_panel.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _one = Session(
  id: 'ses_1',
  title: 'fix the flaky test',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 100,
  location: '/code/app',
  active: false,
);
const _two = Session(
  id: 'ses_2',
  title: 'refactor auth',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 300,
  location: '/code/app',
  active: true,
);
const _three = Session(
  id: 'ses_3',
  title: 'docker logs',
  project: SessionProject(id: 'p2', name: 'infra'),
  created: 200,
  location: '/code/infra',
  active: false,
);
const _four = Session(
  id: 'ses_4',
  title: 'new from the app',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 400,
  location: '/code/app',
  active: false,
);

/// A session living on a running orb (spec §9.2): the row wears its orb's
/// chip.
const _orbOne = Session(
  id: 'ses_orb1',
  title: 'working in the orb',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 100,
  location: '/code/app',
  active: false,
  orb: 'orb_1',
);

/// An archived session in the `app` project (issue #235): hidden from the
/// default Active surface, shown on the Archived one.
const _archivedA = Session(
  id: 'ses_arch_a',
  title: 'archived alpha',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 150,
  location: '/code/app',
  active: false,
  archived: true,
);

/// An archived session in the `infra` project (issue #235).
const _archivedB = Session(
  id: 'ses_arch_b',
  title: 'archived beta',
  project: SessionProject(id: 'p2', name: 'infra'),
  created: 150,
  location: '/code/infra',
  active: false,
  archived: true,
);

/// Sessions carrying models (issue #766): searchable by model id / provider.
const _modelA = Session(
  id: 'ses_model_a',
  title: 'alpha work',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 100,
  location: '/code/app',
  active: false,
  model: ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
);
const _modelB = Session(
  id: 'ses_model_b',
  title: 'beta work',
  project: SessionProject(id: 'p2', name: 'infra'),
  created: 200,
  location: '/code/infra',
  active: true,
  model: ModelRef(id: 'claude-sonnet', providerId: 'anthropic'),
);

/// A session living on a running orb (spec §9.2), built per call so each test
/// gets its own list (a `const` fixture would be canonicalised in the cache).
Session _orbSession() => Session(
  id: 'ses_orb1',
  title: 'working in the orb',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 100,
  location: '/code/app',
  active: false,
  orb: 'orb_1',
);

/// A scripted [SessionsRepository] for the tab tests.
class _FakeSessionsRepository extends SessionsRepository {
  _FakeSessionsRepository({this.rows = const [], this.projectRows = const []})
    : store = <String, num>{},
      super(Uri.parse('http://bridge.test/'));

  /// The rows the client returns; delete mutates it, like a re-fetch would
  /// see.
  final List<Session> rows;

  /// The project list the `projects()` call returns (spec #407, T6): the
  /// per-project arm toggle resolves each group's repo identity from these
  /// rows' canonical directories. Defaults to empty (no resolvable checkouts,
  /// no arm toggle).
  final List<Project> projectRows;

  /// The bridge's order store, emulated (issue #238): the pinned positions,
  /// keyed by session id. A test seeds it with the bridge's persisted store
  /// when its rows come from a real read (the store's contents are what the
  /// read's pinned block encodes); a successful `setOrder` writes (or
  /// clears) its entry. A `list` read reflects it, like the real bridge's
  /// `SessionsRepository.list` — which derives each row's `pinned` fact from
  /// the store.
  final Map<String, num> store;

  Object? listError;
  Object? deleteError;
  Object? createError;
  Object? createDirectoryError;
  Object? moveError;

  final List<String> deleted = [];
  final List<String> created = [];
  final List<String> createdIn = [];
  final List<(String, String)> moved = [];
  final List<(String, String)> prompts = [];
  final List<(String, String, PermissionReply)> replies = [];

  /// The archive calls (`archive`), in order (issue #235's Archive /
  /// Unarchive): the id and the flag it was asked to carry.
  final List<(String, bool)> archivedCalls = [];

  /// When set, `archive` throws it (the failure the row's action reports).
  Object? archiveError;

  var listCalls = 0;

  /// When set, the next `list` call awaits it before returning its snapshot
  /// (the snapshot is captured at entry, like a server read whose response
  /// is delayed): holds one load in flight while another completes.
  Completer<void>? listGate;

  /// The cancel calls (`cancel`), in order (issue #165's row Stop).
  final List<String> cancelled = [];

  /// When set, `cancel` throws it (the failure the row Stop reports).
  Object? cancelError;

  /// When set, `cancel` awaits it before returning (the cancel held in flight,
  /// to sequence it against the row's busy state).
  Completer<void>? cancelGate;

  /// The order writes (`setOrder`), in order (issue #238's row pin): the
  /// (id, position) pairs.
  final List<(String, num?)> orderWrites = [];

  /// When set, `setOrder` throws it (the failure the row pin reports).
  Object? orderError;

  /// When set, `setOrder` awaits it before returning (the order write held in
  /// flight, to sequence it against the row's busy state).
  Completer<void>? orderGate;

  @override
  Future<List<Session>> list() async {
    listCalls++;
    final error = listError;
    if (error is Object) throw error;
    // A fresh snapshot on every call, like the real client (which decodes a
    // new list per request): the tab's held rows are not the fake's list.
    //
    // The home-list read (issue #237/238) is the real bridge's, not a copy:
    // each row's `pinned` fact is derived from the order store like
    // `SessionsRepository.list` derives it (a row is pinned when its flag is set
    // or the store holds a position for it), the rows are sorted with the
    // bridge's own comparator, and the result goes out the wire contract
    // (each row's `toJson`) and back through the client's real
    // `decodeSessionList` — the fake exercises the production decode rather
    // than handing the UI pre-built rows. So a re-fetch (a delete, a move, a
    // missed create) returns the row in its pinned place, exactly like the
    // real bridge's `list`.
    final pinned = [
      for (final row in rows)
        row.copyWith(pinned: row.pinned || store.containsKey(row.id)),
    ];
    pinned.sort(
      (a, b) => bridge_sessions.SessionsRepository.homeListOrder(
        a,
        b,
        (id) => store[id],
      ),
    );
    final snapshot = decodeSessionList([
      for (final row in pinned) row.toJson(),
    ]);
    final gate = listGate;
    if (gate != null) {
      listGate = null;
      await gate.future;
    }
    return snapshot;
  }

  @override
  Future<List<Project>> projects() async => projectRows;

  @override
  Future<void> cancel(String id) async {
    final gate = cancelGate;
    if (gate != null) await gate.future;
    cancelled.add(id);
    final error = cancelError;
    if (error is Object) throw error;
  }

  @override
  Future<void> setOrder(String id, num? position) async {
    final gate = orderGate;
    if (gate != null) await gate.future;
    orderWrites.add((id, position));
    final error = orderError;
    if (error is Object) throw error;
    // The bridge's order store: a successful write records (or clears) the
    // row's position, which a later `list` read reflects (pinned-first).
    if (position == null) {
      store.remove(id);
    } else {
      store[id] = position;
    }
  }

  @override
  Future<Session> create(String projectId) async {
    final error = createError;
    if (error is Object) throw error;
    created.add(projectId);
    final session = Session(
      id: 'ses_new',
      title: 'new from the app',
      project: SessionProject(id: projectId, name: 'app'),
      created: 500,
      location: '/code/app',
      active: false,
    );
    rows.insert(0, session);
    return session;
  }

  @override
  Future<Session> createInDirectory(String directory) async {
    final error = createDirectoryError;
    if (error is Object) throw error;
    createdIn.add(directory);
    final session = Session(
      id: 'ses_new_dir',
      title: 'new in $directory',
      project: SessionProject(id: 'p_dir', name: 'p_dir'),
      created: 500,
      location: directory,
      active: false,
    );
    rows.insert(0, session);
    return session;
  }

  @override
  Future<void> archive(String id, bool archived) async {
    archivedCalls.add((id, archived));
    final error = archiveError;
    if (error is Object) throw error;
    // Like the bridge's state change: the row's flag carries the call.
    final index = rows.indexWhere((s) => s.id == id);
    if (index != -1) rows[index] = rows[index].copyWith(archived: archived);
  }

  @override
  Future<void> delete(String id) async {
    final error = deleteError;
    if (error is Object) throw error;
    deleted.add(id);
    rows.removeWhere((s) => s.id == id);
  }

  @override
  Future<void> moveToOrb(String id, String orbName) async {
    final error = moveError;
    if (error is Object) throw error;
    moved.add((id, orbName));
    // The move preserves the session id and every row fact but its orb: the
    // bridge re-reads the row with its orb set (issue #238's move test relies
    // on this — the pin keys on the id, so the pinned place must hold).
    final index = rows.indexWhere((s) => s.id == id);
    if (index == -1) return;
    final existing = rows[index];
    rows[index] = Session(
      id: existing.id,
      title: existing.title,
      project: existing.project,
      created: existing.created,
      location: existing.location,
      active: existing.active,
      orb: orbName,
      waiting: existing.waiting,
      pinned: existing.pinned,
      archived: existing.archived,
    );
  }

  @override
  Future<SessionDetail> getDetail(String id) async => SessionDetail(
    id: id,
    title: 'detail',
    location: '/detail',
    cost: 0.01,
    tokens: TokenUsage(
      input: 1,
      output: 2,
      reasoning: 0,
      cacheRead: 0,
      cacheWrite: 0,
    ),
    outcome: null,
  );

  /// The history the detail pane reads for a selected session (issue #805:
  /// tests can script an in-flight retry row).
  List<SessionMessage> messagesResult = const [
    SessionMessage(role: 'user', text: 'hello'),
  ];

  @override
  Future<List<SessionMessage>> getMessages(String id) async => messagesResult;

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    return MessagePage(messages: messagesResult, nextCursor: null);
  }

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {
    prompts.add((id, text));
  }

  /// The pending permission requests / question forms [getPermissions] and
  /// [getQuestions] answer (the waiting dot's source, issue #209); the tab
  /// re-derives a row's waiting fact from these on the permission/question
  /// events, the same endpoints the structured view consumes.
  List<PermissionRequest> permissionsResult = const [];
  List<QuestionForm> questionsResult = const [];

  @override
  Future<List<PermissionRequest>> getPermissions(String id) async =>
      permissionsResult;

  @override
  Future<void> replyPermission(
    String id,
    String requestID,
    PermissionReply reply,
  ) async {
    replies.add((id, requestID, reply));
  }

  @override
  Future<List<QuestionForm>> getQuestions(String id) async => questionsResult;

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) async {}

  @override
  Future<void> dismissQuestion(String id, String formID) async {}
}

/// A scripted [FsRepository] for the tab tests (no real bridge).
class _FakeFsClient extends FsRepository {
  _FakeFsClient({
    this.drivesResult = const [],
    this.subdirectoriesResult = const {},
  }) : super(Uri.parse('http://bridge.test/'));

  /// The drives (the picker's top level).
  final List<String> drivesResult;

  /// The subdirectories, keyed by the directory asked for.
  final Map<String, List<String>> subdirectoriesResult;

  Object? drivesError;
  Object? subdirectoriesError;
  Object? createDirectoryError;

  var drivesCalls = 0;
  final List<String> subdirectoriesCalls = [];
  final List<String> createdDirectories = [];

  @override
  Future<List<String>> drives() async {
    drivesCalls++;
    final error = drivesError;
    if (error is Object) throw error;
    return drivesResult;
  }

  @override
  Future<List<String>> subdirectories(String path) async {
    subdirectoriesCalls.add(path);
    final error = subdirectoriesError;
    if (error is Object) throw error;
    return subdirectoriesResult[path] ?? const [];
  }

  @override
  Future<void> createDirectory(String path) async {
    final error = createDirectoryError;
    if (error is Object) throw error;
    createdDirectories.add(path);
  }
}

/// A scripted [EventSource] for the tab tests (no real SSE connection).
class _FakeEventsSource implements EventSource {
  final _controller = StreamController<BridgeEvent>.broadcast();
  final _gaps = StreamController<SessionGap>.broadcast();
  final _reconnected = StreamController<void>.broadcast();

  @override
  Stream<BridgeEvent> get events => _controller.stream;

  @override
  Stream<SessionGap> get gaps => _gaps.stream;

  @override
  Stream<void> get reconnected => _reconnected.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {
    await _controller.close();
    await _gaps.close();
    await _reconnected.close();
  }

  /// Emits a successful reconnect (issue #797).
  void emitReconnect() => _reconnected.add(null);

  /// Emits a bridge event on the stream frontier (the tab's own list
  /// subscription and the detail pane's both hear it).
  void emit(BridgeEvent event) => _controller.add(event);

  /// How often the tab forced a fresh connection (issue #41, foreground).
  var reconnectCalls = 0;

  @override
  Future<void> reconnect() async {
    reconnectCalls++;
  }
}

Future<_FakeSessionsRepository> _pumpTab(
  WidgetTester tester, {
  List<Session> rows = const [],
  List<Project> projects = const [],
  _FakeEventsSource? events,
  _FakeFsClient? fs,
  _FakeOrbsRepository? orbs,
  SettingsRepository? settings,
  AppMode? mode,
  VoidCallback? onAfkChanged,
  Future<String?> Function(Directory)? repoIdentity,
}) async {
  final client = _FakeSessionsRepository(
    rows: List<Session>.of(rows),
    projectRows: List<Project>.of(projects),
  );
  await tester.pumpWidget(
    ProviderScope(
      // The tab reads its data layer from the app-level kept-alive providers
      // (issue #467); the constructor-injection fakes map one-to-one onto
      // overrides of those providers. The mode entry and the root's
      // imperative actions (issue #469 — the old `mode` / `onAfkChanged`
      // params) do the same; a `null` mode or callback is a no-op, as the
      // bag's null tolerance matches the old null param.
      overrides: [
        sessionsProvider.overrideWithValue(client),
        eventsSourceProvider.overrideWithValue(events ?? _FakeEventsSource()),
        fsProvider.overrideWithValue(fs ?? _FakeFsClient()),
        orbsProvider.overrideWithValue(orbs ?? _FakeOrbsRepository()),
        appSettingsProvider.overrideWithValue(settings),
        appModeProvider.overrideWithValue(AppModeEntry(mode: mode)),
        appActionsProvider.overrideWithValue(
          AppActionsBag(onAfkChanged: onAfkChanged),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(body: SessionsTab(repoIdentity: repoIdentity)),
      ),
    ),
  );
  await tester.pump();
  return client;
}

/// Pumps the tab on a narrow (phone-sized) surface (issue #133), below the
/// responsive breakpoint, and returns the client. The surface is reset by the
/// caller's `addTearDown(tester.view.reset)` — a bare `reset()` (no argument)
/// is safe whether or not the surface was actually changed.
Future<_FakeSessionsRepository> _pumpTabNarrow(
  WidgetTester tester, {
  Size surfaceSize = const Size(390, 844),
  List<Session> rows = const [],
  _FakeEventsSource? events,
  _FakeFsClient? fs,
  _FakeOrbsRepository? orbs,
  SettingsRepository? settings,
}) async {
  final client = _FakeSessionsRepository(rows: List<Session>.of(rows));
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1.0;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionsProvider.overrideWithValue(client),
        eventsSourceProvider.overrideWithValue(events ?? _FakeEventsSource()),
        fsProvider.overrideWithValue(fs ?? _FakeFsClient()),
        orbsProvider.overrideWithValue(orbs ?? _FakeOrbsRepository()),
        appSettingsProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(home: Scaffold(body: SessionsTab())),
    ),
  );
  await tester.pump();
  return client;
}

class _FakeOrbsRepository extends OrbsRepository {
  _FakeOrbsRepository({this.orbs = const []})
    : super(Uri.parse('http://bridge.test/'));

  final List<OrbRecord> orbs;
  Object? listError;
  var listCalls = 0;

  /// The (issue #98) workspace-export script: the path [export] answers
  /// with, an error to throw, and a gate to hold the call in flight.
  String exportResult = '/code/app/api-orb-20250101-000000UTC.tar.gz';
  Object? exportError;
  final List<String> exported = [];

  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async {
    listCalls++;
    final error = listError;
    if (error is Object) throw error;
    return orbs;
  }

  @override
  Future<String> export(String id) async {
    exported.add(id);
    final error = exportError;
    if (error is Object) throw error;
    return exportResult;
  }
}

void main() {
  group('SessionsTab', () {
    group('home list', () {
      testWidgets(
        'every session sits in its project group, newest first, no captions',
        (tester) async {
          await _pumpTab(
            tester,
            rows: [_four, _two, _three, _one], // newest first, as delivered
          );

          // Project sections, newest activity first, with counts. p1 has an
          // active session (_two), so its count carries the active suffix
          // (issue #207); p2 has none, so it stays the bare count.
          expect(find.byKey(const ValueKey('project-p1')), findsOneWidget);
          expect(find.byKey(const ValueKey('project-p2')), findsOneWidget);
          expect(find.text('app'), findsOneWidget);
          expect(find.text('infra'), findsOneWidget);
          expect(find.text('3 sessions (1 active)'), findsOneWidget);
          expect(find.text('1 session'), findsOneWidget);

          // Within the app group: newest first.
          final four = tester
              .getTopLeft(find.byKey(const ValueKey('session-ses_4')))
              .dy;
          final one = tester
              .getTopLeft(find.byKey(const ValueKey('session-ses_1')))
              .dy;
          expect(four, lessThan(one));

          // Every session row and its location are visible.
          expect(find.text('new from the app'), findsOneWidget);
          expect(find.text('refactor auth'), findsOneWidget);
          expect(find.text('fix the flaky test'), findsOneWidget);
          expect(find.text('docker logs'), findsOneWidget);
          expect(find.text('/code/infra'), findsOneWidget);

          // No "App-launched" captions anywhere.
          expect(find.textContaining('App-launched'), findsNothing);

          // Each group carries its own New session action.
          expect(find.byKey(const ValueKey('session-new-p1')), findsOneWidget);
          expect(find.byKey(const ValueKey('session-new-p2')), findsOneWidget);
        },
      );

      testWidgets('no Closed section: closed rows sit in their project group', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_two, _three]);

        expect(find.byKey(const ValueKey('closed-section')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_2')), findsOneWidget);
        expect(find.textContaining('App-launched'), findsNothing);
      });

      testWidgets('shows the active indicator only on active sessions', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_two, _one]);
        expect(find.byKey(const ValueKey('active-ses_2')), findsOneWidget);
        expect(find.byKey(const ValueKey('active-ses_1')), findsNothing);
      });
    });

    group('new project (issue #54)', () {
      testWidgets('browse the drives, create here, open the structured view', (
        tester,
      ) async {
        final fs = _FakeFsClient(
          drivesResult: const ['/proj'],
          subdirectoriesResult: const {
            '/proj': ['/proj/one'],
          },
        );
        final client = await _pumpTab(tester, fs: fs);

        await tester.tap(find.byKey(const ValueKey('sessions-new')));
        await tester.pumpAndSettle();

        // The dialog opens at the drives level, fed by GET /api/fs/drives.
        expect(
          find.byKey(const ValueKey('new-project-dialog')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('dir-/proj')), findsOneWidget);
        expect(fs.drivesCalls, 1);

        // Descend one level into the drive.
        await tester.tap(find.byKey(const ValueKey('dir-/proj')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('dir-/proj/one')), findsOneWidget);
        expect(fs.subdirectoriesCalls, ['/proj']);

        // "Create here" creates at the directory on screen; the
        // structured view opens on the new session in the detail pane.
        await tester.tap(find.byKey(const ValueKey('new-project-create')));
        await tester.pumpAndSettle();

        expect(client.createdIn, ['/proj']);
        expect(find.byType(StructuredSessionScreen), findsNothing);
        expect(find.byType(StructuredSessionPanel), findsOneWidget);
        expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('session-ses_new_dir')),
          findsOneWidget,
        );
      });

      testWidgets(
        'a group\'s New session button creates in its project, no dialog',
        (tester) async {
          final client = await _pumpTab(tester, rows: [_one]);

          await tester.tap(find.byKey(const ValueKey('session-new-p1')));
          await tester.pumpAndSettle();

          // No dialog: created straight in the group's project, and the
          // structured view opens on the new session in the detail pane.
          expect(
            find.byKey(const ValueKey('new-project-dialog')),
            findsNothing,
          );
          expect(client.created, ['p1']);
          expect(find.byType(StructuredSessionScreen), findsNothing);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
          expect(find.byKey(const ValueKey('session-ses_new')), findsOneWidget);
        },
      );

      testWidgets('canceling the dialog creates nothing', (tester) async {
        final fs = _FakeFsClient(drivesResult: const ['/proj']);
        final client = await _pumpTab(tester, fs: fs);

        await tester.tap(find.byKey(const ValueKey('sessions-new')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(client.createdIn, isEmpty);
        expect(client.created, isEmpty);
        expect(find.byKey(const ValueKey('new-project-dialog')), findsNothing);
      });

      testWidgets('a create failure shows a snackbar and no view', (
        tester,
      ) async {
        final fs = _FakeFsClient(drivesResult: const ['/proj']);
        final client = await _pumpTab(tester, fs: fs);
        client.createDirectoryError = const SessionsRepositoryError(
          404,
          'no such directory',
        );

        await tester.tap(find.byKey(const ValueKey('sessions-new')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('dir-/proj')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('new-project-create')));
        await tester.pumpAndSettle();

        expect(client.createdIn, isEmpty);
        expect(
          find.textContaining('Could not create the project'),
          findsOneWidget,
        );
        expect(find.byType(StructuredSessionScreen), findsNothing);
      });
    });

    group('row taps', () {
      testWidgets(
        'tapping a row shows its structured view in the right pane and the '
        'list stays visible (issue #131)',
        (tester) async {
          await _pumpTab(tester, rows: [_four]);

          // No session selected yet: the empty-state hint is shown.
          expect(
            find.byKey(const ValueKey('sessions-detail-empty')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const ValueKey('session-ses_4')));
          await tester.pumpAndSettle();

          // The detail opens in the pane (no navigator push); the list stays.
          expect(find.byType(StructuredSessionScreen), findsNothing);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('sessions-detail-empty')),
            findsNothing,
          );
          // The session row is still visible in the list.
          expect(find.byKey(const ValueKey('session-ses_4')), findsOneWidget);
        },
      );

      group('multi-selection mode (issue #789)', () {
        testWidgets('the Select button enters the mode; taps pick rows '
            'without opening the detail pane', (tester) async {
          await _pumpTab(tester, rows: [_one, _two]); // _two is active.
          expect(
            find.byKey(const ValueKey('sessions-select-mode')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('sessions-done-selection')),
            findsNothing,
          );

          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('sessions-select-mode')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('sessions-done-selection')),
            findsOneWidget,
          );
          expect(find.text('0 selected'), findsOneWidget);
          // Row actions are hidden in the mode.
          expect(find.byKey(const ValueKey('stop-ses_2')), findsNothing);
          expect(find.byKey(const ValueKey('pin-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('menu-ses_1')), findsNothing);

          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_2')));
          await tester.pumpAndSettle();
          expect(find.text('2 selected'), findsOneWidget);
          // Taps picked rows; the detail pane did not open.
          expect(
            find.byKey(const ValueKey('sessions-detail-empty')),
            findsOneWidget,
          );
          expect(find.byType(StructuredSessionPanel), findsNothing);
          expect(
            find.byKey(const ValueKey('multi-select-ses_1')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('multi-select-ses_2')),
            findsOneWidget,
          );

          // Tapping a picked row toggles it off.
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(find.text('1 selected'), findsOneWidget);
        });

        testWidgets('a long-press enters the mode picking that row', (
          tester,
        ) async {
          await _pumpTab(tester, rows: [_one, _two]);

          await tester.longPress(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('sessions-done-selection')),
            findsOneWidget,
          );
          expect(find.text('1 selected'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('multi-select-ses_1')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('sessions-detail-empty')),
            findsOneWidget,
          );
        });

        testWidgets('Done leaves the mode and a tap opens the detail again', (
          tester,
        ) async {
          await _pumpTab(tester, rows: [_one, _two]);
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(find.text('1 selected'), findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey('sessions-done-selection')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('sessions-select-mode')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('sessions-done-selection')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('multi-select-ses_1')),
            findsNothing,
          );

          // Single-selection behaviour is restored.
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
        });

        testWidgets('the pick survives a refresh for still-present rows', (
          tester,
        ) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one, _two],
            events: events,
          );
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(find.text('1 selected'), findsOneWidget);

          events.emit(
            BridgeEvent(
              id: 'evt_created',
              created: 0,
              type: 'session.created',
              data: const {},
              durable: const Durable(aggregateID: 'ses_1', seq: 1),
            ),
          );
          await tester.pumpAndSettle();
          expect(client.listCalls, 2); // The refresh ran.
          expect(
            find.byKey(const ValueKey('sessions-done-selection')),
            findsOneWidget,
          );
          expect(find.text('1 selected'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('multi-select-ses_1')),
            findsOneWidget,
          );
        });
      });

      group('batch pin and archive (issue #790)', () {
        testWidgets('batch pin pins every selected session and exits the '
            'mode', (tester) async {
          final client = await _pumpTab(tester, rows: [_one, _two]);
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_2')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('sessions-batch-pin')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const ValueKey('sessions-batch-pin')));
          await tester.pumpAndSettle();

          expect(client.orderWrites.map((w) => w.$1).toSet(), {
            'ses_1',
            'ses_2',
          });
          expect(
            client.orderWrites.every((w) => w.$2 != null && w.$2! > 0),
            isTrue,
          );
          expect(
            find.byKey(const ValueKey('sessions-select-mode')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('sessions-batch-pin')),
            findsNothing,
          );
        });

        testWidgets('batch archive archives every selected session when none '
            'is active', (tester) async {
          final client = await _pumpTab(tester, rows: [_one, _three]);
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_3')));
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey('sessions-batch-archive')),
          );
          await tester.pumpAndSettle();

          expect(client.archivedCalls, [('ses_3', true), ('ses_1', true)]);
          expect(
            find.byKey(const ValueKey('sessions-select-mode')),
            findsOneWidget,
          );
        });

        testWidgets('batch archive warns when a selected session is active '
            'and does nothing until confirmed', (tester) async {
          final client = await _pumpTab(tester, rows: [_one, _two]);
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_2')));
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey('sessions-batch-archive')),
          );
          await tester.pumpAndSettle();

          // The warning appears before any archive call (_two is active).
          expect(find.textContaining('1 active session'), findsOneWidget);
          expect(client.archivedCalls, isEmpty);

          // Cancelling archives nothing and keeps the selection.
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(client.archivedCalls, isEmpty);
          expect(find.text('2 selected'), findsOneWidget);

          // Confirming archives every selected session.
          await tester.tap(
            find.byKey(const ValueKey('sessions-batch-archive')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Archive'));
          await tester.pumpAndSettle();
          expect(client.archivedCalls, [('ses_2', true), ('ses_1', true)]);
        });
      });

      group('batch delete (issue #791)', () {
        testWidgets('batch delete requires confirmation and deletes every '
            'selected session only when confirmed', (tester) async {
          final client = await _pumpTab(tester, rows: [_one, _two]);
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_2')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('sessions-batch-delete')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const ValueKey('sessions-batch-delete')));
          await tester.pumpAndSettle();

          // Confirmation appears before any delete call.
          expect(find.text('Delete 2 sessions?'), findsOneWidget);
          expect(client.deleted, isEmpty);

          // Cancelling deletes nothing and keeps the selection.
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(client.deleted, isEmpty);
          expect(find.text('2 selected'), findsOneWidget);

          // Confirming deletes every selected session, in rows order.
          await tester.tap(find.byKey(const ValueKey('sessions-batch-delete')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Delete'));
          await tester.pumpAndSettle();
          expect(client.deleted, ['ses_2', 'ses_1']);
          expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('session-ses_2')), findsNothing);
          expect(
            find.byKey(const ValueKey('sessions-select-mode')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('sessions-batch-delete')),
            findsNothing,
          );
        });

        testWidgets('batch delete is hidden with no selection', (tester) async {
          await _pumpTab(tester, rows: [_one, _two]);
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('sessions-batch-delete')),
            findsNothing,
          );
        });

        testWidgets('a failed batch delete shows a snackbar and keeps the '
            'selection', (tester) async {
          final client = await _pumpTab(tester, rows: [_one, _two]);
          client.deleteError = const SessionsRepositoryError(500, 'boom');
          await tester.tap(find.byKey(const ValueKey('sessions-select-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const ValueKey('sessions-batch-delete')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Delete'));
          await tester.pumpAndSettle();

          expect(client.deleted, isEmpty);
          expect(
            find.textContaining('Could not delete the session'),
            findsOneWidget,
          );
          expect(find.text('1 selected'), findsOneWidget);
          expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
        });
      });

      testWidgets(
        'tapping an external row shows the history, cost bar, and prompt in '
        'the pane (issue #131)',
        (tester) async {
          await _pumpTab(tester, rows: [_one, _three]);

          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();

          // The structured view shows the history, the cost bar, and the
          // always-enabled prompt input — in the pane, no navigator route.
          expect(find.byType(StructuredSessionScreen), findsNothing);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.text('You'), findsOneWidget);
          expect(find.text('hello'), findsOneWidget);
          expect(find.text('Cost \$0.0100'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('structured-prompt-input')),
            findsOneWidget,
          );
          // The prompt bar's action is now the Stop control (issue #199):
          // always visible in the Send button's old position (the header's
          // Stop is gone).
          expect(find.byKey(const ValueKey('structured-stop')), findsOneWidget);
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
        },
      );

      testWidgets(
        'selecting another session swaps the detail pane in place, no push/pop '
        '(issue #131)',
        (tester) async {
          await _pumpTab(tester, rows: [_one, _three]);

          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          // The panel shows ses_1's title in its header.
          expect(find.text('fix the flaky test'), findsWidgets);

          // Select a different session: the pane swaps in place.
          await tester.tap(find.byKey(const ValueKey('session-ses_3')));
          await tester.pumpAndSettle();

          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.byType(StructuredSessionScreen), findsNothing);
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
          // The pane now shows ses_3's title.
          expect(find.text('docker logs'), findsWidgets);
          // The list still shows both rows.
          expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
          expect(find.byKey(const ValueKey('session-ses_3')), findsOneWidget);
        },
      );
    });

    group('embedded retry line (issue #805)', () {
      // The reported #879-shaped failure: provider output validation failed on
      // a non-finite value, the error carries no `response.body` and embeds
      // the provider's long JSON payload in `message` instead — attempt 3 on
      // an orb session, read in French through the real `SessionsTab` host.
      const nonFiniteBody =
          '{"id":"chatcmpl-9f1b2c","object":"chat.completion","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":"","tool_calls":[{"id":"call_1","type":"function","function":{"name":"write","arguments":"{\\"path\\":\\"/x\\",\\"value\\":NaN}"}}]}}],"usage":{"prompt_tokens":1234,"completion_tokens":567,"total_tokens":1801}}';
      const nonFiniteMessage = 'Non-finite model output: $nonFiniteBody';
      const retryError = StructuredError(
        type: 'provider.invalid-output',
        message: nonFiniteMessage,
        status: 200,
      );
      final retryHistory = [
        const SessionMessage(
          id: 'msg_u',
          role: 'user',
          text: 'Reply with exactly: one',
          created: 1794332639928,
        ),
        const SessionMessage(
          id: 'msg_a',
          role: 'assistant',
          created: 1794332643517,
          retry: MessageRetry(attempt: 3, at: 1794332647492, error: retryError),
        ),
      ];
      final notice = find.byKey(const ValueKey('message-retry'));
      Text noticeLine(WidgetTester tester) => tester.widget<Text>(
        find.descendant(of: notice, matching: find.byType(Text)),
      );

      testWidgets(
        'tap expands and collapses the long message body on an orb session '
        'in French (issue #805)',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final settings = await SettingsRepository.load();
          settings.locale = AppLocale.french;
          // The sidebar is collapsed and the session is opened through a deep
          // link: the real tab host renders the detail pane without the list
          // pane (which overflows in French with the test font).
          settings.sessionsSidebarCollapsed = true;
          final client = _FakeSessionsRepository(rows: [_orbSession()])
            ..messagesResult = retryHistory;
          final container = ProviderContainer(
            overrides: [
              sessionsProvider.overrideWithValue(client),
              eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
              fsProvider.overrideWithValue(_FakeFsClient()),
              orbsProvider.overrideWithValue(_FakeOrbsRepository()),
              appSettingsProvider.overrideWithValue(settings),
              appModeProvider.overrideWithValue(const AppModeEntry()),
              appActionsProvider.overrideWithValue(const AppActionsBag()),
            ],
          );
          container
              .read(deepLinkTargetProvider.notifier)
              .apply(DeepLink.session('ses_orb1'));

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(home: Scaffold(body: SessionsTab())),
            ),
          );
          // The panel's history future resolves over a few frames; pump
          // manually rather than settle, since the live turn tick and retry
          // poll timers never settle.
          for (var i = 0; i < 5; i++) {
            await tester.pump();
          }

          expect(
            find.byKey(const ValueKey('sessions-list-pane')),
            findsNothing,
          );
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(notice, findsOneWidget);
          // Collapsed: the French copy on one line.
          var line = noticeLine(tester);
          expect(line.data, startsWith('Nouvelle tentative due · essai 3 · '));
          expect(line.maxLines, 1);

          // Tap: the line expands to the full message (the reported failure:
          // before the fix the tap leaves the line truncated).
          await tester.tap(notice);
          await tester.pump();
          line = noticeLine(tester);
          expect(line.maxLines, isNull);
          expect(line.data, contains(nonFiniteMessage));
          expect(find.byIcon(Icons.expand_less), findsOneWidget);

          // Tap again: back to the truncated one-line form — the long JSON is
          // cut short with an ellipsis and the expand affordance.
          await tester.tap(notice);
          await tester.pump();
          line = noticeLine(tester);
          expect(line.maxLines, 1);
          expect(line.data, isNot(contains(nonFiniteBody)));
          expect(line.data, endsWith('…'));
          expect(find.byIcon(Icons.expand_more), findsOneWidget);

          // Dispose the active panel and its container so the turn tick and
          // retry poll timers are cancelled.
          await tester.pumpWidget(const SizedBox());
          container.dispose();
        },
      );
    });

    group('embedded turn-failure body (issue #806)', () {
      // The audit counterpart of the #805 retry line: the turn-failure
      // block's provider body (three lines, expand on tap) checked against
      // the retry-line root cause in the real `SessionsTab` host. The #879-
      // shaped terminal failure carries no `response.body` and embeds the
      // provider's long JSON in `message` instead; the rate-limit shape
      // carries the body and exercises the expand/collapse.
      const nonFiniteBody =
          '{"id":"chatcmpl-9f1b2c","object":"chat.completion","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":"","tool_calls":[{"id":"call_1","type":"function","function":{"name":"write","arguments":"{\\"path\\":\\"/x\\",\\"value\\":NaN}"}}]}}],"usage":{"prompt_tokens":1234,"completion_tokens":567,"total_tokens":1801}}';
      const nonFiniteMessage = 'Non-finite model output: $nonFiniteBody';
      // A provider raw body for the error shape that carries one (the 429).
      const rateLimitBody =
          '{"error":{"message":"Rate limit reached for gpt-4o in organization org-abc on requests per min (RPM): limit 3, current usage 5. Please retry after 20 seconds.","type":"requests","param":null,"code":"rate_limit_exceeded"}}';
      final failureBlock = find.byKey(const ValueKey('turn-failure'));
      final bodyKey = find.byKey(const ValueKey('turn-failure-body'));
      Text bodyText(WidgetTester tester) => tester.widget<Text>(
        find.descendant(of: bodyKey, matching: find.byType(Text)),
      );

      // The harness the #805 repro established: French locale, orb session,
      // collapsed sidebar (the list pane overflows in French with the test
      // font), deep link into the detail pane, manual pumps — the history
      // future resolves over a few frames and settle never completes.
      Future<ProviderContainer> pumpFailedTurn(
        WidgetTester tester,
        List<SessionMessage> history,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;
        settings.sessionsSidebarCollapsed = true;
        final client = _FakeSessionsRepository(rows: [_orbSession()])
          ..messagesResult = history;
        final container = ProviderContainer(
          overrides: [
            sessionsProvider.overrideWithValue(client),
            eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
            fsProvider.overrideWithValue(_FakeFsClient()),
            orbsProvider.overrideWithValue(_FakeOrbsRepository()),
            appSettingsProvider.overrideWithValue(settings),
            appModeProvider.overrideWithValue(const AppModeEntry()),
            appActionsProvider.overrideWithValue(const AppActionsBag()),
          ],
        );
        container
            .read(deepLinkTargetProvider.notifier)
            .apply(DeepLink.session('ses_orb1'));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(home: Scaffold(body: SessionsTab())),
          ),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump();
        }

        expect(find.byKey(const ValueKey('sessions-list-pane')), findsNothing);
        expect(find.byType(StructuredSessionPanel), findsOneWidget);
        return container;
      }

      testWidgets(
        'the turn-failure body expands and collapses on tap in the real host '
        '(issue #806)',
        (tester) async {
          // The exhausted-retry shape: the terminal error rides the assistant
          // row (the closing idle marker carries no error), so the block
          // renders on it; the error carries the provider's raw body.
          final history = [
            const SessionMessage(
              id: 'msg_u',
              role: 'user',
              text: 'Reply with exactly: one',
              created: 1794332639928,
            ),
            const SessionMessage(
              id: 'msg_a',
              role: 'assistant',
              created: 1794332643517,
              error: StructuredError(
                type: 'provider.rate-limit',
                message: 'Provider request failed with HTTP 429: (see body)',
                status: 429,
                body: rateLimitBody,
              ),
            ),
            const SessionMessage(id: 'msg_i', role: 'idle', outcome: 'failed'),
          ];
          final container = await pumpFailedTurn(tester, history);

          expect(failureBlock, findsOneWidget);
          // The terminal line is the provider's message, verbatim.
          expect(
            find.text('Provider request failed with HTTP 429: (see body)'),
            findsOneWidget,
          );
          // The body renders, truncated by default (three lines, ellipsis).
          expect(bodyKey, findsOneWidget);
          var body = bodyText(tester);
          expect(body.data, rateLimitBody);
          expect(body.maxLines, 3);

          // Tap: the body expands to the full string (no clamp).
          await tester.tap(bodyKey);
          await tester.pump();
          body = bodyText(tester);
          expect(body.data, rateLimitBody);
          expect(body.maxLines, isNull);

          // Tap again: back to the clamped three-line form.
          await tester.tap(bodyKey);
          await tester.pump();
          body = bodyText(tester);
          expect(body.data, rateLimitBody);
          expect(body.maxLines, 3);

          // Dispose the active panel and its container so the timers are
          // cancelled.
          await tester.pumpWidget(const SizedBox());
          container.dispose();
        },
      );

      testWidgets(
        'the #879-shaped body-less terminal error renders its long message '
        'verbatim with no truncated-but-dead tap (issue #806)',
        (tester) async {
          // The reported error shape at the terminal boundary: no
          // `response.body`, the provider's long JSON embedded in `message`.
          final history = [
            const SessionMessage(
              id: 'msg_u',
              role: 'user',
              text: 'Reply with exactly: one',
              created: 1794332639928,
            ),
            const SessionMessage(
              id: 'msg_a',
              role: 'assistant',
              created: 1794332643517,
              error: StructuredError(
                type: 'provider.invalid-output',
                message: nonFiniteMessage,
                status: 200,
              ),
            ),
            const SessionMessage(id: 'msg_i', role: 'idle', outcome: 'failed'),
          ];
          final container = await pumpFailedTurn(tester, history);

          expect(failureBlock, findsOneWidget);
          // The reported error's type, from the durable state.
          expect(find.text('provider.invalid-output'), findsOneWidget);
          // The terminal line is the provider's message verbatim — the long
          // JSON embedded in it renders whole and unclamped (the TUI's
          // verbatim copy): the block never truncates the message, so there
          // is nothing to expand and no dead tap. The #805 mismatch (the
          // tap gated on `error.body` while truncation shows elsewhere)
          // cannot arise here: the body line and its tap share the one
          // source, and the message is never truncated.
          final message = find.text(nonFiniteMessage);
          expect(message, findsOneWidget);
          expect(tester.widget<Text>(message).maxLines, isNull);
          // No body line: the error carried no `response.body`.
          expect(bodyKey, findsNothing);

          // Dispose the active panel and its container so the timers are
          // cancelled.
          await tester.pumpWidget(const SizedBox());
          container.dispose();
        },
      );
    });

    group('delete', () {
      testWidgets('delete a session created from the app', (tester) async {
        final client = await _pumpTab(tester, rows: [_four, _one]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_4')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete session…'));
        await tester.pumpAndSettle();

        // No terminal window is involved any more.
        expect(find.textContaining('terminal window'), findsNothing);

        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(client.deleted, ['ses_4']);
        expect(find.byKey(const ValueKey('session-ses_4')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
      });

      testWidgets('delete: confirm removes the session and refreshes', (
        tester,
      ) async {
        final client = await _pumpTab(tester, rows: [_two, _one]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete session…'));
        await tester.pumpAndSettle();

        // No terminal window is mentioned for any session.
        expect(
          find.textContaining('terminal window will be closed'),
          findsNothing,
        );

        // Confirm.
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(client.deleted, ['ses_1']);
        expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_2')), findsOneWidget);
      });

      testWidgets('delete: cancel keeps the session', (tester) async {
        final client = await _pumpTab(tester, rows: [_two, _one]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete session…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(client.deleted, isEmpty);
        expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
      });

      testWidgets('a failed delete shows a snackbar and keeps the row', (
        tester,
      ) async {
        final client = await _pumpTab(tester, rows: [_two, _one]);
        client.deleteError = const SessionsRepositoryError(500, 'boom');

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete session…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(client.deleted, isEmpty);
        expect(
          find.textContaining('Could not delete the session'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
      });
    });

    group('move to orb (issue #97)', () {
      testWidgets('a host row offers Move to orb…; an orb row does not', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_one, _orbOne]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Move to orb…'), findsOneWidget);
        expect(find.text('Delete session…'), findsOneWidget);
        // A tap outside the menu closes it (the barrier).
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_orb1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Move to orb…'), findsNothing);
        expect(find.text('Delete session…'), findsOneWidget);
      });

      testWidgets(
        'naming the target moves the session, refreshes and reports',
        (tester) async {
          final client = await _pumpTab(tester, rows: [_one]);

          await tester.tap(
            find.byKey(const ValueKey('menu-ses_1')),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Move to orb…'));
          await tester.pumpAndSettle();
          expect(find.text('Move to an orb?'), findsOneWidget);

          await tester.enterText(
            find.byKey(const ValueKey('move-to-orb-name')),
            'dev',
          );
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('move-to-orb-confirm')));
          await tester.pumpAndSettle();

          expect(client.moved, [('ses_1', 'dev')]);
          expect(client.listCalls, greaterThanOrEqualTo(2));
          expect(find.text('Session moved to the orb "dev".'), findsOneWidget);
        },
      );

      testWidgets('cancelling the name prompt moves nothing', (tester) async {
        final client = await _pumpTab(tester, rows: [_one]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move to orb…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(client.moved, isEmpty);
        expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
      });

      testWidgets('an empty name is not a confirmation', (tester) async {
        final client = await _pumpTab(tester, rows: [_one]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move to orb…'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('move-to-orb-confirm')));
        await tester.pump();

        // The prompt stays open; nothing was sent.
        expect(find.text('Move to an orb?'), findsOneWidget);
        expect(client.moved, isEmpty);
      });

      testWidgets('a failed move shows the decoded error and keeps the row', (
        tester,
      ) async {
        final client = await _pumpTab(tester, rows: [_one]);
        client.moveError = const SessionsRepositoryError(
          502,
          'exit 1: import conflict',
        );

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move to orb…'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('move-to-orb-name')),
          'dev',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('move-to-orb-confirm')));
        await tester.pumpAndSettle();

        expect(client.moved, isEmpty);
        expect(
          find.text('Could not move the session: exit 1: import conflict'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
      });
    });

    group('search (issue #766)', () {
      final searchField = find.byKey(const ValueKey('sessions-search'));

      testWidgets('search matches title case-insensitively', (tester) async {
        await _pumpTab(tester, rows: [_one, _two, _three]);
        await tester.enterText(searchField, 'REFACTOR');
        await tester.pump();
        expect(find.byKey(const ValueKey('session-ses_2')), findsOneWidget);
        expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_3')), findsNothing);
      });

      testWidgets('search matches project name', (tester) async {
        await _pumpTab(tester, rows: [_one, _two, _three]);
        await tester.enterText(searchField, 'infra');
        await tester.pump();
        expect(find.byKey(const ValueKey('session-ses_3')), findsOneWidget);
        expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_2')), findsNothing);
      });

      testWidgets('search matches model id and provider', (tester) async {
        await _pumpTab(tester, rows: [_modelA, _modelB]);
        await tester.enterText(searchField, 'glm');
        await tester.pump();
        expect(
          find.byKey(const ValueKey('session-ses_model_a')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('session-ses_model_b')), findsNothing);

        await tester.enterText(searchField, 'anthropic');
        await tester.pump();
        expect(
          find.byKey(const ValueKey('session-ses_model_b')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('session-ses_model_a')), findsNothing);
      });

      testWidgets('search respects the Active surface', (tester) async {
        await _pumpTab(tester, rows: [_one, _archivedA]);
        // The archived row matches the query but is on the other surface.
        await tester.enterText(searchField, 'archived alpha');
        await tester.pump();
        expect(find.byKey(const ValueKey('session-ses_arch_a')), findsNothing);
        expect(find.text('No sessions match your search.'), findsOneWidget);
      });

      testWidgets('no match shows the distinct empty-result state', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_one, _two]);
        await tester.enterText(searchField, 'no-such-session');
        await tester.pump();
        expect(find.text('No sessions match your search.'), findsOneWidget);
        expect(find.text('No sessions yet.'), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
      });

      testWidgets('clearing the search restores all rows', (tester) async {
        await _pumpTab(tester, rows: [_one, _two]);
        await tester.enterText(searchField, 'refactor');
        await tester.pump();
        expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);

        await tester.enterText(searchField, '');
        await tester.pump();
        expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
        expect(find.byKey(const ValueKey('session-ses_2')), findsOneWidget);
      });
    });

    group('states', () {
      testWidgets('an unreachable bridge shows the error with a retry', (
        tester,
      ) async {
        final client = _FakeSessionsRepository(rows: const []);
        client.listError = const SessionsRepositoryError(0, 'refused');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sessionsProvider.overrideWithValue(client),
              eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
            ],
            child: const MaterialApp(home: Scaffold(body: SessionsTab())),
          ),
        );
        await tester.pump();

        expect(find.text('Cannot reach the bridge.'), findsOneWidget);

        // The bridge comes back; retry loads the list.
        client.listError = null;
        await tester.tap(find.byKey(const ValueKey('sessions-retry')));
        await tester.pumpAndSettle();
        expect(client.listCalls, 2);
        expect(find.text('No sessions yet.'), findsOneWidget);
      });

      testWidgets('an empty list says there are no sessions', (tester) async {
        await _pumpTab(tester);
        expect(find.text('No sessions yet.'), findsOneWidget);
        expect(find.byKey(const ValueKey('sessions-new')), findsOneWidget);
      });

      testWidgets('without a bridge, points at Settings', (tester) async {
        // No sessions override: the provider is unseeded, so the tab has no
        // repository to point at.
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: Scaffold(body: SessionsTab())),
          ),
        );
        await tester.pump();
        expect(
          find.text('No bridge configured. Set the tunnel URL in Settings.'),
          findsOneWidget,
        );
      });
    });

    group('foreground return (issue #41)', () {
      testWidgets('resumed re-fetches the list', (tester) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(tester, rows: [_one], events: events);
        expect(client.listCalls, 1);
        // The shared stream's reconnection on resume is the app root's
        // (issue #467); the tab only re-fetches, and there is no root here.
        expect(events.reconnectCalls, 0);

        // Android suspends the app and brings it back to the foreground.
        // Valid transitions only (inactive → hidden → paused → hidden →
        // inactive → resumed): the search field's EditableText registers an
        // AppLifecycleListener, which rejects a direct paused → resumed.
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();

        expect(client.listCalls, 2);
      });

      Future<void> suspendAndResume(WidgetTester tester) async {
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
      }

      testWidgets(
        'a host-created session appears on return with no event after '
        'reconnect (issue #796)',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(find.text('refactor auth'), findsNothing);

          // While backgrounded the stream is down and a session is created
          // on the host; its first durable event only establishes a seq
          // baseline, so no gap and no event catch it up.
          client.rows.insert(0, _two);

          await suspendAndResume(tester);
          await tester.pumpAndSettle();

          expect(client.listCalls, 2);
          expect(find.text('refactor auth'), findsOneWidget);
        },
      );

      testWidgets('a slow resumed load does not overwrite a fresher event load '
          '(issue #796)', (tester) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(tester, rows: [_one], events: events);
        final gate = Completer<void>();
        client.listGate = gate;

        // The resumed load starts and captures the pre-creation snapshot,
        // then is held in flight.
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
        await tester.pump();
        expect(client.listCalls, 2);

        // The host creates a session and the reconnected stream delivers
        // its create event: the event load lands first, with the new row.
        client.rows.insert(0, _two);
        events.emit(
          BridgeEvent(
            id: 'evt_created',
            created: 0,
            type: 'session.created',
            data: const {'sessionID': 'ses_2'},
            durable: Durable(aggregateID: 'ses_2', seq: 1),
          ),
        );
        // Coalesced behind the in-flight resumed load: no second load
        // yet, the event is queued as one extra load.
        await tester.pumpAndSettle();
        expect(client.listCalls, 2);
        expect(find.text('refactor auth'), findsNothing);

        // The resumed load returns its old snapshot; the queued wave
        // then runs one fresh load, which surfaces the new row.
        gate.complete();
        await tester.pumpAndSettle();
        expect(client.listCalls, 3);
        expect(find.text('refactor auth'), findsOneWidget);
        expect(find.text('fix the flaky test'), findsOneWidget);
      });

      testWidgets(
        'a failed foreground refresh keeps rows and retries on the next '
        'event (issue #796)',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);

          client.listError = const SessionsRepositoryError(0, 'refused');
          await suspendAndResume(tester);
          await tester.pumpAndSettle();

          // Rows stay on screen; no error flash over them.
          expect(find.text('fix the flaky test'), findsOneWidget);
          expect(find.text('Cannot reach the bridge.'), findsNothing);

          // The bridge is back and a host-created row exists. The next
          // event (an in-place turn boundary, not a reload verdict) must
          // still retry the failed foreground refresh.
          client.listError = null;
          client.rows.insert(0, _two);
          events.emit(
            BridgeEvent(
              id: 'evt_started',
              created: 0,
              type: 'session.execution.started',
              data: const {'sessionID': 'ses_1'},
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('refactor auth'), findsOneWidget);
        },
      );
    });

    group('reconnect resync (issue #797)', () {
      testWidgets(
        'a host-created session appears on reconnect with no event after it',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(find.text('refactor auth'), findsNothing);

          client.rows.insert(0, _two);
          events.emitReconnect();
          await tester.pumpAndSettle();

          expect(client.listCalls, 2);
          expect(find.text('refactor auth'), findsOneWidget);
        },
      );

      testWidgets('a reconnect during a load queues one extra load, not a '
          'duplicate', (tester) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(tester, rows: [_one], events: events);
        final gate = Completer<void>();
        client.listGate = gate;

        // First reconnect starts a load, held in flight.
        events.emitReconnect();
        await tester.pump();
        await tester.pump();
        expect(client.listCalls, 2);

        // A second reconnect while it is in flight is queued, not started.
        client.rows.insert(0, _two);
        events.emitReconnect();
        await tester.pumpAndSettle();
        expect(client.listCalls, 2);
        expect(find.text('refactor auth'), findsNothing);

        gate.complete();
        await tester.pumpAndSettle();

        // Exactly one queued load runs, with the fresh row.
        expect(client.listCalls, 3);
        expect(find.text('refactor auth'), findsOneWidget);
      });
    });

    group('two-pane deep link and settings (issue #131)', () {
      testWidgets(
        'a deep link selects the targeted session in the detail pane',
        (tester) async {
          final client = _FakeSessionsRepository(rows: [_one, _three]);
          final fs = _FakeFsClient();
          final orbs = _FakeOrbsRepository();
          final events = _FakeEventsSource();
          final container = ProviderContainer(
            overrides: [
              sessionsProvider.overrideWithValue(client),
              eventsSourceProvider.overrideWithValue(events),
              fsProvider.overrideWithValue(fs),
              orbsProvider.overrideWithValue(orbs),
            ],
          );
          final target = container.read(deepLinkTargetProvider.notifier);
          // The target arrives on the kept-alive provider (issue #287): the
          // tab reads it from there and clears it when it opens it. It is
          // applied before the pump — the old tree is still mounted, so the
          // tab's existing listener fires on the change.
          Future<void> pump(String? link) {
            if (link != null) target.apply(DeepLink.session(link));
            return tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  home: Scaffold(
                    body: SessionsTab(key: const ValueKey('sessions-tab')),
                  ),
                ),
              ),
            );
          }

          await pump(null);
          await tester.pump();

          await pump('ses_3');
          await tester.pumpAndSettle();

          // The tab consumed the target: the provider is clear.
          expect(container.read(deepLinkTargetProvider), isNull);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
          expect(find.byType(StructuredSessionScreen), findsNothing);
          expect(find.text('docker logs'), findsWidgets);

          await tester.pumpWidget(const SizedBox());
          container.dispose();
        },
      );

      testWidgets(
        '/settings lands on the Settings tab through the navigation provider',
        (tester) async {
          // The tab alone (no shell): the panel's /settings command reports
          // through the app-level navigation provider (issue #469 — no bound
          // callback), so the test asserts on the provider's state.
          final client = _FakeSessionsRepository(
            rows: List<Session>.of([_one]),
          );
          final container = ProviderContainer(
            overrides: [
              sessionsProvider.overrideWithValue(client),
              eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
              fsProvider.overrideWithValue(_FakeFsClient()),
              orbsProvider.overrideWithValue(_FakeOrbsRepository()),
              appSettingsProvider.overrideWithValue(null),
              appModeProvider.overrideWithValue(const AppModeEntry()),
              appActionsProvider.overrideWithValue(const AppActionsBag()),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                // The tab writes the navigation state but never watches it —
                // in production the shell is that listener. This consumer
                // stands in for it, keeping the autoDispose provider alive
                // until the test reads its state back.
                home: Consumer(
                  builder: (context, ref, _) {
                    ref.watch(homeNavigationProvider);
                    return const Scaffold(body: SessionsTab());
                  },
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();

          // The panel is up. Invoke the /settings path by typing the command
          // (the panel's slash command flow: close then open settings).
          final prompt = find.byKey(const ValueKey('structured-prompt-input'));
          expect(prompt, findsOneWidget);
          await tester.enterText(prompt, '/settings');
          await tester.pump();
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pumpAndSettle();

          // /settings closed the detail view (deselects) and landed on the
          // Settings tab through the provider.
          expect(container.read(homeNavigationProvider).tab, 3);
          expect(
            find.byKey(const ValueKey('sessions-detail-empty')),
            findsOneWidget,
          );
        },
      );
    });

    group('collapsible sidebar (issue #132)', () {
      final toggle = find.byKey(const ValueKey('sessions-sidebar-toggle'));

      testWidgets(
        'the toggle collapses the sidebar; the detail takes the full width',
        (tester) async {
          await _pumpTab(tester, rows: [_one, _three]);
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();

          // Expanded: the sidebar occupies its column, the detail the rest.
          expect(
            find.byKey(const ValueKey('sessions-list-pane')),
            findsOneWidget,
          );
          final detailWidth = tester
              .getSize(find.byKey(const ValueKey('sessions-detail-pane')))
              .width;
          expect(detailWidth, lessThan(800));

          await tester.tap(toggle);
          await tester.pumpAndSettle();

          // Collapsed: the sidebar is gone entirely, the detail is full width
          // (everything right of the toggle rail, to the window's edge).
          expect(
            find.byKey(const ValueKey('sessions-list-pane')),
            findsNothing,
          );
          expect(find.byKey(const ValueKey('sessions-list')), findsNothing);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          final detailRect = tester.getRect(
            find.byKey(const ValueKey('sessions-detail-pane')),
          );
          expect(detailRect.right, 800);
          expect(detailRect.left, tester.getRect(toggle).right);
          expect(toggle, findsOneWidget);
        },
      );

      testWidgets('when collapsed, only the toggle remains visible', (
        tester,
      ) async {
        const orb = OrbRecord(
          id: 'orb_1',
          name: 'api-orb',
          project: 'p1',
          branch: 'orb/orb_1',
          state: 'running',
          created: '2025-01-01T00:00:00Z',
        );
        await _pumpTab(
          tester,
          rows: [_two, _one, _orbOne],
          orbs: _FakeOrbsRepository(orbs: [orb]),
        );

        await tester.tap(toggle);
        await tester.pumpAndSettle();

        // No list, no rows, no project groups, no New project button, no
        // icons rail, no status dots (active or orb chips) — only the toggle.
        expect(toggle, findsOneWidget);
        expect(find.byKey(const ValueKey('sessions-new')), findsNothing);
        expect(find.byKey(const ValueKey('project-p1')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
        expect(find.byKey(const ValueKey('session-ses_2')), findsNothing);
        expect(find.byKey(const ValueKey('active-ses_2')), findsNothing);
        expect(find.byKey(const ValueKey('orb-chip-orb_1')), findsNothing);
        expect(find.byKey(const ValueKey('host-ses_1')), findsNothing);
      });

      testWidgets('the toggle stays at the same spot in both states', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_one]);

        final expanded = tester.getTopLeft(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(toggle), expanded);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(toggle), expanded);
      });

      testWidgets(
        're-expanding restores the sidebar with the selection intact',
        (tester) async {
          await _pumpTab(tester, rows: [_one, _three]);
          await tester.tap(find.byKey(const ValueKey('session-ses_3')));
          await tester.pumpAndSettle();
          expect(find.byType(StructuredSessionPanel), findsOneWidget);

          await tester.tap(toggle);
          await tester.pumpAndSettle();
          // The detail is unaffected by the collapse.
          expect(find.byType(StructuredSessionPanel), findsOneWidget);

          await tester.tap(toggle);
          await tester.pumpAndSettle();

          // The sidebar is back; the selection never changed.
          expect(
            find.byKey(const ValueKey('sessions-list-pane')),
            findsOneWidget,
          );
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
          expect(find.byKey(const ValueKey('session-ses_3')), findsOneWidget);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.text('docker logs'), findsWidgets);
        },
      );

      testWidgets('the collapsed state survives a restart', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        await _pumpTab(tester, rows: [_one], settings: settings);
        expect(
          find.byKey(const ValueKey('sessions-list-pane')),
          findsOneWidget,
        );

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(settings.sessionsSidebarCollapsed, isTrue);

        // The next launch: a fresh tab over the same settings starts collapsed.
        await tester.pumpWidget(const SizedBox());
        await _pumpTab(tester, rows: [_one], settings: settings);
        expect(find.byKey(const ValueKey('sessions-list-pane')), findsNothing);
        expect(toggle, findsOneWidget);

        // Toggling open again persists the expanded state.
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('sessions-list-pane')),
          findsOneWidget,
        );
        expect(settings.sessionsSidebarCollapsed, isFalse);
      });
    });

    group('responsive drawer (issue #133)', () {
      final toggle = find.byKey(const ValueKey('sessions-sidebar-toggle'));
      final drawer = find.byKey(const ValueKey('sessions-drawer'));
      final scrim = find.byKey(const ValueKey('sessions-drawer-scrim'));
      final detailPane = find.byKey(const ValueKey('sessions-detail-pane'));
      final listPane = find.byKey(const ValueKey('sessions-list-pane'));

      testWidgets(
        'below the breakpoint the detail fills the screen and no persistent '
        'sidebar is shown',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await _pumpTabNarrow(tester, rows: [_one, _three]);

          // No persistent sidebar: the wide rail and list column are gone.
          expect(listPane, findsNothing);
          // No scrim until opened. The drawer itself is already built —
          // parked off-screen to the left (the list stays warm so the open
          // is a slide, not a cold rebuild).
          expect(scrim, findsNothing);
          final parked = tester.getRect(drawer);
          expect(parked.right, lessThanOrEqualTo(0));
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);

          // The detail fills the screen (no selection yet, so the empty hint),
          // flush to the left edge — nothing to the left of it.
          final detail = tester.getRect(detailPane);
          expect(detail.left, 0);
          expect(detail.right, 390);
          expect(
            find.byKey(const ValueKey('sessions-detail-empty')),
            findsOneWidget,
          );
          // The top bar carries the drawer's toggle.
          expect(toggle, findsOneWidget);
        },
      );

      testWidgets(
        'a toggle in the top bar opens the sidebar as an overlay drawer with '
        'a scrim',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await _pumpTabNarrow(tester, rows: [_one, _three]);

          // The toggle sits in the top bar, at the left edge.
          expect(tester.getTopLeft(toggle).dx, 0);

          await tester.tap(toggle);
          await tester.pumpAndSettle();

          // The drawer is up, from the left edge over the detail, and below
          // the top bar (which stays on top so the toggle is still reachable).
          final drawerRect = tester.getRect(drawer);
          expect(drawerRect.left, 0);
          expect(drawerRect.right, 320);
          expect(drawerRect.top, kToolbarHeight);
          // A scrim behind it (a tap target across the whole width, below the
          // top bar).
          expect(scrim, findsOneWidget);
          final scrimRect = tester.getRect(scrim);
          expect(scrimRect.left, 0);
          expect(scrimRect.top, kToolbarHeight);
          expect(scrimRect.right, 390);
          // The list (and its rows) is inside the drawer, not a persistent
          // column.
          expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
          expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
          expect(listPane, findsNothing);
          // The detail still fills the screen underneath (its left edge stays
          // at 0 — the drawer does not push it).
          expect(tester.getRect(detailPane).left, 0);
          expect(tester.getRect(detailPane).right, 390);
        },
      );

      testWidgets(
        'tapping outside the drawer closes it without changing the selected '
        'session',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await _pumpTabNarrow(tester, rows: [_one, _three]);

          // Select a session first (from the drawer).
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          // The selection closed the drawer (parked off-screen) and shows the
          // detail underneath.
          expect(tester.getRect(drawer).right, lessThanOrEqualTo(0));
          expect(scrim, findsNothing);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.text('fix the flaky test'), findsWidgets);

          // Re-open the drawer and tap the scrim (the visible part, right of
          // the drawer): it closes, and the selection is untouched (the same
          // session's detail remains).
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(drawer, findsOneWidget);
          await tester.tapAt(const Offset(350, 400));
          await tester.pumpAndSettle();
          expect(tester.getRect(drawer).right, lessThanOrEqualTo(0));
          expect(scrim, findsNothing);
          // Still on the session that was selected, not reset.
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(find.text('fix the flaky test'), findsWidgets);
        },
      );

      testWidgets('selecting a session in the drawer closes it and shows that '
          "session's detail underneath", (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await _pumpTabNarrow(tester, rows: [_one, _three]);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(drawer, findsOneWidget);

        // Pick a session from the drawer (the other project's session).
        await tester.tap(find.byKey(const ValueKey('session-ses_3')));
        await tester.pumpAndSettle();

        // The drawer is parked off-screen and the detail underneath shows that
        // session.
        expect(tester.getRect(drawer).right, lessThanOrEqualTo(0));
        expect(scrim, findsNothing);
        expect(find.byType(StructuredSessionPanel), findsOneWidget);
        expect(
          find.byKey(const ValueKey('sessions-detail-empty')),
          findsNothing,
        );
        expect(find.text('docker logs'), findsWidgets);
      });

      testWidgets(
        'the drawer toggle does not persist the wide-screen collapsed '
        'setting (it is transient)',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final settings = await SettingsRepository.load();
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await _pumpTabNarrow(tester, rows: [_one], settings: settings);

          // Opening the drawer is an overlay action: it must not touch the
          // wide-screen collapse setting (which stays for wide layouts only).
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(settings.sessionsSidebarCollapsed, isFalse);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(settings.sessionsSidebarCollapsed, isFalse);
        },
      );

      testWidgets(
        'at a wide size the existing persistent collapsible layout is '
        'unchanged (no top bar, no drawer)',
        (tester) async {
          // The default 800x600 surface is wide. Re-assert the #131/#132
          // layout passes with the new breakpoint in place.
          await _pumpTab(tester, rows: [_one, _three]);
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();

          expect(listPane, findsOneWidget);
          expect(drawer, findsNothing);
          expect(scrim, findsNothing);
          // The detail sits right of the rail, not full width.
          final detail = tester.getRect(detailPane);
          expect(detail.left, greaterThan(0));
          expect(detail.right, 800);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);

          // The rail toggle still collapses the persistent sidebar.
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(listPane, findsNothing);
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(listPane, findsOneWidget);
        },
      );
    });

    group('orb chip and host label (spec §9.2)', () {
      const orb = OrbRecord(
        id: 'orb_1',
        name: 'api-orb',
        project: 'p1',
        branch: 'orb/orb_1',
        state: 'running',
        created: '2025-01-01T00:00:00Z',
      );

      testWidgets('an orb session row wears a chip with the orb name', (
        tester,
      ) async {
        await _pumpTab(
          tester,
          rows: [_orbOne],
          orbs: _FakeOrbsRepository(orbs: [orb]),
        );

        expect(find.byKey(const ValueKey('orb-chip-orb_1')), findsOneWidget);
        expect(find.text('api-orb'), findsOneWidget);
      });

      testWidgets('a host session row wears a muted host label, no chip', (
        tester,
      ) async {
        await _pumpTab(
          tester,
          rows: [_one],
          orbs: _FakeOrbsRepository(orbs: [orb]),
        );

        expect(find.byKey(const ValueKey('host-ses_1')), findsOneWidget);
        expect(find.text('host'), findsOneWidget);
        expect(find.byKey(const ValueKey('orb-chip-ses_1')), findsNothing);
      });

      testWidgets(
        'tapping the chip reports the orb id and does not open the row',
        (tester) async {
          // The tab alone (no shell): the chip reports through the app-level
          // navigation provider (issue #469 — no shell callback), so the test
          // asserts on the provider's state.
          final client = _FakeSessionsRepository(
            rows: List<Session>.of([_orbOne]),
          );
          final container = ProviderContainer(
            overrides: [
              sessionsProvider.overrideWithValue(client),
              eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
              fsProvider.overrideWithValue(_FakeFsClient()),
              orbsProvider.overrideWithValue(_FakeOrbsRepository(orbs: [orb])),
              appSettingsProvider.overrideWithValue(null),
              appModeProvider.overrideWithValue(const AppModeEntry()),
              appActionsProvider.overrideWithValue(const AppActionsBag()),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                // The tab writes the navigation state but never watches it —
                // in production the shell is that listener. This consumer
                // stands in for it, keeping the autoDispose provider alive
                // until the test reads its state back.
                home: Consumer(
                  builder: (context, ref, _) {
                    ref.watch(homeNavigationProvider);
                    return const Scaffold(body: SessionsTab());
                  },
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const ValueKey('orb-chip-orb_1')));
          await tester.pump();

          expect(
            container.read(homeNavigationProvider),
            const HomeNavigationState(tab: 1, orbHighlight: 'orb_1'),
          );
          // The chip swallows the tap: the structured view did not open.
          expect(find.text('working in the orb'), findsOneWidget);
        },
      );

      testWidgets('a chip falls back to the orb id when the orb is gone', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_orbOne], orbs: _FakeOrbsRepository());

        expect(find.byKey(const ValueKey('orb-chip-orb_1')), findsOneWidget);
        expect(find.text('orb_1'), findsOneWidget);
      });

      testWidgets('a failed orb list degrades to the id, rows stay', (
        tester,
      ) async {
        final orbs = _FakeOrbsRepository();
        orbs.listError = OrbsRepositoryError(0, 'no bridge');
        await _pumpTab(tester, rows: [_orbOne], orbs: orbs);

        expect(find.text('working in the orb'), findsOneWidget);
        expect(find.byKey(const ValueKey('orb-chip-orb_1')), findsOneWidget);
        expect(find.text('orb_1'), findsOneWidget);
      });

      testWidgets(
        'a long orb name ellipsizes: no overflow, the location stays',
        (tester) async {
          // The long name (issue #364): the chip must take at most its
          // share of the subtitle row, never the row's full width.
          const long = OrbRecord(
            id: 'orb_1',
            name: 'i353-branch-contrast',
            project: 'p1',
            branch: 'orb/orb_1',
            state: 'running',
            created: '2025-01-01T00:00:00Z',
          );
          await _pumpTab(
            tester,
            rows: [_orbOne],
            orbs: _FakeOrbsRepository(orbs: [long]),
          );

          // No RenderFlex overflow anywhere in the row (the subtitle row
          // or the chip's inner row).
          expect(tester.takeException(), isNull);
          final chip = tester.getRect(
            find.byKey(const ValueKey('orb-chip-orb_1')),
          );
          final pane = tester.getRect(
            find.byKey(const ValueKey('sessions-list-pane')),
          );
          // The chip stays within its list column…
          expect(chip.left, greaterThanOrEqualTo(pane.left));
          expect(chip.right, lessThanOrEqualTo(pane.right));
          // …and the location text is still on screen to the chip's right.
          final location = tester.getRect(find.text('/code/app'));
          expect(location.left, greaterThanOrEqualTo(chip.right));
          expect(location.width, greaterThan(0));
        },
      );

      testWidgets('a long raw orb id (the fallback) ellipsizes: no overflow', (
        tester,
      ) async {
        // The raw-id fallback path (orb list not loaded / orb gone) wears
        // the same chip: a long id must ellipsize the same way.
        const longId = 'i352-push-verify-branch-t352-push-verify';
        const row = Session(
          id: 'ses_orb2',
          title: 'working in the orb',
          project: SessionProject(id: 'p1', name: 'app'),
          created: 100,
          location: '/code/app',
          active: false,
          orb: longId,
        );
        await _pumpTab(tester, rows: [row], orbs: _FakeOrbsRepository());

        expect(tester.takeException(), isNull);
        final chip = tester.getRect(find.byKey(ValueKey('orb-chip-$longId')));
        final pane = tester.getRect(
          find.byKey(const ValueKey('sessions-list-pane')),
        );
        expect(chip.left, greaterThanOrEqualTo(pane.left));
        expect(chip.right, lessThanOrEqualTo(pane.right));
        final location = tester.getRect(find.text('/code/app'));
        expect(location.left, greaterThanOrEqualTo(chip.right));
        expect(location.width, greaterThan(0));
      });
    });

    group('workspace export (issue #98)', () {
      testWidgets('an orb row offers Export workspace…; a host row does not', (
        tester,
      ) async {
        await _pumpTab(tester, rows: [_one, _orbOne]);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_orb1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Export workspace…'), findsOneWidget);
        expect(find.text('Delete session…'), findsOneWidget);
        // A tap outside the menu closes it (the barrier).
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Export workspace…'), findsNothing);
        expect(find.text('Delete session…'), findsOneWidget);
      });

      testWidgets('exporting exports the orb, reports the path, and clears', (
        tester,
      ) async {
        final orbs = _FakeOrbsRepository();
        orbs.exportResult = '/code/app/api-orb-20261106-101500UTC.tar.gz';
        await _pumpTab(tester, rows: [_orbOne], orbs: orbs);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_orb1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Export workspace…'));
        await tester.pumpAndSettle();

        expect(orbs.exported, ['orb_1']);
        expect(
          find.text(
            'Workspace exported to /code/app/api-orb-20261106-101500UTC.tar.gz.',
          ),
          findsOneWidget,
        );
        // The row's spinner is gone once the export lands.
        expect(find.byKey(const ValueKey('session-ses_orb1')), findsOneWidget);
      });

      testWidgets('a failed export reports the decoded wire error', (
        tester,
      ) async {
        final orbs = _FakeOrbsRepository();
        orbs.exportError = const OrbCreateError(
          statusCode: 400,
          code: 'missing_checkout',
          details: 'no local clone for project p1',
        );
        await _pumpTab(tester, rows: [_orbOne], orbs: orbs);

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_orb1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Export workspace…'));
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Could not export the workspace: no local clone for project p1',
          ),
          findsOneWidget,
        );
      });
    });

    group('live session list (the unified event stream)', () {
      /// An opencode event as the bridge fans it out: the durable aggregate id
      /// is the session id (the shape every session-scoped event carries).
      BridgeEvent session(
        String type,
        String sessionId, {
        Map<String, Object?> data = const {},
      }) => BridgeEvent(
        id: 'evt_$type',
        created: 0,
        type: type,
        data: data,
        durable: Durable(aggregateID: sessionId, seq: 1),
      );

      testWidgets(
        'a session created on an orb appears without any user action',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(client.listCalls, 1);
          expect(find.text('working in the orb'), findsNothing);

          // The agent spawned an orb: the bridge's unified stream now carries the
          // new session on the orb's service.
          client.rows.insert(0, _orbSession());
          events.emit(session('session.created', 'ses_orb1'));
          await tester.pumpAndSettle();

          expect(client.listCalls, 2);
          expect(find.text('working in the orb'), findsOneWidget);
        },
      );

      testWidgets(
        'the title the agent assigns lands in the list (session.renamed)',
        (tester) async {
          const untitled = Session(
            id: 'ses_new',
            title: '',
            project: SessionProject(id: 'p1', name: 'app'),
            created: 500,
            location: '/code/app',
            active: false,
          );
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [untitled],
            events: events,
          );
          expect(client.listCalls, 1);
          // A just-created session has no title yet: its directory stands in,
          // rather than a blank row.
          expect(find.text('/code/app'), findsWidgets);

          client.rows[0] = untitled.copyWith(title: 'fix the flaky test');
          events.emit(
            session(
              'session.renamed',
              'ses_new',
              data: {'title': 'fix the flaky test'},
            ),
          );
          await tester.pumpAndSettle();

          // Patched in place: no refetch needed to show the agent's title.
          expect(client.listCalls, 1);
          expect(find.text('fix the flaky test'), findsOneWidget);
        },
      );

      testWidgets('a burst of session events coalesces into one reload', (
        tester,
      ) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(tester, rows: [_one], events: events);
        expect(client.listCalls, 1);

        client.rows.insert(0, _orbSession());
        events
          ..emit(session('session.created', 'ses_orb1'))
          ..emit(
            session(
              'session.renamed',
              'ses_orb1',
              data: {'title': 'working in the orb'},
            ),
          )
          ..emit(session('session.execution.started', 'ses_orb1'));
        await tester.pumpAndSettle();

        expect(client.listCalls, 2);
        expect(find.text('working in the orb'), findsOneWidget);
      });

      testWidgets('the turn boundaries move the row active dot in place', (
        tester,
      ) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(tester, rows: [_one], events: events);
        expect(find.byKey(const ValueKey('active-ses_1')), findsNothing);

        events.emit(session('session.execution.started', 'ses_1'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('active-ses_1')), findsOneWidget);

        events.emit(session('session.execution.succeeded', 'ses_1'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('active-ses_1')), findsNothing);
        expect(client.listCalls, 1);
      });

      group('the row Stop (issue #165)', () {
        testWidgets('is offered only on the active row and cancels that '
            'session', (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one, _two], // _two is active, _one idle
            events: events,
          );
          // The Stop control is offered on the active row only: present for
          // ses_2, absent for the idle ses_1.
          expect(find.byKey(const ValueKey('stop-ses_2')), findsOneWidget);
          expect(find.byKey(const ValueKey('stop-ses_1')), findsNothing);

          // Tapping it cancels the row's session (the bridge's cancel).
          await tester.tap(find.byKey(const ValueKey('stop-ses_2')));
          await tester.pump();
          await tester.pump();
          expect(client.cancelled, ['ses_2']);
        });

        testWidgets('clears the row dot on session.turn.cancelled, in place '
            '(no refetch)', (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_two], // active
            events: events,
          );
          expect(client.listCalls, 1);
          expect(find.byKey(const ValueKey('active-ses_2')), findsOneWidget);

          // A stop (from the row, the panel, or Escape) settles: the
          // bridge's cancelled-turn outcome clears the dot in place.
          events.emit(
            const BridgeEvent(
              id: 'evt_turn_cancelled',
              created: 0,
              type: 'session.turn.cancelled',
              data: {'sessionID': 'ses_2'},
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(find.byKey(const ValueKey('active-ses_2')), findsNothing);
          // The Stop goes with the dot (the row is no longer Active).
          expect(find.byKey(const ValueKey('stop-ses_2')), findsNothing);
          // In place: no list refetch happened.
          expect(client.listCalls, 1);
        });

        testWidgets('keeps the dot and offers Stop again on a failed '
            'cancel', (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_two], // active
            events: events,
          );
          expect(find.byKey(const ValueKey('stop-ses_2')), findsOneWidget);

          // The cancel fails (e.g. the service is down, a 502): the reason is
          // reported, the dot stays, and the Stop is offered again to retry.
          client.cancelError = const SessionsRepositoryError(
            502,
            'opencode_unreachable',
          );
          await tester.tap(find.byKey(const ValueKey('stop-ses_2')));
          await tester.pump();
          await tester.pump();
          await tester.pump();
          expect(client.cancelled, ['ses_2']);
          expect(find.byKey(const ValueKey('stop-ses_2')), findsOneWidget);
          expect(find.byKey(const ValueKey('active-ses_2')), findsOneWidget);
        });
      });

      testWidgets(
        'a cancelled turn clears the row active dot in place (issue #164)',
        (tester) async {
          // The row is active (a running turn, started before the list load —
          // the common case: the panel has the session open and it is busy).
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_two], events: events);
          expect(client.listCalls, 1);
          expect(find.byKey(const ValueKey('active-ses_2')), findsOneWidget);

          // The bridge-native cancel arrives (no durable seq; the session id
          // in data, like session.closed): the dot goes out in place, no
          // refetch.
          events.emit(
            const BridgeEvent(
              id: 'evt_cancelled',
              created: 0,
              type: 'session.turn.cancelled',
              data: {'sessionID': 'ses_2', 'messageID': 'msg_1'},
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('active-ses_2')), findsNothing);
          expect(client.listCalls, 1, reason: 'no refetch: patched in place');
        },
      );

      testWidgets('a bridge session.closed drops the row', (tester) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(
          tester,
          rows: [_one, _three],
          events: events,
        );
        expect(find.text('fix the flaky test'), findsOneWidget);

        client.rows.removeWhere((row) => row.id == 'ses_1');
        events.emit(
          const BridgeEvent(
            id: 'evt_closed',
            created: 0,
            type: 'session.closed',
            data: {'sessionID': 'ses_1'},
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('fix the flaky test'), findsNothing);
        expect(find.text('docker logs'), findsOneWidget);
      });
    });

    group('unread dot (issue #207)', () {
      BridgeEvent sessionEvent(
        String type,
        String sessionId, {
        Map<String, Object?> data = const {},
      }) => BridgeEvent(
        id: 'evt_$type',
        created: 0,
        type: type,
        data: data,
        durable: Durable(aggregateID: sessionId, seq: 1),
      );

      testWidgets(
        'a turn ending while the session is not shown lights a violet unread '
        'dot in place, for every terminal (no list refetch)',
        (tester) async {
          Future<void> runFor(String terminal, {Session? active}) async {
            // A fresh tab per terminal: a bare `pumpWidget` would reuse the
            // previous State (same widget type at the same tree spot), so reset
            // the tree first to get a clean, in-memory instance.
            await tester.pumpWidget(const SizedBox());
            final events = _FakeEventsSource();
            final client = await _pumpTab(
              tester,
              rows: [active ?? _one],
              events: events,
            );
            expect(client.listCalls, 1);
            // Not shown in the detail pane yet: the empty-state hint.
            expect(
              find.byKey(const ValueKey('sessions-detail-empty')),
              findsOneWidget,
            );
            expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);

            events.emit(sessionEvent(terminal, 'ses_1'));
            await tester.pumpAndSettle();

            // The dot turned violet, in place: the detail pane still shows
            // the empty hint (nothing was opened), no list refetch happened.
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);
            expect(
              find.byKey(const ValueKey('sessions-detail-empty')),
              findsOneWidget,
            );
            expect(client.listCalls, 1, reason: 'patched in place, no refetch');
          }

          await runFor('session.execution.succeeded');
          await runFor('session.execution.failed');
          await runFor('session.execution.interrupted');
          await runFor(
            'session.turn.cancelled',
            active: _one.copyWith(active: true),
          );
        },
      );

      testWidgets(
        'a turn ending while the session is shown in the detail pane does not '
        'light the dot',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one, _three],
            events: events,
          );

          // Show ses_1 in the detail pane (watching it live).
          await tester.tap(find.byKey(const ValueKey('session-ses_1')));
          await tester.pumpAndSettle();
          expect(find.byType(StructuredSessionPanel), findsOneWidget);

          // The turn ends on the session that is shown: no unread dot.
          events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
          // Still showing the (now idle) session in the detail pane.
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(client.listCalls, 1);
        },
      );

      testWidgets(
        'opening an unread session clears the dot: wide row tap, narrow drawer '
        'row tap, and a tapped-notification deep link',
        (tester) async {
          // Wide layout: a row tap clears it.
          {
            final events = _FakeEventsSource();
            await _pumpTab(tester, rows: [_one], events: events);
            events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

            await tester.tap(find.byKey(const ValueKey('session-ses_1')));
            await tester.pumpAndSettle();
            expect(find.byType(StructuredSessionPanel), findsOneWidget);
            expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
          }

          // Narrow drawer: a row tap inside the drawer clears it.
          {
            // A fresh tab (the wide block's State would otherwise be reused).
            await tester.pumpWidget(const SizedBox());
            final events = _FakeEventsSource();
            tester.view.physicalSize = const Size(390, 844);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.reset);
            await _pumpTabNarrow(tester, rows: [_one], events: events);
            events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
            await tester.pumpAndSettle();

            await tester.tap(
              find.byKey(const ValueKey('sessions-sidebar-toggle')),
            );
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

            await tester.tap(find.byKey(const ValueKey('session-ses_1')));
            await tester.pumpAndSettle();
            // The drawer is parked off-screen again (the list stays warm in
            // the tree — it is never destroyed on close).
            expect(
              tester
                  .getRect(find.byKey(const ValueKey('sessions-drawer')))
                  .right,
              lessThanOrEqualTo(0),
            );
            expect(find.byType(StructuredSessionPanel), findsOneWidget);
            expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
          }

          // Deep link: a tapped "Turn finished"-style notification lands on
          // the row and clears it. Runs wide (like the deep-link tests):
          // reset the tree and the surface first.
          {
            await tester.pumpWidget(const SizedBox());
            tester.view.reset();
            final client = _FakeSessionsRepository(rows: [_one, _three]);
            final events = _FakeEventsSource();
            final container = ProviderContainer(
              overrides: [
                sessionsProvider.overrideWithValue(client),
                eventsSourceProvider.overrideWithValue(events),
                fsProvider.overrideWithValue(_FakeFsClient()),
                orbsProvider.overrideWithValue(_FakeOrbsRepository()),
              ],
            );
            final target = container.read(deepLinkTargetProvider.notifier);
            // The target arrives on the kept-alive provider (issue #287):
            // the tab reads it from there and clears it when it opens it. It
            // is applied before the pump — the old tree is still mounted, so
            // the tab's existing listener fires on the change.
            Future<void> pump(String? link) {
              if (link != null) target.apply(DeepLink.session(link));
              return tester.pumpWidget(
                UncontrolledProviderScope(
                  container: container,
                  child: MaterialApp(
                    home: Scaffold(
                      body: SessionsTab(key: const ValueKey('sessions-tab')),
                    ),
                  ),
                ),
              );
            }

            await pump(null);
            await tester.pump();
            expect(client.listCalls, 1);

            events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

            await pump('ses_1');
            await tester.pumpAndSettle();
            expect(find.byType(StructuredSessionPanel), findsOneWidget);
            expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
            // The deep link was consumed: the provider is clear.
            expect(container.read(deepLinkTargetProvider), isNull);

            await tester.pumpWidget(const SizedBox());
            container.dispose();
          }
        },
      );

      testWidgets(
        'a new turn starting on an unread session clears the unread dot and '
        'shows the green active dot',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one, _three],
            events: events,
          );

          // ses_1 is unread; the user is looking at ses_3.
          events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('session-ses_3')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

          // A new turn starts on the unread session: the unread fact is stale.
          events.emit(sessionEvent('session.execution.started', 'ses_1'));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('active-ses_1')), findsOneWidget);
          expect(client.listCalls, 1, reason: 'patched in place, no refetch');
        },
      );

      testWidgets(
        'the unread mark survives a list reload (event-driven quiet refresh '
        'and app-foreground re-fetch) and is dropped for a deleted session',
        (tester) async {
          // Event-driven quiet refresh: a created session reloads the list;
          // the mark on ses_1 survives.
          {
            final events = _FakeEventsSource();
            final client = await _pumpTab(
              tester,
              rows: [_one, _three],
              events: events,
            );
            expect(client.listCalls, 1);

            events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

            client.rows.insert(0, _orbSession());
            events.emit(sessionEvent('session.created', 'ses_orb1'));
            await tester.pumpAndSettle();

            expect(client.listCalls, 2, reason: 'the created session reloads');
            expect(
              find.byKey(const ValueKey('session-ses_orb1')),
              findsOneWidget,
            );
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);
          }

          // App-foreground re-fetch: resumed re-fetches the list; the mark
          // survives.
          {
            // A fresh tab (the previous block's State would be reused).
            await tester.pumpWidget(const SizedBox());
            final events = _FakeEventsSource();
            final client = await _pumpTab(tester, rows: [_one], events: events);
            expect(client.listCalls, 1);

            events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

            // Valid transitions only (see the foreground-return test): the
            // search field's EditableText registers an AppLifecycleListener,
            // which rejects a direct paused → resumed.
            for (final state in const [
              AppLifecycleState.inactive,
              AppLifecycleState.hidden,
              AppLifecycleState.paused,
              AppLifecycleState.hidden,
              AppLifecycleState.inactive,
              AppLifecycleState.resumed,
            ]) {
              tester.binding.handleAppLifecycleStateChanged(state);
            }
            await tester.pump();

            expect(client.listCalls, 2, reason: 'the foreground re-fetch');
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);
          }

          // A session that leaves the list (deleted) has its mark dropped.
          {
            // A fresh tab (the previous block's State would be reused).
            await tester.pumpWidget(const SizedBox());
            final events = _FakeEventsSource();
            final client = await _pumpTab(
              tester,
              rows: [_one, _three],
              events: events,
            );

            events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

            client.rows.removeWhere((row) => row.id == 'ses_1');
            events.emit(
              const BridgeEvent(
                id: 'evt_closed',
                created: 0,
                type: 'session.closed',
                data: {'sessionID': 'ses_1'},
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byKey(const ValueKey('session-ses_1')), findsNothing);
            expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
            expect(find.byKey(const ValueKey('session-ses_3')), findsOneWidget);
          }
        },
      );

      testWidgets(
        'the mark is in memory only: it is not persisted across a restart and '
        'is not part of the sessions API contract',
        (tester) async {
          // In-memory only: a fresh tab over the same (in-memory) clients has
          // no mark, and no setting persists it.
          final events = _FakeEventsSource();
          final orbs = _FakeOrbsRepository();
          final client = await _pumpTab(
            tester,
            rows: [_one],
            events: events,
            orbs: orbs,
          );
          events.emit(sessionEvent('session.execution.succeeded', 'ses_1'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('unread-ses_1')), findsOneWidget);

          // "Restart": a brand-new tab (fresh state) over the same clients.
          await tester.pumpWidget(const SizedBox());
          await _pumpTab(tester, rows: [_one], events: events, orbs: orbs);
          expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('unread-ses_1')),
            findsNothing,
            reason: 'the mark is per running instance, not persisted',
          );

          // The home-list wire shape carries no unread field; the row still
          // carries the existing active fact, the waiting fact (issue #208),
          // and the archived fact (issue #234), and nothing else.
          final row = (await client.list()).single;
          final wire = row.toJson();
          expect(wire.containsKey('unread'), isFalse);
          expect(wire['active'], isA<bool>());
          expect(
            {for (final entry in wire.entries) entry.key},
            {
              'id',
              'title',
              'project',
              'created',
              'location',
              'active',
              'waiting',
              'pinned',
              'archived',
            },
          );
        },
      );

      group('project group active subtitle', () {
        testWidgets(
          'appends "(M active)" after the count only while at least one of the '
          "project's sessions is active",
          (tester) async {
            // p1 has ses_2 active and ses_1 idle -> "2 sessions (1 active)";
            // p2 has no active session -> "1 session" (unchanged).
            await _pumpTab(tester, rows: [_two, _one, _three]);

            expect(find.text('2 sessions (1 active)'), findsOneWidget);
            expect(find.text('1 session'), findsOneWidget);
            // The bare count is replaced by the annotated one for p1.
            expect(find.text('2 sessions'), findsNothing);
          },
        );

        testWidgets('leaves the subtitle unchanged when nothing is active', (
          tester,
        ) async {
          await _pumpTab(tester, rows: [_one, _three]);
          expect(find.text('1 session'), findsNWidgets(2));
          expect(find.textContaining('active'), findsNothing);
        });
      });
    });

    group('waiting dot (issue #209)', () {
      /// A pending-permission event, as the bridge fans it out: the session in
      /// `data.sessionID` (no durable seq — `permission.asked` carries none).
      /// The same event the structured view already consumes.
      BridgeEvent permEvent(String type, String sessionId) => BridgeEvent(
        id: 'evt_$type',
        created: 0,
        type: type,
        data: {'sessionID': sessionId},
      );

      /// A pending-question event (`form.*`), as the bridge fans it out: the
      /// session nests under `data.form` (the form object), no durable seq.
      /// The same events the structured view already consumes.
      BridgeEvent formEvent(String type, String sessionId) => BridgeEvent(
        id: 'evt_$type',
        created: 0,
        type: type,
        data: {
          'form': {'id': 'form_1', 'sessionID': sessionId},
        },
      );

      testWidgets(
        'a waiting session shows an orange dot, derived from the row\'s '
        'waiting fact',
        (tester) async {
          await _pumpTab(tester, rows: [_one.copyWith(waiting: true)]);

          expect(find.byKey(const ValueKey('waiting-ses_1')), findsOneWidget);
          // It is orange — not the green active dot, not the violet unread dot.
          final dot = tester.widget<Container>(
            find.byKey(const ValueKey('waiting-ses_1')),
          );
          expect((dot.decoration as BoxDecoration).color, Colors.orange);
          expect(find.byKey(const ValueKey('active-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
        },
      );

      testWidgets(
        'orange takes precedence over green: a waiting session that is also '
        'active reads orange, while an active non-waiting session stays green',
        (tester) async {
          // Waiting and active at once: the service still marks it active
          // during the block, but the dot reads orange.
          await _pumpTab(tester, rows: [_two.copyWith(waiting: true)]);
          expect(find.byKey(const ValueKey('waiting-ses_2')), findsOneWidget);
          expect(find.byKey(const ValueKey('active-ses_2')), findsNothing);

          // Active but not waiting: the green dot stands.
          await tester.pumpWidget(const SizedBox());
          await _pumpTab(tester, rows: [_two]);
          expect(find.byKey(const ValueKey('active-ses_2')), findsOneWidget);
          expect(find.byKey(const ValueKey('waiting-ses_2')), findsNothing);
        },
      );

      testWidgets(
        'an inactive, non-waiting session shows no dot, and neither does a '
        'waiting idle row show the green dot',
        (tester) async {
          await _pumpTab(tester, rows: [_one, _three]);
          // Both idle and non-waiting: no dot at all.
          expect(find.byKey(const ValueKey('active-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('waiting-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
          expect(find.byKey(const ValueKey('active-ses_3')), findsNothing);
          expect(find.byKey(const ValueKey('waiting-ses_3')), findsNothing);
        },
      );

      testWidgets(
        'the dot reverts on resolution — none when the row is idle, green '
        'when it is active — in place, without a list reload',
        (tester) async {
          Future<void> runFor({required bool active}) async {
            // A fresh tab per case (a bare pumpWidget would reuse the State).
            await tester.pumpWidget(const SizedBox());
            final events = _FakeEventsSource();
            final client = await _pumpTab(
              tester,
              rows: [_one.copyWith(active: active, waiting: true)],
              events: events,
            );
            expect(client.listCalls, 1);
            // Waiting: the dot is orange regardless of the active fact.
            expect(find.byKey(const ValueKey('waiting-ses_1')), findsOneWidget);

            // The permission is resolved: the service holds nothing pending
            // (the fake answers empty), and the resolution event lands (the
            // same one the structured view consumes). The dot reverts in
            // place.
            events.emit(permEvent('permission.replied', 'ses_1'));
            await tester.pumpAndSettle();

            expect(find.byKey(const ValueKey('waiting-ses_1')), findsNothing);
            if (active) {
              // Active, non-waiting: back to green.
              expect(
                find.byKey(const ValueKey('active-ses_1')),
                findsOneWidget,
              );
            } else {
              // Idle, non-waiting: no dot at all.
              expect(find.byKey(const ValueKey('active-ses_1')), findsNothing);
              expect(find.byKey(const ValueKey('unread-ses_1')), findsNothing);
            }
            expect(
              client.listCalls,
              1,
              reason: 'patched in place, no list reload',
            );
          }

          await runFor(active: false);
          await runFor(active: true);
        },
      );

      testWidgets(
        'the dot flips live on the permission/question events (asked/created '
        'to orange, resolved to off), without a list reload',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(client.listCalls, 1);
          expect(find.byKey(const ValueKey('waiting-ses_1')), findsNothing);

          // A permission is asked: the service now holds it, the event lands.
          client.permissionsResult = const [
            PermissionRequest(id: 'req_1', action: 'shell', resources: ['ls']),
          ];
          events.emit(permEvent('permission.asked', 'ses_1'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('waiting-ses_1')), findsOneWidget);
          expect(client.listCalls, 1, reason: 'no list reload');

          // The permission is answered: the service holds nothing, it reverts.
          client.permissionsResult = const [];
          events.emit(permEvent('permission.replied', 'ses_1'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('waiting-ses_1')), findsNothing);
          expect(client.listCalls, 1, reason: 'no list reload');

          // A question form is created: a pending question is waiting too, so
          // the dot turns orange again.
          client.questionsResult = const [
            QuestionForm(id: 'form_1', title: 'Questions', questions: []),
          ];
          events.emit(formEvent('form.created', 'ses_1'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('waiting-ses_1')), findsOneWidget);
          expect(client.listCalls, 1, reason: 'no list reload');

          // The question form is cancelled: the dot reverts.
          client.questionsResult = const [];
          events.emit(formEvent('form.cancelled', 'ses_1'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('waiting-ses_1')), findsNothing);
          expect(client.listCalls, 1, reason: 'no list reload');
        },
      );

      testWidgets(
        'a pending-question event nests the session under data.form (no '
        'durable seq), and the dot still flips',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_three], events: events);
          expect(find.byKey(const ValueKey('waiting-ses_3')), findsNothing);

          client.questionsResult = const [
            QuestionForm(id: 'form_1', title: 'Questions', questions: []),
          ];
          // `form.created` carries no top-level sessionID: the tab must match
          // the nested `data.form.sessionID`.
          events.emit(formEvent('form.created', 'ses_3'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('waiting-ses_3')), findsOneWidget);
          expect(client.listCalls, 1, reason: 'no list reload');
        },
      );

      testWidgets(
        'a permission event naming a session the list does not know reloads '
        '(a missed create), like any other unknown-session event',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(client.listCalls, 1);

          // ses_orb1 is not in the list (its create was missed, e.g. a spawned
          // orb session): the permission event for it must not be swallowed —
          // it reloads, coalesced and quiet, so the fresh row (with its waiting
          // fact) arrives. The known-row flip does no such reload, so this is
          // the reload the unknown-session path performs.
          events.emit(permEvent('permission.asked', 'ses_orb1'));
          await tester.pumpAndSettle();
          expect(client.listCalls, 2, reason: 'a create was missed');
        },
      );
    });

    group('archive (issue #235)', () {
      /// The service's archive events, as the bridge re-emits them verbatim:
      /// the durable aggregate id is the session id.
      BridgeEvent archiveEvent(String type, String sessionId) => BridgeEvent(
        id: 'evt_$type',
        created: 0,
        type: type,
        data: {'sessionID': sessionId},
        durable: Durable(aggregateID: sessionId, seq: 1),
      );

      testWidgets(
        'archived rows are hidden by default on the Active surface, the '
        'Archived surface shows only archived rows, and the toggle never '
        'refetches (same rows, same flag)',
        (tester) async {
          final client = await _pumpTab(tester, rows: [_two, _archivedA]);
          expect(client.listCalls, 1);

          // Default is Active: the archived row is not rendered, the active
          // one is.
          expect(find.text('archived alpha'), findsNothing);
          expect(find.text('refactor auth'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('sessions-surface-active')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('sessions-surface-archived')),
            findsOneWidget,
          );

          // The Archived surface shows the archived row only, without any
          // fetch: a render filter over the same rows.
          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-archived')),
          );
          await tester.pumpAndSettle();

          expect(client.listCalls, 1, reason: 'no refetch: a render filter');
          expect(find.text('archived alpha'), findsOneWidget);
          expect(find.text('refactor auth'), findsNothing);
          expect(find.text('1 session'), findsOneWidget);
          // The New project action belongs to the Active surface only.
          expect(find.byKey(const ValueKey('sessions-new')), findsNothing);

          // Back to Active: the archived row is hidden again, no fetch.
          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-active')),
          );
          await tester.pumpAndSettle();

          expect(client.listCalls, 1, reason: 'no refetch: a render filter');
          expect(find.text('archived alpha'), findsNothing);
          expect(find.text('refactor auth'), findsOneWidget);
        },
      );

      testWidgets(
        'an empty Archived surface says so, and an all-archived list shows '
        'an empty Active surface',
        (tester) async {
          await _pumpTab(tester, rows: [_one]);

          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-archived')),
          );
          await tester.pumpAndSettle();
          expect(find.text('No archived sessions yet.'), findsOneWidget);

          // Fresh tab: every row archived — the Active surface is empty.
          await tester.pumpWidget(const SizedBox());
          await _pumpTab(tester, rows: [_archivedA, _archivedB]);
          expect(find.text('No sessions yet.'), findsOneWidget);
        },
      );

      testWidgets(
        'the row menu offers Archive on the Active surface and Unarchive on '
        'the Archived surface, beside Delete',
        (tester) async {
          await _pumpTab(tester, rows: [_one, _archivedB]);

          // Active surface row: Archive beside Delete, no Unarchive.
          await tester.tap(
            find.byKey(const ValueKey('menu-ses_1')),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle();
          expect(find.text('Archive'), findsOneWidget);
          expect(find.text('Unarchive'), findsNothing);
          expect(find.text('Delete session…'), findsOneWidget);
          await tester.tapAt(const Offset(5, 5)); // The barrier closes it.
          await tester.pumpAndSettle();

          // Archived surface: Unarchive beside Delete, no Archive.
          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-archived')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('menu-ses_arch_b')),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle();
          expect(find.text('Unarchive'), findsOneWidget);
          expect(find.text('Archive'), findsNothing);
          expect(find.text('Delete session…'), findsOneWidget);
        },
      );

      testWidgets(
        'tapping Archive hides the session with no destructive confirm and no '
        'manual reload (the event moves it)',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one, _two],
            events: events,
          );
          expect(client.listCalls, 1);
          expect(find.text('fix the flaky test'), findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey('menu-ses_1')),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Archive'));
          await tester.pump();

          // Non-destructive: no confirm dialog of any kind.
          expect(find.byType(AlertDialog), findsNothing);
          // The client call went out with the flag; no re-fetch on the tap.
          expect(client.archivedCalls, [('ses_1', true)]);
          expect(client.listCalls, 1, reason: 'no re-fetch on the tap');

          // The route's event arrives (from the service, as the bridge
          // re-emits it): the row flips in place and the Active surface
          // drops it, without a reload.
          events.emit(archiveEvent('session.archived', 'ses_1'));
          await tester.pumpAndSettle();

          expect(client.listCalls, 1, reason: 'flipped in place, no reload');
          expect(find.text('fix the flaky test'), findsNothing);
          expect(find.text('refactor auth'), findsOneWidget);

          // The Archived surface shows it.
          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-archived')),
          );
          await tester.pumpAndSettle();
          expect(find.text('fix the flaky test'), findsOneWidget);
        },
      );

      testWidgets(
        'a session.archived event (from the TUI or a second client) flips the '
        'row in place — no reload — and the surface filter moves it; '
        'unarchive brings it back the same way',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one, _three],
            events: events,
          );
          expect(client.listCalls, 1);
          expect(find.text('fix the flaky test'), findsOneWidget);

          // A second client (or the TUI) archives ses_1: the event arrives.
          events.emit(archiveEvent('session.archived', 'ses_1'));
          await tester.pumpAndSettle();

          // Flipped in place: no refetch, and the Active surface lost the
          // row (its project group's subtitle dropped with it).
          expect(client.listCalls, 1, reason: 'flipped in place, no reload');
          expect(find.text('fix the flaky test'), findsNothing);
          expect(find.text('docker logs'), findsOneWidget);
          expect(find.text('1 session'), findsOneWidget);

          // The Archived surface shows it; its menu's Unarchive brings it
          // back, on the event the route emits (still no reload).
          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-archived')),
          );
          await tester.pumpAndSettle();
          expect(find.text('fix the flaky test'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('menu-ses_1')),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Unarchive'));
          await tester.pump();
          expect(client.archivedCalls, [('ses_1', false)]);
          expect(find.byType(AlertDialog), findsNothing);
          events.emit(archiveEvent('session.unarchived', 'ses_1'));
          await tester.pumpAndSettle();
          expect(client.listCalls, 1, reason: 'flipped in place, no reload');
          // The surface is still Archived, and the row left it.
          expect(find.text('fix the flaky test'), findsNothing);
          // On the Active surface it is back.
          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-active')),
          );
          await tester.pumpAndSettle();
          expect(find.text('fix the flaky test'), findsOneWidget);
        },
      );

      testWidgets(
        'a session.unarchived event reappears the row on the Active surface '
        'without a reload',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_archivedA],
            events: events,
          );
          expect(client.listCalls, 1);
          expect(find.text('No sessions yet.'), findsOneWidget);

          // The TUI (or a second client) unarchives it: the event arrives.
          events.emit(archiveEvent('session.unarchived', 'ses_arch_a'));
          await tester.pumpAndSettle();

          expect(client.listCalls, 1, reason: 'flipped in place, no reload');
          // It is back on the Active surface (the default), unarchived.
          expect(find.text('archived alpha'), findsOneWidget);
        },
      );

      testWidgets(
        'an archive event naming a session the list does not know reloads '
        '(a missed create), like any other unknown-session event',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(client.listCalls, 1);

          // ses_orb1 is not in the list (its create was missed): the archive
          // event for it must not be swallowed.
          client.rows.insert(0, _orbSession().copyWith(archived: true));
          events.emit(archiveEvent('session.archived', 'ses_orb1'));
          await tester.pumpAndSettle();
          expect(client.listCalls, 2, reason: 'a create was missed');
        },
      );

      testWidgets('a failed archive shows a snackbar and the row stays put', (
        tester,
      ) async {
        final events = _FakeEventsSource();
        final client = await _pumpTab(tester, rows: [_one], events: events);
        client.archiveError = const SessionsRepositoryError(500, 'boom');

        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Archive'));
        await tester.pumpAndSettle();

        expect(client.archivedCalls, [('ses_1', true)]);
        expect(
          find.textContaining('Could not archive the session'),
          findsOneWidget,
        );
        // The row stays on the Active surface (the flag did not flip).
        expect(find.text('fix the flaky test'), findsOneWidget);
        // The menu is back (the in-flight state cleared): retryable.
        await tester.tap(
          find.byKey(const ValueKey('menu-ses_1')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Archive'), findsOneWidget);
      });

      testWidgets(
        'tapping an archived row opens the structured view directly, without '
        'unarchiving it',
        (tester) async {
          final client = await _pumpTab(tester, rows: [_archivedA]);

          await tester.tap(
            find.byKey(const ValueKey('sessions-surface-archived')),
          );
          await tester.pumpAndSettle();
          expect(find.text('archived alpha'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('session-ses_arch_a')));
          await tester.pumpAndSettle();

          // The structured view opened on the archived session, in the
          // detail pane; the open did not unarchive it.
          expect(find.byType(StructuredSessionPanel), findsOneWidget);
          expect(client.archivedCalls, isEmpty);
        },
      );
    });

    group('pin / unpin (issue #238)', () {
      /// The bridge-native order-change event (no durable seq; the session id
      /// and the new position — `null` when the pin was cleared — in data).
      BridgeEvent orderEvent(String id, num? position) => BridgeEvent(
        id: 'evt_order_$id',
        created: 0,
        type: BridgeEventType.sessionOrderChanged,
        data: {'sessionID': id, 'position': position},
      );

      testWidgets(
        'every row offers a pin control that mirrors the pinned state '
        '(filled when pinned, outlined when not)',
        (tester) async {
          await _pumpTab(
            tester,
            rows: [
              _two.copyWith(pinned: true), // pinned
              _one, // not
            ],
          );
          expect(
            find.byKey(const ValueKey('pin-ses_2')),
            findsOneWidget,
            reason: 'a pinned row offers the pin control',
          );
          expect(
            find.byKey(const ValueKey('pin-ses_1')),
            findsOneWidget,
            reason: 'an unpinned row offers the pin control too',
          );
          // The control's icon mirrors the row's pinned state: filled for the
          // pinned row, outlined for the unpinned one.
          final pinnedIcon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_2')),
              matching: find.byType(Icon),
            ),
          );
          final outlinedIcon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(pinnedIcon.icon, Icons.push_pin);
          expect(outlinedIcon.icon, Icons.push_pin_outlined);
        },
      );

      testWidgets(
        'pinning an unpinned row calls the order route with a pin position, '
        'moves it into the pinned block, and does not refetch',
        (tester) async {
          // The read is pre-sorted (pinned-first): the newest, then the older.
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_two, _one], // newest first, none pinned
            events: events,
          );
          expect(client.listCalls, 1);
          // The newer row (ses_2) sits above the older one.
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            ),
          );

          // Tap the pin on the older row (ses_1): it joins the pinned block.
          await tester.tap(find.byKey(const ValueKey('pin-ses_1')));
          await tester.pumpAndSettle();

          // The order route was called with a numeric pin position (the pin
          // time — current epoch millis, positive), for that row only.
          expect(client.orderWrites, hasLength(1));
          expect(client.orderWrites.single.$1, 'ses_1');
          expect(client.orderWrites.single.$2, isA<num>());
          expect(client.orderWrites.single.$2, isNot(null));
          expect(client.orderWrites.single.$2! > 0, isTrue);

          // The row moved into the pinned block (now first), and no refetch
          // happened (the list was patched in place and re-sorted).
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            ),
          );
          // The control now reads as pinned (filled).
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin);
          expect(client.listCalls, 1, reason: 'no refetch: patched in place');
        },
      );

      testWidgets(
        'unpinning a pinned row calls the order route with null, returns it '
        'to its created-order place, and does not refetch',
        (tester) async {
          // A pinned row (pinned earlier, so it is first) and a newer unpinned
          // row: the read is pre-sorted pinned-first.
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [
              _one.copyWith(pinned: true),
              _two,
            ], // pinned first, then newest-created
            events: events,
          );
          expect(client.listCalls, 1);

          await tester.tap(find.byKey(const ValueKey('pin-ses_1')));
          await tester.pumpAndSettle();

          // The order route was called with a null position (the un-pin), for
          // that row.
          expect(client.orderWrites, [('ses_1', null)]);

          // The row returned to its created-order place among the unpinned:
          // ses_2 (newer) is now above ses_1 (older).
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            ),
          );
          // The control now reads as unpinned (outlined).
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin_outlined);
          expect(client.listCalls, 1, reason: 'no refetch: patched in place');
        },
      );

      testWidgets(
        'a session.order.changed for a known row re-sorts in place, without a '
        'refetch',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_two, _one], // newest first, none pinned
            events: events,
          );
          expect(client.listCalls, 1);

          // A pin from another device (or this device's own echo): the row's
          // pin fact is patched in place and the list re-sorts — no refetch.
          events.emit(orderEvent('ses_1', 1712345678901));
          await tester.pumpAndSettle();

          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            ),
          );
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin);
          expect(client.listCalls, 1, reason: 'no refetch: merged in place');
        },
      );

      testWidgets(
        'a session.order.changed that clears the pin (null position) returns '
        'the row to its created-order place, in place',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [
              _one.copyWith(pinned: true),
              _two,
            ], // pinned first, then newest-created
            events: events,
          );
          expect(client.listCalls, 1);

          events.emit(orderEvent('ses_1', null));
          await tester.pumpAndSettle();

          // ses_2 (newer) is now above ses_1 (older): back in created order.
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            ),
          );
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin_outlined);
          expect(client.listCalls, 1, reason: 'no refetch: merged in place');
        },
      );

      testWidgets(
        'a session.order.changed naming a session the list does not know '
        'reloads (a missed create), like any other unknown-session event',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(tester, rows: [_one], events: events);
          expect(client.listCalls, 1);

          // ses_orb1 is not in the list: the order event must not be swallowed
          // — it reloads, coalesced and quiet, so the fresh row (with its
          // pinned fact) arrives.
          events.emit(orderEvent('ses_orb1', 5));
          await tester.pumpAndSettle();
          expect(client.listCalls, 2, reason: 'a create was missed');
        },
      );

      testWidgets(
        'a cold start renders the pinned block first, straight from the read '
        '(no re-sort needed)',
        (tester) async {
          // The read is already pre-sorted pinned-first (pinned rows by
          // position, then unpinned by newest-created); the app renders it
          // without re-fetching or re-sorting. The bridge's order store holds
          // ses_1 (position 100) and ses_2 (position 200) → ses_1 before
          // ses_2; the unpinned rows are by created descending: ses_4 (400),
          // ses_3 (200).
          final client = _FakeSessionsRepository(
            rows: [
              _one.copyWith(pinned: true), // pinned (position 100) — first
              _two.copyWith(pinned: true), // pinned (position 200) — second
              _four, // newest unpinned
              _three, // older unpinned
            ],
          );
          client.store.addAll({'ses_1': 100, 'ses_2': 200});
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                sessionsProvider.overrideWithValue(client),
                eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
                fsProvider.overrideWithValue(_FakeFsClient()),
                orbsProvider.overrideWithValue(_FakeOrbsRepository()),
              ],
              child: const MaterialApp(home: Scaffold(body: SessionsTab())),
            ),
          );
          await tester.pump();
          // The pinned block leads the list, in position order (ses_1 before
          // ses_2), ahead of every unpinned row; the unpinned rows stay in
          // newest-created order.
          double y(Key key) => tester.getTopLeft(find.byKey(key)).dy;
          expect(
            y(const ValueKey('session-ses_1')),
            lessThan(y(const ValueKey('session-ses_2'))),
          );
          expect(
            y(const ValueKey('session-ses_2')),
            lessThan(y(const ValueKey('session-ses_4'))),
          );
          expect(
            y(const ValueKey('session-ses_4')),
            lessThan(y(const ValueKey('session-ses_3'))),
          );
        },
      );

      testWidgets(
        'a failed pin write is surfaced and leaves the list unchanged',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_two, _one],
            events: events,
          );
          expect(client.listCalls, 1);
          client.orderError = const SessionsRepositoryError(404, 'not_found');

          await tester.tap(find.byKey(const ValueKey('pin-ses_1')));
          await tester.pumpAndSettle();

          // The failure is surfaced to the user…
          expect(
            find.textContaining('Could not pin the session'),
            findsOneWidget,
          );
          // …and the list is unchanged: the row stays in its created-order
          // place, still reads as unpinned, and no refetch happened.
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            ),
          );
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin_outlined);
          expect(client.listCalls, 1, reason: 'the list is left unchanged');
        },
      );

      testWidgets(
        'a failed unpin write is surfaced and leaves the list unchanged',
        (tester) async {
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_one.copyWith(pinned: true), _two], // pinned first
            events: events,
          );
          client.orderError = const SessionsRepositoryError(404, 'not_found');

          await tester.tap(find.byKey(const ValueKey('pin-ses_1')));
          await tester.pumpAndSettle();

          expect(
            find.textContaining('Could not unpin the session'),
            findsOneWidget,
          );
          // The pinned row stays pinned (the write failed).
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin);
        },
      );

      testWidgets(
        'the pin survives a host-to-orb move: the row keeps its id and its '
        'pinned place',
        (tester) async {
          // A host row (un-pinned, so the pin is applied here) and a newer
          // host row. The pin keys on the session id — not the orb — so the
          // move must keep the row's pinned place: it keeps its id, and the
          // re-fetch returns it pinned, now attributed to the orb.
          final events = _FakeEventsSource();
          final client = await _pumpTab(
            tester,
            rows: [_two, _one], // newest first, host, none pinned
            events: events,
          );
          expect(client.listCalls, 1);

          // Pin the host row (ses_1): it joins the pinned block, first.
          await tester.tap(find.byKey(const ValueKey('pin-ses_1')));
          await tester.pumpAndSettle();
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            ),
          );

          // Move the (now pinned) host row onto an orb. The row keeps its id
          // and its pinned fact; it is now an orb row.
          await tester.tap(
            find.byKey(const ValueKey('menu-ses_1')),
            warnIfMissed: false,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Move to orb…'));
          await tester.pumpAndSettle();
          // The name prompt is open (its labelled "Orb name" field).
          await tester.enterText(
            find.byKey(const ValueKey('move-to-orb-name')),
            'dev',
          );
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('move-to-orb-confirm')));
          await tester.pumpAndSettle();

          // The move was issued for the pinned row…
          expect(client.moved, [('ses_1', 'dev')]);
          // …and the row kept its id (same key) and its pinned place (still
          // first, ahead of the newer unpinned row), reading as pinned.
          expect(find.byKey(const ValueKey('session-ses_1')), findsOneWidget);
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('session-ses_1'))).dy,
            lessThan(
              tester.getTopLeft(find.byKey(const ValueKey('session-ses_2'))).dy,
            ),
          );
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('pin-ses_1')),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Icons.push_pin);
          // The row now wears its orb (the move landed): the host label is
          // gone for it and the orb chip is present.
          expect(find.byKey(const ValueKey('orb-chip-dev')), findsOneWidget);
        },
      );
    });

    // The per-project AFK arm toggle (spec #407, T6). The toggle lives in the
    // project group's rows (next to the group's New session button), server
    // mode only, and is visible only when the group's checkout resolves a repo
    // identity (T1's `repoIdentityOf`). Its state is the repo identity's
    // membership in the persisted `afk.armedRepos`; toggling persists the set
    // and hands the fresh settings to the in-process bridge (onAfkChanged).
    group('the per-project AFK arm toggle (spec #407, T6)', () {
      // The arm toggle lives in the project group's rows (next to the group's
      // New session button), server mode only, and is visible only when the
      // group's checkout resolves a repo identity. The identity is resolved
      // through the tab's injected [repoIdentity] collaborator (a test stands
      // in for the real `repoIdentityOf` git read; the production default is
      // the real `repoIdentityOf`). Its state is the repo identity's
      // membership in the persisted `afk.armedRepos`; toggling persists the
      // set and hands the fresh settings to the in-process bridge
      // (onAfkChanged).

      const projectA = Project(id: 'p1', name: 'app', canonical: '/code/app');
      const projectA2 = Project(
        id: 'p2',
        name: 'app-alt',
        canonical: '/code/app',
      );
      const projectB = Project(
        id: 'p3',
        name: 'infra',
        canonical: '/code/infra',
      );

      Finder armToggle(String projectId) =>
          find.byKey(ValueKey('afk-arm-$projectId'));

      Future<SettingsRepository> freshSettings() async {
        SharedPreferences.setMockInitialValues({});
        return SettingsRepository.load();
      }

      // The fake identity read: `o/a` for the `app`/`app-alt` checkouts
      // (the same repo, two checkouts) and `o/b` for the `infra` checkout.
      // Anything else resolves no identity (not armable).
      Future<String?> Function(Directory) identity(
        Map<String, String> byDirectory,
      ) =>
          (dir) async => byDirectory[dir.path];

      testWidgets(
        'server mode shows the arm toggle for a project whose checkout '
        'resolves a repo identity',
        (tester) async {
          final settings = await freshSettings();
          await _pumpTab(
            tester,
            rows: [_one],
            projects: [projectA],
            settings: settings,
            mode: AppMode.server,
            repoIdentity: identity({'/code/app': 'o/a'}),
          );
          await tester.pumpAndSettle();
          expect(armToggle('p1'), findsOneWidget);
        },
      );

      testWidgets(
        'a project whose checkout has no resolvable origin shows no arm '
        'toggle (not armable)',
        (tester) async {
          final settings = await freshSettings();
          await _pumpTab(
            tester,
            rows: [_one],
            projects: [projectA],
            settings: settings,
            mode: AppMode.server,
            // The checkout resolves no identity (no `origin`).
            repoIdentity: (dir) async => null,
          );
          await tester.pumpAndSettle();
          expect(armToggle('p1'), findsNothing);
        },
      );

      testWidgets(
        'client mode shows no arm toggle (the bridge runs on the host)',
        (tester) async {
          final settings = await freshSettings();
          await _pumpTab(
            tester,
            rows: [_one],
            projects: [projectA],
            settings: settings,
            mode: AppMode.client,
            repoIdentity: identity({'/code/app': 'o/a'}),
          );
          await tester.pumpAndSettle();
          expect(armToggle('p1'), findsNothing);
        },
      );

      testWidgets(
        'toggling persists the armed set (round-trip) and hands the fresh '
        'settings to the in-process bridge',
        (tester) async {
          final settings = await freshSettings();
          var afkChanged = 0;
          await _pumpTab(
            tester,
            rows: [_one],
            projects: [projectA],
            settings: settings,
            mode: AppMode.server,
            onAfkChanged: () => afkChanged++,
            repoIdentity: identity({'/code/app': 'o/a'}),
          );
          await tester.pumpAndSettle();
          final toggle = armToggle('p1');
          expect(toggle, findsOneWidget);

          // Arm the project: the set gains the repo identity and the bridge
          // is notified with the fresh settings.
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(settings.afkArmedRepos, contains('o/a'));
          expect(afkChanged, 1);

          // Disarm it again: the set is back to empty, the bridge re-notified.
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(settings.afkArmedRepos, isEmpty);
          expect(afkChanged, 2);
        },
      );

      testWidgets(
        'two project rows of the same repo identity show the same armed '
        'state (arming is per repo identity, not per project row)',
        (tester) async {
          final settings = await freshSettings();
          // Both `app` and `app-alt` checkouts resolve to `o/a`; `infra` to
          // `o/b`.
          await _pumpTab(
            tester,
            rows: [_one, _three],
            projects: [projectA, projectA2, projectB],
            settings: settings,
            mode: AppMode.server,
            repoIdentity: identity({'/code/app': 'o/a', '/code/infra': 'o/b'}),
          );
          await tester.pumpAndSettle();
          // Two toggles for the same identity (one per project row).
          expect(armToggle('p1'), findsOneWidget);
          expect(armToggle('p2'), findsOneWidget);

          // Arm through one row; both rows reflect the armed state. Scroll
          // the toggle into view first: the search/status controls push the
          // second group's toggle below the fold.
          await tester.ensureVisible(armToggle('p1'));
          await tester.pumpAndSettle();
          await tester.tap(armToggle('p1'));
          await tester.pumpAndSettle();
          final switchA = tester.widget<Switch>(armToggle('p1'));
          final switchA2 = tester.widget<Switch>(armToggle('p2'));
          expect(switchA.value, isTrue);
          expect(switchA2.value, isTrue);
          expect(settings.afkArmedRepos, contains('o/a'));
          // The distinct repo (p3 / infra) is unaffected.
          expect(settings.afkArmedRepos, isNot(contains('o/b')));
        },
      );
    });
  });
}
