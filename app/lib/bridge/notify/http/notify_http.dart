/// The notify domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #459, ADR-0010): the route, request handler, and path definition
/// of the push registration endpoint (issue #24) live together in the
/// domain's own HTTP module — the route and what it serves live together.
/// The composition root (the bridge's start wiring) splices this table into
/// the dispatch order; the order is pinned by the route shape test and is
/// unchanged by the move.
library;

import 'dart:convert';
import 'dart:io';

import '../../../notify/notify_kind.dart';
import '../../core/http/router.dart';
import '../notify_service.dart';

/// The push registration (issue #24): the app's FCM device token plus the
/// events its Settings toggles have enabled.
const String deviceTokenPath = '/api/notify/device-token';

/// The notify domain's route table (v1.0.0, ticket #459): the push
/// registration, in dispatch order. Built over the domain's live
/// [NotifyService] (the composition root hands the bridge's live notify,
/// read per request — `null` when this machine has no Firebase service
/// account, in which case the endpoint reports `notify_unconfigured`) — so
/// a wiring change (the Settings-save reload) is visible to a running bridge
/// without re-building the table.
RouteTable notifyRouteTable(NotifyService? Function() notify) => RouteTable([
  // The push registration (issue #24), before the session matchers (a bare
  // list path would otherwise read as a session id to them). The live notify
  // is read per request (the Settings-save reload).
  RouteEntry.fixed(
    'POST',
    deviceTokenPath,
    (request) => _deviceToken(request, notify()),
  ),
]);

/// The push registration (issue #24): the app's FCM device token plus the
/// events its Settings toggles have enabled,
/// `{"token": "…", "events": ["permissionAsked", …]}`. Anything else is a
/// 400; a bridge without a notify service (the setup step not done) is a
/// 503.
Future<void> _deviceToken(HttpRequest request, NotifyService? notify) async {
  final response = request.response;
  if (notify == null) {
    response.statusCode = HttpStatus.serviceUnavailable;
    response.write(jsonEncode({'error': 'notify_unconfigured'}));
    await response.close();
    return;
  }
  Object? token;
  Set<NotifyKind>? events;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      token = decoded['token'];
      events = NotifyKind.parseEvents(decoded['events']);
    }
  } catch (_) {
    // A malformed body (or a torn connection) is a 400.
  }
  if (token is! String || token.isEmpty || events == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  notify.registerDevice(token, events);
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode({}));
  await response.close();
}
