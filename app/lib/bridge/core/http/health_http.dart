/// The bridge's health endpoint (v1.0.0 domain-based rearchitecture, ticket
/// #462, ADR-0010): the `GET /api/health` route, its handler, and its path
/// definition live together in the HTTP core (`bridge/core/http/`), alongside
/// the generic router and the server plumbing.
///
/// **Why the core, not a domain:** the health report is cross-domain — it
/// reports the reachability of the bridge itself, the opencode service, and
/// Docker at once — so it has no owning domain; it is server-level
/// infrastructure, not a domain's HTTP surface. The domain-agnostic liveness
/// *report* — the [HealthReport] payload and the [ComponentStatus] enum —
/// stays where it is, at the bridge root (`bridge/health.dart`): this module
/// owns only the HTTP surface (route + handler + path) and composes the
/// report the composition root hands it into the response.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../health.dart';
import 'router.dart';

/// The bridge's health report (the app's connection indicator): the
/// reachability of the bridge itself, the opencode service, and Docker.
const String healthPath = '/api/health';

/// The health endpoint's route table (v1.0.0, ticket #462): the single
/// `GET /api/health` route, in dispatch order. Built over the health report
/// the composition root computes ([health] — the [start] parameter, or the
/// scaffold default) and passes through unchanged, so a wiring change is
/// visible to a running bridge without re-building the table.
///
/// [health] is async (issue #759): the default report resolves the docker
/// component through a one-shot probe that may shell out once. The endpoint
/// stays cheap — the probe runs once and its verdict is cached, never a
/// shell-out per request — and a failing report computation never 500s the
/// health read: a throw answers the bridge's own degraded report instead.
RouteTable healthRouteTable(FutureOr<HealthReport> Function() health) =>
    RouteTable([
      RouteEntry.fixed(
        'GET',
        healthPath,
        (request) => _handleHealth(request, health),
      ),
    ]);

/// `GET /api/health`: the health report, serialized as JSON. A failing report
/// computation (a probe that threw despite the probe's own guard) degrades to
/// the bridge's own report — the endpoint answers the degraded component,
/// never a 500 (issue #759).
Future<void> _handleHealth(
  HttpRequest request,
  FutureOr<HealthReport> Function() health,
) async {
  HealthReport report;
  try {
    report = await health();
  } catch (_) {
    report = const HealthReport(
      bridge: ComponentStatus.unreachable,
      opencode: ComponentStatus.notConfigured,
      docker: ComponentStatus.notConfigured,
    );
  }
  final response = request.response;
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode(report.toJson()));
  await response.close();
}
