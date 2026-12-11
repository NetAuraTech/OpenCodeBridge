// The AFK-on-Windows contract test (issue #548, spec #536 phase 2, user
// story #22): the full AFK workflow a real Windows host runs — repos arm
// through the Windows docker/orb stack, the ready gate evaluates, and AFK
// runs end in a PR — driven here through [FakeHostPlatformAdapter] on
// Linux (the spec's "developing on Linux is a first-class constraint",
// the orbs pattern of #547).
//
// The assertions the ticket owns:
//
//  - **the AFK app-owned state file resolves through the adapter's home**
//    (`afk.json` under the profile-shaped `C:\Users\…` home): the one
//    remaining Linux-shaped host fact in the AFK path (`$HOME` read by
//    `AfkStore`) now routes through the host-platform adapter — the arming
//    and ready-gate writes land under the adapter home, on any host OS;
//  - **repo arming works**: the arming diff ensures the armed repo's AFK
//    session in its own checkout and stores its id in that state file —
//    the same semantics the Linux host runs, no host fact in between;
//  - **the ready gate evaluates the same**: the admission poller reads
//    each armed repo's ready issues through its own repo's reader and
//    writes repo-scoped rows into the same adapter-home state file — the
//    gate's evaluation is platform-agnostic by construction;
//  - **an AFK run ends in a PR**: the run service's `pr-open` transition
//    records the PR number/URL on the row (the PR-ending step the run
//    service drives — its logic is platform-agnostic, so the contract
//    test asserts the row lands in the adapter-home store).
//
// The real-Windows leg is the `windows-latest` CI job (test + build) and
// the documented manual smoke (a Windows host with Docker Desktop: arm a
// repo, watch the gate admit, run to a PR); it stays pending (noted in
// the PR body). The orb-side Windows mounts (the arming path's docker
// invocations) are the #547 surface, asserted in
// `test/bridge/orb/orbs_windows_e2e_test.dart`.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/afk/model/afk_settings.dart';
import 'package:opencodebridge/bridge/afk/afk_component.dart';
import 'package:opencodebridge/bridge/afk/afk_ready_gate_poller.dart';
import 'package:opencodebridge/bridge/afk/afk_run_service.dart';
import 'package:opencodebridge/bridge/afk/afk_store.dart';
import 'package:opencodebridge/bridge/afk/github_reader.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/sessions/model/command.dart';

/// A scripted [OpencodeService] for the arming leg: it records the session
/// create and answers create/probe/projects from scripted state (the same
/// shape the component tests use).
class _FakeOpencode implements OpencodeService {
  _FakeOpencode(this.checkout);

  /// The repo's checkout directory (the session's home).
  final String checkout;

  int createdCount = 0;
  String? createDirectory;
  final Set<String> present = {};

  @override
  Future<List<OpencodeProject>> projects() async => const [
    OpencodeProject(id: 'p1', name: 'proj', canonical: '/resolved/checkout'),
  ];

  @override
  Future<OpencodeSession> createSessionInDirectory(
    String directory, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) async {
    createdCount++;
    createDirectory = directory;
    final id = 'ses_afk_$createdCount';
    present.add(id);
    return OpencodeSession(
      id: id,
      title: 'AFK',
      projectId: 'p1',
      created: createdCount,
      location: directory,
    );
  }

  @override
  Future<OpencodeSession> probe(String id) async {
    if (!present.contains(id)) {
      throw const OpencodeServiceError(404, 'no such session');
    }
    return OpencodeSession(
      id: id,
      title: 'AFK',
      projectId: 'p1',
      created: 0,
      location: checkout,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'not in the AFK Windows fake: ${invocation.memberName}',
  );
}

/// A scripted [GitHubReader]: the ready issues the gate admits, and the PR
/// the run's terminal state reads. No `gh` process — the reader contract is
/// the seam (the real `gh` invocation is platform-neutral argv).
class _FakeReader implements GitHubReader {
  _FakeReader(this.repo)
    : pr = PrInfo(
        number: 41,
        url: 'https://github.com/$repo/pull/41',
        state: 'OPEN',
      );

  final String repo;

  /// The ready issues this repo's tracker carries (the gate's entry).
  final List<ReadyIssue> ready = const [
    ReadyIssue(number: 7, title: 'Add a README'),
  ];

  /// The PR this repo's runs end in (the run's `pr-open` confirmation).
  final PrInfo pr;

  /// The agent's last comment (the terminal narration rides it; `null` —
  /// the default — models "no comment yet").
  IssueComment? lastComment;

  @override
  Future<List<ReadyIssue>> listReadyIssues() async => List.of(ready);

  @override
  Future<String> readIssueState(int issueNumber) async => 'OPEN';

  @override
  Future<IssueComment?> readLastComment(int issueNumber) async => lastComment;

  @override
  Future<bool> hasLabel(int issueNumber, String label) async => true;

  @override
  Future<PrInfo?> readPr(int prNumber) async => pr;

  @override
  Future<void> addLabel(int issueNumber, String label) async {}

  @override
  Future<void> addComment(int issueNumber, String body) async {}
}

/// The event publisher's recording stand-in (the ready-admission events
/// ride it; the tests assert on them). The payload is the verbatim
/// `bridgeEvent` JSON the emitter hands the publisher.
class _RecordingEvents implements EventPublisher {
  final List<Map<String, Object?>> payloads = [];

  @override
  void emit(String rawPayload) =>
      payloads.add(jsonDecode(rawPayload) as Map<String, Object?>);
}

void main() {
  late Directory root;
  late FakeHostPlatformAdapter adapter;
  late Directory checkout;
  late _FakeOpencode service;
  late SessionsRepository backend;
  late AfkStore store;
  late AfkComponent component;

  /// The profile-shaped home the fake adapter reports (the Windows user
  /// profile — `USERPROFILE` on the real host). The AFK state file's path
  /// resolves off it on any host OS.
  ///
  /// The fixture is per host OS (issue #596's Windows leg): on a POSIX host
  /// the literal `C:\Users\tester` is one creatable directory NAME (dart:io
  /// splits paths on `/` only); on a real Windows host it is an absolute path
  /// at the drive root, which only an elevated process may create — so there
  /// the same `Users\tester` profile shape hangs off the temp dir. The
  /// backslash join — the Windows home fact the store routes — holds on both.
  late String profile;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ocb548-afk-windows');
    profile = Platform.isWindows
        ? '${root.path}\\Users\\tester'
        : r'C:\Users\tester';
    adapter = FakeHostPlatformAdapter(home: profile);
    checkout = Directory('${root.path}/checkout')..createSync();
    service = _FakeOpencode(checkout.path);
    backend = SessionsRepository(
      service: service,
      orderStore: _InMemoryOrderStore(),
    );
    // The store on the ADAPTER's home: the one host fact the AFK path used
    // to read off `$HOME` (issue #548) — the arming and the ready gate
    // write here.
    store = AfkStore(host: adapter);
    component = AfkComponent(
      backend: backend,
      store: store,
      // The checkout resolution is injected (the identity-based default is
      // covered by the component tests against real git checkouts; this
      // test focuses on the host-fact routing).
      directoryOf: (_, _) async => checkout.path,
    );
  });

  tearDown(() async {
    if (root.existsSync()) root.deleteSync(recursive: true);
    // The profile-shaped state file the arming tests write: on a POSIX host
    // the backslash-joined path is ONE literal file NAME under the cwd
    // (dart:io splits paths on `/` only, so no directory segments exist); on
    // a Windows host the profile hangs off the temp dir and the whole tree
    // goes with it. Delete the exact file the store wrote, and the profile
    // directory when some other write did create one.
    if (store.file.existsSync()) store.file.deleteSync();
    final literal = Directory(profile);
    if (literal.existsSync()) literal.deleteSync(recursive: true);
  });

  test('the AFK state file resolves through the adapter home — the Windows '
      'profile keeps the app-owned shape', () {
    expect(
      AfkStore.host(adapter).path,
      '$profile\\.config\\opencodebridge\\afk.json',
      reason:
          'the arming path\'s state file hangs off the host-platform '
          'adapter\'s home (the Windows user profile), joined with the '
          'backslash separator, not off \$HOME',
    );
    expect(store.file.path, AfkStore.host(adapter).path);
  });

  test('repo arming works on a Windows-shaped host: the armed repo\'s AFK '
      'session is ensured in its own checkout and its id lands in the '
      'adapter-home state file', () async {
    component.updateSettings(
      const AfkSettings(armedRepos: {'o/r'}, parallelOrbs: 5, model: ''),
    );
    final id = await component.ensureSession('o/r');
    expect(id, 'ses_afk_1', reason: 'the arming creates the session');
    expect(service.createDirectory, checkout.path);
    expect(
      AfkStore(host: adapter).sessionIdFor('o/r'),
      'ses_afk_1',
      reason: 'the stored id is written under the adapter home',
    );
    // The spawn gate reads the attribution off the same store (the cap is
    // host-wide; the gate itself carries no host fact).
    expect(component.spawnGate()!.isAfk('ses_afk_1'), isTrue);
  });

  test('the ready gate evaluates on a Windows-shaped host: the armed '
      'repo\'s ready issue is admitted through its own repo\'s reader and '
      'the row lands in the adapter-home state file', () async {
    final events = _RecordingEvents();
    final reader = _FakeReader('o/r');
    // A fresh, isolated store: this test asserts the GATE's own admission
    // (the poller writes it; no run service is attached — the run's state
    // stays `idle`).
    final gateStore = AfkStore(file: File('${root.path}/gate-afk.json'));
    final poller = AfkReadyGatePoller(
      store: gateStore,
      armedRepos: () => component.settings.armedRepos,
      repoDirectories: () async => {'o/r': checkout.path},
      readerFor: (repo, directory) => reader,
      emitEvent: events,
    );
    component.updateSettings(
      const AfkSettings(armedRepos: {'o/r'}, parallelOrbs: 5, model: ''),
    );
    await poller.pollOnce();

    final run = gateStore.runFor('o/r', 7);
    expect(
      run,
      isNotNull,
      reason: 'the admission lands in the adapter-home store',
    );
    expect(run!.title, 'Add a README');
    expect(run.state, 'idle');
    expect(events.payloads.single['type'], 'afk.ready_admitted');
    // The re-read: a second pass admits nothing (no duplicates).
    await poller.pollOnce();
    expect(events.payloads, hasLength(1));
  });

  test('an AFK run ends in a PR on a Windows-shaped host: the pr-open '
      'transition records the PR on the adapter-home row', () async {
    // A dispatched run of repo o/r: the run's terminal narration (`PR
    // opened: <url>`) rides the repo's own reader's last comment, and the
    // `pr-open` transition confirms the PR through the same reader and
    // records its number and URL — the PR-ending step, platform-agnostic
    // logic, landing in the adapter-home store.
    await store.addRun('o/r', 7, 'Add a README');
    await store.updateRun(
      const AfkRun(
        ownerRepo: 'o/r',
        issueNumber: 7,
        title: 'Add a README',
        state: 'dispatched',
      ),
    );
    final reader = _FakeReader('o/r');
    reader.lastComment = IssueComment(
      id: 'IC_1',
      body: 'PR opened: https://github.com/o/r/pull/41',
    );
    final service2 = AfkRunService(
      repoDirectories: () async => {'o/r': checkout.path},
      readerFor: (repo, directory) => reader,
      store: store,
      sessions: _NullAfkSessions(),
      emitEvent: _RecordingEvents(),
      isArmed: (repo) => true,
      liveness: (repo) async =>
          const AfkLiveness(afkOrbsInFlight: 1, sessionActive: true),
    );
    await service2.pollOnce();
    final run = AfkStore(host: adapter).runFor('o/r', 7)!;
    expect(
      run.state,
      'pr-open',
      reason: 'the PR-ending transition ran (platform-agnostic logic)',
    );
    expect(run.prNumber, 41);
    expect(run.prUrl, 'https://github.com/o/r/pull/41');
  });
}

/// The run service's session port for the PR step: the run is already
/// dispatched, so the pass needs no session operations (only the PR read).
class _NullAfkSessions implements AfkSessionPort {
  @override
  Future<String?> sessionId(String repo) async => null;

  @override
  Future<void> prompt(String repo, String text) async {}

  @override
  Future<bool> waitIdle(String repo, {Duration? timeout}) async => true;
}

class _InMemoryOrderStore implements SessionOrderStore {
  @override
  File get file => throw StateError('in-memory store has no file');

  @override
  Map<String, num> load() => const {};

  @override
  Future<void> set(String id, num position) async {}

  @override
  Future<void> clear(String id) async {}
}
