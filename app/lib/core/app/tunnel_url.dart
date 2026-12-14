/// Parses the tunnel URL entered in Settings (issue #23).
///
/// A bare hostname (no scheme) is treated as `https`: the serve edge is
/// served over TLS (ADR-0014 — the probe verified the MagicDNS HTTPS edge),
/// and the hostname alone is what a user naturally types. An empty value
/// stays hostless, so the caller sees the "set a tunnel URL" state rather
/// than a fake host.
///
/// The coercion is unchanged through the Tailscale pivot (spec #652, ticket
/// #656): the probe verified client mode against a plain tailnet URL works
/// with zero connection-logic changes.
Uri parseTunnelUrl(String raw) {
  final value = raw.trim();
  return Uri.parse(
    value.contains('://') || value.isEmpty ? value : 'https://$value',
  );
}
