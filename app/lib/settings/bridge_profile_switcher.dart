import 'package:opencodebridge/core/app/tunnel_url.dart';
import 'package:opencodebridge/core/net/connection_monitor.dart';

import 'model/bridge_profile.dart';
import 'settings_repository.dart';

/// Switches the client to a bridge profile (issue #775): the profile's
/// health endpoint is tested first, and only a reachable profile becomes
/// the last-used one and triggers the client rebind ([onSwitched]).
///
/// A failed test (unreachable, or a throwing probe) switches nothing: the
/// last-used marker and the current binding stay as they were. Server mode
/// never reaches here — profiles are client-mode only and the section that
/// drives this is rendered only in client mode, so the loopback-only
/// server binding is untouched.
/// The health endpoint's path (`GET /api/health`), duplicated as a client
/// literal so the client half does not import the bridge half's HTTP core
/// (the two-halves guard, ADR-0010).
const String _healthPath = '/api/health';

class BridgeProfileSwitcher {
  BridgeProfileSwitcher({
    required this.settings,
    required this.probe,
    this.onSwitched,
  });

  /// The persisted profiles / last-used marker.
  final SettingsRepository settings;

  /// The existing connection test/health check ([HealthProbe], the
  /// [ConnectionMonitor]'s probe shape).
  final HealthProbe probe;

  /// Rebinds the client to the switched profile's base. Called only after
  /// the test passed and the marker moved, so a rebind reads the new
  /// profile as the last-used one.
  final void Function(BridgeProfile profile)? onSwitched;

  /// Tests [profile] and, on success only, marks it last-used and calls
  /// [onSwitched]. Returns `true` when the switch happened.
  Future<bool> switchTo(BridgeProfile profile) async {
    if (!settings.bridgeProfiles.any((p) => p.name == profile.name)) {
      return false;
    }
    final bool reachable;
    try {
      reachable = await probe(
        parseTunnelUrl(profile.url).replace(path: _healthPath),
      );
    } catch (_) {
      return false;
    }
    if (!reachable) return false;
    settings.markBridgeProfileAsLastUsed(profile.name);
    onSwitched?.call(profile);
    return true;
  }
}
