// The spawn surface's task service (issue #99, spec §8.2/§8.3): the
// wake-or-create on the project's orb, the dispatch, the completion with the
// structured result, the persisted tasks file, and the completion injection
// into the calling session.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/afk/afk_spawn_gate.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/notify/fcm_sender.dart';
import 'package:opencodebridge/bridge/notify/notify_service.dart';
import 'package:opencodebridge/bridge/notify/notify_service_contract.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_embedded.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_question_route.dart';
import 'package:opencodebridge/bridge/orb/orb_task.dart';
import 'package:opencodebridge/bridge/orb/orb_task_service.dart';
import 'package:opencodebridge/bridge/orb/orb_upstreams.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/notify/notify_kind.dart';

import '../../support/orb_task_contract_fake.dart';
import 'orb_upstream_contract.dart';

const _project = OpencodeProject(
  id: 'prj_1',
  name: 'shop',
  canonical: '/home/dev/shop',
);

/// The remote tip the fake orb service's `remoteBranchTip` answers (issue
/// #352): a verified push, so a `succeeded` turn settles `succeeded`. A test
/// that wants the unverified case points the fake at `null` instead.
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
  String project = 'prj_1',
  OrbPr? pr,
}) => OrbRecord(
  id: id,
  name: name,
  project: project,
  branch: 'orb/$id',
  state: 'running',
  created: '2026-01-01T00:00:00.000Z',
  url: 'http://127.0.0.1:9999',
  pr: pr,
);

OrbRecord _stoppedOrb({String id = 'a1b2c3', String name = 'worker'}) =>
    OrbRecord(
      id: id,
      name: name,
      project: 'prj_1',
      branch: 'orb/$id',
      state: 'stopped',
      created: '2026-01-01T00:00:00.000Z',
    );

Session _taskSession({String id = 'ses_task'}) => Session(
  id: id,
  title: 'task',
  project: const SessionProject(id: 'prj_orb', name: 'orb'),
  created: 200,
  location: '/workspace',
  active: true,
  orb: 'a1b2c3',
);

SessionDetail _detail(String id, {String? outcome, bool active = false}) =>
    SessionDetail(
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
      active: active,
    );

/// The scripted [OpencodeService] the [SessionsRepository] fake delegates the
/// per-session operations to (the same seam style as the endpoint tests).
class _FakeOpencode extends OpencodeService {
  ModelRef? currentModelResult;
  ModelRef? setModelCall;
  SessionDetail Function(String id) detailOf = (id) =>
      throw StateError('getDetail not scripted');
  List<SessionMessage> messagesResult = const [];

  /// Session ids whose `prompt` fails (a dead calling session).
  final Set<String> failingPrompts = {};

  /// The `prompt` that **landed** (was delivered): (session id, text). A
  /// failing prompt (a dead session) is recorded in [prompts] but not here —
  /// the completion-injection retry counts only the landed ones (issue #212).
  final List<(String, String)> landed = [];

  /// The service's active list (issue #169's idle settle reads it through
  /// the backend's detailWithActive).
  Set<String> activeIds = {};

  /// The scriptable pending-permissions answer (issue #169: a parked
  /// permission holds the idle settle).
  List<PermissionRequest> pendingPermissionsResult = const [];

  /// Script `getDetail` to throw (issue #169's missing/transient paths).
  Object? detailError;

  /// A **one-shot** `getDetail` error (issue #833): thrown once, then
  /// cleared — the transient failure the watcher must survive and retry
  /// past (the reset is what makes "the loop kept polling" observable).
  Object? detailErrorOnce;

  /// Every `getDetail` read the fake served (issue #833: the watcher's
  /// resume poll reads it through the backend's detailWithActive — the
  /// count is how a test observes the loop still running past a failure).
  int detailCalls = 0;

  /// Every `prompt` the fake received: (session id, text).
  final List<(String, String)> prompts = [];

  /// The `setModel` failure the fake throws (the spawn-settle probe path,
  /// ticket #495): the orb's service rejects the model's `POST .../model`.
  Object? setModelError;

  /// The per-orb model registry the probe reads through the composite's
  /// [OpencodeService.listModels] (ticket #495): the running-orb scenario's
  /// registry the spawn-settle test scripts.
  List<ModelOption> listModelsResult = const [];

  /// Script `listModels` to throw (ticket #495's unreadable-registry path).
  Object? listModelsError;

  @override
  Future<List<OpencodeProject>> projects() async {
    projectsCalls++;
    return [_project];
  }

  /// Every `projects()` read the service received (spec #617 F5, issue
  /// #623: the resolver module is the project-list rule's one home — a test
  /// counts the reads to prove a consumer goes through it).
  int projectsCalls = 0;

  @override
  Future<Set<String>> activeSessionIds() async => activeIds;

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {
    prompts.add((id, text));
    if (failingPrompts.contains(id)) {
      throw const OpencodeServiceError(404, 'no such session');
    }
    landed.add((id, text));
  }

  @override
  Future<SessionDetail> getDetail(String id) async {
    detailCalls++;
    final once = detailErrorOnce;
    if (once != null) {
      detailErrorOnce = null; // The transient lands once, then clears.
      throw once;
    }
    final error = detailError;
    if (error != null) throw error;
    return detailOf(id);
  }

  @override
  Future<List<SessionMessage>> getMessages(String id) async => messagesResult;

  @override
  Future<List<PermissionRequest>> pendingPermissions(String id) async =>
      pendingPermissionsResult;

  @override
  Future<ModelRef?> currentModel(String id) async => currentModelResult;

  @override
  Future<void> setModel(String id, ModelRef model) async {
    final error = setModelError;
    if (error != null) throw error;
    setModelCall = model;
  }

  /// The per-orb model registry the probe reads (ticket #495): the running
  /// orb's `GET /api/model` in the scenarios that script it. [listModelsError]
  /// throws instead (the unreadable-registry path).
  @override
  Future<List<ModelOption>> listModels() async {
    final error = listModelsError;
    if (error != null) throw error;
    return listModelsResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The scripted [SessionsRepository]: the home-list rows and everything the fake
/// opencode service scripts.
class _FakeBackend extends SessionsRepository {
  _FakeBackend(this.opencode)
    : super(service: opencode, orderStore: _InMemoryOrderStore());

  final _FakeOpencode opencode;
  List<Session> rows = [_callerRow];

  @override
  Future<List<Session>> list() async => rows;
}

/// A second caller in the same project (issue #147's attribution rows).
final _callerBRow = Session(
  id: 'ses_b',
  title: 'caller B',
  project: const SessionProject(id: 'prj_1', name: 'shop'),
  created: 101,
  location: '/home/dev/shop',
  active: false,
);

/// The scripted orb seam: the shared [OrbTaskContractFake] (spec #617 F1,
/// issue #619) — this file's fake fed only `OrbTaskService`, so the
/// contract's nine members are the whole surface it needs.
typedef _FakeOrbs = OrbTaskContractFake;

/// The scripted [FcmSender]: records every push (the issue #212 fallback's
/// out-of-band deliveries) instead of sending one.
class _FakePushSender extends FcmSender {
  final List<_Push> sent = [];

  @override
  Future<void> send({
    required String token,
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  }) async {
    sent.add(_Push(token, title, body, link));
  }

  @override
  Future<void> close() async {}
}

class _Push {
  const _Push(this.token, this.title, this.body, this.link);

  final String token;
  final String title;
  final String body;
  final String link;
}

/// A notify seam that refuses every send (the dead-token / dead-service
/// delivery failure): the question-asked push fallback (issue #587) is
/// best-effort, so a refusal must not break the notification path.
class _RefusingNotify implements NotifyServiceContract {
  @override
  Future<int> send(
    NotifyKind kind, {
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  }) async {
    throw StateError('the sender refuses every delivery');
  }

  @override
  Future<void> close() async {}
}

/// The settle path's push-fallback holder (issue #260's closure seam): the
/// task service holds no mutable notify field, so its fallback closure reads
/// this box's live [NotifyServiceContract] at push time (ticket #460's seam
/// switch: the closure is typed on the notify domain's contract, not the
/// [NotifyService] implementation — the concrete it holds implements it).
/// `null` (the default) = push not configured (the in-app retry stands
/// alone); set by [wirePush].
class _NotifyHolder {
  NotifyServiceContract? service;
  NotifyServiceContract? provider() => service;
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

void main() {
  late Directory temp;
  late File tasksFile;
  late _FakeOrbs orbs;
  late _FakeBackend backend;
  late OrbTaskService service;
  late Duration waitGrace;
  late Duration settleIdleWindow;
  late Duration settleMissingWindow;
  late Duration settleStalledWindow;
  late Duration settleResumeIdleWindow;
  late _FakePushSender pushSender;

  // The image pipeline every service here wires (issue #880): the 'dev'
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

  /// The AFK attribution the spawn boundary reads live (issue #379, spec
  /// #407 T5): the set of AFK session ids (`null` = the cap is disengaged —
  /// no repo armed) and the parallel-orbs cap. Mutable, so a test can arm
  /// the cap (arming a repo's session), disarm it (disarming), and change
  /// the cap mid-run (a Settings change, effective from the next spawn).
  late Set<String>? afkSessionIds;
  late int afkCap;

  /// The (url, password) the probe's default model client was last built
  /// with (ticket #495): the probe must query the orb's own service — its
  /// live-upstream descriptor, never the host's.
  (Uri, String)? modelServiceArgs;

  /// Every service a test builds (the completion watcher polls on its own):
  /// torn down with the temp dir, so no writer outlives it.
  final services = <OrbTaskService>[];

  /// The settle path's push fallback reads its live [NotifyService] through an
  /// injected closure (issue #260's closure seam — the task service holds no
  /// mutable notify field). This per-service box is what that closure reads:
  /// `null` (the default) = push not configured (the in-app retry stands
  /// alone), set by [wirePush] otherwise.
  final Map<OrbTaskService, _NotifyHolder> notifyHolders = {};

  /// A [NotifyService] backed by [pushSender] with [token] registered for the
  /// push events the completion fallback uses (issue #212's push seam).
  NotifyService pushNotify({
    String token = 'tok',
    Set<NotifyKind> kinds = const {NotifyKind.turnEnded},
  }) {
    final created = NotifyService(sender: pushSender);
    created.registerDevice(token, kinds);
    return created;
  }

  /// Wire a push fallback onto [service] (issue #212's push seam, through the
  /// closure the service was built with): the settle path's fallback now reads
  /// this holder's live [NotifyService] at push time.
  void wirePush(OrbTaskService service) {
    notifyHolders[service]!.service = pushNotify();
  }

  OrbTaskService newService({
    OpencodeService Function(Uri, String)? modelService,
  }) {
    final holder = _NotifyHolder();
    final created = OrbTaskService(
      orbs: orbs,
      sessions: backend,
      file: tasksFile,
      pollInterval: const Duration(milliseconds: 5),
      waitGrace: waitGrace,
      settleIdleWindow: settleIdleWindow,
      settleMissingWindow: settleMissingWindow,
      settleStalledWindow: settleStalledWindow,
      settleResumeIdleWindow: settleResumeIdleWindow,
      notifyProvider: holder.provider,
      // The per-orb model registry the probe reads (ticket #495): the test
      // default captures the (url, password) the per-orb client was built
      // with — the live-upstream descriptor the probe must use, the orb's
      // own url and derived password, never the host's — and answers
      // `listModels` with the composite's scripted registry. A test that
      // needs its own client injects its own factory.
      modelService:
          modelService ??
          (url, password) {
            modelServiceArgs = (url, password);
            return backend.opencode;
          },
      // The AFK spawn-boundary gate (issue #379, reshaped to the set by
      // spec #407 T5): read live from the mutable test fields, so a test can
      // arm the cap, disarm it, and change the cap mid-run.
      afkGate: () {
        final ids = afkSessionIds;
        if (ids == null || ids.isEmpty) return null;
        return AfkSpawnGate(sessionIds: ids, cap: afkCap);
      },
      // Issue #880: the image pipeline — the 'dev' default answers the
      // spawns that name no image, exactly as they resolved before the
      // refusal flip (the all-in-one fallback is retired).
      presets: pipelineStore,
      presetImages: pipelineBuilder,
      imageDefaults: pipelineDefaults,
    );
    notifyHolders[created] = holder;
    services.add(created);
    return created;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('orb-tasks');
    tasksFile = File('${temp.path}/tasks.json');
    orbs = _FakeOrbs();
    backend = _FakeBackend(_FakeOpencode());
    pushSender = _FakePushSender();
    waitGrace = const Duration(seconds: 1);
    settleIdleWindow = const Duration(seconds: 30);
    settleMissingWindow = const Duration(seconds: 30);
    settleStalledWindow = const Duration(seconds: 30);
    settleResumeIdleWindow = const Duration(seconds: 30);
    afkSessionIds = null; // The cap is disengaged unless a test arms it.
    afkCap = 5;
    modelServiceArgs = null;
    // Issue #880: the image pipeline, built before the service — every
    // spawn here names no image, so the 'dev' default answers it exactly
    // as it resolved before the refusal flip.
    pipelineDir = await Directory.systemTemp.createTemp('orb-tasks-pipeline');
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
    service = newService();
  });

  tearDown(() async {
    // The watchers first: an in-flight completion pass (done before close
    // bites) still persists into the temp dir, so it settles before the
    // dir goes. The delete then tolerates a straggler write outright.
    for (final created in services) {
      created.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    services.clear();
    notifyHolders.clear();
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // A watcher write landed mid-delete: the OS reaps the dir.
    }
    try {
      await pipelineDir.delete(recursive: true);
    } on FileSystemException {
      // A straggler write: the OS reaps the dir.
    }
  });

  /// Script the dispatch seams: a task session on orb `a1b2c3` whose turn
  /// never reports an outcome (a plain dispatch; the completion checks keep
  /// finding nothing).
  void scriptDispatch() {
    orbs.createSessionResult = _taskSession();
    backend.opencode.detailOf = (id) => _detail(id);
  }

  /// Script a task that completes with [outcome] when its detail is read.
  void scriptCompletedTask({String outcome = 'succeeded'}) {
    orbs.listResult = [
      _runningOrb(
        pr: const OrbPr(state: 'open', url: 'https://gh/pr/1'),
      ),
    ];
    scriptDispatch();
    backend.opencode.detailOf = (id) => _detail(id, outcome: outcome);
    backend.opencode.messagesResult = [
      const SessionMessage(id: 'm1', role: 'user', text: 'do the thing'),
      const SessionMessage(id: 'm2', role: 'assistant', text: 'All done.'),
    ];
  }

  Future<void> until(bool Function() condition) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('condition not met before the deadline');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// The persisted delivery facts of the task with [id] in tasks.json, or
  /// `null` when the record is not (yet) present: the explicit **owed** /
  /// **fallback-sent** facts (issue #260, acceptance #1) read straight off the
  /// file, not off the live record — `(owed, fallbackSent)`.
  (bool, bool)? readFacts(String id) {
    final rows = jsonDecode(tasksFile.readAsStringSync()) as List;
    for (final row in rows.cast<Map<String, Object?>>()) {
      if (row['id'] == id) {
        return (
          row['deliveryOwed'] as bool? ?? false,
          row['fallbackSent'] as bool? ?? false,
        );
      }
    }
    return null;
  }

  /// Polls [readFacts] until it reports [owed]/[sent] (or the deadline),
  /// returning the record's **fallback-sent** fact — the test's wait for the
  /// settle's delivery facts to be persisted (the record is the truth).
  Future<bool> untilFacts(
    String id, {
    required bool owed,
    required bool sent,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (true) {
      final facts = readFacts(id);
      if (facts != null && facts.$1 == owed && facts.$2 == sent) {
        return facts.$2;
      }
      if (DateTime.now().isAfter(deadline)) {
        fail(
          'delivery facts ($owed / $sent) not persisted before the deadline',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  group('wake-or-create', () {
    test('no orb in the project creates one named from the task', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(name: 'fix-login');
      scriptDispatch();

      final task = await service.spawn(
        task: 'Fix login',
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(orbs.createProject, 'prj_1');
      expect(orbs.createName, 'fix-login');
      expect(orbs.createCheckout, '/home/dev/shop');
      expect(task.orbName, 'fix-login');
      expect(task.status, 'running');
      expect(service.task(task.id), same(task));
    });

    test(
      'the create reads the checkout through the resolver module (F5)',
      () async {
        // Spec #617 F5, issue #623: the project→checkout rule has one home —
        // the orb domain's resolver module — and the task module reads it
        // through it: the project list is read exactly once (the module's
        // read), and the checkout it hands the create is the listed project's
        // canonical directory.
        orbs.listResult = const [];
        orbs.createResult = _runningOrb(name: 'fix-login');
        scriptDispatch();
        final projects = backend.opencode;
        final before = projects.projectsCalls;

        await service.spawn(
          task: 'Fix login',
          wait: false,
          callerSession: 'ses_caller',
        );

        expect(
          projects.projectsCalls - before,
          1,
          reason: 'the create resolved the checkout through the module read',
        );
        expect(orbs.createCheckout, '/home/dev/shop');
      },
    );

    test('a multi-word task derives a short kebab name', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(name: 'fix-login');
      scriptDispatch();

      final derived = await service.spawn(
        task: 'fix the login!!',
        wait: false,
        callerDirectory: '/home/dev/shop',
      );
      // Three words max, lowercased, non-alphanumerics dashed.
      expect(orbs.createName, 'fix-the-login');
      expect(derived.orbName, 'fix-login');
    });

    test('an explicit branch is threaded to the create and carried by the task '
        '(issue #353)', () async {
      orbs.listResult = const [];
      // The created record carries the named branch (the bridge's create
      // would have minted it from the `branch` arg).
      final created = OrbRecord(
        id: 'a1b2c3',
        name: 'fix-login',
        project: 'prj_1',
        branch: 't353-branch-contract',
        state: 'running',
        created: '2026-01-01T00:00:00.000Z',
        url: 'http://127.0.0.1:9999',
      );
      orbs.createResult = created;
      scriptDispatch();

      final task = await service.spawn(
        task: 'Fix login',
        wait: false,
        branch: 't353-branch-contract',
        callerSession: 'ses_caller',
      );

      // The named branch reaches the create (the orb's git state lives on it).
      expect(orbs.createBranch, 't353-branch-contract');
      // The task carries that same single branch (the report's artifact).
      expect(task.branch, 't353-branch-contract');
    });

    test('a spawn with no branch leaves the create to its default '
        '(issue #353 fallback)', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(name: 'fix-login');
      scriptDispatch();

      final task = await service.spawn(
        task: 'Fix login',
        wait: false,
        callerSession: 'ses_caller',
      );

      // No explicit branch: the create is asked for none, so the bridge
      // mints the internal `orb/<id>` default (the record carries it).
      expect(orbs.createBranch, isNull);
      expect(task.branch, 'orb/a1b2c3');
    });

    test('one stopped orb is woken, not created', () async {
      orbs.listResult = [_stoppedOrb()];
      orbs.wakeResult = _runningOrb();
      scriptDispatch();

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(orbs.wokenId, 'a1b2c3');
      expect(orbs.createProject, isNull);
      expect(task.orb, 'a1b2c3');
      expect(task.branch, 'orb/a1b2c3');
    });

    test('one running orb is used as-is (idempotent wake)', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(orbs.wokenId, isNull);
      expect(orbs.createProject, isNull);
      expect(task.orb, 'a1b2c3');
    });

    test('several orbs refuse and list the names', () async {
      orbs.listResult = [
        _runningOrb(id: 'x1', name: 'alpha'),
        _runningOrb(id: 'x2', name: 'beta'),
      ];

      await expectLater(
        service.spawn(task: 'do it', wait: false, callerSession: 'ses_caller'),
        throwsA(
          isA<OrbAmbiguousError>().having((e) => e.names, 'names', [
            'alpha',
            'beta',
          ]),
        ),
      );
    });

    test('a broken orb refuses the spawn', () async {
      orbs.listResult = [
        OrbRecord(
          id: 'x1',
          name: 'alpha',
          project: 'prj_1',
          branch: 'orb/x1',
          state: 'broken:workspace',
          created: '2026-01-01T00:00:00.000Z',
        ),
      ];

      await expectLater(
        service.spawn(task: 'do it', wait: false, callerSession: 'ses_caller'),
        throwsA(isA<OrbRefusalError>()),
      );
    });

    test('an unknown caller session and directory refuse the spawn', () async {
      await expectLater(
        service.spawn(task: 'do it', wait: false, callerSession: 'ses_gone'),
        throwsA(isA<OrbSpawnProjectError>()),
      );
      await expectLater(
        service.spawn(task: 'do it', wait: false),
        throwsA(isA<OrbSpawnProjectError>()),
      );
    });

    test(
      'the caller directory resolves the project without a session',
      () async {
        backend.rows = const []; // The caller is not a listed session.
        orbs.listResult = [_runningOrb()];
        scriptDispatch();

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerDirectory: '/home/dev/shop',
        );
        expect(task.orb, 'a1b2c3');
      },
    );

    test(
      'a caller inside an orb resolves the project through the orb row',
      () async {
        // The nested spawn (spec §1.4): the caller is a session on the orb's
        // service, whose row carries the ORB-side project id — the host
        // project comes from the orb's record.
        backend.rows = [
          Session(
            id: 'ses_in_orb',
            title: 'in-orb caller',
            project: const SessionProject(id: 'prj_in_orb', name: 'workspace'),
            created: 150,
            location: '/workspace',
            active: true,
            orb: 'a1b2c3',
          ),
        ];
        orbs.listResult = [_runningOrb()];
        scriptDispatch();

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_in_orb',
        );
        expect(task.orb, 'a1b2c3');
      },
    );
  });

  // The targeting + seed + spawn-tree rows (issue #100, spec §8.2/§3.3).
  OrbRecord stoppedNamed(String name, {String id = 'd4e5f6'}) => OrbRecord(
    id: id,
    name: name,
    project: 'prj_1',
    branch: 'orb/$id',
    state: 'stopped',
    created: '2026-01-01T00:00:00.000Z',
  );

  group('orb targeting (issue #100)', () {
    test('an explicit name already taken targets that orb', () async {
      orbs.listResult = [
        _runningOrb(id: 'x1', name: 'alpha'),
        stoppedNamed('beta', id: 'x2'),
      ];
      orbs.wakeResult = _runningOrb(id: 'x2', name: 'beta');
      scriptDispatch();

      final task = await service.spawn(
        task: 'do it',
        orb: 'beta',
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(orbs.wokenId, 'x2');
      expect(orbs.createName, isNull);
      expect(task.orb, 'x2');
      expect(task.orbName, 'beta');
    });

    test('an explicit unused name creates the additional orb', () async {
      orbs.listResult = [_runningOrb(id: 'x1', name: 'alpha')];
      orbs.createResult = _runningOrb(id: 'x2', name: 'variant');
      scriptDispatch();

      final task = await service.spawn(
        task: 'do it',
        orb: 'variant',
        wait: false,
        callerSession: 'ses_caller',
      );

      // No ambiguity check on an explicit name: the single orb in the
      // project is not woken; the fresh clone is created instead.
      expect(orbs.wokenId, isNull);
      expect(orbs.createName, 'variant');
      expect(orbs.createCheckout, '/home/dev/shop');
      expect(orbs.createBase, isNull);
      expect(task.orb, 'x2');
      expect(task.createdOrb, isTrue);
    });

    test('the created orb is attached to the caller spawn tree', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(name: 'do-it');
      scriptDispatch();

      final task = await service.spawn(
        task: 'do it',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.createdOrb, isTrue);

      // The caller's tree now contains the orb it created.
      expect(
        await service.canControl(callerSession: 'ses_caller', orbId: task.orb),
        isTrue,
      );
      // Another agent's session never sees it.
      expect(
        await service.canControl(callerSession: 'ses_other', orbId: task.orb),
        isFalse,
      );
      // The human (no session) is unrestricted.
      expect(
        await service.canControl(callerSession: null, orbId: task.orb),
        isTrue,
      );
    });

    test('an edge whose caller is unknown controls nothing', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(name: 'do-it');
      scriptDispatch();

      final task = await service.spawn(
        task: 'do it',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.createdOrb, isTrue);

      // The creating session disappears from the bridge's view (deleted):
      // no session resolves to the edge, so no agent controls the orb —
      // only the human does.
      backend.rows = const [];
      expect(
        await service.canControl(callerSession: 'ses_caller', orbId: task.orb),
        isTrue, // the edge's session id still matches the caller's id
      );
      expect(
        await service.canControl(callerSession: 'ses_other', orbId: task.orb),
        isFalse,
      );
    });
  });

  group('seed (issue #100, spec §3.3)', () {
    test(
      'a seeded clone starts from the seed branch and stacks the PR',
      () async {
        orbs.listResult = [_runningOrb(id: 'xB', name: 'parent')];
        orbs.seedBranchResult = 'orb/xB';
        // The real OrbService.create returns the record carrying its base.
        orbs.createResult = OrbRecord(
          id: 'xC',
          name: 'variant',
          project: 'prj_1',
          branch: 'orb/xC',
          state: 'running',
          created: '2026-01-01T00:00:00.000Z',
          url: 'http://127.0.0.1:9999',
          base: 'orb/xB',
        );
        scriptDispatch();

        final task = await service.spawn(
          task: 'variant work',
          orb: 'variant',
          seed: 'parent',
          wait: false,
          callerSession: 'ses_caller',
        );

        expect(orbs.seedBranchCall?.$2, 'parent');
        expect(orbs.createBase, 'orb/xB');
        expect(task.orb, 'xC');
        // The stacking contract (spec §3.2) is the record's base: the PR
        // stacks on the seed's branch, not the default. The orb's agent is
        // prompted with exactly the caller's text (issue #147) — the prompt
        // preamble is gone.
        final prompt = backend.opencode.prompts.last.$2;
        expect(prompt, 'variant work');
      },
    );

    test('a seed naming no orb of the project is refused', () async {
      orbs.listResult = [_runningOrb(id: 'xB', name: 'parent')];
      orbs.seedBranchResult = null; // OrbService: no such orb in the project.

      await expectLater(
        service.spawn(
          task: 'do it',
          orb: 'variant',
          seed: 'ghost',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(isA<OrbRefusalError>()),
      );
      expect(orbs.createName, isNull);
    });

    test('a seed whose branch was never pushed is refused', () async {
      orbs.seedBranchError = const OrbRefusalError(
        OrbRefusalError.seedNotPushed,
        'not pushed',
      );

      await expectLater(
        service.spawn(
          task: 'do it',
          orb: 'variant',
          seed: 'parent',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.seedNotPushed,
          ),
        ),
      );
    });

    test('a seed with an existing target orb is refused', () async {
      orbs.listResult = [_runningOrb(id: 'xB', name: 'parent')];

      await expectLater(
        service.spawn(
          task: 'do it',
          orb: 'parent',
          seed: 'parent',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.seedConflict,
          ),
        ),
      );
    });

    test('a seed without a target name is refused', () async {
      orbs.listResult = [_runningOrb(id: 'xB', name: 'parent')];

      await expectLater(
        service.spawn(
          task: 'do it',
          seed: 'parent',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.seedConflict,
          ),
        ),
      );
    });
  });

  group('spawn-tree permissions (issue #100, spec §8.4)', () {
    /// A in-orb session on orb [orbId] as the backend sees it.
    Session inOrbSession(String id, String orbId) => Session(
      id: id,
      title: 'task',
      project: const SessionProject(id: 'prj_orb', name: 'orb'),
      created: 300,
      location: '/workspace',
      active: true,
      orb: orbId,
    );

    test(
      'the tree is transitive: A spawns B, B spawns C, C is A tree',
      () async {
        // A (ses_caller) spawns B.
        orbs.listResult = const [];
        orbs.createResult = _runningOrb(id: 'orbB', name: 'b');
        scriptDispatch();
        await service.spawn(
          task: 'b work',
          wait: false,
          callerSession: 'ses_caller',
        );

        // B's agent (ses_b, a session on orbB) spawns C.
        backend.rows = [_callerRow, inOrbSession('ses_b', 'orbB')];
        orbs.listResult = [_runningOrb(id: 'orbB', name: 'b')];
        orbs.createResult = _runningOrb(id: 'orbC', name: 'c');
        await service.spawn(
          task: 'c work',
          orb: 'c',
          wait: false,
          callerSession: 'ses_b',
        );

        // C is in B's tree and (transitively) in A's.
        expect(
          await service.canControl(callerSession: 'ses_b', orbId: 'orbC'),
          isTrue,
        );
        expect(
          await service.canControl(callerSession: 'ses_caller', orbId: 'orbC'),
          isTrue,
        );
        // B's agent cannot stop B — its own orb is outside its tree.
        expect(
          await service.canControl(callerSession: 'ses_b', orbId: 'orbB'),
          isFalse,
        );
        // A can stop B (it created it).
        expect(
          await service.canControl(callerSession: 'ses_caller', orbId: 'orbB'),
          isTrue,
        );
      },
    );

    test(
      'the tree survives moves: a moved session keeps control by id',
      () async {
        orbs.listResult = const [];
        orbs.createResult = _runningOrb(name: 'do-it');
        scriptDispatch();
        final task = await service.spawn(
          task: 'do it',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The session is moved to the host (and its row disappears from the
        // in-orb listing entirely / lives host-side with the SAME id): the
        // edge stays by session id.
        backend.rows = [
          Session(
            id: 'ses_caller',
            title: 'moved caller',
            project: const SessionProject(id: 'prj_1', name: 'shop'),
            created: 100,
            location: '/home/dev/shop',
            active: true,
          ),
        ];
        expect(
          await service.canControl(
            callerSession: 'ses_caller',
            orbId: task.orb,
          ),
          isTrue,
        );
      },
    );

    test('a human-created orb is outside every agent tree', () async {
      // The orb exists without any creating task record.
      orbs.listResult = [_runningOrb()];
      expect(
        await service.canControl(callerSession: 'ses_caller', orbId: 'a1b2c3'),
        isFalse,
      );
      // The human is unrestricted.
      expect(
        await service.canControl(callerSession: null, orbId: 'a1b2c3'),
        isTrue,
      );
    });

    test(
      'wait rights are tree-scoped, the dispatch owner always passes',
      () async {
        orbs.listResult = const [];
        orbs.createResult = _runningOrb();
        scriptDispatch();
        final task = await service.spawn(
          task: 'do it',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The dispatch owner always waits its own task.
        final settled = service.wait(task.id, callerSession: 'ses_caller');
        // (The task never completes here; just the check passing to the poll.)
        expect(
          await service.canControl(
            callerSession: 'ses_caller',
            orbId: task.orb,
          ),
          isTrue,
        );
        settled.ignore();

        await expectLater(
          service.wait(task.id, callerSession: 'ses_intruder'),
          throwsA(isA<OrbPermissionError>()),
        );
      },
    );
  });

  group('the shell refusal (issue #149)', () {
    test('a shell-less orb refuses the spawn with its boot reason, settles '
        'refused, and dispatches nothing', () async {
      // The orb's boot failed at the shell probe: it exists, but its agent
      // cannot run a command — dispatching would only buy a well-written
      // "I can't".
      orbs.listResult = [
        OrbRecord(
          id: 'a1b2c3',
          name: 'worker',
          project: 'prj_1',
          branch: 'orb/a1b2c3',
          state: 'broken:shell',
          bootReason:
              'FATAL: no usable shell — the agent could not run a command',
          created: '2026-01-01T00:00:00.000Z',
        ),
      ];

      await expectLater(
        service.spawn(
          task: 'do the thing',
          orb: 'worker',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.noShell)
              .having((e) => e.message, 'message', contains('no usable shell')),
        ),
      );
      // Nothing was created or dispatched onto the orb, and no task record
      // claims it is running somewhere.
      expect(orbs.createSessionCalls, 0);
      expect(backend.opencode.prompts, isEmpty);
      expect(service.tasks.where((t) => t.status == 'running'), isEmpty);
    });

    test('a create that boots shell-less settles refused with the reason and '
        'dispatches nothing', () async {
      orbs.listResult = const [];
      orbs.createResult = OrbRecord(
        id: 'a1b2c3',
        name: 'fix-login',
        project: 'prj_1',
        branch: 'orb/a1b2c3',
        state: 'broken:shell',
        bootReason: 'FATAL: no usable shell',
        created: '2026-01-01T00:00:00.000Z',
      );

      final task = await service.spawn(
        task: 'Fix login',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'refused');
      expect(task.isDone, isTrue);
      expect(task.summary, contains('no usable shell'));
      expect(task.session, isEmpty, reason: 'no session to attach to');
      expect(orbs.createSessionCalls, 0);
      expect(backend.opencode.prompts, isEmpty);
      // It is the persisted record a later `orb_wait` reads back.
      expect(service.task(task.id)!.status, 'refused');
      expect(service.task(task.id)!.summary, contains('no usable shell'));
    });

    test(
      'the single-orb wake-or-create refuses a shell-less orb the same way',
      () async {
        orbs.listResult = [
          OrbRecord(
            id: 'a1b2c3',
            name: 'worker',
            project: 'prj_1',
            branch: 'orb/a1b2c3',
            state: 'broken:shell',
            bootReason: 'no usable shell',
            created: '2026-01-01T00:00:00.000Z',
          ),
        ];

        await expectLater(
          service.spawn(
            task: 'do the thing',
            wait: false,
            callerSession: 'ses_caller',
          ),
          throwsA(
            isA<OrbRefusalError>().having(
              (e) => e.code,
              'code',
              OrbRefusalError.noShell,
            ),
          ),
        );
        expect(orbs.createSessionCalls, 0);
        expect(backend.opencode.prompts, isEmpty);
      },
    );
  });

  group('dispatch', () {
    setUp(() {
      orbs.listResult = [_runningOrb()];
    });

    test(
      'the spawn answer carries the orb image toolchain (issue #354)',
      () async {
        scriptDispatch();

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The driver sees the sandbox's toolchain in the spawn answer — no
        // probe orb needed: the list is the image's pinned toolchains, read
        // from the image definition (the Dockerfile ARGs).
        expect(task.toolchain, isNotNull);
        expect(
          task.toolchain,
          containsAll(const [
            'FLUTTER_VERSION=3.50.1',
            'GIT_VERSION=2.43',
            'GH_VERSION=2.103.3',
          ]),
        );
        expect(
          task.toJson()['toolchain'],
          containsAll(const ['FLUTTER_VERSION=3.50.1', 'GH_VERSION=2.103.3']),
        );
      },
    );

    test(
      'dispatch is one fresh session per task with the task prompt',
      () async {
        scriptDispatch();

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        expect(orbs.createSessionOrbId, 'a1b2c3');
        expect(task.session, 'ses_task');
        final prompt = backend.opencode.prompts.single;
        expect(prompt.$1, 'ses_task');
        // Exactly the caller's text (issue #147): no prompt preamble glued in.
        expect(prompt.$2, 'do the thing');
      },
    );

    test(
      'a shell-less orb is never handed the task text (issue #149)',
      () async {
        orbs.listResult = [
          OrbRecord(
            id: 'a1b2c3',
            name: 'worker',
            project: 'prj_1',
            branch: 'orb/a1b2c3',
            state: 'broken:shell',
            bootReason: 'no usable shell',
            created: '2026-01-01T00:00:00.000Z',
          ),
        ];
        scriptDispatch();

        // The spawn refuses before the dispatch (issue #149): the task text is
        // never handed to an agent that cannot run a command in it.
        await expectLater(
          service.spawn(
            task: 'do the thing',
            wait: false,
            callerSession: 'ses_caller',
          ),
          throwsA(isA<OrbRefusalError>()),
        );
        expect(backend.opencode.prompts, isEmpty);
      },
    );

    test('the model defaults to the calling session model', () async {
      scriptDispatch();
      backend.opencode.currentModelResult = const ModelRef(
        id: 'glm-4.7',
        providerId: 'zhipu',
      );

      await service.spawn(
        task: 'do it',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(
        backend.opencode.setModelCall,
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      );
    });

    test('an explicit model overrides the caller model', () async {
      scriptDispatch();
      backend.opencode.currentModelResult = const ModelRef(
        id: 'glm-4.7',
        providerId: 'zhipu',
      );

      await service.spawn(
        task: 'do it',
        wait: false,
        callerSession: 'ses_caller',
        model: const ModelRef(id: 'gpt-5.2', providerId: 'openai'),
      );
      expect(
        backend.opencode.setModelCall,
        const ModelRef(id: 'gpt-5.2', providerId: 'openai'),
      );
    });

    test('a failed dispatch prompt settles the task failed', () async {
      scriptDispatch();
      // The task session's prompt fails (the orb service refuses).
      backend.opencode.failingPrompts.add('ses_task');

      await expectLater(
        service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(isA<OpencodeServiceError>()),
      );
      final persisted = jsonDecode(tasksFile.readAsStringSync());
      expect(persisted[0]['status'], 'failed');
      expect(persisted[0]['completed'], isNotNull);
    });
  });

  group('completion', () {
    test('wait: true blocks and returns the structured result', () async {
      scriptCompletedTask();

      final task = await service.spawn(
        task: 'do the thing',
        callerSession: 'ses_caller',
      );

      expect(task.status, 'succeeded');
      expect(task.summary, 'All done.');
      expect(task.branch, 'orb/a1b2c3');
      expect(task.pr, 'https://gh/pr/1');
      // The artifact carries the remote-verified sha (issue #352, acceptance
      // #2): the sha the harness read from the remote, not the agent's claim.
      expect(task.sha, _remoteTip);
      expect(task.results, [
        'branch: orb/a1b2c3 @ $_remoteTip',
        'PR: https://gh/pr/1',
      ]);
      expect(task.isDone, isTrue);
    });

    test('wait: true with no PR yields the branch only', () async {
      scriptCompletedTask();
      orbs.listResult = [_runningOrb()]; // No PR on the branch.

      final task = await service.spawn(
        task: 'do the thing',
        callerSession: 'ses_caller',
      );
      expect(task.pr, isNull);
      expect(task.results, ['branch: orb/a1b2c3 @ $_remoteTip']);
    });

    test('the failed outcome is the task status', () async {
      scriptCompletedTask(outcome: 'failed');

      final task = await service.spawn(
        task: 'do the thing',
        callerSession: 'ses_caller',
      );
      expect(task.status, 'failed');
    });

    test(
      'wait: false returns immediately; orb_wait yields the same result',
      () async {
        scriptCompletedTask();

        final dispatched = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        expect(dispatched.isDone, isFalse);

        final settled = await service.wait(dispatched.id);
        expect(settled.status, 'succeeded');
        expect(settled.summary, 'All done.');
        expect(settled.pr, 'https://gh/pr/1');
      },
    );

    test('waiting an unknown task id is not found', () async {
      await expectLater(
        service.wait('task_nope'),
        throwsA(isA<OrbTaskNotFoundError>()),
      );
    });

    test(
      'on completion the bridge injects the message into the caller',
      () async {
        scriptCompletedTask();

        await service.spawn(task: 'do the thing', callerSession: 'ses_caller');
        await until(
          () => backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
        );

        final injection = backend.opencode.prompts
            .firstWhere((p) => p.$1 == 'ses_caller')
            .$2;
        expect(injection, contains('Orb worker done'));
        expect(injection, contains('orb/a1b2c3'));
        expect(injection, contains('succeeded'));
        expect(injection, contains('All done.'));
        expect(injection, contains('https://gh/pr/1'));
      },
    );

    test(
      'a dead calling session drops the notification, the result persists',
      () async {
        scriptCompletedTask();
        // The injection target is a session the service no longer has once the
        // completion lands: its prompt fails (spec §8.3 — the notification is
        // dropped). The spawn-time resolution still knows it (the home list is
        // the caller's view at spawn time).
        backend.opencode.failingPrompts.add('ses_caller');

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        await until(() => task.isDone);

        // The completion prompt to the dead session was attempted and the
        // failure did not stop the completion; the result stayed persisted.
        expect(
          backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
          isTrue,
        );
        expect(task.status, 'succeeded');
        final decoded = jsonDecode(tasksFile.readAsStringSync());
        expect(decoded[0]['status'], 'succeeded');
      },
    );

    test('the injected message survives without a summary or PR', () async {
      scriptCompletedTask();
      backend.opencode.messagesResult = const [];
      orbs.listResult = [_runningOrb()];

      await service.spawn(task: 'do the thing', callerSession: 'ses_caller');
      await until(
        () => backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
      );
      final injection = backend.opencode.prompts
          .firstWhere((p) => p.$1 == 'ses_caller')
          .$2;
      expect(injection, contains('Orb worker done'));
      expect(injection, isNot(contains('PR:')));
    });
  });

  // Durable, retried, push-backed completion delivery (issue #212): the
  // completion reaches the caller even when the in-app injection cannot land
  // at the settle instant. The injection is primary and retried until it
  // lands (a notified task never re-injects); the push is the out-of-band
  // fallback, dispatched once when the caller is unreachable at settle.
  group('durable completion delivery (issue #212)', () {
    test(
      'a settled task whose injection fails is not-yet-notified; when the '
      'caller is reachable the injection lands and it is marked notified',
      () async {
        scriptCompletedTask();
        // The caller is unreachable when the completion lands (the app was
        // closed at the moment the orb finished): the injection fails.
        backend.opencode.failingPrompts.add('ses_caller');
        wirePush(service);

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        await until(() => task.isDone);

        // Settled, but the delivery is still owed: persisted not-yet-notified …
        final settledDecoded = jsonDecode(tasksFile.readAsStringSync());
        expect(settledDecoded[0]['deliveryOwed'], isTrue);
        // … and the push went out once as the out-of-band fallback.
        expect(pushSender.sent, hasLength(1));

        // The caller is reachable again (it wakes / the host service is up):
        // the watcher re-injects until it lands …
        backend.opencode.failingPrompts.remove('ses_caller');
        await until(
          () => backend.opencode.landed.any((p) => p.$1 == 'ses_caller'),
        );
        // … and the task is marked notified.
        await until(() => service.task(task.id)!.notified);

        // Delivered exactly once: one landed injection (no duplicate), one
        // push (no double push) across the retry and fallback paths.
        expect(
          backend.opencode.landed.where((p) => p.$1 == 'ses_caller'),
          hasLength(1),
        );
        expect(pushSender.sent, hasLength(1));
        expect(service.task(task.id)!.notified, isTrue);
      },
    );

    test('a settled task whose caller never becomes reachable is pushed (the '
        'out-of-band fallback)', () async {
      scriptCompletedTask();
      // The caller is unreachable when the completion lands and stays so
      // (it never becomes reachable in-app): the push is the fallback.
      backend.opencode.failingPrompts.add('ses_caller');
      wirePush(service);

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);
      await until(() => pushSender.sent.isNotEmpty);

      // The push carries the orb/task completion content: the orb, the
      // branch, and the PR link — and the calling session's deep-link.
      final push = pushSender.sent.single;
      expect(push.title, 'Orb worker done');
      expect(push.body, 'work on branch orb/a1b2c3 — PR: https://gh/pr/1');
      expect(push.link, 'opencodebridge://session/ses_caller');

      // The in-app injection never landed (the caller is still unreachable):
      // the task stays not-yet-notified, and no second push went out.
      expect(backend.opencode.landed.any((p) => p.$1 == 'ses_caller'), isFalse);
      expect(service.task(task.id)!.notified, isFalse);
      expect(pushSender.sent, hasLength(1));
    });

    test(
      'a restart resumes the retry: a settled not-yet-notified task is '
      're-injected when the caller is reachable, without a second push',
      () async {
        scriptCompletedTask();
        backend.opencode.failingPrompts.add('ses_caller');
        wirePush(service);

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        await until(() => task.isDone);
        // Settled with the injection failed: not-yet-notified, the push went
        // out once at the settle.
        await until(() => pushSender.sent.length == 1);

        // The bridge dies (the app was closed): the in-process service stops.
        service.close();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // The app reopens: a fresh service over the same file, and the caller
        // is reachable now (the host service came up). The retry re-injects …
        backend.opencode.failingPrompts.remove('ses_caller');
        final restarted = newService();
        wirePush(restarted);
        await until(() => restarted.task(task.id)!.notified);

        // … exactly one in-app injection (no duplicate), the task is marked
        // notified, and the push was NOT re-sent (no double push) across the
        // restart.
        expect(
          backend.opencode.landed.where((p) => p.$1 == 'ses_caller'),
          hasLength(1),
        );
        expect(restarted.task(task.id)!.notified, isTrue);
        expect(pushSender.sent, hasLength(1));
      },
    );

    test('a reachable caller at settle is injected (no push); the existing '
        'behavior is unchanged', () async {
      scriptCompletedTask();
      wirePush(service);

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);

      // The caller was reachable at the settle: the injection landed and
      // marked the task notified, with no push dispatched.
      expect(service.task(task.id)!.notified, isTrue);
      expect(backend.opencode.landed.any((p) => p.$1 == 'ses_caller'), isTrue);
      expect(pushSender.sent, isEmpty);
    });

    test('push exactly once is an explicit fact on the record (issue #260, '
        'acceptance #1): a failed settle persists still-owed + fallback-sent, '
        'and a restart that lands the re-injection leaves the fallback sent — '
        'no second push', () async {
      scriptCompletedTask();
      // The caller is unreachable at the settle: the injection fails, so the
      // push fires once as the out-of-band fallback.
      backend.opencode.failingPrompts.add('ses_caller');
      wirePush(service);

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);
      // Wait for the one push to have gone out at the settle.
      await until(() => pushSender.sent.length == 1);

      // The guarantee is an explicit fact on the persisted record, asserted
      // by reading tasks.json back — not pinned only by the retry step
      // happening not to call the push: the delivery is still owed (the
      // injection never landed) AND the fallback is marked sent (push
      // exactly once). Wait for the settle's delivery facts to be persisted.
      await untilFacts(task.id, owed: true, sent: true);

      // The bridge dies and reopens; the caller is reachable now. The retry
      // resumes from the record's facts — a re-injection that lands …
      service.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      backend.opencode.failingPrompts.remove('ses_caller');
      final restarted = newService();
      wirePush(restarted);
      await until(() => restarted.task(task.id)!.notified);

      // … leaves the fallback already-sent (the restored plan never re-sends
      // it), so there is no second push, and the record now reads
      // not-owed (landed) with the fallback still marked sent.
      expect(pushSender.sent, hasLength(1));
      final delivered = await untilFacts(task.id, owed: false, sent: true);
      expect(delivered, isTrue);
    });
  });

  group('persistence', () {
    test('a spawn persists the task; a new service reloads it', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      final decoded = jsonDecode(tasksFile.readAsStringSync());
      expect(decoded, hasLength(1));
      expect(decoded[0]['id'], task.id);
      expect(decoded[0]['caller'], 'ses_caller');

      final reloaded = newService();
      final row = reloaded.task(task.id);
      expect(row, isNotNull);
      expect(row!.orb, 'a1b2c3');
      expect(row.task, 'do the thing');
      expect(row.status, 'running');
    });

    test(
      'a restarted service completes a persisted running task and injects',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The bridge restarts: a fresh service over the same file; the orb
        // session has finished in the meantime.
        scriptCompletedTask();
        final restarted = newService();
        await until(() => restarted.task(task.id)!.isDone);

        expect(restarted.task(task.id)!.status, 'succeeded');
        await until(
          () => backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
        );
      },
    );
  });

  group('idempotent dispatch (issue #143)', () {
    setUp(() {
      orbs.listResult = [_runningOrb()];
    });

    test('the same task text yields one task, one session', () async {
      scriptDispatch();

      final first = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
      );
      final second = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(second, same(first));
      expect(orbs.createSessionCalls, 1);
      expect(service.tasks, hasLength(1));
      expect(backend.opencode.prompts, hasLength(1));
    });

    test('concurrent spawns of the same task dedup too', () async {
      scriptDispatch();

      final answers = await Future.wait([
        service.spawn(
          task: 'Fix the login form',
          wait: false,
          callerSession: 'ses_caller',
        ),
        service.spawn(
          task: 'Fix the login form',
          wait: false,
          callerSession: 'ses_caller',
        ),
      ]);

      expect(answers[0], same(answers[1]));
      expect(orbs.createSessionCalls, 1);
      expect(service.tasks, hasLength(1));
      expect(backend.opencode.prompts, hasLength(1));
    });

    test('only the raw text (trimmed) dedups, not a normalized one', () async {
      // Issue #147: case, whitespace runs and punctuation are part of the
      // instruction — a retyped variant is a different task.
      scriptDispatch();

      final first = await service.spawn(
        task: 'Fix the login form!',
        wait: false,
        callerSession: 'ses_caller',
      );
      final trimmed = await service.spawn(
        task: '  Fix the login form!  ',
        wait: false,
        callerSession: 'ses_caller',
      );

      // The trimmed variant is the same task (a retry of the running one).
      expect(trimmed, same(first));
      // The retyped variants are NOT the same task: they are not deduped into
      // the running one — with the orb busy they are refused up front
      // (issue #351), never silently stacked, and never returned as the
      // running task. That refusal is the proof the dedup did not over-match.
      await expectLater(
        service.spawn(
          task: '  fix   THE login form  ',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.orbBusy,
          ),
        ),
      );
      await expectLater(
        service.spawn(
          task: 'Fix the\nlogin\tform.',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.orbBusy,
          ),
        ),
      );
      expect(orbs.createSessionCalls, 1);
    });

    test('a different task on a busy orb is refused (issue #351)', () async {
      scriptDispatch();

      final first = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The orb's single running task is not deduped away (a different text):
      // the second dispatch is refused up front — never silently stacked, and
      // never answered as a plain "running".
      await expectLater(
        service.spawn(
          task: 'Fix the signup form',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.orbBusy)
              .having(
                (e) => e.message,
                'message',
                allOf(
                  contains('worker'),
                  contains(first.id),
                  contains('orb'),
                  contains('wait'),
                ),
              ),
        ),
      );

      // The refusal dispatches nothing: one session, one task, one prompt.
      expect(orbs.createSessionCalls, 1);
      expect(service.tasks, hasLength(1));
      expect(backend.opencode.prompts, hasLength(1));
    });

    test('a completed task with the same text dispatches anew', () async {
      scriptDispatch();

      final first = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The orb session turn ends: the first task is no longer running.
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => first.isDone);

      final second = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(second.id, isNot(first.id));
      expect(orbs.createSessionCalls, 2);
      expect(service.tasks, hasLength(2));
    });
  });

  group('the AFK parallel-orbs cap at the spawn boundary (issue #379, '
      'per-project by spec #407 T5)', () {
    const afk = 'ses_afk';

    /// Spawn one AFK-attributed task [n] onto a fresh orb, leaving the AFK
    /// orb in flight (the creating task records the AFK caller session — the
    /// attribution fact). [callerSession] is the AFK session that spawns it
    /// (per-project: each armed repo's AFK session, spec #407).
    Future<OrbTask> spawnAfk(
      String task, {
      required String orb,
      String callerSession = afk,
    }) async {
      final id = 'orb_$orb';
      orbs.createResult = _runningOrb(id: id, name: orb);
      scriptDispatch();
      return service.spawn(
        task: task,
        wait: false,
        orb: orb,
        callerSession: callerSession,
        callerDirectory: '/home/dev/shop',
      );
    }

    test(
      'a third AFK spawn at the cap is refused with the counter and the '
      'positive path — the cap is the host total across repos (AC1)',
      () async {
        // Two repos armed, two AFK sessions, cap 2: one AFK orb in flight
        // from each session → a third AFK-attributed spawn (from either
        // session) is refused, naming the host-total counter.
        afkSessionIds = {afk, 'ses_afk_2'};
        afkCap = 2;
        orbs.listResult = const [];
        final first = await spawnAfk('implement ticket one', orb: 'one');
        final second = await spawnAfk(
          'implement ticket two',
          orb: 'two',
          callerSession: 'ses_afk_2',
        );
        expect(first.status, 'running');
        expect(second.status, 'running');
        expect(first.createdOrb, isTrue);
        expect(second.createdOrb, isTrue);
        // The orbs no longer need listing: the refused spawn targets a new
        // name (which would create), not an existing one.
        orbs.listResult = const [];

        // The AFK cap is reached (2 in flight of 2): the third AFK-attributed
        // spawn is refused up front, the answer carrying the counter and the
        // positive path (wait, then re-dispatch). The refusal is a named
        // refusal, not a dead end.
        await expectLater(
          service.spawn(
            task: 'implement ticket three',
            wait: false,
            orb: 'three',
            callerSession: afk,
            callerDirectory: '/home/dev/shop',
          ),
          throwsA(
            isA<OrbRefusalError>()
                .having((e) => e.code, 'code', OrbRefusalError.afkCap)
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('2 in flight of 2'),
                    contains('Wait for a slot'),
                    contains('re-dispatch'),
                  ),
                ),
          ),
        );

        // The refusal dispatches nothing and leaks no orb: two sessions, two
        // tasks, two prompts, and the create for the refused orb never ran
        // (the last create stayed the second AFK orb's).
        expect(orbs.createSessionCalls, 2);
        expect(orbs.createName, 'two');
        expect(service.tasks, hasLength(2));
        expect(backend.opencode.prompts, hasLength(2));

        // The refusal holds for a spawn from the other AFK session too — the
        // cap is the host total, not a per-repo one.
        await expectLater(
          service.spawn(
            task: 'implement ticket four',
            wait: false,
            orb: 'four',
            callerSession: 'ses_afk_2',
            callerDirectory: '/home/dev/shop',
          ),
          throwsA(
            isA<OrbRefusalError>()
                .having((e) => e.code, 'code', OrbRefusalError.afkCap)
                .having(
                  (e) => e.message,
                  'message',
                  contains('2 in flight of 2'),
                ),
          ),
        );
        expect(orbs.createSessionCalls, 2);
        expect(service.tasks, hasLength(2));
      },
    );

    test('after one AFK orb settles the next AFK spawn from the other repo '
        'session is admitted — the counter is in-flight across repos, not '
        'cumulative (AC2)', () async {
      afkSessionIds = {afk, 'ses_afk_2'};
      afkCap = 1;
      orbs.listResult = const [];
      final first = await spawnAfk('implement ticket one', orb: 'one');

      // The first AFK orb's turn ends: the orb is free again, so it no longer
      // counts toward the cap (the cap counts orbs in flight).
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'm1', role: 'user', text: 'do the thing'),
        const SessionMessage(id: 'm2', role: 'assistant', text: 'All done.'),
      ];
      orbs.listResult = [_runningOrb(id: 'orb_one', name: 'one')];
      await until(() => first.isDone);

      // The next AFK spawn — from the other repo's AFK session — is
      // admitted: the counter is in-flight across repos, not a per-repo or
      // cumulative one.
      final second = await spawnAfk(
        'implement ticket two',
        orb: 'two',
        callerSession: 'ses_afk_2',
      );
      expect(second.status, 'running');
      expect(second.id, isNot(first.id));
      expect(service.tasks, hasLength(2));
    });

    test('a developer spawn is admitted even at the AFK cap (a caller '
        'outside the set is never capped) (AC3)', () async {
      afkSessionIds = {afk, 'ses_afk_2'};
      afkCap = 1;
      orbs.listResult = const [];
      await spawnAfk('implement ticket one', orb: 'one');

      // A developer spawn (a caller session in neither AFK session) is never
      // capped by the AFK rule, even with the AFK cap reached: the cap is
      // scoped to AFK orbs only.
      orbs.createResult = _runningOrb(id: 'orb_dev', name: 'dev');
      final dev = await service.spawn(
        task: 'developer ticket',
        wait: false,
        orb: 'dev',
        callerSession: 'ses_dev',
        callerDirectory: '/home/dev/shop',
      );
      expect(dev.status, 'running');

      // ...and the AFK cap still holds for either AFK session.
      await expectLater(
        service.spawn(
          task: 'implement ticket two',
          wait: false,
          orb: 'two',
          callerSession: 'ses_afk_2',
          callerDirectory: '/home/dev/shop',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.afkCap,
          ),
        ),
      );
    });

    test('a re-send of the same AFK task onto a busy AFK orb returns the '
        'running task, not a cap refusal (AC4, the idempotency rule is '
        'preserved)', () async {
      afkSessionIds = {afk};
      afkCap = 1;
      orbs.listResult = const [];
      final first = await spawnAfk('implement ticket one', orb: 'one');
      // The target orb now exists: the re-send resolves to it.
      orbs.listResult = [_runningOrb(id: 'orb_one', name: 'one')];

      // The exact same task text re-sent by the same (AFK) caller is the
      // idempotent retry: it returns the already-running task even though the
      // cap is reached — never a cap refusal.
      final retry = await service.spawn(
        task: 'implement ticket one',
        wait: false,
        callerSession: afk,
        callerDirectory: '/home/dev/shop',
      );
      expect(retry, same(first));
      expect(orbs.createSessionCalls, 1);
      expect(service.tasks, hasLength(1));
    });

    test('lowering the cap is effective from the next spawn; in-flight orbs '
        'are untouched (AC5)', () async {
      afkSessionIds = {afk};
      afkCap = 5;
      orbs.listResult = const [];
      final first = await spawnAfk('implement ticket one', orb: 'one');
      expect(first.status, 'running');

      // A Settings change lowers the cap (live, no restart): the next spawn
      // reads the new cap, so it is refused at the lower limit.
      afkCap = 1;
      await expectLater(
        service.spawn(
          task: 'implement ticket two',
          wait: false,
          orb: 'two',
          callerSession: afk,
          callerDirectory: '/home/dev/shop',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.afkCap,
          ),
        ),
      );

      // The orb already in flight is untouched by the refusal or the change.
      expect(first.status, 'running');
      expect(first.isDone, isFalse);
    });

    test('no repo armed (null gate): no spawn is AFK-attributed, the cap '
        'never applies', () async {
      // afkSessionIds is null (the setUp default — no repo armed): even at
      // the cap, no spawn is AFK-attributed, so nothing is refused by the
      // AFK rule.
      afkCap = 1;
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(id: 'orb_one', name: 'one');
      scriptDispatch();
      final first = await service.spawn(
        task: 'a task',
        wait: false,
        orb: 'one',
        callerSession: 'ses_caller',
        callerDirectory: '/home/dev/shop',
      );
      orbs.createResult = _runningOrb(id: 'orb_two', name: 'two');
      final second = await service.spawn(
        task: 'another task',
        wait: false,
        orb: 'two',
        callerSession: 'ses_caller',
        callerDirectory: '/home/dev/shop',
      );
      expect(first.status, 'running');
      expect(second.status, 'running');
    });

    test('disarming one repo while its orb is in flight: the counter still '
        'includes that orb until it settles (the in-flight fact is the '
        'creating task\'s caller, not the current arming)', () async {
      // Two repos armed, both AFK sessions spawn one orb each: 2 in flight
      // of 2.
      afkSessionIds = {afk, 'ses_afk_2'};
      afkCap = 2;
      orbs.listResult = const [];
      final first = await spawnAfk('implement ticket one', orb: 'one');
      final second = await spawnAfk(
        'implement ticket two',
        orb: 'two',
        callerSession: 'ses_afk_2',
      );
      // The refused spawns target new names (which would create), so the
      // orb list no longer needs to be set.
      orbs.listResult = const [];

      // A third AFK spawn is refused (2 in flight of 2).
      await expectLater(
        service.spawn(
          task: 'implement ticket three',
          wait: false,
          orb: 'three',
          callerSession: afk,
          callerDirectory: '/home/dev/shop',
        ),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.afkCap)
              .having(
                (e) => e.message,
                'message',
                contains('2 in flight of 2'),
              ),
        ),
      );

      // Disarm the first repo: the store never deletes a stored session id
      // on a disarm (the session outlives a disarm), so the gate's set is
      // unchanged (still {afk, ses_afk_2}) and the counter keeps the first
      // repo's in-flight orb — the in-flight fact is the creating task's
      // caller, not the current arming. A new AFK spawn is still refused
      // (2 in flight of 2, unchanged).
      await expectLater(
        service.spawn(
          task: 'implement ticket four',
          wait: false,
          orb: 'four',
          callerSession: 'ses_afk_2',
          callerDirectory: '/home/dev/shop',
        ),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.afkCap)
              .having(
                (e) => e.message,
                'message',
                contains('2 in flight of 2'),
              ),
        ),
      );

      // The first repo's orb settles: it stops counting, and a new AFK spawn
      // from the still-armed repo is admitted (1 in flight of 2).
      backend.opencode.detailOf = (id) {
        // Only the first orb's session reports a settled turn; the second
        // stays running.
        return first.session == id
            ? _detail(id, outcome: 'succeeded')
            : _detail(id);
      };
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'm1', role: 'user', text: 'do the thing'),
        const SessionMessage(id: 'm2', role: 'assistant', text: 'All done.'),
      ];
      orbs.listResult = [
        _runningOrb(id: 'orb_one', name: 'one'),
        _runningOrb(id: 'orb_two', name: 'two'),
      ];
      await until(() => first.isDone);

      final third = await spawnAfk(
        'implement ticket four',
        orb: 'four',
        callerSession: 'ses_afk_2',
      );
      expect(third.status, 'running');
      expect(third.id, isNot(second.id));
    });

    test(
      'the host-total AFK counter counts in-flight orbs created by any '
      'AFK session, and 0 for nothing AFK (the liveness counter T4 reads)',
      () async {
        afkSessionIds = {afk, 'ses_afk_2'};
        afkCap = 5;
        orbs.listResult = const [];
        final first = await spawnAfk('implement ticket one', orb: 'one');
        final second = await spawnAfk(
          'implement ticket two',
          orb: 'two',
          callerSession: 'ses_afk_2',
        );
        // A developer orb: it never counts, whatever the set.
        orbs.createResult = _runningOrb(id: 'orb_dev', name: 'dev');
        await service.spawn(
          task: 'developer ticket',
          wait: false,
          orb: 'dev',
          callerSession: 'ses_dev',
          callerDirectory: '/home/dev/shop',
        );
        expect(first.status, 'running');
        expect(second.status, 'running');

        // Both AFK orbs (created by either AFK session) count — one counter
        // across all repos; the developer orb does not.
        expect(service.afkOrbsInFlight({afk, 'ses_afk_2'}), 2);
        expect(service.afkOrbsInFlight({afk}), 1);
        expect(service.afkOrbsInFlight({}), 0);
        expect(service.afkOrbsInFlight({'ses_someone_else'}), 0);
      },
    );
  });

  group('dispatch identity by raw text (issue #147)', () {
    setUp(() {
      orbs.listResult = [_runningOrb()];
      backend.rows = [_callerRow, _callerBRow];
    });

    test('the orb prompt is exactly the caller task text', () async {
      scriptDispatch();

      const task = 'Fix the login form';
      final dispatched = await service.spawn(
        task: task,
        wait: false,
        callerSession: 'ses_caller',
      );

      // The orb's agent sees the caller's text, nothing glued in front or
      // behind it (the return contract is the bridge's protocol, not part of
      // the prompt).
      expect(backend.opencode.prompts.single.$2, task);
      expect(dispatched.task, task);
    });

    test('a substring of the running text is a distinct task', () async {
      // Issue #147: the raw text is the identity — a substring is not a retry.
      // With the orb busy (issue #351) the distinct dispatch is refused up
      // front rather than deduped into the running task or stacked behind it.
      scriptDispatch();

      await service.spawn(
        task: 'Fix the login form validation',
        wait: false,
        callerSession: 'ses_caller',
      );
      await expectLater(
        service.spawn(
          task: 'Fix the login form',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.orbBusy,
          ),
        ),
      );
    });

    test('a superset containing the running text is a distinct task', () async {
      scriptDispatch();

      await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The superset is a different raw text: refused (busy), not deduped into
      // the running task and not given a second session.
      await expectLater(
        service.spawn(
          task: 'Fix the login form and then the signup form',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.orbBusy,
          ),
        ),
      );
      expect(orbs.createSessionCalls, 1);
    });

    test(
      'the running text with punctuation removed is a distinct task',
      () async {
        scriptDispatch();

        await service.spawn(
          task: 'Fix the login form!',
          wait: false,
          callerSession: 'ses_caller',
        );
        // Punctuation is part of the raw identity: each variant is a distinct
        // task, refused on the busy orb rather than deduped or stacked.
        for (final variant in ['Fix the login form', 'Fix the login form!!']) {
          await expectLater(
            service.spawn(
              task: variant,
              wait: false,
              callerSession: 'ses_caller',
            ),
            throwsA(
              isA<OrbRefusalError>().having(
                (e) => e.code,
                'code',
                OrbRefusalError.orbBusy,
              ),
            ),
          );
        }
      },
    );

    test(
      'two different tasks on two orbs keep their own caller sessions',
      () async {
        // Issue #351: one orb runs one task, so two live tasks are two orbs.
        // The attribution under test is unchanged: each dispatch keeps its
        // own caller session (the second targets a distinct orb, so it is
        // unaffected by the first's busy orb).
        scriptDispatch();
        orbs.listResult = [
          _runningOrb(id: 'a1b2c3', name: 'worker'),
          _runningOrb(id: 'b2c3d4', name: 'other'),
        ];

        final first = await service.spawn(
          task: 'Fix the login form',
          wait: false,
          orb: 'worker',
          callerSession: 'ses_caller',
        );
        final second = await service.spawn(
          task: 'Fix the login form validation',
          wait: false,
          orb: 'other',
          callerSession: 'ses_b',
        );

        expect(second.id, isNot(first.id));
        expect(first.callerSession, 'ses_caller');
        expect(second.callerSession, 'ses_b');
        final firstPrompt = backend.opencode.prompts
            .firstWhere((p) => p.$1 == first.session)
            .$2;
        final secondPrompt = backend.opencode.prompts
            .firstWhere((p) => p.$1 == second.session)
            .$2;
        expect(firstPrompt, 'Fix the login form');
        expect(secondPrompt, 'Fix the login form validation');
      },
    );

    test(
      'a transport-retried dispatch still returns the running task',
      () async {
        // #143's case: the caller's fetch timed out and the call repeats with
        // the same raw text and the same calling session — a retry, not a new
        // task. The retried match keys the raw text, so a merely
        // whitespace-different text is its own task.
        scriptDispatch();

        final first = await service.spawn(
          task: 'Fix the login form',
          wait: false,
          callerSession: 'ses_caller',
        );
        final retried = await service.spawn(
          task: 'Fix the login form',
          wait: false,
          callerSession: 'ses_caller',
        );

        expect(retried, same(first));
        // The identity is the raw text's hash — persisted, never a normalized copy.
        expect(first.textHash, isNotNull);
        expect(retried.textHash, first.textHash);
        // A merely whitespace-different text (same caller) is NOT the retry:
        // with the orb busy it is refused, not deduped into the running task.
        await expectLater(
          service.spawn(
            task: 'Fix  the  login form',
            wait: false,
            callerSession: 'ses_caller',
          ),
          throwsA(
            isA<OrbRefusalError>().having(
              (e) => e.code,
              'code',
              OrbRefusalError.orbBusy,
            ),
          ),
        );
        // A different caller is a different task (even with identical text):
        // it is refused on the busy orb, never collapsed into the running one.
        await expectLater(
          service.spawn(
            task: 'Fix the login form',
            wait: false,
            callerSession: 'ses_b',
          ),
          throwsA(
            isA<OrbRefusalError>().having(
              (e) => e.code,
              'code',
              OrbRefusalError.orbBusy,
            ),
          ),
        );
        // One real dispatch (the first) plus its retry: nothing was stacked.
        expect(orbs.createSessionCalls, 1);
      },
    );

    test('a caller dispatch id narrows the retry identity', () async {
      scriptDispatch();

      final first = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
        dispatchId: 'd_1',
      );
      final retried = await service.spawn(
        task: 'Fix the login form',
        wait: false,
        callerSession: 'ses_caller',
        dispatchId: 'd_1',
      );
      // A dispatch under a new id is a new task (issue #147) — but the orb is
      // busy, so it is refused rather than stacked (issue #351). Either way it
      // is not collapsed into the running task.
      await expectLater(
        service.spawn(
          task: 'Fix the login form',
          wait: false,
          callerSession: 'ses_caller',
          dispatchId: 'd_2',
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.orbBusy,
          ),
        ),
      );

      expect(first.dispatchId, 'd_1');
      expect(retried, same(first));
      expect(orbs.createSessionCalls, 1);
    });
  });

  group('bounded blocking wait (issue #143)', () {
    test('a retried wait attribute still answers the running task', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch(); // The turn never ends.
      waitGrace = const Duration(milliseconds: 30);

      final tasks = newService();
      final first = await tasks.spawn(
        task: 'long work',
        callerSession: 'ses_caller',
      );
      final retried = await tasks.spawn(
        task: 'long work',
        callerSession: 'ses_caller',
      );

      expect(first.status, 'running');
      expect(retried, same(first));
      expect(orbs.createSessionCalls, 1);
    });
    test(
      'wait: true answers the running task after the grace window',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch(); // The turn never ends.
        waitGrace = const Duration(milliseconds: 30);

        final stopwatch = Stopwatch()..start();
        final answer = await newService().spawn(
          task: 'long work',
          callerSession: 'ses_caller',
        );
        stopwatch.stop();

        expect(answer.status, 'running');
        expect(answer.isDone, isFalse);
        expect(answer.orbName, 'worker');
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );
  });

  group('the bounded orb_wait (issue #169)', () {
    test(
      'an explicit wait answers the running task at the grace window',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch(); // The turn never ends.
        waitGrace = const Duration(milliseconds: 30);

        final tasks = newService();
        final dispatched = await tasks.spawn(
          task: 'long work',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The held wait ends bounded with the record as it stands — the call
        // that used to hang past the agent tool's own timeout.
        final stopwatch = Stopwatch()..start();
        final answer = await tasks.wait(dispatched.id);
        stopwatch.stop();

        expect(answer, same(dispatched));
        expect(answer.status, 'running');
        expect(answer.isDone, isFalse);
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test(
      'a wait that sees the completion still answers the settled result',
      () async {
        scriptCompletedTask();
        waitGrace = const Duration(seconds: 5);

        final tasks = newService();
        final dispatched = await tasks.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        final settled = await tasks.wait(dispatched.id);

        expect(settled.status, 'succeeded');
        expect(settled.summary, 'All done.');
      },
    );
  });

  group('the settle windows (issue #169)', () {
    test('an idle outcome-less session settles the task ended_prematurely '
        'after the window (issue #673: never a fake succeeded)', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch(); // 200 without an outcome, not active, forever.
      settleIdleWindow = const Duration(milliseconds: 30);

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'orphaned work',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);

      // Issue #673, scenario 4: the turn ended without an outcome — the
      // agent stopped before finishing. That is NOT a success: the honest
      // `ended_prematurely` shape, never `succeeded` + a reasoning fragment.
      expect(task.status, 'ended_prematurely');
      expect(task.summary, contains('without reporting an outcome'));
      expect(task.summary, contains('re-dispatch the same task'));
      // The completion injection carries the settle, as any completion.
      await until(
        () => backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
      );
    });

    test('an active session is never settled by the idle window', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'working',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The agent is mid-turn the whole time: idle-without-outcome is simply
      // a between-steps read, not a settled turn.
      backend.opencode.activeIds = {task.session};
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(task.isDone, isFalse);

      // The turn ending (active, then an outcome) settles it the normal way.
      backend.opencode.activeIds = {};
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => task.isDone);
      expect(task.status, 'succeeded');
    });

    test('a parked permission holds the idle settle', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      backend.opencode.pendingPermissionsResult = const [
        PermissionRequest(id: 'per_1', action: 'shell', resources: ['rm -rf']),
      ];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'awaiting approval',
        wait: false,
        callerSession: 'ses_caller',
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        task.isDone,
        isFalse,
        reason: 'a parked question is not a done turn',
      );

      // The human answers: the window restarts and the settle goes through.
      backend.opencode.pendingPermissionsResult = const [];
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => task.isDone);
      expect(task.status, 'succeeded');
    });

    test(
      'a missing session settles the task failed after the window',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        settleMissingWindow = const Duration(milliseconds: 30);

        final tasks = newService();
        final task = await tasks.spawn(
          task: 'gone work',
          wait: false,
          callerSession: 'ses_caller',
        );
        // The session is deleted (the orb died and the session went with it).
        backend.opencode.detailError = const OpencodeServiceError(
          404,
          'no such session',
        );
        await until(() => task.isDone);

        expect(task.status, 'failed');
        expect(task.summary, contains('no longer exists'));
      },
    );

    test('docker down (list unreadable) keeps a 404 non-conclusive: the task '
        'stays running, never settles failed (issue #276)', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleMissingWindow = const Duration(milliseconds: 30);

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'docker-down work',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The session read 404s (in flight), and docker is down: the orb list
      // cannot be read, so the live-upstream source yields `unknown` — one
      // fact, one conclusion. The 404 is the host fallback, not proof the
      // session is gone.
      backend.opencode.detailError = const OpencodeServiceError(
        404,
        'no such session',
      );
      orbs.listError = const DockerUnavailableError('docker daemon down');
      // Several polls well past the missing window: a conclusive 404 would
      // have settled `failed` by now; `unknown` must never count.
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(
        task.isDone,
        isFalse,
        reason:
            'a docker-down (unknown) 404 settled the task `failed` while '
            'the work still ran (issue #276)',
      );
      expect(task.status, 'running');

      // Docker recovers and the turn ends for real: the task settles on its
      // genuine outcome, proving the window was paused — not lost — while
      // the list was unreadable.
      orbs.listError = null;
      backend.opencode.detailError = null;
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => task.isDone);
      expect(task.status, 'succeeded');
    });

    test('a transient service error never settles the task', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      settleMissingWindow = const Duration(milliseconds: 30);

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'blip work',
        wait: false,
        callerSession: 'ses_caller',
      );
      // A transport failure (status 0) is not a missing session: no settle,
      // however long it lasts.
      backend.opencode.detailError = const OpencodeServiceError(
        0,
        'SocketException',
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(task.isDone, isFalse);

      // The service recovers: the task settles on its real outcome.
      backend.opencode.detailError = null;
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => task.isDone);
      expect(task.status, 'succeeded');
    });

    test(
      'a settled zombie is persisted and stops the watcher spinning',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        settleIdleWindow = const Duration(milliseconds: 30);

        final tasks = newService();
        final task = await tasks.spawn(
          task: 'zombie work',
          wait: false,
          callerSession: 'ses_caller',
        );
        await until(() => task.isDone);

        final decoded = jsonDecode(tasksFile.readAsStringSync());
        expect(decoded[0]['status'], 'ended_prematurely');
        expect(decoded[0]['completed'], isNotNull);
      },
    );
  });

  // The premature-settle fix (issue #673): the watcher must not settle a
  // task while its orb's turn is genuinely in-flight. The in-flight-step
  // check (the newest non-compaction history row is an assistant message
  // without a `completed` timestamp) holds the task back whatever the active
  // list says; the persisted-error settle carries the real failure; the
  // stalled valve unblocks an orphaned stream; and the resume re-arm
  // re-notifies a settled task whose orb goes active again.
  group('the premature settle (issue #673)', () {
    /// An assistant message mid-step: no `completed` timestamp (the step is
    /// streaming, or waiting out a scheduled retry).
    SessionMessage midStep([String id = 'a1']) =>
        SessionMessage(id: id, role: 'assistant', text: 'Let me look…');

    /// An assistant message whose step completed.
    SessionMessage doneStep([String id = 'a1']) => SessionMessage(
      id: id,
      role: 'assistant',
      text: 'All done.',
      completed: 100,
    );

    test('a mid-turn session (incomplete step, idle, no outcome) does NOT '
        'settle — the task stays running (the regression pin)', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      settleStalledWindow = const Duration(seconds: 30);
      // The session is NOT in the active list (the active list dropped it
      // mid-generation — the premature-settle bug) and reports no outcome,
      // but its history ends on an INCOMPLETE assistant step: the turn is
      // mid-step, whatever the active list says.
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
        midStep(),
      ];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'mid-turn work',
        wait: false,
        callerSession: 'ses_caller',
      );
      // Several polls well past the idle window: the old code settled
      // `succeeded` + a reasoning fragment here; the in-flight check must
      // hold the task back.
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(
        task.isDone,
        isFalse,
        reason:
            'a mid-turn session settled while the agent was still working '
            '(issue #673): the incomplete step must hold the task back',
      );
      expect(task.status, 'running');

      // The turn completes and ends for real: the task settles the normal
      // way — the hold was a pause, not a permanent block.
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
        doneStep(),
      ];
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => task.isDone);
      expect(task.status, 'succeeded');
    });

    test('a mid-step turn with a persisted error settles failed with the '
        'REAL error — never a fake succeeded + fragment', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      // The turn died with a persisted error (scenario 2): opencode writes
      // the exhausted retry's error or the abort onto the message row — the
      // evidence from the t670 orb session (`finish: "error"`,
      // `{"type":"aborted","message":"Step interrupted"}`).
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
        const SessionMessage(
          id: 'a1',
          role: 'assistant',
          text: 'Let me look…',
          error: StructuredError(type: 'aborted', message: 'Step interrupted'),
        ),
      ];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'aborted work',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);

      expect(
        task.status,
        'failed',
        reason:
            'a turn that died with a persisted error must settle the real '
            'failure, not a fake succeeded + reasoning fragment '
            '(issue #673, scenario 2)',
      );
      expect(task.summary, contains('aborted'));
      expect(task.summary, contains('Step interrupted'));
      expect(task.summary, isNot(contains('succeeded')));
      // The completion injection carries the real failure, as any settle.
      await until(
        () => backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
      );
    });

    test('an orphaned stream (incomplete step past the stalled window) '
        'settles the dedicated stalled status', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      // The stalled valve (scenario 3): the incomplete step stays incomplete
      // with no error persisted — the stream is orphaned. A short window so
      // the test does not wait ten minutes.
      settleStalledWindow = const Duration(milliseconds: 60);
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
        midStep(),
      ];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'orphaned stream',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);

      expect(
        task.status,
        'stalled',
        reason:
            'an orphaned stream must settle the dedicated stalled status, '
            'not hang the task running for the life of the bridge '
            '(issue #673, scenario 3)',
      );
      expect(task.summary, contains('orphaned'));
      expect(task.summary, contains('re-dispatch the same task'));
    });

    test('a mid-step turn that is merely SLOW (within the stalled window) '
        'is never settled stalled', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      // A long legitimate generation: the step stays incomplete, but well
      // inside the stalled window — the valve must not fire on it.
      settleStalledWindow = const Duration(seconds: 30);
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
        midStep(),
      ];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'slow generation',
        wait: false,
        callerSession: 'ses_caller',
      );
      // Several polls past the idle window, well inside the stalled one.
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(task.isDone, isFalse);
      expect(task.status, 'running');
    });

    test('a mid-retry step (scheduled provider retry) is mid-step, not an '
        'orphaned stream: the stalled valve does not fire on it', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      settleStalledWindow = const Duration(milliseconds: 60);
      // The step is waiting out a scheduled provider retry (issue #155's
      // `retry`): incomplete, no error, but the service will land the retry
      // — the valve must not mistake it for an orphaned stream.
      backend.opencode.messagesResult = [
        const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
        SessionMessage(
          id: 'a1',
          role: 'assistant',
          text: 'Let me look…',
          retry: MessageRetry(
            attempt: 1,
            at: DateTime.now()
                .add(const Duration(seconds: 30))
                .millisecondsSinceEpoch,
            error: const StructuredError(
              type: 'provider.rate-limit',
              message: 'Rate limit exceeded',
              status: 429,
            ),
          ),
        ),
      ];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'retried step',
        wait: false,
        callerSession: 'ses_caller',
      );
      // Several polls past both windows: the retry is scheduled, the step
      // is mid-step — neither the idle window nor the stalled valve may
      // settle it.
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(task.isDone, isFalse);
      expect(task.status, 'running');
    });

    test(
      'a resumed session (active again after the settle) re-arms the '
      'task and re-settles through the push gate (issue #673, second gap)',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        settleIdleWindow = const Duration(milliseconds: 30);
        settleResumeIdleWindow = const Duration(milliseconds: 30);
        // The task settles the honest premature-end shape first (the turn
        // ended without an outcome).
        backend.opencode.messagesResult = const [];

        final tasks = newService();
        final task = await tasks.spawn(
          task: 'resumed work',
          wait: false,
          callerSession: 'ses_caller',
        );
        await until(() => task.isDone);
        expect(task.status, 'ended_prematurely');
        expect(task.resumed, isFalse);

        // The operator resumes the orb: the session goes active again (a new
        // turn — resumed via orb_message, a steer, anything). The active fact
        // rides the service's active list (the composer folds it into the
        // detail read), so the test arms the list, not the detail's field.
        backend.opencode.activeIds = {'ses_task'};
        await until(() => task.resumed);

        // Re-armed: back to running, the resume marker stamped, the watcher's
        // surface re-entered.
        expect(task.isDone, isFalse);
        expect(task.status, 'running');
        expect(task.resumed, isTrue);
        expect(task.resumedAt, isNotNull);
        expect(task.summary, contains('went active again'));

        // The resumed turn finishes for real: the task settles again through
        // the same push gate (issue #352) — a fresh verification, not the old
        // settle's.
        backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
        backend.opencode.messagesResult = [
          const SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
          doneStep(),
        ];
        await until(() => task.isDone);

        expect(task.status, 'succeeded');
        expect(task.sha, _remoteTip);
        expect(task.results, ['branch: orb/a1b2c3 @ $_remoteTip']);
        // The re-arm is single-shot per burst: the record stays running until
        // the resumed turn settles (it did — above), and the resume window
        // cleared.
        expect(task.resumed, isTrue);
      },
    );

    test('a settled task whose session does NOT go active again is never '
        're-armed (the re-arm is not a permanent watch)', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      settleResumeIdleWindow = const Duration(milliseconds: 30);
      backend.opencode.messagesResult = const [];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'quiet work',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);
      expect(task.status, 'ended_prematurely');

      // The session stays idle (no new turn): several polls past the resume
      // window — the task must NOT be re-armed.
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(task.isDone, isTrue);
      expect(task.status, 'ended_prematurely');
      expect(task.resumed, isFalse);
    });

    test('a non-service error from the resume watch does not kill the '
        'watcher (issue #833): the settled branch survives the pass, the '
        'task stays watched, and the next pass retries', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      settleIdleWindow = const Duration(milliseconds: 30);
      settleResumeIdleWindow = const Duration(milliseconds: 30);
      backend.opencode.messagesResult = const [];

      final tasks = newService();
      final task = await tasks.spawn(
        task: 'crash-proof watch',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);
      expect(task.status, 'ended_prematurely');

      // The #833 crash shape, armed once: the resume watch's detail read
      // dies on a **non-service** error — the composite's
      // ConcurrentModificationError from a reconcile racing the read (the
      // exact error that killed the bridge child: the trace's
      // `_Map len:0`). _rearmIfResumed catches only OpencodeServiceError,
      // so this is not its kind — and _watch's settled branch guarded
      // neither it nor the delivery retry, while the watcher runs
      // `unawaited`: the error reached the zone's unhandled-error handler
      // and the isolate died (the lifecycle pass and the host boot with it).
      backend.opencode.detailErrorOnce = ConcurrentModificationError(
        'Concurrent modification during iteration: _Map len:0.',
      );
      // Count the reads from the arming on: every read past the first is a
      // pass the loop ran **after** the failure.
      backend.opencode.detailCalls = 0;

      // The operator resumes the orb: the session goes active again. The
      // first read after the arming dies on the crash; the watcher must
      // survive the pass and the next one retries — the task re-arms.
      backend.opencode.activeIds = {'ses_task'};

      // Red before the fix: the watcher died on the first erroring pass —
      // the re-arm never fired (the deadline below is the timeout), and the
      // crash leaked as an unhandled error in the test's zone.
      await until(() => task.resumed);

      // The watcher survived: the task re-armed on a pass after the
      // erroring one, and the loop kept polling past the crash (the reads
      // continued — the settled branch is guarded like the running one's).
      expect(task.isDone, isFalse);
      expect(task.status, 'running');
      expect(backend.opencode.detailCalls, greaterThanOrEqualTo(2));
    });
  });

  // The 404-conclusiveness agreement, task-service side (issue #277): the
  // shared contract drives the task service over every verdict scenario,
  // and its missing-read 404 answer must equal the module's derivation for
  // the same verdict. The service asks the module ([OrbTaskService
  // .upstreams] → [OrbUpstreamSource.verdict]) and reads the answer off the
  // module's [UpstreamVerdictAgreement.missingReadConclusive] — no local
  // switch remains in this class (issue #276 deleted it; this pins it
  // structurally, scenario by scenario).
  group('the 404-conclusiveness agreement (issue #277)', () {
    test('the source the service asks is the module, built from its orbs '
        '(not a parallel derivation)', () {
      // The constructor builds the live-upstream source from the service's
      // own orb service (the same `list` + `lastPassword` seams the
      // composites read) — the fact has a single home, and this is the
      // service's read of it.
      expect(service.upstreams, isA<LiveOrbUpstreams>());
    });

    runUpstreamAgreement(
      'the task service 404-conclusiveness answer (issue #277)',
      side: AgreementSide.missingReadConclusive,
      // The service's answer to the scenario's question, through its own
      // read path: a persisted `running` task on the scenario's orb (the
      // restart path — the constructor reloads and re-watches it, so no
      // spawn targeting is involved), the task's session 404ing through
      // the composite's host fallback, several polls well past the missing
      // window. Conclusive ⇒ the window settles `failed`; inconclusive ⇒
      // the task stays `running` (the window restarts once the orb is
      // routable again). That settle-or-not is the 404 answer.
      answer: (scenario) async {
        // The same two facts the module's real [LiveOrbUpstreams] reads:
        // the service's [upstreams] source is built from [orbs].
        orbs.listResult = scenario.records;
        orbs.passwordTable = scenario.passwords;
        orbs.listError = scenario.listError;
        // The task's session 404s on every read (the missing read).
        backend.opencode.detailError = const OpencodeServiceError(
          404,
          'no such session',
        );
        // The persisted `running` task on the scenario's orb (spec §8.3:
        // the tasks file survives the restart).
        tasksFile.writeAsStringSync(
          jsonEncode([
            {
              'id': 'task_contract',
              'orb': scenario.orbId,
              'project': 'prj_1',
              'orbName': 'n-${scenario.orbId}',
              'branch': 'orb/${scenario.orbId}',
              'session': 'ses_task',
              'caller': 'ses_caller',
              'task': 'do the thing',
              'created': 1000,
              'status': 'running',
              'summary': '',
              'results': <String>[],
            },
          ]),
        );
        settleMissingWindow = const Duration(milliseconds: 30);
        final tasks = newService();
        // Several polls (the poll interval is 5ms) well past the window: a
        // conclusive 404 has settled `failed` by now; an inconclusive one
        // must never count.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        final task = tasks.task('task_contract')!;
        return task.isDone && task.status == 'failed';
      },
    );
  });

  group(
    'the bounded task log (behavior change #2, ticket #449 finding #3)',
    () {
      const N = OrbTaskService.recentSettledPerProject;

      /// The planted records of one test's tasks.json (file order = the
      /// service's own order, newest first): the records the policy's persist
      /// then applies to.
      void plantFile(List<OrbTask> tasks) {
        tasksFile.writeAsStringSync(
          jsonEncode([for (final task in tasks) task.toJson()]),
        );
      }

      /// One settled record (the prune candidates): [id], created [created]
      /// (epoch millis — a larger value is a newer record), on orb [orb] of
      /// project [project].
      OrbTask settled(
        String id,
        int created, {
        String orb = 'a1b2c3',
        String project = 'prj_1',
        bool createdOrb = false,
        bool deliveryOwed = false,
        String status = 'succeeded',
        String? callerSession,
      }) => OrbTask(
        id: id,
        orb: orb,
        project: project,
        orbName: 'worker',
        branch: 'orb/$orb',
        session: 'ses_$id',
        createdOrb: createdOrb,
        task: 'the work of $id',
        created: created,
        status: status,
        summary: 'done',
        // A running record is not done (its completion is `null`): the
        // running/owed bucket reads the terminal fields, not the status word.
        completed: status == 'running' ? null : created + 1000,
        deliveryOwed: deliveryOwed,
        // An owed record owes its in-app injection to a caller.
        callerSession: callerSession ?? (deliveryOwed ? 'ses_caller' : null),
      );

      /// Force one persist through a fresh dispatch (the policy's application
      /// point): a plain dispatch on the scripted running orb — the same
      /// seams as [scriptDispatch], with the injection failing for the caller
      /// (a dead calling session), so a planted still-owed record stays owed
      /// through the test (the push fallback is not configured).
      Future<OrbTaskService> persistViaSpawn() async {
        backend.opencode.failingPrompts.add('ses_caller');
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        final fresh = newService();
        await fresh.spawn(
          task: 'the persistence trigger',
          wait: false,
          callerSession: 'ses_caller',
        );
        return fresh;
      }

      test(
        'running and delivery-owed tasks are kept regardless of age, and the '
        'old settled tail is pruned from the heap and tasks.json',
        () async {
          // Sixty settled prj_1 records (t000 newest) plus one old record the
          // liveness buckets must keep: settled but still delivery-owed (the
          // watcher's surface, [_owesWork] — the in-app retry keeps it alive).
          plantFile([
            for (var i = 0; i < 60; i++)
              settled('t${i.toString().padLeft(3, '0')}', 1000000 - i * 1000),
            settled('old_owed', 1, deliveryOwed: true),
          ]);
          final service = await persistViaSpawn();
          final kept = {for (final task in service.tasks) task.id};

          // Bucket (a): the old owed record stays, with its facts intact —
          expect(kept, contains('old_owed'));
          expect(service.task('old_owed')!.deliveryOwed, isTrue);

          // Bucket (c): the N most recent settled prj_1 records stay...
          expect(
            kept,
            containsAll(<String>[
              for (var i = 0; i < N; i++) 't${i.toString().padLeft(3, '0')}',
            ]),
          );
          // ...and the rest of the settled tail is gone from the heap —
          expect(
            kept,
            isNot(
              containsAll(<String>[
                for (var i = N; i < 60; i++) 't${i.toString().padLeft(3, '0')}',
              ]),
            ),
          );
          // and gone from tasks.json too (heap and disk carry the same bound —
          // the pruned tail is in neither).
          final json = (jsonDecode(tasksFile.readAsStringSync()) as List)
              .cast<Map<String, Object?>>()
              .map((row) => row['id'] as String)
              .toList();
          expect(
            json,
            isNot(
              containsAll(<String>[
                for (var i = N; i < 60; i++) 't${i.toString().padLeft(3, '0')}',
              ]),
            ),
          );
          expect(json, contains('old_owed'));
          expect(json.length, service.tasks.length);
        },
      );

      test(
        'the createdOrb record of a still-alive orb is kept past the recency '
        'window, and the same edge of a gone orb is pruned',
        () async {
          // Both the spawn orb and the edge's orb are live (the liveness fact
          // the policy reads — the edge's record alone would keep edgeOrb
          // alive; deadOrb is in no list at all). The edge's orb lives in
          // another project: the liveness read is over the whole list, while
          // the spawn's single-orb targeting stays unambiguous. Set before the
          // service is built: its startup read (the resume pass) caches the
          // list for the retention's liveness read before the spawn's persist
          // applies the policy.
          orbs.listResult = [
            _runningOrb(),
            _runningOrb(id: 'edgeOrb', name: 'edge', project: 'prj_edge'),
          ];
          plantFile([
            // Fifty-one settled prj_edge records (e000 newest) put both edges
            // outside the project's recency window: only the edge bucket can
            // keep them.
            for (var i = 0; i < 51; i++)
              settled(
                'e${i.toString().padLeft(3, '0')}',
                900000 - i * 1000,
                project: 'prj_edge',
              ),
            // The edge of a still-alive orb (kept — the spawn tree walks it).
            settled(
              'edge_alive',
              2,
              orb: 'edgeOrb',
              project: 'prj_edge',
              createdOrb: true,
              callerSession: 'ses_caller',
            ),
            // The edge of a gone orb (pruned — no bucket keeps it).
            settled(
              'edge_dead',
              1,
              orb: 'deadOrb',
              project: 'prj_edge',
              createdOrb: true,
            ),
          ]);
          backend.opencode.failingPrompts.add('ses_caller');
          scriptDispatch();
          final service = newService();
          await service.spawn(
            task: 'the persistence trigger',
            wait: false,
            callerSession: 'ses_caller',
          );
          final kept = {for (final task in service.tasks) task.id};

          // The live orb's edge survives the window (its project's 51 settled
          // records put it outside the 50 most recent — only the edge bucket
          // keeps it), and the spawn tree still resolves it.
          expect(kept, contains('edge_alive'));
          expect(
            await service.canControl(
              callerSession: 'ses_caller',
              orbId: 'edgeOrb',
            ),
            isTrue,
          );
          // The edge of a gone orb is in no bucket: pruned, heap and disk.
          expect(kept, isNot(contains('edge_dead')));
          final json = (jsonDecode(tasksFile.readAsStringSync()) as List)
              .cast<Map<String, Object?>>()
              .map((row) => row['id'] as String)
              .toList();
          expect(json, isNot(contains('edge_dead')));
          // The window itself still bounds the project's settled records.
          expect(kept, contains('e000'));
          expect(kept, isNot(contains('e050')));
        },
      );

      test(
        'a long-running task is kept by age alone (running records are exempt '
        'from the per-project window)',
        () async {
          // The runner orb lives in another project: the liveness read is over
          // the whole list, while the spawn's single-orb targeting stays
          // unambiguous. Set before the service is built: its startup read (the
          // resume pass) caches the list's ids for the retention's liveness
          // read before the spawn's persist applies the policy.
          orbs.listResult = [
            _runningOrb(),
            _runningOrb(id: 'runner', name: 'runner', project: 'prj_2'),
          ];
          plantFile([
            // Sixty settled prj_1 records plus an old task still running on a
            // live second orb (its own recency is far past the window).
            for (var i = 0; i < 60; i++)
              settled('t${i.toString().padLeft(3, '0')}', 1000000 - i * 1000),
            settled('old_running', 1, orb: 'runner', status: 'running'),
          ]);
          backend.opencode.failingPrompts.add('ses_caller');
          scriptDispatch();
          final service = newService();
          await service.spawn(
            task: 'the persistence trigger',
            wait: false,
            callerSession: 'ses_caller',
          );
          final kept = {for (final task in service.tasks) task.id};

          // Bucket (a): running is kept regardless of age and of its project's
          // settled tail — and the completion watcher still owes it (the
          // record's session is never scripted to settle, so it stays running
          // through the test).
          expect(kept, contains('old_running'));
          expect(service.task('old_running')!.status, 'running');
          // The settled tail of the same project is pruned around it.
          expect(kept, contains('t000'));
          expect(kept, isNot(contains('t059')));
        },
      );

      test('the bound survives a restart: a fresh service over the pruned file '
          'holds the pruned set', () async {
        plantFile([
          for (var i = 0; i < 60; i++)
            settled('t${i.toString().padLeft(3, '0')}', 1000000 - i * 1000),
        ]);
        final first = await persistViaSpawn();

        // The bridge restarts over the same file: the tail the persist
        // pruned is not reloaded (the file carries no more than the heap
        // does), and the bound is what the new service serves.
        final restarted = newService();
        expect(restarted.task('t059'), isNull);
        expect(restarted.task('t050'), isNull);
        expect(restarted.task('t049')!.status, 'succeeded');
        expect(restarted.tasks.length, first.tasks.length);
      });
    },
  );

  // ------------------------------------------------------------------------
  // Dead before completion (issue #496): a task whose orb's container died
  // before it settling settles the distinct `died` status (conclusive — no
  // missing window), carrying the last known state; a clean stop is not a
  // death; and the fleet-health read lists in-flight tasks with their
  // current container state.
  group('dead before completion (issue #496)', () {
    /// Script a plain in-flight dispatch on the running orb `a1b2c3`, then
    /// drop its session reads to 404 (the crashed orb's session is gone from
    /// the routable composite) — the shape the death gate must settle before
    /// the session path would (the 404 there is the host fallback,
    /// inconclusive, and would otherwise leave the task `running` forever).
    Future<OrbTask> dispatchThenCrash() async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The container dies: its session read now 404s.
      backend.opencode.detailError = const OpencodeServiceError(
        404,
        'no such session',
      );
      return task;
    }

    test('a crashed orb settles the task died, conclusive, with last known '
        'state', () async {
      final task = await dispatchThenCrash();
      // The raw container status is gone (crashed, no clean-stop marker).
      orbs.containerStateResult = 'exited';

      await until(() => task.isDone);

      expect(
        task.status,
        'died',
        reason:
            'a crashed orb is a distinct '
            'state, not `failed` (a reported failure) and not `running` '
            '(silence)',
      );
      expect(task.completed, isNotNull);
      // The last known state is carried in the summary and on the record.
      expect(task.summary, contains('died'));
      expect(task.summary, contains('exited'));
      expect(task.lastKnown, 'exited');
      expect(task.lastKnownAt, isNotNull);
      // The completion injection went out for the death, as for any settle.
      await until(
        () => backend.opencode.prompts.any((p) => p.$1 == 'ses_caller'),
      );
      expect(
        backend.opencode.prompts.firstWhere((p) => p.$1 == 'ses_caller').$2,
        contains('died'),
      );
    });

    test('a dead (killed) container also settles died', () async {
      final task = await dispatchThenCrash();
      orbs.containerStateResult = 'dead';
      await until(() => task.isDone);
      expect(task.status, 'died');
      expect(task.lastKnown, 'dead');
    });

    test('a clean stop (the stopped marker) is not a death: the task keeps '
        'running', () async {
      final task = await dispatchThenCrash();
      // The container is exited, but the stop marked it clean: the work
      // moved to the host, so this is not a dead-before-completion.
      orbs.containerStateResult = 'exited';
      orbs.stoppedMarkerResult = true;
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(
        task.isDone,
        isFalse,
        reason:
            'a clean stop is not a death — the task must not settle '
            '`died` (its work is preserved on the host)',
      );
      expect(task.status, 'running');
    });

    test('a crashed orb settles died even though the 404 path would hold it '
        'running (the two paths are distinct)', () async {
      final task = await dispatchThenCrash();
      // The orb, now crashed (exited), is no longer routable, so the 404 the
      // session read produces is the host fallback — the missing window would
      // never count it and the task would sit `running` forever. The death
      // gate settles it at once, conclusive, with no window. `until` gives up
      // at 5 s — well under the 30 s missing window a conclusive-404 settle
      // would need — so settling within it proves the death gate did it, not
      // the window.
      orbs.containerStateResult = 'exited';
      await until(() => task.isDone);
      expect(task.status, 'died');
    });

    test('docker down (container state unreadable) is never a death: the '
        'task stays running', () async {
      final task = await dispatchThenCrash();
      // Docker is down: the container state cannot be read. The gate must
      // treat that as "cannot conclude", never "dead", and the task keeps
      // running (the 404 is the inconclusive host fallback).
      orbs.containerStateError = const DockerUnavailableError('daemon down');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(task.isDone, isFalse);
      expect(task.status, 'running');

      // Docker recovers and the orb is truly crashed: the death settles.
      orbs.containerStateError = null;
      orbs.containerStateResult = 'exited';
      await until(() => task.isDone);
      expect(task.status, 'died');
    });

    test('a running container never settles by the death gate', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      final task = await service.spawn(
        task: 'healthy work',
        wait: false,
        callerSession: 'ses_caller',
      );
      // The container is up the whole time; the task is never `died` by the
      // gate (it has no outcome to settle on either).
      orbs.containerStateResult = 'running';
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(task.status, 'running');
      expect(task.status, isNot('died'));

      // The turn ends normally: it settles on its outcome, not `died`.
      backend.opencode.detailError = null;
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      await until(() => task.isDone);
      expect(task.status, 'succeeded');
    });

    test(
      'the died status survives a restart (the record persists it)',
      () async {
        final task = await dispatchThenCrash();
        orbs.containerStateResult = 'exited';
        await until(() => task.isDone);
        expect(task.status, 'died');

        final restarted = newService();
        final reloaded = restarted.task(task.id);
        expect(reloaded, isNotNull);
        expect(reloaded!.status, 'died');
        expect(reloaded.lastKnown, 'exited');
        expect(reloaded.lastKnownAt, isNotNull);
      },
    );
  });

  group('the fleet-health read (issue #496)', () {
    test('lists the in-flight task with its running state', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      orbs.containerStateResult = 'running';

      final rows = await service.fleet();

      expect(rows, hasLength(1));
      expect(rows.single.task.id, task.id);
      expect(rows.single.task.status, 'running');
      expect(rows.single.state, 'running');
    });

    test(
      'settles and surfaces a crashed task as died with state dead',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        // The container crashes before the task settles.
        backend.opencode.detailError = const OpencodeServiceError(
          404,
          'no such session',
        );
        orbs.containerStateResult = 'exited';

        final rows = await service.fleet();

        // The death is settled (and surfaced) in the same read: the row is the
        // just-settled `died` record with `state: dead`.
        expect(rows, hasLength(1));
        expect(rows.single.task.id, task.id);
        expect(rows.single.task.status, 'died');
        expect(rows.single.state, 'dead');
        expect(rows.single.task.lastKnown, 'exited');
        // The task is now settled (no longer in flight).
        expect(task.isDone, isTrue);
        expect(task.status, 'died');
      },
    );

    test(
      'surfaces a clean stop as state stopped with the task still running',
      () async {
        orbs.listResult = [_runningOrb()];
        scriptDispatch();
        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        // A deliberate stop: the container is exited and the marker is set.
        orbs.containerStateResult = 'exited';
        orbs.stoppedMarkerResult = true;

        final rows = await service.fleet();

        expect(rows, hasLength(1));
        expect(rows.single.task.id, task.id);
        expect(
          rows.single.task.status,
          'running',
          reason: 'a clean stop is not a death — the task keeps running',
        );
        expect(rows.single.state, 'stopped');
      },
    );

    test('reports unknown when the container state cannot be read', () async {
      orbs.listResult = [_runningOrb()];
      scriptDispatch();
      await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      // Docker down: the state read fails; the row says `unknown` (no
      // conclusion), and the task stays running.
      orbs.containerStateError = const DockerUnavailableError('daemon down');

      final rows = await service.fleet();

      expect(rows, hasLength(1));
      expect(rows.single.state, 'unknown');
      expect(rows.single.task.status, 'running');
    });

    test('a settled task is not in the fleet (in-flight only)', () async {
      scriptCompletedTask(outcome: 'succeeded');
      final task = await service.spawn(
        task: 'done work',
        wait: true,
        callerSession: 'ses_caller',
      );
      expect(task.isDone, isTrue);

      final rows = await service.fleet();

      expect(rows, isEmpty);
    });
  });

  group('model availability (ticket #495)', () {
    test('a running orb serving the model is available (the probe reads '
        'the orb\'s own service, not the host\'s)', () async {
      orbs.listResult = [_runningOrb()];
      backend.opencode.listModelsResult = [
        const ModelOption(
          id: 'glm-4.7',
          providerId: 'zhipu',
          name: 'GLM 4.7',
          variants: ['high'],
        ),
      ];

      final verdict = await service.modelAvailability(
        'a1b2c3',
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      );

      expect(verdict.available, isTrue);
      expect(verdict.cause, isNull);
      expect(verdict.recovery, isNull);
      // The probe must query the orb's own service: the per-orb client is
      // built from the live-upstream descriptor (the orb's url and derived
      // password), never the host's registry (composite_service's
      // host-only listModels would silently report the host's models).
      expect(modelServiceArgs, (
        Uri.parse('http://127.0.0.1:9999'),
        'orb-secret',
      ));
    });

    test('an orb without a live service is not available (not running, '
        'no url, or no password line yet)', () async {
      // Stopped: the live-upstream gate yields no descriptor.
      orbs.listResult = [_stoppedOrb()];
      final stopped = await service.modelAvailability(
        'a1b2c3',
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      );
      expect(stopped.available, isFalse);
      expect(stopped.cause, contains('no live service'));
      expect(stopped.recovery, contains('wake the orb'));
      expect(modelServiceArgs, isNull);

      // No password line yet (still booting): also no descriptor.
      orbs.listResult = [_runningOrb()];
      orbs.passwordResult = null;
      final booting = await service.modelAvailability(
        'a1b2c3',
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      );
      expect(booting.available, isFalse);
      expect(booting.cause, contains('no live service'));
      expect(modelServiceArgs, isNull);
    });

    test('an unreadable orb registry is not available (the service is '
        'unreachable)', () async {
      orbs.listResult = [_runningOrb()];
      backend.opencode.listModelsError = const OpencodeServiceError(
        502,
        'bad gateway',
      );
      final verdict = await service.modelAvailability(
        'a1b2c3',
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      );
      expect(verdict.available, isFalse);
      expect(verdict.cause, contains('could not be read'));
      expect(verdict.recovery, contains('re-dispatch'));
      // The probe degraded to a value: it never threw.
      expect(modelServiceArgs, isNotNull);
    });

    test('a model the orb\'s registry does not serve is not available '
        '(the cause names the provider and the model)', () async {
      orbs.listResult = [_runningOrb()];
      backend.opencode.listModelsResult = [
        const ModelOption(
          id: 'qwen-3.8',
          providerId: 'amd',
          name: 'Qwen 3.8',
          variants: [],
        ),
      ];

      final verdict = await service.modelAvailability(
        'a1b2c3',
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      );

      expect(verdict.available, isFalse);
      expect(verdict.cause, contains("provider 'zhipu'"));
      expect(verdict.cause, contains("'glm-4.7'"));
      expect(verdict.recovery, contains('GET /api/model'));
    });

    test('a client the per-orb descriptor cannot build is not available '
        '(the factory failure degrades to a verdict)', () async {
      orbs.listResult = [_runningOrb()];
      final broken = newService(
        modelService: (url, password) =>
            throw const OpencodeServiceError(0, 'unreachable'),
      );
      try {
        final verdict = await broken.modelAvailability(
          'a1b2c3',
          const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
        );
        expect(verdict.available, isFalse);
        expect(verdict.cause, contains('could not be read'));
        expect(verdict.recovery, contains('re-dispatch'));
      } finally {
        broken.close();
      }
    });
  });

  group('the spawn-settle model failure (ticket #495)', () {
    test('a setModel failure settles model_unavailable with the probe\'s '
        'cause and recovery — the prompt is never dispatched', () async {
      orbs.listResult = [_runningOrb()];
      orbs.wakeResult = _runningOrb();
      scriptDispatch();
      backend.opencode.setModelError = const OpencodeServiceError(
        400,
        'the model was not found',
      );
      backend.opencode.listModelsResult = [
        const ModelOption(
          id: 'qwen-3.8',
          providerId: 'amd',
          name: 'Qwen 3.8',
          variants: [],
        ),
      ];

      final settled = await service.spawn(
        task: 'do the thing',
        model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(settled.status, 'model_unavailable');
      // The summary is the probe's cause plus its recovery path, both
      // naming the machine-distinguishable signal's human form.
      expect(settled.summary, contains("provider 'zhipu' has no route"));
      expect(settled.summary, contains("'glm-4.7'"));
      expect(settled.summary, contains('re-dispatch'));
      // The session WAS created (it stays idle on the orb's default model);
      // the prompt was not delivered onto it.
      expect(settled.session, 'ses_task');
      expect(settled.completed, isNotNull);
      expect(backend.opencode.prompts, isEmpty);
      expect(backend.opencode.landed, isEmpty);
      // The record is the persisted truth (a restarted bridge resumes it).
      expect(service.task(settled.id), same(settled));
      expect(
        (jsonDecode(tasksFile.readAsStringSync()) as List).where(
          (row) => row['id'] == settled.id,
        ),
        hasLength(1),
      );
    });

    test('a transient setModel failure (the registry serves the model) '
        'still settles model_unavailable — the dispatch can never run on '
        'the requested model', () async {
      orbs.listResult = [_runningOrb()];
      orbs.wakeResult = _runningOrb();
      scriptDispatch();
      backend.opencode.setModelError = const OpencodeServiceError(
        502,
        'bad gateway',
      );
      // The model IS in the orb's registry: the set failed transiently.
      backend.opencode.listModelsResult = [
        const ModelOption(
          id: 'glm-4.7',
          providerId: 'zhipu',
          name: 'GLM 4.7',
          variants: [],
        ),
      ];

      final settled = await service.spawn(
        task: 'do the thing',
        model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
        wait: false,
        callerSession: 'ses_caller',
      );

      expect(settled.status, 'model_unavailable');
      expect(settled.summary, contains('could not be applied'));
      expect(settled.summary, contains('re-dispatch'));
      expect(backend.opencode.prompts, isEmpty);
    });
  });

  group('the question-asked notification (issue #587)', () {
    test(
      'a form.created on a running task\'s session notifies the caller: the '
      'push deep-links to the orb session, the injection lands in the caller',
      () async {
        scriptDispatch();
        // The empty orb list takes the create path: the created orb carries
        // the record the task is addressed to.
        orbs.createResult = _runningOrb();
        notifyHolders[service]!.service = pushNotify(
          kinds: {NotifyKind.permissionAsked},
        );

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        expect(task.status, 'running');

        // The orb's agent asks a question: the task service's handleQuestion
        // (the route the composition root wires onto the hub's form.created
        // events) notifies the calling session.
        await service.handleQuestionAsked(
          session: task.session,
          question: 'Which branch should this land on?',
        );

        // The push: the orb asking, the question as the body, and the
        // deep-link pointing at the ORB's session (where the question panel
        // is), never the caller.
        expect(pushSender.sent, hasLength(1));
        final push = pushSender.sent.single;
        expect(push.title, 'Orb worker asking');
        expect(push.body, 'Which branch should this land on?');
        expect(push.link, 'opencodebridge://session/ses_task');

        // The injection: the question summary addressed to the caller,
        // telling it to answer in the orb's session.
        expect(
          backend.opencode.landed,
          contains((
            'ses_caller',
            'Orb worker is asking: Which branch should this land on? '
                '— answer in its session',
          )),
        );
      },
    );

    test('a form id rides the notification machine-readably (issue #726): the '
        'injection names the orb session and the form id so the caller can '
        'call orb_answer_question directly', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      notifyHolders[service]!.service = pushNotify(
        kinds: {NotifyKind.permissionAsked},
      );

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');

      // The question event carries the pending form's id (the route reads
      // it off the `form.created` payload — `data.form.id`).
      await service.handleQuestionAsked(
        session: task.session,
        formId: 'frm_42',
        question: 'Which branch should this land on?',
      );

      // The injection carries the machine-readable id block: the orb
      // session and the form id, in the exact key names the
      // `orb_answer_question` tool takes — the orchestrator can answer
      // directly instead of routing a human (issue #726).
      expect(
        backend.opencode.landed,
        contains((
          'ses_caller',
          'Orb worker is asking: Which branch should this land on? '
              '— answer in its session\n\n'
              '[orb question — answer with orb_answer_question]\n'
              'orb_session: ses_task\n'
              'form_id: frm_42',
        )),
      );
      // The push is unchanged (the deep-link already targets the orb's
      // session; the ids are the injection's addition).
      expect(pushSender.sent, hasLength(1));
    });

    test('a notification with no form id keeps the prose-only shape (issue '
        '#726: a trimmed payload names no ids)', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      notifyHolders[service]!.service = pushNotify(
        kinds: {NotifyKind.permissionAsked},
      );

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      await service.handleQuestionAsked(
        session: task.session,
        question: 'Which branch should this land on?',
      );

      // No id block: the message is exactly the prose summary.
      expect(
        backend.opencode.landed,
        contains((
          'ses_caller',
          'Orb worker is asking: Which branch should this land on? '
              '— answer in its session',
        )),
      );
    });

    test('a session with no running task notifies nobody (a manual session '
        'owes no notification)', () async {
      wirePush(service);

      await service.handleQuestionAsked(
        session: 'ses_manual',
        question: 'Which branch should this land on?',
      );

      expect(pushSender.sent, isEmpty);
      expect(backend.opencode.prompts, isEmpty);
      expect(backend.opencode.landed, isEmpty);
    });

    test('a settled task owes no question notification (the completion '
        'already delivered)', () async {
      scriptCompletedTask();
      wirePush(service);

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => task.isDone);
      pushSender.sent.clear();
      backend.opencode.landed.clear();

      await service.handleQuestionAsked(
        session: task.session,
        question: 'stale event after the settle',
      );

      expect(pushSender.sent, isEmpty);
      expect(backend.opencode.landed, isEmpty);
    });

    test('a failing push and a failing injection are both best-effort: the '
        'caller never breaks the question event', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      // The caller is dead (a dead session rejects the prompt) …
      backend.opencode.failingPrompts.add('ses_caller');
      // … and the push sender refuses every delivery.
      final refusing = _RefusingNotify();
      notifyHolders[service]!.service = refusing;

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');
      // The dispatch's own prompt (onto the orb session) is not the test's
      // subject: the fake records it — clear it.
      backend.opencode.landed.clear();
      backend.opencode.prompts.clear();

      // The question event completes without throwing on either failure.
      await service.handleQuestionAsked(
        session: task.session,
        question: 'Which branch should this land on?',
      );

      // The injection was attempted (and failed — the caller is dead): the
      // notification is dropped, the task keeps running.
      expect(backend.opencode.prompts.map((p) => p.$1), contains('ses_caller'));
      expect(backend.opencode.landed, isEmpty);
      expect(task.isDone, isFalse);
    });
  });

  group('the question route (issue #587)', () {
    test(
      'a form.created on a running task\'s session notifies the caller — the '
      'event → task-lookup → caller-notification path',
      () async {
        scriptDispatch();
        orbs.createResult = _runningOrb();
        notifyHolders[service]!.service = pushNotify(
          kinds: {NotifyKind.permissionAsked},
        );
        await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The hub fans the frame out to the route (the composition root
        // wires it on the hub at start): the write is the whole path. The
        // frame carries the form id (`form_1` — the route reads it off
        // `data.form.id`, issue #726).
        final route = OrbQuestionRoute(() => service);
        await route.write(
          _formCreatedFrame(
            fields: [
              {
                'title': 'Branch',
                'description': 'Which branch should this land on?',
              },
            ],
          ),
        );

        // The push: the orb asking, the question as the body, and the
        // deep-link on the ORB's session (where the question panel is),
        // never the caller.
        expect(pushSender.sent, hasLength(1));
        final push = pushSender.sent.single;
        expect(push.title, 'Orb worker asking');
        expect(push.body, 'Which branch should this land on?');
        expect(push.link, 'opencodebridge://session/ses_task');

        // The injection into the calling session — with the machine-readable
        // id block (issue #726): the orb session and the form id, in the key
        // names `orb_answer_question` takes.
        expect(
          backend.opencode.landed,
          contains((
            'ses_caller',
            'Orb worker is asking: Which branch should this land on? '
                '— answer in its session\n\n'
                '[orb question — answer with orb_answer_question]\n'
                'orb_session: ses_task\n'
                'form_id: form_1',
          )),
        );
      },
    );

    test(
      'a form.created with no fields still notifies (the generic summary)',
      () async {
        scriptDispatch();
        orbs.createResult = _runningOrb();
        notifyHolders[service]!.service = pushNotify(
          kinds: {NotifyKind.permissionAsked},
        );
        await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The fixture-style frame: no `fields` and no `title` (the existing
        // fixtures carry `{'form': {'sessionID': ...}}` only) — the
        // notification still fires, the question summarised. The frame still
        // carries the form id (`form_1`), so the id block rides (issue
        // #726): the summary is generic, the ids are not.
        final route = OrbQuestionRoute(() => service);
        await route.write(_formCreatedFrame(titled: false));

        expect(pushSender.sent, hasLength(1));
        expect(pushSender.sent.single.body, 'a question');
        expect(
          backend.opencode.landed.any(
            (p) =>
                p.$1 == 'ses_caller' &&
                p.$2.contains('form_id: form_1') &&
                p.$2.contains('orb_session: ses_task'),
          ),
          isTrue,
        );
      },
    );

    test(
      'a websearch.provider form never notifies (issue #662: the internal '
      'websearch provider-choice form is the service\'s own business)',
      () async {
        scriptDispatch();
        orbs.createResult = _runningOrb();
        notifyHolders[service]!.service = pushNotify(
          kinds: {NotifyKind.permissionAsked},
        );
        await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        // The dispatch's own prompt (onto the orb session) is not the test's
        // subject: the fake records it — clear it.
        backend.opencode.landed.clear();
        backend.opencode.prompts.clear();

        // The real shape from the live reproduction (issue #654's orb,
        // 2026-12-14): the agent's websearch call (no default provider
        // configured) emitted a form.created with
        // `metadata.kind: "websearch.provider"` — the fields carry the
        // websearch question, but the kind is not the agent's question tool.
        final route = OrbQuestionRoute(() => service);
        await route.write(
          _formCreatedFrame(
            kind: 'websearch.provider',
            fields: [
              {
                'title': 'Web search',
                'description':
                    'Allow OpenCode to search the web for up-to-date '
                    'information?',
              },
            ],
          ),
        );

        expect(pushSender.sent, isEmpty);
        expect(backend.opencode.prompts, isEmpty);
        expect(backend.opencode.landed, isEmpty);
      },
    );

    test('an mcp-elicitation form never notifies (issue #662: the MCP '
        'elicitation prompt is the service\'s own business)', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      notifyHolders[service]!.service = pushNotify(
        kinds: {NotifyKind.permissionAsked},
      );
      await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      backend.opencode.landed.clear();
      backend.opencode.prompts.clear();

      final route = OrbQuestionRoute(() => service);
      await route.write(
        _formCreatedFrame(
          kind: 'mcp-elicitation',
          fields: [
            {
              'title': 'Elicitation',
              'description': 'The MCP server asks for an input.',
            },
          ],
        ),
      );

      expect(pushSender.sent, isEmpty);
      expect(backend.opencode.prompts, isEmpty);
      expect(backend.opencode.landed, isEmpty);
    });

    test('a form without metadata never notifies (issue #662: the defensive '
        'guard — an unknown form owes no caller notification)', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      notifyHolders[service]!.service = pushNotify(
        kinds: {NotifyKind.permissionAsked},
      );
      await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      backend.opencode.landed.clear();
      backend.opencode.prompts.clear();

      // No `metadata` at all: the guard drops it (only an explicit
      // `metadata.kind == "question"` notifies).
      final route = OrbQuestionRoute(() => service);
      await route.write(_formCreatedFrame(kind: null));

      expect(pushSender.sent, isEmpty);
      expect(backend.opencode.prompts, isEmpty);
      expect(backend.opencode.landed, isEmpty);
    });

    test('a non-form event never reaches the task service', () async {
      var looked = 0;
      final route = OrbQuestionRoute(() {
        looked++;
        return service;
      });

      await route.write(
        jsonEncode({
          'id': 'evt_2',
          'created': 301,
          'type': 'message.part.updated',
          'data': {'sessionID': 'ses_task'},
        }),
      );

      expect(looked, 0);
      expect(pushSender.sent, isEmpty);
      expect(backend.opencode.prompts, isEmpty);
    });

    test('the task service is read lazily: null at event time is a no-op, the '
        're-armed instance is picked up', () async {
      // Not armed yet (the backend had not resolved at start — the
      // completion watcher's re-arm builds the task service later): the
      // event is dropped without touching anything.
      OrbTaskService? armed;
      final route = OrbQuestionRoute(() => armed);
      await route.write(_formCreatedFrame());
      expect(pushSender.sent, isEmpty);
      expect(backend.opencode.prompts, isEmpty);

      // The re-arm builds the task service: the next event reads it live
      // (a direct reference would have missed it for the bridge's life).
      scriptDispatch();
      orbs.createResult = _runningOrb();
      notifyHolders[service]!.service = pushNotify(
        kinds: {NotifyKind.permissionAsked},
      );
      armed = service;
      await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      await route.write(_formCreatedFrame());

      expect(pushSender.sent, hasLength(1));
      expect(
        backend.opencode.landed.any(
          (p) =>
              p.$1 == 'ses_caller' &&
              p.$2.contains('form_id: form_1') &&
              p.$2.contains('orb_session: ses_task'),
        ),
        isTrue,
      );
    });
  });

  // Issue #672 (the extension's symmetrical direction): the orb's mid-task
  // notify — handleNotify injects the message into the CALLING session (the
  // one that dispatched the task via orb_spawn), the handleQuestionAsked
  // mechanism, while the orb continues its run.
  group('the orb notify (issue #672)', () {
    test('a notify on a running task injects the message into the calling '
        'session (the orb continues its run)', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');
      // The dispatch's own prompt (onto the orb session) is not the test's
      // subject: the fake records it — clear it.
      backend.opencode.landed.clear();
      backend.opencode.prompts.clear();

      // The orb's agent flags something mid-task: the notify rides the
      // orb's task identity (the task's session) and lands in the caller.
      final outcome = await service.handleNotify(
        session: task.session,
        message: 'the commit is done but the push failed',
      );

      expect(outcome, OrbNotifyOutcome.delivered);
      expect(
        backend.opencode.landed,
        contains((
          'ses_caller',
          'Orb worker reports: the commit is done but the push failed',
        )),
      );
      // The task keeps running (the notify does not end the run).
      expect(task.isDone, isFalse);
    });

    test('a session with no running task owes no notification (a manual '
        'session — the question path\'s early return)', () async {
      final outcome = await service.handleNotify(
        session: 'ses_manual',
        message: 'flagging something',
      );

      expect(outcome, OrbNotifyOutcome.notOwed);
      expect(backend.opencode.prompts, isEmpty);
      expect(backend.opencode.landed, isEmpty);
    });

    test(
      'a settled task owes no notify (the completion already delivered)',
      () async {
        scriptCompletedTask();

        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        await until(() => task.isDone);
        backend.opencode.landed.clear();
        backend.opencode.prompts.clear();

        final outcome = await service.handleNotify(
          session: task.session,
          message: 'stale notify after the settle',
        );

        expect(outcome, OrbNotifyOutcome.notOwed);
        expect(backend.opencode.landed, isEmpty);
      },
    );

    test('a failing injection is best-effort: the notification is dropped, '
        'the task keeps running', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      // The caller is dead (a dead session rejects the prompt) — the same
      // seam the question-asked best-effort test uses.
      backend.opencode.failingPrompts.add('ses_caller');

      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');
      backend.opencode.landed.clear();
      backend.opencode.prompts.clear();

      // The notify completes without throwing on the failure: the
      // notification is dropped, the task keeps running.
      final outcome = await service.handleNotify(
        session: task.session,
        message: 'flagging something',
      );

      expect(outcome, OrbNotifyOutcome.injectionFailed);
      // The injection was attempted (and failed — the caller is dead).
      expect(backend.opencode.prompts.map((p) => p.$1), contains('ses_caller'));
      expect(backend.opencode.landed, isEmpty);
      expect(task.isDone, isFalse);
    });
  });

  // Issue #726: the orb-session discovery read — the sessions of the
  // caller's orbs (spawn-tree-scoped for an agent, unrestricted for the
  // human), so orb_message / orb_answer_question can target one by name.
  group('the orb-session discovery read (issue #726)', () {
    Session orbSessionRow(String id, String orbId, {bool active = false}) =>
        Session(
          id: id,
          title: 'orb session',
          project: const SessionProject(id: 'prj_orb', name: 'orb'),
          created: 200,
          location: '/workspace',
          active: active,
          orb: orbId,
        );

    test('the human (no caller) sees every orb\'s sessions', () async {
      backend.rows = [
        _callerRow,
        orbSessionRow('ses_task', 'a1b2c3', active: true),
        orbSessionRow('ses_other', 'x9y8z7'),
      ];
      orbs.listResult = [
        _runningOrb(id: 'a1b2c3', name: 'worker'),
        _runningOrb(id: 'x9y8z7', name: 'helper'),
      ];

      final rows = await service.orbSessions();

      expect(rows, hasLength(2));
      final bySession = {for (final r in rows) r.session: r};
      expect(bySession['ses_task']!.orb, 'a1b2c3');
      expect(bySession['ses_task']!.orbName, 'worker');
      expect(bySession['ses_task']!.active, isTrue);
      expect(bySession['ses_other']!.orb, 'x9y8z7');
      expect(bySession['ses_other']!.orbName, 'helper');
      expect(bySession['ses_other']!.active, isFalse);
    });

    test('an agent sees only the sessions of its own spawn tree', () async {
      // The caller created orb a1b2c3 (the spawn-tree edge); x9y8z7 belongs
      // to someone else.
      scriptDispatch();
      orbs.createResult = _runningOrb();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');
      backend.rows = [
        _callerRow,
        orbSessionRow(task.session, 'a1b2c3'),
        orbSessionRow('ses_foreign', 'x9y8z7'),
      ];
      orbs.listResult = [
        _runningOrb(id: 'a1b2c3', name: 'worker'),
        _runningOrb(id: 'x9y8z7', name: 'foreign'),
      ];

      final rows = await service.orbSessions(callerSession: 'ses_caller');

      expect(rows, hasLength(1));
      expect(rows.single.session, task.session);
      expect(rows.single.orb, 'a1b2c3');
    });

    test(
      'a session with no orb stamp (a host session) is never listed',
      () async {
        backend.rows = [_callerRow];
        orbs.listResult = [_runningOrb()];

        final rows = await service.orbSessions();

        expect(rows, isEmpty);
      },
    );

    test('an unreadable orb list degrades the names, never the rows', () async {
      backend.rows = [_callerRow, orbSessionRow('ses_task', 'a1b2c3')];
      orbs.listError = const DockerUnavailableError('docker down');

      final rows = await service.orbSessions();

      expect(rows, hasLength(1));
      expect(rows.single.session, 'ses_task');
      expect(rows.single.orb, 'a1b2c3');
      expect(rows.single.orbName, isNull);
    });
  });

  // Issue #757: the spawn atomicity and the orphan adoption — a spawn that
  // fails after it created its orb must not leave the created orb without a
  // record (the record IS the spawn tree's edge; an unrecorded created
  // container is an orphan every `canControl` walk refuses forever), and a
  // spawn onto an existing orb with no creating record ADOPTS it.
  group('spawn atomicity and orphan adoption (issue #757)', () {
    test('a spawn whose create fails settles a failed record — the attempt\'s '
        'durable fact, carrying no orb edge (issue #841, closing #757\'s '
        'gap)', () async {
      orbs.listResult = const [];
      // The create itself fails (a boot error): the service-level atomicity
      // test pins that the container the failed create made is cleaned up.
      // The spawn propagates the failure untouched — and the pre-record
      // window (issue #841) settles a best-effort failed record: the
      // attempt's durable fact (the incident's EMFILE shape escaped with no
      // record at all — only the #798 catch-all 500), carrying no orb edge:
      // no orphan to fabricate, the record names no orb.
      orbs.createError = const OrbBootError(
        'orb757',
        'the orb container exited during boot',
        [],
      );
      scriptDispatch();

      await expectLater(
        service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(isA<OrbBootError>()),
      );

      expect(service.tasks, hasLength(1));
      final settled = service.tasks.single;
      expect(settled.status, 'failed');
      expect(settled.orb, isEmpty, reason: 'no edge is fabricated');
      expect(settled.createdOrb, isFalse);
      expect(settled.summary, contains('the orb container exited during boot'));
      expect(
        await service.canControl(callerSession: 'ses_caller', orbId: 'orb757'),
        isFalse,
      );
    });

    test('a spawn whose session create fails records the created orb as '
        'failed too (the whole post-create window)', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(id: 'orb757', name: 'do-it');
      // The container exists, the session create on it fails — the same
      // window, one step further in.
      orbs.sessionError = const OpencodeServiceError(502, 'orb unreachable');
      scriptDispatch();

      await expectLater(
        service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(isA<OpencodeServiceError>()),
      );

      expect(service.tasks.where((t) => t.status == 'running'), isEmpty);
      final edges = service.tasks.where((t) => t.orb == 'orb757').toList();
      expect(edges, hasLength(1));
      expect(edges.single.status, 'failed');
      expect(edges.single.createdOrb, isTrue);
      expect(
        await service.canControl(callerSession: 'ses_caller', orbId: 'orb757'),
        isTrue,
      );
    });

    test('a spawn onto a woken orphan whose session create fails leaves a '
        'failed adoption record (issue #798)', () async {
      // The wake path: the orb already exists with no creating record, and
      // the post-wake session create fails — the failed record must still
      // carry the creating edge, so canControl answers true for the caller.
      orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];
      orbs.sessionError = const OpencodeServiceError(502, 'orb unreachable');
      scriptDispatch();

      await expectLater(
        service.spawn(
          task: 'do the thing',
          orb: 'do-it',
          wait: false,
          callerSession: 'ses_caller',
        ),
        throwsA(isA<OpencodeServiceError>()),
      );

      final edges = service.tasks.where((t) => t.orb == 'orb757').toList();
      expect(edges, hasLength(1));
      expect(edges.single.status, 'failed');
      expect(edges.single.createdOrb, isTrue);
      expect(
        await service.canControl(callerSession: 'ses_caller', orbId: 'orb757'),
        isTrue,
      );
    });

    test(
      'a spawn onto an orphan container adopts it — canControl answers '
      'true for the adopting caller and false for an unrelated session',
      () async {
        // The orphan state: the orb exists (a container survived a failed
        // spawn, or was created outside the spawn path) and NO durable record
        // carries a creating edge into it.
        orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];
        scriptDispatch();

        // Before the spawn: the orb is outside every agent tree (the chain
        // ends at "human-created" — the #757 cascade).
        expect(
          await service.canControl(
            callerSession: 'ses_caller',
            orbId: 'orb757',
          ),
          isFalse,
        );

        final task = await service.spawn(
          task: 'do the thing',
          orb: 'do-it',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The spawn adopted it: the record carries the creating edge.
        expect(task.createdOrb, isTrue);
        expect(
          await service.canControl(
            callerSession: 'ses_caller',
            orbId: 'orb757',
          ),
          isTrue,
        );
        expect(
          await service.canControl(
            callerSession: 'ses_intruder',
            orbId: 'orb757',
          ),
          isFalse,
        );
      },
    );

    test(
      'a second spawn onto the adopted orb does not duplicate the edge',
      () async {
        orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];
        scriptDispatch();

        await service.spawn(
          task: 'do the thing',
          orb: 'do-it',
          wait: false,
          callerSession: 'ses_caller',
        );
        // The adopting record exists; a second spawn (a different task, after
        // the first settled) must not fabricate a second edge.
        final first = service.tasks.single;
        backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
        await until(() => first.isDone);
        scriptDispatch();
        await service.spawn(
          task: 'another thing',
          orb: 'do-it',
          wait: false,
          callerSession: 'ses_caller',
        );

        final edges = service.tasks.where((t) => t.createdOrb).toList();
        expect(edges, hasLength(1), reason: 'the edge is written once');
        expect(edges.single.id, first.id);
        expect(
          await service.canControl(
            callerSession: 'ses_caller',
            orbId: 'orb757',
          ),
          isTrue,
        );
      },
    );

    test(
      'the adoption is not fabricated over an existing creating record',
      () async {
        // The orb was created by an earlier spawn (the edge exists): a later
        // spawn onto it records `createdOrb: false` — the edge is not
        // duplicated, and the original edge's caller keeps control.
        orbs.listResult = const [];
        orbs.createResult = _runningOrb(id: 'orb757', name: 'do-it');
        scriptDispatch();
        final first = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        expect(first.createdOrb, isTrue);
        backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
        await until(() => first.isDone);
        orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];
        scriptDispatch();
        final second = await service.spawn(
          task: 'another thing',
          orb: 'do-it',
          wait: false,
          callerSession: 'ses_caller',
        );
        expect(second.createdOrb, isFalse);
        expect(service.tasks.where((t) => t.createdOrb), hasLength(1));
      },
    );
  });

  // Issue #798: orb_message arms a task record for the session so the
  // watcher settles the turn and delivers its completion.
  group('armMessageTurn (issue #798)', () {
    test('an idle session with no record gets a record that settles and '
        'delivers', () async {
      orbs.listResult = [_runningOrb()];
      backend.opencode.detailOf = (id) => _detail(id, outcome: 'succeeded');
      backend.opencode.messagesResult = [
        const SessionMessage(
          id: 'm1',
          role: 'assistant',
          text: 'Follow-up done.',
        ),
      ];

      final armed = await service.armMessageTurn(
        orbId: 'a1b2c3',
        session: 'ses_task',
        text: 'follow up',
        callerSession: 'ses_caller',
      );

      expect(armed.session, 'ses_task');
      expect(armed.callerSession, 'ses_caller');
      expect(armed.createdOrb, isFalse);
      expect(service.tasks, hasLength(1));

      await until(() => armed.isDone);
      expect(armed.status, 'succeeded');
      expect(
        backend.opencode.landed.any(
          (prompt) =>
              prompt.$1 == 'ses_caller' &&
              prompt.$2.contains('Orb worker done'),
        ),
        isTrue,
      );
    });

    test(
      'a steer on a running task keeps the single record unchanged',
      () async {
        orbs.listResult = const [];
        orbs.createResult = _runningOrb();
        scriptDispatch();
        final spawned = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        final armed = await service.armMessageTurn(
          orbId: 'a1b2c3',
          session: spawned.session,
          text: 'steer',
          callerSession: 'ses_caller',
        );

        expect(armed.id, spawned.id);
        expect(armed.task, 'do the thing');
        expect(service.tasks, hasLength(1));
      },
    );

    test('a settled record re-arms in place and settles again', () async {
      scriptCompletedTask();
      final spawned = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      await until(() => spawned.isDone);
      final landedBefore = backend.opencode.landed.length;

      final armed = await service.armMessageTurn(
        orbId: 'a1b2c3',
        session: spawned.session,
        text: 'second turn',
        callerSession: 'ses_caller',
      );

      expect(armed.id, spawned.id);
      expect(armed.status, 'running');
      expect(armed.completed, isNull);
      expect(armed.resumed, isTrue);
      expect(armed.task, 'second turn');
      expect(service.tasks, hasLength(1));

      await until(() => armed.isDone);
      expect(armed.status, 'succeeded');
      expect(backend.opencode.landed.length, greaterThan(landedBefore));
    });
  });

  // Issue #757: the discovery agreement — the orb-session discovery read
  // must not miss a running orb's dispatched session when the live-upstream
  // pass has not stamped it (the resolver's two-branch rule applied to the
  // discovery read's orb filtering).
  group('the discovery agreement (issue #757)', () {
    test('a dispatched session of a live orb is listed even without the '
        'live stamp', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(id: 'orb757', name: 'do-it');
      scriptDispatch();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');

      // The degraded window: the home list carries the caller but NOT the
      // orb's stamped session (the live-upstream pass dropped the rows
      // while the container is alive — the #757 disagreement).
      backend.rows = [_callerRow];
      orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];

      final rows = await service.orbSessions();

      expect(rows, hasLength(1));
      expect(rows.single.session, task.session);
      expect(rows.single.orb, 'orb757');
      expect(rows.single.orbName, 'do-it');
    });

    test(
      'the registry fallback does not duplicate a stamped session',
      () async {
        orbs.listResult = const [];
        orbs.createResult = _runningOrb(id: 'orb757', name: 'do-it');
        scriptDispatch();
        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );

        // The stamped pass carries the session (the healthy path): the
        // registry branch must add nothing.
        backend.rows = [
          _callerRow,
          Session(
            id: task.session,
            title: 'orb session',
            project: const SessionProject(id: 'prj_orb', name: 'orb'),
            created: 200,
            location: '/workspace',
            active: true,
            orb: 'orb757',
          ),
        ];
        orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];

        final rows = await service.orbSessions();

        expect(rows, hasLength(1));
        expect(rows.single.session, task.session);
        expect(
          rows.single.active,
          isTrue,
          reason:
              'the stamped row keeps its '
              'live facts',
        );
      },
    );

    test('the registry fallback never lists a session whose orb is not in '
        'the live list', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(id: 'orb757', name: 'do-it');
      scriptDispatch();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      // The orb is gone from the live list (deleted): its dispatched
      // session is not listed by the registry branch.
      backend.rows = [_callerRow];
      orbs.listResult = const [];

      final rows = await service.orbSessions();

      expect(rows, isEmpty);
      expect(task.session, isNotEmpty);
    });

    test('the agent scoping still applies to the registry rows', () async {
      orbs.listResult = const [];
      orbs.createResult = _runningOrb(id: 'orb757', name: 'do-it');
      scriptDispatch();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );

      // The degraded window again, but the caller is an unrelated session:
      // the registry row is scoped out by the same canControl.
      backend.rows = [_callerRow];
      orbs.listResult = [_runningOrb(id: 'orb757', name: 'do-it')];

      final rows = await service.orbSessions(callerSession: 'ses_intruder');

      expect(rows, isEmpty);
      expect(task.session, isNotEmpty);
    });
  });

  // Issue #726: the durable session → orb fallback — the task record carries
  // the pair the spawn recorded, so the message route resolves a running
  // orb's session even when the live list is blind (the registry-purge
  // symptom: the UI still shows the orb running).
  group('the durable session → orb fallback (issue #726)', () {
    test('a dispatched task\'s session resolves to its orb', () async {
      scriptDispatch();
      orbs.createResult = _runningOrb();
      final task = await service.spawn(
        task: 'do the thing',
        wait: false,
        callerSession: 'ses_caller',
      );
      expect(task.status, 'running');

      // The live list is blind (the degraded window dropped the orb's rows),
      // but the record answers.
      expect(service.orbOfSession(task.session), 'a1b2c3');
    });

    test(
      'a settled task\'s session still resolves (the resume window)',
      () async {
        scriptDispatch();
        orbs.createResult = _runningOrb();
        final task = await service.spawn(
          task: 'do the thing',
          wait: false,
          callerSession: 'ses_caller',
        );
        // Settle it (the #726 symptom arrives right after a settle).
        await service.handleQuestionAsked(
          session: task.session,
          question: 'ignored',
        );

        expect(service.orbOfSession(task.session), 'a1b2c3');
      },
    );

    test('an unknown session resolves to nothing', () {
      expect(service.orbOfSession('ses_gone'), isNull);
      expect(service.orbOfSession(''), isNull);
    });
  });

  // Issue #841 (closing #757's gap): the spawn's pre-record window — the
  // targeting runs before any record exists. A real failure there used to
  // escape to the #798 catch-all 500 with no durable fact of the attempt
  // (the EMFILE spawn failure the incident showed); it now settles a
  // best-effort `failed` record, then rethrows. The typed answers — the
  // caller's refusals, the ambiguity, the project refusal — stay
  // unrecorded: they are the answer the caller acts on.
  group('spawn pre-window failure settlement (issue #841, closing #757)', () {
    /// The persisted task rows, straight off tasks.json ([] when the file
    /// does not exist yet — nothing was ever persisted).
    List<Map<String, Object?>> readRows() {
      if (!tasksFile.existsSync()) return [];
      final rows = jsonDecode(tasksFile.readAsStringSync()) as List;
      return rows.cast<Map<String, Object?>>();
    }

    test('a non-typed throw in the window settles a failed record and '
        'rethrows', () async {
      // The list read dies (the incident's shape: EMFILE at the inherited
      // fd ceiling stops the spawn's docker reads).
      orbs.listError = StateError('the orb list read failed: EMFILE');

      await expectLater(
        service.spawn(task: 'do it', wait: false, callerSession: 'ses_caller'),
        throwsA(isA<StateError>()),
      );

      // The durable fact: a failed record, settled before any dispatch.
      final rows = readRows();
      expect(rows, hasLength(1));
      expect(rows.single['status'], 'failed');
      expect(
        rows.single['summary'],
        contains('the spawn failed before it dispatched the task'),
      );
      expect(rows.single['summary'], contains('EMFILE'));
      expect(rows.single['project'], 'prj_1');
      expect(rows.single['task'], 'do it');
      // The window never resolved a target orb: no orb, no creating edge.
      expect(rows.single['orb'], '');
      expect(rows.single.containsKey('createdOrb'), isFalse);
      // The image's toolchain rides the failure too (#354).
      expect(rows.single['toolchain'], OrbEmbedded.toolchain);
    });

    test('a typed refusal inside the window stays unrecorded', () async {
      // Two orbs in the project, no name given: the targeting answers
      // OrbAmbiguousError — the caller's typed answer, never a failed task.
      orbs.listResult = [
        _runningOrb(id: 'aaa111', name: 'first'),
        _runningOrb(id: 'bbb222', name: 'second'),
      ];

      await expectLater(
        service.spawn(task: 'do it', wait: false, callerSession: 'ses_caller'),
        throwsA(isA<OrbAmbiguousError>()),
      );

      expect(readRows(), isEmpty);
    });
  });
}

/// One `form.created` event frame as the hub fans it out: the session id
/// nested under `data.form` (the bridge-event decoder resolves it from
/// there), the questions in the form's `fields` (each field's `description`
/// is the question text, its `title` the short header), and the form kind in
/// `form.metadata.kind` — the `question` tool's forms carry `"question"`, the
/// service's internal forms their own kinds (issue #662).
String _formCreatedFrame({
  String session = 'ses_task',
  List<Map<String, Object?>> fields = const [],
  bool titled = true,
  String? kind = 'question',
}) {
  return jsonEncode({
    'id': 'evt_1',
    'created': 300,
    'type': 'form.created',
    'data': {
      'form': {
        'id': 'form_1',
        if (titled) 'title': 'Questions',
        'sessionID': session,
        'fields': fields,
        if (kind != null) 'metadata': {'kind': kind},
      },
    },
    'durable': {'aggregateID': session, 'seq': 7},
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
