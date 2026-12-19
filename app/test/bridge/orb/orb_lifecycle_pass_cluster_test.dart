// The automated lifecycle pass module (spec #732 candidate 6, ticket #740):
// the pass's rule exercised directly through its seams — the marker store,
// the gh staging, and the scripted list/stop/delete/busy/PR/exit closures.
// The behavior behind the service's public surface stays pinned by
// `orb_lifecycle_pass_test.dart` (the full OrbService, unchanged).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository_contract.dart';
import 'package:opencodebridge/bridge/orb/orb_gh_credential_staging.dart';
import 'package:opencodebridge/bridge/orb/orb_lifecycle_pass_cluster.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/orbs/model/orb_state_machine.dart';

/// A scripted marker store: only the three markers the pass reads or writes
/// (the push-failed generation, the cleanup-pending badge).
class _FakeMarkers implements OrbMarkerStore {
  /// The push-failed marker's generation per id (the mtime stand-in).
  final Map<String, DateTime> pushFailedAt = {};

  @override
  bool pushFailed(String id) => pushFailedAt.containsKey(id);

  /// The surfaced badges (id → reason), in order.
  final List<(String, String)> marked = [];

  /// The cleared badges' ids, in order.
  final List<String> cleared = [];

  @override
  DateTime? pushFailedGeneration(String id) => pushFailedAt[id];

  @override
  Future<void> markCleanupPending(String id, String reason) async {
    marked.add((id, reason));
  }

  @override
  Future<void> clearCleanupPending(String id) async {
    cleared.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A scripted gh staging (the re-stage seam): records the stage and the
/// in-container probe; both scripted to pass.
class _FakeStaging extends OrbGhCredentialStaging {
  _FakeStaging()
    : super(
        gh: null,
        run: (argv, {workingDirectory}) async =>
            const DockerCliResult(exitCode: 0, stdout: '', stderr: ''),
        stateRoot: Directory.systemTemp,
        markers: _FakeMarkers(),
      );

  final List<String> staged = [];
  final List<String> probed = [];

  @override
  Future<bool> stage(String id) async {
    staged.add(id);
    return true;
  }

  @override
  Future<({bool ok, String? cause})> verify(String id, String container) async {
    probed.add('$id:$container');
    return (ok: true, cause: null);
  }
}

/// The scripted seams behind one cluster under test: the harness holds the
/// scripts (the orb list, the busy/PR/exit reads, the shared stop/delete
/// paths) and builds the cluster over them.
class _Harness {
  final markers = _FakeMarkers();
  final staging = _FakeStaging();

  List<OrbRecord> records = [];
  Object? listError;

  /// The busy answer (the `isBusy` seam); idle by default.
  Future<bool?> Function(OrbRecord record) busy = (_) async => false;

  /// The merged-PR answer (the `isPrMerged` seam); unmerged by default.
  Future<bool> Function(OrbRecord record) merged = (_) async => false;

  /// The last-exit answer (the `lastExit` seam); unreadable by default.
  Future<DateTime?> Function(String id) exit = (_) async => null;

  /// The shared stop path's calls, in order.
  final List<String> stopped = [];
  Object? stopError;

  /// The unforced delete's calls, in order.
  final List<String> deleted = [];
  Object? deleteError;

  /// The guard-blocked badge reason the delete answers (null: deleted).
  String? Function(String id) reason = (_) => null;

  OrbLifecyclePassCluster cluster() => OrbLifecyclePassCluster(
    markers: markers,
    ghStaging: staging,
    listOrbs: () async {
      final error = listError;
      if (error != null) throw error;
      return records;
    },
    stopOrb: (id) async {
      stopped.add(id);
      final error = stopError;
      if (error != null) throw error;
    },
    deleteOrb: (id) async {
      // Idempotent per id: a late timer tick between a test's wait loop and
      // `stopPeriodic()` must not append a second entry for an orb the pass
      // already deleted (the record/exit scripts stay static, so an extra
      // tick would re-delete the same candidate).
      if (!deleted.contains(id)) deleted.add(id);
      final error = deleteError;
      if (error != null) throw error;
      return reason(id);
    },
    isBusy: busy,
    isPrMerged: merged,
    lastExit: exit,
  );
}

OrbRecord _record(String id, {String state = 'running'}) => OrbRecord(
  id: id,
  name: 'orb-$id',
  project: 'proj-1',
  branch: 'orb/$id',
  state: state,
  created: '2026-01-01T00:00:00.000Z',
);

void main() {
  final t = DateTime.utc(2026, 3, 1, 12);

  test('the thresholds and the pace are named single-source constants '
      '(spec §2.10.5)', () {
    expect(OrbLifecyclePassCluster.idleStopAfter, const Duration(minutes: 60));
    expect(
      OrbLifecyclePassCluster.stoppedAutoDeleteAfter,
      const Duration(hours: 24),
    );
    expect(
      OrbLifecyclePassCluster.lifecyclePassInterval,
      const Duration(minutes: 1),
    );
    expect(
      OrbLifecyclePassCluster.ghRestageBackoff,
      const Duration(minutes: 5),
    );
  });

  group('idle auto-stop (spec §2.10.1)', () {
    test('the first idle observation starts the clock; the threshold stops '
        'through the shared stop path, exactly once', () async {
      final h = _Harness()..records = [_record('a1')];
      final c = h.cluster();
      await c.run(now: t);
      expect(h.stopped, isEmpty);
      await c.run(now: t.add(const Duration(minutes: 59)));
      expect(h.stopped, isEmpty);
      await c.run(now: t.add(const Duration(minutes: 60)));
      expect(h.stopped, ['a1']);
      // The clock cleared with the stop: a later pass re-starts it.
      await c.run(now: t.add(const Duration(minutes: 61)));
      expect(h.stopped, ['a1']);
    });

    test('a busy orb resets the clock; idleness counts from the first idle '
        'observation after the busy one', () async {
      var busy = true;
      final h = _Harness()
        ..records = [_record('a2')]
        ..busy = (_) async => busy;
      final c = h.cluster();
      await c.run(now: t);
      await c.run(now: t.add(const Duration(minutes: 70)));
      expect(h.stopped, isEmpty);
      busy = false;
      await c.run(now: t.add(const Duration(minutes: 71)));
      await c.run(now: t.add(const Duration(minutes: 130)));
      expect(h.stopped, isEmpty);
      await c.run(now: t.add(const Duration(minutes: 131)));
      expect(h.stopped, ['a2']);
    });

    test('an unreadable busy state keeps the orb — the pass never stops an '
        'orb it cannot prove idle', () async {
      final h = _Harness()
        ..records = [_record('a3')]
        ..busy = (_) async => null;
      final c = h.cluster();
      await c.run(now: t);
      await c.run(now: t.add(const Duration(minutes: 240)));
      expect(h.stopped, isEmpty);
    });

    test('a failed stop keeps the clock: the next pass retries', () async {
      final h = _Harness()
        ..records = [_record('a4')]
        ..stopError = StateError('docker hiccup');
      final c = h.cluster();
      await c.run(now: t);
      await c.run(now: t.add(const Duration(minutes: 60)));
      expect(h.stopped, ['a4']); // the attempt landed, the stop failed
      await c.run(now: t.add(const Duration(minutes: 61)));
      expect(h.stopped, ['a4', 'a4']); // retried: the clock stayed set
    });
  });

  group('stopped-TTL auto-delete (spec §2.10.2)', () {
    test('a stopped orb past the TTL whose guard passes is deleted', () async {
      final h = _Harness()
        ..records = [_record('b1', state: 'stopped')]
        ..exit = (_) async => t.subtract(const Duration(hours: 25));
      final c = h.cluster();
      await c.run(now: t);
      expect(h.deleted, ['b1']);
      expect(h.markers.marked, isEmpty);
    });

    test(
      'a stopped orb under the TTL is kept, and its stale badge cleared',
      () async {
        final h = _Harness()
          ..records = [_record('b2', state: 'stopped')]
          ..exit = (_) async => t.subtract(const Duration(hours: 23));
        final c = h.cluster();
        await c.run(now: t);
        expect(h.deleted, isEmpty);
        expect(h.markers.cleared, ['b2']);
        expect(h.markers.marked, isEmpty);
      },
    );

    test('a never-exited clock keeps it', () async {
      final h = _Harness()..records = [_record('b3', state: 'stopped')];
      final c = h.cluster();
      await c.run(now: t);
      expect(h.deleted, isEmpty);
    });

    test(
      'a guard-blocked candidate is kept and surfaced with the reason',
      () async {
        final h = _Harness()
          ..records = [_record('b4', state: 'stopped')]
          ..reason = (_) {
            return 'uncommitted work and unpushed work';
          }
          ..exit = (_) async => t.subtract(const Duration(hours: 30));
        final c = h.cluster();
        await c.run(now: t);
        expect(h.markers.marked, [
          ('b4', 'uncommitted work and unpushed work'),
        ]);
      },
    );

    test(
      'no badge before candidacy: a fresh stopped orb is kept plain',
      () async {
        final h = _Harness()
          ..records = [_record('b5', state: 'stopped')]
          ..reason = (_) {
            return 'uncommitted work';
          }
          ..exit = (_) async => t.subtract(const Duration(hours: 1));
        final c = h.cluster();
        await c.run(now: t);
        expect(h.deleted, isEmpty);
        expect(h.markers.marked, isEmpty);
        expect(h.markers.cleared, contains('b5'));
      },
    );

    test('the cleanup_pending variant is the same stopped container: the '
        'candidate rule re-runs', () async {
      final h = _Harness()
        ..records = [_record('b6', state: 'cleanup_pending:uncommitted work')]
        ..exit = (_) async => t.subtract(const Duration(hours: 30));
      final c = h.cluster();
      await c.run(now: t);
      expect(h.deleted, ['b6']);
    });
  });

  group('merged-PR bypass (spec §2.10.3)', () {
    test(
      'a merged PR bypasses the TTL: the candidate dies without the wait',
      () async {
        final h = _Harness()
          ..records = [_record('c1', state: 'stopped')]
          ..merged = (_) async {
            return true;
          }
          ..exit = (_) async => t.subtract(const Duration(minutes: 2));
        final c = h.cluster();
        await c.run(now: t);
        expect(h.deleted, ['c1']);
      },
    );

    test('an open PR does not bypass: a young stopped orb is kept', () async {
      final h = _Harness()
        ..records = [_record('c2', state: 'stopped')]
        ..exit = (_) async => t.subtract(const Duration(hours: 2));
      final c = h.cluster();
      await c.run(now: t);
      expect(h.deleted, isEmpty);
    });

    test(
      'a merged PR never stops a live orb: the idle rule runs instead',
      () async {
        final h = _Harness()
          ..records = [_record('c3')]
          ..merged = (_) async => true;
        final c = h.cluster();
        await c.run(now: t);
        expect(h.stopped, isEmpty);
        await c.run(now: t.add(const Duration(hours: 1)));
        expect(h.stopped, ['c3']);
      },
    );
  });

  group('orphans, broken orbs, preparing (§2.10.4)', () {
    test('they are never touched by the pass', () async {
      final h = _Harness()
        ..records = [
          _record('d1', state: 'orphan'),
          _record('d2', state: 'broken:state'),
          _record('d3', state: 'preparing:clone'),
          _record('d4', state: 'broken:shell'),
        ]
        ..exit = (_) async => t.subtract(const Duration(days: 30));
      final c = h.cluster();
      await c.run(now: t);
      expect(h.stopped, isEmpty);
      expect(h.deleted, isEmpty);
      expect(h.staging.staged, isEmpty);
    });
  });

  group('pass resilience (§2.10)', () {
    test('one orb\'s failure never cancels the pass', () async {
      final h = _Harness()
        ..records = [_record('e1'), _record('e2', state: 'stopped')]
        ..busy = (record) async {
          if (record.id == 'e1') throw StateError('service down');
          return false;
        }
        ..exit = (_) async => t.subtract(const Duration(hours: 30));
      final c = h.cluster();
      await c.run(now: t); // the pass never throws
      expect(h.deleted, ['e2']);
    });

    test('an unreachable list ends the pass without automation', () async {
      final h = _Harness()
        ..records = [_record('f1', state: 'stopped')]
        ..listError = StateError('docker unreachable')
        ..exit = (_) async => t.subtract(const Duration(hours: 30));
      final c = h.cluster();
      await c.run(now: t); // never throws
      expect(h.deleted, isEmpty);
      h.listError = null;
      await c.run(now: t);
      expect(h.deleted, ['f1']);
    });

    test('the clocks of gone orbs are pruned', () async {
      final h = _Harness()..records = [_record('g1')];
      final c = h.cluster();
      await c.run(now: t); // the idle clock starts at t
      h.records = []; // the orb is gone
      await c.run(now: t.add(const Duration(minutes: 1))); // pruned
      h.records = [_record('g1')]; // it is back (recreated with the same id)
      await c.run(now: t.add(const Duration(minutes: 2)));
      // The clock was pruned: it re-starts here, not at t — no stop yet.
      expect(h.stopped, isEmpty);
      await c.run(now: t.add(const Duration(minutes: 61)));
      expect(h.stopped, isEmpty); // 59 minutes since the restart
      await c.run(now: t.add(const Duration(minutes: 62)));
      expect(h.stopped, ['g1']);
    });

    test('the wake resets the idle clock', () async {
      final h = _Harness()..records = [_record('j1')];
      final c = h.cluster();
      await c.run(now: t);
      c.resetIdleClock('j1');
      await c.run(now: t.add(const Duration(minutes: 59)));
      expect(h.stopped, isEmpty); // the clock restarted here, not at t
      await c.run(now: t.add(const Duration(minutes: 118)));
      expect(h.stopped, isEmpty);
      await c.run(now: t.add(const Duration(minutes: 119)));
      expect(h.stopped, ['j1']);
    });
  });

  group('the mid-run gh re-stage (issue #167, spec §4)', () {
    test(
      'a running orb with a push-failed marker is re-staged and re-probed',
      () async {
        final h = _Harness()
          ..records = [_record('h1')]
          ..markers.pushFailedAt['h1'] = t;
        final c = h.cluster();
        await c.run(now: t);
        expect(h.staging.staged, ['h1']);
        expect(h.staging.probed, ['h1:orb-h1']);
      },
    );

    test('no marker: no re-stage', () async {
      final h = _Harness()..records = [_record('h2')];
      final c = h.cluster();
      await c.run(now: t);
      expect(h.staging.staged, isEmpty);
      expect(h.staging.probed, isEmpty);
    });

    test(
      'the backoff holds one generation to one attempt per window',
      () async {
        final h = _Harness()
          ..records = [_record('h3')]
          ..markers.pushFailedAt['h3'] = t;
        final c = h.cluster();
        await c.run(now: t);
        expect(h.staging.staged, ['h3']);
        await c.run(now: t.add(const Duration(minutes: 4)));
        expect(h.staging.staged, ['h3']); // inside the backoff
        await c.run(now: t.add(const Duration(minutes: 5)));
        expect(h.staging.staged, ['h3', 'h3']); // the backoff expired
      },
    );

    test(
      'a fresh generation re-attempts promptly, inside the old backoff',
      () async {
        final h = _Harness()
          ..records = [_record('h4')]
          ..markers.pushFailedAt['h4'] = t;
        final c = h.cluster();
        await c.run(now: t);
        expect(h.staging.staged, ['h4']);
        // A new failure moved the marker's generation.
        h.markers.pushFailedAt['h4'] = t.add(const Duration(minutes: 1));
        await c.run(now: t.add(const Duration(minutes: 1)));
        expect(h.staging.staged, ['h4', 'h4']);
      },
    );

    test('an orb the pass is auto-stopping is not re-staged', () async {
      final h = _Harness()
        ..records = [_record('h5')]
        ..markers.pushFailedAt['h5'] = t;
      final c = h.cluster();
      await c.run(now: t); // idle clock starts; one re-stage attempt
      expect(h.staging.staged, ['h5']);
      await c.run(now: t.add(const Duration(minutes: 60))); // auto-stop
      expect(h.stopped, ['h5']);
      expect(h.staging.staged, ['h5']); // a stopping orb is never re-staged
    });
  });

  group('the periodic pass', () {
    test('arms, re-issues, and disarms', () {
      final h = _Harness();
      final c = h.cluster();
      expect(c.periodicRunning, isFalse);
      c.start(interval: const Duration(milliseconds: 50));
      expect(c.periodicRunning, isTrue);
      c.start(interval: const Duration(milliseconds: 50)); // replaces
      expect(c.periodicRunning, isTrue);
      c.stopPeriodic();
      expect(c.periodicRunning, isFalse);
    });

    test('the timer runs the rule on its own clock', () async {
      final h = _Harness()
        ..records = [_record('i1', state: 'stopped')]
        ..exit = (_) async =>
            DateTime.now().subtract(const Duration(hours: 30));
      final c = h.cluster();
      c.start(interval: const Duration(milliseconds: 10));
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (h.deleted.isEmpty) {
        if (DateTime.now().isAfter(deadline)) {
          fail('the periodic pass never deleted the candidate');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      c.stopPeriodic();
      expect(h.deleted, ['i1']);
    });
  });
}
