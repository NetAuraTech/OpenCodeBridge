import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/notify/notify_kind.dart';
import 'package:opencodebridge/notify/quiet_hours.dart';

/// The app-side client of the bridge's push registration (issue #24):
/// the FCM device token plus the events the Settings toggles have enabled.
/// In server mode the bridge is loopback (ADR-0001).
class NotifyClient {
  NotifyClient(this._base);

  /// The bridge's base URI, e.g. `http://127.0.0.1:48201/`.
  final Uri _base;

  /// Registers (or re-registers) the device's FCM [token] with exactly the
  /// enabled [events]; the bridge's latest call wins.
  ///
  /// [quietHours] (issue #783) is sent when present so the bridge's
  /// fan-out can suppress this device's push during its interval.
  Future<void> registerDevice(
    String token,
    Set<NotifyKind> events, {
    QuietHours? quietHours,
  }) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/notify/device-token'),
        body: jsonEncode({
          'token': token,
          'events': [for (final kind in events) kind.wire],
          if (quietHours != null) 'quietHours': quietHours.toJson(),
        }),
        contentType: ContentType.json,
      );
      await response.drain<void>();
      if (response.statusCode != HttpStatus.ok) {
        throw NotifyClientError(
          response.statusCode,
          'the device token was not registered',
        );
      }
    } on NotifyClientError {
      rethrow;
    } catch (error) {
      throw NotifyClientError(0, '$error');
    }
  }

  /// Drives the Settings-save reload (issue #511): the bridge re-runs its
  /// service-account reload (the same close-old/rebuild the in-process call
  /// performs), so a saved credential goes live on the running bridge without
  /// a restart. The endpoint reads no body — the reload needs none — and its
  /// outcome is visible on the device-token endpoint afterwards, so this is
  /// fire-and-forget at the call site (the next toggle change re-registers).
  Future<void> reload() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/notify/reload'),
      );
      await response.drain<void>();
      if (response.statusCode != HttpStatus.ok) {
        throw NotifyClientError(
          response.statusCode,
          'the notify reload did not run',
        );
      }
    } on NotifyClientError {
      rethrow;
    } catch (error) {
      throw NotifyClientError(0, '$error');
    }
  }
}

/// One failed push registration (the bridge is unreachable — status 0 — or
/// answered an error: 400 on a malformed body, 503 when push is not
/// configured on this machine).
class NotifyClientError implements Exception {
  const NotifyClientError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'NotifyClientError($statusCode: $message)';
}
