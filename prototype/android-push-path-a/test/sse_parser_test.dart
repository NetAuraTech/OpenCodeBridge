import 'package:flutter_test/flutter_test.dart';
import 'package:push_path_a/sse_parser.dart';

void main() {
  group('SseParser', () {
    test('a data line plus a blank line dispatches an event', () {
      final parser = SseParser();
      expect(parser.feedLine('data: hello'), isNull);
      final signal = parser.feedLine('');
      expect(signal, isA<SseEvent>());
      final event = signal as SseEvent;
      expect(event.data, 'hello');
      expect(event.event, 'message');
      expect(event.id, isNull);
      expect(event.retryMs, isNull);
    });

    test('multi-line data joins with newlines, trailing newline removed', () {
      final parser = SseParser();
      parser.feedLine('data: first');
      parser.feedLine('data: second');
      final event = parser.feedLine('') as SseEvent;
      expect(event.data, 'first\nsecond');
    });

    test('comment lines are keep-alive pings, never dispatched', () {
      final parser = SseParser();
      expect(parser.feedLine(': ping'), isA<SsePing>());
      expect(parser.feedLine(':'), isA<SsePing>());
      expect(parser.feedLine(''), isNull); // nothing pending
    });

    test('the event field sets the type; unset type dispatches message', () {
      final parser = SseParser();
      parser.feedLine('event: bridge.event');
      parser.feedLine('data: x');
      expect((parser.feedLine('') as SseEvent).event, 'bridge.event');
      // The type buffer clears on dispatch: the next event is `message`
      // unless a new event field arrives.
      parser.feedLine('data: y');
      expect((parser.feedLine('') as SseEvent).event, 'message');
    });

    test('an empty event value dispatches message', () {
      final parser = SseParser();
      parser.feedLine('event:');
      parser.feedLine('data: x');
      expect((parser.feedLine('') as SseEvent).event, 'message');
    });

    test('the id persists across dispatches (last-event-id)', () {
      final parser = SseParser();
      parser.feedLine('id: 42');
      parser.feedLine('data: a');
      expect((parser.feedLine('') as SseEvent).id, '42');
      parser.feedLine('data: b');
      expect((parser.feedLine('') as SseEvent).id, '42');
    });

    test('an id containing NUL is ignored', () {
      final parser = SseParser();
      parser.feedLine('id: bad\u0000id');
      parser.feedLine('data: a');
      expect((parser.feedLine('') as SseEvent).id, isNull);
    });

    test('retry parses to milliseconds', () {
      final parser = SseParser();
      parser.feedLine('retry: 3000');
      parser.feedLine('data: a');
      expect((parser.feedLine('') as SseEvent).retryMs, 3000);
      parser.feedLine('retry: not-a-number');
      parser.feedLine('data: b');
      expect((parser.feedLine('') as SseEvent).retryMs, isNull);
    });

    test('one leading space after the colon is wire format, not value', () {
      final parser = SseParser();
      parser.feedLine('data:  spaced');
      expect((parser.feedLine('') as SseEvent).data, ' spaced');
      parser.feedLine('data:nospace');
      expect((parser.feedLine('') as SseEvent).data, 'nospace');
    });

    test('a field without a colon carries an empty value', () {
      final parser = SseParser();
      parser.feedLine('data');
      expect((parser.feedLine('') as SseEvent).data, '');
    });

    test('unknown fields are ignored', () {
      final parser = SseParser();
      expect(parser.feedLine('unknown: value'), isNull);
      parser.feedLine('data: a');
      expect((parser.feedLine('') as SseEvent).data, 'a');
    });

    test('a trailing CR is tolerated (CRLF streams)', () {
      final parser = SseParser();
      parser.feedLine('data: cr\r');
      expect((parser.feedLine('\r') as SseEvent).data, 'cr');
    });

    test('a blank line with nothing pending dispatches nothing', () {
      final parser = SseParser();
      expect(parser.feedLine(''), isNull);
      expect(parser.feedLine('event: x'), isNull);
      expect(parser.feedLine(''), isNull); // event set, no data yet
    });

    test('a full frame sequence parses in order', () {
      final parser = SseParser();
      final signals = <SseSignal?>[
        for (final line in [
          ': ping',
          'event: bridge.event',
          'id: 7',
          'data: {"type":"session.completed"}',
          '',
          'data: next',
          '',
        ])
          parser.feedLine(line),
      ];
      expect(signals[0], isA<SsePing>());
      expect(signals[1], isNull);
      expect(signals[2], isNull);
      expect(signals[3], isNull);
      final first = signals[4] as SseEvent;
      expect(first.event, 'bridge.event');
      expect(first.id, '7');
      expect(first.data, '{"type":"session.completed"}');
      expect(signals[5], isNull); // the second event's data line
      final second = signals[6] as SseEvent;
      expect(second.event, 'message');
      expect(second.id, '7'); // id persists
      expect(second.data, 'next');
    });
  });
}
