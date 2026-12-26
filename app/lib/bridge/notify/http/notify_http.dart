/// The notify domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #459, ADR-0010): the routes, request handlers, and path definitions
/// of the push registration endpoint (issue #24) and the Settings-save reload
/// (issue #511) live together in the domain's own HTTP module — the routes
/// and what they serve live together.
/// The composition root (the bridge's start wiring) splices this table into
/// the dispatch order; the order is pinned by the route shape test and is
/// unchanged by the move.
library;

import 'dart:convert';
import 'dart:io';

import '../../../notify/notify_kind.dart';
import '../../../notify/quiet_hours.dart';
import '../../core/http/router.dart';
import '../notify_service.dart';

/// The push registration (issue #24): the app's FCM device token plus the
/// events its Settings toggles have enabled.
const String deviceTokenPath = '/api/notify/device-token';

/// The Settings-save reload (issue #511): the in-process reload handoff the
/// app's Settings save drives, exposed on the bridge surface.
const String notifyReloadPath = '/api/notify/reload';

/// The notify domain's route table (v1.0.0, ticket #459): the push
/// registration and the Settings-save reload (issue #511), in dispatch
/// order. Built over the domain's live [NotifyService] (the composition root
/// hands the bridge's live notify, read per request — `null` when this
/// machine has no Firebase service account, in which case the endpoint
/// reports `notify_unconfigured`) — so a wiring change (the Settings-save
/// reload) is visible to a running bridge without re-building the table.
/// [reload] is the composition root's reload closure (the same
/// close-old/rebuild the in-process call drives, over the start-time
/// credential and sender factory).
RouteTable notifyRouteTable(
  NotifyService? Function() notify,
  Future<void> Function() reload,
) => RouteTable([
  // The push registration (issue #24), before the session matchers (a bare
  // list path would otherwise read as a session id to them). The live notify
  // is read per request (the Settings-save reload).
  RouteEntry.fixed(
    'POST',
    deviceTokenPath,
    (request) => _deviceToken(request, notify()),
  ),
  // The Settings-save reload (issue #511): same domain, same dispatch slot —
  // a bare fixed path, before the session matchers.
  RouteEntry.fixed(
    'POST',
    notifyReloadPath,
    (request) => _reload(request, reload),
  ),
]);

/// The push registration (issue #24): the app's FCM device token plus the
/// events its Settings toggles have enabled,
/// `{"token": "…", "events": ["permissionAsked", …]}`. An optional
/// `quietHours` object (issue #783: explicit interval and timezone) rides
/// along; a malformed one is a 400 like any other malformed field. Anything
/// else is a 400; a bridge without a notify service (the setup step not
/// done) is a 503.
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
  QuietHours? quietHours;
  var quietHoursPresent = false;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      token = decoded['token'];
      events = NotifyKind.parseEvents(decoded['events']);
      if (decoded.containsKey('quietHours')) {
        quietHoursPresent = true;
        quietHours = QuietHours.fromJson(decoded['quietHours']);
      }
    }
  } catch (_) {
    // A malformed body (or a torn connection) is a 400.
  }
  if (token is! String ||
      token.isEmpty ||
      events == null ||
      (quietHoursPresent && quietHours == null)) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  notify.registerDevice(token, events, quietHours: quietHours);
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode({}));
  await response.close();
}

/// The Settings-save reload (issue #511): the in-process reload handoff the
/// app's Settings save drives, exposed on the bridge surface. The reload
/// re-runs the service-account reload (the same close-old/rebuild the
/// in-process call performs); its outcome is visible on the device-token
/// endpoint afterwards (a gone file reports `notify_unconfigured` again), so
/// the endpoint answers 200 with the bridge's empty-object body convention
/// — no body is read (the reload needs none).
Future<void> _reload(
  HttpRequest request,
  Future<void> Function() reload,
) async {
  await reload();
  final response = request.response;
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode({}));
  await response.close();
}
