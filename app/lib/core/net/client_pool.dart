import 'dart:io';

/// The client core's shared, kept-open [HttpClient] per bridge base URL
/// (approved behavior change #1, v1.0.0 #453 — the #443 research's cheaper
/// alternative): every client request against one bridge rides one client
/// instead of a fresh [HttpClient] per request, so the per-request TCP
/// connect+close (the largest single piece of the loopback round trip —
/// `bench/loopback_seam_bench.dart`: ~0.37 ms → ~0.12 ms for the refresh
/// round trip) is paid once, not per request.
///
/// The semantics are the old ones: no new timeouts, no new error shapes —
/// the same [bridgeRequest] frame runs on the pooled client, and a dead
/// pooled connection is re-established lazily on the next request. The
/// clients are process-lived (the app's lifetime, app-level keep-alive):
/// nothing closes them, which is the point. Every client carries the
/// loopback proxy policy ([bridgeHttpClient], issue #577).
class ClientPool {
  final Map<String, HttpClient> _clients = {};

  /// The one kept-open client for [base] (created on first use), carrying
  /// the loopback proxy policy ([bridgeHttpClient], issue #577).
  HttpClient forBase(Uri base) {
    final key = '${base.scheme}://${base.host}:${base.port}';
    return _clients.putIfAbsent(key, () => bridgeHttpClient(base));
  }
}

/// Whether [base] addresses the bridge on loopback — the embedded bridge in
/// server mode: `localhost`, any `127.0.0.0/8` IPv4 address, or `::1`
/// (issue #577). Client mode's tunnel URL is not loopback.
bool isLoopbackBridgeBase(Uri base) {
  final host = base.host.toLowerCase();
  if (host == 'localhost') return true;
  final address = InternetAddress.tryParse(host);
  return address != null && address.isLoopback;
}

/// A fresh [HttpClient] for the bridge at [base], carrying the loopback
/// proxy policy (issue #577): Dart's [HttpClient] follows the
/// `HTTP_PROXY`/`http_proxy` environment variables by default — including
/// for `127.0.0.1`, which is exempted only via `NO_PROXY`, and nothing in
/// the app sets a proxy policy — so a dead or hostile proxy env var would
/// hijack (and break) every server-mode bridge call (the repro was
/// confirmed on Linux: the loopback request even arrives at the proxy in
/// absolute form). A loopback base therefore always connects directly
/// (`DIRECT`), regardless of proxy env vars. A non-loopback base (client
/// mode's tunnel URL) gets no policy: its default, env-driven proxy
/// behavior is untouched.
HttpClient bridgeHttpClient(Uri base) {
  final client = HttpClient();
  if (isLoopbackBridgeBase(base)) {
    client.findProxy = (Uri uri) => 'DIRECT';
  }
  return client;
}

/// The app-wide pool: every client-half request against the bridge rides
/// its base's one shared, kept-open client.
final ClientPool sharedClientPool = ClientPool();
