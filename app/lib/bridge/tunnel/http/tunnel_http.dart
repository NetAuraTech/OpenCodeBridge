/// The tunnel domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #456, ADR-0010): the routes, request handlers, and path definitions
/// of the tunnel endpoints (the Tailscale lifecycle report, the serve
/// configuration, and the daemon control) live together in the domain's own
/// HTTP module — the route and what it serves live together. The composition
/// root (the bridge's start wiring) splices this table into the dispatch
/// order; the order is pinned by the route shape test and is unchanged by the
/// move.
///
/// Since the Tailscale pivot (ADR-0014), the report the endpoints answer is
/// the Tailscale lifecycle shape: the four states (not installed /
/// installed-not-running / running-not-connected / connected, plus the
/// MagicDNS name and tailnet IP when connected) detected through the
/// injectable process seam, extended with the `tailscale serve` state
/// (inactive / active + the tailnet HTTPS URL / denied + the
/// operator-elevation guidance, ticket #655) and driven by the daemon
/// start/stop (ticket #656). The cloudflared-shaped surface — the supervisor,
/// the assisted setup, the login — is gone with the cleanup ticket #659.
library;

import 'dart:convert';
import 'dart:io';

import '../../../tunnel/model/tunnel_report.dart';
import '../../core/http/router.dart';
import '../tailscale_daemon.dart';
import '../tailscale_serve.dart';
import '../tailscale_status.dart';

/// The tunnel status (issue #22; the Tailscale lifecycle state, ADR-0014 /
/// #654): the bridge detects the tailscaled state and reports where remote
/// access stands along the full lifecycle.
const String tunnelPath = '/api/tunnel';

/// The `tailscale serve` configuration (ADR-0014, ticket #655): the bridge
/// configures the serve edge for the bridge's loopback port
/// (`tailscale serve --bg --https=443 --yes <port>`), answers with the fresh
/// report carrying the serve state, and on the Linux operator denial surfaces
/// the one-time-fix guidance (with the on-demand elevation offer first)
/// instead of a raw error.
const String tunnelServePath = '/api/tunnel/serve';

/// The `tailscale serve` reset (ADR-0014, ticket #655): clears the serve
/// config (`tailscale serve reset` — the config is tailnet state, the user
/// can clear it), answers with the fresh report — the serve state returns to
/// "no serve".
const String tunnelServeResetPath = '/api/tunnel/serve/reset';

/// The `tailscale` daemon start (ADR-0014, ticket #656): the app pilots the
/// daemon's lifecycle on user request (`tailscale up` — the first start may
/// open the browser SSO login), answering with the fresh report. The stop
/// semantics ADR-0014 records: the daemon, never the bridge — the bridge and
/// the app keep running, local mode unaffected.
const String tunnelDaemonStartPath = '/api/tunnel/daemon/start';

/// The `tailscale` daemon stop (ADR-0014, ticket #656): stops **only the
/// tailscale daemon** (`tailscale down`) — the tailnet goes down with the
/// daemon, the bridge and the app keep running — answering with the fresh
/// report. Stopping may require elevation (the on-demand consent seam).
const String tunnelDaemonStopPath = '/api/tunnel/daemon/stop';

/// The tunnel domain's route table (v1.0.0, ticket #456): the status read,
/// the serve configure/reset, and the daemon start/stop, in dispatch order.
/// Built over the domain's live components — the [TailscaleStatusDetector]
/// (the tailnet state detection, ADR-0014 / #654), the
/// [TailscaleServeController] (the serve configuration, ADR-0014 / #655), and
/// the [TailscaleDaemonController] (the daemon start/stop, ADR-0014 / #656;
/// `null` when this bridge has no tunnel support) — so a wiring change is
/// visible to a running bridge without re-building the table.
RouteTable tunnelRouteTable(
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
  TailscaleDaemonController? daemon, {
  String? bridgeVersion,
}) => RouteTable([
  RouteEntry.fixed(
    'GET',
    tunnelPath,
    (request) => _tunnelStatus(request, tailscale, serve, bridgeVersion),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelServePath,
    (request) => _tunnelServe(request, serve, tailscale, bridgeVersion),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelServeResetPath,
    (request) => _tunnelServeReset(request, serve, tailscale, bridgeVersion),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelDaemonStartPath,
    (request) =>
        _tunnelDaemon(request, daemon, true, tailscale, serve, bridgeVersion),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelDaemonStopPath,
    (request) =>
        _tunnelDaemon(request, daemon, false, tailscale, serve, bridgeVersion),
  ),
]);

/// The current tunnel report: the Tailscale lifecycle state (the detection,
/// ADR-0014 / #654) plus the serve state (the serve probe, ADR-0014 / #655).
/// The serve state is only meaningful when the node is connected (the tailnet
/// path is the only thing serve fronts); a bridge without a detector answers
/// `not_configured`, and a disconnected node answers the lifecycle state
/// with the serve state inactive.
Future<TunnelReport> _currentReport(
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
  String? bridgeVersion,
) async {
  if (tailscale == null) {
    return TunnelReport(
      status: TunnelStatus.notConfigured,
      bridgeVersion: bridgeVersion,
    );
  }
  final state = await tailscale.detect();
  if (serve == null || state.status != TunnelStatus.connected) {
    return state.toReport(bridgeVersion: bridgeVersion);
  }
  final view = await serve.view(magicDnsName: state.magicDnsName);
  return state.toReport(
    serve: view.state,
    serveUrl: view.serveUrl,
    serveGuidance: view.guidance,
    bridgeVersion: bridgeVersion,
    diagnosticCategory: view.diagnosticCategory,
    diagnosticGuidance: view.diagnosticGuidance,
  );
}

/// The tunnel status (issue #22; the Tailscale lifecycle state, ADR-0014 /
/// #654): the detected tailnet state. A bridge without a Tailscale
/// detector (one that does not run a tunnel) answers `not_configured`.
Future<void> _tunnelStatus(
  HttpRequest request,
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
  String? bridgeVersion,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  response.statusCode = HttpStatus.ok;
  response.write(
    jsonEncode(
      (await _currentReport(tailscale, serve, bridgeVersion)).toJson(),
    ),
  );
  await response.close();
}

/// The `tailscale` daemon start/stop (ADR-0014, ticket #656): drives the
/// daemon control (`tailscale up` / `tailscale down`) and answers with the
/// fresh report — the lifecycle state the detection reports after the action
/// (the daemon up moves the state to running/connected; the daemon down moves
/// it to installed-not-running). A daemon-control failure answers 500 with
/// the explanation; a bridge without a daemon controller answers 404.
Future<void> _tunnelDaemon(
  HttpRequest request,
  TailscaleDaemonController? daemon,
  bool start,
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
  String? bridgeVersion,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  if (daemon == null || tailscale == null) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'tunnel_not_configured'}));
    await response.close();
    return;
  }
  try {
    if (start) {
      await daemon.start();
    } else {
      await daemon.stop();
    }
  } on TailscaleDaemonError catch (e) {
    response.statusCode = HttpStatus.internalServerError;
    response.write(
      jsonEncode({
        'error': 'daemon_${start ? 'start' : 'stop'}_failed',
        'diagnostic_category': e.category?.toWire(),
        'diagnostic_guidance': e.message,
      }),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(
    jsonEncode(
      (await _currentReport(tailscale, serve, bridgeVersion)).toJson(),
    ),
  );
  await response.close();
}

/// The `tailscale serve` configuration (ADR-0014, ticket #655): the bridge
/// configures the serve edge for the bridge's loopback port, then answers
/// with the fresh report carrying the serve state — active + the tailnet
/// HTTPS URL on success, denied + the one-time-fix guidance on the Linux
/// operator denial (the on-demand elevation offer runs first, inside the
/// controller). A failure that is not the denial answers 500 with the
/// explanation; a bridge without a serve controller answers 404.
Future<void> _tunnelServe(
  HttpRequest request,
  TailscaleServeController? serve,
  TailscaleStatusDetector? tailscale,
  String? bridgeVersion,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  if (serve == null || tailscale == null) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'tunnel_not_configured'}));
    await response.close();
    return;
  }
  try {
    await serve.configure();
  } on TailscaleServeError catch (e) {
    response.statusCode = HttpStatus.internalServerError;
    response.write(
      jsonEncode({
        'error': 'serve_configure_failed',
        'diagnostic_category': e.category?.toWire(),
        'diagnostic_guidance': e.message,
      }),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(
    jsonEncode(
      (await _currentReport(tailscale, serve, bridgeVersion)).toJson(),
    ),
  );
  await response.close();
}

/// The `tailscale serve` reset (ADR-0014, ticket #655): clears the serve
/// config, then answers with the fresh report — the serve state returns to
/// "no serve". The denial handling is the configure's (the elevation offer
/// first, the guidance when it is not granted). A failure that is not the
/// denial answers 500; a bridge without a serve controller answers 404.
Future<void> _tunnelServeReset(
  HttpRequest request,
  TailscaleServeController? serve,
  TailscaleStatusDetector? tailscale,
  String? bridgeVersion,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  if (serve == null || tailscale == null) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'tunnel_not_configured'}));
    await response.close();
    return;
  }
  try {
    await serve.reset();
  } on TailscaleServeError catch (e) {
    response.statusCode = HttpStatus.internalServerError;
    response.write(
      jsonEncode({
        'error': 'serve_reset_failed',
        'diagnostic_category': e.category?.toWire(),
        'diagnostic_guidance': e.message,
      }),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(
    jsonEncode(
      (await _currentReport(tailscale, serve, bridgeVersion)).toJson(),
    ),
  );
  await response.close();
}
