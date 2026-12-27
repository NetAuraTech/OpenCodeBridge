import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/events/bridge_event.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/presentation/home_list_state.dart';

/// The home list's merged state (issue #266), tested flat: apply a fresh
/// read, apply an event, assert the state — no widget, no `setState`.

const _project = SessionProject(id: 'p1', name: 'app');

Session _row(
  String id, {
  int created = 100,
  String title = 'a session',
  SessionProject project = _project,
  ModelRef? model,
  bool active = false,
  bool pinned = false,
  bool archived = false,
  bool waiting = false,
}) => Session(
  id: id,
  title: title,
  project: project,
  created: created,
  location: '/code/app',
  active: active,
  pinned: pinned,
  archived: archived,
  waiting: waiting,
  model: model,
);

/// One decoded event from the bridge's unified stream: a session-scoped
/// opencode event (a durable seq names the session) when [session] is set, a
/// bridge-native one (`data.sessionID`, no durable) when it is not.
BridgeEvent _ev(String type, {String? session, Map<String, Object?>? data}) =>
    BridgeEvent(
      id: 'evt_$type',
      created: 1,
      type: type,
      data: data ?? const <String, Object?>{},
      durable: session == null ? null : Durable(aggregateID: session, seq: 1),
    );

/// Runs the module's pure sort comparator (issue #268) over [rows] exactly
/// the way the module re-sorts: a (row, index) pair, the position looked up
/// from [positions] (a row absent from the map is *unknown* — the cold-start
/// case), and the current index as the stable tie-breaker. Returns the
/// resulting id order. [List.sort] is not stable, but the comparator returns
/// the index difference when everything else ties, so it is a total order and
/// the result is deterministic regardless of [List.sort]'s stability.
List<String> _orderOf(
  List<Session> rows, [
  Map<String, num> positions = const {},
]) {
  final indexed = [
    for (var i = 0; i < rows.length; i++) (row: rows[i], index: i),
  ];
  indexed.sort(
    (a, b) => HomeListState.homeListOrder(
      a.row,
      a.index,
      b.row,
      b.index,
      (id) => positions[id],
    ),
  );
  return [for (final entry in indexed) entry.row.id];
}

void main() {
  late HomeListState list;

  /// A cold start's read: newest-created first, the bridge's order.
  void readFresh() => list.applyRead([
    _row('ses_2', created: 300, title: 'newer'),
    _row('ses_1', created: 100),
  ]);

  setUp(() => list = HomeListState());

  group('a fresh read (applyRead)', () {
    test('owns the rows in the read\'s order, nothing selected or marked', () {
      readFresh();
      expect(list.rows?.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
      expect(list.selected, isNull);
      expect(list.isUnread('ses_1'), isFalse);
    });

    test('refreshes the selected row in place and clears a mark for a row that '
        'left, keeping the surviving marks', () {
      readFresh();
      list.select(list.rows!.first); // ses_2
      list.endUnread('ses_1');
      // A re-read: ses_2 was renamed and ses_1 is gone (deleted).
      list.applyRead([
        _row('ses_2', created: 300, title: 'renamed'),
        _row('ses_3', created: 400, title: 'third'),
      ]);
      expect(list.selected?.id, 'ses_2');
      expect(list.selected?.title, 'renamed');
      expect(list.isUnread('ses_1'), isFalse); // Dropped with its row.
      list.endUnread('ses_3');
      list.applyRead([
        _row('ses_2', created: 300, title: 'renamed'),
        _row('ses_3', created: 400, title: 'third'),
      ]);
      expect(list.isUnread('ses_3'), isTrue); // Survives a re-read.
    });
  });

  group('a decoded event (applyEvent)', () {
    test('is a no-op before the first read', () {
      expect(list.rows, isNull);
      expect(
        list.applyEvent(_ev('session.renamed', session: 'ses_1')),
        ListStateVerdict.none,
      );
      expect(list.rows, isNull);
    });

    test('session.created reloads, even for a known id', () {
      readFresh();
      expect(
        list.applyEvent(_ev('session.created', session: 'ses_1')),
        ListStateVerdict.reload,
      );
      // The merge changed nothing: the fresh read carries the new row.
      expect(list.rows?.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
    });

    test('session.created reloads for an unknown id, too', () {
      readFresh();
      expect(
        list.applyEvent(_ev('session.created', session: 'ses_9')),
        ListStateVerdict.reload,
      );
      // The merge changed nothing: the fresh read carries the new row.
      expect(list.rows?.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
    });

    test('session.renamed patches the title in place, selection carried', () {
      readFresh();
      list.select(list.rows!.first); // ses_2
      expect(
        list.applyEvent(
          _ev('session.renamed', session: 'ses_2', data: {'title': 'new name'}),
        ),
        ListStateVerdict.none,
      );
      expect(list.rows!.where((s) => s.id == 'ses_2').first.title, 'new name');
      expect(list.selected?.title, 'new name');
    });

    test('a rename of an unknown session reloads (its create was missed)', () {
      readFresh();
      expect(
        list.applyEvent(_ev('session.renamed', session: 'ses_9')),
        ListStateVerdict.reload,
      );
    });

    test('session.deleted drops the row, its pin position and unread mark, and '
        'the selection when it shows the row', () {
      readFresh();
      list.select(list.rows!.first); // ses_2
      list.endUnread('ses_2');
      expect(
        list.applyEvent(_ev('session.deleted', session: 'ses_2')),
        ListStateVerdict.none,
      );
      expect(list.rows?.map((s) => s.id).toList(), ['ses_1']);
      expect(list.selected, isNull);
      expect(list.isUnread('ses_2'), isFalse);
    });

    test('the bridge-native session.closed drops a row the same way', () {
      readFresh();
      expect(
        list.applyEvent(
          _ev(BridgeEventType.sessionClosed, data: {'sessionID': 'ses_1'}),
        ),
        ListStateVerdict.none,
      );
      expect(list.rows?.map((s) => s.id).toList(), ['ses_2']);
    });

    test(
      'session.archived flips the archived fact in place; unarchived flips it '
      'back',
      () {
        readFresh();
        expect(
          list.applyEvent(
            _ev('session.archived', data: {'sessionID': 'ses_1'}),
          ),
          ListStateVerdict.none,
        );
        expect(list.rows!.where((s) => s.id == 'ses_1').first.archived, isTrue);
        expect(
          list.applyEvent(
            _ev('session.unarchived', data: {'sessionID': 'ses_1'}),
          ),
          ListStateVerdict.none,
        );
        expect(
          list.rows!.where((s) => s.id == 'ses_1').first.archived,
          isFalse,
        );
      },
    );

    test(
      'an archive of an unknown session reloads (its create was missed)',
      () {
        readFresh();
        expect(
          list.applyEvent(
            _ev('session.archived', data: {'sessionID': 'ses_9'}),
          ),
          ListStateVerdict.reload,
        );
      },
    );

    test('execution.started moves the active dot on in place and clears the '
        'unread mark', () {
      readFresh();
      list.endUnread('ses_1');
      expect(
        list.applyEvent(_ev('session.execution.started', session: 'ses_1')),
        ListStateVerdict.none,
      );
      expect(list.rows!.where((s) => s.id == 'ses_1').first.active, isTrue);
      expect(list.isUnread('ses_1'), isFalse);
    });

    test('a terminal moves the dot off and lights the unread mark when the row '
        'is not selected; on the selected row it does not', () {
      readFresh();
      list.select(list.rows!.first); // ses_2 is shown, ses_1 is not.
      for (final type in [
        'session.execution.succeeded',
        'session.execution.failed',
        'session.execution.interrupted',
      ]) {
        expect(
          list.applyEvent(_ev(type, session: 'ses_1')),
          ListStateVerdict.none,
        );
      }
      expect(list.rows!.where((s) => s.id == 'ses_1').first.active, isFalse);
      expect(list.isUnread('ses_1'), isTrue);
      expect(list.isUnread('ses_2'), isFalse); // Watched live: no mark.
    });

    test(
      'the bridge-native session.turn.cancelled goes the dot out in place and '
      'lights the mark like any other terminal',
      () {
        readFresh();
        expect(
          list.applyEvent(
            _ev(BridgeEventType.turnCancelled, data: {'sessionID': 'ses_1'}),
          ),
          ListStateVerdict.none,
        );
        expect(list.rows!.where((s) => s.id == 'ses_1').first.active, isFalse);
        expect(list.isUnread('ses_1'), isTrue);
      },
    );

    test('session.order.changed pins a known row in place and re-sorts '
        'pinned-first, by known position ascending', () {
      readFresh();
      // ses_1 (the older, currently-last row) is pinned first.
      expect(
        list.applyEvent(
          _ev(
            BridgeEventType.sessionOrderChanged,
            data: {'sessionID': 'ses_1', 'position': 1},
          ),
        ),
        ListStateVerdict.none,
      );
      expect(list.rows!.map((s) => s.id).toList(), ['ses_1', 'ses_2']);
      expect(list.rows!.first.pinned, isTrue);
      // ses_2 is pinned second: the position order is preserved.
      expect(
        list.applyEvent(
          _ev(
            BridgeEventType.sessionOrderChanged,
            data: {'sessionID': 'ses_2', 'position': 2},
          ),
        ),
        ListStateVerdict.none,
      );
      expect(list.rows!.map((s) => s.id).toList(), ['ses_1', 'ses_2']);
    });

    test('a re-echo of the same pin is a no-op: the order does not churn', () {
      readFresh();
      list.applyEvent(
        _ev(
          BridgeEventType.sessionOrderChanged,
          data: {'sessionID': 'ses_1', 'position': 1},
        ),
      );
      final before = list.rows!.map((s) => s.id).toList();
      expect(list.setOrder('ses_1', 1), isFalse); // Redundant echo.
      expect(list.rows!.map((s) => s.id).toList(), before);
    });

    test('an un-pin echoes the row back to its created-order place', () {
      readFresh();
      list.applyEvent(
        _ev(
          BridgeEventType.sessionOrderChanged,
          data: {'sessionID': 'ses_1', 'position': 1},
        ),
      );
      expect(list.rows!.map((s) => s.id).toList(), ['ses_1', 'ses_2']);
      expect(
        list.applyEvent(
          _ev(
            BridgeEventType.sessionOrderChanged,
            data: {'sessionID': 'ses_1', 'position': null},
          ),
        ),
        ListStateVerdict.none,
      );
      // Back to newest-created first: ses_2 (300) before ses_1 (100).
      expect(list.rows!.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
      expect(list.rows!.last.pinned, isFalse);
    });

    test(
      'a malformed position reads as null (an un-pin, the safe default)',
      () {
        readFresh();
        list.applyEvent(
          _ev(
            BridgeEventType.sessionOrderChanged,
            data: {'sessionID': 'ses_1', 'position': 1},
          ),
        );
        expect(
          list.applyEvent(
            _ev(
              BridgeEventType.sessionOrderChanged,
              data: {'sessionID': 'ses_1', 'position': 'not-a-number'},
            ),
          ),
          ListStateVerdict.none,
        );
        expect(list.rows!.where((s) => s.id == 'ses_1').first.pinned, isFalse);
      },
    );

    test('an order change for an unknown session reloads (missed create)', () {
      readFresh();
      expect(
        list.applyEvent(
          _ev(
            BridgeEventType.sessionOrderChanged,
            data: {'sessionID': 'ses_9', 'position': 1},
          ),
        ),
        ListStateVerdict.reload,
      );
    });

    test('a pinned row whose position the list has not seen (a cold start\'s '
        'pinned field) keeps its place when a known position lands', () {
      // The bridge's read placed the cold-start pinned row first; the list
      // holds no position for it.
      list.applyRead([
        _row('ses_pin', created: 50, pinned: true),
        _row('ses_2', created: 300),
        _row('ses_1', created: 100),
      ]);
      expect(list.rows!.map((s) => s.id).toList(), [
        'ses_pin',
        'ses_2',
        'ses_1',
      ]);
      list.applyEvent(
        _ev(
          BridgeEventType.sessionOrderChanged,
          data: {'sessionID': 'ses_1', 'position': 1},
        ),
      );
      // ses_1 joins the pinned block; ses_pin (a position the list has not
      // seen) keeps its current place relative to it — the read's order,
      // the index tie-breaker — never dragged out of the block.
      expect(list.rows!.map((s) => s.id).toList(), [
        'ses_pin',
        'ses_1',
        'ses_2',
      ]);
    });

    test(
      'the permission and question events ask the caller to re-derive the '
      'waiting fact for a known row — including the form\'s nested session',
      () {
        readFresh();
        for (final type in [
          'permission.asked',
          'permission.replied',
          'form.created',
          'form.replied',
          'form.cancelled',
        ]) {
          expect(
            list.applyEvent(_ev(type, session: 'ses_1')),
            ListStateVerdict.reDeriveWaiting,
          );
        }
        // The form events name the session through `data.form.sessionID`.
        expect(
          list.applyEvent(
            _ev(
              'form.replied',
              data: {
                'form': {'sessionID': 'ses_1'},
              },
            ),
          ),
          ListStateVerdict.reDeriveWaiting,
        );
        // The lookup's result lands through the module's patch, with the
        // selection carried.
        list.select(list.rows!.first);
        list.patchRow('ses_1', waiting: true);
        expect(list.rows!.where((s) => s.id == 'ses_1').first.waiting, isTrue);
      },
    );

    test('a permission event for an unknown session reloads', () {
      readFresh();
      expect(
        list.applyEvent(_ev('permission.asked', data: {'sessionID': 'ses_9'})),
        ListStateVerdict.reload,
      );
    });

    test(
      'any other event: an unknown session reloads, a known one is a no-op',
      () {
        readFresh();
        expect(
          list.applyEvent(_ev('message.part.delta', session: 'ses_9')),
          ListStateVerdict.reload,
        );
        expect(
          list.applyEvent(_ev('message.part.delta', session: 'ses_1')),
          ListStateVerdict.none,
        );
      },
    );

    test('the envelope\'s sessionId reads the durable id, then data.sessionID, '
        'then the form\'s nested session id, else null', () {
      expect(_ev('session.execution.started', session: 's1').sessionId, 's1');
      expect(
        _ev(BridgeEventType.turnCancelled, data: {'sessionID': 's2'}).sessionId,
        's2',
      );
      expect(
        _ev(
          'form.replied',
          data: {
            'form': {'sessionID': 's3'},
          },
        ).sessionId,
        's3',
      );
      expect(
        _ev(
          BridgeEventType.turnCancelled,
          data: const <String, Object?>{},
        ).sessionId,
        isNull,
      );
    });
  });

  group('the merge the widget drives by hand', () {
    test('setOrder pins and re-sorts; answers whether the list changed '
        '(a no-op wastes neither a re-sort nor a build)', () {
      readFresh();
      expect(list.setOrder('ses_1', 1), isTrue);
      expect(list.rows!.map((s) => s.id).toList(), ['ses_1', 'ses_2']);
      expect(list.setOrder('ses_1', 1), isFalse); // The re-echo.
      expect(list.setOrder('ses_1', null), isTrue); // The un-pin.
      expect(list.rows!.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
      expect(list.setOrder('ses_1', null), isFalse); // Already un-pinned.
      expect(list.setOrder('ses_9', 1), isFalse); // Not a row.
    });

    test('setOrder before the first read is a no-op; a delete drops the pin '
        'position with the row', () {
      expect(list.setOrder('ses_1', 1), isFalse);
      readFresh();
      list.setOrder('ses_1', 1);
      list.patchRow('ses_1', drop: true);
      expect(list.rows!.map((s) => s.id).toList(), ['ses_2']);
      expect(list.setOrder('ses_1', 1), isFalse); // The row is gone.
    });

    test('endUnread lights the mark only when the row is not the selected one; '
        'select clears it atomically with the selection', () {
      readFresh();
      list.select(list.rows!.first); // ses_2 is shown.
      list.endUnread('ses_2'); // Watched live: no mark.
      expect(list.isUnread('ses_2'), isFalse);
      list.endUnread('ses_1');
      expect(list.isUnread('ses_1'), isTrue);
      // Opening ses_1 in the detail pane clears its mark with the
      // selection.
      list.select(list.rows!.where((s) => s.id == 'ses_1').first);
      expect(list.isUnread('ses_1'), isFalse);
      expect(list.selected?.id, 'ses_1');
      list.select(null);
      expect(list.selected, isNull);
    });

    test(
      'patchRow carries a live patch onto the selection, drop clears it',
      () {
        readFresh();
        list.select(list.rows!.first); // ses_2
        list.patchRow('ses_2', title: 'renamed');
        expect(list.selected?.title, 'renamed');
        list.patchRow('ses_2', drop: true);
        expect(list.selected, isNull);
        expect(list.rows?.map((s) => s.id).toList(), ['ses_1']);
      },
    );
  });

  group('the row\'s status dot (issue #209, the precedence the module owns)', () {
    test('idle and not waiting and not unread: no dot', () {
      readFresh();
      expect(
        list.dotFor(list.rows!.where((s) => s.id == 'ses_1').first),
        RowDot.none,
      );
    });

    test('waiting (orange) beats active (green) beats unread (violet)', () {
      readFresh();
      final row = list.rows!.where((s) => s.id == 'ses_1').first;
      // Not waiting, not active, not unread.
      expect(list.dotFor(row), RowDot.none);
      // The turn is live: green.
      expect(list.dotFor(row.copyWith(active: true)), RowDot.active);
      // Unread (the mark) with no live turn: violet.
      list.endUnread('ses_1');
      expect(list.dotFor(row), RowDot.unread);
      // Waiting (a pending permission) beats both: a waiting row that is also
      // active reads orange, and a waiting row that is also unread reads
      // orange too.
      expect(list.dotFor(row.copyWith(waiting: true)), RowDot.waiting);
      expect(
        list.dotFor(row.copyWith(waiting: true, active: true)),
        RowDot.waiting,
      );
    });

    test('a terminal on an unshown row lights the violet dot; on the shown row '
        'it does not; a new turn clears it', () {
      readFresh();
      list.select(list.rows!.first); // ses_2 shown; ses_1 is not.
      final one = list.rows!.where((s) => s.id == 'ses_1').first;
      // A turn ends on the unshown row: violet.
      expect(
        list.applyEvent(_ev('session.execution.succeeded', session: 'ses_1')),
        ListStateVerdict.none,
      );
      expect(list.dotFor(one), RowDot.unread);
      // A turn ends on the shown row: no mark (watched live), no violet.
      expect(
        list.applyEvent(_ev('session.execution.succeeded', session: 'ses_2')),
        ListStateVerdict.none,
      );
      expect(
        list.dotFor(list.rows!.where((s) => s.id == 'ses_2').first),
        RowDot.none,
      );
      // A new turn starts on the unread row: the "finished" fact is stale, the
      // dot goes to green.
      expect(
        list.applyEvent(_ev('session.execution.started', session: 'ses_1')),
        ListStateVerdict.none,
      );
      expect(
        list.dotFor(list.rows!.where((s) => s.id == 'ses_1').first),
        RowDot.active,
      );
    });

    test('opening a row clears its dot with the selection; the read keeps the '
        'surviving marks', () {
      readFresh();
      list.endUnread('ses_1');
      expect(
        list.dotFor(list.rows!.where((s) => s.id == 'ses_1').first),
        RowDot.unread,
      );
      // Opening the row in the detail pane clears the mark atomically.
      list.select(list.rows!.where((s) => s.id == 'ses_1').first);
      expect(
        list.dotFor(list.rows!.where((s) => s.id == 'ses_1').first),
        RowDot.none,
      );
      // A re-read keeps a mark whose row survives.
      list.endUnread('ses_2');
      list.applyRead([
        _row('ses_2', created: 300),
        _row('ses_1', created: 100),
      ]);
      expect(
        list.dotFor(list.rows!.where((s) => s.id == 'ses_2').first),
        RowDot.unread,
      );
    });
  });

  group('the surface filter (issue #235, the module\'s render filter)', () {
    test(
      'defaults to Active: the non-archived rows, and the toggle flips it',
      () {
        // The read is pre-sorted (newest-created first among the unpinned).
        list.applyRead([
          _row('ses_1', created: 300),
          _row('ses_arch', created: 100, archived: true),
        ]);
        // Active by default: the archived row is filtered out.
        expect(list.showingArchived, isFalse);
        expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_1']);
        // The toggle flips to Archived (the archived rows only), no refetch.
        list.toggleSurface();
        expect(list.showingArchived, isTrue);
        expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_arch']);
        // Back to Active: the archived row is hidden again.
        list.toggleSurface();
        expect(list.showingArchived, isFalse);
        expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_1']);
      },
    );

    test('an all-archived read shows an empty Active surface and the Archived '
        'surface shows them; an empty read says so on both', () {
      list.applyRead([
        _row('ses_arch_b', created: 300, archived: true),
        _row('ses_arch_a', created: 100, archived: true),
      ]);
      expect(list.surfaceRows, isEmpty); // Active: nothing.
      list.toggleSurface();
      expect(list.surfaceRows.map((s) => s.id).toList(), [
        'ses_arch_b',
        'ses_arch_a',
      ]);
      // A fresh, empty read: both surfaces are empty.
      list.applyRead(const []);
      expect(list.surfaceRows, isEmpty);
      list.toggleSurface();
      expect(list.surfaceRows, isEmpty);
    });

    test('a row archived in place (no refetch) leaves the Active surface and '
        'joins the Archived one', () {
      list.applyRead([
        _row('ses_2', created: 300),
        _row('ses_1', created: 100),
      ]);
      expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
      // The archive event flips the row in place (no refetch): it leaves the
      // Active surface.
      list.applyEvent(_ev('session.archived', data: {'sessionID': 'ses_1'}));
      expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_2']);
      // The Archived surface shows it; unarchive brings it back.
      list.toggleSurface();
      expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_1']);
      list.toggleSurface();
      list.applyEvent(_ev('session.unarchived', data: {'sessionID': 'ses_1'}));
      expect(list.surfaceRows.map((s) => s.id).toList(), ['ses_2', 'ses_1']);
    });
  });

  group('search over loaded rows (issue #766)', () {
    const otherProject = SessionProject(id: 'p2', name: 'infra');
    const glm = ModelRef(id: 'glm-4.7', providerId: 'zhipu');
    const claude = ModelRef(id: 'claude-sonnet', providerId: 'anthropic');

    void readSearchable() => list.applyRead([
      _row(
        'ses_active',
        created: 300,
        title: 'Fix the flaky test',
        active: true,
        model: glm,
      ),
      _row(
        'ses_waiting',
        created: 200,
        title: 'Refactor auth',
        waiting: true,
        model: claude,
      ),
      _row(
        'ses_idle',
        created: 100,
        title: 'Docker logs',
        project: otherProject,
        model: glm,
      ),
      _row(
        'ses_arch',
        created: 50,
        title: 'Fix archived flaky',
        archived: true,
        active: true,
        model: glm,
      ),
    ]);

    test('defaults show every surface row, unfiltered', () {
      readSearchable();
      expect(list.searchQuery, '');
      expect(list.statusFilter, HomeListStatusFilter.all);
      expect(list.visibleRows.map((s) => s.id).toList(), [
        'ses_active',
        'ses_waiting',
        'ses_idle',
      ]);
      // surfaceRows stays the surface-only view.
      expect(list.surfaceRows.map((s) => s.id).toList(), [
        'ses_active',
        'ses_waiting',
        'ses_idle',
      ]);
    });

    test('the query matches the title case-insensitively and clears', () {
      readSearchable();
      list.setSearchQuery('  FLAKY ');
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_active']);
      list.setSearchQuery('');
      expect(list.visibleRows.map((s) => s.id).toList(), [
        'ses_active',
        'ses_waiting',
        'ses_idle',
      ]);
    });

    test('the query matches project name and model id / provider', () {
      readSearchable();
      list.setSearchQuery('infra');
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_idle']);
      list.setSearchQuery('p2');
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_idle']);
      list.setSearchQuery('glm-4.7');
      expect(list.visibleRows.map((s) => s.id).toList(), [
        'ses_active',
        'ses_idle',
      ]);
      list.setSearchQuery('anthropic');
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_waiting']);
    });

    test('rows without a model never match a model query', () {
      list.applyRead([
        _row('ses_nomodel', created: 100, title: 'plain'),
        _row('ses_model', created: 200, title: 'plain too', model: glm),
      ]);
      list.setSearchQuery('glm');
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_model']);
    });

    test('status filters active, waiting, and idle independently', () {
      readSearchable();
      list.setStatusFilter(HomeListStatusFilter.active);
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_active']);
      list.setStatusFilter(HomeListStatusFilter.waiting);
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_waiting']);
      list.setStatusFilter(HomeListStatusFilter.idle);
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_idle']);
      list.setStatusFilter(HomeListStatusFilter.all);
      expect(list.visibleRows.map((s) => s.id).toList(), [
        'ses_active',
        'ses_waiting',
        'ses_idle',
      ]);
    });

    test('query and status combine (both must hold)', () {
      readSearchable();
      list.setSearchQuery('glm');
      list.setStatusFilter(HomeListStatusFilter.idle);
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_idle']);
      list.setStatusFilter(HomeListStatusFilter.active);
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_active']);
    });

    test('search respects the surface: archived matches stay hidden until '
        'the Archived surface', () {
      readSearchable();
      list.setSearchQuery('flaky');
      // Active surface: the archived match does not pollute results.
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_active']);
      list.toggleSurface();
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_arch']);
      // Status still applies on the Archived surface.
      list.setStatusFilter(HomeListStatusFilter.idle);
      expect(list.visibleRows, isEmpty);
      list.setStatusFilter(HomeListStatusFilter.active);
      expect(list.visibleRows.map((s) => s.id).toList(), ['ses_arch']);
    });

    test('a query with no match yields an empty visible list', () {
      readSearchable();
      list.setSearchQuery('no such session');
      expect(list.visibleRows, isEmpty);
      expect(list.surfaceRows, isNotEmpty); // Only the search hides them.
    });
  });

  group('the sort comparator (issue #268, the pure comparator)', () {
    test('pinned rows sort before unpinned rows', () {
      final pinned = _row('ses_pin', created: 50, pinned: true);
      final unpinned = _row('ses_unpin', created: 300);
      // Even the much-older pinned row goes first (created is 300 vs 50).
      expect(_orderOf([unpinned, pinned], {'ses_pin': 1}), [
        'ses_pin',
        'ses_unpin',
      ]);
      expect(_orderOf([pinned, unpinned], {'ses_pin': 1}), [
        'ses_pin',
        'ses_unpin',
      ]);
    });

    test('both unpinned: newest-created first', () {
      expect(_orderOf([_row('a', created: 100), _row('b', created: 300)]), [
        'b',
        'a',
      ]);
      expect(_orderOf([_row('b', created: 300), _row('a', created: 100)]), [
        'b',
        'a',
      ]);
    });

    test('both unpinned: a created tie keeps the current order', () {
      expect(_orderOf([_row('a', created: 100), _row('b', created: 100)]), [
        'a',
        'b',
      ]);
      // The index is the tie-breaker, so the input order is preserved.
      expect(_orderOf([_row('b', created: 100), _row('a', created: 100)]), [
        'b',
        'a',
      ]);
    });

    test('both pinned with known positions: position ascending', () {
      final positions = {'a': 1, 'b': 2};
      expect(
        _orderOf([
          _row('a', created: 100, pinned: true),
          _row('b', created: 300, pinned: true),
        ], positions),
        ['a', 'b'],
      );
      // Position order wins over created order.
      expect(
        _orderOf([
          _row('b', created: 300, pinned: true),
          _row('a', created: 100, pinned: true),
        ], positions),
        ['a', 'b'],
      );
    });

    test('both pinned with known positions: a position tie breaks by newest-created', () {
      final positions = {'a': 1, 'b': 1};
      expect(
        _orderOf([
          _row('a', created: 100, pinned: true),
          _row('b', created: 300, pinned: true),
        ], positions),
        ['b', 'a'],
      );
      expect(
        _orderOf([
          _row('b', created: 300, pinned: true),
          _row('a', created: 100, pinned: true),
        ], positions),
        ['b', 'a'],
      );
    });

    test('both pinned with known positions: a position AND created tie keeps the current order', () {
      final positions = {'a': 1, 'b': 1};
      expect(
        _orderOf([
          _row('a', created: 100, pinned: true),
          _row('b', created: 100, pinned: true),
        ], positions),
        ['a', 'b'],
      );
      expect(
        _orderOf([
          _row('b', created: 100, pinned: true),
          _row('a', created: 100, pinned: true),
        ], positions),
        ['b', 'a'],
      );
    });

    test('a cold-start pinned row with an unknown position keeps its place '
        '(not dragged out of the block or re-sorted by created)', () {
      // ses_pin is pinned but the list holds no position for it (a cold start
      // the read placed in place); ses_a is pinned with a KNOWN position 1.
      // The pair keeps its CURRENT relative order (the index tie-breaker) —
      // ses_pin is not demoted to unpinned (it stays in the pinned block,
      // ahead of the known row here) nor re-sorted by created (300 vs 50
      // would put ses_a first). It simply holds the place the read gave it.
      final positions = {'ses_a': 1};
      expect(
        _orderOf([
          _row('ses_pin', created: 50, pinned: true), // unknown position, idx 0
          _row('ses_a', created: 300, pinned: true), // known position 1, idx 1
        ], positions),
        ['ses_pin', 'ses_a'],
      );
      // Reversed input: the pair again keeps its CURRENT order — now ses_a
      // is first, so it stays first. The unknown row keeps *its* place
      // (index 1), it is not jumped to the front.
      expect(
        _orderOf([
          _row('ses_a', created: 300, pinned: true), // known position 1, idx 0
          _row('ses_pin', created: 50, pinned: true), // unknown position, idx 1
        ], positions),
        ['ses_a', 'ses_pin'],
      );
    });

    test('one known position + one unknown: the pair keeps its current order '
        '(the app-specific rule, not the bridge\'s)', () {
      // The app-specific rule: when EITHER row's position is unknown, the
      // rows keep their CURRENT relative order (the index tie-breaker). This
      // is the difference from the bridge's `SessionsRepository.homeListOrder`,
      // which treats an unknown position as *unpinned* and would sort the
      // known-position row first (here, created 100 < 300, so the bridge
      // would put ses_known first in *both* directions). The app does not:
      // the unknown row holds the place the read gave it.
      final positions = {'ses_known': 5};
      // Currently: unknown first, known second → that order is kept.
      expect(
        _orderOf([
          _row('ses_unknown', created: 300, pinned: true),
          _row('ses_known', created: 100, pinned: true),
        ], positions),
        ['ses_unknown', 'ses_known'],
      );
      // Currently: known first, unknown second → that order is kept too (the
      // index, not the position, decides — position 5 never gets to rank).
      expect(
        _orderOf([
          _row('ses_known', created: 100, pinned: true),
          _row('ses_unknown', created: 300, pinned: true),
        ], positions),
        ['ses_known', 'ses_unknown'],
      );
    });

    test('a pinned row with a known position sorts before an unpinned row', () {
      final positions = {'ses_pin': 1};
      expect(
        _orderOf([
          _row('ses_unpin', created: 900),
          _row('ses_pin', created: 50, pinned: true),
        ], positions),
        ['ses_pin', 'ses_unpin'],
      );
    });
  });

  group('multi-selection mode (issue #789)', () {
    test('defaults off with no multi-selection', () {
      readFresh();
      expect(list.multiSelectionMode, isFalse);
      expect(list.multiSelectedIds, isEmpty);
      expect(list.isMultiSelected('ses_1'), isFalse);
    });

    test('entering via the button activates mode with an empty selection', () {
      readFresh();
      list.enterMultiSelection();
      expect(list.multiSelectionMode, isTrue);
      expect(list.multiSelectedIds, isEmpty);
    });

    test('entering via long-press activates mode and selects that row', () {
      readFresh();
      list.enterMultiSelectionWith('ses_1');
      expect(list.multiSelectionMode, isTrue);
      expect(list.multiSelectedIds, {'ses_1'});
      expect(list.isMultiSelected('ses_1'), isTrue);
      expect(list.isMultiSelected('ses_2'), isFalse);
    });

    test('toggle adds then removes a row in multi mode', () {
      readFresh();
      list.enterMultiSelection();
      list.toggleMultiSelection('ses_1');
      list.toggleMultiSelection('ses_2');
      expect(list.multiSelectedIds, {'ses_1', 'ses_2'});
      list.toggleMultiSelection('ses_1');
      expect(list.multiSelectedIds, {'ses_2'});
    });

    test('toggle is a no-op outside multi mode', () {
      readFresh();
      list.toggleMultiSelection('ses_1');
      expect(list.multiSelectionMode, isFalse);
      expect(list.multiSelectedIds, isEmpty);
    });

    test('exiting via Done clears the selection and deactivates mode', () {
      readFresh();
      list.enterMultiSelectionWith('ses_1');
      list.toggleMultiSelection('ses_2');
      list.exitMultiSelection();
      expect(list.multiSelectionMode, isFalse);
      expect(list.multiSelectedIds, isEmpty);
    });

    test('multi-selection is independent of the single detail selection', () {
      readFresh();
      list.select(list.rows!.first); // ses_2 in the detail pane.
      list.enterMultiSelectionWith('ses_1');
      expect(list.selected?.id, 'ses_2');
      expect(list.multiSelectedIds, {'ses_1'});
      list.exitMultiSelection();
      expect(list.selected?.id, 'ses_2'); // Leaving does not touch it.
      expect(list.multiSelectedIds, isEmpty);
    });

    test('a refresh keeps still-present multi-selected rows and prunes gone '
        'ones, keeping the mode', () {
      readFresh();
      list.enterMultiSelection();
      list.toggleMultiSelection('ses_1');
      list.toggleMultiSelection('ses_2');
      list.applyRead([
        _row('ses_2', created: 300, title: 'renamed'),
        _row('ses_3', created: 400),
      ]);
      expect(list.multiSelectionMode, isTrue);
      expect(list.multiSelectedIds, {'ses_2'}); // ses_1 pruned, ses_2 kept.
    });

    test('patchRow(drop) removes the dropped id from multi-selection', () {
      readFresh();
      list.enterMultiSelection();
      list.toggleMultiSelection('ses_1');
      list.toggleMultiSelection('ses_2');
      list.patchRow('ses_1', drop: true);
      expect(list.multiSelectionMode, isTrue);
      expect(list.multiSelectedIds, {'ses_2'});
    });
  });

  group('batch helpers (issue #790)', () {
    test('multiSelectedSessions returns picked rows in rows order', () {
      list.applyRead([
        _row('ses_2', created: 300),
        _row('ses_1', created: 100),
      ]);
      list.enterMultiSelection();
      list.toggleMultiSelection('ses_1');
      list.toggleMultiSelection('ses_2');
      expect(list.multiSelectedSessions.map((s) => s.id).toList(), [
        'ses_2',
        'ses_1',
      ]);
    });

    test('activeMultiSelectedCount counts only active picked rows', () {
      list.applyRead([
        _row('ses_2', created: 300, active: true),
        _row('ses_1', created: 100),
      ]);
      list.enterMultiSelection();
      list.toggleMultiSelection('ses_1');
      expect(list.activeMultiSelectedCount, 0);
      expect(list.hasActiveMultiSelected, isFalse);
      list.toggleMultiSelection('ses_2');
      expect(list.activeMultiSelectedCount, 1);
      expect(list.hasActiveMultiSelected, isTrue);
    });

    test('batch helpers are empty before any pick', () {
      list.applyRead([_row('ses_1', created: 100, active: true)]);
      expect(list.multiSelectedSessions, isEmpty);
      expect(list.activeMultiSelectedCount, 0);
      expect(list.hasActiveMultiSelected, isFalse);
    });
  });

  group('the reload coalescing state machine (issue #268)', () {
    test('a single request starts exactly one load', () {
      // requestReload → true (start the loop). The driver runs one load.
      expect(list.requestReload(), isTrue);
      // No events arrived during the load: drainReload → false, the loop ends.
      expect(list.drainReload(), isFalse);
      list.endReload();
      // The state is cleared: a later request starts fresh (not queued).
      expect(list.requestReload(), isTrue);
      list.endReload();
    });

    test(
      'a burst during an in-flight load collapses into exactly one extra load',
      () {
        // First request starts the loop.
        expect(list.requestReload(), isTrue);
        // A burst of reload-verdict events arrives while the load is in flight.
        expect(list.requestReload(), isFalse); // queued
        expect(list.requestReload(), isFalse); // queued (same wave)
        expect(list.requestReload(), isFalse); // queued (same wave)
        // The in-flight load lands: drainReload → true, exactly ONE extra load.
        expect(list.drainReload(), isTrue);
        // That extra load runs; nothing else was queued: drainReload → false.
        expect(list.drainReload(), isFalse);
        list.endReload();
        // Two loads total, not four.
      },
    );

    test('a burst during that extra load queues one more (wave by wave)', () {
      expect(list.requestReload(), isTrue); // load 1
      list.requestReload(); // burst → queued (load 2)
      expect(list.drainReload(), isTrue); // load 2 runs
      // A second burst arrives while load 2 is in flight → load 3.
      expect(list.requestReload(), isFalse); // queued
      expect(list.drainReload(), isTrue); // load 3 runs
      // Nothing else: the loop ends.
      expect(list.drainReload(), isFalse);
      list.endReload();
    });

    test('endReload clears both in-flight and pending (a clean exit)', () {
      expect(list.requestReload(), isTrue);
      expect(list.requestReload(), isFalse); // queued behind the in-flight one
      // The loop ends (the widget unmounted, say): endReload clears everything.
      list.endReload();
      // A later request starts fresh — it must NOT be queued behind the stale
      // in-flight flag, and the stale pending flag must not fire an extra load.
      expect(list.requestReload(), isTrue);
      expect(list.drainReload(), isFalse);
      list.endReload();
    });

    test(
      'an aborted loop still clears the state (the unmount mid-load race)',
      () {
        // Request starts a load; a burst is queued; the widget unmounts before the
        // load lands (its `mounted` guard breaks the loop). The driver's `finally`
        // still runs endReload.
        expect(list.requestReload(), isTrue);
        expect(list.requestReload(), isFalse); // queued
        list.endReload(); // aborted: the finally runs
        // The state is clean: no stale flag survives to the next session.
        expect(list.requestReload(), isTrue);
        list.endReload();
      },
    );
  });
}
