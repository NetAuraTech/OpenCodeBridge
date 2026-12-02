// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'net_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the connection monitor (issue #469):
/// the plain [ConnectionMonitor] (the health probe behind the connection
/// indicator) is built once by this provider and lives for the app's life —
/// the root reads it through [connectionMonitorProvider] instead of fielding
/// it, and the [ref.onDispose] cancels its polling timer when the kept-alive
/// provider goes away (the container tearing down at app exit).
///
/// **Replaces the hand-rolled monitor threading**: the monitor is no longer
/// a root field handed down to the shell; it is the provider's state.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `connectionMonitorProvider.overrideWithValue(fake)` — an override value
/// is not disposed by the container, so a test-owned fake keeps its own
/// manual disposal.

@ProviderFor(connectionMonitor)
final connectionMonitorProvider = ConnectionMonitorProvider._();

/// The app-level, kept-alive home of the connection monitor (issue #469):
/// the plain [ConnectionMonitor] (the health probe behind the connection
/// indicator) is built once by this provider and lives for the app's life —
/// the root reads it through [connectionMonitorProvider] instead of fielding
/// it, and the [ref.onDispose] cancels its polling timer when the kept-alive
/// provider goes away (the container tearing down at app exit).
///
/// **Replaces the hand-rolled monitor threading**: the monitor is no longer
/// a root field handed down to the shell; it is the provider's state.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `connectionMonitorProvider.overrideWithValue(fake)` — an override value
/// is not disposed by the container, so a test-owned fake keeps its own
/// manual disposal.

final class ConnectionMonitorProvider
    extends
        $FunctionalProvider<
          ConnectionMonitor,
          ConnectionMonitor,
          ConnectionMonitor
        >
    with $Provider<ConnectionMonitor> {
  /// The app-level, kept-alive home of the connection monitor (issue #469):
  /// the plain [ConnectionMonitor] (the health probe behind the connection
  /// indicator) is built once by this provider and lives for the app's life —
  /// the root reads it through [connectionMonitorProvider] instead of fielding
  /// it, and the [ref.onDispose] cancels its polling timer when the kept-alive
  /// provider goes away (the container tearing down at app exit).
  ///
  /// **Replaces the hand-rolled monitor threading**: the monitor is no longer
  /// a root field handed down to the shell; it is the provider's state.
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `connectionMonitorProvider.overrideWithValue(fake)` — an override value
  /// is not disposed by the container, so a test-owned fake keeps its own
  /// manual disposal.
  ConnectionMonitorProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'connectionMonitorProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$connectionMonitorHash();

  @$internal
  @override
  $ProviderElement<ConnectionMonitor> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  ConnectionMonitor create(Ref ref) {
    return connectionMonitor(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ConnectionMonitor value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ConnectionMonitor>(value),
    );
  }
}

String _$connectionMonitorHash() => r'df2a6bd261f0b0b0094b0feefec861609a002645';
