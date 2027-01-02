// The #819 host-only guard (runtime refusal — the authoritative layer):
// the management endpoints (`POST /api/orb/spawn`,
// `/api/orb/stop|delete|export`, `/api/orb/message`, `/api/orb/sessions`,
// and the image presets' `/api/orb/presets` — POST/GET in issue #863,
// PUT/DELETE in issue #864) refuse a caller
// whose session lives on an orb with 403 `orb_host_only` — the refusal
// names the tool, carries the task-steering reason in `details`, and runs
// **before** any work: no container is created, no session is messaged, no
// orb is stopped/deleted/exported, no preset descriptor is written or
// replaced.
//
// The surviving channels and the unchanged side, pinned here too:
//
// - `POST /api/orb/notify` keeps working from an orb-hosted session (the
//   host-contact channel the guard never touches — here the notifying
//   session is orb-hosted in the durable registry, and the notify still
//   delivers into the calling session);
// - a host caller dispatches exactly as before (no stamp, no refusal);
// - the human's own call (no `session`) is unrestricted.
//
// The question flow's host side (`/api/orb/answer-question`) is unchanged
// and covered by orb_answer_question_endpoint_test.dart; the guard does not
// touch it. The plugin's in-orb tool policy (register only the host-contact
// surface inside an orb) is the complementary layer — pinned in
// orb_agent_tools_test.dart.
//
// The test drives the real route over the fake composite seams (the
// orb_spawn_endpoint_test.dart harness shape) and the real
// [OrbTaskService], so the guard — the transient stamp first, the durable
// task-records registry second — is what is observed, not a mock of it.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/health.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/bridge/orb/orb_task_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

import '../../support/inert_orb_builder.dart';
import '../../support/orb_task_contract_fake.dart';

Future<(int, String)> _postRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(base.replace(path: path));
    request.headers.contentType = ContentType.json;
    if (body.isNotEmpty) request.write(body);
    final response = await request.close();
    final raw = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, raw);
  } finally {
    client.close(force: true);
  }
}

/// A GET read (issue #863: the preset list carries the caller session as a
/// `?session=` query — the GET has no body).
Future<(int, String)> _get(
  Uri base,
  String path, {
  Map<String, String>? query,
}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      base.replace(path: path, queryParameters: query),
    );
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

/// A PUT with a JSON body (issue #864: the preset edit rides PUT on the
/// presets path — the body carries the name and the caller session).
Future<(int, String)> _putRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.putUrl(base.replace(path: path));
    request.headers.contentType = ContentType.json;
    if (body.isNotEmpty) request.write(body);
    final response = await request.close();
    final raw = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, raw);
  } finally {
    client.close(force: true);
  }
}

/// A DELETE with a JSON body (issue #864: the preset delete rides DELETE
/// on the presets path — the body carries the name and the caller
/// session).
Future<(int, String)> _deleteRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.deleteUrl(base.replace(path: path));
    request.headers.contentType = ContentType.json;
    if (body.isNotEmpty) request.write(body);
    final response = await request.close();
    final raw = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, raw);
  } finally {
    client.close(force: true);
  }
}

/// The image pipeline's docker seam (issue #880 wiring): `docker image
/// inspect` always answers "present", so the builder reuses and never
/// builds; the spawner throws if a build is ever attempted — the wiring must
/// not hide a build path.
Future<DockerCliResult> _imagePresent(
  List<String> argv, {
  String? workingDirectory,
}) async => const DockerCliResult(exitCode: 0, stdout: '[]', stderr: '');

Future<DockerProcess> _neverBuilds(
  List<String> argv, {
  String? workingDirectory,
}) => throw StateError('no image build must run in this test');

const _project = OpencodeProject(
  id: 'prj_1',
  name: 'shop',
  canonical: '/home/dev/shop',
);

/// One home-list row: a session as the service reports it. [orb] stamps the
/// row with the orb it lives on (`null` = a host session).
Session _row(String id, {String? orb}) => Session(
  id: id,
  title: id,
  project: const SessionProject(id: 'prj_1', name: 'shop'),
  created: 100,
  location: '/home/dev/shop',
  active: false,
  orb: orb,
);

OrbRecord _runningOrb({String id = 'a1b2c3', String name = 'worker'}) =>
    OrbRecord(
      id: id,
      name: name,
      project: 'prj_1',
      branch: 'orb/$id',
      state: 'running',
      created: '2026-01-01T00:00:00.000Z',
      url: 'http://127.0.0.1:9999',
    );

/// A task record binding [session] to an orb — the durable registry the
/// guard's second branch reads when the home list is blind (issue #726's
/// degraded-list window).
Map<String, Object?> _taskRecord(String session) => {
  'id': 'task_1',
  'orb': 'a1b2c3',
  'project': 'prj_1',
  'orbName': 'worker',
  'branch': 'orb/a1b2c3',
  'session': session,
  'task': 'do the thing',
  'created': 100,
  'status': 'succeeded',
  'summary': 'done',
};

class _FakeOpencode extends OpencodeService {
  SessionDetail Function(String id) detailOf = (id) =>
      throw StateError('getDetail not scripted');

  /// Every prompt delivered, (session id, text) — the refusal tests assert
  /// it stays empty (no session is messaged).
  final List<(String, String)> prompts = [];

  @override
  Future<List<OpencodeProject>> projects() async => [_project];

  @override
  Future<Set<String>> activeSessionIds() async => {};

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {
    prompts.add((id, text));
  }

  @override
  Future<SessionDetail> getDetail(String id) async => detailOf(id);

  @override
  Future<List<SessionMessage>> getMessages(String id) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeBackend extends SessionsRepository {
  _FakeBackend(this.opencode)
    : super(service: opencode, orderStore: _InMemoryOrderStore());

  final _FakeOpencode opencode;

  /// The home list's rows — scriptable per test: the caller rows carry (or
  /// not) the orb stamp the guard reads.
  List<Session> rows = [];

  /// The degraded-list window (issue #726): every home-list read throws, so
  /// only the durable task-records registry can answer the guard.
  bool blindList = false;

  @override
  Future<List<Session>> list() async {
    if (blindList) throw const OpencodeServiceError(502, 'home list blind');
    return rows;
  }
}

/// The dual-role fake (spec #617 F1, issue #619): feeds BOTH the
/// [OrbTaskService] (the contract verbs — delegated to the shared
/// [OrbTaskContractFake]) AND `BridgeServer.start(orbs:)` (typed on the
/// [OrbService] concrete). The surface's own verbs record (the refusal tests
/// assert stop/delete/export never ran); the rest are inert stubs.
class _FakeOrbs implements OrbService {
  _FakeOrbs() : contract = OrbTaskContractFake() {
    contract.listResult = [_runningOrb()];
    contract.passwordResult = null;
    contract.createSessionResult = Session(
      id: 'ses_task',
      title: 'task',
      project: const SessionProject(id: 'prj_orb', name: 'orb'),
      created: 200,
      location: '/workspace',
      active: true,
      orb: 'a1b2c3',
    );
  }

  final OrbTaskContractFake contract;

  String? stoppedId;
  String? deletedId;
  String? exportedId;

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

  @override
  Future<void> stop(String id) async {
    stoppedId = id;
  }

  @override
  Future<void> delete(String id, {bool force = false}) async {
    deletedId = id;
  }

  @override
  Future<String> export(String id) async {
    exportedId = id;
    return '/home/dev/shop/orb-worker-a1b2c3.tar.gz';
  }

  @override
  Future<void> recover() async {}

  @override
  void startLifecyclePass({Duration? interval}) {}

  @override
  void stopLifecyclePass() {}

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
  late _FakeBackend backend;

  // The image pipeline the dispatch tests wire (issue #880): the 'dev'
  // preset created and bound as prj_1's image default, the builder over a
  // docker seam that answers "present" — so the host-caller spawns below
  // proceed exactly as they did before the refusal flip (the guard's
  // orb-hosted refusals run before image resolution either way; the flip's
  // own tests live in orb_spawn_endpoint_test.dart's #880 group).
  late Directory pipelineDir;
  late OrbBuildContext pipelineContext;
  late OrbPresetStore pipelinePresets;
  late OrbImageDefaultStore pipelineDefaults;
  late OrbImageBuilder pipelineBuilder;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('orb-dispatch-guard');
    tasksFile = File('${temp.path}/tasks.json');
    orbs = _FakeOrbs();
    backend = _FakeBackend(_FakeOpencode());
    pipelineDir = await Directory.systemTemp.createTemp('orb-guard-pipeline');
    pipelineContext = OrbBuildContext(dir: pipelineDir);
    await pipelineContext.materialize();
    pipelinePresets = OrbPresetStore(dir: pipelineContext.presetsDir);
    await pipelinePresets.create(name: 'dev', toolchains: ['node']);
    pipelineDefaults = OrbImageDefaultStore(
      file: File('${pipelineDir.path}/image-defaults.json'),
    );
    await pipelineDefaults.set('prj_1', 'dev');
    pipelineBuilder = OrbImageBuilder(
      context: pipelineContext,
      run: _imagePresent,
      spawn: _neverBuilds,
    );
  });

  tearDown(() async {
    // Issue #935: the accepted preset writes kick the eager build on the
    // pipeline's inert builder — settle its window before the throwaway
    // dirs' delete (a late materialize would race them).
    await settleEagerKicks(pipelineBuilder);
    await pipelineDir.delete(recursive: true);
    await temp.delete(recursive: true);
  });

  OrbTaskService tasksWith(List<Map<String, Object?>> records) {
    tasksFile.writeAsStringSync(jsonEncode(records));
    return OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: (url, password) => backend.opencode,
      // Issue #880: the image pipeline — the 'dev' default answers the
      // spawns that name no image, exactly as they resolved before the
      // refusal flip.
      presets: pipelinePresets,
      presetImages: pipelineBuilder,
      imageDefaults: pipelineDefaults,
    );
  }

  Future<BridgeServer> serverWith({
    OrbTaskService? tasks,
    OrbPresetStore? presets,
    OrbImageDefaultStore? imageDefaults,
  }) => BridgeServer.start(
    port: 0,
    health: () => const HealthReport(
      bridge: ComponentStatus.ok,
      opencode: ComponentStatus.ok,
      docker: ComponentStatus.ok,
    ),
    sessions: backend,
    orbs: orbs,
    tasks: tasks,
    presets: presets,
    imageDefaults: imageDefaults,
    // Issue #935: the preset create/edit kicks the eager background build —
    // the pipeline's inert builder (the inspect seam answers "present", the
    // spawner refuses) settles the kicks without docker, on every host.
    orb: pipelineBuilder,
  );

  /// The decoded body of a 403 refusal: the error code, the tool the caller
  /// tried, and the task-steering `details`.
  void expectHostOnlyRefusal(String body, String tool) {
    final decoded = jsonDecode(body) as Map<String, Object?>;
    expect(decoded['error'], 'orb_host_only');
    expect(decoded['tool'], tool);
    final details = decoded['details'] as String? ?? '';
    // The identity steer (two real incidents showed agents stopping to ask
    // who owns this task), the task steer, and the host-contact steer —
    // never a bare permission error.
    expect(details, contains('You are the dispatched orb'));
    expect(details, contains('this task is yours'));
    expect(details, contains('contract branch'));
    expect(details, contains('orb_notify'));
    expect(details, contains(tool));
  }

  group('the #819 host-only guard (runtime refusal)', () {
    test(
      'spawn from an orb-hosted caller is refused, nothing dispatched',
      () async {
        // The caller session lives on the orb (the home-list stamp).
        backend.rows = [_row('ses_orb_caller', orb: 'a1b2c3')];
        final tasks = tasksWith(const []);
        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({'task': 'delegate it', 'session': 'ses_orb_caller'}),
          );
          expect(status, 403);
          expectHostOnlyRefusal(body, 'orb_spawn');
          // No container, no session: the dispatch never ran.
          expect(orbs.contract.createSessionCalls, 0);
          expect(backend.opencode.prompts, isEmpty);
        } finally {
          await server.stop();
        }
      },
    );

    test(
      'stop, delete and export from an orb-hosted caller are refused',
      () async {
        backend.rows = [_row('ses_orb_caller', orb: 'a1b2c3')];
        final server = await serverWith(tasks: tasksWith(const []));
        try {
          for (final path in const [
            '/api/orb/stop',
            '/api/orb/delete',
            '/api/orb/export',
          ]) {
            final (status, body) = await _postRaw(
              server.baseUri,
              path,
              jsonEncode({'orb': 'worker', 'session': 'ses_orb_caller'}),
            );
            expect(status, 403, reason: '$path must refuse the orb caller');
            expectHostOnlyRefusal(body, 'orb_${path.split('/').last}');
          }
          // No orb is stopped/deleted/exported.
          expect(orbs.stoppedId, isNull);
          expect(orbs.deletedId, isNull);
          expect(orbs.exportedId, isNull);
        } finally {
          await server.stop();
        }
      },
    );

    test(
      'message from an orb-hosted caller is refused, no prompt delivered',
      () async {
        backend.rows = [_row('ses_orb_caller', orb: 'a1b2c3')];
        final server = await serverWith(tasks: tasksWith(const []));
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/message',
            jsonEncode({
              'orb_session': 'ses_other_orb',
              'text': 'continue',
              'session': 'ses_orb_caller',
            }),
          );
          expect(status, 403);
          expectHostOnlyRefusal(body, 'orb_message');
          expect(backend.opencode.prompts, isEmpty);
        } finally {
          await server.stop();
        }
      },
    );

    test('sessions from an orb-hosted caller is refused', () async {
      backend.rows = [_row('ses_orb_caller', orb: 'a1b2c3')];
      final server = await serverWith(tasks: tasksWith(const []));
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/sessions',
          jsonEncode({'session': 'ses_orb_caller'}),
        );
        expect(status, 403);
        expectHostOnlyRefusal(body, 'orb_sessions');
      } finally {
        await server.stop();
      }
    });

    test('presets create and list from an orb-hosted caller are refused '
        '(issue #863)', () async {
      // The #863 boundary: the agent tool's endpoints carry the caller
      // session (the create body's `session`, the list's `?session=`
      // query) — an orb-hosted caller is refused before the tier is
      // touched, with the canonical steer.
      backend.rows = [_row('ses_orb_caller', orb: 'a1b2c3')];
      final presetsDir = Directory('${temp.path}/presets-refused');
      final server = await serverWith(
        tasks: tasksWith(const []),
        presets: OrbPresetStore(dir: presetsDir),
      );
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/presets',
          jsonEncode({'name': 'dev', 'session': 'ses_orb_caller'}),
        );
        expect(status, 403);
        expectHostOnlyRefusal(body, 'orb_presets');
        // The refusal runs before the tier is written: no descriptor.
        expect(presetsDir.existsSync(), isFalse);

        final (listStatus, listBody) = await _get(
          server.baseUri,
          '/api/orb/presets',
          query: {'session': 'ses_orb_caller'},
        );
        expect(listStatus, 403);
        expectHostOnlyRefusal(listBody, 'orb_presets');
      } finally {
        await server.stop();
      }
    });

    test('a host caller creates and lists presets (the guard passes it '
        'through, issue #863)', () async {
      // No orb stamp: the guard passes the caller through — the create
      // stores, the list answers.
      backend.rows = [_row('ses_caller')];
      final presetsDir = Directory('${temp.path}/presets-host');
      final server = await serverWith(
        tasks: tasksWith(const []),
        presets: OrbPresetStore(dir: presetsDir),
      );
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/presets',
          jsonEncode({'name': 'dev', 'session': 'ses_caller'}),
        );
        expect(status, 201);
        expect(File('${presetsDir.path}/dev').existsSync(), isTrue);

        final (listStatus, listBody) = await _get(
          server.baseUri,
          '/api/orb/presets',
          query: {'session': 'ses_caller'},
        );
        expect(listStatus, 200);
        final decoded = jsonDecode(listBody) as Map<String, Object?>;
        final presets = decoded['presets']! as List;
        expect((presets.single as Map<String, Object?>)['name'], 'dev');
      } finally {
        await server.stop();
      }
    });

    test('presets edit and delete from an orb-hosted caller are refused '
        '(issue #864)', () async {
      // The #864 boundary: the edit (PUT) and delete (DELETE) calls carry
      // the caller session — an orb-hosted caller is refused before the
      // tier is touched: the descriptor survives both refusals, as it
      // was.
      backend.rows = [_row('ses_orb_caller', orb: 'a1b2c3')];
      final presetsDir = Directory('${temp.path}/presets-refused-864');
      final presets = OrbPresetStore(dir: presetsDir);
      await presets.create(name: 'dev');
      final server = await serverWith(
        tasks: tasksWith(const []),
        presets: presets,
        imageDefaults: OrbImageDefaultStore(
          file: File('${temp.path}/image-defaults-864.json'),
        ),
      );
      try {
        final (status, body) = await _putRaw(
          server.baseUri,
          '/api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': ['node'],
            'session': 'ses_orb_caller',
          }),
        );
        expect(status, 403);
        expectHostOnlyRefusal(body, 'orb_presets');

        final (deleteStatus, deleteBody) = await _deleteRaw(
          server.baseUri,
          '/api/orb/presets',
          jsonEncode({'name': 'dev', 'session': 'ses_orb_caller'}),
        );
        expect(deleteStatus, 403);
        expectHostOnlyRefusal(deleteBody, 'orb_presets');

        // Both refusals ran before the tier was touched: the descriptor
        // is still there, unreplaced and undeleted.
        expect(File('${presetsDir.path}/dev').existsSync(), isTrue);
      } finally {
        await server.stop();
      }
    });

    test('a host caller edits and deletes presets (the guard passes it '
        'through, issue #864)', () async {
      // No orb stamp: the guard passes the caller through — the edit
      // replaces the descriptor, the delete removes it (referenced or
      // not: the answer warns the referencing projects, the reference
      // stays stored).
      backend.rows = [_row('ses_caller')];
      final presetsDir = Directory('${temp.path}/presets-host-864');
      final presets = OrbPresetStore(dir: presetsDir);
      final imageDefaults = OrbImageDefaultStore(
        file: File('${temp.path}/image-defaults-host-864.json'),
      );
      await presets.create(name: 'dev');
      await imageDefaults.set('prj_1', 'dev');
      final server = await serverWith(
        tasks: tasksWith(const []),
        presets: presets,
        imageDefaults: imageDefaults,
      );
      try {
        // The edit carries a satisfiable service pick — mysql (#859's
        // recipe): the store validates picks at create/edit (#910), and
        // the guard's pass-through is what this test pins, not the pick.
        final (status, body) = await _putRaw(
          server.baseUri,
          '/api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'services': ['mysql'],
            'session': 'ses_caller',
          }),
        );
        expect(status, 200);
        expect(jsonDecode(body), {
          'name': 'dev',
          'toolchains': <String>[],
          'services': ['mysql'],
          'packages': <String>[],
          'sources': <String>[],
        });

        final (deleteStatus, deleteBody) = await _deleteRaw(
          server.baseUri,
          '/api/orb/presets',
          jsonEncode({'name': 'dev', 'session': 'ses_caller'}),
        );
        expect(deleteStatus, 200);
        expect(jsonDecode(deleteBody), {
          'name': 'dev',
          'usedBy': ['prj_1'],
        });
        expect(File('${presetsDir.path}/dev').existsSync(), isFalse);
        // The reference stays stored (the consumer-side fallout is the
        // referencing tickets'): the default still answers its name.
        expect(imageDefaults.get('prj_1'), 'dev');
      } finally {
        await server.stop();
      }
    });

    test(
      'the refusal holds in the degraded-list window (durable registry)',
      () async {
        // The home list is blind (issue #726's degraded window): the stamp
        // branch cannot answer, and the durable task-records registry binds
        // the caller's session to the orb — the guard still refuses.
        backend.rows = [_row('ses_orb_caller')];
        final tasks = tasksWith([_taskRecord('ses_orb_caller')]);
        final server = await serverWith(tasks: tasks);
        try {
          backend.blindList = true;
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({'task': 'delegate it', 'session': 'ses_orb_caller'}),
          );
          expect(status, 403);
          expectHostOnlyRefusal(body, 'orb_spawn');
          expect(orbs.contract.createSessionCalls, 0);
        } finally {
          await server.stop();
        }
      },
    );

    test('a host caller dispatches exactly as before (unchanged)', () async {
      // No orb stamp: the guard passes the caller through, the dispatch runs.
      backend.rows = [_row('ses_caller')];
      backend.opencode.detailOf = (id) => SessionDetail(
        id: id,
        title: 'task',
        location: '/workspace',
        cost: 0,
        tokens: const TokenUsage(
          input: 0,
          output: 0,
          reasoning: 0,
          cacheRead: 0,
          cacheWrite: 0,
        ),
      );
      final server = await serverWith(tasks: tasksWith(const []));
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'directory': '/home/dev/shop',
          }),
        );
        expect(status, 201);
        final row = jsonDecode(body) as Map<String, Object?>;
        expect(row['status'], 'running');
        expect(row['caller'], 'ses_caller');
      } finally {
        await server.stop();
      }
    });

    test('the human\'s own call (no session) is unrestricted', () async {
      final server = await serverWith(tasks: tasksWith(const []));
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/stop',
          jsonEncode({'orb': 'worker'}),
        );
        expect(status, 204);
        expect(orbs.stoppedId, 'a1b2c3');
      } finally {
        await server.stop();
      }
    });

    test(
      'notify from an orb-hosted session survives (the host contact)',
      () async {
        // The guard never touches /api/orb/notify: the notifying session is
        // orb-hosted (the durable registry binds it after the dispatch), and
        // the message still reaches the calling session mid-run.
        backend.rows = [_row('ses_caller')];
        backend.opencode.detailOf = (id) => SessionDetail(
          id: id,
          title: 'task',
          location: '/workspace',
          cost: 0,
          tokens: const TokenUsage(
            input: 0,
            output: 0,
            reasoning: 0,
            cacheRead: 0,
            cacheWrite: 0,
          ),
        );
        final server = await serverWith(tasks: tasksWith(const []));
        try {
          final (_, spawnBody) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'session': 'ses_caller',
              'directory': '/home/dev/shop',
            }),
          );
          final taskSession =
              (jsonDecode(spawnBody) as Map<String, Object?>)['session']
                  as String;
          // The dispatch's own prompt (the task text to the orb's session) is
          // not the notify: clear the record before the notify lands.
          backend.opencode.prompts.clear();

          final (status, _) = await _postRaw(
            server.baseUri,
            '/api/orb/notify',
            jsonEncode({
              'message': 'the commit is done',
              'session': taskSession,
            }),
          );
          expect(status, 204);
          expect(backend.opencode.prompts, [
            ('ses_caller', 'Orb worker reports: the commit is done'),
          ]);
        } finally {
          await server.stop();
        }
      },
    );
  });
}
