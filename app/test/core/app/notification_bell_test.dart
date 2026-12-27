import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/app/home_shell.dart';
import 'package:opencodebridge/core/net/connection_monitor.dart';
import 'package:opencodebridge/core/net/net_providers.dart';
import 'package:opencodebridge/notify/notification_center_providers.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// An idle event source: the bell tests seed the center through `ingest`.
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
  testWidgets('the bell shows the unread badge and opens the center', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
    monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWithValue(settings),
        connectionMonitorProvider.overrideWithValue(monitor),
        appModeProvider.overrideWithValue(AppModeEntry(mode: AppMode.client)),
        eventsSourceProvider.overrideWithValue(_IdleEventsSource()),
      ],
    );
    container
        .read(notificationCenterProvider.notifier)
        .ingest(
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
        child: const MaterialApp(home: HomeShell()),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('notification-bell')), findsOneWidget);
    expect(find.text('1'), findsOneWidget); // The unread badge.

    await tester.tap(find.byKey(const Key('notification-bell')));
    await tester.pumpAndSettle();

    expect(find.text('Notifications'), findsWidgets);
    expect(find.text('Permission requested'), findsOneWidget);
    expect(container.read(notificationCenterProvider).unreadCount, 0);

    await tester.pumpWidget(const SizedBox());
    monitor.dispose();
    container.dispose();
  });
}
