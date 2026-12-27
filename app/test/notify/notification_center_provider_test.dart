import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/notify/notification_center_providers.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/model/opencode_event_types.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';

/// A scripted [EventSource] for the notification center: events are pushed
/// by hand, and the subscription's cancellation is observable.
class _FakeEventsSource implements EventSource {
  late final StreamController<BridgeEvent> _controller;

  bool cancelled = false;

  _FakeEventsSource() {
    _controller = StreamController<BridgeEvent>(
      onCancel: () => cancelled = true,
    );
  }

  @override
  Stream<BridgeEvent> get events => _controller.stream;

  @override
  Stream<SessionGap> get gaps => const Stream.empty();

  @override
  Stream<void> get reconnected => const Stream.empty();

  void emit(BridgeEvent event) => _controller.add(event);

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> reconnect() async {}
}

BridgeEvent permissionEvent(String id, {String sessionId = 'ses_1'}) =>
    BridgeEvent(
      id: id,
      created: 1000,
      type: OpencodeEventType.permissionAsked,
      data: {'sessionID': sessionId},
    );

Future<void> flush() async => Future<void>.delayed(Duration.zero);

void main() {
  late ProviderContainer container;
  late _FakeEventsSource source;

  setUp(() {
    source = _FakeEventsSource();
    container = ProviderContainer(
      overrides: [eventsSourceProvider.overrideWithValue(source)],
    );
  });

  tearDown(() {
    container.dispose();
  });

  NotificationCenterState state() => container.read(notificationCenterProvider);

  group('NotificationCenter', () {
    test('starts empty and subscribes to the shared event stream', () {
      expect(state().entries, isEmpty);
      expect(state().unreadCount, 0);
    });

    test('stream events become entries, newest first', () async {
      state(); // Build subscribes before the first event arrives.
      source.emit(permissionEvent('evt_1'));
      await flush();
      source.emit(permissionEvent('evt_2', sessionId: 'ses_2'));
      await flush();
      expect(state().entries.map((e) => e.id), ['evt_2', 'evt_1']);
      expect(state().unreadCount, 2);
    });

    test(
      'a replayed event (same id, after a reconnect) is deduplicated',
      () async {
        state(); // Build subscribes before the first event arrives.
        source.emit(permissionEvent('evt_1'));
        await flush();
        source.emit(permissionEvent('evt_1'));
        await flush();
        expect(state().entries, hasLength(1));
        expect(state().unreadCount, 1);
      },
    );

    test('retention is bounded: the oldest entries are evicted', () async {
      final notifier = container.read(notificationCenterProvider.notifier);
      for (var i = 0; i < notificationCenterRetentionLimit + 1; i++) {
        notifier.ingest(permissionEvent('evt_$i', sessionId: 'ses_$i'));
      }
      expect(state().entries, hasLength(notificationCenterRetentionLimit));
      expect(state().entries.first.id, 'evt_$notificationCenterRetentionLimit');
      expect(state().entries.last.id, 'evt_1');
      expect(state().entries.any((e) => e.id == 'evt_0'), isFalse);
    });

    test('records events regardless of push suppression (issue #783): '
        'the center is fed by the event stream, not by the fan-out', () {
      // Quiet hours suppress only the bridge push fan-out; this provider
      // never consults toggles or schedules, so the entry still lands.
      final notifier = container.read(notificationCenterProvider.notifier);
      notifier.ingest(permissionEvent('evt_q'));
      expect(state().entries.map((e) => e.id), ['evt_q']);
    });

    test('ingesting an unmappable event is a no-op', () {
      final notifier = container.read(notificationCenterProvider.notifier);
      notifier.ingest(
        BridgeEvent(
          id: 'evt_t',
          created: 1,
          type: OpencodeEventType.sessionTextDelta,
          data: {'sessionID': 'ses_1'},
        ),
      );
      expect(state().entries, isEmpty);
    });

    test(
      'markAllRead clears the unread count without dropping entries',
      () async {
        state(); // Build subscribes before the first event arrives.
        source.emit(permissionEvent('evt_1'));
        await flush();
        container.read(notificationCenterProvider.notifier).markAllRead();
        expect(state().unreadCount, 0);
        expect(state().entries, hasLength(1));
      },
    );

    test('disposing the provider cancels its stream subscription', () async {
      expect(state().entries, isEmpty); // Build subscribes.
      expect(source.cancelled, isFalse);
      container.dispose();
      expect(source.cancelled, isTrue);
    });
  });
}
