import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_upstreams.dart';
import 'package:opencodebridge/bridge/sessions/composite_service.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

import '../core/opencode/read_contract.dart';
import '../orb/orb_upstream_contract.dart';

import 'cancel_contract.dart';

/// A scripted [OpencodeService] for the composite tests: mutable state, call
/// records, and an optional scripted failure on [listSessions].
class FakeService implements OpencodeService {
  FakeService({
    List<OpencodeSession>? sessions,
    Map<String, String>? names,
    Set<String>? active,
    List<SessionMessage>? messages,
    this.listError,
    this.cancelServesRoute = true,
  }) : sessions = sessions ?? [],
       names = names ?? {},
       active = active ?? {},
       messages = messages ?? const [];

  List<OpencodeSession> sessions;
  Map<String, String> names;
  Set<String> active;

  /// When set, [listSessions] throws it (a degraded orb / a dead host).
  Object? listError;

  /// When false, [cancelTurn] refuses with the typed [CancelUnsupportedError]
  /// (the service has no interrupt route) instead of cancelling (issue #160).
  /// Mutable so one service can be re-tested after it "restarts upgraded".
  bool cancelServesRoute;

  final List<String> detailCalls = [];
  final List<String> messageCalls = [];
  final List<String> cancelled = [];
  final List<String> deleted = [];
  final List<String> forked = [];
  final List<String> probeCalls = [];
  final List<SessionMessage> messages;
  var projectsCalls = 0;
  var createCalls = 0;
  var createInCalls = 0;

  /// The `permissions` the last create call was asked to carry (spec #420:
  /// the create forwards them to the host).
  List<Map<String, Object?>>? createPermissions;

  /// The ids [sessionPermissions] was asked for (the routing observation).
  final List<String> sessionPermissionsCalls = [];
  var modelsCalls = 0;
  var agentsCalls = 0;
  var skillsCalls = 0;
  var commandsCalls = 0;
  var usageCalls = 0;

  /// How many times [dispose] was called (issue #841): the composite's
  /// replaced/dropped per-orb upstream services are closed — the counter
  /// is how a test observes the closure.
  var disposals = 0;

  @override
  void dispose() => disposals++;

  @override
  Future<List<OpencodeSession>> listSessions() async {
    final error = listError;
    if (error != null) throw error;
    return List.of(sessions);
  }

  @override
  Future<Map<String, String>> projectNames() async => Map.of(names);

  @override
  Future<Set<String>> activeSessionIds() async => Set.of(active);

  @override
  Future<bool> waitIdle(
    String id, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final active = await activeSessionIds();
    return !active.contains(id);
  }

  @override
  Future<List<OpencodeProject>> projects() async {
    projectsCalls++;
    return const [];
  }

  @override
  Future<OpencodeSession> createSession(
    String projectId, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) async {
    createCalls++;
    createPermissions = permissions;
    throw const OpencodeServiceError(500, 'not scripted');
  }

  @override
  Future<OpencodeSession> createSessionInDirectory(
    String directory, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) async {
    createInCalls++;
    createPermissions = permissions;
    throw const OpencodeServiceError(500, 'not scripted');
  }

  @override
  Future<void> deleteSession(String id) async {
    deleted.add(id);
    sessions.removeWhere((s) => s.id == id);
  }

  final List<(String, bool)> archived = [];

  @override
  Future<void> archive(String id, bool archived) async {
    this.archived.add((id, archived));
  }

  @override
  Future<SessionDetail> getDetail(String id) async {
    detailCalls.add(id);
    throw const OpencodeServiceError(404, 'no detail scripted');
  }

  /// The light identity read (issue #272): the session when the fake has it,
  /// a service 404 otherwise — the same 404 semantics the real services
  /// answer for an id they do not have.
  @override
  Future<OpencodeSession> probe(String id) async {
    probeCalls.add(id);
    for (final session in sessions) {
      if (session.id == id) return session;
    }
    throw const OpencodeServiceError(404, 'no such session');
  }

  /// The per-session permission rules read (spec #420): records the id it was
  /// asked for (the composite's routing observation) and answers an empty
  /// list — the composite test only observes which service was routed to.
  @override
  Future<List<Map<String, Object?>>> sessionPermissions(String id) async {
    sessionPermissionsCalls.add(id);
    return const [];
  }

  @override
  Future<String> fork(String id) async {
    forked.add(id);
    return 'fork_of_$id'; // NOT added to [sessions]: only the composite's
    // registration may route it.
  }

  // Everything below is a no-op pass-through (the composite tests only
  // observe which service was routed to).

  @override
  Future<List<SessionMessage>> getMessages(String id) async {
    messageCalls.add(id);
    return List.of(messages);
  }

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async => const MessagePage(messages: [], nextCursor: null);

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async {}

  @override
  Future<List<PermissionRequest>> pendingPermissions(String id) async =>
      const [];

  @override
  Future<void> replyPermission(
    String id,
    String requestID,
    PermissionReply reply,
  ) async {}

  @override
  Future<List<QuestionForm>> pendingQuestions(String id) async => const [];

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) async {}

  @override
  Future<void> dismissQuestion(String id, String formID) async {}

  @override
  Future<List<OpencodeCommand>> listCommands(String id) async {
    commandsCalls++;
    return const [];
  }

  @override
  Future<void> runCommand(String id, String name, String text) async {}

  @override
  Future<List<ModelOption>> listModels() async {
    modelsCalls++;
    return const [];
  }

  @override
  Future<ModelRef?> currentModel(String id) async => null;

  @override
  Future<void> setModel(String id, ModelRef model) async {}

  @override
  Future<List<AgentOption>> listAgents() async {
    agentsCalls++;
    return const [];
  }

  @override
  Future<void> setAgent(String id, String agentId) async {}

  @override
  Future<List<SkillOption>> listSkills(String id) async {
    skillsCalls++;
    return const [];
  }

  @override
  Future<void> activateSkill(String id, String skillId) async {}

  @override
  Future<void> compact(String id) async {}

  @override
  Future<void> undo(String id) async {}

  @override
  Future<void> redo(String id) async {}

  @override
  Future<void> cancelTurn(String id) async {
    if (!cancelServesRoute) {
      throw const CancelUnsupportedError('this service has no interrupt route');
    }
    cancelled.add(id);
  }

  @override
  Future<bool> canCancelTurn(String id) async => cancelServesRoute;

  @override
  Future<void> rename(String id, String title) async {}

  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async {
    if (read == OpencodeRead.usageLimits) usageCalls++;
    reads.add((read, sessionId));
    return '{"read":"${read.name}"'
        '${sessionId == null ? '' : ',"sessionID":"$sessionId"'}';
  }

  /// The (read, sessionId) pairs this fake was asked for (the shared read
  /// contract's routing observation: which member reached which service,
  /// and whether the per-session id was carried through).
  final List<(OpencodeRead, String?)> reads = [];

  @override
  Future<void> move(String id, String directory) async {}

  @override
  Future<String> generate(String id, String prompt) async => '';

  @override
  Future<List<String>> findFiles(String id, String query) async => const [];

  @override
  Future<String> connectIntegration(
    String integrationId,
    String methodId,
  ) async => '{}';

  @override
  Future<void> reload() async {}
}

/// A [FakeService] whose [listSessions] blocks exactly once — on its
/// [blockCall]-th call (1-based) — holding that call open on [gate] after
/// signalling through [entered]. The concurrency regression (issue #811)
/// uses it to hold a home-list read's merge-loop call open **mid-iteration**
/// of the composite's live upstream map, while a concurrent reconcile
/// mutates the map: the iterator the live code runs over the map would throw
/// [ConcurrentModificationError] when it resumes.
class _GatedListFake extends FakeService {
  _GatedListFake({
    required List<OpencodeSession> sessions,
    required this.blockCall,
  }) : super(sessions: sessions);

  /// The one [listSessions] call number that blocks (1-based).
  final int blockCall;

  /// The [listSessions] calls served so far (the block is one-shot: later
  /// calls pass straight through).
  int listCalls = 0;

  /// Completed when the blocking call starts — the test's rendezvous: the
  /// read has reached the iteration the reconcile is about to mutate.
  final Completer<void> entered = Completer();

  /// The block itself: completed by the test to release the call.
  final Completer<void> gate = Completer();

  @override
  Future<List<OpencodeSession>> listSessions() async {
    listCalls++;
    if (listCalls == blockCall) {
      entered.complete();
      await gate.future;
    }
    return super.listSessions();
  }
}

/// A [FakeService] whose [activeSessionIds] blocks exactly once — on its
/// [blockCall]-th call (1-based) — holding that call open on [gate] after
/// signalling through [entered]. The #833 crash-path regression uses it to
/// hold an [activeSessionIds] read's merge-loop call open **mid-iteration**
/// of the composite's live upstream map, while a concurrent reconcile (the
/// lifecycle pass's idle auto-stop — a stopped orb's upstream dropped)
/// mutates the map: the iterator the live code runs over the map would
/// throw [ConcurrentModificationError] when it resumes (the trace's
/// `_Map len:0`: the last orb's upstream dropped mid-read).
class _GatedActiveFake extends FakeService {
  _GatedActiveFake({
    required List<OpencodeSession> sessions,
    required Set<String> active,
    required this.blockCall,
  }) : super(sessions: sessions, active: active);

  /// The one [activeSessionIds] call number that blocks (1-based).
  final int blockCall;

  /// The [activeSessionIds] calls served so far (the block is one-shot:
  /// later calls pass straight through).
  int activeCalls = 0;

  /// Completed when the blocking call starts — the test's rendezvous: the
  /// read has reached the iteration the reconcile is about to mutate.
  final Completer<void> entered = Completer();

  /// The block itself: completed by the test to release the call.
  final Completer<void> gate = Completer();

  @override
  Future<Set<String>> activeSessionIds() async {
    activeCalls++;
    if (activeCalls == blockCall) {
      entered.complete();
      await gate.future;
    }
    return super.activeSessionIds();
  }
}

const hostSession = OpencodeSession(
  id: 'ses_host',
  title: 'host',
  projectId: 'p1',
  created: 100,
  location: '/host',
);

const orbSession = OpencodeSession(
  id: 'ses_orb',
  title: 'orb',
  projectId: 'p1',
  created: 200,
  location: '/orb',
);

// The second orb of the concurrency regression (issue #811): the spawn that
// lands mid-read, discovered by the reconcile racing the reader.
const orb2Session = OpencodeSession(
  id: 'ses_orb2',
  title: 'orb2',
  projectId: 'p1',
  created: 300,
  location: '/orb2',
);

// An archived session (issue #234): the flag rides the row, and the
// composite's orb-row rebuild must carry it through.
const archivedOrbSession = OpencodeSession(
  id: 'ses_orb_archived',
  title: 'orb archived',
  projectId: 'p1',
  created: 250,
  location: '/orb-arch',
  archived: true,
);
const archivedHostSession = OpencodeSession(
  id: 'ses_host_archived',
  title: 'host archived',
  projectId: 'p1',
  created: 260,
  location: '/host-arch',
  archived: true,
);

OrbRecord runningOrb(String id, {String url = 'http://127.0.0.1:41234'}) =>
    OrbRecord(
      id: id,
      name: 'n-$id',
      project: 'proj',
      branch: 'orb/$id',
      state: 'running',
      created: '2026-01-01T00:00:00Z',
      url: url,
    );

CompositeOpencodeService makeComposite({
  required FakeService host,
  Future<List<OrbRecord>> Function()? orbs,
  Future<String?> Function(String)? passwords,
  Map<String, FakeService>? upstreams,
}) {
  final upstreamMap = upstreams ?? const {};
  return CompositeOpencodeService(
    host: host,
    // The live-upstream module (issue #278) over the scripted seams: the
    // same list + password facts the composite used to take bare.
    upstreams: LiveOrbUpstreams(
      orbList: orbs ?? () async => const [],
      orbPassword: passwords ?? ((_) async => null),
    ),
    upstreamFactory: (baseUrl, password) {
      final fake = upstreamMap['$baseUrl|$password'];
      if (fake == null) {
        throw StateError('no scripted upstream for $baseUrl|$password');
      }
      return fake;
    },
  );
}

Future<void> swallow(Future<Object?> Function() call) async {
  try {
    await call();
  } catch (_) {}
}

void main() {
  group('CompositeOpencodeService.listSessions', () {
    test(
      'merges host + orb sessions; orb rows are stamped, host rows are not',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession]);
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );

        final all = await composite.listSessions();

        expect(all.map((s) => s.id), containsAll(['ses_host', 'ses_orb']));
        final orbRow = all.firstWhere((s) => s.id == 'ses_orb');
        expect(orbRow.orb, 'orb1');
        final hostRow = all.firstWhere((s) => s.id == 'ses_host');
        expect(hostRow.orb, isNull);
      },
    );

    test('an archived orb session keeps the flag through the rebuild; '
        'an archived host row passes through (issue #234)', () async {
      final host = FakeService(sessions: [hostSession, archivedHostSession]);
      final orb1 = FakeService(sessions: [orbSession, archivedOrbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );

      final all = await composite.listSessions();
      final byId = {for (final s in all) s.id: s};

      // The orb row rebuild must carry the flag (or the archived orb
      // session leaks into the home list as unarchived, research Q4).
      expect(byId['ses_orb_archived']!.archived, isTrue);
      expect(byId['ses_orb_archived']!.orb, 'orb1');
      // A non-archived orb row stays unarchived through the rebuild.
      expect(byId['ses_orb']!.archived, isFalse);
      // Host rows pass through unchanged, archived or not.
      expect(byId['ses_host_archived']!.archived, isTrue);
      expect(byId['ses_host_archived']!.orb, isNull);
      expect(byId['ses_host']!.archived, isFalse);
    });

    test('a stopped orb (no url) gets no upstream and no rows', () async {
      final host = FakeService(sessions: [hostSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [
          const OrbRecord(
            id: 'orb1',
            name: 'n',
            project: 'proj',
            branch: 'orb/orb1',
            state: 'stopped',
            created: '2026-01-01T00:00:00Z',
          ),
        ],
      );

      final all = await composite.listSessions();

      expect(all.map((s) => s.id), ['ses_host']);
    });

    test('a running orb without a password is skipped', () async {
      final host = FakeService(sessions: [hostSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        // No password: the orb is still booting.
      );

      final all = await composite.listSessions();

      expect(all.map((s) => s.id), ['ses_host']);
    });

    test('an orb-list failure degrades to host-only', () async {
      final host = FakeService(sessions: [hostSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => throw const DockerUnavailableError('docker is down'),
      );

      final all = await composite.listSessions();

      expect(all.map((s) => s.id), ['ses_host']);
    });

    test('a per-orb list failure is swallowed (degraded pass)', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(
        sessions: [orbSession],
        listError: const OpencodeServiceError(502, 'orb down'),
      );
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );

      final all = await composite.listSessions();

      expect(all.map((s) => s.id), ['ses_host']);
    });

    test('a host list failure propagates', () async {
      final host = FakeService(
        listError: const OpencodeServiceError(502, 'host down'),
      );
      final composite = makeComposite(host: host);

      await expectLater(
        composite.listSessions(),
        throwsA(isA<OpencodeServiceError>()),
      );
    });
  });

  // Issue #811: a concurrent orb-spawn burst reconciles the live upstream
  // map while a home-list read iterates it across awaits — the map iterator
  // throws ConcurrentModificationError, the read dies, and the sessions it
  // was merging are lost (the symptom the host task log recorded during the
  // spawn bursts). The readers snapshot the map before iterating (the fix
  // this test pins): a spawn mid-read rides the next refresh, and the read
  // answers from its snapshot.
  group('CompositeOpencodeService concurrent reconcile (issue #811)', () {
    test('a spawn-burst reconcile during a home-list read does not throw '
        'ConcurrentModificationError', () async {
      final host = FakeService(sessions: [hostSession]);
      final orbs = [runningOrb('orb1')];
      // orb1's listSessions call numbers: the prime pass's register (1),
      // the prime pass's merge loop (2), the racing read's register (3),
      // and the racing read's merge loop (4) — the fourth is the one held
      // open, mid-iteration of the live upstream map.
      final orb1 = _GatedListFake(sessions: [orbSession], blockCall: 4);
      final orb2 = FakeService(sessions: [orb2Session]);
      final composite = makeComposite(
        host: host,
        orbs: () async => orbs,
        passwords: (id) async => id == 'orb2' ? 'pw2' : 'pw1',
        upstreams: {
          'http://127.0.0.1:41234|pw1': orb1,
          'http://127.0.0.1:41235|pw2': orb2,
        },
      );
      await composite.listSessions(); // prime: upstreams + table wired.

      // The racing read: its refresh completes, then its merge loop opens
      // the iteration over the live map and blocks on orb1's held call.
      final read = composite.listSessions();
      await orb1.entered.future;

      // The spawn burst lands mid-read: the new orb passes the gate, and a
      // concurrent per-session op (the prompt's route) runs the reconcile
      // that adds it to the live map while the read still iterates it.
      orbs.add(runningOrb('orb2', url: 'http://127.0.0.1:41235'));
      await composite.prompt('ses_orb', 'burst');

      // Release the read: it resumes the iteration over the map the
      // reconcile just mutated — the snapshot (issue #811) carries it.
      orb1.gate.complete();
      final all = await read;

      // The read answers from its snapshot: the spawn's rows ride the next
      // refresh, and the read never threw ConcurrentModificationError.
      expect(all.map((s) => s.id), ['ses_host', 'ses_orb']);
      expect(all.firstWhere((s) => s.id == 'ses_orb').orb, 'orb1');

      // The next refresh discovers the spawn.
      final next = await composite.listSessions();
      expect(
        next.map((s) => s.id),
        containsAll(['ses_host', 'ses_orb', 'ses_orb2']),
      );
      expect(next.firstWhere((s) => s.id == 'ses_orb2').orb, 'orb2');
    });
  });

  // Issue #833's crash path: the task watcher's resume poll (the backend's
  // detailWithActive → activeSessionIds) died on a ConcurrentModificationError
  // when the lifecycle pass's idle auto-stop dropped the stopped orb's
  // upstream underneath the read (the trace's `_Map len:0`: the last orb's
  // upstream dropped mid-read). The readers snapshot the map before iterating
  // (the #811 fix — the ticket's trace predates that merge); #811's regression
  // above pins listSessions over the spawn shape. This pins the crash's own
  // reader — activeSessionIds — over the drop shape.
  group('CompositeOpencodeService concurrent reconcile — the #833 crash '
      'path', () {
    test('an orb dropped mid-read (idle auto-stop) does not throw '
        'ConcurrentModificationError in activeSessionIds', () async {
      final host = FakeService(active: {'ses_host_active'});
      final orbs = [runningOrb('orb1')];
      // orb1's activeSessionIds call numbers: the prime read's merge loop
      // (1) and the racing read's merge loop (2) — the second is the one
      // held open, mid-iteration of the live upstream map.
      final orb1 = _GatedActiveFake(
        sessions: [orbSession],
        active: {'ses_orb_active'},
        blockCall: 2,
      );
      final composite = makeComposite(
        host: host,
        orbs: () async => orbs,
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.activeSessionIds(); // prime: upstreams + table wired.

      // The racing read (the watcher's resume poll's shape): its refresh
      // completes, then its merge loop opens the iteration over the live
      // map and blocks on orb1's held call.
      final read = composite.activeSessionIds();
      await orb1.entered.future;

      // The idle auto-stop lands mid-read: the orb stops, and a concurrent
      // per-session op (the prompt's route) runs the reconcile that drops
      // the stopped orb's upstream while the read still iterates the map.
      orbs.clear();
      await composite.prompt('ses_orb', 'stop');

      // Release the read: it resumes the iteration over the map the
      // reconcile just emptied (len:0 — the trace's shape) — the snapshot
      // (#811/#833) carries it.
      orb1.gate.complete();
      final active = await read;

      // The read answers from its snapshot: the dropped orb's ids ride
      // through this pass, and the read never threw
      // ConcurrentModificationError.
      expect(active, {'ses_host_active', 'ses_orb_active'});

      // The drop took effect for the next pass: host-only.
      final next = await composite.activeSessionIds();
      expect(next, {'ses_host_active'});
    });
  });

  // The 404-conclusiveness agreement, composite side (issue #277): the
  // shared contract drives the composite over every verdict scenario, and
  // the composite's has-upstream answer must equal the module's
  // derivation for the same verdict — read off the module's live set,
  // never re-encoded in this class (issue #275 deleted the re-encoding;
  // this pins it structurally).
  group('the 404-conclusiveness agreement (issue #277)', () {
    runUpstreamAgreement(
      'the sessions composite has-upstream answer (issue #277)',
      side: AgreementSide.hasUpstream,
      // The composite's answer to the scenario's question, through its own
      // read path: built over the scenario's seams (the same
      // `orbList`/`orbPassword` facts the module reads), refreshed, and
      // read off its reconciled upstream set — an orb has an upstream here
      // exactly when the module's gate gave it one (spec §7.2: the
      // descriptor derivation and the reachability gate live in the module,
      // read, not re-encoded).
      answer: (scenario) async {
        final composite = CompositeOpencodeService(
          host: FakeService(sessions: [hostSession]),
          // The live-upstream module (issue #278) over the scenario's seams
          // (the same `orbList`/`orbPassword` facts the module reads).
          upstreams: LiveOrbUpstreams(
            orbList: scenario.orbList,
            orbPassword: scenario.orbPassword,
          ),
          // The factory serves a scripted upstream for whatever gate the
          // module passes (the composite asks the module for the set and
          // only ever builds clients for its members): one fake per
          // upstream, serving a session the row rebuild stamps with the
          // upstream's id. The answer below reads the stamp, so the
          // composite's own routing is what is observed — not a side
          // channel.
          upstreamFactory: (baseUrl, password) =>
              FakeService(sessions: [orbSession]),
        );
        final rows = await composite.listSessions();
        return rows.any((row) => row.orb == scenario.orbId);
      },
    );
  });

  group('CompositeOpencodeService.activeSessionIds', () {
    test('is the union across host + orbs', () async {
      final host = FakeService(active: {'ses_host_active'});
      final orb1 = FakeService(active: {'ses_orb_active'});
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );

      final active = await composite.activeSessionIds();

      expect(active, {'ses_host_active', 'ses_orb_active'});
    });
  });

  group('CompositeOpencodeService.projectNames', () {
    test('merges orb names, host wins on a shared id', () async {
      final host = FakeService(names: {'p1': 'host-name', 'p2': 'host-only'});
      final orb1 = FakeService(names: {'p1': 'orb-name', 'p3': 'orb-only'});
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );

      final names = await composite.projectNames();

      expect(names, {'p1': 'host-name', 'p2': 'host-only', 'p3': 'orb-only'});
    });
  });

  group('CompositeOpencodeService routing', () {
    test('a known orb session is routed to the orb service', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions(); // learn the table

      await swallow(() => composite.getDetail('ses_orb'));

      expect(orb1.detailCalls, ['ses_orb']);
      expect(host.detailCalls, isEmpty);
    });

    test('a host session is routed to the host service', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      await swallow(() => composite.getDetail('ses_host'));

      expect(host.detailCalls, ['ses_host']);
      expect(orb1.detailCalls, isEmpty);
    });

    test('sessionPermissions routes by owner (spec #420): a known orb session '
        'goes to the orb, a host session to the host', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions(); // learn the table

      expect(await composite.sessionPermissions('ses_orb'), isEmpty);
      expect(orb1.sessionPermissionsCalls, ['ses_orb']);
      expect(host.sessionPermissionsCalls, isEmpty);

      expect(await composite.sessionPermissions('ses_host'), isEmpty);
      expect(host.sessionPermissionsCalls, ['ses_host']);
      expect(orb1.sessionPermissionsCalls, ['ses_orb']);
    });

    test(
      'a retry-bearing orb session routes its message read to the same service '
      'that served the session (no host/orb split for a retried orb turn)',
      () async {
        // Issue #155: the orb's turn is mid-retry. The read of that session's
        // history must go to the same service that owned the session — never
        // split across host and orb.
        const retried = SessionMessage(
          id: 'msg_orb_retry',
          role: 'assistant',
          retry: MessageRetry(
            attempt: 2,
            at: 1794332643505,
            error: StructuredError(
              type: 'provider.rate-limit',
              message: 'HTTP 429',
            ),
          ),
        );
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession], messages: [retried]);
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        await composite.listSessions(); // learn the table

        // The session read already routed to the orb.
        await swallow(() => composite.getDetail('ses_orb'));
        expect(orb1.detailCalls, ['ses_orb']);
        expect(host.detailCalls, isEmpty);

        // The message read routes to the same orb service (not the host) and
        // carries the retry back.
        final messages = await composite.getMessages('ses_orb');
        expect(orb1.messageCalls, ['ses_orb']);
        expect(host.messageCalls, isEmpty);
        expect(messages, [retried]);
        expect(messages.single.retry, isNotNull);
      },
    );

    test(
      'a retry-bearing host session routes its message read to the host',
      () async {
        const retried = SessionMessage(
          id: 'msg_host_retry',
          role: 'assistant',
          retry: MessageRetry(
            attempt: 3,
            at: 1794332647492,
            error: StructuredError(
              type: 'provider.rate-limit',
              message: 'HTTP 429',
            ),
          ),
        );
        final host = FakeService(sessions: [hostSession], messages: [retried]);
        final orb1 = FakeService(sessions: [orbSession]);
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        await composite.listSessions();

        final messages = await composite.getMessages('ses_host');
        expect(host.messageCalls, ['ses_host']);
        expect(orb1.messageCalls, isEmpty);
        expect(messages, [retried]);
      },
    );

    test(
      'an unknown session id falls back to the host after a refresh',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final composite = makeComposite(host: host);

        await swallow(() => composite.getDetail('ses_unknown'));

        expect(host.detailCalls, ['ses_unknown']);
      },
    );

    test(
      'a session on a newly started orb routes after the on-miss refresh',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession]);
        final orbs = <OrbRecord>[]; // nothing running at first
        final composite = makeComposite(
          host: host,
          orbs: () async => orbs,
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );

        // Before the orb exists: the host is consulted.
        await swallow(() => composite.getDetail('ses_orb'));
        expect(host.detailCalls, ['ses_orb']);
        expect(orb1.detailCalls, isEmpty);

        // The orb starts: the next on-miss refresh discovers it.
        orbs.add(runningOrb('orb1'));
        await swallow(() => composite.getDetail('ses_orb'));
        expect(orb1.detailCalls, ['ses_orb']);
      },
    );

    test(
      'deleteSession routes to the orb and clears the table entry',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession]);
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        await composite.listSessions();

        await composite.deleteSession('ses_orb');

        expect(orb1.deleted, ['ses_orb']);
        // The fake dropped the session from its list: the entry must now fall
        // through to the host.
        await swallow(() => composite.getDetail('ses_orb'));
        expect(host.detailCalls, ['ses_orb']);
      },
    );

    test('a host deleteSession routes to the host', () async {
      final host = FakeService(sessions: [hostSession]);
      final composite = makeComposite(host: host);

      await composite.deleteSession('ses_host');

      expect(host.deleted, ['ses_host']);
    });

    test('archive routes to the owning orb (issue #234)', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession, archivedOrbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      await composite.archive('ses_orb_archived', true);

      expect(orb1.archived, [('ses_orb_archived', true)]);
      expect(host.archived, isEmpty);
    });

    test(
      'an archive of a host session routes to the host (issue #234)',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession]);
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        await composite.listSessions();

        await composite.archive('ses_host', false);

        expect(host.archived, [('ses_host', false)]);
        expect(orb1.archived, isEmpty);
      },
    );

    test('probe routes to the owning orb (issue #272)', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      final probed = await composite.probe('ses_orb');

      expect(probed.id, 'ses_orb');
      expect(orb1.probeCalls, ['ses_orb']);
      expect(host.probeCalls, isEmpty);
    });

    test('probe of a host session routes to the host (issue #272)', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      final probed = await composite.probe('ses_host');

      expect(probed.id, 'ses_host');
      expect(host.probeCalls, ['ses_host']);
      expect(orb1.probeCalls, isEmpty);
    });

    test('probe of an unknown id falls back to the host, whose 404 is the '
        'service 404 (issue #272)', () async {
      final host = FakeService(sessions: [hostSession]);
      final composite = makeComposite(host: host);

      await expectLater(
        composite.probe('ses_unknown'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            HttpStatus.notFound,
          ),
        ),
      );
      expect(host.probeCalls, ['ses_unknown']);
    });

    test('cancelTurn routes to the owning orb', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      await composite.cancelTurn('ses_orb');

      expect(orb1.cancelled, ['ses_orb']);
      expect(host.cancelled, isEmpty);
    });

    test('a host cancelTurn routes to the host', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      await composite.cancelTurn('ses_host');

      expect(host.cancelled, ['ses_host']);
      expect(orb1.cancelled, isEmpty);
    });

    test('fork registers the new id under the parent orb', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions();

      final newId = await composite.fork('ses_orb');

      expect(newId, 'fork_of_ses_orb');
      expect(orb1.forked, ['ses_orb']);
      // The child is NOT in the orb's list (the fake does not add it): only
      // the composite's registration may route it.
      await swallow(() => composite.getDetail('fork_of_ses_orb'));
      expect(orb1.detailCalls, ['fork_of_ses_orb']);
      expect(host.detailCalls, isEmpty);
    });

    test('a fork of a host session stays on the host', () async {
      final host = FakeService(sessions: [hostSession]);
      final composite = makeComposite(host: host);

      final newId = await composite.fork('ses_host');

      expect(newId, 'fork_of_ses_host');
      await swallow(() => composite.getDetail('fork_of_ses_host'));
      expect(host.detailCalls, ['fork_of_ses_host']);
    });

    test(
      'a password rotation replaces the upstream (new url|password key)',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1a = FakeService(sessions: [orbSession]);
        final orb1b = FakeService(sessions: [orbSession]);
        String password = 'pw1';
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => password,
          upstreams: {
            'http://127.0.0.1:41234|pw1': orb1a,
            'http://127.0.0.1:41234|pw2': orb1b,
          },
        );
        await composite.listSessions();
        expect(orb1a.sessions, [orbSession]); // first upstream wired up
        expect(orb1a.detailCalls, isEmpty);

        // The orb respawns: same port, new password (last log line wins).
        password = 'pw2';
        await swallow(() => composite.getDetail('ses_orb'));

        expect(orb1b.detailCalls, ['ses_orb']);
        expect(orb1a.detailCalls, isEmpty);
      },
    );

    test(
      'a stopped orb drops its upstream; its sessions route to the host',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession]);
        final orbs = [runningOrb('orb1')];
        final composite = makeComposite(
          host: host,
          orbs: () async => orbs,
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        await composite.listSessions();
        await swallow(() => composite.getDetail('ses_orb'));
        expect(orb1.detailCalls, ['ses_orb']);

        // The orb stops.
        orbs.clear();
        await swallow(() => composite.getDetail('ses_orb'));

        expect(host.detailCalls, ['ses_orb']);
      },
    );
  });

  group('CompositeOpencodeService host-only surface', () {
    test(
      'projects, creation, and the global registries go to the host',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final orb1 = FakeService(sessions: [orbSession]);
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        await composite.listSessions();

        await composite.projects();
        // The create forwards the `permissions` to the host (spec #420): the
        // composite passes them through, the host is the create target.
        const denials = [
          {
            'action': 'shell',
            'resource': 'git push --force *',
            'effect': 'deny',
          },
        ];
        await swallow(
          () => composite.createSession('p1', permissions: denials),
        );
        await swallow(
          () =>
              composite.createSessionInDirectory('/dir', permissions: denials),
        );
        await composite.listModels();
        await composite.listAgents();
        await composite.read(OpencodeRead.usageLimits);

        expect(host.projectsCalls, 1);
        expect(host.createCalls, 1);
        expect(host.createInCalls, 1);
        // Both creates forwarded the per-session permissions to the host.
        expect(host.createPermissions, denials);
        expect(orb1.createPermissions, isNull);
        expect(host.modelsCalls, 1);
        expect(host.agentsCalls, 1);
        expect(host.usageCalls, 1);
        expect(orb1.projectsCalls, 0);
        expect(orb1.createCalls, 0);
        expect(orb1.modelsCalls, 0);
      },
    );
  });

  group('CompositeOpencodeService registry routing (issue #610)', () {
    test('the command and skill registries route by session id: an orb '
        'session reads its orb project, a host session the host', () async {
      final host = FakeService(sessions: [hostSession]);
      final orb1 = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      await composite.listSessions(); // learn the table

      // The registries are per-session reads (the menu lists the OPEN
      // session's project), so they route like every other per-session
      // op — not unconditionally to the host.
      await composite.listCommands('ses_orb');
      await composite.listSkills('ses_orb');
      await composite.listCommands('ses_host');
      await composite.listSkills('ses_host');

      expect(orb1.commandsCalls, 1);
      expect(orb1.skillsCalls, 1);
      expect(host.commandsCalls, 1);
      expect(host.skillsCalls, 1);
    });
  });

  group('CompositeOpencodeService cancel (issue #160)', () {
    // The composite delegates `cancelTurn` through its routing table to the
    // owning service; for an unowned id that is the host. So the shared
    // contract runs against the composite by toggling the host's interrupt
    // route, proving the delegation carries the typed refusal unchanged.
    late FakeService host;
    late CompositeOpencodeService composite;

    setUp(() {
      host = FakeService(cancelServesRoute: true);
      composite = makeComposite(host: host);
    });

    runCancelContract(
      'delegation (shared contract)',
      reset: () {
        host.cancelled.clear();
        host.cancelServesRoute = true;
      },
      setInterruptRoute: (available) {
        host.cancelServesRoute = available;
      },
      service: () => composite,
    );
  });

  group('CompositeOpencodeService read (ticket #716)', () {
    // The shared JSON-passthrough contract (ticket #716) run against the
    // composite: its single `read` override replaces the ten delegations,
    // and the contract pins what the delegation must preserve — the member
    // is total over the family, and a per-session read carries its session
    // id through the routing table to the owning service.
    late FakeService host;
    late FakeService orb1;
    late CompositeOpencodeService composite;

    setUp(() {
      host = FakeService(sessions: [hostSession]);
      orb1 = FakeService(sessions: [orbSession]);
      composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
    });

    runReadContract(
      'delegation (shared contract)',
      reset: () {
        host.reads.clear();
        orb1.reads.clear();
      },
      service: () => composite,
    );

    test(
      'a per-session read routes through the table to the owning orb',
      () async {
        await composite.listSessions(); // learn the table

        for (final read in OpencodeRead.values.where((r) => r.perSession)) {
          await composite.read(read, sessionId: 'ses_orb');
        }

        // Every per-session read reached the orb's service — the same routing
        // the ten delegations it replaces had.
        expect(orb1.reads.map((e) => e.$1).toList(), [
          OpencodeRead.exportTranscript,
          OpencodeRead.fileDiffs,
          OpencodeRead.usageStatistics,
          OpencodeRead.projectWorktrees,
        ]);
        expect(host.reads, isEmpty);
        // The session id rode every call (the composite's `_route` answer is
        // the orb's, and the orb's answer carries the id back).
        expect(orb1.reads.map((e) => e.$2).toSet(), {'ses_orb'});
      },
    );

    test('a global read goes to the host without a session id', () async {
      await composite.listSessions(); // learn the table

      for (final read in OpencodeRead.values.where((r) => !r.perSession)) {
        await composite.read(read);
      }

      // The registries are identical across orbs (spec §7.4): the global
      // reads go to the host, session-id-less.
      expect(host.reads.map((e) => e.$1).toList(), [
        OpencodeRead.usageLimits,
        OpencodeRead.mcpServers,
        OpencodeRead.integrations,
        OpencodeRead.serviceInfo,
        OpencodeRead.pairing,
        OpencodeRead.plugins,
      ]);
      expect(host.reads.map((e) => e.$2).toSet(), {null});
      expect(orb1.reads, isEmpty);
    });
  });

  group('CompositeOpencodeService upstream disposal (issue #841)', () {
    test(
      'a replaced upstream (a respawned orb\'s new key) is closed',
      () async {
        final host = FakeService(sessions: [hostSession]);
        final oldUp = FakeService(sessions: [orbSession]);
        final newUp = FakeService(sessions: [orbSession]);
        var password = 'pw1';
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => password,
          upstreams: {
            'http://127.0.0.1:41234|pw1': oldUp,
            'http://127.0.0.1:41234|pw2': newUp,
          },
        );

        await composite.listSessions();
        expect(oldUp.disposals, 0, reason: 'the live upstream stays open');

        // A respawn mints a fresh password: the key changes, the upstream is
        // replaced — the old client must be closed, not leaked (its pooled
        // connection would otherwise hold file descriptors for the life of
        // the bridge).
        password = 'pw2';
        await composite.listSessions();
        expect(oldUp.disposals, 1, reason: 'the replaced upstream is closed');
        expect(newUp.disposals, 0);
        expect(host.disposals, 0, reason: 'the shared host is never closed');
      },
    );

    test('a dropped upstream (the orb stopped) is closed', () async {
      final host = FakeService(sessions: [hostSession]);
      final up = FakeService(sessions: [orbSession]);
      var running = true;
      final composite = makeComposite(
        host: host,
        orbs: () async => running ? [runningOrb('orb1')] : const [],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': up},
      );

      await composite.listSessions();
      expect(up.disposals, 0, reason: 'the live upstream stays open');

      running = false;
      await composite.listSessions();
      expect(up.disposals, 1, reason: 'the dropped orb\'s upstream is closed');
      expect(host.disposals, 0, reason: 'the shared host is never closed');
    });

    test('dispose closes every live upstream, never the host', () async {
      final host = FakeService(sessions: [hostSession]);
      final up = FakeService(sessions: [orbSession]);
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': up},
      );

      await composite.listSessions();
      composite.dispose();

      expect(up.disposals, 1);
      expect(host.disposals, 0, reason: 'the shared host is never closed');
      // Idempotent: a second dispose is a no-op (the map is cleared).
      composite.dispose();
      expect(up.disposals, 1);
    });
  });
}
