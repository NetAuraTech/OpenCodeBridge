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
/// through the injectable process seam. The cloudflared-shaped report
/// (tunnel name, edge connections, missing steps) is gone from the shape;
/// the cloudflared *code* survives until the cleanup ticket #659.
library;

import 'dart:convert';
import 'dart:io';

import '../../../tunnel/model/tunnel_report.dart';
import '../../../tunnel/model/tunnel_setup.dart';
import '../../core/http/router.dart';
import '../tailscale_status.dart';
import '../tunnel_cli.dart';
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

/// The tunnel domain's route table (v1.0.0, ticket #456): the status read,
/// the recheck, the manual (re)start, the assisted setup, and the login, in
/// dispatch order. Built over the domain's live components — the
/// [TailscaleStatusDetector] (the tailnet state detection, ADR-0014 / #654;
/// `null` when this bridge has no tunnel support) and the cloudflared
/// supervisor + assisted-setup service the setup/login routes still drive —
/// so a wiring change is visible to a running bridge without re-building the
/// table.
RouteTable tunnelRouteTable(
  TailscaleStatusDetector? tailscale,
  TunnelSupervisor? tunnel,
  TunnelSetup Function(TunnelSupervisor) tunnelSetup,
) => RouteTable([
  RouteEntry.fixed(
    'GET',
    tunnelPath,
    (request) => _tunnelStatus(request, tailscale),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelCheckPath,
    (request) => _tunnelAction(request, tunnel, (s) => s.check(), tailscale),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelStartPath,
    (request) => _tunnelAction(request, tunnel, (s) => s.restart(), tailscale),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelSetupPath,
    (request) => _tunnelSetup(request, tunnel, tunnelSetup, tailscale),
  ),
  RouteEntry.fixed(
    'POST',
    tunnelLoginPath,
    (request) => _tunnelLogin(request, tunnel, tunnelSetup),
  ),
]);

/// The tunnel status (issue #22; the Tailscale lifecycle state, ADR-0014 /
/// #654): the detected tailnet state. A bridge without a Tailscale
/// detector (one that does not run a tunnel) answers `not_configured`.
Future<void> _tunnelStatus(
  HttpRequest request,
  TailscaleStatusDetector? tailscale,
) async {
  final response = request.response;
  response.headers.contentType = ContentType.json;
  response.statusCode = HttpStatus.ok;
  final report = tailscale == null
      ? const TunnelReport(status: TunnelStatus.notConfigured)
      : (await tailscale.detect()).toReport();
  response.write(jsonEncode(report.toJson()));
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
  final report = tailscale == null
      ? const TunnelReport(status: TunnelStatus.notConfigured)
      : (await tailscale.detect()).toReport();
  response.write(jsonEncode(report.toJson()));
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
  final report = tailscale == null
      ? const TunnelReport(status: TunnelStatus.notConfigured)
      : (await tailscale.detect()).toReport();
  response.write(jsonEncode(report.toJson()));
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
