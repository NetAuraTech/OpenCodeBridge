import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/afk/model/afk_settings.dart';
import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';

/// The app-side client of the bridge's AFK settings sync (issue #511): the
/// current AFK settings — the per-repo arming, the parallel-orbs cap, the
/// model — handed to the bridge over its HTTP surface. In server mode the
/// bridge is loopback (ADR-0001); `auth` is `null` then.
///
/// The wire path is hardcoded here (the [NotifyClient] precedent): the
/// bridge's HTTP surface (`lib/bridge/afk/http/`) stays on the other half of
/// the boundary — the client never imports it, the path string is the
/// contract.
class AfkClient {
  AfkClient(this._base, {this._auth});

  /// The bridge's base URI, e.g. `http://127.0.0.1:48201/`.
  final Uri _base;

  /// The Access login's header provider (issue #23); `null` in server mode.
  final AuthHeaderProvider? _auth;

  /// Syncs [settings] to the bridge (the settings-sync endpoint): the handoff
  /// runs the arming diff, the poller's live re-sync, and the per-repo
  /// fresh-agent bootstrap — the same runtime the in-process call drives.
  /// Returns the ensured session ids, one per newly armed repo in the set's
  /// order (empty when nothing was newly armed, and `null` ids where a repo's
  /// checkout could not be resolved yet).
  Future<List<String?>> syncSettings(AfkSettings settings) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/afk/settings'),
        body: jsonEncode({
          'armedRepos': settings.armedRepos.toList(),
          'parallelOrbs': settings.parallelOrbs,
          'model': settings.model,
        }),
        contentType: ContentType.json,
        auth: _auth,
      );
      final raw = await utf8.decodeStream(response);
      if (response.statusCode != HttpStatus.ok) {
        throw AfkClientError(
          response.statusCode,
          'the AFK settings were not synced',
        );
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?> && decoded['sessions'] is List) {
        return (decoded['sessions'] as List)
            .map((id) => id as String?)
            .toList();
      }
      return const <String?>[];
    } on AfkClientError {
      rethrow;
    } catch (error) {
      throw AfkClientError(0, '$error');
    }
  }
}

/// One failed AFK settings sync (the bridge is unreachable — status 0 — or
/// answered an error: 400 on a malformed body, which the app never sends).
class AfkClientError implements Exception {
  const AfkClientError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'AfkClientError($statusCode: $message)';
}
