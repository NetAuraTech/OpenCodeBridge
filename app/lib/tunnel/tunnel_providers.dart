import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../core/net/bridge_base_providers.dart';
import 'tunnel_repository.dart';

part 'tunnel_providers.g.dart';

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
@Riverpod(keepAlive: true)
class Tunnel extends _$Tunnel {
  @override
  TunnelRepository? build() {
    final base = ref.watch(bridgeBaseProvider);
    if (base == null) return null;
    return TunnelRepository(base);
  }
}
