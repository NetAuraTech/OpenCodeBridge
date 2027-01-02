/// A fake local SSE endpoint for the device pass (issue #950): the prototype
/// app serves it on loopback so the foreground service has something to
/// connect to without a real bridge.
///
/// It emits a keep-alive ping comment every [pingInterval] and a bridge-event
/// JSON every [eventInterval] (plus one immediately on connect, so the device
/// pass sees a notification quickly). The [dropConnections] method closes
/// every open event stream — the bridge going away — to exercise the
/// reconnect/backoff path on the device.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class FakeSseServer {
  FakeSseServer({
    this.pingInterval = const Duration(seconds: 5),
    this.eventInterval = const Duration(seconds: 10),
  });

  /// Keep-alive comment cadence (the dead-connection detection counts these).
  final Duration pingInterval;

  /// Bridge-event cadence (each one becomes a local notification).
  final Duration eventInterval;

  HttpServer? _server;
  Timer? _pingTimer;
  Timer? _eventTimer;
  int _eventCount = 0;
  final Set<HttpResponse> _openStreams = {};

  bool get isRunning => _server != null;

  /// How many event streams are currently open (the device pass reads this
  /// as "the service is holding the connection").
  int get openConnections => _openStreams.length;

  /// The events URL — an ephemeral loopback port, so it never collides.
  String get eventsUrl => 'http://127.0.0.1:${_server?.port ?? 0}/events';

  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(_handle);
    _pingTimer = Timer.periodic(pingInterval, (_) => _writePings());
    _eventTimer = Timer.periodic(eventInterval, (_) => _writeEvents());
  }

  Future<void> stop() async {
    _pingTimer?.cancel();
    _pingTimer = null;
    _eventTimer?.cancel();
    _eventTimer = null;
    dropConnections();
    await _server?.close(force: true);
    _server = null;
  }

  /// Close every open event stream — the bridge going away.
  void dropConnections() {
    for (final response in _openStreams.toList()) {
      _closeQuietly(response);
    }
    _openStreams.clear();
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    if (request.uri.path == '/events') {
      response.statusCode = HttpStatus.ok;
      // Stream, don't buffer: dart:io buffers HttpResponse output by
      // default and the write-path flush() is a no-op, so frames would
      // only leave on close() — the connection would look dead. The
      // bufferOutput switch sends each frame as it is written (the same
      // switch the repo's own SSE tests use: app/test/sessions/
      // events_client_test.dart).
      response.bufferOutput = false;
      response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      response.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
      _openStreams.add(response);
      unawaited(
        response.done.whenComplete(() => _openStreams.remove(response)),
      );
      // One event right away, so the device pass sees the first
      // notification without waiting a full interval.
      _writeEventTo(response);
      return;
    }
    response.statusCode = HttpStatus.notFound;
    await response.close();
  }

  void _writePings() {
    for (final response in _openStreams.toList()) {
      _writeQuietly(response, ': ping\n\n');
    }
  }

  void _writeEvents() {
    for (final response in _openStreams.toList()) {
      _writeEventTo(response);
    }
  }

  void _writeEventTo(HttpResponse response) {
    _eventCount++;
    final payload = {
      'type': 'session.completed',
      'title': 'Session finished',
      'body': 'Fake bridge event #$_eventCount',
      'link': 'opencodebridge://session/proto-$_eventCount',
    };
    _writeQuietly(
      response,
      'event: bridge.event\n'
      'data: ${jsonEncode(payload)}\n'
      '\n',
    );
  }

  void _writeQuietly(HttpResponse response, String text) {
    try {
      response.write(text);
    } on SocketException {
      // The client went away; the done-callback removes the stream.
      _openStreams.remove(response);
    }
  }

  void _closeQuietly(HttpResponse response) {
    try {
      response.close();
    } on SocketException {
      _openStreams.remove(response);
    }
  }
}
