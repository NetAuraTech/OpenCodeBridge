import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'bridge_base_providers.g.dart';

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
@Riverpod(keepAlive: true)
class BridgeBase extends _$BridgeBase {
  @override
  Uri? build() => null;

  /// Writes the (re-)entry's base, or `null` on a re-entry that leaves no
  /// bridge (server mode without a child, or the client mode's tunnel URL
  /// cleared). A single value per re-entry: every repository provider
  /// rebuilding on it points at the fresh base, never a stale one.
  void bind(Uri? base) {
    state = base;
  }
}
