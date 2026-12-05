import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';

/// The state of the app's link to the bridge, as driven by the health
/// endpoint. This is what the discreet connection indicator reflects.
enum LinkState { connecting, connected, disconnected }

/// Probes a bridge health URI and reports whether the bridge answers.
/// Returns `true` when reachable.
typedef HealthProbe = Future<bool> Function(Uri healthUri);

/// Polls a bridge health endpoint and publishes the resulting [LinkState].
///
/// This is the single source of truth for the connection indicator: server
/// mode points it at the embedded bridge on loopback, client mode at the
/// tunnel URL from Settings.
class ConnectionMonitor extends ChangeNotifier {
  ConnectionMonitor({
    this.interval = const Duration(seconds: 5),
    this._probe,
    this._auth,
  });

  /// How often the health endpoint is polled.
  final Duration interval;

  final HealthProbe? _probe;
  AuthHeaderProvider? _auth;

  /// (Re)sets the Access header provider (issue #23): the default probe
  /// reads it on every tick.
  void setAuth(AuthHeaderProvider? auth) => _auth = auth;
  Timer? _timer;
  Uri Function()? _target;
  LinkState _state = LinkState.connecting;

  /// The current link state.
  LinkState get state => _state;

  /// The last probe's target: the URI the health probe last ran against
  /// (issue #513): the bridge-down error surface reads it to tell the user
  /// *which* bridge is unreachable, without owning a second probe. `null`
  /// before the first probe and after [disconnect].
  Uri? get lastProbedUri => _lastProbed;
  Uri? _lastProbed;

  /// Begins polling the health URI that [healthUri] provides. Replaces any
  /// previous target; [healthUri] is read on every tick, so a target that
  /// follows a live setting (the client-mode tunnel URL) needs no rewiring.
  void connect(Uri Function() healthUri) {
    _target = healthUri;
    _setState(LinkState.connecting);
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => _tick());
    _tick();
  }

  /// Runs the health probe immediately (issue #41, app lifecycle): on
  /// returning to the foreground, the indicator refreshes without waiting
  /// for the next tick. A no-op while not connected to a target.
  Future<void> reprobe() {
    final targetProvider = _target;
    if (targetProvider == null) return Future<void>.value();
    _setState(LinkState.connecting);
    return _tick();
  }

  /// Stops polling and reports disconnected.
  void disconnect() {
    _timer?.cancel();
    _timer = null;
    _target = null;
    _setState(LinkState.disconnected);
  }

  Future<void> _tick() async {
    final targetProvider = _target;
    if (targetProvider == null) return;
    Uri? target;
    bool reachable = false;
    try {
      // The target is read inside the try: a target provider that throws
      // (the bridge's healthUri getter after its server closed) reads as
      // unreachable, exactly as a failed probe does.
      target = targetProvider();
      final probe = _probe ?? (Uri uri) => _defaultProbe(uri, _auth);
      reachable = await probe(target);
    } catch (_) {
      reachable = false;
    }
    // Ignore the result if we disconnected meanwhile.
    if (targetProvider == _target) {
      if (target != null) _lastProbed = target;
      _setState(reachable ? LinkState.connected : LinkState.disconnected);
    }
  }

  void _setState(LinkState next) {
    if (next == _state) return;
    _state = next;
    notifyListeners();
  }

  /// The default probe: a `GET` on the health URI (issue #23: with [auth],
  /// carrying the `Authorization: Bearer` header and refreshing on `401`).
  static Future<bool> _defaultProbe(
    Uri healthUri,
    AuthHeaderProvider? auth,
  ) async {
    final client = sharedClientPool.forBase(healthUri);
    try {
      final response = await bridgeRequest(
        client,
        'GET',
        healthUri,
        auth: auth,
      ).timeout(const Duration(seconds: 3));
      await response.drain<void>();
      return response.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
