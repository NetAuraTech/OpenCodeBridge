// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'tunnel_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the bridge's tunnel data layer
/// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
/// recheck, start, login, and assisted-setup endpoints) lives for the app's
/// life, **seeded by the app root** once there is a bridge to point at — the
/// root's imperative boot builds the repository at the current base URI and
/// Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
/// repository is no longer a field passed down the callback chain (the
/// Settings tab's `tunnelClient`); it is the provider's state, and the
/// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
/// of the Settings tab and the assisted-setup wizard. `null` until the root
/// seeds it (no bridge, or a re-entry that has not pointed at a new one
/// yet); the `ref.onDispose` drops the reference when the kept-alive provider
/// goes away (the container tearing down at app exit) — the [TunnelRepository]
/// holds no resources of its own, so there is no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `tunnelProvider.overrideWithValue(fake)`.

@ProviderFor(Tunnel)
final tunnelProvider = TunnelProvider._();

/// The app-level, kept-alive home of the bridge's tunnel data layer
/// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
/// recheck, start, login, and assisted-setup endpoints) lives for the app's
/// life, **seeded by the app root** once there is a bridge to point at — the
/// root's imperative boot builds the repository at the current base URI and
/// Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
/// repository is no longer a field passed down the callback chain (the
/// Settings tab's `tunnelClient`); it is the provider's state, and the
/// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
/// of the Settings tab and the assisted-setup wizard. `null` until the root
/// seeds it (no bridge, or a re-entry that has not pointed at a new one
/// yet); the `ref.onDispose` drops the reference when the kept-alive provider
/// goes away (the container tearing down at app exit) — the [TunnelRepository]
/// holds no resources of its own, so there is no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `tunnelProvider.overrideWithValue(fake)`.
final class TunnelProvider
    extends $NotifierProvider<Tunnel, TunnelRepository?> {
  /// The app-level, kept-alive home of the bridge's tunnel data layer
  /// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
  /// recheck, start, login, and assisted-setup endpoints) lives for the app's
  /// life, **seeded by the app root** once there is a bridge to point at — the
  /// root's imperative boot builds the repository at the current base URI and
  /// Access header provider, and hands it in here.
  ///
  /// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
  /// repository is no longer a field passed down the callback chain (the
  /// Settings tab's `tunnelClient`); it is the provider's state, and the
  /// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
  /// of the Settings tab and the assisted-setup wizard. `null` until the root
  /// seeds it (no bridge, or a re-entry that has not pointed at a new one
  /// yet); the `ref.onDispose` drops the reference when the kept-alive provider
  /// goes away (the container tearing down at app exit) — the [TunnelRepository]
  /// holds no resources of its own, so there is no teardown to perform.
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `tunnelProvider.overrideWithValue(fake)`.
  TunnelProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'tunnelProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$tunnelHash();

  @$internal
  @override
  Tunnel create() => Tunnel();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(TunnelRepository? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<TunnelRepository?>(value),
    );
  }
}

String _$tunnelHash() => r'07432f6c9edc5e584b9b1d0bb3017aef9d5d2581';

/// The app-level, kept-alive home of the bridge's tunnel data layer
/// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
/// recheck, start, login, and assisted-setup endpoints) lives for the app's
/// life, **seeded by the app root** once there is a bridge to point at — the
/// root's imperative boot builds the repository at the current base URI and
/// Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
/// repository is no longer a field passed down the callback chain (the
/// Settings tab's `tunnelClient`); it is the provider's state, and the
/// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
/// of the Settings tab and the assisted-setup wizard. `null` until the root
/// seeds it (no bridge, or a re-entry that has not pointed at a new one
/// yet); the `ref.onDispose` drops the reference when the kept-alive provider
/// goes away (the container tearing down at app exit) — the [TunnelRepository]
/// holds no resources of its own, so there is no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `tunnelProvider.overrideWithValue(fake)`.

abstract class _$Tunnel extends $Notifier<TunnelRepository?> {
  TunnelRepository? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<TunnelRepository?, TunnelRepository?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<TunnelRepository?, TunnelRepository?>,
              TunnelRepository?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
