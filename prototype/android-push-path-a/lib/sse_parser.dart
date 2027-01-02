/// A minimal Server-Sent Events line parser — the WHATWG HTML subset a
/// bridge event stream needs: `field: value` lines, `:` comment keep-alive
/// pings, and blank-line dispatch.
///
/// Pure Dart (no dart:io, no Flutter), so the parsing rules are unit-tested
/// in isolation: test/sse_parser_test.dart. Issue #950 (Path A gate).
library;

/// A keep-alive comment line (`: ...`): proves the connection is alive
/// without dispatching an event. The dead-connection detection counts these
/// as traffic.
class SsePing implements SseSignal {
  const SsePing();
}

/// A dispatched event: the blank line after the `data` lines ended an event.
class SseEvent implements SseSignal {
  const SseEvent({
    required this.data,
    this.id,
    this.event = 'message',
    this.retryMs,
  });

  /// The event payload: the `data` lines joined with newlines.
  final String data;

  /// The last `id` seen (persists across events — the reconnect material).
  final String? id;

  /// The `event` type; `message` when the stream never set one.
  final String event;

  /// The `retry` field in milliseconds, when the stream set one. The
  /// prototype's reconnect loop uses its own 1s→60s backoff instead.
  final int? retryMs;
}

/// What [SseParser.feedLine] produced for one line.
abstract class SseSignal {}

/// Incremental line parser. Feed every line of the stream (newlines already
/// stripped); each line yields at most one [SseSignal].
class SseParser {
  String? _id;
  String _eventType = '';
  int? _retryMs;
  final StringBuffer _data = StringBuffer();
  bool _hasData = false;

  /// Feed one raw line (a trailing `\r` is tolerated).
  ///
  /// Returns the signal the line produced:
  /// - [SsePing] for a comment line (`: ...`),
  /// - [SseEvent] when a blank line dispatches pending data,
  /// - null when the line only sets a field, or is a blank line with
  ///   nothing pending.
  SseSignal? feedLine(String rawLine) {
    var line = rawLine;
    if (line.endsWith('\r')) {
      line = line.substring(0, line.length - 1);
    }
    if (line.isEmpty) {
      if (!_hasData) return null;
      final event = SseEvent(
        data: _trailingNewlineRemoved(_data.toString()),
        id: _id,
        event: _eventType.isEmpty ? 'message' : _eventType,
        retryMs: _retryMs,
      );
      // Per spec, dispatch clears the data and event-type buffers; the last
      // event id persists for the reconnecting consumer.
      _data.clear();
      _hasData = false;
      _eventType = '';
      return event;
    }
    if (line.startsWith(':')) return const SsePing();

    final colon = line.indexOf(':');
    final field = colon == -1 ? line : line.substring(0, colon);
    var value = colon == -1 ? '' : line.substring(colon + 1);
    // One leading space after the colon is part of the wire format, not the
    // value.
    if (value.startsWith(' ')) value = value.substring(1);

    switch (field) {
      case 'event':
        _eventType = value;
      case 'data':
        _data.write(value);
        _data.write('\n');
        _hasData = true;
      case 'id':
        if (!value.contains('\u0000')) _id = value;
      case 'retry':
        _retryMs = int.tryParse(value);
      default:
        break; // Unknown fields are ignored per spec.
    }
    return null;
  }

  static String _trailingNewlineRemoved(String data) {
    return data.endsWith('\n') ? data.substring(0, data.length - 1) : data;
  }
}
