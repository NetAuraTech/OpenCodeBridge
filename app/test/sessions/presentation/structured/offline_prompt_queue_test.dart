import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/pending_prompt.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/structured_view_harness.dart';

void main() {
  group('offline prompts (issue #778)', () {
    testWidgets(
      'an unreachable send is queued, shown as pending, and persisted',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        final client = FakeClient(
          details: const [detailIdle],
          promptError: const SessionsRepositoryError(0, 'unreachable'),
        );
        await pump(tester, client: client, settings: settings);

        await typePrompt(tester, 'offline work');
        await pressEnter(tester);
        await tester.pump();
        await tester.pump();

        expect(client.prompts, isEmpty);
        expect(promptText(tester), isEmpty);
        expect(
          find.byKey(const ValueKey('pending-prompt-panel')),
          findsOneWidget,
        );
        expect(find.text('offline work'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('pending-prompt-panel')).evaluate(),
          isNotEmpty,
        );

        final reloaded = await SettingsRepository.load();
        expect(reloaded.pendingPromptsFor('ses_1'), hasLength(1));
        expect(reloaded.pendingPromptsFor('ses_1').single.text, 'offline work');
      },
    );

    testWidgets('pending prompts are visible per session only', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p-other',
          sessionId: 'ses_2',
          text: 'other session work',
          queuedAt: 1,
        ),
      );
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p-mine',
          sessionId: 'ses_1',
          text: 'my pending work',
          queuedAt: 2,
        ),
      );
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client, settings: settings);

      expect(find.text('my pending work'), findsOneWidget);
      expect(find.text('other session work'), findsNothing);
    });

    testWidgets('a pending prompt can be cancelled', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p1',
          sessionId: 'ses_1',
          text: 'cancel me',
          queuedAt: 1,
        ),
      );
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client, settings: settings);
      expect(find.text('cancel me'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pending-prompt-cancel-p1')));
      await tester.pump();
      await tester.pump();

      expect(find.text('cancel me'), findsNothing);
      expect(find.byKey(const ValueKey('pending-prompt-panel')), findsNothing);
      expect(
        (await SettingsRepository.load()).pendingPromptsFor('ses_1'),
        isEmpty,
      );
    });

    // A durable-seq gap for this session is the reconnect evidence the event
    // stream reports after a drop (see EventsClient._trackGap).
    Future<void> reconnect(
      WidgetTester tester,
      StreamController<SessionGap> gaps,
    ) async {
      gaps.add(
        const SessionGap(aggregateID: 'ses_1', lastSeen: 1, received: 2),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    testWidgets('queued prompts replay once, in order, on reconnection', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p1',
          sessionId: 'ses_1',
          text: 'first queued',
          queuedAt: 1,
          files: [
            {'uri': 'file:///x/a.txt'},
          ],
          skills: [
            {'id': 'tdd'},
          ],
        ),
      );
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p2',
          sessionId: 'ses_1',
          text: 'second queued',
          queuedAt: 2,
        ),
      );
      final client = FakeClient(details: const [detailIdle]);
      final gaps = StreamController<SessionGap>.broadcast();
      await pump(tester, client: client, settings: settings, gaps: gaps.stream);

      // No replay on the initial load: the prompts stay pending until the
      // bridge reconnects.
      expect(client.prompts, isEmpty);
      expect(find.text('first queued'), findsOneWidget);

      await reconnect(tester, gaps);
      expect(client.prompts, hasLength(2));
      expect(client.prompts[0].$1, 'ses_1');
      expect(client.prompts[0].$2, 'first queued');
      expect(client.prompts[0].$3, [
        {'uri': 'file:///x/a.txt'},
      ]);
      expect(client.prompts[0].$4, [
        {'id': 'tdd'},
      ]);
      expect(client.prompts[1], ('ses_1', 'second queued', null, null));
      expect(find.byKey(const ValueKey('pending-prompt-panel')), findsNothing);
      expect(
        (await SettingsRepository.load()).pendingPromptsFor('ses_1'),
        isEmpty,
      );

      // A second reconnection must not re-send them.
      await reconnect(tester, gaps);
      expect(client.prompts, hasLength(2));
      await gaps.close();
    });

    testWidgets('a cancelled prompt is not replayed on reconnection', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p1',
          sessionId: 'ses_1',
          text: 'cancel me',
          queuedAt: 1,
        ),
      );
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p2',
          sessionId: 'ses_1',
          text: 'keep me',
          queuedAt: 2,
        ),
      );
      final client = FakeClient(details: const [detailIdle]);
      final gaps = StreamController<SessionGap>.broadcast();
      await pump(tester, client: client, settings: settings, gaps: gaps.stream);

      await tester.tap(find.byKey(const ValueKey('pending-prompt-cancel-p1')));
      await tester.pump();
      await tester.pump();

      await reconnect(tester, gaps);
      expect(client.prompts, [('ses_1', 'keep me', null, null)]);
      await gaps.close();
    });

    testWidgets(
      'a prompt the bridge already accepted is not sent again on replay',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.enqueuePendingPrompt(
          const PendingPrompt(
            id: 'p1',
            sessionId: 'ses_1',
            text: 'already accepted',
            queuedAt: 1,
          ),
        );
        // The authoritative history already ends with the accepted prompt:
        // the send reached the bridge before the connection dropped.
        final client = FakeClient(
          details: const [detailIdle],
          messageLists: const [
            [SessionMessage(role: 'user', text: 'already accepted')],
          ],
        );
        final gaps = StreamController<SessionGap>.broadcast();
        await pump(
          tester,
          client: client,
          settings: settings,
          gaps: gaps.stream,
        );

        await reconnect(tester, gaps);
        expect(client.prompts, isEmpty);
        expect(
          (await SettingsRepository.load()).pendingPromptsFor('ses_1'),
          isEmpty,
        );
        await gaps.close();
      },
    );

    testWidgets(
      'a failed replay stays queued and replays once the bridge answers',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.enqueuePendingPrompt(
          const PendingPrompt(
            id: 'p1',
            sessionId: 'ses_1',
            text: 'retry me',
            queuedAt: 1,
          ),
        );
        final client = FakeClient(
          details: const [detailIdle],
          promptError: const SessionsRepositoryError(0, 'unreachable'),
        );
        final gaps = StreamController<SessionGap>.broadcast();
        await pump(
          tester,
          client: client,
          settings: settings,
          gaps: gaps.stream,
        );

        await reconnect(tester, gaps);
        expect(client.prompts, isEmpty);
        expect(settings.pendingPromptsFor('ses_1'), hasLength(1));

        client.promptError = null;
        await reconnect(tester, gaps);
        expect(client.prompts, [('ses_1', 'retry me', null, null)]);
        expect(settings.pendingPromptsFor('ses_1'), isEmpty);
        await gaps.close();
      },
    );

    testWidgets('a non-unreachable failure does not queue the prompt', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      final client = FakeClient(
        details: const [detailIdle],
        promptError: const SessionsRepositoryError(502, 'opencode_unreachable'),
      );
      await pump(tester, client: client, settings: settings);

      await typePrompt(tester, 'keep going');
      await pressEnter(tester);
      await tester.pump();

      expect(promptText(tester), 'keep going');
      expect(find.byKey(const ValueKey('pending-prompt-panel')), findsNothing);
      expect(settings.pendingPromptsFor('ses_1'), isEmpty);
    });
  });
}
