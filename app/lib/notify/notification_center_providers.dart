import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../core/ui/locale.dart';
import '../sessions/events_client.dart';
import '../sessions/model/event_frame.dart';
import '../sessions/sessions_providers.dart';
import '../settings/settings_providers.dart';
import 'center_notification.dart';

part 'notification_center_providers.g.dart';

/// How many center entries are retained (issue #782): the newest ones.
/// Older entries are evicted, so the center does not grow for the app's
/// lifetime (the bounded-retention precedent of ADR-0012).
const int notificationCenterRetentionLimit = 50;

/// The notification center's state: the retained entries (newest first) and
/// how many of them have not been seen yet.
class NotificationCenterState {
  const NotificationCenterState({
    required this.entries,
    required this.unreadCount,
  });

  final List<CenterNotification> entries;
  final int unreadCount;

  NotificationCenterState copyWith({
    List<CenterNotification>? entries,
    int? unreadCount,
  }) => NotificationCenterState(
    entries: entries ?? this.entries,
    unreadCount: unreadCount ?? this.unreadCount,
  );
}

/// The app-level, kept-alive home of the notification center (issue #782):
/// it subscribes once to the shared [eventsSourceProvider] stream and
/// records the recent permission, turn, Docker, and AFK events, deduplicated
/// by event identity and bounded to [notificationCenterRetentionLimit].
///
/// The subscription is owned here and cancelled on provider disposal
/// ([ref.onDispose]), so the center never leaks a listener when the
/// container tears down. A rebuild (the event source moved with a re-entry)
/// replaces the subscription the same way.
@Riverpod(keepAlive: true)
class NotificationCenter extends _$NotificationCenter {
  StreamSubscription<BridgeEvent>? _subscription;
  bool _disposed = false;

  @override
  NotificationCenterState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      final subscription = _subscription;
      _subscription = null;
      unawaited(subscription?.cancel());
    });
    final source = ref.watch(eventsSourceProvider);
    if (source != null) {
      _subscription = source.events.listen(
        _onEvent,
        onError: (_) {}, // A stream error keeps the last word on screen.
      );
    }
    return const NotificationCenterState(entries: [], unreadCount: 0);
  }

  void _onEvent(BridgeEvent event) {
    if (_disposed) return;
    ingest(event);
  }

  /// Records [event] when it maps to a center entry and no retained entry
  /// already carries its identity (a reconnect replay is not a duplicate).
  void ingest(BridgeEvent event) {
    if (_disposed) return;
    final entry = centerNotificationFromEvent(
      event,
      AppLocalizations(
        ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
      ),
    );
    if (entry == null) return;
    if (state.entries.any((e) => e.id == entry.id)) return;
    final entries = <CenterNotification>[entry, ...state.entries];
    if (entries.length > notificationCenterRetentionLimit) {
      entries.removeRange(notificationCenterRetentionLimit, entries.length);
    }
    state = state.copyWith(
      entries: List.unmodifiable(entries),
      unreadCount: state.unreadCount + 1,
    );
  }

  /// Marks every retained entry as seen (opening the center): the entries
  /// stay, only the badge clears.
  void markAllRead() {
    if (state.unreadCount == 0) return;
    state = state.copyWith(unreadCount: 0);
  }

  /// Drops every retained entry.
  void clear() {
    if (state.entries.isEmpty && state.unreadCount == 0) return;
    state = const NotificationCenterState(entries: [], unreadCount: 0);
  }
}
