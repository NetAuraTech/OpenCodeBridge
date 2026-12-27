import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/pending_prompt.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/structured_view_harness.dart';

/// Holds the second `getDetail` (the first normalize's read) in flight, so a
/// reconnect arriving during it can be queued rather than duplicated.
class _GatedDetailClient extends FakeClient {
  _GatedDetailClient({required this.gate}) : super(details: const [detailIdle]);

  final Completer<void> gate;
  bool _gated = false;

  @override
  Future<SessionDetail> getDetail(String id) async {
    detailCalls++;
    if (detailCalls == 2 && !_gated) {
      _gated = true;
      await gate.future;
    }
    final index = detailCalls - 1 < details.length
        ? detailCalls - 1
        : details.length - 1;
    return details[index];
  }
}

void main() {
  group('reconnect resync (issue #797)', () {
    Future<void> reconnect(
      WidgetTester tester,
      StreamController<void> reconnected,
    ) async {
      reconnected.add(null);
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a turn that ended while disconnected shows its final state '
        'on reconnect, with no further event', (tester) async {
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
      final reconnected = StreamController<void>.broadcast();
      await pump(tester, client: client, reconnected: reconnected.stream);

      expect(find.text('working'), findsOneWidget);
      expect(client.detailCalls, 1);
      expect(client.messageCalls, 1);
      expect(client.permissionCalls, 1);
      expect(client.questionCalls, 1);

      await reconnect(tester, reconnected);

      expect(client.detailCalls, 2);
      expect(client.messageCalls, 2);
      expect(client.permissionCalls, 2);
      expect(client.questionCalls, 2);
      expect(find.text('final answer'), findsOneWidget);
      expect(find.text('working'), findsNothing);
      await reconnected.close();
    });

    testWidgets('queued prompts replay once after the reconnect re-fetch', (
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
      final reconnected = StreamController<void>.broadcast();
      await pump(
        tester,
        client: client,
        reconnected: reconnected.stream,
        settings: settings,
      );

      expect(client.prompts, isEmpty);
      expect(find.text('queued while away'), findsOneWidget);

      await reconnect(tester, reconnected);

      expect(client.prompts, [('ses_1', 'queued while away', null, null)]);
      expect(find.byKey(const ValueKey('pending-prompt-panel')), findsNothing);
      expect(settings.pendingPromptsFor('ses_1'), isEmpty);

      // A second reconnect must not re-send it.
      await reconnect(tester, reconnected);
      expect(client.prompts, hasLength(1));
      await reconnected.close();
    });

    testWidgets('a reconnect during a normalize queues one resync, not a '
        'duplicate', (tester) async {
      final gate = Completer<void>();
      final client = _GatedDetailClient(gate: gate);
      final reconnected = StreamController<void>.broadcast();
      await pump(tester, client: client, reconnected: reconnected.stream);
      expect(client.detailCalls, 1);

      // First reconnect starts a normalize, held in flight on getDetail.
      await reconnect(tester, reconnected);
      expect(client.detailCalls, 2);

      // A second reconnect while it is in flight must not start another.
      await reconnect(tester, reconnected);
      expect(client.detailCalls, 2);

      gate.complete();
      await tester.pumpAndSettle();

      // Exactly one queued resync runs when the in-flight one lands.
      expect(client.detailCalls, 3);
      expect(client.messageCalls, 3);
      expect(client.permissionCalls, 3);
      expect(client.questionCalls, 3);
      await reconnected.close();
    });
  });
}
