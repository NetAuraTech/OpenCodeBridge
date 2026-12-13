/// The host descriptor bootstrap (issue #620, spec #617): the one module that
/// turns the host's shared opencode service descriptor
/// (`~/.local/state/opencode/service.json`) into connectable credentials.
///
/// "Read the host's descriptor, parse its `{url, password}` shape, apply the
/// wildcard→loopback connect rule" used to be implemented three times — the
/// booter's descriptor reads, the sessions HTTP client's host bootstrap, and
/// the event client's host bootstrap — with the clients keeping duplicated
/// copies of the state-path and user constants. A change to the descriptor
/// shape was a three-file change with drift risk. It is one implementation
/// here:
///
/// - the state path stays ADAPTER-ROUTED (issue #596): the default resolves
///   through [opencodeDescriptorPath], the one home the booter's
///   `OpencodeServiceBooter.descriptorFile` writes to, so the reader and the
///   writer point at the same file on every host;
/// - the wildcard→loopback connect rule (issue #591) is CONSUMED from
///   [connectableDescriptorUrl], never re-implemented or moved — connecting
///   through loopback, never the `0.0.0.0` listen address, keeps its single
///   home in `descriptor_url.dart`;
/// - a missing or malformed descriptor is [OpencodeServiceError] (the
///   existing taxonomy — status 0, "a transport failure is status 0"): the
///   clients' bootstrap throws it and callers degrade on it (no descriptor →
///   `opencode_unavailable`); the booter's tolerant reads catch it and treat
///   the file as absent, exactly as its local copy did.
library;

import 'dart:convert';
import 'dart:io';

import '../../../core/host/host_platform_adapter.dart';
import '../host_paths.dart';
import 'descriptor_url.dart';
import 'opencode_service.dart';

/// The Basic-auth username the shared opencode service expects (the password
/// comes from the descriptor).
const String kOpencodeBasicUser = 'opencode';

/// The host's connectable descriptor credentials: the service's base URL —
/// the wildcard→loopback connect form (issue #591) — and its Basic-auth
/// password. The url stays the connectable **string** (consumers parse it
/// where they always did); a malformed url string is the consumer's
/// `Uri.parse` failure it always was.
typedef OpencodeDescriptorCredentials = ({String url, String password});

/// The default descriptor state path: the file the opencode service publishes
/// its `url` + `password` in, resolved through the host-platform adapter's
/// home (issue #596) — the one home the booter's
/// `OpencodeServiceBooter.descriptorFile` writes to, so the reader and the
/// writer point at the same file on every host.
String defaultDescriptorStatePath([HostPlatformAdapter? host]) =>
    opencodeDescriptorPath(host);

/// Parses one descriptor-shaped `{url, password}` record (a file's contents
/// decoded as JSON): the pair with the url in its loopback connect form
/// (issue #591), or `null` when [raw] is not a descriptor record (a non-object
/// document, an absent or empty `url`, an absent `password`) — the caller
/// decides whether absent is an error ([readHostOpencodeDescriptor]) or just
/// "no service here" (the booter's resolve loop).
///
/// The url is normalized here — the CLI records a LISTEN address (`0.0.0.0`),
/// and connecting to it is invalid on Windows — through the single
/// [connectableDescriptorUrl] home.
({String url, String password})? parseOpencodeDescriptorRecord(Object? raw) {
  if (raw is! Map<String, Object?>) return null;
  final url = raw['url'];
  final password = raw['password'];
  if (url is! String || url.isEmpty || password is! String) return null;
  return (url: connectableDescriptorUrl(url), password: password);
}

/// Reads and parses the host's shared-service descriptor at [statePath] (the
/// default [defaultDescriptorStatePath], adapter-routed) into the connectable
/// [OpencodeDescriptorCredentials].
///
/// A missing or malformed descriptor — no file, unreadable, non-object JSON,
/// absent or empty `url`, absent `password` — throws [OpencodeServiceError]
/// (status 0): the existing failure taxonomy, on which the callers degrade
/// (no descriptor → `opencode_unavailable`).
Future<OpencodeDescriptorCredentials> readHostOpencodeDescriptor({
  String? statePath,
  HostPlatformAdapter? host,
}) async {
  final file = File(statePath ?? defaultDescriptorStatePath(host));
  final Object? raw;
  try {
    raw = jsonDecode(await file.readAsString());
  } on Object catch (e) {
    throw OpencodeServiceError(0, 'the service descriptor is unreadable: $e');
  }
  final credentials = parseOpencodeDescriptorRecord(raw);
  if (credentials == null) {
    throw const OpencodeServiceError(
      0,
      'the service descriptor carries no url + password',
    );
  }
  return credentials;
}
