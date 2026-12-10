/// The descriptor-url normalization (issue #591).
///
/// The opencode CLI records its service url in the shared descriptor
/// (`~/.local/state/opencode/service.json`) as a **listen** address —
/// `http://0.0.0.0:<port>` on recent versions. A listen address is not a
/// connect address: connecting *to* `0.0.0.0` is invalid on Windows
/// (WSAENOTCONN, errno 10057), while Linux silently aliases it to loopback.
/// Every consumer of the descriptor's url — the booter's attach probes
/// (cases 2/3) and the service clients built from it — must aim at the
/// loopback form instead: `0.0.0.0` → `127.0.0.1`, the IPv6 wildcard `[::]`
/// → `[::1]`. A concrete host (loopback, LAN, a named host) is left as-is.
library;

/// The wildcard hosts, as [Uri.host] reports them (brackets stripped for the
/// IPv6 form).
const Set<String> _wildcardHosts = {'0.0.0.0', '::'};

/// The loopback connect form of the wildcard host [Uri.host] reports, or
/// [host] unchanged when it is not a wildcard.
String loopbackForWildcardHost(String host) => switch (host) {
  '0.0.0.0' => '127.0.0.1',
  '::' => '[::1]',
  _ => host,
};

/// [url] with a wildcard host rewritten to its loopback connect form (the
/// shape the descriptor's url must carry before anything connects to it —
/// see the library doc).
String connectableDescriptorUrl(String url) {
  final parsed = Uri.tryParse(url);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    return url;
  }
  if (!_wildcardHosts.contains(parsed.host)) return url;
  return parsed.replace(host: loopbackForWildcardHost(parsed.host)).toString();
}
