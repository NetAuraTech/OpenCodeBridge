// The bounded history window (issue #449 finding #1, the approved behavior
// change #3 of #468) pinned at its own seam: the pure [SlidingWindow] the
// structured view's live-state notifier owns.
//
// The window is a pure data module — it holds the windowed message list and
// the cursor bookkeeping and knows nothing about the view or the timers. So
// its contract is testable flat, with no widget, no provider, no events:
//   (a) eviction drops whole pages from the OLDEST end only;
//   (b) the window keeps whatever it is not told to evict (a scrolled-up
//       reader is never evicted under — the caller simply does not evict then);
//   (c) eviction is reversible through the cursor: the dropped page's content
//       comes back, identical, when it is re-fetched with the restored
//       `oldestCursor`;
//   (d) the window bounds the list to the newest N (plus page granularity);
//   (e) the reseed callback fires exactly when the list changes, so the
//       notifier's id→index map and compaction marker can never survive an
//       eviction stale.
//
// The turn group is never evicted (the cursor chain is not defined inside a
// page); only the lazy-load's older pages are. The pure turn-window
// derivations (row_projection / turn_stats / turn_active) consume the window's
// `messages` and are unaffected — their own flat tests stay unchanged.

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/presentation/structured/sliding_window.dart';

SessionMessage _m(String id) =>
    SessionMessage(id: id, role: 'assistant', text: 'text-$id');

Page _pg(List<SessionMessage> messages, String? nextCursor) =>
    Page(messages, nextCursor);

List<String> _ids(List<SessionMessage> messages) =>
    [for (final m in messages) m.id ?? ''];

void main() {
  group('bounded window (issue #449 finding #1)', () {
    // A three-link chain: turn (newest) → page B → page A (oldest).
    //   turn = [t0, t1],  continuation 'to-b'   (the page older than the turn)
    //   page B = [b0..b2], continuation 'to-a'  (the page older than B)
    //   page A = [a0..a2], continuation null    (the oldest the service knows)
    SlidingWindow loadedChain({int limit = 6}) {
      final window = SlidingWindow(limit: limit);
      window.applyTurn(
        turn: [_m('t0'), _m('t1')],
        turnNextCursor: 'to-b',
        reseed: () {},
      );
      window.prependPage(page: _pg([_m('b0'), _m('b1'), _m('b2')], 'to-a'), reseed: () {});
      window.prependPage(page: _pg([_m('a0'), _m('a1'), _m('a2')], null), reseed: () {});
      return window;
    }

    test('(a) eviction drops whole pages from the oldest end only', () {
      final window = loadedChain(limit: 6); // window = 8, bound 6
      expect(_ids(window.messages), ['a0', 'a1', 'a2', 'b0', 'b1', 'b2', 't0', 't1']);

      window.evict(reseed: () {});

      // The OLDEST page (a*) is dropped; page B and the turn are kept whole.
      expect(_ids(window.messages), ['b0', 'b1', 'b2', 't0', 't1']);
      // Nothing newer was touched: the turn (the newest) is intact.
      expect(_ids(window.messages).last, 't1');
    });

    test('(a) eviction never evicts the turn group, even below the bound', () {
      // A turn wider than the bound is kept whole (the cursor chain is not
      // defined inside a page; keeping the newest content is the safe side).
      final window = SlidingWindow(limit: 2);
      window.applyTurn(
        turn: [_m('t0'), _m('t1'), _m('t2'), _m('t3')],
        turnNextCursor: null,
        reseed: () {},
      );
      window.evict(reseed: () {});
      expect(_ids(window.messages), ['t0', 't1', 't2', 't3']);
      expect(window.canEvict, isFalse);
    });

    test('(b) the window keeps what it is not told to evict', () {
      // A reader scrolled up is never evicted under: the notifier simply does
      // not call evict while the reader is not at the newest end, so the
      // loaded pages the reader is reading stay. The window honours that —
      // it only evicts when evict is called.
      final window = loadedChain(limit: 6);
      // No evict: the full chain (8) is kept, including the oldest page.
      expect(_ids(window.messages).first, 'a0');
      expect(_ids(window.messages).last, 't1');
      expect(window.messages.length, 8);
    });

    test('(c) eviction is reversible through the cursor', () {
      final window = loadedChain(limit: 6);
      final before = List<SessionMessage>.of(window.messages);
      window.evict(reseed: () {});
      // The dropped page (a*) is now one cursor back: the window's oldest
      // cursor is the one that re-fetches it.
      expect(window.oldestCursor, 'to-a');
      expect(window.oldestLoaded, isFalse);

      // The lazy load re-fetches with that cursor (identical content: the
      // service's page A) and prepends it.
      window.prependPage(page: _pg([_m('a0'), _m('a1'), _m('a2')], null), reseed: () {});

      // The content is back, identical, and the window is coherent again.
      expect(window.messages, before);
      expect(window.oldestCursor, isNull);
      expect(window.oldestLoaded, isTrue);
    });

    test('(d) the window bounds the list to the newest N (plus a page)', () {
      // Many loaded pages; the reader is back at the newest end and evicts.
      final window = SlidingWindow(limit: 4);
      window.applyTurn(turn: [_m('t0')], turnNextCursor: 'p1', reseed: () {});
      // Four 2-message loaded pages, oldest first (p4 is the oldest).
      window.prependPage(page: _pg([_m('p1-0'), _m('p1-1')], 'p2'), reseed: () {});
      window.prependPage(page: _pg([_m('p2-0'), _m('p2-1')], 'p3'), reseed: () {});
      window.prependPage(page: _pg([_m('p3-0'), _m('p3-1')], 'p4'), reseed: () {});
      window.prependPage(page: _pg([_m('p4-0'), _m('p4-1')], null), reseed: () {});
      expect(window.messages.length, 9); // before the bound was applied

      window.evict(reseed: () {});

      // Bounded: down to the newest 4 (the turn + the newest loaded page),
      // never the whole 9; the oldest pages are gone.
      expect(window.messages.length, lessThanOrEqualTo(4));
      expect(_ids(window.messages), contains('t0')); // the newest stays
      expect(_ids(window.messages), isNot(contains('p4-0'))); // the oldest is evicted
      expect(_ids(window.messages), isNot(contains('p3-0')));
    });

    test('(e) reseed fires exactly when the list changes', () {
      final window = SlidingWindow(limit: 6);
      var seeds = 0;
      window.applyTurn(turn: [_m('t0')], turnNextCursor: 'b', reseed: () => seeds++);
      expect(seeds, 1, reason: 'applyTurn reseeds (a new authoritative list)');

      window.prependPage(page: _pg([_m('b0'), _m('b1')], null), reseed: () => seeds++);
      expect(seeds, 2, reason: 'prependPage reseeds (the page was prepended)');

      // An evict that drops nothing (already under the bound) does NOT reseed.
      window.evict(reseed: () => seeds++);
      expect(seeds, 2, reason: 'a no-op evict does not reseed');

      // An evict that actually drops a page DOES reseed.
      final w2 = SlidingWindow(limit: 2);
      w2.applyTurn(turn: [_m('t0')], turnNextCursor: 'b', reseed: () {});
      w2.prependPage(page: _pg([_m('b0'), _m('b1'), _m('b2')], null), reseed: () {});
      expect(w2.messages.length, 4);
      var w2seeds = 0;
      w2.evict(reseed: () => w2seeds++);
      expect(w2seeds, 1, reason: 'an evict that drops a page reseeds');
      // Bounded to the turn (one message): the loaded page is gone.
      expect(w2.messages.length, 1);
      expect(_ids(w2.messages), ['t0']);
    });

    test('applyTurn (a normalize) resets the loaded-page chain', () {
      final window = loadedChain(limit: 6);
      expect(window.canEvict, isTrue);
      // A turn-boundary normalize re-reads the newest pages and restarts the
      // older chain from there (the earlier behavior: the older pages are
      // dropped on a normalize too).
      window.applyTurn(turn: [_m('t9')], turnNextCursor: 'new-older', reseed: () {});
      expect(_ids(window.messages), ['t9']);
      expect(window.canEvict, isFalse);
      expect(window.oldestCursor, 'new-older');
      expect(window.oldestLoaded, isFalse);
    });

    test('a freshly-installed turn under the bound never over-evicts', () {
      final window = SlidingWindow(limit: 100);
      window.applyTurn(turn: [_m('t0'), _m('t1')], turnNextCursor: null, reseed: () {});
      window.evict(reseed: () {});
      expect(_ids(window.messages), ['t0', 't1']);
    });
  });
}
