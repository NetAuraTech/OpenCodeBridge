/// The notify-event payload mapping for the Path A prototype (issue #950):
/// the SSE `data` payload the fake endpoint (and later the real bridge)
/// emits, mapped to what the local notification shows.
///
/// Pure Dart — unit-tested in test/notification_payload_test.dart.
library;

import 'dart:convert';

/// The event shape the notification is built from. The bridge batch will
/// emit this shape over the SSE boundary (title/body/deep link — the same
/// fields the FCM sender carries today).
class BridgeEvent {
  const BridgeEvent({
    required this.type,
    required this.title,
    required this.body,
    this.link,
  });

  // Total mapping: a field that is not a String falls back to its default
  // rather than throwing — one malformed event must never kill the
  // connection the foreground service holds.
  factory BridgeEvent.fromJson(Map<String, dynamic> json) => BridgeEvent(
    type: json['type'] is String ? json['type'] as String : 'event',
    title: json['title'] is String ? json['title'] as String : 'OpenCodeBridge',
    body: json['body'] is String ? json['body'] as String : '',
    link: json['link'] is String ? json['link'] as String : null,
  );

  /// The event kind the bridge classified it as (e.g. `session.completed`).
  final String type;

  /// The notification title.
  final String title;

  /// The notification body.
  final String body;

  /// The deep link the notification carries (`opencodebridge://...`); the
  /// tap routing is the app batch's job — the gate verifies the payload.
  final String? link;

  /// The wire shape forwarded from the task isolate to the main isolate.
  Map<String, Object?> toJson() => {
    'type': type,
    'title': title,
    'body': body,
    if (link != null) 'link': link,
  };
}

/// Maps a raw SSE `data` payload to the event the notification shows.
///
/// Returns null when the payload is not a JSON object — the caller logs it
/// and does NOT post a notification for an unreadable event. A JSON object
/// missing fields still notifies, with defaults (type `event`, title
/// `OpenCodeBridge`, empty body).
BridgeEvent? bridgeEventFromData(String data) {
  final Object? decoded;
  try {
    decoded = jsonDecode(data);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;
  return BridgeEvent.fromJson(decoded);
}
