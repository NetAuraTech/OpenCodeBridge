import 'dart:io';

/// A spy [HttpClient] for the loopback proxy-policy tests (issue #577).
///
/// `HttpClient.findProxy` is write-only — the policy a production seam
/// assigns cannot be read back off the client — so the seam's assignment is
/// observed here instead: the spy records the assigned policy function and
/// resolves it for a sample URL, an observable equivalent that needs no real
/// proxy environment.
///
/// Only [openUrl] and [close] forward to a real inner [HttpClient]; every
/// other member falls through [noSuchMethod] and throws — drive traffic
/// through [openUrl] only. The inner client is constructed in the test's
/// default zone: construct the spy OUTSIDE any [HttpOverrides.runZoned]
/// zone (and with [HttpOverrides.global] unset), or the factory hands the
/// spy to itself and [openUrl] recurses.
class ProxyPolicySpy implements HttpClient {
  ProxyPolicySpy() : _inner = HttpClient();

  final HttpClient _inner;

  /// The proxy policy function assigned to this client, or `null` when no
  /// policy was assigned (the client keeps its default, environment-based
  /// proxy behavior).
  String Function(Uri url)? assignedPolicy;

  /// Resolves [url] through the assigned policy; `null` when no policy was
  /// assigned.
  String? policyFor(Uri url) => assignedPolicy?.call(url);

  @override
  set findProxy(String Function(Uri url)? f) {
    assignedPolicy = f;
    _inner.findProxy = f;
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _inner.openUrl(method, url);

  @override
  void close({bool force = false}) => _inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
