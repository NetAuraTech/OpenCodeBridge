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
/// nothing closes them, which is the point.
class ClientPool {
  final Map<String, HttpClient> _clients = {};

  /// The one kept-open client for [base] (created on first use).
  HttpClient forBase(Uri base) {
    final key = '${base.scheme}://${base.host}:${base.port}';
    return _clients.putIfAbsent(key, () => HttpClient());
  }
}

/// The app-wide pool: every client-half request against the bridge rides
/// its base's one shared, kept-open client.
final ClientPool sharedClientPool = ClientPool();
