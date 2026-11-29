import 'dart:io';

/// The bridge server plumbing (ADR-0001): the loopback bind, the dispatch
/// loop (the route table the composition root built), and the shutdown.
///
/// This is the transport half of the bridge's HTTP core — the bridge
/// counterpart of the client's network core (`core/net`). It holds no route
/// wiring of its own: the composition root ([bridge_server.dart]) builds the
/// ordered route table from the bridge's live components and hands the
/// per-request dispatch to the plumbing, and the plumbing never reaches back
/// into the wiring. The loopback server is the single listener the app talks
/// to, in every mode and on every machine; the host-IP listener (spec §8.5)
/// is an added listener for the orb containers, never a replacement.
class BridgeServerPlumbing {
  BridgeServerPlumbing._(this._server);

  /// The loopback host. The bridge never listens on anything else
  /// (ADR-0001); the host-IP listener's skip logic keys off it.
  static const String loopbackHost = '127.0.0.1';

  final HttpServer _server;

  /// The per-request routing the loopback listener serves (the single
  /// dispatch through the route table, issue #253, C3): set by [listen],
  /// reused by [listenOnHostIp].
  late final Future<void> Function(HttpRequest) _dispatch;

  /// The listener on the host's docker-bridge address (spec §8.5); `null`
  /// when the bind was unneeded (loopback/0.0.0.0) or failed (degraded
  /// mode: the loopback app is unaffected, the containers just cannot reach
  /// the bridge).
  HttpServer? _hostServer;

  /// Binds [host] and [port] (the loopback server). Pass [port] as 0 to let
  /// the OS assign a free port (tests). The port is bound first so a port
  /// conflict (e.g. a second server-mode instance) fails fast, before any
  /// opencode service or on-disk work. The server does not listen yet: the
  /// composition root calls [listen] once the route table is built, so no
  /// request can arrive before the dispatch exists.
  static Future<BridgeServerPlumbing> bind({
    required String host,
    required int port,
  }) async {
    return BridgeServerPlumbing._(await HttpServer.bind(host, port));
  }

  /// Where the bridge listens, e.g. `http://127.0.0.1:48201/`.
  Uri get baseUri =>
      Uri.parse('http://${_server.address.host}:${_server.port}/');

  /// Starts serving: the loopback server listens on [dispatch], the
  /// per-request routing (a single dispatch through the route table the
  /// composition root built, issue #253, C3). The table's handler closures
  /// read the live components per request, so a wiring change (a reload, a
  /// task-service re-arm) is visible to a running bridge without rebinding
  /// the port or re-listening.
  void listen(Future<void> Function(HttpRequest) dispatch) {
    _dispatch = dispatch;
    _server.listen(dispatch);
  }

  /// The host-IP listener (spec §8.5): the bridge additionally listens on
  /// the host's docker-bridge address (the `docker0` interface's address —
  /// [hostDockerHostIp] resolves it) at the same port, because the orb
  /// containers reach it as `http://host.docker.internal:<port>` and
  /// `--add-host` maps that name to this address — the loopback bind never
  /// covers it. A bind failure is degraded mode: the loopback app is
  /// unaffected, the containers just cannot reach the bridge.
  Future<void> listenOnHostIp(
    Future<String> Function() hostDockerHostIp,
  ) async {
    final host = await hostDockerHostIp();
    if (host == loopbackHost || host == '0.0.0.0') return;
    try {
      final hostServer = await HttpServer.bind(host, _server.port);
      _hostServer = hostServer;
      hostServer.listen(_dispatch);
    } catch (_) {
      // Degraded mode: the loopback listener serves the app as usual.
    }
  }

  /// Closes the listeners (the loopback server, then the host-IP listener
  /// when one was bound). The component shutdowns (the event hub, the tunnel
  /// child, the opencode service, …) stay in the composition root, which
  /// calls this before closing them.
  Future<void> close() async {
    await _server.close(force: true);
    await _hostServer?.close(force: true);
  }
}
