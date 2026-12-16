import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// The app-side data layer of the bridge's tunnel endpoints (issue #22). The
/// app talks only to the bridge (ADR-0001): in server mode that is
/// loopback, in client mode the same API behind the tunnel (issue #23:
/// every request carries `Authorization: Bearer` from [auth], refreshed
/// on `401` — see [bridgeRequest]).
///
/// The plain data layer behind the [tunnelProvider] (ADR-0011): it knows how
/// to talk to the bridge, nothing about how it is provided or how long it
/// lives. The tunnel section of the Settings tab reads it through the
/// provider.
class TunnelRepository {
  TunnelRepository(this._base, {this._auth});

  /// The bridge's base URI, e.g. `http://127.0.0.1:48201/`.
  final Uri _base;

  /// The Access login's header provider (issue #23); `null` in server mode.
  final AuthHeaderProvider? _auth;

  /// The base URI the repository points at. Exposed so a consumer (the
  /// Settings tab's tunnel section) can re-point when the base moves without
  /// re-initialising on every fresh instance the app root seeds at the same
  /// base.
  Uri get base => _base;

  /// The current tunnel status: the tailnet lifecycle state, and the
  /// `tailscale serve` state when configured.
  Future<TunnelReport> report() async {
    final body = await TunnelRepository._get(_base, 'api/tunnel', _auth);
    return TunnelReport.fromJson(jsonDecode(body));
  }

  /// The `tailscale` daemon start (ADR-0014, ticket #656): the bridge runs
  /// `tailscale up` — the first start may open the browser SSO login on the
  /// host. The bridge answers with the fresh report (the lifecycle state
  /// after the action). [TunnelRepositoryError] when the daemon control
  /// fails (a 500 carrying the explanation).
  Future<TunnelReport> daemonStart() async {
    final body = await TunnelRepository._post(
      _base,
      'api/tunnel/daemon/start',
      auth: _auth,
    );
    return TunnelReport.fromJson(jsonDecode(body));
  }

  /// The `tailscale` daemon stop (ADR-0014, ticket #656): stops **only the
  /// tailscale daemon** (`tailscale down`) — the tailnet goes down with the
  /// daemon, but the bridge and the app keep running (local mode is
  /// unaffected). The bridge answers with the fresh report. Stopping may
  /// require elevation (the bridge's on-demand consent seam).
  Future<TunnelReport> daemonStop() async {
    final body = await TunnelRepository._post(
      _base,
      'api/tunnel/daemon/stop',
      auth: _auth,
    );
    return TunnelReport.fromJson(jsonDecode(body));
  }

  /// Configures the `tailscale serve` edge for the bridge's loopback port
  /// (ADR-0014, ticket #655): the bridge runs
  /// `tailscale serve --bg --https=443 --yes <port>` through its serve
  /// controller (the on-demand elevation offer runs first on the Linux
  /// operator denial) and answers with the fresh report carrying the serve
  /// state. [TunnelRepositoryError] when the bridge's serve endpoint fails.
  Future<TunnelReport> configureServe() async {
    final body = await TunnelRepository._post(
      _base,
      'api/tunnel/serve',
      auth: _auth,
    );
    return TunnelReport.fromJson(jsonDecode(body));
  }

  /// Resets the `tailscale serve` config (ADR-0014, ticket #655): the
  /// config is tailnet state the user can clear; the report answers the
  /// serve state back to "no serve". [TunnelRepositoryError] on a failed
  /// reset.
  Future<TunnelReport> resetServe() async {
    final body = await TunnelRepository._post(
      _base,
      'api/tunnel/serve/reset',
      auth: _auth,
    );
    return TunnelReport.fromJson(jsonDecode(body));
  }

  static Future<String> _get(
    Uri base,
    String path,
    AuthHeaderProvider? auth,
  ) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(base),
        'GET',
        base.replace(path: path),
        auth: auth,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw TunnelRepositoryError(response.statusCode, body);
      }
      return body;
    } on TunnelRepositoryError {
      rethrow;
    } catch (error) {
      throw TunnelRepositoryError(0, '$error');
    }
  }

  static Future<String> _post(
    Uri base,
    String path, {
    String body = '{}',
    AuthHeaderProvider? auth,
  }) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(base),
        'POST',
        base.replace(path: path),
        body: body,
        contentType: ContentType.json,
        auth: auth,
      );
      final raw = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw TunnelRepositoryError(response.statusCode, raw);
      }
      return raw;
    } on TunnelRepositoryError {
      rethrow;
    } catch (error) {
      throw TunnelRepositoryError(0, '$error');
    }
  }
}

/// A failure of a bridge tunnel endpoint, carrying the bridge's status
/// (0 when the bridge could not be reached at all).
class TunnelRepositoryError implements Exception {
  const TunnelRepositoryError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'TunnelRepositoryError($statusCode: $message)';
}
