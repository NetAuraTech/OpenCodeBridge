import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/notify/deep_link.dart';
import 'package:opencodebridge/notify/deep_link_target.dart';
import 'package:opencodebridge/notify/notification_center_providers.dart';
import 'package:opencodebridge/notify/presentation/notification_center_panel.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';

/// A fake event source whose stream never emits: the panel tests seed the
/// center through the notifier's `ingest`, not through the stream.
class _IdleEventsSource implements EventSource {
  @override
  Stream<BridgeEvent> get events => const Stream.empty();

  @override
  Stream<SessionGap> get gaps => const Stream.empty();

  @override
  Stream<void> get reconnected => const Stream.empty();

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> reconnect() async {}
}

void main() {
  testWidgets('shows entries and applies the tapped entry deep link', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [eventsSourceProvider.overrideWithValue(_IdleEventsSource())],
    );
    final notifier = container.read(notificationCenterProvider.notifier);
    notifier.ingest(
      BridgeEvent(
        id: 'evt_1',
        created: 1000,
        type: 'permission.asked',
        data: {'sessionID': 'ses_1'},
      ),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: NotificationCenterPanel()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Permission requested'), findsOneWidget);
    expect(find.textContaining('ses_1'), findsOneWidget);

    await tester.tap(find.text('Permission requested'));
    await tester.pump();
    expect(container.read(deepLinkTargetProvider), DeepLink.session('ses_1'));
    container.dispose();
  });

  testWidgets('shows an empty state when there are no entries', (tester) async {
    final container = ProviderContainer(
      overrides: [eventsSourceProvider.overrideWithValue(_IdleEventsSource())],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: NotificationCenterPanel()),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('No notifications yet.'), findsOneWidget);
    container.dispose();
  });
}
