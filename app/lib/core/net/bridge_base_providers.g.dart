// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'bridge_base_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The one shared home of the app's bridge base URI (issue #708, ADR-0011):
/// the base every client repository is built against — the bridge child's
/// loopback base in server mode, the tunnel URL from Settings in client mode.
/// The app root writes the **single value** per (re-)entry ([bind]); the
/// domain repository providers then build their repositories from this base
/// on demand (their `build` reads it through `ref.watch`, so a re-entry
/// rebuilds every repository at the fresh base and the root no longer knows
/// the construction shape).
///
/// `null` until the first entry (no bridge, or the client mode without a
/// tunnel URL): every repository provider answers `null` — the consumers
/// show their "no bridge" states. A re-entry replaces the value, never
/// accumulates: the previous repositories are dropped with the rebuild.
///
/// The provider holds the value only (a kept-alive [Notifier]); the
/// repositories' construction and lifetime belong to the domain providers
/// that build them — ADR-0011's shape ("the provider is the only place that
/// knows how a given domain object is built and how long it lives").

@ProviderFor(BridgeBase)
final bridgeBaseProvider = BridgeBaseProvider._();

/// The one shared home of the app's bridge base URI (issue #708, ADR-0011):
/// the base every client repository is built against — the bridge child's
/// loopback base in server mode, the tunnel URL from Settings in client mode.
/// The app root writes the **single value** per (re-)entry ([bind]); the
/// domain repository providers then build their repositories from this base
/// on demand (their `build` reads it through `ref.watch`, so a re-entry
/// rebuilds every repository at the fresh base and the root no longer knows
/// the construction shape).
///
/// `null` until the first entry (no bridge, or the client mode without a
/// tunnel URL): every repository provider answers `null` — the consumers
/// show their "no bridge" states. A re-entry replaces the value, never
/// accumulates: the previous repositories are dropped with the rebuild.
///
/// The provider holds the value only (a kept-alive [Notifier]); the
/// repositories' construction and lifetime belong to the domain providers
/// that build them — ADR-0011's shape ("the provider is the only place that
/// knows how a given domain object is built and how long it lives").
final class BridgeBaseProvider extends $NotifierProvider<BridgeBase, Uri?> {
  /// The one shared home of the app's bridge base URI (issue #708, ADR-0011):
  /// the base every client repository is built against — the bridge child's
  /// loopback base in server mode, the tunnel URL from Settings in client mode.
  /// The app root writes the **single value** per (re-)entry ([bind]); the
  /// domain repository providers then build their repositories from this base
  /// on demand (their `build` reads it through `ref.watch`, so a re-entry
  /// rebuilds every repository at the fresh base and the root no longer knows
  /// the construction shape).
  ///
  /// `null` until the first entry (no bridge, or the client mode without a
  /// tunnel URL): every repository provider answers `null` — the consumers
  /// show their "no bridge" states. A re-entry replaces the value, never
  /// accumulates: the previous repositories are dropped with the rebuild.
  ///
  /// The provider holds the value only (a kept-alive [Notifier]); the
  /// repositories' construction and lifetime belong to the domain providers
  /// that build them — ADR-0011's shape ("the provider is the only place that
  /// knows how a given domain object is built and how long it lives").
  BridgeBaseProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'bridgeBaseProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$bridgeBaseHash();

  @$internal
  @override
  BridgeBase create() => BridgeBase();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Uri? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Uri?>(value),
    );
  }
}

String _$bridgeBaseHash() => r'f63151922a2e712cf1aceffa20bcb426a5ebd53d';

/// The one shared home of the app's bridge base URI (issue #708, ADR-0011):
/// the base every client repository is built against — the bridge child's
/// loopback base in server mode, the tunnel URL from Settings in client mode.
/// The app root writes the **single value** per (re-)entry ([bind]); the
/// domain repository providers then build their repositories from this base
/// on demand (their `build` reads it through `ref.watch`, so a re-entry
/// rebuilds every repository at the fresh base and the root no longer knows
/// the construction shape).
///
/// `null` until the first entry (no bridge, or the client mode without a
/// tunnel URL): every repository provider answers `null` — the consumers
/// show their "no bridge" states. A re-entry replaces the value, never
/// accumulates: the previous repositories are dropped with the rebuild.
///
/// The provider holds the value only (a kept-alive [Notifier]); the
/// repositories' construction and lifetime belong to the domain providers
/// that build them — ADR-0011's shape ("the provider is the only place that
/// knows how a given domain object is built and how long it lives").

abstract class _$BridgeBase extends $Notifier<Uri?> {
  Uri? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<Uri?, Uri?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Uri?, Uri?>,
              Uri?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
