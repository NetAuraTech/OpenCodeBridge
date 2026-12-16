// The structured view's event-window widget tests (issue #712's split of the
// 9,083-line structured_view_test.dart): the event stream driven through the
// REAL widget — the live notifier's [EventWindow] (event_window.dart) — on the
// scripted fake repository and the fake shared SSE source.
//
// Two groups moved here from structured_view_test.dart, both driven through
// the real view:
//   - the event-stream group: the SSE dispatch the notifier routes to the
//     event window (the streamed parts, the coalesced flush, the tool cards,
//     the compaction, the per-step stats, the usage, the session filter);
//   - the bounded-history-window group (issue #468, behavior change #3): the
//     window, its cursor chain, and its reseeded live maps as the view
//     delivers them — the flat event_window_test pins the module's own
//     contract, sliding_window_test the pure window.
//
// The shared harness (the fakes, the pump helpers, the fixture constants)
// lives in test/support/structured_view_harness.dart; the module's own flat
// contract in event_window_test.dart.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/presentation/structured/compaction_pane.dart';

import '../../../support/structured_view_harness.dart';

void main() {
  group('StructuredSessionScreen event stream (issue #468)', () {
    testWidgets('session.usage.updated moves the cost bar from the payload, '
        'without a re-fetch', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      final events = await pump(tester, client: client);

      expect(find.text('Cost \$0.0000'), findsOneWidget);

      events.add(
        event(
          'session.usage.updated',
          aggregateID: 'ses_1',
          data: const {
            'sessionID': 'ses_1',
            'cost': 0.0123,
            'tokens': {
              'input': 10,
              'output': 20,
              'reasoning': 0,
              'cache': {'read': 0, 'write': 0},
            },
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Cost \$0.0123'), findsOneWidget);
      expect(find.text('10 in · 20 out'), findsOneWidget);
      expect(client.detailCalls, 1);
    });

    testWidgets('session.execution.succeeded refreshes the history', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        messageLists: const [
          <SessionMessage>[],
          <SessionMessage>[SessionMessage(role: 'assistant', text: 'done')],
        ],
      );
      final events = await pump(tester, client: client);

      expect(find.text('No messages yet.'), findsOneWidget);

      events.add(event('session.execution.succeeded', aggregateID: 'ses_1'));
      await tester.pump();
      await tester.pump();

      expect(find.text('done'), findsOneWidget);
    });

    testWidgets(
      'session.execution.started re-fetches, so a prompt sent from another '
      'client is visible without a reload',
      (tester) async {
        // A client that did not send the prompt: its history is stale until
        // the turn-start re-fetch brings in the user message the other
        // client sent (the service persists it before the turn starts).
        final client = FakeClient(
          details: const [detailIdle],
          messageLists: const [
            <SessionMessage>[],
            <SessionMessage>[
              SessionMessage(role: 'user', text: 'sent from the other client'),
            ],
          ],
        );
        final events = await pump(tester, client: client);

        expect(find.text('No messages yet.'), findsOneWidget);
        expect(client.messageCalls, 1);

        events.add(event('session.execution.started', aggregateID: 'ses_1'));
        await tester.pump();
        await tester.pump();

        expect(client.messageCalls, 2);
        expect(find.text('sent from the other client'), findsOneWidget);
      },
    );

    testWidgets(
      'the optimistic append is skipped when the turn-start re-fetch already '
      'brought in the user message',
      (tester) async {
        // The send POST is held in flight (promptGate) so the `started`
        // re-fetch can land between the POST resolving and the local append —
        // the race that would otherwise show the prompt twice.
        final promptGate = Completer<void>();
        final client = FakeClient(
          details: const [detailIdle],
          messageLists: const [
            <SessionMessage>[],
            <SessionMessage>[SessionMessage(role: 'user', text: 'keep going')],
          ],
          promptGate: promptGate,
        );
        final events = await pump(tester, client: client);

        await tester.enterText(find.byKey(promptInput), 'keep going');
        // Enter sends the prompt (the Send button is now the Stop control).
        await pressEnter(tester);
        await tester.pump();
        expect(client.prompts, isEmpty); // The POST is still in flight.

        events.add(event('session.execution.started', aggregateID: 'ses_1'));
        await tester.pump();
        await tester.pump();
        // The re-fetch brought in the service's copy of the user message;
        // the field still carries the text until the POST resolves.
        expect(client.messageCalls, 2);
        expect(find.text('keep going').evaluate().length, 2);

        promptGate.complete();
        await tester.pump();
        await tester.pump();

        expect(client.prompts, const [('ses_1', 'keep going', null, null)]);
        expect(promptText(tester), isEmpty);
        // The single service copy stands — the local append was skipped.
        expect(find.text('keep going'), findsOneWidget);
      },
    );

    testWidgets(
      'text deltas grow the in-flight message live, without a re-fetch',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        final events = await pump(tester, client: client);

        events.add(event('session.execution.started', aggregateID: 'ses_1'));
        events.add(
          event(
            'session.text.started',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'msg_1'},
          ),
        );
        for (final delta in ['Hel', 'lo']) {
          events.add(
            event(
              'session.text.delta',
              aggregateID: 'ses_1',
              data: {
                'assistantMessageID': 'msg_1',
                'ordinal': 0,
                'delta': delta,
              },
            ),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.text('Assistant · working…'), findsOneWidget);
        expect(find.text('Hello'), findsOneWidget);
        // The only re-fetch is the turn-start one: the initial load plus the
        // `session.execution.started` normalize. The text deltas themselves
        // grow the in-flight message live and fetch nothing.
        expect(client.messageCalls, 2);
        expect(client.detailCalls, 2);
        expect(client.permissionCalls, 2);
      },
    );

    testWidgets('reasoning and text parts stream into separate fields', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      final events = await pump(tester, client: client);

      events.add(
        event(
          'session.reasoning.started',
          aggregateID: 'ses_1',
          data: const {'assistantMessageID': 'msg_1'},
        ),
      );
      events.add(
        event(
          'session.reasoning.delta',
          aggregateID: 'ses_1',
          data: const {
            'assistantMessageID': 'msg_1',
            'ordinal': 0,
            'delta': 'think',
          },
        ),
      );
      events.add(
        event(
          'session.text.started',
          aggregateID: 'ses_1',
          data: const {'assistantMessageID': 'msg_1'},
        ),
      );
      events.add(
        event(
          'session.text.delta',
          aggregateID: 'ses_1',
          data: const {
            'assistantMessageID': 'msg_1',
            'ordinal': 0,
            'delta': 'done',
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.text('think'), findsOneWidget);
      expect(find.text('done'), findsOneWidget);
      expect(
        find.text('think\ndone'),
        findsNothing,
        reason: 'reasoning and text never join into one block',
      );

      // The reasoning block is styled (gray) and indented to the left;
      // the text block is not. The markdown span carries the gray.
      final reasoningText = tester.widget<Text>(find.text('think'));
      expect(reasoningText.textSpan?.style?.color, isNotNull);
      final paddings = tester.widgetList<Padding>(
        find.ancestor(of: find.text('think'), matching: find.byType(Padding)),
      );
      expect(
        paddings.map((p) => p.padding),
        contains(const EdgeInsets.only(top: 2, left: 16)),
      );
      final textBlock = tester.widget<Text>(find.text('done'));
      expect(textBlock.style, isNull);

      // The text block sits a little further below the dimmed reasoning
      // than it would without one, so the two read as separate blocks.
      final textPaddings = tester.widgetList<Padding>(
        find.ancestor(of: find.text('done'), matching: find.byType(Padding)),
      );
      expect(
        textPaddings.map((p) => p.padding),
        contains(const EdgeInsets.only(top: 12)),
      );
    });

    testWidgets(
      'a turn running when the view opens streams into the loaded message',
      (tester) async {
        final client = FakeClient(
          details: const [detailIdle],
          messages: const [
            SessionMessage(id: 'msg_1', role: 'assistant', text: 'Hel'),
          ],
        );
        final events = await pump(tester, client: client);

        events.add(
          event(
            'session.text.delta',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'ordinal': 0,
              'delta': 'lo',
            },
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.text('Hello'), findsOneWidget);
        // The turn is running (opened mid-turn), so the in-flight assistant
        // shows it working.
        expect(find.text('Assistant · working…'), findsOneWidget);
        expect(client.messageCalls, 1);
      },
    );

    testWidgets(
      'live overlays change only their own fields: the row\'s in-flight retry '
      'survives a text delta, a tool card, and a step stat (issue #264)',
      (tester) async {
        // The row the overlays land on: an in-flight assistant that already
        // carries the provider's in-flight retry (issue #156). The load brings
        // it in; each overlay changes 1–3 of its own fields and must keep the
        // rest — so the retry (a live-only field none of them touch) survives.
        final client = FakeClient(
          details: const [detailIdle],
          messages: const [
            SessionMessage(role: 'user', text: 'go'),
            SessionMessage(
              id: 'msg_1',
              role: 'assistant',
              text: 'Hel',
              retry: MessageRetry(
                attempt: 2,
                at: 1794332643505,
                error: StructuredError(
                  type: 'provider.rate-limit',
                  message: 'retry me',
                  status: 429,
                ),
              ),
            ),
          ],
        );
        final events = await pump(tester, client: client);
        final noticeKey = const ValueKey('message-retry');

        // The in-flight retry shows from the loaded row alone.
        expect(find.byKey(noticeKey), findsOneWidget);
        expect(find.textContaining('Retry due · attempt 2'), findsOneWidget);

        // The delta flush grows the text — a content update that touches only
        // the text; the retry notice must survive the rebuild.
        events.add(
          event(
            'session.text.delta',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'msg_1', 'delta': 'lo'},
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('Hello'), findsOneWidget);
        expect(find.byKey(noticeKey), findsOneWidget);

        // A tool-card append touches only the tools list: the retry survives.
        events.add(
          event(
            'session.tool.input.started',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'id': 'tool_1',
              'name': 'shell',
            },
          ),
        );
        await tester.pump();
        expect(find.byKey(noticeKey), findsOneWidget);

        // A step stat touches only the five turn-stats fields: the retry
        // survives.
        events.add(
          event(
            'session.step.streamed',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'msg_1'},
          ),
        );
        await tester.pump();
        expect(find.byKey(noticeKey), findsOneWidget);
        await events.close();
      },
    );

    testWidgets(
      'deltas coalesce: buffered until the flush, one rebuild for a burst',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        final events = await pump(tester, client: client);

        for (final delta in ['Hel', 'lo']) {
          events.add(
            event(
              'session.text.delta',
              aggregateID: 'ses_1',
              data: {
                'assistantMessageID': 'msg_1',
                'ordinal': 0,
                'delta': delta,
              },
            ),
          );
        }
        // No flush has run: the burst sits in the buffer, unrendered.
        await tester.pump();
        expect(find.text('Hello'), findsNothing);
        // The flush period elapses: one rebuild applies the whole burst.
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('Hello'), findsOneWidget);
      },
    );

    testWidgets('a durable-seq gap for this session re-fetches the state', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      final gaps = StreamController<SessionGap>.broadcast();
      await pump(tester, client: client, gaps: gaps.stream);
      expect(client.messageCalls, 1);

      gaps.add(
        const SessionGap(aggregateID: 'ses_other', lastSeen: 1, received: 3),
      );
      await tester.pump();
      expect(client.messageCalls, 1); // Another session: ignored.

      gaps.add(
        const SessionGap(aggregateID: 'ses_1', lastSeen: 1, received: 4),
      );
      await tester.pump();
      await tester.pump();
      expect(client.messageCalls, 2);
      await gaps.close();
    });

    testWidgets('tool events update the in-flight tool card live', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      final events = await pump(tester, client: client);

      events.add(
        event(
          'session.tool.input.started',
          aggregateID: 'ses_1',
          data: const {
            'assistantMessageID': 'msg_1',
            'id': 't1',
            'name': 'shell',
          },
        ),
      );
      events.add(
        event(
          'session.tool.input.ended',
          aggregateID: 'ses_1',
          data: const {
            'assistantMessageID': 'msg_1',
            'id': 't1',
            'text': '{"command":"ls"}',
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('shell · running'), findsOneWidget);
      // The input is decoded to a map, so the card settles on the readable
      // line (issue #63), not the raw JSON.
      expect(find.text('ls'), findsOneWidget);
      expect(find.textContaining('"command"'), findsNothing);

      events.add(
        event(
          'session.tool.success',
          aggregateID: 'ses_1',
          data: const {'assistantMessageID': 'msg_1', 'id': 't1'},
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('shell · completed'), findsOneWidget);
      expect(client.messageCalls, 1);
    });

    testWidgets(
      'tool ids reused across messages each open their own card (issue #426)',
      (tester) async {
        // Some providers name their tool calls per assistant message, not
        // globally (hipfire: the first call of every message is `call_0`):
        // the structured view must key its live cards by the (message, tool)
        // pair — the bridge's PartRef — or the second message's card is
        // dropped and its follow-up events land on the first message's card.
        final client = FakeClient(details: const [detailIdle]);
        final events = await pump(tester, client: client);

        // The first message's call_0: a shell run.
        events.add(
          event(
            'session.tool.input.started',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'id': 'call_0',
              'name': 'shell',
            },
          ),
        );
        events.add(
          event(
            'session.tool.input.ended',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'id': 'call_0',
              'text': '{"command":"ls"}',
            },
          ),
        );
        await tester.pump();
        await tester.pump();

        // The next message's call_0: a read — a distinct card, not an
        // update of the shell's.
        events.add(
          event(
            'session.tool.input.started',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_2',
              'id': 'call_0',
              'name': 'read',
            },
          ),
        );
        events.add(
          event(
            'session.tool.input.ended',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_2',
              'id': 'call_0',
              'text': '{"path":"/b.txt"}',
            },
          ),
        );
        events.add(
          event(
            'session.tool.success',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'msg_2', 'id': 'call_0'},
          ),
        );
        await tester.pump();
        await tester.pump();

        // Two distinct cards, one per message: each call's input and status
        // resolve to its own call.
        expect(find.text('shell · running'), findsOneWidget);
        expect(find.text('ls'), findsOneWidget);
        expect(find.text('read · completed'), findsOneWidget);
        expect(find.text('/b.txt'), findsOneWidget);
        // The shell's card was not clobbered by the read's events.
        expect(find.textContaining('"path"'), findsNothing);
      },
    );

    testWidgets(
      'a reopened mid-turn history resolves a late tool event to the right '
      'reused-id card (issue #426)',
      (tester) async {
        // The same per-message ids seen from the history: a session opened
        // mid-turn whose loaded history already carries two assistant
        // messages whose tool calls are both `call_0`. The seed keys the
        // cards by the (message, tool) pair, so a late success for the first
        // message's call must settle its own card — not the second's.
        final client = FakeClient(
          details: const [detailIdle],
          messages: const [
            SessionMessage(role: 'user', text: 'go'),
            SessionMessage(
              id: 'msg_1',
              role: 'assistant',
              tools: [ToolCall(id: 'call_0', name: 'shell', status: 'running')],
            ),
            SessionMessage(
              id: 'msg_2',
              role: 'assistant',
              tools: [
                ToolCall(
                  id: 'call_0',
                  name: 'read',
                  status: 'running',
                  input: {'path': '/b.txt'},
                ),
              ],
            ),
          ],
        );
        final events = await pump(tester, client: client);

        // Both cards render from the history, one per message.
        expect(find.text('shell · running'), findsOneWidget);
        expect(find.text('read · running'), findsOneWidget);
        expect(find.text('/b.txt'), findsOneWidget);

        // The first message's call_0 settles late (its success crossed the
        // wire after the view opened).
        events.add(
          event(
            'session.tool.success',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'msg_1', 'id': 'call_0'},
          ),
        );
        await tester.pump();
        await tester.pump();

        // Only the first message's card settled; the second's running card
        // is untouched.
        expect(find.text('shell · completed'), findsOneWidget);
        expect(find.text('read · running'), findsOneWidget);
        expect(find.text('read · completed'), findsNothing);
      },
    );

    testWidgets(
      'a question tool settles on the answers from its success event',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        final events = await pump(tester, client: client);

        events.add(
          event(
            'session.tool.input.started',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'id': 'q1',
              'name': 'question',
            },
          ),
        );
        events.add(
          event(
            'session.tool.input.ended',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'id': 'q1',
              'text': '{"questions":[{"question":"Ship it?"}]}',
            },
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('question · running'), findsOneWidget);
        expect(find.text('Ship it?'), findsOneWidget);

        events.add(
          event(
            'session.tool.success',
            aggregateID: 'ses_1',
            data: {
              'assistantMessageID': 'msg_1',
              'id': 'q1',
              // The success payload carries the tool state: the answers the
              // user gave, one list per question in form order.
              'metadata': {
                'answers': [
                  ['Yes'],
                ],
              },
            },
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('question · completed'), findsOneWidget);
        expect(find.text('Yes'), findsOneWidget);
      },
    );

    testWidgets('a live write renders its content as a diff', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      final events = await pump(tester, client: client);

      events.add(
        event(
          'session.tool.input.started',
          aggregateID: 'ses_1',
          data: const {
            'assistantMessageID': 'msg_1',
            'id': 'w1',
            'name': 'write',
          },
        ),
      );
      events.add(
        event(
          'session.tool.called',
          aggregateID: 'ses_1',
          data: {
            'assistantMessageID': 'msg_1',
            'id': 'w1',
            // The called event carries the input object (the write's path and
            // full content), the same shape the service returns.
            'input': <String, Object?>{
              'path': '/w.txt',
              'content': 'alpha\nbeta\n',
            },
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      events.add(
        event(
          'session.tool.success',
          aggregateID: 'ses_1',
          data: const {'assistantMessageID': 'msg_1', 'id': 'w1'},
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('write · completed'), findsOneWidget);
      // The content renders as an added-line diff, not the raw input JSON.
      expect(find.text('alpha'), findsOneWidget);
      expect(find.text('beta'), findsOneWidget);
    });

    testWidgets(
      'step.ended records the context used against the detail limit',
      (tester) async {
        final client = FakeClient(details: const [detailCtx]);
        final events = await pump(tester, client: client);

        expect(find.byKey(const ValueKey('structured-context')), findsNothing);

        events.add(
          event(
            'session.step.ended',
            aggregateID: 'ses_1',
            data: const {
              'assistantMessageID': 'msg_1',
              'tokens': {
                'input': 30,
                'cache': {'read': 40, 'write': 30},
              },
            },
          ),
        );
        await tester.pump();
        await tester.pump();

        // The context is the total input: input + cache reads and writes.
        expect(find.text('context 100 / 100 · 100%'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
      },
    );

    testWidgets('opening a session seeds the context from its history', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailCtx],
        messages: const [
          SessionMessage(role: 'assistant', text: 'earlier', contextTokens: 55),
          SessionMessage(role: 'user', text: 'next'),
        ],
      );
      await pump(tester, client: client);

      expect(find.text('context 55 / 100 · 55%'), findsOneWidget);
    });

    testWidgets('events of another session are ignored', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      final events = await pump(tester, client: client);

      events.add(event('session.usage.updated', aggregateID: 'ses_other'));
      events.add(event('permission.asked', aggregateID: 'ses_other'));
      await tester.pump();
      await tester.pump();

      expect(client.detailCalls, 1);
      expect(client.permissionCalls, 1);
      expect(find.text('Cost \$0.0000'), findsOneWidget);
    });

    testWidgets(
      'an event without a durable is matched by the payload sessionID',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        final events = await pump(tester, client: client);

        events.add(
          event('permission.asked', data: const {'sessionID': 'ses_1'}),
        );
        await tester.pump();
        await tester.pump();

        expect(client.permissionCalls, 2);
      },
    );
  });

  group('StructuredSessionScreen bounded history window (issue #468, behavior change #3)', () {
    /// The 250-message paged history: five pages of 50 (the view's real
    /// page size), the newest page carrying the current turn (its opener
    /// `idle`, the prompt, the answer, and the closing `idle` at its tail)
    /// so the bounded turn read stops after one page and the four older
    /// pages are exactly the evictable lazy-load territory.
    List<SessionMessage> history() => [
      for (var i = 0; i < 246; i++)
        SessionMessage(
          id: 'm$i',
          role: i.isEven ? 'user' : 'assistant',
          text: 'm$i',
          created: i * 1000,
        ),
      const SessionMessage(id: 'opener', role: 'idle', created: 246000),
      SessionMessage(
        id: 'prompt',
        role: 'user',
        text: 'prompt',
        created: 247000,
      ),
      SessionMessage(
        id: 'answer',
        role: 'assistant',
        text: 'answer',
        created: 248000,
      ),
      const SessionMessage(id: 'closer', role: 'idle', created: 249000),
    ];

    /// The message list's scroll position (the reversed chat list's anchor
    /// is offset 0, the newest message).
    ScrollPosition position(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    /// The window's length as the host renders it: the chat list's
    /// `ListView.builder` item count (its sliver delegate's `childCount`;
    /// the window is never empty here, so the count is the message count).
    int windowLength(WidgetTester tester) {
      final sliver = tester.widget<SliverList>(
        find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(SliverList),
            )
            .first,
      );
      return (sliver.delegate as SliverChildBuilderDelegate).childCount!;
    }

    /// Pulls in every older page: repeatedly jumps to the oldest end —
    /// each edge pull fetches the next older page — until the history is
    /// exhausted.
    Future<void> pullToOldest(
      WidgetTester tester,
      WindowedClient client,
    ) async {
      var fetches = client.fetches.length;
      for (;;) {
        final pos = position(tester);
        pos.jumpTo(pos.maxScrollExtent);
        await tester.pumpAndSettle();
        if (client.fetches.length == fetches) return;
        fetches = client.fetches.length;
      }
    }

    /// Sweeps the list from the oldest end to the newest and collects
    /// every history row's text, oldest first: at each stop the rows in
    /// view are recorded in screen order (the oldest at the bottom of the
    /// viewport in the reversed list, so descending top coordinate), a row
    /// is recorded once, when it first comes into view.
    Future<List<String>> sweepRows(WidgetTester tester) async {
      final pos = position(tester);
      pos.jumpTo(pos.maxScrollExtent);
      await tester.pumpAndSettle();
      final pattern = RegExp(r'^m\d+$|^prompt$|^answer$');
      final rows = <String>[];
      final seen = <String>{};
      var pixels = pos.maxScrollExtent;
      while (true) {
        pos.jumpTo(pixels.clamp(0, pos.maxScrollExtent));
        await tester.pumpAndSettle();
        final visible = <(double, String)>[];
        for (final text in tester.widgetList<Text>(find.byType(Text))) {
          // The row content renders as rich text (the markdown body): the
          // plain `data` is null, the text lives in the span.
          final data = text.data ?? text.textSpan?.toPlainText();
          if (data == null) continue;
          final row = data.trim();
          if (!pattern.hasMatch(row)) continue;
          if (seen.contains(row)) continue;
          visible.add((tester.getTopLeft(find.byWidget(text)).dy, row));
        }
        // The coordinate is only the sort key: oldest first.
        visible.sort((a, b) => b.$1.compareTo(a.$1));
        for (final entry in visible) {
          seen.add(entry.$2);
          rows.add(entry.$2);
        }
        if (pixels < 100) break;
        pixels -= 100;
      }
      return rows;
    }

    testWidgets('(a) eviction drops whole pages from the oldest end only', (
      tester,
    ) async {
      final client = WindowedClient(history());
      await pump(tester, client: client);
      await pullToOldest(tester, client);
      // The whole history is loaded: five pages of 50.
      expect(windowLength(tester), 250);
      expect(client.fetches, hasLength(5));

      // The reader is back at the newest end: the at-bottom evict.
      position(tester).jumpTo(0);
      await tester.pumpAndSettle();

      // Exactly one page — the OLDEST 50 — is gone; never more, never
      // less, never from the newest end.
      expect(windowLength(tester), 200);
      // The newest end is intact, on screen at the anchor.
      expect(find.text('m245'), findsOneWidget);
      expect(find.text('prompt'), findsOneWidget);
      expect(find.text('answer'), findsOneWidget);

      // The evicted content is exactly the oldest page: scrolling back up
      // re-fetches it — and only it — with the restored cursor.
      position(tester).jumpTo(position(tester).maxScrollExtent);
      await tester.pumpAndSettle();
      expect(client.fetches.last, ('200', 50, 'm0'));
      expect(windowLength(tester), 250);
      // The prepend grew the oldest end below the reader: scroll there —
      // no further fetch (the cursor chain is exhausted: 6 fetches total,
      // the re-fetch is the sixth).
      position(tester).jumpTo(position(tester).maxScrollExtent);
      await tester.pumpAndSettle();
      expect(client.fetches, hasLength(6));
      expect(find.text('m0'), findsOneWidget);
    });

    testWidgets('(b) no eviction while the reader is scrolled up', (
      tester,
    ) async {
      final client = WindowedClient(history());
      final events = await pump(tester, client: client);
      await pullToOldest(tester, client);
      expect(windowLength(tester), 250);
      // The reader is at the oldest end: not at the newest end.
      expect(
        find.byKey(const ValueKey('structured-jump-to-end')),
        findsOneWidget,
      );

      // Live growth at the newest end while the reader reads the older
      // pages: a new in-flight assistant message and its first delta.
      events.add(
        event(
          'session.text.delta',
          aggregateID: 'ses_1',
          data: const {'assistantMessageID': 'live1', 'delta': 'streamed'},
        ),
      );
      await tester.pumpAndSettle();

      // The append is in the window (251) and NO page was evicted under
      // the scrolled-up reader (it would be 201 if it had been).
      expect(windowLength(tester), 251);
      // The reader's oldest content is still in place.
      expect(find.text('m0'), findsOneWidget);
      // No re-fetch was involved.
      expect(client.fetches, hasLength(5));
    });

    testWidgets(
      '(c) scrolling up into evicted territory re-fetches identical content',
      (tester) async {
        final client = WindowedClient(history());
        await pump(tester, client: client);
        await pullToOldest(tester, client);
        expect(windowLength(tester), 250);
        // The whole history, oldest first, as it reads now.
        final before = await sweepRows(tester);
        expect(before, hasLength(248)); // 246 m-rows + prompt + answer

        // The reader returns to the newest end: the evict.
        position(tester).jumpTo(0);
        await tester.pumpAndSettle();
        expect(windowLength(tester), 200);

        // Scrolling back up into the evicted territory: the lazy load
        // re-fetches with the restored cursor (the evicted page's
        // handle).
        position(tester).jumpTo(position(tester).maxScrollExtent);
        await tester.pumpAndSettle();
        expect(client.fetches, hasLength(6));
        expect(client.fetches.last, ('200', 50, 'm0'));

        // The reloaded content is identical: the same rows, the same
        // order — the accepted change is a short reload, never a change
        // of content. (m0's presence is pinned by the equality: it is in
        // `before` and the sweep re-reads it at the oldest end. The sweep
        // ends at the anchor, where the at-bottom evict is expected, so
        // only the newest-end row is asserted on screen afterwards.)
        expect(await sweepRows(tester), before);
        expect(find.text('m245'), findsOneWidget);
      },
    );

    testWidgets(
      '(d) the window bounds the list to the newest 200 plus the read region',
      (tester) async {
        final client = WindowedClient(history());
        await pump(tester, client: client);
        // The turn alone: under the bound (the newest page, 50 rows).
        expect(windowLength(tester), 50);

        // Scrolled up: the bound (200) plus the read region (the 50 the
        // reader pulled in beyond it).
        await pullToOldest(tester, client);
        expect(windowLength(tester), 250);

        // Back at the newest end: evicted to exactly the bound — never
        // the whole history, never below.
        position(tester).jumpTo(0);
        await tester.pumpAndSettle();
        expect(windowLength(tester), 200);
        // The bound keeps the NEWEST 200: the newest end sits at the
        // anchor.
        expect(find.text('m245'), findsOneWidget);
        expect(find.text('answer'), findsOneWidget);

        // The bound is stable across a further evict/refetch cycle: pull
        // one page up, return to the end, and the window lands on 200
        // again.
        position(tester).jumpTo(position(tester).maxScrollExtent);
        await tester.pumpAndSettle();
        expect(windowLength(tester), 250);
        position(tester).jumpTo(0);
        await tester.pumpAndSettle();
        expect(windowLength(tester), 200);
      },
    );

    testWidgets(
      '(e) the live maps and compaction marker stay consistent across eviction',
      (tester) async {
        final client = WindowedClient(history());
        final events = await pump(tester, client: client);
        await pullToOldest(tester, client);
        expect(windowLength(tester), 250);

        // Back to the newest end: the evict (the oldest page drops, every
        // position shifts).
        position(tester).jumpTo(0);
        await tester.pumpAndSettle();
        expect(windowLength(tester), 200);

        // A live update of an assistant row near the newest end (visible
        // at the anchor) across the eviction: the re-indexed id→index map
        // must land both deltas on 'm245' at its SHIFTED position — a
        // stale index would either crash or corrupt another row.
        events.add(
          event(
            'session.text.delta',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'm245', 'delta': '+d1'},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('m245+d1'), findsOneWidget);

        events.add(
          event(
            'session.text.delta',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'm245', 'delta': '+d2'},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('m245+d1+d2'), findsOneWidget);
        // No other row was touched (a stale index would have replaced
        // one):
        expect(find.text('m244'), findsOneWidget);
        expect(find.text('m245+d1'), findsNothing);

        // The compaction marker appends at the newest end and survives
        // the evict the flush triggers: exactly one marker, in place.
        events.add(
          event(
            'session.compaction.delta',
            aggregateID: 'ses_1',
            data: const {'text': 'compacting'},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CompactionPane), findsOneWidget);
        expect(windowLength(tester), 151);

        // The evicted page comes back: the lazy load re-fetches the next
        // loaded page's handle (cursor '150' — the flush evict dropped the
        // m50 page too, so the restored window re-reads from there), and
        // the reseed re-derives the maps against the restored window.
        position(tester).jumpTo(position(tester).maxScrollExtent);
        await tester.pumpAndSettle();
        expect(client.fetches.last, ('150', 50, 'm50'));
        expect(windowLength(tester), 201);

        // Back at the newest end: the at-bottom evict trims the window to
        // 151 again, and the marker — at the newest end — re-projects:
        // one pane, the shifted rows intact.
        position(tester).jumpTo(0);
        await tester.pumpAndSettle();
        expect(windowLength(tester), 151);
        expect(find.byType(CompactionPane), findsOneWidget);
        expect(find.text('m245+d1+d2'), findsOneWidget);

        // And the re-derived id→index map lands a further delta on the
        // shifted row — not the stale index's.
        events.add(
          event(
            'session.text.delta',
            aggregateID: 'ses_1',
            data: const {'assistantMessageID': 'm245', 'delta': '+d3'},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('m245+d1+d2+d3'), findsOneWidget);
      },
    );
  });
}
