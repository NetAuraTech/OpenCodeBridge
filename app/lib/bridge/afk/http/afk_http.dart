/// The AFK domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #459, ADR-0010): the route, request handler, and path definition
/// of the AFK settings sync endpoint (issue #511) live together in the
/// domain's own HTTP module — the route and what it serves live together.
/// The composition root (the bridge's start wiring) splices this table into
/// the dispatch order; the order is pinned by the route shape test.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../../../afk/model/afk_settings.dart';
import '../../core/http/router.dart';

/// The AFK settings sync (issue #511): the app's current AFK settings —
/// the per-repo arming, the parallel-orbs cap, the model.
const String settingsPath = '/api/afk/settings';

/// The AFK domain's route table (issue #511): the settings sync, in dispatch
/// order. Built over the bridge's live settings-update closure — the same
/// in-process runtime the app's handoff drives ([BridgeServer.updateAfKSettings]
/// via the root) — so the endpoint and the in-process handoff run one runtime,
/// not two.
RouteTable afkRouteTable(
  Future<List<String?>> Function(AfkSettings settings) update,
) => RouteTable([
  // The settings sync (issue #511), before the session matchers (a bare
  // fixed path would otherwise read as a session id to them).
  RouteEntry.fixed(
    'POST',
    settingsPath,
    (request) => _settings(request, update),
  ),
]);

/// The settings sync (issue #511): the body carries the current AFK
/// settings — `{"armedRepos": ["owner/repo", …], "parallelOrbs": 1–10,
/// "model": "provider/model[#variant]"}` (empty model = no pin) — and the
/// handoff runs (the arming diff, the poller's live re-sync, the per-repo
/// fresh-agent bootstrap). The response answers the ensured session ids,
/// one per newly armed repo in the set's order (the same list the in-process
/// call returns; empty when nothing was newly armed). A malformed body is a
/// 400 (the bridge's `invalid_body` convention).
Future<void> _settings(
  HttpRequest request,
  Future<List<String?>> Function(AfkSettings settings) update,
) async {
  final response = request.response;
  AfkSettings? settings;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      final repos = decoded['armedRepos'];
      final cap = decoded['parallelOrbs'];
      final model = decoded['model'];
      // Every field is required and validated against the domain's own
      // bounds — a wrong type, an out-of-range cap, an unparseable model
      // pin, or a repo entry that is not a non-empty string is a 400, not a
      // silent drop (the body IS the settings; a partial read would arm the
      // wrong thing).
      if (repos is List &&
          repos.every((r) => r is String && r.isNotEmpty) &&
          cap is int &&
          cap >= AfkSettings.minParallelOrbs &&
          cap <= AfkSettings.maxParallelOrbs &&
          model is String &&
          isValidAfkModel(model)) {
        settings = AfkSettings(
          // The order-preserving set the domain holds (the persisted order).
          armedRepos: LinkedHashSet<String>.of(repos.cast<String>()),
          parallelOrbs: cap,
          model: model,
        );
      }
    }
  } catch (_) {
    // A malformed body (or a torn connection) is a 400.
  }
  if (settings == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  final ids = await update(settings);
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode({'sessions': ids}));
  await response.close();
}
