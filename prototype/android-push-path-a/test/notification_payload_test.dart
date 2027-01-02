import 'package:flutter_test/flutter_test.dart';
import 'package:push_path_a/notification_payload.dart';

void main() {
  group('bridgeEventFromData', () {
    test('a full payload maps type, title, body, and link', () {
      final event = bridgeEventFromData(
        '{"type":"session.completed","title":"Session finished",'
        '"body":"turn ended","link":"opencodebridge://session/s1"}',
      );
      expect(event, isNotNull);
      expect(event!.type, 'session.completed');
      expect(event.title, 'Session finished');
      expect(event.body, 'turn ended');
      expect(event.link, 'opencodebridge://session/s1');
    });

    test('missing fields fall back to defaults, the event still notifies', () {
      final event = bridgeEventFromData('{"body":"only body"}');
      expect(event, isNotNull);
      expect(event!.type, 'event');
      expect(event.title, 'OpenCodeBridge');
      expect(event.body, 'only body');
      expect(event.link, isNull);
    });

    test('an empty object notifies with all defaults', () {
      final event = bridgeEventFromData('{}');
      expect(event, isNotNull);
      expect(event!.type, 'event');
      expect(event.title, 'OpenCodeBridge');
      expect(event.body, '');
    });

    test('malformed JSON is rejected — no notification', () {
      expect(bridgeEventFromData('not json'), isNull);
      expect(bridgeEventFromData('{"unclosed":'), isNull);
    });

    test('a JSON non-object is rejected — no notification', () {
      expect(bridgeEventFromData('[1,2,3]'), isNull);
      expect(bridgeEventFromData('"text"'), isNull);
      expect(bridgeEventFromData('42'), isNull);
      expect(bridgeEventFromData('null'), isNull);
    });

    test('a wrong-typed field falls back to its default, never throws', () {
      // The mapping is total: one malformed event must not kill the
      // connection the foreground service holds.
      final event = bridgeEventFromData('{"title":42,"body":null}');
      expect(event, isNotNull);
      expect(event!.title, 'OpenCodeBridge');
      expect(event.body, '');
      expect(event.link, isNull);
    });
  });

  group('BridgeEvent.toJson', () {
    test('round-trips through the wire shape', () {
      const event = BridgeEvent(
        type: 'permissionAsked',
        title: 'Permission asked',
        body: 'a tool wants permission',
        link: 'opencodebridge://session/s2',
      );
      final decoded = bridgeEventFromData(
        '{"type":"permissionAsked","title":"Permission asked",'
        '"body":"a tool wants permission",'
        '"link":"opencodebridge://session/s2"}',
      );
      expect(decoded!.toJson(), event.toJson());
    });

    test('the link key is omitted when null', () {
      const event = BridgeEvent(type: 't', title: 'T', body: 'B');
      expect(event.toJson().containsKey('link'), isFalse);
    });
  });
}
