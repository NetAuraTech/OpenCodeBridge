// The per-orb session list (issue #722): `GET /api/orbs/{id}/sessions` —
// every session the orb ran (the live ones the bridge's service still lists,
// the task records' ones that are gone) with each one's id, state
// (`running` / `idle` / `settled` / `dead`), turn count, and token usage
// (input / output / reasoning). The one read the Orbs tab's detail view and
// the agent tooling both consume.
//
// The test drives the real route over a fake composite service and the real
// [OrbTaskService] (its tasks file seeded with the dispatch records), so the
// composition — the orb-stamped list, the detail read folded with the active
// set, the history's turn count, and the task records' dead rows — is what
// is observed, not a mock of it.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/health.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/bridge/orb/orb_task_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

import '../../support/orb_task_contract_fake.dart';
import '../../support/service_descriptor_skip.dart';

Future<(int, String)> _get(Uri base, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(base.replace(path: path));
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

const _project = OpencodeProject(
  id: 'prj_1',
  name: 'shop',
  canonical: '/home/dev/shop',
);

/// One session as the service reports it, stamped with the orb.
OpencodeSession _orbSession(
  String id, {
  String? orb = 'a1b2c3',
  bool archived = false,
}) => OpencodeSession(
  id: id,
  title: 'session $id',
  projectId: 'prj_orb',
  created: 200,
  location: '/workspace',
  orb: orb,
  archived: archived,
);

SessionDetail _detail(String id, {String? outcome}) => SessionDetail(
  id: id,
  title: 'task',
  location: '/workspace',
  cost: 0,
  tokens: const TokenUsage(
    input: 10,
    output: 20,
    reasoning: 30,
    cacheRead: 1,
    cacheWrite: 2,
  ),
  outcome: outcome,
);

/// A task record of the orb's dispatch (the tasks file's row shape).
Map<String, Object?> _taskRecord(String id, String orb, String session) => {
  'id': id,
  'orb': orb,
  'project': 'prj_1',
  'orbName': 'worker',
  'branch': 'orb/$orb',
  'session': session,
  'task': 'do the thing',
  'created': 100,
  'status': 'succeeded',
  'summary': 'done',
};

/// The fake composite service: a scripted session list, an active set, and
/// per-session detail / history scripts (the per-session reads the endpoint
/// composes the row from). `getDetail` answers a scripted detail or throws the
/// scripted error — a 404 is the "gone" row.
class _FakeService extends OpencodeService {
  List<OpencodeSession> sessions = const [];
  Set<String> active = const {};

  Map<String, SessionDetail> details = {};
  Map<String, List<SessionMessage>> messages = {};
  Map<String, OpencodeServiceError> detailErrors = {};
  Map<String, OpencodeServiceError> messageErrors = {};

  /// Scripted per-session failures the list read itself throws.
  OpencodeServiceError? listError;
  OpencodeServiceError? activeError;

  @override
  Future<List<OpencodeSession>> listSessions() async {
    final error = listError;
    if (error != null) throw error;
    return List.unmodifiable(sessions);
  }

  @override
  Future<Set<String>> activeSessionIds() async {
    final error = activeError;
    if (error != null) throw error;
    return Set.of(active);
  }

  @override
  Future<SessionDetail> getDetail(String id) async {
    final error = detailErrors[id];
    if (error != null) throw error;
    final detail = details[id];
    if (detail == null) {
      throw const OpencodeServiceError(404, 'no such session');
    }
    return detail;
  }

  @override
  Future<List<SessionMessage>> getMessages(String id) async {
    final error = messageErrors[id];
    if (error != null) throw error;
    return messages[id] ?? const [];
  }

  @override
  Future<List<OpencodeProject>> projects() async => const [_project];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The dual-role fake (spec #617 F1, issue #619): this file feeds BOTH the
/// [OrbTaskService] (the contract verbs — delegated to the shared
/// [OrbTaskContractFake]) AND `BridgeServer.start(orbs:)`, which stays typed
/// on the [OrbService] concrete. The surface's own verbs are inert stubs (the
/// endpoint tests never reach them).
class _FakeOrbs implements OrbService {
  _FakeOrbs() : contract = OrbTaskContractFake();

  final OrbTaskContractFake contract;

  List<OrbRecord> get listResult => contract.listResult;
  set listResult(List<OrbRecord> value) => contract.listResult = value;

  @override
  Future<List<OrbRecord>> list({bool includePr = false}) =>
      contract.list(includePr: includePr);

  @override
  Future<OrbRecord> wake(String id) => contract.wake(id);

  @override
  Future<OrbRecord> create({
    required String project,
    required String name,
    required String checkout,
    String? base,
    String? branch,
    String? image,
  }) => contract.create(
    project: project,
    name: name,
    checkout: checkout,
    base: base,
    branch: branch,
    image: image,
  );

  @override
  Future<String?> seedBranch({
    required String project,
    required String seed,
    required String checkout,
  }) => contract.seedBranch(project: project, seed: seed, checkout: checkout);

  @override
  Future<String?> remoteBranchTip(String checkout, String branch) =>
      contract.remoteBranchTip(checkout, branch);

  @override
  Future<Session> createSessionOnOrb(String id) =>
      contract.createSessionOnOrb(id);

  @override
  Future<String?> containerState(String id) => contract.containerState(id);

  @override
  bool stoppedMarker(String id) => contract.stoppedMarker(id);

  @override
  Future<String?> lastPassword(String id) => contract.lastPassword(id);

  // The surface's own verbs (outside the task contract): inert stubs — the
  // session-list endpoint reaches none of them.
  @override
  Future<void> stop(String id) async {}

  @override
  Future<void> delete(String id, {bool force = false}) async {}

  @override
  Future<String> export(String id) async => '/home/dev/shop/orb.tar.gz';

  @override
  Future<void> recover() async {}

  @override
  void startLifecyclePass({Duration? interval}) {}

  @override
  void stopLifecyclePass() {}

  // The surface verbs the endpoint tests never reach (deleteGuard,
  // deleteOrphan, update, moveSessionToOrb, startWithFreshState, moveSession,
  // runLifecyclePass, verifyGhAuth, lifecyclePassRunning): inert stubs, so
  // a stray call fails loudly instead of silently.
  @override
  Future<OrbDeletionGuard> deleteGuard(String id) async =>
      throw UnimplementedError('orbs.deleteGuard');

  @override
  Future<void> deleteOrphan(String id) async =>
      throw UnimplementedError('orbs.deleteOrphan');

  @override
  Future<OrbRecord> update(String id) async =>
      throw UnimplementedError('orbs.update');

  @override
  Future<void> moveSessionToOrb({
    required String session,
    required String orbName,
  }) async => throw UnimplementedError('orbs.moveSessionToOrb');

  @override
  Future<OrbRecord> startWithFreshState(String id) async =>
      throw UnimplementedError('orbs.startWithFreshState');

  @override
  Future<void> moveSession({
    required String session,
    required OpencodeEndpoint source,
    required OpencodeEndpoint target,
    required String directory,
  }) async => throw UnimplementedError('orbs.moveSession');

  @override
  Future<void> runLifecyclePass({DateTime? now}) async =>
      throw UnimplementedError('orbs.runLifecyclePass');

  @override
  Future<({bool ok, String? cause})> verifyGhAuth(
    String id,
    String container,
  ) async => throw UnimplementedError('orbs.verifyGhAuth');

  @override
  bool get lifecyclePassRunning => false;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('orbs: ${invocation.memberName}');
}

class _InMemoryOrderStore implements SessionOrderStore {
  final Map<String, num> _positions = {};

  @override
  File get file => throw StateError('in-memory store has no file');

  @override
  Map<String, num> load() => Map<String, num>.from(_positions);

  @override
  Future<void> set(String id, num position) async {
    _positions[id] = position;
  }

  @override
  Future<void> clear(String id) async {
    _positions.remove(id);
  }
}

void main() {
  late Directory temp;
  late File tasksFile;
  late _FakeOrbs orbs;
  late _FakeService service;
  late SessionsRepository backend;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('orb-sessions-endpoint');
    tasksFile = File('${temp.path}/tasks.json');
    orbs = _FakeOrbs();
    service = _FakeService();
    backend = SessionsRepository(
      service: service,
      orderStore: _InMemoryOrderStore(),
    );
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  /// Seeds the tasks file with [records] (the dispatch records the endpoint
  /// reads) and builds a task service over it.
  OrbTaskService tasksWith(List<Map<String, Object?>> records) {
    tasksFile.writeAsStringSync(jsonEncode(records));
    return OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: (url, password) => service,
    );
  }

  Future<BridgeServer> serverWith({OrbTaskService? tasks}) =>
      BridgeServer.start(
        port: 0,
        health: () => const HealthReport(
          bridge: ComponentStatus.ok,
          opencode: ComponentStatus.ok,
          docker: ComponentStatus.ok,
        ),
        sessions: backend,
        orbs: orbs,
        tasks: tasks,
      );

  /// The decoded `sessions` array of the endpoint's answer.
  List<Map<String, Object?>> sessionsOf(Map<String, Object?> decoded) {
    final list = decoded['sessions'];
    expect(list, isA<List<Object?>>(), reason: 'the answer is {"sessions": …}');
    return [
      for (final row in list! as List<Object?>)
        (row as Map).cast<String, Object?>(),
    ];
  }

  group('GET /api/orbs/{id}/sessions (issue #722)', () {
    test(
      '200 with the rows: state, turns, and the three token fields',
      () async {
        // Live sessions on the orb: one active (running), one listed and idle,
        // one with a settled outcome. A host session (no stamp) and an archived
        // one are not candidates.
        service.sessions = [
          _orbSession('ses_run'),
          _orbSession('ses_idle'),
          _orbSession('ses_settled'),
          _orbSession('ses_host', orb: null),
          _orbSession('ses_archived', archived: true),
        ];
        service.active = {'ses_run'};
        service.details = {
          'ses_run': _detail('ses_run'),
          'ses_idle': _detail('ses_idle'),
          'ses_settled': _detail('ses_settled', outcome: 'succeeded'),
        };
        // The history drives the turn count: the `idle` markers close turns, a
        // prompt after the newest marker opens one.
        service.messages = {
          'ses_run': const [
            SessionMessage(id: 'm1', role: 'user', text: 'do it'),
            SessionMessage(id: 'm2', role: 'assistant', text: 'working'),
          ],
          'ses_idle': const [
            SessionMessage(id: 'm1', role: 'user', text: 'do it'),
            SessionMessage(id: 'm2', role: 'assistant', text: 'done'),
            SessionMessage(id: 'm3', role: 'idle'),
          ],
          'ses_settled': const [
            SessionMessage(id: 'm1', role: 'user', text: 'do it'),
            SessionMessage(id: 'm2', role: 'assistant', text: 'done'),
            SessionMessage(id: 'm3', role: 'idle'),
            SessionMessage(id: 'm4', role: 'user', text: 'again'),
          ],
        };

        final server = await serverWith();
        try {
          final (status, body) = await _get(
            server.baseUri,
            'api/orbs/a1b2c3/sessions',
          );
          expect(status, 200);
          final rows = sessionsOf(jsonDecode(body) as Map<String, Object?>);
          expect(rows, hasLength(3));
          // The live order: the orb-stamped list's order (newest first).
          expect(rows[0], {
            'session': 'ses_run',
            'state': 'running',
            'turns': 1,
            'tokens': {'input': 10, 'output': 20, 'reasoning': 30},
          });
          expect(rows[1], {
            'session': 'ses_idle',
            'state': 'idle',
            'turns': 1,
            'tokens': {'input': 10, 'output': 20, 'reasoning': 30},
          });
          expect(rows[2], {
            'session': 'ses_settled',
            'state': 'settled',
            'turns': 2,
            'tokens': {'input': 10, 'output': 20, 'reasoning': 30},
          });
        } finally {
          await server.stop();
        }
      },
    );

    test(
      'a task record whose session is gone reads dead with zero usage',
      () async {
        // No live sessions on the orb; one dispatch record points at a session
        // the service no longer lists (a gone container, a session moved to the
        // host on stop): its detail read 404s.
        service.sessions = const [];
        final tasks = tasksWith([_taskRecord('task_1', 'a1b2c3', 'ses_gone')]);

        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _get(
            server.baseUri,
            'api/orbs/a1b2c3/sessions',
          );
          expect(status, 200);
          final rows = sessionsOf(jsonDecode(body) as Map<String, Object?>);
          expect(rows, [
            {
              'session': 'ses_gone',
              'state': 'dead',
              'turns': 0,
              'tokens': {'input': 0, 'output': 0, 'reasoning': 0},
            },
          ]);
        } finally {
          await server.stop();
        }
      },
    );

    test('a live session whose task record exists is not duplicated', () async {
      // The same session is both live and dispatched: the candidates are
      // de-duplicated (the live list comes first, the record adds nothing).
      service.sessions = [_orbSession('ses_live')];
      service.active = {'ses_live'};
      service.details = {'ses_live': _detail('ses_live')};
      service.messages = {
        'ses_live': const [SessionMessage(id: 'm1', role: 'idle')],
      };
      final tasks = tasksWith([_taskRecord('task_1', 'a1b2c3', 'ses_live')]);

      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _get(
          server.baseUri,
          'api/orbs/a1b2c3/sessions',
        );
        expect(status, 200);
        final rows = sessionsOf(jsonDecode(body) as Map<String, Object?>);
        expect(rows, hasLength(1));
        expect(rows.single['session'], 'ses_live');
      } finally {
        await server.stop();
      }
    });

    test('another orb\'s task record is not this orb\'s row', () async {
      final tasks = tasksWith([
        _taskRecord('task_1', 'zzz999', 'ses_elsewhere'),
      ]);

      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _get(
          server.baseUri,
          'api/orbs/a1b2c3/sessions',
        );
        expect(status, 200);
        expect(sessionsOf(jsonDecode(body) as Map<String, Object?>), isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('a failed detail read degrades that row only', () async {
      // Two live sessions; one detail read fails with a non-404 (the
      // degraded-orb posture, per session): the failing row keeps its state
      // from the active set and reads zero usage / turns, the other stands.
      service.sessions = [_orbSession('ses_ok'), _orbSession('ses_degraded')];
      service.active = {'ses_degraded'};
      service.details = {'ses_ok': _detail('ses_ok')};
      service.detailErrors = {
        'ses_degraded': const OpencodeServiceError(502, 'orb unreachable'),
      };
      service.messages = {
        'ses_ok': const [
          SessionMessage(id: 'm1', role: 'user', text: 'do it'),
          SessionMessage(id: 'm2', role: 'idle'),
        ],
      };

      final server = await serverWith();
      try {
        final (status, body) = await _get(
          server.baseUri,
          'api/orbs/a1b2c3/sessions',
        );
        expect(status, 200);
        final rows = sessionsOf(jsonDecode(body) as Map<String, Object?>);
        expect(rows, hasLength(2));
        // The degraded row: active membership decides running vs idle, the
        // usage and turns read as zero.
        expect(rows[0], {
          'session': 'ses_ok',
          'state': 'idle',
          'turns': 1,
          'tokens': {'input': 10, 'output': 20, 'reasoning': 30},
        });
        expect(rows[1], {
          'session': 'ses_degraded',
          'state': 'running',
          'turns': 0,
          'tokens': {'input': 0, 'output': 0, 'reasoning': 0},
        });
      } finally {
        await server.stop();
      }
    });

    test('a failed history read counts zero turns (cannot conclude)', () async {
      service.sessions = [_orbSession('ses_nohist')];
      service.details = {'ses_nohist': _detail('ses_nohist')};
      service.messageErrors = {
        'ses_nohist': const OpencodeServiceError(502, 'history unreachable'),
      };

      final server = await serverWith();
      try {
        final (status, body) = await _get(
          server.baseUri,
          'api/orbs/a1b2c3/sessions',
        );
        expect(status, 200);
        final rows = sessionsOf(jsonDecode(body) as Map<String, Object?>);
        expect(rows.single['turns'], 0);
      } finally {
        await server.stop();
      }
    });

    test(
      'a failed active read degrades every row to the detail\'s outcome',
      () async {
        // The active set read fails (a degraded orb pass): the composite's own
        // posture — it contributes no ids — so the state word falls back to the
        // detail's outcome (settled / idle), never to a wrong "running".
        service.sessions = [_orbSession('ses_run'), _orbSession('ses_settled')];
        service.activeError = const OpencodeServiceError(
          502,
          'active unreachable',
        );
        service.details = {
          'ses_run': _detail('ses_run'),
          'ses_settled': _detail('ses_settled', outcome: 'succeeded'),
        };

        final server = await serverWith();
        try {
          final (status, body) = await _get(
            server.baseUri,
            'api/orbs/a1b2c3/sessions',
          );
          expect(status, 200);
          final rows = sessionsOf(jsonDecode(body) as Map<String, Object?>);
          expect(rows.map((r) => r['state']), ['idle', 'settled']);
        } finally {
          await server.stop();
        }
      },
    );

    test('a failed list read is the service error mapping', () async {
      service.listError = const OpencodeServiceError(502, 'unreachable');

      final server = await serverWith();
      try {
        final (status, body) = await _get(
          server.baseUri,
          'api/orbs/a1b2c3/sessions',
        );
        expect(status, 502);
        expect(jsonDecode(body), {'error': 'opencode_unreachable'});
      } finally {
        await server.stop();
      }
    });

    test('no sessions backend is 503 opencode_unavailable', () async {
      if (hostHasServiceDescriptor()) return;
      final bare = await BridgeServer.start(port: 0, orbs: _FakeOrbs());
      try {
        final (status, body) = await _get(
          bare.baseUri,
          'api/orbs/a1b2c3/sessions',
        );
        expect(status, 503);
        expect(jsonDecode(body), {'error': 'opencode_unavailable'});
      } finally {
        await bare.stop();
      }
    });

    test('the GET verb is the list: the POST action is the create', () async {
      // The `sessions` action word on the same path is the POST-only session
      // create (issue #97): the GET list must not reach it, and a POST must
      // not read the list. The POST reaches the action (its 201 with a
      // session record, never the list's `{"sessions": …}` shape).
      orbs.contract.createSessionResult = Session(
        id: 'ses_created',
        title: 'task session',
        project: SessionProject(id: 'prj_1', name: 'shop'),
        created: 300,
        location: '/workspace',
        active: false,
        orb: 'a1b2c3',
      );

      final server = await serverWith();
      try {
        final client = HttpClient();
        late int postStatus;
        late String postBody;
        try {
          final request = await client.postUrl(
            server.baseUri.replace(path: 'api/orbs/a1b2c3/sessions'),
          );
          final response = await request.close();
          postStatus = response.statusCode;
          postBody = await response.transform(const Utf8Decoder()).join();
        } finally {
          client.close(force: true);
        }
        // The action's answer: 201 with the created session record — the
        // list's shape (`sessions` array) never appears on the POST path.
        expect(postStatus, 201);
        final decoded = jsonDecode(postBody) as Map<String, Object?>;
        expect(decoded, isNot(contains('sessions')));
        expect(decoded['id'], 'ses_created');
      } finally {
        await server.stop();
      }
    });
  });
}
