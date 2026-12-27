// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'notification_center_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the notification center (issue #782):
/// it subscribes once to the shared [eventsSourceProvider] stream and
/// records the recent permission, turn, Docker, and AFK events, deduplicated
/// by event identity and bounded to [notificationCenterRetentionLimit].
///
/// The subscription is owned here and cancelled on provider disposal
/// ([ref.onDispose]), so the center never leaks a listener when the
/// container tears down. A rebuild (the event source moved with a re-entry)
/// replaces the subscription the same way.

@ProviderFor(NotificationCenter)
final notificationCenterProvider = NotificationCenterProvider._();

/// The app-level, kept-alive home of the notification center (issue #782):
/// it subscribes once to the shared [eventsSourceProvider] stream and
/// records the recent permission, turn, Docker, and AFK events, deduplicated
/// by event identity and bounded to [notificationCenterRetentionLimit].
///
/// The subscription is owned here and cancelled on provider disposal
/// ([ref.onDispose]), so the center never leaks a listener when the
/// container tears down. A rebuild (the event source moved with a re-entry)
/// replaces the subscription the same way.
final class NotificationCenterProvider
    extends $NotifierProvider<NotificationCenter, NotificationCenterState> {
  /// The app-level, kept-alive home of the notification center (issue #782):
  /// it subscribes once to the shared [eventsSourceProvider] stream and
  /// records the recent permission, turn, Docker, and AFK events, deduplicated
  /// by event identity and bounded to [notificationCenterRetentionLimit].
  ///
  /// The subscription is owned here and cancelled on provider disposal
  /// ([ref.onDispose]), so the center never leaks a listener when the
  /// container tears down. A rebuild (the event source moved with a re-entry)
  /// replaces the subscription the same way.
  NotificationCenterProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'notificationCenterProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$notificationCenterHash();

  @$internal
  @override
  NotificationCenter create() => NotificationCenter();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(NotificationCenterState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<NotificationCenterState>(value),
    );
  }
}

String _$notificationCenterHash() =>
    r'e6c9cad71168b5c07cb9db5414c9b016ba057e08';

/// The app-level, kept-alive home of the notification center (issue #782):
/// it subscribes once to the shared [eventsSourceProvider] stream and
/// records the recent permission, turn, Docker, and AFK events, deduplicated
/// by event identity and bounded to [notificationCenterRetentionLimit].
///
/// The subscription is owned here and cancelled on provider disposal
/// ([ref.onDispose]), so the center never leaks a listener when the
/// container tears down. A rebuild (the event source moved with a re-entry)
/// replaces the subscription the same way.

abstract class _$NotificationCenter extends $Notifier<NotificationCenterState> {
  NotificationCenterState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<NotificationCenterState, NotificationCenterState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<NotificationCenterState, NotificationCenterState>,
              NotificationCenterState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
