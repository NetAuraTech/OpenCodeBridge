// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'tunnel_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the bridge's tunnel data layer
/// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
/// the tailscale daemon lifecycle, and the serve endpoints) lives for the
/// app's life, **built here from the shared base** (issue #708): [build]
/// watches [bridgeBaseProvider] and constructs the repository at the current
/// base — the domain provider is the only place that knows how the repository
/// is built and how long it lives (ADR-0011), and the root writes the single
/// base value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
/// repository is no longer a field passed down the callback chain (the
/// Settings tab's `tunnelClient`); it is the provider's state, and the
/// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
/// of the Settings tab and the Tailscale setup controller (`rerunFromSettings`,
/// which reads this provider and no longer holds a second repository the root
/// seeded). `null` while no base is bound (no bridge, or a re-entry that has
/// not pointed at a new one yet); a re-entry's new base rebuilds the
/// repository at the fresh base, so a consumer never points at a stale base.
/// The [TunnelRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `tunnelProvider.overrideWithValue(fake)`.

@ProviderFor(Tunnel)
final tunnelProvider = TunnelProvider._();

/// The app-level, kept-alive home of the bridge's tunnel data layer
/// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
/// the tailscale daemon lifecycle, and the serve endpoints) lives for the
/// app's life, **built here from the shared base** (issue #708): [build]
/// watches [bridgeBaseProvider] and constructs the repository at the current
/// base — the domain provider is the only place that knows how the repository
/// is built and how long it lives (ADR-0011), and the root writes the single
/// base value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
/// repository is no longer a field passed down the callback chain (the
/// Settings tab's `tunnelClient`); it is the provider's state, and the
/// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
/// of the Settings tab and the Tailscale setup controller (`rerunFromSettings`,
/// which reads this provider and no longer holds a second repository the root
/// seeded). `null` while no base is bound (no bridge, or a re-entry that has
/// not pointed at a new one yet); a re-entry's new base rebuilds the
/// repository at the fresh base, so a consumer never points at a stale base.
/// The [TunnelRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `tunnelProvider.overrideWithValue(fake)`.
final class TunnelProvider
    extends $NotifierProvider<Tunnel, TunnelRepository?> {
  /// The app-level, kept-alive home of the bridge's tunnel data layer
  /// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
  /// the tailscale daemon lifecycle, and the serve endpoints) lives for the
  /// app's life, **built here from the shared base** (issue #708): [build]
  /// watches [bridgeBaseProvider] and constructs the repository at the current
  /// base — the domain provider is the only place that knows how the repository
  /// is built and how long it lives (ADR-0011), and the root writes the single
  /// base value per (re-)entry instead of seeding a repository here.
  ///
  /// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
  /// repository is no longer a field passed down the callback chain (the
  /// Settings tab's `tunnelClient`); it is the provider's state, and the
  /// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
  /// of the Settings tab and the Tailscale setup controller (`rerunFromSettings`,
  /// which reads this provider and no longer holds a second repository the root
  /// seeded). `null` while no base is bound (no bridge, or a re-entry that has
  /// not pointed at a new one yet); a re-entry's new base rebuilds the
  /// repository at the fresh base, so a consumer never points at a stale base.
  /// The [TunnelRepository] holds no resources of its own, so there is no
  /// teardown to perform.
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

String _$tunnelHash() => r'a7a896fc76634529b2c71799b96f5e918c038181';

/// The app-level, kept-alive home of the bridge's tunnel data layer
/// (issue #22, ADR-0011): the plain [TunnelRepository] (the tunnel status,
/// the tailscale daemon lifecycle, and the serve endpoints) lives for the
/// app's life, **built here from the shared base** (issue #708): [build]
/// watches [bridgeBaseProvider] and constructs the repository at the current
/// base — the domain provider is the only place that knows how the repository
/// is built and how long it lives (ADR-0011), and the root writes the single
/// base value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled tunnel threading** (ADR-0011): the tunnel
/// repository is no longer a field passed down the callback chain (the
/// Settings tab's `tunnelClient`); it is the provider's state, and the
/// consumers read it through `ref.watch(tunnelProvider)` — the tunnel section
/// of the Settings tab and the Tailscale setup controller (`rerunFromSettings`,
/// which reads this provider and no longer holds a second repository the root
/// seeded). `null` while no base is bound (no bridge, or a re-entry that has
/// not pointed at a new one yet); a re-entry's new base rebuilds the
/// repository at the fresh base, so a consumer never points at a stale base.
/// The [TunnelRepository] holds no resources of its own, so there is no
/// teardown to perform.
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
