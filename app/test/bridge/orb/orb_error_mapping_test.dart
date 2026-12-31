import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/docker/docker_repository_contract.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_dockerfile.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/bridge/orb/orb_task_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository_contract.dart';
import 'package:opencodebridge/orbs/model/orb.dart';

// Issue #736 (spec #732, candidate 4): one adapter owns the orb error family's
// status + body mapping — the ~12 hand-written catch ladders across the orb
// routes collapse onto it. This file is the wrapper's test: every family
// member's shape (status + exact body) is pinned through the orb endpoint seam
// (in-process BridgeServer, fakes by constructor — the real HTTP boundary).
//
// Characterization: the tests document today's per-route behavior and pass
// before AND after the ladder collapse — the ticket's acceptance criterion is
// unchanged behavior, so the mapping table is pinned member by member rather
// than asserted through one route alone.

/// A minimal [OrbService] for the error-mapping tests: the scripted verbs the
/// error paths exercise, everything else exempt via [noSuchMethod] (the
/// orb_endpoint_test.dart fake pattern).
class _FakeOrbs implements OrbService {
  Object? deleteError;
  Object? wakeError;
  Object? createError;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('orbs: ${invocation.memberName}');

  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async => const [];

  /// The startup recovery the bridge fires unawaited at start (issue #102):
  /// the fake has no containers, so it recovers nothing.
  @override
  Future<void> recover() async {}

  /// The lifecycle pass the bridge arms/stops around the server's life
  /// (issue #101): the fake runs no pass.
  @override
  void startLifecyclePass({Duration? interval}) {}

  @override
  void stopLifecyclePass() {}

  @override
  Future<void> delete(String id, {bool force = false}) async {
    final error = deleteError;
    if (error != null) throw error;
  }

  @override
  Future<OrbRecord> wake(String id) async {
    final error = wakeError;
    if (error != null) throw error;
    return _record(id);
  }

  @override
  Future<OrbRecord> create({
    required String project,
    required String name,
    required String checkout,
    String? base,
    String? branch,
    String? image,
  }) async {
    final error = createError;
    if (error != null) throw error;
    return _record(name);
  }

  OrbRecord _record(String name) => OrbRecord(
    id: 'aaaa',
    name: name,
    project: 'p1',
    branch: 'orb/aaaa',
    state: 'running',
    created: '2026-12-18T00:00:00.000Z',
  );
}

/// The opencode service seam the create's project resolution reads
/// (`projectRow` → `service.projects()`).
class _FakeOpencode extends OpencodeService {
  List<OpencodeProject> projectsResult = const [];

  @override
  Future<List<OpencodeProject>> projects() async => projectsResult;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The sessions backend: [BridgeServer.start] takes the concrete
/// [SessionsRepository]; the orb routes and the task service read it through
/// its [SessionsRepositoryContract.service] seam only (the create's project
/// resolution), so the fake scripts nothing beyond the service.
class _FakeSessions extends SessionsRepository {
  _FakeSessions(OpencodeService service)
    : super(service: service, orderStore: _InMemoryOrderStore());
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
  group(
    'orb error mapping — the family reaches the wire through the endpoint seam',
    () {
      late _FakeOrbs orbs;
      late BridgeServer server;
      late Uri base;

      setUp(() async {
        orbs = _FakeOrbs();
        final opencode = _FakeOpencode();
        opencode.projectsResult = const [
          OpencodeProject(id: 'p1', name: 'proj-one', canonical: '/proj/one'),
        ];
        server = await BridgeServer.start(
          port: 0,
          orbs: orbs,
          sessions: _FakeSessions(opencode),
        );
        base = server.baseUri;
      });

      tearDown(() async {
        await server.stop();
      });

      Future<(int, Map<String, dynamic>)> send(
        String method,
        String path, [
        Map<String, dynamic>? body,
      ]) async {
        final client = HttpClient();
        final request = await client.openUrl(method, base.replace(path: path));
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        final response = await request.close();
        final text = await response.transform(utf8.decoder).join();
        client.close();
        return (response.statusCode, jsonDecode(text) as Map<String, dynamic>);
      }

      test('OrbNotFoundError maps to 404 not_found (delete)', () async {
        orbs.deleteError = OrbNotFoundError('ghost');
        final (status, body) = await send('DELETE', '/api/orbs/ghost');
        expect(status, 404);
        expect(body, {'error': 'not_found'});
      });

      test(
        'OrbDeletionRefusedError maps to 409 with the guard refusal detail',
        () async {
          orbs.deleteError = OrbDeletionRefusedError(
            'dirty-orb',
            OrbDeletionGuard(
              evaluable: true,
              dirty: const [' M file'],
              unpushedCount: 2,
            ),
          );
          final (status, body) = await send('DELETE', '/api/orbs/dirty-orb');
          expect(status, 409);
          expect(body, {
            'error': 'deletion_refused',
            'id': 'dirty-orb',
            'reasons': ['dirty_tree', 'unpushed_commits'],
            'dirty': [' M file'],
            'unpushedCount': 2,
          });
        },
      );

      test('OrbOrphanNotFoundError maps to 404 not_found', () async {
        orbs.deleteError = OrbOrphanNotFoundError('orphan');
        final (status, body) = await send('DELETE', '/api/orbs/orphan');
        expect(status, 404);
        expect(body, {'error': 'not_found'});
      });

      test('DockerUnavailableError maps to 502 docker_unreachable', () async {
        orbs.deleteError = DockerUnavailableError('daemon down');
        final (status, body) = await send('DELETE', '/api/orbs/any');
        expect(status, 502);
        expect(body, {'error': 'docker_unreachable'});
      });

      test(
        'OpencodeServiceError maps by status code — 404 stays 404, else 502',
        () async {
          orbs.wakeError = OpencodeServiceError(500, 'service down');
          final (status, body) = await send('POST', '/api/orbs/svc/wake');
          expect(status, 502);
          expect(body, {'error': 'opencode_unreachable'});

          orbs.wakeError = OpencodeServiceError(404, 'gone');
          final (notFoundStatus, notFoundBody) = await send(
            'POST',
            '/api/orbs/svc/wake',
          );
          expect(notFoundStatus, 404);
          expect(notFoundBody, {'error': 'not_found'});
        },
      );

      test(
        'CancelUnsupportedError (a subclass) maps with its parent',
        () async {
          orbs.wakeError = CancelUnsupportedError('no interrupt route');
          final (status, body) = await send('POST', '/api/orbs/svc/wake');
          expect(status, 502);
          expect(body, {'error': 'opencode_unreachable'});
        },
      );

      test('OrbBootError maps to 502 with detail + logTail', () async {
        orbs.wakeError = OrbBootError('b0', 'container exited', ['line one']);
        final (status, body) = await send('POST', '/api/orbs/b0/wake');
        expect(status, 502);
        expect(body, {
          'error': 'orb_boot_failed',
          'details': 'container exited',
          'logTail': ['line one'],
        });
      });

      test('OrbRefusalError maps to 400 with its own code (wake)', () async {
        orbs.wakeError = OrbRefusalError(
          OrbRefusalError.notRunning,
          'not running',
        );
        final (status, body) = await send('POST', '/api/orbs/r1/wake');
        expect(status, 400);
        expect(body, {
          'error': OrbRefusalError.notRunning,
          'details': 'not running',
        });
      });

      test('OrbSessionMoveError maps to 502 session_move_failed', () async {
        orbs.wakeError = OrbSessionMoveError('s1', 'move failed');
        final (status, body) = await send('POST', '/api/orbs/m1/wake');
        expect(status, 502);
        expect(body, {
          'error': 'session_move_failed',
          'session': 's1',
          'details': 'move failed',
        });
      });

      test(
        'OrbSessionsUnavailableError maps to 503 opencode_unavailable',
        () async {
          orbs.wakeError = OrbSessionsUnavailableError('no sessions');
          final (status, body) = await send('POST', '/api/orbs/u1/wake');
          expect(status, 503);
          expect(body, {'error': 'opencode_unavailable'});
        },
      );

      test('OrbNameTakenError maps to 409 name_taken (create)', () async {
        orbs.createError = OrbNameTakenError('p1', 'taken');
        final (status, body) = await send('POST', '/api/orbs', {
          'project': 'p1',
          'name': 'taken',
        });
        expect(status, 409);
        expect(body, {'error': 'name_taken', 'name': 'taken'});
      });

      test('OrbRefusalError maps to 400 with its code (create)', () async {
        orbs.createError = OrbRefusalError(
          OrbRefusalError.noRemote,
          'no remote',
        );
        final (status, body) = await send('POST', '/api/orbs', {
          'project': 'p1',
          'name': 'r1',
        });
        expect(status, 400);
        expect(body, {
          'error': OrbRefusalError.noRemote,
          'details': 'no remote',
        });
      });

      test('OrbBootError maps to 502 (create)', () async {
        orbs.createError = OrbBootError('b1', 'boot failed', const []);
        final (status, body) = await send('POST', '/api/orbs', {
          'project': 'p1',
          'name': 'b1',
        });
        expect(status, 502);
        expect(body, {
          'error': 'orb_boot_failed',
          'details': 'boot failed',
          'logTail': <String>[],
        });
      });

      test('OrbImageBuildError maps to 502 docker_build_failed naming the '
          'cause (issue #854)', () async {
        orbs.createError = OrbImageBuildError('tag', 1);
        final (status, body) = await send('POST', '/api/orbs', {
          'project': 'p1',
          'name': 'b2',
        });
        expect(status, 502);
        expect(body['error'], 'docker_build_failed');
        // The cause is named: the failed build's tag and exit code.
        expect(body['details'], contains('tag'));
        expect(body['details'], contains('exited 1'));
      });

      test('OrbPresetRecipeMissingError maps to 400 preset_recipe_missing '
          'naming the pick (spec #846 §5.1, issue #851)', () async {
        // A pick whose catalogue entry carries no install recipe yet
        // (php ships none — node, python, mysql and go do): the family's
        // named refusal, never the generic 500.
        orbs.createError = OrbPresetRecipeMissingError(
          'php',
          'the catalogue entry "php" carries no install recipe yet — its '
              'recipe lands with the entry\'s recipe ticket',
        );
        final (status, body) = await send('POST', '/api/orbs', {
          'project': 'p1',
          'name': 'b3',
        });
        expect(status, 400);
        expect(body['error'], 'preset_recipe_missing');
        expect(body['error'], isNot('internal_error'));
        // The offending pick is named, with the reason.
        expect(body['pick'], 'php');
        expect(body['details'], contains('php'));
        expect(body['details'], contains('recipe'));
      });

      test(
        'an unmapped error maps to 500 internal_error (issue #798)',
        () async {
          orbs.deleteError = StateError('unmapped failure');
          final (status, body) = await send('DELETE', '/api/orbs/any');
          expect(status, 500);
          expect(body, {'error': 'internal_error', 'type': 'StateError'});
        },
      );
    },
  );

  group(
    'orb error mapping — the task-side family through the real OrbTaskService',
    () {
      late _FakeOrbs orbs;
      late BridgeServer server;
      late Uri base;
      late Directory tempDir;

      setUp(() async {
        orbs = _FakeOrbs();
        tempDir = await Directory.systemTemp.createTemp(
          'orb_error_mapping_tasks',
        );
        final tasks = OrbTaskService(
          orbs: orbs,
          sessions: _FakeSessions(_FakeOpencode()),
          file: File('${tempDir.path}/tasks.json'),
          modelService: (url, password) =>
              throw StateError('modelService not needed'),
        );
        server = await BridgeServer.start(port: 0, orbs: orbs, tasks: tasks);
        base = server.baseUri;
      });

      tearDown(() async {
        await server.stop();
        tempDir.deleteSync(recursive: true);
      });

      test('OrbTaskNotFoundError maps to 404 with the id', () async {
        final client = HttpClient();
        final request = await client.postUrl(
          base.replace(path: '/api/orb/wait'),
        );
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({'id': 'unknown-1'}));
        final response = await request.close();
        final text = await response.transform(utf8.decoder).join();
        client.close();
        expect(response.statusCode, 404);
        expect(jsonDecode(text), {'error': 'not_found', 'id': 'unknown-1'});
      });
    },
  );
}
