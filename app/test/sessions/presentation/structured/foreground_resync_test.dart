import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/pending_prompt.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/structured_view_harness.dart';

void main() {
  group('foreground resync (issue #795)', () {
    // The valid transition sequence from the SessionsTab foreground-return
    // test: an EditableText's AppLifecycleListener rejects a direct
    // paused -> resumed.
    Future<void> resume(WidgetTester tester) async {
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a turn that ended while backgrounded shows its final state '
        'on return, with no further event', (tester) async {
      const running = [
        SessionMessage(role: 'user', text: 'go', created: 0),
        SessionMessage(
          id: 'm1',
          role: 'assistant',
          text: 'working',
          created: 0,
          streamed: 1000,
        ),
      ];
      const ended = [
        SessionMessage(role: 'user', text: 'go', created: 0),
        SessionMessage(
          id: 'm1',
          role: 'assistant',
          text: 'final answer',
          created: 0,
          streamed: 1000,
          completed: 2000,
          outputTokens: 100,
          reasoningTokens: 0,
        ),
        SessionMessage(id: 'i1', role: 'idle'),
      ];
      final client = FakeClient(
        details: const [detailIdle],
        messageLists: const [running, ended],
      );
      await pump(tester, client: client);

      // Open on the still-running turn: Active, Stop offered.
      expect(find.text('working'), findsOneWidget);
      expect(find.text('final answer'), findsNothing);
      expect(find.byKey(const ValueKey('structured-stop')), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('structured-stop')),
            )
            .onPressed,
        isNotNull,
      );
      expect(client.detailCalls, 1);
      expect(client.messageCalls, 1);
      expect(client.permissionCalls, 1);
      expect(client.questionCalls, 1);

      await resume(tester);

      // The authoritative re-fetch, no event needed: final message, no
      // longer Active.
      expect(client.detailCalls, 2);
      expect(client.messageCalls, 2);
      expect(client.permissionCalls, 2);
      expect(client.questionCalls, 2);
      expect(find.text('final answer'), findsOneWidget);
      expect(find.text('working'), findsNothing);
      // The Stop control stays visible (stable layout) but is disabled:
      // the turn is no longer Active.
      expect(find.byKey(const ValueKey('structured-stop')), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('structured-stop')),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets(
      'a permission and a question that arrived while backgrounded are '
      'shown on return',
      (tester) async {
        const request = PermissionRequest(
          id: 'per_1',
          action: 'shell',
          resources: ['rm -rf node_modules'],
        );
        const form = QuestionForm(
          id: 'form_1',
          title: 'Questions',
          questions: [
            Question(
              header: 'Confirm',
              question: 'Proceed with the deployment?',
              multiple: false,
              custom: false,
              options: [
                QuestionOption(label: 'Yes'),
                QuestionOption(label: 'No'),
              ],
            ),
          ],
        );
        const closed = [
          SessionMessage(role: 'user', text: 'go', created: 0),
          SessionMessage(
            id: 'm1',
            role: 'assistant',
            text: 'done',
            created: 0,
            completed: 1000,
          ),
          SessionMessage(id: 'i1', role: 'idle'),
        ];
        final client = FakeClient(
          details: const [detailIdle],
          messageLists: const [closed],
          permissionLists: const [
            <PermissionRequest>[],
            <PermissionRequest>[request],
          ],
          questionLists: const [
            <QuestionForm>[],
            <QuestionForm>[form],
          ],
        );
        await pump(tester, client: client);

        expect(find.byKey(const ValueKey('permission-banner')), findsNothing);
        expect(find.byKey(const ValueKey('question-banner')), findsNothing);

        await resume(tester);

        expect(client.permissionCalls, 2);
        expect(client.questionCalls, 2);
        expect(find.text('Permission requested: shell'), findsOneWidget);
        expect(find.text('rm -rf node_modules'), findsOneWidget);
        expect(find.byKey(const ValueKey('question-banner')), findsOneWidget);
        expect(find.text('Proceed with the deployment?'), findsOneWidget);
      },
    );

    testWidgets('a turn still running on return resumes live updates and '
        'reconciles its active state', (tester) async {
      const first = [
        SessionMessage(role: 'user', text: 'go', created: 0),
        SessionMessage(
          id: 'm1',
          role: 'assistant',
          text: 'first chunk',
          created: 0,
          streamed: 1000,
        ),
      ];
      const stillRunning = [
        SessionMessage(role: 'user', text: 'go', created: 0),
        SessionMessage(
          id: 'm1',
          role: 'assistant',
          text: 'first chunk second chunk',
          created: 0,
          streamed: 1000,
        ),
      ];
      final client = FakeClient(
        details: const [detailIdle],
        messageLists: const [first, stillRunning],
      );
      final events = await pump(tester, client: client);

      expect(find.text('first chunk'), findsOneWidget);
      expect(find.byKey(const ValueKey('structured-stop')), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('structured-stop')),
            )
            .onPressed,
        isNotNull,
      );

      await resume(tester);

      // Re-fetched, still Active (Stop stays offered, timers re-armed).
      expect(client.detailCalls, 2);
      expect(client.messageCalls, 2);
      expect(find.text('first chunk second chunk'), findsOneWidget);
      expect(find.byKey(const ValueKey('structured-stop')), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('structured-stop')),
            )
            .onPressed,
        isNotNull,
      );

      // Live updates still arrive after the resync.
      events.add(
        event(
          'session.text.delta',
          aggregateID: 'ses_1',
          data: const {'assistantMessageID': 'm1', 'delta': ' third chunk'},
        ),
      );
      await tester.pump();
      // The delta flushes on the 48 ms coalesced timer.
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      expect(find.text('first chunk second chunk third chunk'), findsOneWidget);
      await events.close();
    });

    testWidgets('queued prompts replay once after the foreground re-fetch', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p1',
          sessionId: 'ses_1',
          text: 'queued while away',
          queuedAt: 1,
        ),
      );
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client, settings: settings);

      expect(client.prompts, isEmpty);
      expect(find.text('queued while away'), findsOneWidget);

      await resume(tester);

      expect(client.prompts, [('ses_1', 'queued while away', null, null)]);
      expect(find.byKey(const ValueKey('pending-prompt-panel')), findsNothing);
      expect(settings.pendingPromptsFor('ses_1'), isEmpty);

      // A second foreground return must not re-send it.
      await resume(tester);
      expect(client.prompts, hasLength(1));
    });
  });
}
