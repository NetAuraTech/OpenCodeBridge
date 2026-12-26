import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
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
