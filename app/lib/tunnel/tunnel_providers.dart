import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'tunnel_repository.dart';

part 'tunnel_providers.g.dart';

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
@Riverpod(keepAlive: true)
class Tunnel extends _$Tunnel {
  TunnelRepository? _bound;

  /// The repository, or `null` until the root seeds it.
  TunnelRepository? get repository => _bound;

  @override
  TunnelRepository? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds (or clears) the provider from the repository the app root built at
  /// the current base URI, or `null` on a re-entry (server mode without a
  /// bridge, or the tunnel URL cleared). Replaces the previous binding, so a
  /// re-entry never leaves a consumer pointing at a stale base.
  void bind(TunnelRepository? repository) {
    _bound = repository;
    state = repository;
  }
}
