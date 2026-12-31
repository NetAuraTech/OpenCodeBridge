// The spawn surface's HTTP endpoints (issue #99, spec §8.2/§8.3): `POST
// /api/orb/spawn` behind the global orb_spawn tool (issue #887 removed the
// synchronous wait endpoint — the spawn answers immediately, the completion
// notification is the only wake path). The service seams are the same fakes
// as the task-service tests, driving the real OrbTaskService.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/health.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_catalogue.dart';
import 'package:opencodebridge/bridge/orb/orb_catalogue_recipes.dart';
import 'package:opencodebridge/bridge/orb/orb_embedded.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/bridge/orb/orb_task_service.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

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

const _project = OpencodeProject(
  id: 'prj_1',
  name: 'shop',
  canonical: '/home/dev/shop',
);

/// The remote tip the fake orb service's `remoteBranchTip` answers (issue
/// #352): a verified push, so a `succeeded` turn settles `succeeded`.
const _remoteTip = 'a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0';

final _callerRow = Session(
  id: 'ses_caller',
  title: 'caller',
  project: const SessionProject(id: 'prj_1', name: 'shop'),
  created: 100,
  location: '/home/dev/shop',
  active: false,
);

OrbRecord _runningOrb({
  String id = 'a1b2c3',
  String name = 'worker',
  OrbPr? pr,
}) => OrbRecord(
  id: id,
  name: name,
  project: 'prj_1',
  branch: 'orb/$id',
  state: 'running',
  created: '2026-01-01T00:00:00.000Z',
  url: 'http://127.0.0.1:9999',
  pr: pr,
);

class _FakeOpencode extends OpencodeService {
  SessionDetail Function(String id) detailOf = (id) =>
      throw StateError('getDetail not scripted');
  List<SessionMessage> messagesResult = const [];

  /// The service's active list (the idle settle of issue #169 reads it
  /// through the backend's detailWithActive).
  Set<String> activeIds = {};

  /// The per-orb model registry the availability probe reads (ticket #495).
  List<ModelOption> listModelsResult = const [];

  @override
  Future<List<OpencodeProject>> projects() async => [_project];

  @override
  Future<Set<String>> activeSessionIds() async => activeIds;

  /// Every prompt delivered, (session id, text) — the shell refusal
  /// delivers none (issue #149).
  final List<(String, String)> prompts = [];

  /// Session ids whose `prompt` throws (a dead session — the #672 notify
  /// endpoint's best-effort failure shape scripts it).
  final Set<String> failingPrompts = {};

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
  Future<SessionDetail> getDetail(String id) async => detailOf(id);

  @override
  Future<List<SessionMessage>> getMessages(String id) async => messagesResult;

  @override
  Future<List<ModelOption>> listModels() async => listModelsResult;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeBackend extends SessionsRepository {
  _FakeBackend(this.opencode)
    : super(service: opencode, orderStore: _InMemoryOrderStore());

  final _FakeOpencode opencode;

  /// A second caller in the same project (issue #147's attribution rows).
  Session? otherCaller;

  @override
  Future<List<Session>> list() async => [_callerRow, ?otherCaller];
}

/// The dual-role fake (spec #617 F1, issue #619): this file feeds BOTH the
/// `OrbTaskService` (the contract verbs — delegated to the shared
/// [OrbTaskContractFake] held in [contract]) AND `BridgeServer.start(orbs:)`,
/// which stays typed on the [OrbService] concrete because the orb HTTP
/// surface calls verbs outside the contract. The scriptable fields the old
/// local fake carried are the shared fake's own, re-exposed here as plain
/// pass-through accessors so every test line keeps reading and setting the
/// exact name it used; the surface's own verbs (stop, delete, export,
/// recover, the lifecycle pass) are explicit no-op/recording stubs with
/// their recording fields (stoppedId, stopError, deletedId, deleteForce,
/// exportResult, exportedId) staying in this class.
class _FakeOrbs implements OrbService {
  _FakeOrbs() : contract = OrbTaskContractFake() {
    // The old local fake's defaults: one running orb in the list (the
    // spawn's wake-or-use path needs an orb present unless a test scripts
    // the list empty), a `null` password (this file's fake defaulted it to
    // null — the model-availability tests script it explicitly; the shared
    // fake's non-empty default would make the live-upstream gate pass where
    // these tests never armed it), and the scripted task session the
    // dispatches answer (`ses_task` — the row the spawn's answer carries).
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

  /// The task module's view: the shared contract fake (its fields are the
  /// scriptable seams — `listResult`, `createResult`, `wokenId`, …).
  final OrbTaskContractFake contract;

  // --- the surface's recording fields (spawn/stop/delete/export) ---------

  String? stoppedId;
  Object? stopError;
  String? deletedId;
  bool? deleteForce;
  String exportResult = '/home/dev/shop/orb-worker-a1b2c3.tar.gz';
  String? exportedId;

  // --- the scriptable fields, re-exposed on the shared fake --------------

  /// The scripted list, defaulted to one running orb — this file's old fake
  /// default (the spawn's wake-or-use path needs an orb present); the
  /// shared fake's own default (empty) is overridden here at construction.
  List<OrbRecord> get listResult => contract.listResult;
  set listResult(List<OrbRecord> value) => contract.listResult = value;

  OrbRecord? get wakeResult => contract.wakeResult;
  set wakeResult(OrbRecord? value) => contract.wakeResult = value;

  String? get wokenId => contract.wokenId;
  set wokenId(String? value) => contract.wokenId = value;

  OrbRecord? get createResult => contract.createResult;
  set createResult(OrbRecord? value) => contract.createResult = value;

  String? get createName => contract.createName;

  String? get createBase => contract.createBase;

  String? get createBranch => contract.createBranch;

  String? get createImage => contract.createImage;

  /// The scripted `create` error (issue #854's boot-vs-build distinction:
  /// the boot failure scripts it).
  Object? get createError => contract.createError;
  set createError(Object? value) => contract.createError = value;

  String? get seedBranchResult => contract.seedBranchResult;
  set seedBranchResult(String? value) => contract.seedBranchResult = value;

  Object? get seedBranchError => contract.seedBranchError;
  set seedBranchError(Object? value) => contract.seedBranchError = value;

  String? get seedRequested => contract.seedRequested;

  String? get createSessionOrbId => contract.createSessionOrbId;

  String? get passwordResult => contract.passwordResult;
  set passwordResult(String? value) => contract.passwordResult = value;

  String? get containerStateResult => contract.containerStateResult;
  set containerStateResult(String? value) =>
      contract.containerStateResult = value;

  bool get stoppedMarkerResult => contract.stoppedMarkerResult;
  set stoppedMarkerResult(bool value) => contract.stoppedMarkerResult = value;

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
  Future<void> stop(String id) async {
    final error = stopError;
    if (error != null) throw error;
    stoppedId = id;
  }

  @override
  Future<void> delete(String id, {bool force = false}) async {
    deletedId = id;
    deleteForce = force;
  }

  @override
  Future<String> export(String id) async {
    exportedId = id;
    return exportResult;
  }

  /// The startup recovery (issue #102) and the lifecycle pass (#115) run at
  /// bridge startup/stop; no orb actually runs in these tests.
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

/// A scripted docker CLI child (the image builder's seam, issue #853): the
/// build's streams and exit are scripted — a pre-exited child answers
/// immediately, the builder listening on the closed streams.
class _FakeProcess {
  final StreamController<String> stdout = StreamController<String>();
  final StreamController<String> stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  DockerProcess toProcess() => DockerProcess(
    stdout: stdout.stream,
    stderr: stderr.stream,
    exitCode: _exit.future,
    kill: kill,
  );

  Future<void> kill() async {
    exit(0);
  }

  void exit(int code) {
    stdout.close();
    stderr.close();
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

/// The DockerRunner/DockerSpawner seam, scripted (the image builder's).
class _FakeDocker {
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<DockerCliResult> runResults = [];
  DockerCliResult runResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  /// The next children the spawner returns, in order.
  final List<_FakeProcess> processes = [];

  (DockerRunner, DockerSpawner) bind() => (_run, _spawn);

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    return runResults.isNotEmpty ? runResults.removeAt(0) : runResult;
  }

  Future<DockerProcess> _spawn(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    spawnArgs.add(List.of(argv));
    final process = processes.isNotEmpty
        ? processes.removeAt(0)
        : _FakeProcess();
    return process.toProcess();
  }
}

/// The `docker image inspect` answers of the seam's fakes: the image is
/// missing (the daemon's "No such image" — the builder's missing verdict),
/// or present (the reuse verdict).
const DockerCliResult _imageMissing = DockerCliResult(
  exitCode: 1,
  stdout: '',
  stderr: 'Error response from daemon: No such image',
);
const DockerCliResult _presentImage = DockerCliResult(
  exitCode: 0,
  stdout: '[]',
  stderr: '',
);

SessionDetail _detail(String id, {String? outcome}) => SessionDetail(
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
  outcome: outcome,
);

/// The image pipeline the spawn surface's rewired tests wire (issue #880):
/// the preset tier ('dev' created), the per-project default ('dev' bound
/// for prj_1 — the caller resolves to it), and the builder over a docker
/// seam whose inspects answer "present" (nothing builds). A spawn naming no
/// image resolves through the default exactly as it did before the refusal
/// flip; the flip's own tests are the #880 group, which wires its own
/// (unbound) seams instead.
class _ImagePipeline {
  _ImagePipeline._({
    required this.dir,
    required this.store,
    required this.defaults,
    required this.builder,
    required this.docker,
  });

  final Directory dir;
  final OrbPresetStore store;
  final OrbImageDefaultStore defaults;
  final OrbImageBuilder builder;
  final _FakeDocker docker;

  static Future<_ImagePipeline> create() async {
    final dir = await Directory.systemTemp.createTemp('orb-spawn-pipeline');
    final context = OrbBuildContext(dir: dir);
    await context.materialize();
    final store = OrbPresetStore(dir: context.presetsDir);
    await store.create(name: 'dev', toolchains: ['node']);
    final defaults = OrbImageDefaultStore(
      file: File('${dir.path}/image-defaults.json'),
    );
    await defaults.set('prj_1', 'dev');
    final docker = _FakeDocker()..runResult = _presentImage;
    final (run, spawn) = docker.bind();
    final builder = OrbImageBuilder(context: context, run: run, spawn: spawn);
    return _ImagePipeline._(
      dir: dir,
      store: store,
      defaults: defaults,
      builder: builder,
      docker: docker,
    );
  }

  Future<void> dispose() async {
    await dir.delete(recursive: true);
  }
}

void main() {
  late Directory temp;
  late File tasksFile;
  late _FakeOrbs orbs;
  late _FakeBackend backend;

  /// The image pipeline the rewired groups wire (issue #880): assigned in
  /// each affected group's setUp, disposed in its tearDown — never a group
  /// shadow of the same name.
  late _ImagePipeline pipeline;

  /// The per-orb model client the task service's model probe builds
  /// (ticket #495): the orb's own service, pointed at its url with its
  /// derived password. These tests neither probe availability nor set a
  /// model the orb rejects, so the client is never asked for a registry —
  /// the composite's fake stands in for the per-orb service.
  OpencodeService modelClient(Uri url, String password) => backend.opencode;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('orb-spawn-endpoint');
    tasksFile = File('${temp.path}/tasks.json');
    orbs = _FakeOrbs();
    backend = _FakeBackend(_FakeOpencode());
  });

  tearDown(() async {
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

  group('POST /api/orb/spawn', () {
    // Issue #880 (contract A): the image pipeline is wired here — the 'dev'
    // preset created and bound as prj_1's image default — so the spawns
    // below proceed exactly as they did before the refusal flip (the flip's
    // own tests are the #880 group below).
    setUp(() async {
      pipeline = await _ImagePipeline.create();
    });

    tearDown(() async {
      await pipeline.dispose();
    });

    test('without a task service answers 503 opencode_unavailable', () async {
      final server = await serverWith(tasks: null);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do it", "session": "ses_caller"}',
        );
        expect(status, 503);
        expect(jsonDecode(body), {'error': 'opencode_unavailable'});
      } finally {
        await server.stop();
      }
    });

    test('answers 201 with the dispatched task', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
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
        final row = jsonDecode(body);
        expect(row['status'], 'running');
        expect(row['orb'], 'a1b2c3');
        expect(row['orbName'], 'worker');
        expect(row['branch'], 'orb/a1b2c3');
        expect(row['session'], 'ses_task');
        expect(row['caller'], 'ses_caller');
      } finally {
        await server.stop();
      }
    });

    test(
      'a branch in the body is threaded to the create (issue #353)',
      () async {
        final tasks = OrbTaskService(
          orbs: orbs,
          sessions: backend,
          file: tasksFile,
          modelService: modelClient,
          presets: pipeline.store,
          presetImages: pipeline.builder,
          imageDefaults: pipeline.defaults,
        );
        // No orb yet: the spawn creates one, threading the named branch.
        orbs.listResult = const [];
        final created = OrbRecord(
          id: 'a1b2c3',
          name: 'worker',
          project: 'prj_1',
          branch: 't353-branch-contract',
          state: 'running',
          created: '2026-01-01T00:00:00.000Z',
          url: 'http://127.0.0.1:9999',
        );
        orbs.createResult = created;
        backend.opencode.detailOf = (id) => _detail(id);
        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'session': 'ses_caller',
              'branch': 't353-branch-contract',
            }),
          );
          expect(status, 201);
          // The named branch reached the create…
          expect(orbs.createBranch, 't353-branch-contract');
          // …and the task's branch is the single branch artifact.
          final row = jsonDecode(body);
          expect(row['branch'], 't353-branch-contract');
        } finally {
          await server.stop();
        }
      },
    );

    test('the dispatched task settles through the service — the spawn answered '
        'the dispatch immediately (issue #887)', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        pollInterval: const Duration(milliseconds: 5),
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        final (status, spawnBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the thing", "session": "ses_caller"}',
        );
        // Issue #887: the answer is the dispatched task, immediately —
        // no wait endpoint holds the call for the settle.
        expect(status, 201);
        final id = jsonDecode(spawnBody)['id'] as String;

        // The orb session's turn ends; the watcher settles the record and
        // the completion notification wakes the caller.
        backend.opencode.detailOf = (id2) => _detail(id2, outcome: 'succeeded');
        backend.opencode.messagesResult = const [
          SessionMessage(id: 'm', role: 'assistant', text: 'All done.'),
        ];

        // Observe the settle through the service (the read that remains —
        // the synchronous wait surface is gone).
        var settled = tasks.task(id);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (settled == null || !settled.isDone) {
          if (DateTime.now().isAfter(deadline)) {
            fail('the task did not settle before the deadline');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
          settled = tasks.task(id);
        }
        expect(settled.status, 'succeeded');
        expect(settled.summary, 'All done.');
        expect(settled.branch, 'orb/a1b2c3');
        // Issue #352: the verified push's remote tip lands on the record —
        // the coverage survives the wait surface's removal.
        expect(settled.sha, _remoteTip);
      } finally {
        await server.stop();
      }
    });

    test('a missing or blank task is a 400 invalid_body', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        expect(
          (await _postRaw(server.baseUri, '/api/orb/spawn', '{}')).$1,
          400,
        );
        expect(
          (await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            '{"task": "  "}',
          )).$1,
          400,
        );
      } finally {
        await server.stop();
      }
    });

    test('an unresolvable caller is a 400 project_unknown', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do it", "session": "ses_gone"}',
        );
        expect(status, 400);
        expect(jsonDecode(body), {'error': 'project_unknown'});
      } finally {
        await server.stop();
      }
    });

    test('a shell-less orb is a 400 no_shell carrying the boot reason and '
        'dispatches nothing (issue #149)', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      orbs.listResult = [
        OrbRecord(
          id: 'a1b2c3',
          name: 'worker',
          project: 'prj_1',
          branch: 'orb/a1b2c3',
          state: 'broken:shell',
          bootReason:
              'FATAL: no usable shell — the agent could not run a command '
              '— shell: tried sh -c \'printf ok\'',
          created: '2026-01-01T00:00:00.000Z',
        ),
      ];
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do it", "session": "ses_caller"}',
        );
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'no_shell');
        // The reason is the boot's, so a caller says "spawned, works
        // nowhere — because …" rather than guessing.
        expect(refused['details'], contains('no usable shell'));
        // No wake, no session, no prompt: nothing ran anywhere.
        expect(orbs.wokenId, isNull, reason: 'no wake was attempted');
        expect(orbs.createSessionOrbId, isNull, reason: 'no session');
        expect(backend.opencode.prompts, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('a busy orb is a 400 orb_busy naming the orb and running task, '
        'dispatching nothing (issue #351)', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      // The turn never ends: the first task stays running.
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        // The first dispatch lands and is running on the orb.
        final (firstStatus, firstBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the first thing", "session": "ses_caller"}',
        );
        expect(firstStatus, 201);
        final first = jsonDecode(firstBody) as Map<String, Object?>;

        // A different task onto the same (busy) orb is refused up front.
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the second thing", "session": "ses_caller"}',
        );
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'orb_busy');
        // The answer names the busy orb and the running task, and states the
        // positive path (a distinct orb name, or wait).
        expect(refused['details'], contains('worker'));
        expect(refused['details'], contains(first['id'] as String));
        expect(refused['details'], contains('orb'));
        // The refusal dispatches nothing: only the first session was created
        // and only one prompt was delivered.
        expect(backend.opencode.prompts, hasLength(1));
      } finally {
        await server.stop();
      }
    });

    test('a spawn naming a new orb while another orb is busy is unaffected '
        '(issue #351)', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      orbs.listResult = [_runningOrb(id: 'a1b2c3', name: 'worker')];
      orbs.createResult = _runningOrb(id: 'b2c3d4', name: 'variant');
      // The turn never ends: the first task stays running on the busy orb.
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        // Occupy the existing orb with a running task.
        await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the first thing", "session": "ses_caller", "orb": "worker"}',
        );
        // A distinct, unused orb name creates a fresh clone and dispatches
        // onto it: the other orb's running task is irrelevant (parallelism).
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the second thing", "session": "ses_caller", "orb": "variant"}',
        );
        expect(status, 201);
        final row = jsonDecode(body) as Map<String, Object?>;
        expect(row['orb'], 'b2c3d4');
        expect(row['status'], 'running');
        expect(orbs.createName, 'variant');
      } finally {
        await server.stop();
      }
    });

    test('several orbs are a 409 orb_ambiguous listing the names', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      orbs.listResult = [
        _runningOrb(id: 'x1', name: 'alpha'),
        _runningOrb(id: 'x2', name: 'beta'),
      ];
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do it", "session": "ses_caller"}',
        );
        expect(status, 409);
        expect(jsonDecode(body), {
          'error': 'orb_ambiguous',
          'orbs': ['alpha', 'beta'],
        });
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/spawn — image (issue #853)', () {
    // The spawn's `image` parameter (spec #846): a preset NAME, applied at
    // create only. The create path resolves the descriptor up front, builds
    // the preset image lazily when missing (the two-tier ensure chain,
    // issues #849/#852), hands the resolved tag to the create, and stamps
    // the preset's resolved toolchain pins on the answer; a wake keeps the
    // orb's own image, like `branch`.
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late OrbImageBuilder builder;
    late _FakeDocker docker;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('orb-spawn-image');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      store = OrbPresetStore(dir: context.presetsDir);
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      builder = OrbImageBuilder(context: context, run: run, spawn: spawn);
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    OrbTaskService taskService() => OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: modelClient,
      presets: store,
      presetImages: builder,
    );

    test('a named preset creates the orb on its image — built lazily before '
        'the create, stamped on the answer (issue #853)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      // No orb yet: the spawn creates one on the preset's image.
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      // Both images are missing: the ensure chain builds the base tier,
      // then the generated preset context (issues #849/#852).
      docker.runResult = _imageMissing;
      docker.processes
        ..add(_FakeProcess()..exit(0))
        ..add(_FakeProcess()..exit(0));
      final server = await serverWith(tasks: taskService());
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(status, 201);
        // The lazy build ran the ensure chain: each image inspected first,
        // then built — the base tier, then the generated preset context.
        expect(docker.runArgs, [
          ['image', 'inspect', context.expectedTag()],
          ['image', 'inspect', context.expectedPresetTag('dev')],
        ]);
        expect(docker.spawnArgs, [
          [
            'build',
            '-t',
            context.expectedTag(),
            joinUnderHome(dir.path, 'base'),
          ],
          [
            'build',
            '-t',
            context.expectedPresetTag('dev'),
            joinUnderHome(context.imagesDir.path, 'dev'),
          ],
        ]);
        // The create carries the resolved preset tag.
        expect(orbs.createImage, context.expectedPresetTag('dev'));
        final row = jsonDecode(body);
        expect(row['status'], 'running');
        // The answer stamps the preset's resolved toolchain pins — the same
        // wire shape as the embedded toolchain (issue #354), derived here
        // independently of the stamp's own rule: the catalogue recipe's ARGs
        // at the catalogue's Dart pins (ADR-0017 / issue #910 — the base
        // image carries mechanism only, so the catalogue is the single
        // source: the entry's own pin and its companion pins).
        final node = OrbCatalogue.entries.firstWhere(
          (entry) => entry.name == 'node',
        );
        expect(row['toolchain'], [
          for (final arg in OrbCatalogueRecipes.recipeFor('node')!.args)
            '$arg=${arg == node.arg ? node.pin : node.companions[arg]!}',
        ]);
      } finally {
        await server.stop();
      }
    });

    test('the create stamps the flutter pick\'s pin — the recipe\'s ARG at '
        'the catalogue\'s Dart pin (issue #912)', () async {
      // flutter's recipe landed (#912, ADR-0017's first recipe ticket): the
      // store accepts the pick, the generation emits its layer under the
      // real oracle, and the create's stamp carries the recipe's single ARG
      // at the catalogue's Dart constant (issue #853's toolchainPins — the
      // same wire shape the node stamp answers).
      await store.create(name: 'dev', toolchains: ['flutter']);
      // No orb yet: the spawn creates one on the preset's image.
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      // Both images are missing: the ensure chain builds the base tier,
      // then the generated preset context (issues #849/#852).
      docker.runResult = _imageMissing;
      docker.processes
        ..add(_FakeProcess()..exit(0))
        ..add(_FakeProcess()..exit(0));
      final server = await serverWith(tasks: taskService());
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(status, 201);
        // The answer stamps the flutter pick's pin: FLUTTER_VERSION at the
        // catalogue's Dart constant (the single source — ADR-0017; the pin
        // hardcoded here as the independent expectation, the catalogue
        // endpoint test's arbiter role).
        final row = jsonDecode(body);
        expect(row['toolchain'], ['FLUTTER_VERSION=3.50.1']);
      } finally {
        await server.stop();
      }
    });

    test('the create stamps the six remaining picks\' pins — each recipe\'s '
        'ARG at the catalogue\'s Dart pin (issue #914)', () async {
      // The six remaining entries land their recipes (#914): the store
      // accepts each pick, the generation emits its layer under the real
      // oracle, and the create's stamp carries the recipe's single ARG at
      // the catalogue's Dart constant (#853's toolchainPins — the same wire
      // shape the node and flutter stamps answer). Each pick rides its own
      // descriptor, the two tiers alike: toolchains for php and rust,
      // services for the rest.
      for (final (pick, tier, stamp) in [
        ('php', 'toolchains', 'PHP_VERSION=8.5'),
        ('rust', 'toolchains', 'RUST_VERSION=1.100.1'),
        ('postgres', 'services', 'POSTGRES_VERSION=16'),
        ('redis', 'services', 'REDIS_VERSION=7.4.0'),
        ('typesense', 'services', 'TYPESENSE_VERSION=28.0'),
        ('mailhog', 'services', 'MAILHOG_VERSION=1.0.1'),
      ]) {
        await store.create(
          name: 'dev-$pick',
          toolchains: tier == 'toolchains' ? [pick] : const [],
          services: tier == 'services' ? [pick] : const [],
        );
        // No orb yet: the spawn creates one on the preset's image. Each
        // iteration's created orb carries its own id — the fake's create
        // answers the same record shape, and the busy rule (issue #351)
        // keys the running task by orb id, so a shared id would collide.
        orbs.listResult = const [];
        orbs.createResult = _runningOrb(id: 'orb-$pick');
        backend.opencode.detailOf = (id) => _detail(id);
        // Both images are missing: the ensure chain builds the base tier,
        // then the generated preset context (issues #849/#852).
        docker.runResult = _imageMissing;
        docker.processes
          ..add(_FakeProcess()..exit(0))
          ..add(_FakeProcess()..exit(0));
        final server = await serverWith(tasks: taskService());
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'session': 'ses_caller',
              'orb': 'worker-$pick',
              'image': 'dev-$pick',
            }),
          );
          expect(status, 201, reason: pick);
          // The answer stamps the pick's pin: the recipe's single ARG at the
          // catalogue's Dart constant (the single source — ADR-0017; the pin
          // hardcoded here as the independent expectation, the catalogue
          // endpoint test's arbiter role).
          final row = jsonDecode(body);
          expect(row['toolchain'], [stamp]);
        } finally {
          await server.stop();
        }
      }
    });

    test('the preset image is reused when it is present — no build, the '
        'create still carries the tag (issue #853)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      // Both inspects answer "present": nothing builds.
      docker.runResults.addAll([_presentImage, _presentImage]);
      final server = await serverWith(tasks: taskService());
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(status, 201);
        expect(docker.runArgs, [
          ['image', 'inspect', context.expectedTag()],
          ['image', 'inspect', context.expectedPresetTag('dev')],
        ]);
        expect(docker.spawnArgs, isEmpty);
        expect(orbs.createImage, context.expectedPresetTag('dev'));
      } finally {
        await server.stop();
      }
    });

    test('an unknown preset name is a 404 preset_not_found on both the wake '
        'and the create path, settling no record (issue #853)', () async {
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        // The wake path: the project's single orb runs — the unknown name
        // 404s before any wake or dispatch.
        final (wakeStatus, wakeBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'nope',
          }),
        );
        expect(wakeStatus, 404);
        expect(jsonDecode(wakeBody), {
          'error': 'preset_not_found',
          'name': 'nope',
        });
        // The create path: no orb — the same 404, no create.
        orbs.listResult = const [];
        final (createStatus, createBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'nope',
          }),
        );
        expect(createStatus, 404);
        expect(jsonDecode(createBody), {
          'error': 'preset_not_found',
          'name': 'nope',
        });
        // Nothing dispatched, nothing recorded: the unknown name is the
        // caller's typed answer, never a failed task.
        expect(orbs.createName, isNull);
        expect(orbs.wokenId, isNull);
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('a wake keeps the orb\'s own image — the named preset builds nothing '
        'and stamps nothing (issue #853)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      // The default list: one running orb — the spawn wakes-or-uses it.
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: taskService());
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(status, 201);
        // No create, no docker call: the wake never builds or relabels.
        expect(orbs.createName, isNull);
        expect(docker.runArgs, isEmpty);
        expect(docker.spawnArgs, isEmpty);
        // The answer stamps the orb's own image's toolchain — the embedded
        // pins (issue #354), not the preset's.
        final row = jsonDecode(body);
        expect(row['toolchain'], OrbEmbedded.toolchain);
      } finally {
        await server.stop();
      }
    });

    test('an image on a bridge with no preset pipeline wired is a 400 '
        'image_unavailable, settling no record (issue #853)', () async {
      // No presets/presetImages seams: the library consumer that wires
      // neither cannot serve the parameter.
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'image_unavailable');
        expect(refused['details'], isNotNull);
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/spawn — build failure refusal (issue #854)', () {
    // A failing preset build refuses the spawn with the cause named
    // (spec #846's build lifecycle): the refusal is the caller's typed
    // answer — no record settles — and the build retries at the next
    // spawn, the failure never cached as failed. Boot and health-gate
    // failures stay distinct: they strike at boot (the entrypoint, spec
    // §6.4/§6.5), a build failure strikes at spawn (the image build).
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late OrbImageBuilder builder;
    late _FakeDocker docker;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('orb-spawn-build-fail');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      store = OrbPresetStore(dir: context.presetsDir);
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      builder = OrbImageBuilder(context: context, run: run, spawn: spawn);
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    OrbTaskService taskService() => OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: modelClient,
      presets: store,
      presetImages: builder,
    );

    test('a failing preset build refuses the spawn with the cause named, '
        'settling no record (issue #854)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      orbs.listResult = const [];
      backend.opencode.detailOf = (id) => _detail(id);
      // The base is present, the preset image is missing: the preset build
      // fails (exit 1).
      docker.runResults.addAll([_presentImage, _imageMissing]);
      docker.processes.add(_FakeProcess()..exit(1));
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(status, 502);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'docker_build_failed');
        // The cause is named: the failed build's tag and exit code, the
        // streamed build log as the full reason, and the retry path.
        final details = refused['details'] as String?;
        expect(details, isNotNull);
        expect(details, contains(context.expectedPresetTag('dev')));
        expect(details, contains('exited 1'));
        expect(details, contains('next spawn retries'));
        // The refusal is the caller's typed answer — no record settles, no
        // create runs, nothing dispatches (issue #854, over #853's failed
        // record: the spawn never reached the create).
        expect(tasks.tasks, isEmpty);
        expect(orbs.createName, isNull);
        expect(backend.opencode.prompts, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('the failed build retries at the next spawn — the tag is never '
        'poisoned (issue #854)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      // Both spawns find the base present and the preset missing: the first
      // build fails (exit 1), the retry succeeds (exit 0).
      docker.runResults.addAll([
        _presentImage,
        _imageMissing,
        _presentImage,
        _imageMissing,
      ]);
      docker.processes
        ..add(_FakeProcess()..exit(1))
        ..add(_FakeProcess()..exit(0));
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        // The first spawn is refused by the failed build — no record, no
        // create (the refusal settled nothing).
        final (firstStatus, _) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(firstStatus, 502);
        expect(tasks.tasks, isEmpty);
        expect(orbs.createName, isNull);

        // The respawn retries the build: the failure is not cached — the
        // per-tag lock released when the failed build settled, and the
        // ensure chain runs again from the inspect.
        final (secondStatus, secondBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        expect(secondStatus, 201);
        // The retry ran the ensure chain again: each spawn inspected both
        // images (four inspects), and the preset built twice — the base
        // never builds (it is present).
        expect(docker.runArgs, hasLength(4));
        expect(docker.spawnArgs, hasLength(2));
        for (final args in docker.spawnArgs) {
          expect(args, [
            'build',
            '-t',
            context.expectedPresetTag('dev'),
            joinUnderHome(context.imagesDir.path, 'dev'),
          ]);
        }
        // The retried build lands the create on the resolved tag, and the
        // dispatch settles a running record.
        expect(orbs.createImage, context.expectedPresetTag('dev'));
        expect(jsonDecode(secondBody)['status'], 'running');
        expect(tasks.tasks, hasLength(1));
      } finally {
        await server.stop();
      }
    });

    test('a boot failure stays distinct from a build failure at the spawn '
        '(issue #854)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      orbs.listResult = const [];
      backend.opencode.detailOf = (id) => _detail(id);
      // The images are present — nothing builds; the create's boot fails
      // instead (the entrypoint's verdict, spec §6.4/§6.5).
      docker.runResults.addAll([_presentImage, _presentImage]);
      orbs.createError = OrbBootError(
        'a1b2c3',
        'boot failed at the services stage: postgres never became healthy',
        const ['[orb] FATAL: service postgres unhealthy'],
      );
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        // The boot's own failure — never the build family's code, and the
        // boot's reason + log tail ride the answer.
        expect(status, 502);
        final failed = jsonDecode(body) as Map<String, Object?>;
        expect(failed['error'], 'orb_boot_failed');
        expect(failed['error'], isNot('docker_build_failed'));
        expect(failed['details'], contains('postgres'));
        expect(failed['logTail'], ['[orb] FATAL: service postgres unhealthy']);
        // A boot failure is a real failure (issue #841's window rule): the
        // record settles — distinct from the build refusal, which settles
        // none (nothing was created when the build failed).
        expect(tasks.tasks, hasLength(1));
        expect(tasks.tasks.single.status, 'failed');
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/spawn — the recipe-only rule (spec #846 §5.1, '
      'issues #851/#907/#910)', () {
    // Since ADR-0017 (issue #910) the base image carries mechanism only: a
    // pick resolves through the install recipe alone. Since issue #914 every
    // catalogue entry carries a recipe, so the family's NAMED refusal at the
    // boundary — the generation refuses with the pick named, never a
    // silently dropped pick, never the generic 500 — only reaches a
    // recipe-less pick out-of-band (a descriptor file written into the tier
    // any other way; the spawn resolves it through `require`, which answers
    // the stored row as-is) or through an oracle seam, and the generation is
    // where it is refused. The refusal is the caller's typed answer: no
    // record settles (issue #841's window rule), and nothing spawns: the
    // refusal strikes at generation, before any docker build. The store's
    // create/bind validation still refuses an unsatisfiable pick (#850 —
    // the real oracle).
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late _FakeDocker docker;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('orb-spawn-recipe-only');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      store = OrbPresetStore(dir: context.presetsDir);
      docker = _FakeDocker();
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('an out-of-band pick the generation oracle refuses settles no '
        'record (issue #907, narrowed by #910; every entry now carries a '
        'recipe — #914 — so the route runs through the oracle seam)', () async {
      // Every catalogue entry carries an install recipe now (issue #914):
      // the store's real oracle accepts php, so a recipe-less pick can only
      // reach the generation through an oracle seam. A descriptor file
      // written into the preset tier out-of-band (the store's create is not
      // on that path) resolves through `require` at the spawn — no pick
      // validation there — and the generation refuses it with the pick
      // named: the builder's seam replaces the predicate, so php is
      // unsatisfiable through it.
      await File(joinUnderHome(context.presetsDir.path, 'dev')).writeAsString(
        jsonEncode({
          'name': 'dev',
          'toolchains': ['php'],
          'services': <String>[],
          'packages': <String>[],
          'sources': <String>[],
        }),
      );
      orbs.listResult = const [];
      backend.opencode.detailOf = (id) => _detail(id);
      // The base is present: the ensure chain's head reuses it, and the
      // generated context's refusal strikes before any preset build
      // spawns.
      docker.runResults.add(_presentImage);
      final (run, spawn) = docker.bind();
      final refusing = OrbImageBuilder(
        context: context,
        run: run,
        spawn: spawn,
        pickSatisfiable: (name) => name != 'php',
      );
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: store,
        presetImages: refusing,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        // The family's named refusal — never the generic 500.
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'preset_recipe_missing');
        expect(refused['error'], isNot('internal_error'));
        // The offending pick is named, with the reason.
        expect(refused['pick'], 'php');
        final details = refused['details'] as String?;
        expect(details, isNotNull);
        expect(details, contains('php'));
        expect(details, contains('recipe'));
        // The refusal is the caller's typed answer — no record settles,
        // no create runs, nothing dispatches, and no docker build
        // spawns: the generation refused before the build (never a
        // silently dropped pick, spec #846 §5.1).
        expect(tasks.tasks, isEmpty);
        expect(orbs.createName, isNull);
        expect(docker.spawnArgs, isEmpty);
        expect(backend.opencode.prompts, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('a tightening oracle seam refuses a recipe-carrying pick — the '
        'seam still reaches the generation refusal (issue #907)', () async {
      // The builder's oracle seam replaces the predicate: node (recipe-
      // carried today) is unsatisfiable through it — the generation refuses
      // with the pick named, never a silently dropped pick, never the
      // generic 500. The store keeps the real oracle: it accepts the node
      // pick at create (#850 validates against the catalogue), the
      // generation refuses it.
      await store.create(name: 'dev', toolchains: ['node']);
      final (run, spawn) = docker.bind();
      final refusing = OrbImageBuilder(
        context: context,
        run: run,
        spawn: spawn,
        pickSatisfiable: (name) => name != 'node',
      );
      orbs.listResult = const [];
      backend.opencode.detailOf = (id) => _detail(id);
      // The base is present: the ensure chain's head reuses it, and the
      // generated context's refusal strikes before any preset build
      // spawns.
      docker.runResults.add(_presentImage);
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: store,
        presetImages: refusing,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'dev',
          }),
        );
        // The family's named refusal — never the generic 500.
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'preset_recipe_missing');
        expect(refused['error'], isNot('internal_error'));
        // The offending pick is named, with the reason.
        expect(refused['pick'], 'node');
        final details = refused['details'] as String?;
        expect(details, isNotNull);
        expect(details, contains('node'));
        expect(details, contains('recipe'));
        // The refusal is the caller's typed answer — no record settles,
        // no create runs, nothing dispatches, and no docker build
        // spawns: the generation refused before the build (never a
        // silently dropped pick, spec #846 §5.1).
        expect(tasks.tasks, isEmpty);
        expect(orbs.createName, isNull);
        expect(docker.spawnArgs, isEmpty);
        expect(backend.opencode.prompts, isEmpty);
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/spawn — image default fallback (issue #856)', () {
    // A spawn that names no image falls back to the project's image default
    // (spec #846, GLOSSARY: Image default): the preset-name reference the
    // project carries (OrbImageDefaultStore, issue #855) resolves through the
    // very same machinery as the explicit `image` parameter — the descriptor
    // up front (an unknown name the family's named 404 `preset_not_found`),
    // the lazy ensure inside the create, the `ocb.image` label, the stamp —
    // and parameterizes a creation only: a wake keeps the orb's own image. A
    // project without a default is refused with the available preset list
    // (issue #880, contract A — the all-in-one fallback is retired).
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late OrbImageDefaultStore defaults;
    late OrbImageBuilder builder;
    late _FakeDocker docker;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('orb-spawn-default');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      store = OrbPresetStore(dir: context.presetsDir);
      defaults = OrbImageDefaultStore(
        file: File('${dir.path}/image-defaults.json'),
      );
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      builder = OrbImageBuilder(context: context, run: run, spawn: spawn);
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    /// The task service with the fallback's seams wired: the image-default
    /// store always; the preset tier (store + builder) unless a test drops
    /// it to pin the unwired-pipeline answer.
    OrbTaskService taskService({bool wirePipeline = true}) => OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: modelClient,
      presets: wirePipeline ? store : null,
      presetImages: wirePipeline ? builder : null,
      imageDefaults: defaults,
    );

    test('a spawn naming no image creates on the project\'s image default — '
        'built lazily before the create, stamped on the answer '
        '(issue #856)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      await defaults.set('prj_1', 'dev');
      // No orb yet: the spawn creates one on the default's image.
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      // Both images are missing: the ensure chain builds the base tier,
      // then the generated preset context (issues #849/#852).
      docker.runResult = _imageMissing;
      docker.processes
        ..add(_FakeProcess()..exit(0))
        ..add(_FakeProcess()..exit(0));
      final server = await serverWith(tasks: taskService());
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(status, 201);
        // The lazy build ran the ensure chain — the default's preset, exactly
        // as an explicit `image` would: each image inspected first, then
        // built, the base tier before the generated preset context.
        expect(docker.runArgs, [
          ['image', 'inspect', context.expectedTag()],
          ['image', 'inspect', context.expectedPresetTag('dev')],
        ]);
        expect(docker.spawnArgs, [
          [
            'build',
            '-t',
            context.expectedTag(),
            joinUnderHome(dir.path, 'base'),
          ],
          [
            'build',
            '-t',
            context.expectedPresetTag('dev'),
            joinUnderHome(context.imagesDir.path, 'dev'),
          ],
        ]);
        // The create carries the default preset's resolved tag — the same
        // `ocb.image` value an explicit parameter hands the create.
        expect(orbs.createImage, context.expectedPresetTag('dev'));
        final row = jsonDecode(body);
        expect(row['status'], 'running');
        // The answer stamps the default preset's resolved toolchain pins —
        // the same wire shape as the embedded toolchain (issue #354), derived
        // here independently of the stamp's own rule: the catalogue recipe's
        // ARGs at the catalogue's Dart pins (ADR-0017 / issue #910 — the
        // entry's own pin and its companion pins).
        final node = OrbCatalogue.entries.firstWhere(
          (entry) => entry.name == 'node',
        );
        expect(row['toolchain'], [
          for (final arg in OrbCatalogueRecipes.recipeFor('node')!.args)
            '$arg=${arg == node.arg ? node.pin : node.companions[arg]!}',
        ]);
      } finally {
        await server.stop();
      }
    });

    test(
      'a project with no default is refused with the available preset list — '
      'the all-in-one behavior is retired (issue #856, flipped by #880)',
      () async {
        // The store is wired and holds the preset, but prj_1 carries no
        // default: the spawn names no image and falls back to nothing — the
        // contract ticket's (#880) refusal, carrying the tier's list.
        await store.create(name: 'dev', toolchains: ['node']);
        orbs.listResult = const [];
        final tasks = taskService();
        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
          );
          expect(status, 400);
          final refused = jsonDecode(body) as Map<String, Object?>;
          expect(refused['error'], 'image_required');
          expect(refused['presets'], ['dev']);
          expect(refused['details'], contains('no implicit fallback image'));
          // Nothing created, nothing built, nothing recorded: the refusal is
          // the caller's typed answer (issue #841's window rule).
          expect(orbs.createName, isNull);
          expect(orbs.createImage, isNull);
          expect(docker.runArgs, isEmpty);
          expect(docker.spawnArgs, isEmpty);
          expect(tasks.tasks, isEmpty);
        } finally {
          await server.stop();
        }
      },
    );

    test('an explicit image parameter wins over the project default '
        '(issue #856)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      await store.create(name: 'full', toolchains: ['node']);
      await defaults.set('prj_1', 'dev');
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      docker.runResult = _imageMissing;
      docker.processes
        ..add(_FakeProcess()..exit(0))
        ..add(_FakeProcess()..exit(0));
      final server = await serverWith(tasks: taskService());
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({
            'task': 'do the thing',
            'session': 'ses_caller',
            'image': 'full',
          }),
        );
        expect(status, 201);
        // Only the named preset's chain ran — the default's preset was never
        // ensured or created on.
        expect(docker.runArgs, [
          ['image', 'inspect', context.expectedTag()],
          ['image', 'inspect', context.expectedPresetTag('full')],
        ]);
        expect(orbs.createImage, context.expectedPresetTag('full'));
      } finally {
        await server.stop();
      }
    });

    test('a default naming an unknown preset is a 404 preset_not_found on '
        'both the wake and the create path, settling no record '
        '(issue #856)', () async {
      // The default points at a preset the tier does not carry (deleted, or
      // never stored): the reference fails with the family's named 404, like
      // an explicit unknown name.
      await defaults.set('prj_1', 'ghost');
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        // The wake path: the project's single orb runs — the dangling default
        // 404s before any wake or dispatch.
        final (wakeStatus, wakeBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(wakeStatus, 404);
        expect(jsonDecode(wakeBody), {
          'error': 'preset_not_found',
          'name': 'ghost',
        });
        // The create path: no orb — the same 404, no create.
        orbs.listResult = const [];
        final (createStatus, createBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(createStatus, 404);
        expect(jsonDecode(createBody), {
          'error': 'preset_not_found',
          'name': 'ghost',
        });
        // Nothing dispatched, nothing recorded: the dangling reference is the
        // caller's typed answer, never a failed task.
        expect(orbs.createName, isNull);
        expect(orbs.wokenId, isNull);
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('a wake keeps the orb\'s own image with the default set — no build, '
        'the embedded stamp (issue #856)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      await defaults.set('prj_1', 'dev');
      // The default list: one running orb — the spawn wakes-or-uses it.
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: taskService());
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(status, 201);
        // No create, no docker call: the default parameterizes a creation
        // only — a wake never builds or relabels.
        expect(orbs.createName, isNull);
        expect(docker.runArgs, isEmpty);
        expect(docker.spawnArgs, isEmpty);
        // The answer stamps the orb's own image's toolchain — the embedded
        // pins (issue #354), not the default's.
        final row = jsonDecode(body);
        expect(row['toolchain'], OrbEmbedded.toolchain);
      } finally {
        await server.stop();
      }
    });

    test('a default set for another project does not apply — prj_1 is refused '
        'with the preset list (issue #856, flipped by #880)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      await defaults.set('prj_other', 'dev');
      // The caller resolves to prj_1 — the default follows the checkout it
      // was set for (spec §1.4: two checkouts, two projects), so prj_1
      // carries no default and the spawn is refused with the tier's list
      // (issue #880): prj_other's default did not apply.
      orbs.listResult = const [];
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'image_required');
        expect(refused['presets'], ['dev']);
        expect(orbs.createName, isNull);
        expect(docker.runArgs, isEmpty);
        expect(docker.spawnArgs, isEmpty);
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('a default on a bridge with no preset pipeline wired is a 400 '
        'image_unavailable, settling no record (issue #856)', () async {
      await store.create(name: 'dev', toolchains: ['node']);
      await defaults.set('prj_1', 'dev');
      // No presets/presetImages seams: the project carries a default the
      // bridge cannot serve — the named refusal, like an explicit parameter.
      final tasks = taskService(wirePipeline: false);
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'image_unavailable');
        expect(refused['details'], isNotNull);
        expect(orbs.createName, isNull);
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/spawn — image_required refusal (issue #880)', () {
    // Contract A (spec #846): a spawn that names no image and whose project
    // carries no image default is refused with the available preset list —
    // the expand phase's all-in-one fallback is retired. The refusal is the
    // caller's typed answer (issue #841's window rule): it settles no record
    // and runs before any wake, create or dispatch. A spawn WITH an image,
    // or for a project WITH a default, proceeds exactly as before.
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late OrbImageDefaultStore defaults;
    late OrbImageBuilder builder;
    late _FakeDocker docker;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('orb-spawn-refusal');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      store = OrbPresetStore(dir: context.presetsDir);
      // The defaults store is wired but holds nothing: prj_1 carries no
      // default — the refusal's shape.
      defaults = OrbImageDefaultStore(
        file: File('${dir.path}/image-defaults.json'),
      );
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      builder = OrbImageBuilder(context: context, run: run, spawn: spawn);
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    OrbTaskService taskService() => OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: modelClient,
      presets: store,
      presetImages: builder,
      imageDefaults: defaults,
    );

    test('a spawn naming no image on a project without a default is refused '
        'with the available preset list, on both the wake and the create '
        'path (issue #880)', () async {
      // The tier carries two presets, created out of name order: the refusal
      // carries them sorted by name (the store's list order).
      await store.create(name: 'zebra', toolchains: ['node']);
      await store.create(name: 'alpha', toolchains: ['node']);
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        // The wake path: the project's single orb runs — the refusal lands
        // before any wake or dispatch.
        final (wakeStatus, wakeBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(wakeStatus, 400);
        final refused = jsonDecode(wakeBody) as Map<String, Object?>;
        expect(refused['error'], 'image_required');
        expect(refused['presets'], ['alpha', 'zebra']);
        expect(refused['details'], contains('no implicit fallback image'));
        // The create path: no orb — the same refusal, no create.
        orbs.listResult = const [];
        final (createStatus, createBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(createStatus, 400);
        final created = jsonDecode(createBody) as Map<String, Object?>;
        expect(created['error'], 'image_required');
        expect(created['presets'], ['alpha', 'zebra']);
        // Nothing dispatched, nothing recorded, nothing built: the refusal
        // is the caller's typed answer, never a failed task.
        expect(orbs.createName, isNull);
        expect(orbs.wokenId, isNull);
        expect(docker.runArgs, isEmpty);
        expect(docker.spawnArgs, isEmpty);
        expect(backend.opencode.prompts, isEmpty);
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('the refusal on an empty preset tier names the create path '
        '(issue #880)', () async {
      // No preset stored: the refusal carries the empty list and points at
      // creating one first.
      final tasks = taskService();
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'image_required');
        expect(refused['presets'], isEmpty);
        expect(refused['details'], contains('create a preset first'));
        expect(refused['details'], contains('no implicit fallback image'));
        expect(tasks.tasks, isEmpty);
      } finally {
        await server.stop();
      }
    });

    test(
      'a spawn naming no image on a bridge with no preset pipeline wired '
      'is a 400 image_unavailable, not image_required (issue #880)',
      () async {
        // No presets/presetImages seams: the refusal needs the preset tier to
        // name the list, so the unwired bridge answers the pipeline family's
        // named refusal instead.
        final tasks = OrbTaskService(
          orbs: orbs,
          sessions: backend,
          file: tasksFile,
          modelService: modelClient,
        );
        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
          );
          expect(status, 400);
          final refused = jsonDecode(body) as Map<String, Object?>;
          expect(refused['error'], 'image_unavailable');
          expect(refused['error'], isNot('image_required'));
          expect(refused['details'], isNotNull);
          expect(tasks.tasks, isEmpty);
        } finally {
          await server.stop();
        }
      },
    );

    test(
      'a retry of a dispatched task answers before the refusal — the '
      'dispatch identity wins over the image resolution (issue #880)',
      () async {
        await store.create(name: 'dev', toolchains: ['node']);
        final tasks = taskService();
        backend.opencode.detailOf = (id) => _detail(id); // Never settles.
        final server = await serverWith(tasks: tasks);
        try {
          // The first dispatch names the image and lands running on the
          // project's orb (the wake path builds nothing).
          final (firstStatus, firstBody) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({
              'task': 'do the thing',
              'session': 'ses_caller',
              'image': 'dev',
            }),
          );
          expect(firstStatus, 201);
          final first = jsonDecode(firstBody) as Map<String, Object?>;

          // The same task re-sent WITHOUT the image: the dispatch-identity
          // dedup (orb id + text hash + caller — image is not part of the
          // identity) answers the running task before the image resolution
          // would refuse it.
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
          );
          expect(status, 201);
          expect(jsonDecode(body)['id'], first['id']);
          expect(tasks.tasks, hasLength(1));
        } finally {
          await server.stop();
        }
      },
    );
  });

  group('POST /api/orb/tasks (issue #143)', () {
    // Issue #880 (contract A): the image pipeline is wired here so the
    // spawns below proceed exactly as they did before the refusal flip (the
    // flip's own tests are the #880 group).
    setUp(() async {
      pipeline = await _ImagePipeline.create();
    });

    tearDown(() async {
      await pipeline.dispose();
    });

    test('without a task service answers 503', () async {
      final server = await serverWith(tasks: null);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/tasks',
          '{"directory": "/home/dev/shop"}',
        );
        expect(status, 503);
        expect(jsonDecode(body), {'error': 'opencode_unavailable'});
      } finally {
        await server.stop();
      }
    });

    test('answers the project tasks newest first', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        final (_, spawnBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the thing", "session": "ses_caller"}',
        );
        final id = jsonDecode(spawnBody)['id'] as String;
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/tasks',
          '{"project": "prj_1"}',
        );
        expect(status, 200);
        final row = jsonDecode(body);
        expect(row['project'], 'prj_1');
        expect(row['tasks'], hasLength(1));
        expect(row['tasks'][0]['id'], id);
        expect(row['tasks'][0]['status'], 'running');
      } finally {
        await server.stop();
      }
    });

    test(
      'two different dispatches are two tasks, each owned (issue #147)',
      () async {
        final tasks = OrbTaskService(
          orbs: orbs,
          sessions: backend,
          file: tasksFile,
          modelService: modelClient,
          presets: pipeline.store,
          presetImages: pipeline.builder,
          imageDefaults: pipeline.defaults,
        );
        // Issue #351: one orb runs one task, so the distinct live dispatches
        // land on distinct orbs (the attribution under test is unchanged).
        orbs.listResult = [
          _runningOrb(id: 'a1b2c3', name: 'worker'),
          _runningOrb(id: 'b2c3d4', name: 'beta'),
          _runningOrb(id: 'c3d4e5', name: 'gamma'),
        ];
        backend.opencode.detailOf = (id) => _detail(id);
        final server = await serverWith(tasks: tasks);
        try {
          backend.otherCaller = Session(
            id: 'ses_b',
            title: 'caller B',
            project: const SessionProject(id: 'prj_1', name: 'shop'),
            created: 101,
            location: '/home/dev/shop',
            active: false,
          );

          Future<String> dispatch(
            String task,
            String session,
            String orb,
          ) async {
            final (status, body) = await _postRaw(
              server.baseUri,
              '/api/orb/spawn',
              jsonEncode({'task': task, 'session': session, 'orb': orb}),
            );
            expect(status, 201);
            return body;
          }

          // Caller A's running task, then caller B's follow-up whose text
          // contains A's, then B's own task: each dispatch with a different
          // raw text (or a different caller) is a task of its own — none is
          // collapsed into A's running task (issue #147).
          final firstBody = await dispatch(
            'Fix the login form',
            'ses_caller',
            'worker',
          );
          final secondBody = await dispatch(
            'Fix the login form and the signup form',
            'ses_b',
            'beta',
          );
          final thirdBody = await dispatch(
            'Fix the login form',
            'ses_b',
            'gamma',
          );
          final rows = {
            for (final body in [firstBody, secondBody, thirdBody])
              jsonDecode(body)['id'] as String: jsonDecode(body),
          };

          expect(rows, hasLength(3));
          expect(jsonDecode(firstBody)['caller'], 'ses_caller');
          expect(jsonDecode(secondBody)['caller'], 'ses_b');
          expect(jsonDecode(thirdBody)['caller'], 'ses_b');
          expect(
            jsonDecode(secondBody)['task'],
            'Fix the login form and the signup form',
          );

          // The recent-tasks read answers all of them, so a retry can find its
          // own id rather than the earlier task's.
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/tasks',
            '{"project": "prj_1"}',
          );
          expect(status, 200);
          final recent = jsonDecode(body)['tasks'] as List<dynamic>;
          expect(recent, hasLength(3));
          expect(
            {for (final row in recent) row['caller']},
            {'ses_caller', 'ses_b'},
          );

          // A caller-scoped read (issue #147) answers only B's own tasks: A's
          // running task is never offered as B's retry target.
          final (scopedStatus, scopedBody) = await _postRaw(
            server.baseUri,
            '/api/orb/tasks',
            '{"project": "prj_1", "session": "ses_b"}',
          );
          expect(scopedStatus, 200);
          final scoped = jsonDecode(scopedBody)['tasks'] as List<dynamic>;
          expect(scoped, hasLength(2));
          expect({for (final row in scoped) row['caller']}, {'ses_b'});
        } finally {
          await server.stop();
        }
      },
    );

    test('an unknown directory answers no tasks', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/tasks',
          '{"directory": "/nowhere"}',
        );
        expect(status, 200);
        expect(jsonDecode(body), {'project': null, 'tasks': []});
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/fleet (issue #496)', () {
    // Issue #880 (contract A): the image pipeline is wired here so the
    // spawns below proceed exactly as they did before the refusal flip (the
    // flip's own tests are the #880 group).
    setUp(() async {
      pipeline = await _ImagePipeline.create();
    });

    tearDown(() async {
      await pipeline.dispose();
    });

    test('without a task service answers 503', () async {
      final server = await serverWith(tasks: null);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/fleet',
          '{"directory": "/home/dev/shop"}',
        );
        expect(status, 503);
        expect(jsonDecode(body), {'error': 'opencode_unavailable'});
      } finally {
        await server.stop();
      }
    });

    test('lists the in-flight task with its running state', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        final (_, spawnBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the thing", "session": "ses_caller"}',
        );
        final id = jsonDecode(spawnBody)['id'] as String;
        orbs.containerStateResult = 'running';

        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/fleet',
          '{"project": "prj_1"}',
        );
        expect(status, 200);
        final row = jsonDecode(body);
        expect(row['project'], 'prj_1');
        expect(row['tasks'], hasLength(1));
        expect(row['tasks'][0]['id'], id);
        expect(row['tasks'][0]['status'], 'running');
        expect(row['tasks'][0]['state'], 'running');
      } finally {
        await server.stop();
      }
    });

    test('surfaces a crashed orb as died with state dead (the death settles '
        'on the read)', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        final (_, spawnBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do the thing", "session": "ses_caller"}',
        );
        final id = jsonDecode(spawnBody)['id'] as String;
        // The container crashes (exited) before the task settles: its session
        // read now 404s (the crashed orb is no longer routable).
        backend.opencode.detailOf = (id) =>
            throw const OpencodeServiceError(404, 'no such session');
        orbs.containerStateResult = 'exited';

        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/fleet',
          '{"project": "prj_1"}',
        );
        expect(status, 200);
        final row = jsonDecode(body);
        expect(row['tasks'], hasLength(1));
        expect(row['tasks'][0]['id'], id);
        // The death is settled and surfaced in the same read.
        expect(row['tasks'][0]['status'], 'died');
        expect(row['tasks'][0]['state'], 'dead');
        expect(row['tasks'][0]['lastKnown'], 'exited');
      } finally {
        await server.stop();
      }
    });

    test('an unknown directory answers no tasks', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/fleet',
          '{"directory": "/nowhere"}',
        );
        expect(status, 200);
        expect(jsonDecode(body), {'project': null, 'tasks': []});
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/stop|delete|export (issue #100)', () {
    // Issue #880 (contract A): the image pipeline is wired here so the
    // spawns below proceed exactly as they did before the refusal flip (the
    // flip's own tests are the #880 group).
    setUp(() async {
      pipeline = await _ImagePipeline.create();
    });

    tearDown(() async {
      await pipeline.dispose();
    });

    OrbTaskService tasksService() => OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      modelService: modelClient,
      presets: pipeline.store,
      presetImages: pipeline.builder,
      imageDefaults: pipeline.defaults,
    );

    test('an unknown orb reference is a 404', () async {
      final server = await serverWith(tasks: tasksService());
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/stop',
          '{"orb": "nope", "session": "ses_caller"}',
        );
        expect(status, 404);
      } finally {
        await server.stop();
      }
    });

    test('the human (no session) stops an orb by name', () async {
      final server = await serverWith(tasks: tasksService());
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/stop',
          '{"orb": "worker"}',
        );
        expect(status, 204);
        expect(orbs.stoppedId, 'a1b2c3');
      } finally {
        await server.stop();
      }
    });

    test('an agent stops an orb it created (its tree)', () async {
      final tasks = tasksService();
      // The caller creates the orb first (the spawn attaches the tree edge).
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do it", "session": "ses_caller"}',
        );
        orbs.listResult = [_runningOrb()];
        orbs.stoppedId = null;
        final (status, _) = await _postRaw(
          server.baseUri,
          '/api/orb/stop',
          '{"orb": "worker", "session": "ses_caller"}',
        );
        expect(status, 204);
        expect(orbs.stoppedId, 'a1b2c3');
      } finally {
        await server.stop();
      }
    });

    test(
      'an agent stops nothing it did not create (403 permission_denied)',
      () async {
        // The orb exists from the start (human-created): no creating record.
        final server = await serverWith(tasks: tasksService());
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/stop',
            '{"orb": "worker", "session": "ses_caller"}',
          );
          expect(status, 403);
          expect(jsonDecode(body)['error'], 'permission_denied');
          expect(orbs.stoppedId, isNull);
        } finally {
          await server.stop();
        }
      },
    );

    test(
      'the agent delete passes force through to the guarded deletion',
      () async {
        final tasks = tasksService();
        orbs.listResult = const [];
        orbs.createResult = _runningOrb();
        backend.opencode.detailOf = (id) => _detail(id);
        final server = await serverWith(tasks: tasks);
        try {
          await _postRaw(
            server.baseUri,
            '/api/orb/spawn',
            '{"task": "do it", "session": "ses_caller"}',
          );
          orbs.listResult = [_runningOrb()];
          final (status, _) = await _postRaw(
            server.baseUri,
            '/api/orb/delete',
            '{"orb": "worker", "force": true, "session": "ses_caller"}',
          );
          expect(status, 204);
          expect(orbs.deletedId, 'a1b2c3');
          expect(orbs.deleteForce, isTrue);
        } finally {
          await server.stop();
        }
      },
    );

    test('the agent export answers the archive path', () async {
      final tasks = tasksService();
      orbs.listResult = const [];
      orbs.createResult = _runningOrb();
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          '{"task": "do it", "session": "ses_caller"}',
        );
        orbs.listResult = [_runningOrb()];
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/export',
          '{"orb": "worker", "session": "ses_caller"}',
        );
        expect(status, 200);
        expect(jsonDecode(body)['path'], orbs.exportResult);
        expect(orbs.exportedId, 'a1b2c3');
      } finally {
        await server.stop();
      }
    });
  });

  group('POST /api/orb/model-availability (ticket #495)', () {
    test('without a task service answers 503 opencode_unavailable', () async {
      final server = await serverWith(tasks: null);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/model-availability',
          '{"orb": "worker", "model": {"id": "glm-4.7", "providerID": "zhipu"}}',
        );
        expect(status, 503);
        expect(jsonDecode(body), {'error': 'opencode_unavailable'});
      } finally {
        await server.stop();
      }
    });

    test(
      'a running orb serving the model answers 200 available:true',
      () async {
        final tasks = OrbTaskService(
          orbs: orbs,
          sessions: backend,
          file: tasksFile,
          modelService: modelClient,
        );
        // The orb passes the live-upstream gate: running + url + a password.
        orbs.listResult = [_runningOrb()];
        orbs.passwordResult = 'orb-secret';
        // The probe reads the orb's own registry through the per-orb client.
        backend.opencode.listModelsResult = [
          const ModelOption(
            id: 'glm-4.7',
            providerId: 'zhipu',
            name: 'GLM 4.7',
            variants: ['high'],
          ),
        ];
        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/model-availability',
            jsonEncode({
              'orb': 'worker',
              'model': {'id': 'glm-4.7', 'providerID': 'zhipu'},
              'session': 'ses_caller',
              'directory': '/home/dev/shop',
            }),
          );
          expect(status, 200);
          expect(jsonDecode(body), {'available': true});
        } finally {
          await server.stop();
        }
      },
    );

    test('a running orb that does not serve the model answers 200 '
        'available:false with cause and recovery', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      orbs.listResult = [_runningOrb()];
      orbs.passwordResult = 'orb-secret';
      backend.opencode.listModelsResult = [
        const ModelOption(
          id: 'qwen-3.8',
          providerId: 'amd',
          name: 'Qwen 3.8',
          variants: [],
        ),
      ];
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/model-availability',
          jsonEncode({
            'orb': 'worker',
            'model': {'id': 'glm-4.7', 'providerID': 'zhipu'},
            'session': 'ses_caller',
            'directory': '/home/dev/shop',
          }),
        );
        expect(status, 200);
        final row = jsonDecode(body);
        expect(row['available'], isFalse);
        expect(row['cause'], contains("provider 'zhipu'"));
        expect(row['cause'], contains("'glm-4.7'"));
        expect(row['recovery'], contains('GET /api/model'));
      } finally {
        await server.stop();
      }
    });

    test(
      'a stopped orb answers 200 available:false (no live service)',
      () async {
        final tasks = OrbTaskService(
          orbs: orbs,
          sessions: backend,
          file: tasksFile,
          modelService: modelClient,
        );
        // Stopped: the live-upstream gate yields no descriptor for it.
        orbs.listResult = [
          OrbRecord(
            id: 'a1b2c3',
            name: 'worker',
            project: 'prj_1',
            branch: 'orb/a1b2c3',
            state: 'stopped',
            created: '2026-01-01T00:00:00.000Z',
          ),
        ];
        final server = await serverWith(tasks: tasks);
        try {
          final (status, body) = await _postRaw(
            server.baseUri,
            '/api/orb/model-availability',
            jsonEncode({
              'orb': 'worker',
              'model': {'id': 'glm-4.7', 'providerID': 'zhipu'},
              'session': 'ses_caller',
              'directory': '/home/dev/shop',
            }),
          );
          expect(status, 200);
          final row = jsonDecode(body);
          expect(row['available'], isFalse);
          expect(row['cause'], contains('no live service'));
          expect(row['recovery'], contains('wake the orb'));
        } finally {
          await server.stop();
        }
      },
    );

    test('an unknown orb reference answers 404 not_found', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      orbs.listResult = [_runningOrb()];
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/model-availability',
          jsonEncode({
            'orb': 'nope',
            'model': {'id': 'glm-4.7', 'providerID': 'zhipu'},
            'session': 'ses_caller',
            'directory': '/home/dev/shop',
          }),
        );
        expect(status, 404);
        expect(jsonDecode(body), {'error': 'not_found'});
      } finally {
        await server.stop();
      }
    });

    test('a body with no model answers 400 invalid_body', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/model-availability',
          '{"orb": "worker"}',
        );
        expect(status, 400);
        expect(jsonDecode(body), {'error': 'invalid_body'});
      } finally {
        await server.stop();
      }
    });

    test('a body with no orb answers 400 invalid_body', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      final server = await serverWith(tasks: tasks);
      try {
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/model-availability',
          '{"model": {"id": "glm-4.7", "providerID": "zhipu"}}',
        );
        expect(status, 400);
        expect(jsonDecode(body), {'error': 'invalid_body'});
      } finally {
        await server.stop();
      }
    });
  });

  // Issue #672 (the extension's symmetrical direction): the orb → host
  // notify endpoint (`POST /api/orb/notify`), behind the global `orb_notify`
  // tool. The route rides the orb's task identity: the task service resolves
  // the calling session (the one that dispatched the task via orb_spawn) from
  // the running task whose session is the notifying orb's, and injects the
  // message into it — the handleQuestionAsked mechanism.
  group('POST /api/orb/notify (issue #672)', () {
    // Issue #880 (contract A): the image pipeline is wired here so the
    // spawns below proceed exactly as they did before the refusal flip (the
    // flip's own tests are the #880 group).
    setUp(() async {
      pipeline = await _ImagePipeline.create();
    });

    tearDown(() async {
      await pipeline.dispose();
    });

    Future<(int, String)> notify(OrbTaskService? tasks, String body) async {
      final server = await serverWith(tasks: tasks);
      try {
        return await _postRaw(server.baseUri, '/api/orb/notify', body);
      } finally {
        await server.stop();
      }
    }

    test('a notify from a running task injects the message into the calling '
        'session (204), and the orb keeps running', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      final server = await serverWith(tasks: tasks);
      try {
        // The dispatch: the task lands on the orb's session, the caller is
        // ses_caller.
        final (_, spawnBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        final taskSession = jsonDecode(spawnBody)['session'] as String;
        backend.opencode.prompts.clear();

        // The orb's agent notifies mid-task: the message is injected into
        // the CALLING session (the one that dispatched the task).
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/notify',
          jsonEncode({
            'message': 'the commit is done but the push failed',
            'session': taskSession,
          }),
        );
        expect(status, 204);
        expect(body, '');
        expect(backend.opencode.prompts, [
          (
            'ses_caller',
            'Orb worker reports: the commit is done but the push failed',
          ),
        ]);
        // The task keeps running (the notify does not end the run) — read
        // through the service (issue #887: no wait endpoint remains).
        expect(
          tasks.task(jsonDecode(spawnBody)['id'] as String)!.status,
          'running',
        );
      } finally {
        await server.stop();
      }
    });

    test('a session with no running task is a 404 not_found (a manual '
        'session owes no notification)', () async {
      final (status, body) = await notify(
        OrbTaskService(
          orbs: orbs,
          sessions: backend,
          file: tasksFile,
          modelService: modelClient,
        ),
        jsonEncode({'message': 'flagging', 'session': 'ses_manual'}),
      );
      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
      expect(backend.opencode.prompts, isEmpty);
    });

    test('a malformed body is a 400 invalid_body', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
      );
      // Missing message.
      var (status, _) = await notify(
        tasks,
        jsonEncode({'session': 'ses_task'}),
      );
      expect(status, 400);
      // Missing session (the notifying orb's own id — the task identity).
      (status, _) = await notify(tasks, jsonEncode({'message': 'flagging'}));
      expect(status, 400);
      // A blank message.
      (status, _) = await notify(
        tasks,
        jsonEncode({'message': '   ', 'session': 'ses_task'}),
      );
      expect(status, 400);
      expect(backend.opencode.prompts, isEmpty);
    });

    test('a dead caller session is a 502 opencode_unreachable (the '
        'notification is dropped best-effort)', () async {
      final tasks = OrbTaskService(
        orbs: orbs,
        sessions: backend,
        file: tasksFile,
        modelService: modelClient,
        presets: pipeline.store,
        presetImages: pipeline.builder,
        imageDefaults: pipeline.defaults,
      );
      backend.opencode.detailOf = (id) => _detail(id);
      // The caller is dead: every prompt to it fails.
      backend.opencode.failingPrompts.add('ses_caller');
      final server = await serverWith(tasks: tasks);
      try {
        final (_, spawnBody) = await _postRaw(
          server.baseUri,
          '/api/orb/spawn',
          jsonEncode({'task': 'do the thing', 'session': 'ses_caller'}),
        );
        final taskSession = jsonDecode(spawnBody)['session'] as String;

        // The notify cannot be injected (the caller is gone): the answer is
        // the service-failure shape — the orb's run continues regardless.
        final (status, body) = await _postRaw(
          server.baseUri,
          '/api/orb/notify',
          jsonEncode({'message': 'flagging', 'session': taskSession}),
        );
        expect(status, 502);
        expect(jsonDecode(body), {'error': 'opencode_unreachable'});
      } finally {
        await server.stop();
      }
    });

    test('without a task service answers 503 opencode_unavailable', () async {
      final (status, body) = await notify(
        null,
        jsonEncode({'message': 'flagging', 'session': 'ses_task'}),
      );
      expect(status, 503);
      expect(jsonDecode(body), {'error': 'opencode_unavailable'});
    });
  });
}

/// An in-memory [SessionOrderStore] for the scripted [SessionsRepository]
/// (issue #271: the store is required at construction). It keeps the
/// positions in memory, never the app-owned file, so a test's store does not
/// leak onto the host.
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
