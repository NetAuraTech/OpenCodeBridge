// The structured view's event window (issue #712, spec #698 candidate 10)
// pinned at its own seam: the [EventWindow] the `LiveSession` notifier owns —
// the bounded history window plus the live state the incremental event updates
// keep over it.
//
// The module is pure window state (it knows nothing about the view, the
// provider, the timers, or the scroll), so its contract is testable flat, with
// no widget and no events — only the [onChanged] port counted:
//   (a) the reseed flavors: an incremental change re-indexes the maps only;
//       an authoritative read re-anchors the compaction marker and the
//       part-boundary buffers;
//   (b) the coalesced flush: the delta buffers do not notify; the flush
//       applies the burst in one pass;
//   (c) the tool cards are keyed by the (message id, tool id) pair (issue
//       #426);
//   (d) the compaction marker and the in-flight flag;
//   (e) the retry-state sync (issue #156);
//   (f) the eviction guard: evict does nothing (and does not notify) when no
//       loaded page dropped;
//   (g) the context gauge (issue #122).
//
// The bounded-list contract itself (the eviction, the cursor chain, the bound)
// is the pure [SlidingWindow]'s, pinned by sliding_window_test.dart; this file
// pins the event-window contract built on top of it.

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/presentation/structured/event_window.dart';
import 'package:opencodebridge/sessions/presentation/structured/sliding_window.dart';

SessionMessage _m(String id, {String role = 'assistant'}) =>
    SessionMessage(id: id, role: role, text: 'text-$id');

Page _pg(List<SessionMessage> messages, String? nextCursor) =>
    Page(messages, nextCursor);

List<String> _ids(List<SessionMessage> messages) => [
  for (final m in messages) m.id ?? '',
];

void main() {
  group('event window (issue #712)', () {
    /// A three-link chain: turn (newest) → page B → page A (oldest), the same
    /// shape sliding_window_test.dart uses, installed through the module.
    EventWindow loadedChain({int limit = 6}) {
      final window = EventWindow(onChanged: () {}, limit: limit);
      window.installTurn(turn: [_m('t0'), _m('t1')], turnNextCursor: 'to-b');
      window.prependPage(page: _pg([_m('b0'), _m('b1'), _m('b2')], 'to-a'));
      window.prependPage(page: _pg([_m('a0'), _m('a1'), _m('a2')], null));
      return window;
    }

    test('(a) an authoritative install re-anchors the maps', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [_m('t0'), _m('t1')], turnNextCursor: 'to-b');
      expect(_ids(window.messages), ['t0', 't1']);
      expect(window.liveMessageIds, {'t0', 't1'});
      // A fresh read resets the loaded-page chain: the turn's continuation is
      // the only cursor.
      expect(window.oldestCursor, 'to-b');
      expect(window.oldestLoaded, isFalse);
    });

    test('(a) an incremental append re-indexes the maps only', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [_m('t0'), _m('t1')], turnNextCursor: 'to-b');
      window.append(_m('t2'));
      expect(_ids(window.messages), ['t0', 't1', 't2']);
      expect(window.liveMessageIds, {'t0', 't1', 't2'});
      // The append rides the turn group: the cursor is untouched.
      expect(window.oldestCursor, 'to-b');
    });

    test('(a) an in-place replace re-indexes the maps only', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [_m('t0'), _m('t1')], turnNextCursor: 'to-b');
      window.replaceAt(
        1,
        SessionMessage(id: 't1', role: 'assistant', text: 'replaced'),
      );
      expect(window.messages[1].text, 'replaced');
      expect(window.liveMessageIds, {'t0', 't1'});
    });

    test('(a) an authoritative read re-derives the compaction marker', () {
      final window = EventWindow(onChanged: () {});
      // A history ending in the compaction marker (past the idle marker that
      // closed the turn — the same shape reindexHistory tolerates).
      window.installTurn(
        turn: [
          _m('u0', role: 'user'),
          _m('a0'),
          _m('c0', role: 'compaction'),
        ],
        turnNextCursor: null,
      );
      expect(window.compactionIndex, 2);
      // A fresh authoritative read re-derives it from the new list.
      window.installTurn(
        turn: [
          _m('u1', role: 'user'),
          _m('a1'),
        ],
        turnNextCursor: null,
      );
      expect(window.compactionIndex, isNull);
    });

    test('(a) an authoritative read ends a streaming compaction', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [_m('u0', role: 'user')], turnNextCursor: null);
      window.bufferCompactionDelta('summar');
      expect(window.compacting, isTrue);
      // The re-read is the service's authoritative word: the flag ends.
      window.installTurn(turn: [_m('u0', role: 'user')], turnNextCursor: null);
      expect(window.compacting, isFalse);
    });

    test(
      '(b) the delta buffers do not notify; the flush applies the burst',
      () {
        var bumps = 0;
        final window = EventWindow(onChanged: () => bumps++);
        window.installTurn(turn: [], turnNextCursor: null);
        final before = bumps;
        // The part start notifies (the former `_applyPartStarted` did).
        window.applyPartStarted('m1', reasoning: false);
        expect(bumps, greaterThan(before));
        // The buffered tokens do not notify — the flush notifies once.
        window.bufferPartDelta('m1', 'hello ', reasoning: false);
        window.bufferPartDelta('m1', 'world', reasoning: false);
        expect(window.hasPendingDeltas, isTrue);
        expect(bumps, before + 1);
        // The flush applies the burst in one pass.
        window.applyPendingDeltas();
        expect(window.messages.single.text, 'hello world');
        expect(window.hasPendingDeltas, isFalse);
      },
    );

    test('(b) a part-boundary newline joins the next part', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      window.applyPartStarted('m1', reasoning: false);
      window.bufferPartDelta('m1', 'first', reasoning: false);
      // A second part on the same message: the next delta is joined with the
      // boundary newline.
      window.applyPartStarted('m1', reasoning: false);
      window.bufferPartDelta('m1', 'second', reasoning: false);
      window.applyPendingDeltas();
      expect(window.messages.single.text, 'first\nsecond');
    });

    test('(b) a part start on prior content arms the boundary newline', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      window.applyPartStarted('m1', reasoning: false);
      window.bufferPartDelta('m1', 'first', reasoning: false);
      // The part start sees the buffered delta: the newline is armed even
      // though nothing was flushed yet.
      window.applyPartStarted('m1', reasoning: false);
      window.bufferPartDelta('m1', 'second', reasoning: false);
      window.applyPendingDeltas();
      expect(window.messages.single.text, 'first\nsecond');
    });

    test('(b) reasoning deltas buffer separately from text deltas', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      window.applyPartStarted('m1', reasoning: true);
      window.bufferPartDelta('m1', 'think', reasoning: true);
      window.applyPartStarted('m1', reasoning: false);
      window.bufferPartDelta('m1', 'say', reasoning: false);
      window.applyPendingDeltas();
      final message = window.messages.single;
      expect(message.reasoning, 'think');
      expect(message.text, 'say');
    });

    test(
      '(b) dropStreamed clears the buffers an authoritative read replaces',
      () {
        final window = EventWindow(onChanged: () {});
        window.installTurn(turn: [], turnNextCursor: null);
        window.bufferPartDelta('m1', 'leftover', reasoning: false);
        expect(window.hasPendingDeltas, isTrue);
        window.dropStreamed();
        expect(window.hasPendingDeltas, isFalse);
        window.applyPendingDeltas();
        // Nothing applied: the buffers were dropped.
        expect(window.messages.single.text, isNull);
      },
    );

    test('(c) a tool card is keyed by the (message id, tool id) pair', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      const refA = (messageId: 'm1', toolId: 'tool-1');
      const refB = (messageId: 'm2', toolId: 'tool-1');
      // The same tool id on two messages: two distinct cards (issue #426).
      window.applyToolInputStarted(refA, 'bash');
      window.applyToolInputStarted(refB, 'read');
      expect(window.messages.length, 2);
      expect(window.messages[0].tools.single.name, 'bash');
      expect(window.messages[1].tools.single.name, 'read');
      // Updating one card leaves the other alone.
      window.applyToolFailed(refA, 'boom');
      expect(window.messages[0].tools.single.status, 'error');
      expect(window.messages[0].tools.single.error, 'boom');
      expect(window.messages[1].tools.single.status, 'running');
    });

    test('(c) a tool card settles on the success event', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      const ref = (messageId: 'm1', toolId: 'tool-1');
      window.applyToolInputStarted(ref, 'edit');
      window.applyToolInput(ref, {'path': 'x.dart'});
      window.applyToolSuccess(ref, patch: '@@ patch @@', answers: null);
      final tool = window.messages.single.tools.single;
      expect(tool.status, 'completed');
      expect(tool.patch, '@@ patch @@');
      expect(tool.input, {'path': 'x.dart'});
    });

    test('(c) a write tool synthesizes its diff as the patch fallback', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      const ref = (messageId: 'm1', toolId: 'tool-1');
      window.applyToolInputStarted(ref, 'write');
      window.applyToolInput(ref, {'path': 'x.dart', 'content': 'hi'});
      window.applyToolSuccess(ref, patch: null, answers: null);
      final tool = window.messages.single.tools.single;
      expect(tool.status, 'completed');
      // The write tool's patch falls back to the synthesized diff.
      expect(tool.patch, isNotNull);
    });

    test('(d) the compaction marker streams and settles', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      window.bufferCompactionDelta('summar');
      window.bufferCompactionDelta('izing');
      expect(window.compacting, isTrue);
      expect(window.compactionIndex, 0);
      // The ended event carries the full summary: the marker settles on it.
      window.applyCompactionEnded('summarizing');
      expect(window.compacting, isFalse);
      expect(window.messages.single.role, 'compaction');
      expect(window.messages.single.text, 'summarizing');
    });

    test('(d) an ended compaction with no text leaves the marker alone', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      window.applyCompactionEnded(null);
      expect(window.compacting, isFalse);
      // The payload carries no summary: no marker is ensured (the faithful
      // port of the former `_applyCompactionEnded`).
      expect(window.messages, isEmpty);
    });

    test('(e) the retry-state sync moves the in-flight fields', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(
        turn: [
          SessionMessage(
            id: 'm1',
            role: 'assistant',
            text: 'partial',
            retry: MessageRetry(
              attempt: 1,
              at: 1000,
              error: StructuredError(
                type: 'provider.rate-limit',
                message: 'slow down',
              ),
            ),
          ),
        ],
        turnNextCursor: null,
      );
      // The poll's fresh read: no retry, a landed error.
      final changed = window.syncLiveRetryState([
        SessionMessage(id: 'm1', role: 'assistant', text: 'partial'),
      ]);
      expect(changed, isTrue);
      expect(window.messages.single.retry, isNull);
      // A no-op sync reports unchanged.
      expect(window.syncLiveRetryState([window.messages.single]), isFalse);
    });

    test('(e) the retry-state sync skips ids the window does not know', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [_m('m1')], turnNextCursor: null);
      final changed = window.syncLiveRetryState([
        SessionMessage(id: 'unknown', role: 'assistant', text: 'x'),
      ]);
      expect(changed, isFalse);
      expect(window.messages.length, 1);
    });

    test('(f) evict does nothing when no loaded page dropped', () {
      var bumps = 0;
      final window = EventWindow(onChanged: () => bumps++);
      window.installTurn(turn: [_m('t0')], turnNextCursor: 'to-b');
      final before = bumps;
      // No loaded page: nothing drops, nothing notifies.
      window.evict();
      expect(bumps, before);
      expect(window.canEvict, isFalse);
      expect(_ids(window.messages), ['t0']);
    });

    test('(f) evict drops the oldest pages down to the bound', () {
      final window = loadedChain();
      // 8 messages, bound 6: the oldest page (a*) drops.
      window.evict();
      expect(_ids(window.messages), ['b0', 'b1', 'b2', 't0', 't1']);
      // The cursor is restored to the dropped page's continuation.
      expect(window.oldestCursor, 'to-a');
    });

    test('(f) evict re-indexes the maps after the head shift', () {
      final window = loadedChain();
      window.evict();
      // The in-flight message survived the eviction: its index is re-derived.
      expect(
        window.liveMessageIds,
        containsAll(['b0', 'b1', 'b2', 't0', 't1']),
      );
      expect(window.messages[0].id, 'b0');
    });

    test('(g) the context gauge seeds from the history', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(
        turn: [
          SessionMessage(id: 'u0', role: 'user'),
          SessionMessage(id: 'a0', role: 'assistant', contextTokens: 1234),
        ],
        turnNextCursor: null,
      );
      window.seedContextUsed();
      expect(window.contextUsed, 1234);
    });

    test('(g) the context gauge is moved by the step end', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(turn: [], turnNextCursor: null);
      window.applyStepStarted('m1', 100);
      window.applyStepStreamed('m1', 200);
      window.applyStepEnded(
        'm1',
        300,
        outputTokens: 10,
        reasoningTokens: 5,
        contextTokens: 999,
      );
      expect(window.contextUsed, 999);
      final message = window.messages.single;
      expect(message.created, 100);
      expect(message.streamed, 200);
      expect(message.completed, 300);
      expect(message.outputTokens, 10);
      expect(message.reasoningTokens, 5);
    });

    test('(g) the gauge does not re-seed once moved', () {
      final window = EventWindow(onChanged: () {});
      window.installTurn(
        turn: [SessionMessage(id: 'a0', role: 'assistant', contextTokens: 1)],
        turnNextCursor: null,
      );
      window.applyStepEnded('m1', 300, contextTokens: 999);
      expect(window.contextUsed, 999);
      // A later seed does not overwrite the streamed value.
      window.seedContextUsed();
      expect(window.contextUsed, 999);
    });

    test('(h) the reads expose the window facts', () {
      final window = loadedChain();
      expect(window.messages.length, 8);
      // The whole history is loaded: the oldest page is the oldest the
      // service knows (its continuation is null).
      expect(window.oldestLoaded, isTrue);
      expect(window.oldestCursor, isNull);
      expect(window.canEvict, isTrue);
      expect(window.contextUsed, isNull);
    });
  });
}
