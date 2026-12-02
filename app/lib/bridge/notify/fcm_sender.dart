import 'dart:io';

import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:firebase_admin_sdk/messaging.dart';

import '../../notify/deep_link.dart';
import '../../notify/model/firebase_service_account.dart';
import 'fcm_http_v1_sender.dart';

/// Sends one push (issue #24). The [FcmSender.send.link] is the tap target
/// the app opens (a [DeepLink] URI); it rides in the message's `data`
/// payload.
abstract class FcmSender {
  /// Sends one push to [token], titled [title] with body [body].
  /// [highPriority] marks a "look now" push (spec #376, T5: the AFK run's
  /// two moments) — the sender raises the platform's delivery priority so
  /// the notification is not deferred. Implementations throw on a delivery
  /// failure.
  Future<void> send({
    required String token,
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  });

  /// Releases the sender's resources (the bridge's `close`); a no-op by
  /// default, overridden by the senders that own a client.
  Future<void> close() async {}
}

/// The default sender: the Firebase Admin SDK for Dart (issue #24). The
/// SDK owns the OAuth2 (one-hour access tokens, auto-refresh); the bridge
/// just builds one `TokenMessage` per registered device.
class FirebaseAdminFcmSender extends FcmSender {
  FirebaseAdminFcmSender._(this._app);

  /// Initializes the SDK on [account]'s service account. The app is named
  /// (not the default one) so it never collides with another Firebase app
  /// in the process. A repeat under the same name (the bridge's notify
  /// reload, issue #24) replaces the existing app, as the registry refuses
  /// a second app under one name.
  static Future<FirebaseAdminFcmSender> forServiceAccount(
    FirebaseServiceAccount account,
  ) async {
    final app = await _initialize(account);
    return FirebaseAdminFcmSender._(app);
  }

  static const String _appName = 'opencodebridge-bridge';

  /// Initializes (or re-initializes) the named SDK app for [account].
  static Future<FirebaseApp> _initialize(FirebaseServiceAccount account) async {
    final options = AppOptions(
      credential: Credential.fromServiceAccountParams(
        privateKey: account.privateKey,
        email: account.email,
        projectId: account.projectId,
      ),
      projectId: account.projectId,
    );
    try {
      return FirebaseApp.initializeApp(options: options, name: _appName);
    } on FirebaseAppException {
      // An app named [_appName] already exists (a previous load, or a
      // changed account on a reload). The registry will not re-initialize
      // under an existing name, so delete the stale app and start fresh.
      await FirebaseApp.deleteApp(FirebaseApp.getApp(_appName));
      return FirebaseApp.initializeApp(options: options, name: _appName);
    }
  }

  final FirebaseApp _app;

  @override
  Future<void> send({
    required String token,
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  }) async {
    final messaging = _app.messaging();
    await messaging.send(
      TokenMessage(
        token: token,
        notification: Notification(title: title, body: body),
        // The tap target: the app opens this deep link on notification tap.
        data: {'link': link},
        // A "look now" push (spec #376, T5) is delivered at high priority —
        // the platform's high-priority delivery, not deferred. Absent for a
        // normal push (the platform's default priority).
        android: highPriority
            ? AndroidConfig(priority: AndroidConfigPriority.high)
            : null,
      ),
    );
  }
}

/// The default FCM transport (issue #24; v1.0.0, ticket #463): the Admin SDK,
/// with the raw FCM HTTP v1 API as the fallback
/// (`OPENCODEBRIDGE_FCM_TRANSPORT=http`).
///
/// This is the notify domain's own production helper — the FCM sender
/// selection reads only the notify domain's two sender implementations and
/// one environment variable, no root-only fact — so it lives here rather than
/// on the composition root. The root's default push construction
/// (`BridgeServer._defaultNotify`) calls it, staying the one place that wires
/// the concrete sender into the [NotifyService].
Future<FcmSender> defaultFcmSender(FirebaseServiceAccount account) async {
  final transport = Platform.environment['OPENCODEBRIDGE_FCM_TRANSPORT'];
  if (transport == 'http') {
    return FcmHttpV1Sender.forServiceAccount(account);
  }
  return FirebaseAdminFcmSender.forServiceAccount(account);
}
