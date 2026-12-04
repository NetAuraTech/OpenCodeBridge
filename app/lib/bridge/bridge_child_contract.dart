/// The bridge child's readiness contract (issue #512, ADR-0013): the one
/// line the app-owned bridge child prints on stdout when its server is up
/// and listening, and the parser for it. A `*_contract.dart` file — the
/// two-halves guard's shared-contract rule: the child (bridge half) prints
/// with [bridgeReadyLine], the app's launcher (client half) reads with
/// [parseBridgeReadyLine], and both sides import this one file.
library;

/// The ready line's prefix: the marker the launcher scans stdout for.
const String _readyPrefix = 'opencodebridge:bridge-ready';

/// The standalone bridge binary's name (issue #512/#514): the packaged
/// child executable the launcher resolves next to the app executable, and
/// the name the release bundle packages it under.
const String kBridgeChildBinaryName = 'opencodebridge-bridge';

/// The ready line for [healthUri]: the single stdout line the child prints
/// after `BridgeServer.start()` returned (the port is bound, the tunnel and
/// the host opencode boot have run). The launcher learns the child's health
/// URI from this line — the child does not pass its port back any other way.
String bridgeReadyLine(Uri healthUri) => '$_readyPrefix $healthUri';

/// Parses a child stdout line into the health URI it announces, `null` when
/// the line is not a ready line (any other output — logs, diagnostics — is
/// ignored by the launcher).
///
/// The announced URI must be absolute with a scheme and a host (the health
/// URI's shape): a bare relative path is not a reachable address.
Uri? parseBridgeReadyLine(String line) {
  final trimmed = line.trim();
  if (!trimmed.startsWith('$_readyPrefix ')) return null;
  final uri = Uri.tryParse(trimmed.substring(_readyPrefix.length + 1));
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
  return uri;
}
