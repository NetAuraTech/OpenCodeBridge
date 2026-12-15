/// The tunnel domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #456, ADR-0010): the routes, request handlers, and path definitions
/// of the tunnel endpoints (issue #22, and the assisted setup of issue #34 /
/// the login of issue #37) live together in the domain's own HTTP module — the
/// route and what it serves live together. The composition root (the bridge's
/// start wiring) splices this table into the dispatch order; the order is
/// pinned by the route shape test and is unchanged by the move.
///
/// Since the Tailscale pivot (ADR-0014, ticket #654), the report the
/// endpoints answer is the Tailscale lifecycle shape: the four states
/// (not installed / installed-not-running / running-not-connected /
/// connected, plus the MagicDNS name and tailnet IP when connected) detected
/// through the injectable process seam. Since ticket #655 the report also
/// carries the `tailscale serve` state (inactive / active + the tailnet
/// HTTPS URL / denied + the operator-elevation guidance), configured and
/// reset through the serve controller on the same seam. The cloudflared-shaped
/// report (tunnel name, edge connections, missing steps) is gone from the
/// shape; the cloudflared *code* survives until the cleanup ticket #659.
library;

import 'dart:convert';
import 'dart:io';

import '../../../tunnel/model/tunnel_report.dart';
import '../../../tunnel/model/tunnel_setup.dart';
import '../../core/http/router.dart';
import '../tailscale_daemon.dart';
import '../tailscale_serve.dart';
import '../tailscale_status.dart';
import '../tunnel_cli_contract.dart';
import '../tunnel_setup.dart';
import '../tunnel_supervisor.dart';

/// The tunnel status (issue #22; the Tailscale lifecycle state, ADR-0014 /
/// #654): the bridge detects the tailscaled state and reports where remote
/// access stands along the full lifecycle.
const String tunnelPath = '/api/tunnel';

/// The tunnel recheck (issue #22): re-runs the precondition pass and
/// answers with the fresh tunnel report.
const String tunnelCheckPath = '/api/tunnel/check';

/// The tunnel (re)start (issue #22): the manual start, for after the
/// guided setup or a capped auto-respawn.
const String tunnelStartPath = '/api/tunnel/start';

/// The assisted tunnel setup (issue #34, ADR-0003): the bridge, the sole
/// file owner, writes the app-owned files from the wizard's input and
/// answers with the fresh tunnel report.
const String tunnelSetupPath = '/api/tunnel/setup';

/// The app-driven Cloudflare login (issue #37, ADR-0003): the bridge runs
/// the app-managed `cloudflared tunnel login`, which opens the browser on
/// Cloudflare's consent page and stores the session in the user's own
/// `~/.cloudflared/`.
const String tunnelLoginPath = '/api/tunnel/login';

/// The `tailscale serve` configuration (ADR-0014, ticket #655): the bridge
/// configures the serve edge for the bridge's loopback port
/// (`tailscale serve --https=443 --yes <port>`), answers with the fresh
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
/// the recheck, the manual (re)start, the assisted setup, the login, the
/// serve configure/reset, and the daemon start/stop, in dispatch order. Built
/// over the domain's live components — the [TailscaleStatusDetector] (the
/// tailnet state detection, ADR-0014 / #654), the [TailscaleServeController]
/// (the serve configuration, ADR-0014 / #655), the [TailscaleDaemonController]
/// (the daemon start/stop, ADR-0014 / #656; `null` when this bridge has no
/// tunnel support), and the cloudflared supervisor + assisted-setup service
/// the setup/login routes still drive — so a wiring change is visible to a
/// running bridge without re-building the table.
RouteTable tunnelRouteTable(
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
  TailscaleDaemonController? daemon,
  TunnelSupervisor? tunnel,
  TunnelSetup Function(TunnelSupervisor) tunnelSetup,
) => RouteTable([
  RouteEntry.fixed(
    'GET',
    tunnelPath,
    (request) => _tunnelStatus(request, tailscale, serve),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelCheckPath,
    (request) =>
        _tunnelAction(request, tunnel, (s) => s.check(), tailscale, serve),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelStartPath,
    (request) =>
        _tunnelAction(request, tunnel, (s) => s.restart(), tailscale, serve),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelSetupPath,
    (request) => _tunnelSetup(request, tunnel, tunnelSetup, tailscale, serve),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelLoginPath,
    (request) => _tunnelLogin(request, tunnel, tunnelSetup),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelServePath,
    (request) => _tunnelServe(request, serve, tailscale),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelServeResetPath,
    (request) => _tunnelServeReset(request, serve, tailscale),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelDaemonStartPath,
    (request) => _tunnelDaemon(request, daemon, true, tailscale, serve),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelDaemonStopPath,
    (request) => _tunnelDaemon(request, daemon, false, tailscale, serve),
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
) async {
  if (tailscale == null) {
    return const TunnelReport(status: TunnelStatus.notConfigured);
  }
  final state = await tailscale.detect();
  if (serve == null || state.status != TunnelStatus.connected) {
    return state.toReport();
  }
  final view = await serve.view(magicDnsName: state.magicDnsName);
  return state.toReport(
    serve: view.state,
    serveUrl: view.serveUrl,
    serveGuidance: view.guidance,
  );
}

/// The tunnel status (issue #22; the Tailscale lifecycle state, ADR-0014 /
/// #654): the detected tailnet state. A bridge without a Tailscale
/// detector (one that does not run a tunnel) answers `not_configured`.
Future<void> _tunnelStatus(
  HttpRequest request,
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode((await _currentReport(tailscale, serve)).toJson()));
  await response.close();
}

/// The tunnel recheck and manual start (issue #22): each runs its half of
/// the supervisor, then answers with the fresh Tailscale report. A bridge
/// without a tunnel supervisor answers 404.
Future<void> _tunnelAction(
  HttpRequest request,
  TunnelSupervisor? tunnel,
  Future<void> Function(TunnelSupervisor) action,
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  if (tunnel == null) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'tunnel_not_configured'}));
    await response.close();
    return;
  }
  await action(tunnel);
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode((await _currentReport(tailscale, serve)).toJson()));
  await response.close();
}

/// The assisted tunnel setup (issue #34, ADR-0003): the bridge, the sole
/// file owner, writes the app-owned files from the pasted credentials and
/// the chosen hostname, then re-runs the precondition pass and, when
/// every step is met, (re)starts the tunnel child — answering with the
/// fresh Tailscale report. An invalid payload answers 400 with the
/// explanation; unwriteable files answer 500; a bridge without a tunnel
/// supervisor answers 404.
Future<void> _tunnelSetup(
  HttpRequest request,
  TunnelSupervisor? tunnel,
  TunnelSetup Function(TunnelSupervisor) tunnelSetup,
  TailscaleStatusDetector? tailscale,
  TailscaleServeController? serve,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  if (tunnel == null) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'tunnel_not_configured'}));
    await response.close();
    return;
  }
  final body = await utf8.decodeStream(request);
  try {
    await tunnelSetup(tunnel).apply(body);
  } on TunnelSetupError catch (e) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body', 'details': e.message}));
    await response.close();
    return;
  } on TunnelSetupCreateError catch (e) {
    response.statusCode = HttpStatus.internalServerError;
    response.write(
      jsonEncode({'error': 'tunnel_create_failed', 'details': e.message}),
    );
    await response.close();
    return;
  } on TunnelSetupWriteError catch (e) {
    response.statusCode = HttpStatus.internalServerError;
    response.write(
      jsonEncode({'error': 'tunnel_files_not_writable', 'details': e.message}),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode((await _currentReport(tailscale, serve)).toJson()));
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
        'details': e.message,
      }),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode((await _currentReport(tailscale, serve)).toJson()));
  await response.close();
}

/// The app-driven Cloudflare login (issue #37, ADR-0003): the bridge runs
/// the app-managed `cloudflared tunnel login`, which opens the default
/// browser on Cloudflare's consent page and stores the session in the
/// user's own `~/.cloudflared/` — the app never sees a token. Answers
/// `{'status': 'ok'}`; a failed or timed-out login answers 500 with the
/// explanation; a bridge without a tunnel supervisor answers 404.
Future<void> _tunnelLogin(
  HttpRequest request,
  TunnelSupervisor? tunnel,
  TunnelSetup Function(TunnelSupervisor) tunnelSetup,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  if (tunnel == null) {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'tunnel_not_configured'}));
    await response.close();
    return;
  }
  try {
    final run = await tunnelSetup(tunnel).cli.login();
    if (!run.success) {
      throw CloudflaredCliError(
        'the Cloudflare login failed: ${run.firstOutputLine}',
      );
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'status': 'ok'}));
    await response.close();
  } on CloudflaredCliError catch (e) {
    response.statusCode = HttpStatus.internalServerError;
    response.write(
      jsonEncode({'error': 'tunnel_login_failed', 'details': e.message}),
    );
    await response.close();
  }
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
      jsonEncode({'error': 'serve_configure_failed', 'details': e.message}),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode((await _currentReport(tailscale, serve)).toJson()));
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
      jsonEncode({'error': 'serve_reset_failed', 'details': e.message}),
    );
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.write(jsonEncode((await _currentReport(tailscale, serve)).toJson()));
  await response.close();
}
