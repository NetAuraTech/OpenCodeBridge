// The spawn surface's pending-question answer (issue #613, Part 2 of #587 —
// the notification, Part 1, shipped in #597): `POST /api/orb/answer-question`
// behind the global `orb_answer_question` tool. The endpoint test drives the
// real route + task service over a fake composite (host + orb) service, so
// the composite routing (the answer reaches the orb's own service, never the
// host's) is what is observed, and the spawn-tree scoping (issue #100, spec
// §8.4) runs through the real `canControl`.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/health.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/bridge/orb/orb_task_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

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

const _callerRow = Session(
  id: 'ses_caller',
  title: 'caller',
  project: SessionProject(id: 'prj_1', name: 'shop'),
  created: 100,
  location: '/home/dev/shop',
  active: false,
);

const _hostRow = Session(
  id: 'ses_host',
  title: 'host session',
  project: SessionProject(id: 'prj_1', name: 'shop'),
  created: 102,
  location: '/home/dev/shop',
  active: false,
);

/// The orb-side session row the fake home list answers: stamped with the orb
/// id, so the endpoint's session→orb resolution (the spawn-tree scope) has
/// its fact.
Session _orbRow(String id, String orbId) => Session(
  id: id,
  title: 'orb task',
  project: const SessionProject(id: 'prj_orb', name: 'orb'),
  created: 200,
  location: '/workspace',
  active: true,
  orb: orbId,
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

/// The pending question form on the orb's session (the `question` tool's
/// form, the Part 1 notification names it).
const _pendingForm = QuestionForm(
  id: 'frm_1',
  title: 'Questions',
  questions: [
    Question(
      header: 'Color',
      question: 'Pick a color',
      multiple: false,
      options: [
        QuestionOption(label: 'Blue'),
        QuestionOption(label: 'Green'),
      ],
      custom: true,
    ),
  ],
);

/// A scripted [OpencodeService] for one side (host or orb): records which
/// side the question ops reached, answers a pending form on its scripted
/// sessions, and stays out of the way for the spawn (prompt, model read).
class _FakeOpencode extends OpencodeService {
  /// The sessions this side reports (the composite's `listSessions`).
  List<OpencodeSession> sessions = const [];

  /// The session id → pending form `pendingQuestions` answers with.
  Map<String, QuestionForm> pending = const {};

  final List<(String, String)> prompts = [];

  /// The answers submitted, (session id, form id, answers).
  final List<(String, String, List<List<String>>)> answers = [];

  /// When set, [answerQuestion] throws it (a service failure).
  Object? answerError;

  /// Session ids whose `prompt` throws (a dead session — the #672 message
  /// endpoint's service-failure shape scripts it).
  final Set<String> failingPrompts = {};

  @override
  Future<List<OpencodeProject>> projects() async => const [_project];

  @override
  Future<List<OpencodeSession>> listSessions() async =>
      List.unmodifiable(sessions);

  @override
  Future<Set<String>> activeSessionIds() async => {
    for (final s in sessions) s.id,
  };

  @override
  Future<ModelRef?> currentModel(String id) async => null;

  @override
  Future<bool> canCancelTurn(String id) async => true;

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {
    prompts.add((id, text));
    if (failingPrompts.contains(id)) {
      throw const OpencodeServiceError(502, 'session is gone');
    }
  }

  @override
  Future<SessionDetail> getDetail(String id) async => SessionDetail(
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

  @override
  Future<List<QuestionForm>> pendingQuestions(String id) async {
    final form = pending[id];
    return form == null ? const [] : [form];
  }

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answer,
  ) async {
    final error = answerError;
    if (error != null) throw error;
    answers.add((id, formID, answer));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The dual-role fake (spec #617 F1, issue #619): this file feeds BOTH the
/// `OrbTaskService` (the contract verbs — delegated to the shared
/// [OrbTaskContractFake] held in [contract], whose `wake` looks the orb up
/// in the scripted `listResult` exactly as this file's fake did) AND
/// `BridgeServer.start(orbs:)`, which stays typed on the [OrbService]
/// concrete because the orb HTTP surface calls verbs outside the contract.
/// The scriptable fields the old local fake carried are the shared fake's
/// own, re-exposed as pass-through accessors; the surface's own verbs
/// (stop, delete, export, recover, the lifecycle pass) are explicit no-op
/// stubs here. A [createResult] lets the spawn-tree test create the orb
/// (the spawn-tree edge, spec §8.4) — the shared fake's `create` reads it.
class _FakeOrbs implements OrbService {
  _FakeOrbs() : contract = OrbTaskContractFake();

  /// The task module's view: the shared contract fake (its fields are the
  /// scriptable seams — `listResult`, `createResult`, `createSessionResult`,
  /// …).
  final OrbTaskContractFake contract;

  // --- the scriptable fields, re-exposed on the shared fake --------------

  List<OrbRecord> get listResult => contract.listResult;
  set listResult(List<OrbRecord> value) => contract.listResult = value;

  OrbRecord? get createResult => contract.createResult;
  set createResult(OrbRecord? value) => contract.createResult = value;

  Session? get createSessionResult => contract.createSessionResult;
  set createSessionResult(Session? value) =>
      contract.createSessionResult = value;

  // --- the contract verbs: delegate to the shared fake -------------------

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

  // --- the surface's own verbs (outside the task contract) ---------------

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

  // The construction-injected fields the endpoint tests never read (the
  // real service's constructor seams): inert stubs for the analyzer.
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

/// The fake composite (host + orb): the [OpencodeService] the backend's
/// [SessionsRepository] reaches per-session ops through. It routes the
/// question ops (and the spawn's prompt / model read) to whichever side owns
/// the session — the composite routing the endpoint depends on, so an orb
/// session's form is answered on the orb's service, never the host's.
class _FakeComposite implements OpencodeService {
  _FakeComposite(this.host, this.orb);

  final _FakeOpencode host;
  final _FakeOpencode orb;

  _FakeOpencode _for(String sessionId) {
    for (final s in orb.sessions) {
      if (s.id == sessionId) return orb;
    }
    return host;
  }

  @override
  Future<List<OpencodeProject>> projects() => host.projects();

  @override
  Future<List<OpencodeSession>> listSessions() async => [
    ...await host.listSessions(),
    ...await orb.listSessions(),
  ];

  @override
  Future<Set<String>> activeSessionIds() async => {
    ...await host.activeSessionIds(),
    ...await orb.activeSessionIds(),
  };

  @override
  Future<ModelRef?> currentModel(String id) => host.currentModel(id);

  @override
  Future<bool> canCancelTurn(String id) async => true;

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) => _for(id).prompt(id, text, files: files, skills: skills);

  @override
  Future<SessionDetail> getDetail(String id) => _for(id).getDetail(id);

  @override
  Future<List<QuestionForm>> pendingQuestions(String id) =>
      _for(id).pendingQuestions(id);

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) => _for(id).answerQuestion(id, formID, answers);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The [SessionsRepository] whose [list] answers the test's scripted home
/// rows (they carry the `orb` stamp the endpoint resolves the session→orb
/// from) and whose [service] is the fake composite (the per-session ops the
/// route reaches). The task service reads the same instance, so its caller /
/// project resolution sees the same rows.
class _HomeOverrideBackend extends SessionsRepository {
  _HomeOverrideBackend(OpencodeService service)
    : super(service: service, orderStore: _InMemoryOrderStore());

  List<Session> rows = const [];

  @override
  Future<List<Session>> list() async => List.unmodifiable(rows);
}

void main() {
  late Directory temp;
  late File tasksFile;
  late _FakeOrbs orbs;
  late _FakeOpencode host;
  late _FakeOpencode orb;
  late _HomeOverrideBackend backend;

  // The image pipeline the spawn-tree tests wire (issue #880): the 'dev'
  // preset created and bound as prj_1's image default, the builder over a
  // docker seam that answers "present" — so the spawns below proceed exactly
  // as they did before the refusal flip (the flip's own tests live in
  // orb_spawn_endpoint_test.dart's #880 group, which wires its own unbound
  // seams).
  late Directory pipelineDir;
  late OrbBuildContext pipelineContext;
  late OrbPresetStore pipelineStore;
  late OrbImageDefaultStore pipelineDefaults;
  late OrbImageBuilder pipelineBuilder;

  // The orb-side session every test wires (the task the question is on).
  const taskSession = OpencodeSession(
    id: 'ses_task',
    title: 'task',
    projectId: 'prj_orb',
    created: 200,
    location: '/workspace',
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('orb-answer-question');
    tasksFile = File('${temp.path}/tasks.json');
    orbs = _FakeOrbs();
    host = _FakeOpencode();
    orb = _FakeOpencode();
    backend = _HomeOverrideBackend(_FakeComposite(host, orb));
    pipelineDir = await Directory.systemTemp.createTemp('orb-answer-pipeline');
    pipelineContext = OrbBuildContext(dir: pipelineDir);
    await pipelineContext.materialize();
    pipelineStore = OrbPresetStore(dir: pipelineContext.presetsDir);
    await pipelineStore.create(name: 'dev', toolchains: ['node']);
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
    await pipelineDir.delete(recursive: true);
    await temp.delete(recursive: true);
  });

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

  /// One running orb with a live upstream and the pending form on its
  /// session. The home list carries the caller (host) plus the orb's stamped
  /// session — the session→orb fact the endpoint resolves.
  void wireOrb({bool pending = true}) {
    orb.sessions = [taskSession];
    orb.pending = {if (pending) taskSession.id: _pendingForm};
    host.sessions = const [
      OpencodeSession(
        id: 'ses_caller',
        title: 'caller',
        projectId: 'prj_1',
        created: 100,
        location: '/home/dev/shop',
      ),
    ];
    backend.rows = [_callerRow, _orbRow(taskSession.id, 'a1b2c3')];
    orbs.listResult = [_runningOrb()];
  }

  OrbTaskService makeTasks() => OrbTaskService(
    orbs: orbs,
    sessions: backend,
    file: tasksFile,
    modelService: (url, password) => orb,
    // Long poll: the spawn's completion watcher stays quiet during the test.
    pollInterval: const Duration(seconds: 60),
    // Issue #880: the image pipeline — the 'dev' default answers the spawns
    // that name no image, exactly as they resolved before the refusal flip.
    presets: pipelineStore,
    presetImages: pipelineBuilder,
    imageDefaults: pipelineDefaults,
  );

  Future<(int, String)> answer(OrbTaskService? tasks, String body) async {
    final server = await serverWith(tasks: tasks);
    try {
      return await _postRaw(server.baseUri, '/api/orb/answer-question', body);
    } finally {
      await server.stop();
    }
  }

  /// The answer submitted on [svc] is exactly ('ses_task', 'frm_1', [expected])
  /// — a deep comparison (the record's `List` field is not identity-equal to a
  /// fresh literal).
  void expectAnswered(_FakeOpencode svc, List<List<String>> expected) {
    expect(svc.answers, hasLength(1));
    final (sessionId, formId, answers) = svc.answers.single;
    expect(sessionId, 'ses_task');
    expect(formId, 'frm_1');
    expect(answers, equals(expected));
  }

  group('POST /api/orb/answer-question (issue #613)', () {
    test('routes a pending form to the orb service, not the host', () async {
      wireOrb();
      final (status, body) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_1',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 204);
      expect(body, '');
      // The answer reached the ORB service (the session's owner) — the
      // composite routing, not the host.
      expectAnswered(orb, [
        ['Blue'],
      ]);
      expect(host.answers, isEmpty);
    });

    test(
      'a caller session scopes the answer to its spawn tree (issue #100)',
      () async {
        // The caller creates the orb (the spawn-tree edge, spec §8.4): no orb
        // exists yet, so the spawn creates it and records the edge.
        orbs.createResult = _runningOrb();
        orbs.createSessionResult = _orbRow(taskSession.id, 'a1b2c3');
        wireOrb();
        orbs.listResult =
            const []; // the orb is created by the spawn, not preset
        final tasks = makeTasks();
        final server = await serverWith(tasks: tasks);
        try {
          final (spawnStatus, _) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'wait': false,
              'session': 'ses_caller',
            }),
          );
          expect(spawnStatus, 201, reason: 'the spawn-tree edge must land');
          // The orb now exists (created by ses_caller).
          orbs.listResult = [_runningOrb()];

          // The spawner answers its own orb's question: 204.
          final (ownStatus, _) = await _postRaw(
            server.baseUri,
            '/api/orb/answer-question',
            jsonEncode({
              'orb_session': 'ses_task',
              'form_id': 'frm_1',
              'answers': [
                ['Blue'],
              ],
              'session': 'ses_caller',
            }),
          );
          expect(ownStatus, 204);
          expect(orb.answers, hasLength(1));

          // A session with no edge into the orb's tree is refused (403).
          final (otherStatus, otherBody) = await _postRaw(
            server.baseUri,
            '/api/orb/answer-question',
            jsonEncode({
              'orb_session': 'ses_task',
              'form_id': 'frm_1',
              'answers': [
                ['Green'],
              ],
              'session': 'ses_other',
            }),
          );
          expect(otherStatus, 403);
          expect(jsonDecode(otherBody), {
            'error': 'permission_denied',
            'orb': 'a1b2c3',
          });
          // The refused answer reached no service.
          expect(orb.answers, hasLength(1));
        } finally {
          await server.stop();
        }
      },
    );

    test('the human (no caller session) answers unrestricted', () async {
      wireOrb();
      final (status, _) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_1',
          'answers': [
            ['Green'],
          ],
        }),
      );
      expect(status, 204);
      expectAnswered(orb, [
        ['Green'],
      ]);
    });

    test(
      'a pending form is answerable inside the degraded-list window (issue '
      '#733: the session→orb resolution falls back to the durable registry)',
      () async {
        // The #733 bug: the answer-question route lacked the durable
        // registry fallback the message path grew in #726, so a pending form
        // answered inside the degraded-list window 404ed where messaging
        // succeeded. Through the session-ownership resolver both routes
        // resolve the same way: a pending form is answerable whenever the
        // orb is running.
        // The caller creates the orb (the spawn-tree edge, spec §8.4) — the
        // same shape as the message fallback test, so the spawn resolves its
        // project from the caller's row.
        orbs.createResult = _runningOrb();
        orbs.createSessionResult = _orbRow(taskSession.id, 'a1b2c3');
        wireOrb();
        orbs.listResult = const []; // the orb is created by the spawn
        final tasks = makeTasks();
        final server = await serverWith(tasks: tasks);
        try {
          // The spawn records the task (and its session → orb pair).
          final (spawnStatus, _) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'wait': false,
              'session': 'ses_caller',
            }),
          );
          expect(spawnStatus, 201);

          // The home list goes blind for the orb's row (the degraded window:
          // the composite dropped the orb's rows — the registry purge) while
          // the orb itself is still running.
          backend.rows = [_callerRow];
          orbs.listResult = [_runningOrb()];

          // The pending form is still answerable: 204, and the answer
          // reaches the orb's service (the session's owner).
          final (status, _) = await _postRaw(
            server.baseUri,
            '/api/orb/answer-question',
            jsonEncode({
              'orb_session': 'ses_task',
              'form_id': 'frm_1',
              'answers': [
                ['Blue'],
              ],
              'session': 'ses_caller',
            }),
          );
          expect(status, 204);
          expectAnswered(orb, [
            ['Blue'],
          ]);
        } finally {
          await server.stop();
        }
      },
    );

    test('a host session (no orb stamp) is a 404 not_found', () async {
      wireOrb();
      backend.rows = [_callerRow, _orbRow(taskSession.id, 'a1b2c3'), _hostRow];
      final (status, body) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_host',
          'form_id': 'frm_1',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
      expect(orb.answers, isEmpty);
      expect(host.answers, isEmpty);
    });

    test('an unknown session id is a 404 not_found', () async {
      wireOrb();
      final (status, body) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_gone',
          'form_id': 'frm_1',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
    });

    test('a form that is not pending is a 404 not_found', () async {
      wireOrb(pending: false);
      final (status, body) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_gone',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
      expect(orb.answers, isEmpty);
    });

    test('a malformed body is a 400 invalid_body', () async {
      wireOrb();
      // Missing orb_session.
      var (status, _) = await answer(
        makeTasks(),
        jsonEncode({
          'form_id': 'frm_1',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 400);
      // Missing form_id.
      (status, _) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 400);
      // A non-string answers entry.
      (status, _) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_1',
          'answers': [42],
        }),
      );
      expect(status, 400);
      expect(orb.answers, isEmpty);
    });

    test('a bare string entry is a free-text answer', () async {
      wireOrb();
      final (status, _) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_1',
          'answers': ['just a thought'],
        }),
      );
      expect(status, 204);
      expectAnswered(orb, [
        ['just a thought'],
      ]);
    });

    test('a service failure is a 502 opencode_unreachable', () async {
      wireOrb();
      orb.answerError = const OpencodeServiceError(502, 'orb is down');
      final (status, body) = await answer(
        makeTasks(),
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_1',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 502);
      expect(jsonDecode(body), {'error': 'opencode_unreachable'});
    });

    test('without a task service answers 503 opencode_unavailable', () async {
      wireOrb();
      final (status, body) = await answer(
        null,
        jsonEncode({
          'orb_session': 'ses_task',
          'form_id': 'frm_1',
          'answers': [
            ['Blue'],
          ],
        }),
      );
      expect(status, 503);
      expect(jsonDecode(body), {'error': 'opencode_unavailable'});
    });
  });

  // Issue #672: the host → orb message endpoint (`POST /api/orb/message`),
  // behind the global `orb_message` tool — the same harness as the
  // answer-question group above (the real route + task service over the fake
  // composite, so the composite routing — the prompt reaches the orb's own
  // service — is what is observed, and the spawn-tree scoping runs through
  // the real `canControl`).
  group('POST /api/orb/message (issue #672)', () {
    Future<(int, String)> message(OrbTaskService? tasks, String body) async {
      final server = await serverWith(tasks: tasks);
      try {
        return await _postRaw(server.baseUri, '/api/orb/message', body);
      } finally {
        await server.stop();
      }
    }

    test('routes the prompt to the orb service, not the host', () async {
      wireOrb();
      final (status, _) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_task', 'text': 'reprends'}),
      );
      // The sessions prompt endpoint's answer: accepted, not processed.
      expect(status, 202);
      // The prompt reached the ORB service (the session's owner) — the
      // composite routing, not the host.
      expect(orb.prompts, [('ses_task', 'reprends')]);
      expect(host.prompts, isEmpty);
    });

    test(
      'a caller session scopes the message to its spawn tree (issue #100)',
      () async {
        // The caller creates the orb (the spawn-tree edge, spec §8.4): no orb
        // exists yet, so the spawn creates it and records the edge.
        orbs.createResult = _runningOrb();
        orbs.createSessionResult = _orbRow(taskSession.id, 'a1b2c3');
        wireOrb();
        orbs.listResult =
            const []; // the orb is created by the spawn, not preset
        final tasks = makeTasks();
        final server = await serverWith(tasks: tasks);
        try {
          final (spawnStatus, _) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'wait': false,
              'session': 'ses_caller',
            }),
          );
          expect(spawnStatus, 201, reason: 'the spawn-tree edge must land');
          // The orb now exists (created by ses_caller). The spawn's own
          // dispatch prompt (onto the orb session) is not the test's
          // subject: clear it.
          orbs.listResult = [_runningOrb()];
          orb.prompts.clear();

          // The spawner messages its own orb: 202.
          final (ownStatus, _) = await _postRaw(
            server.baseUri,
            '/api/orb/message',
            jsonEncode({
              'orb_session': 'ses_task',
              'text': 'reprends',
              'session': 'ses_caller',
            }),
          );
          expect(ownStatus, 202);
          expect(orb.prompts, [('ses_task', 'reprends')]);

          // A session with no edge into the orb's tree is refused (403).
          final (otherStatus, otherBody) = await _postRaw(
            server.baseUri,
            '/api/orb/message',
            jsonEncode({
              'orb_session': 'ses_task',
              'text': 'au revoir',
              'session': 'ses_other',
            }),
          );
          expect(otherStatus, 403);
          expect(jsonDecode(otherBody), {
            'error': 'permission_denied',
            'orb': 'a1b2c3',
          });
          // The refused message reached no service.
          expect(orb.prompts, hasLength(1));
          expect(host.prompts, isEmpty);
        } finally {
          await server.stop();
        }
      },
    );

    test('the human (no caller session) messages unrestricted', () async {
      wireOrb();
      final (status, _) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_task', 'text': 'finis-en'}),
      );
      expect(status, 202);
      expect(orb.prompts, [('ses_task', 'finis-en')]);
    });

    test('a session the live list does not stamp falls back to the task '
        'record (issue #726: the registry purge must not refuse a running '
        'orb)', () async {
      // The #726 symptom: the composite's live stamp is a transient read — a
      // degraded docker-list window (or a reconcile during one) drops the
      // orb's home-list rows while the container is still alive (the app UI
      // still shows the orb `running`), and the message was refused 404
      // "the session is unknown". The task record carries the durable
      // `session → orb` pair the spawn recorded, so the resolution falls
      // back to it.
      wireOrb();
      // The caller creates the orb (the spawn-tree edge, spec §8.4) — the
      // same shape as the spawn-tree test above, so the spawn resolves its
      // project from the caller's row.
      orbs.createResult = _runningOrb();
      orbs.createSessionResult = _orbRow(taskSession.id, 'a1b2c3');
      orbs.listResult = const []; // the orb is created by the spawn
      final tasks = makeTasks();
      final server = await serverWith(tasks: tasks);
      try {
        // The spawn records the task (and its session → orb pair).
        final (spawnStatus, _) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'wait': false,
            'session': 'ses_caller',
          }),
        );
        expect(spawnStatus, 201);
        orb.prompts.clear();

        // The home list goes blind for the orb's row (the degraded window:
        // the composite dropped the orb's rows — the registry purge) while
        // the orb itself is still running.
        backend.rows = [_callerRow];
        orbs.listResult = [_runningOrb()];

        // The message still resolves: 202, and the prompt reaches the orb's
        // service (the session's owner).
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/message',
          jsonEncode({
            'orb_session': 'ses_task',
            'text': 'reprends',
            'session': 'ses_caller',
          }),
        );
        expect(status, 202);
        expect(orb.prompts, [('ses_task', 'reprends')]);
      } finally {
        await server.stop();
      }
    });

    test('a truly unknown session stays a 404 even with the fallback '
        '(issue #726)', () async {
      wireOrb();
      final (status, body) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_gone', 'text': 'hello'}),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
      expect(orb.prompts, isEmpty);
    });

    test('a host session (no orb stamp) is a 404 not_found', () async {
      wireOrb();
      backend.rows = [_callerRow, _orbRow(taskSession.id, 'a1b2c3'), _hostRow];
      final (status, body) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_host', 'text': 'hello'}),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
      expect(orb.prompts, isEmpty);
      expect(host.prompts, isEmpty);
    });

    test('an unknown session id is a 404 not_found', () async {
      wireOrb();
      final (status, body) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_gone', 'text': 'hello'}),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
    });

    test('a malformed body is a 400 invalid_body', () async {
      wireOrb();
      // Missing orb_session.
      var (status, _) = await message(
        makeTasks(),
        jsonEncode({'text': 'hello'}),
      );
      expect(status, 400);
      // Missing text.
      (status, _) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_task'}),
      );
      expect(status, 400);
      // A blank text (the sessions prompt endpoint's shape: empty is invalid).
      (status, _) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_task', 'text': '   '}),
      );
      expect(status, 400);
      expect(orb.prompts, isEmpty);
    });

    test('a service failure is a 502 opencode_unreachable', () async {
      wireOrb();
      orb.failingPrompts.add('ses_task');
      final (status, body) = await message(
        makeTasks(),
        jsonEncode({'orb_session': 'ses_task', 'text': 'hello'}),
      );
      expect(status, 502);
      expect(jsonDecode(body), {'error': 'opencode_unreachable'});
    });

    test('without a task service answers 503 opencode_unavailable', () async {
      wireOrb();
      final (status, body) = await message(
        null,
        jsonEncode({'orb_session': 'ses_task', 'text': 'hello'}),
      );
      expect(status, 503);
      expect(jsonDecode(body), {'error': 'opencode_unavailable'});
    });
  });

  // Issue #726: the orb-session discovery endpoint (`POST /api/orb/sessions`),
  // behind the global `orb_sessions` tool — the same harness as the
  // message group above (the real route + task service over the fake
  // composite), so the spawn-tree scoping runs through the real `canControl`.
  group('POST /api/orb/sessions (issue #726)', () {
    Future<(int, String)> sessions(OrbTaskService? tasks, String body) async {
      final server = await serverWith(tasks: tasks);
      try {
        return await _postRaw(server.baseUri, '/api/orb/sessions', body);
      } finally {
        await server.stop();
      }
    }

    test('the human (no caller) lists every orb\'s sessions', () async {
      wireOrb();
      backend.rows = [
        _callerRow,
        _orbRow(taskSession.id, 'a1b2c3'),
        _orbRow('ses_other_orb', 'x9y8z7'),
      ];
      orbs.listResult = [
        _runningOrb(id: 'a1b2c3', name: 'worker'),
        _runningOrb(id: 'x9y8z7', name: 'helper'),
      ];
      final (status, body) = await sessions(makeTasks(), jsonEncode({}));
      expect(status, 200);
      final decoded = jsonDecode(body) as Map<String, Object?>;
      final rows = (decoded['sessions'] as List).cast<Map<String, Object?>>();
      expect(rows, hasLength(2));
      final bySession = {for (final r in rows) r['session']: r};
      expect(bySession['ses_task']!['orb'], 'a1b2c3');
      expect(bySession['ses_task']!['orbName'], 'worker');
      expect(bySession['ses_other_orb']!['orb'], 'x9y8z7');
      expect(bySession['ses_other_orb']!['orbName'], 'helper');
      // The orb id → name map rides alongside the rows.
      expect(decoded['orbs'], {'a1b2c3': 'worker', 'x9y8z7': 'helper'});
    });

    test('an agent lists only its own spawn tree\'s sessions', () async {
      // The caller creates the orb (the spawn-tree edge, spec §8.4).
      orbs.createResult = _runningOrb();
      orbs.createSessionResult = _orbRow(taskSession.id, 'a1b2c3');
      wireOrb();
      orbs.listResult = const []; // the orb is created by the spawn
      final tasks = makeTasks();
      final server = await serverWith(tasks: tasks);
      try {
        final (spawnStatus, _) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'wait': false,
            'session': 'ses_caller',
          }),
        );
        expect(spawnStatus, 201, reason: 'the spawn-tree edge must land');
        orbs.listResult = [_runningOrb()];
        backend.rows = [
          _callerRow,
          _orbRow(taskSession.id, 'a1b2c3'),
          _orbRow('ses_foreign', 'x9y8z7'),
        ];

        // The spawner sees its own orb's session only — the foreign one is
        // outside its spawn tree (issue #100, spec §8.4).
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/sessions',
          jsonEncode({'session': 'ses_caller'}),
        );
        expect(status, 200);
        final decoded = jsonDecode(body) as Map<String, Object?>;
        final rows = (decoded['sessions'] as List).cast<Map<String, Object?>>();
        expect(rows, hasLength(1));
        expect(rows.single['session'], taskSession.id);
        expect(rows.single['orb'], 'a1b2c3');
      } finally {
        await server.stop();
      }
    });

    test('a host session (no orb stamp) is never listed', () async {
      wireOrb();
      backend.rows = [_callerRow, _hostRow];
      final (status, body) = await sessions(makeTasks(), jsonEncode({}));
      expect(status, 200);
      final decoded = jsonDecode(body) as Map<String, Object?>;
      expect(decoded['sessions'], isEmpty);
    });

    test('without a task service answers 503 opencode_unavailable', () async {
      wireOrb();
      final (status, body) = await sessions(
        null,
        jsonEncode({'session': 'ses_caller'}),
      );
      expect(status, 503);
      expect(jsonDecode(body), {'error': 'opencode_unavailable'});
    });
  });
}
