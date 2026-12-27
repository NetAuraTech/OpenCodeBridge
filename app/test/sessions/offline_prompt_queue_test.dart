import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/model/pending_prompt.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('PendingPrompt (issue #778)', () {
    test('round-trips through JSON, keeping files and skills', () {
      final prompt = PendingPrompt(
        id: 'p1',
        sessionId: 'ses_1',
        text: 'keep going',
        queuedAt: 42,
        files: const [
          {'uri': 'file:///x/a.txt'},
        ],
        skills: const [
          {'id': 'tdd'},
        ],
      );
      final parsed = PendingPrompt.fromJson(
        jsonDecode(jsonEncode(prompt.toJson())),
      );
      expect(parsed, prompt);
      expect(parsed?.files, const [
        {'uri': 'file:///x/a.txt'},
      ]);
      expect(parsed?.skills, const [
        {'id': 'tdd'},
      ]);
    });

    test('parses a plain prompt without attachments', () {
      final parsed = PendingPrompt.fromJson({
        'id': 'p1',
        'sessionId': 'ses_1',
        'text': 'hi',
        'queuedAt': 7,
      });
      expect(parsed?.files, isNull);
      expect(parsed?.skills, isNull);
      expect(parsed?.queuedAt, 7);
    });

    test('rejects malformed entries instead of failing the list', () {
      expect(PendingPrompt.fromJson('nope'), isNull);
      expect(
        PendingPrompt.fromJson({'sessionId': 'ses_1', 'text': 'hi'}),
        isNull,
      );
      expect(
        PendingPrompt.fromJson({'id': 'p1', 'sessionId': 'ses_1'}),
        isNull,
      );
      expect(
        PendingPrompt.fromJson({
          'id': '  ',
          'sessionId': 'ses_1',
          'text': 'hi',
        }),
        isNull,
      );
    });
  });

  group('pending prompt persistence (issue #778)', () {
    test('enqueued prompts persist across a reload, per session', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p1',
          sessionId: 'ses_1',
          text: 'first',
          queuedAt: 1,
        ),
      );
      settings.enqueuePendingPrompt(
        const PendingPrompt(
          id: 'p2',
          sessionId: 'ses_2',
          text: 'second',
          queuedAt: 2,
        ),
      );

      final reloaded = await SettingsRepository.load();
      expect(reloaded.pendingPromptsFor('ses_1'), [
        const PendingPrompt(
          id: 'p1',
          sessionId: 'ses_1',
          text: 'first',
          queuedAt: 1,
        ),
      ]);
      expect(reloaded.pendingPromptsFor('ses_2'), hasLength(1));
      expect(reloaded.pendingPrompts, hasLength(2));
      expect(reloaded.pendingPromptsFor('ses_3'), isEmpty);
    });

    test(
      'cancelling removes only that prompt and persists the removal',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.enqueuePendingPrompt(
          const PendingPrompt(
            id: 'p1',
            sessionId: 'ses_1',
            text: 'first',
            queuedAt: 1,
          ),
        );
        settings.enqueuePendingPrompt(
          const PendingPrompt(
            id: 'p2',
            sessionId: 'ses_1',
            text: 'second',
            queuedAt: 2,
          ),
        );

        expect(settings.cancelPendingPrompt('p1'), isTrue);
        expect(settings.pendingPromptsFor('ses_1'), hasLength(1));

        final reloaded = await SettingsRepository.load();
        expect(reloaded.pendingPromptsFor('ses_1'), [
          const PendingPrompt(
            id: 'p2',
            sessionId: 'ses_1',
            text: 'second',
            queuedAt: 2,
          ),
        ]);
        expect(reloaded.cancelPendingPrompt('p1'), isFalse);
        expect(reloaded.cancelPendingPrompt('missing'), isFalse);
      },
    );

    test('corrupt stored values degrade to empty, never throw', () async {
      SharedPreferences.setMockInitialValues({
        SettingsRepository.keyPendingPrompts: 'not json',
      });
      expect((await SettingsRepository.load()).pendingPrompts, isEmpty);

      SharedPreferences.setMockInitialValues({
        SettingsRepository.keyPendingPrompts: '{"not": "a list"}',
      });
      expect((await SettingsRepository.load()).pendingPrompts, isEmpty);

      SharedPreferences.setMockInitialValues({
        SettingsRepository.keyPendingPrompts:
            '[{"id": "p1", "sessionId": "ses_1", "text": "ok"}, {"bad": true}]',
      });
      final settings = await SettingsRepository.load();
      expect(settings.pendingPrompts, hasLength(1));
      expect(settings.pendingPrompts.single.text, 'ok');
    });
  });
}
