/// The events domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #456, ADR-0010): the single unified event stream (endpoint 14,
/// `GET /api/events`, spec §8) — the one long-lived SSE stream every consumer
/// listens to — lives in the domain's own HTTP module. The route and its
/// handler live together; the composition root splices the table into the
/// dispatch order, and the order is pinned by the route shape test and is
/// unchanged by the move.
library;

import 'dart:convert';
import 'dart:io';

import '../../core/http/router.dart';
import '../event_hub.dart';

/// The unified event stream (spec section 8, endpoint 14): SSE.
const String eventsPath = '/api/events';

/// The events domain's route table (v1.0.0, ticket #456): the single SSE
/// route, in dispatch order. Built over the domain's live [EventHub] (the
/// fan-out the route attaches the connection to; `null` when this machine has
/// no shared opencode service, in which case the endpoint reports
/// `opencode_unavailable`).
RouteTable eventsRouteTable(EventHub? events) => RouteTable([
  RouteEntry.fixed(
    'GET',
    eventsPath,
    (request) => _handleEvents(request, events),
  ),
]);

/// Endpoint 14: the unified event stream (SSE). Attaches the request as a
/// downstream connection on the event hub; the hub fans out every opencode
/// event (verbatim) and every bridge-native event to it.
Future<void> _handleEvents(HttpRequest request, EventHub? events) async {
  final response = request.response;
  if (events == null) {
    _unavailable(response);
    return;
  }
  // The SSE response setup (UTF-8 content-type, headers, the `: connected`
  // flush) lives in the shared writer; the hub owns the connection's
  // lifecycle from here.
  events.add(HttpEventConnection(response));
}

/// No shared opencode service on this host: no upstream event stream.
void _unavailable(HttpResponse response) {
  response.statusCode = HttpStatus.serviceUnavailable;
  response.write(jsonEncode({'error': 'opencode_unavailable'}));
  response.close();
}
