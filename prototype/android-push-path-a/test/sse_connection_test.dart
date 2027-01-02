// The reconnect loop against a real local fake server (dart:io runs in the
// test VM): event dispatch, dead-connection detection, backoff escalation,
// non-200 rejection, and prompt stop. Issue #950 (Path A gate).
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:push_path_a/notification_payload.dart';
import 'package:push_path_a/sse_connection.dart';

class _TestSseServer {
  _TestSseServer(this.server);

  final HttpServer server;
  final List<HttpResponse> open = [];
  int connectionCount = 0;

  String get url => 'http://127.0.0.1:${server.port}/events';

  static Future<_TestSseServer> start(
    FutureOr<void> Function(_TestSseServer server, HttpRequest request) handle,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final testServer = _TestSseServer(server);
    server.listen((request) {
      testServer.connectionCount++;
      // Future.sync absorbs the FutureOr so a throwing handler becomes a
      // failed future instead of a synchronous throw out of listen().
      final Future<void> handled = Future.sync(
        () => handle(testServer, request),
      );
      handled.catchError((Object _) {});
    });
    return testServer;
  }

  Future<void> stop() async {
    for (final response in open.toList()) {
      try {
        await response.close();
      } on SocketException {
        // Already gone.
      }
    }
    open.clear();
    await server.close(force: true);
  }
}

const _fastOptions = SseConnectionOptions(
  deadTimeout: Duration(milliseconds: 300),
  backoffBase: Duration(milliseconds: 50),
  backoffMax: Duration(milliseconds: 200),
);

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason ?? 'condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  test('dispatches a received event to onEvent', () async {
    final server = await _TestSseServer.start((srv, request) async {
      final response = request.response;
      // Stream, don't buffer: dart:io buffers HttpResponse output by
      // default and the write-path flush() is a no-op, so frames would
      // only leave on close() — the same switch the repo's own SSE tests
      // use (app/test/sessions/events_client_test.dart).
      response.bufferOutput = false;
      response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
      response.write('event: bridge.event\n');
      response.write(
        'data: {"type":"session.completed","title":"T",'
        '"body":"B","link":"opencodebridge://s/1"}\n\n',
      );
      await response.flush();
      srv.open.add(response);
    });
    addTearDown(server.stop);

    final events = <BridgeEvent>[];
    final logs = <String>[];
    final connection = SseConnection(
      url: Uri.parse(server.url),
      onEvent: events.add,
      onLog: logs.add,
      options: _fastOptions,
    );
    final running = connection.run();
    await _waitUntil(() => events.isNotEmpty);
    connection.stop();
    await running;

    expect(events, hasLength(1));
    expect(events.single.type, 'session.completed');
    expect(events.single.title, 'T');
    expect(events.single.body, 'B');
    expect(events.single.link, 'opencodebridge://s/1');
    expect(logs.any((line) => line.contains('SSE connected')), isTrue);
    expect(logs.last, 'SSE connection loop stopped');
  });

  test(
    'a silent connection is dead after deadTimeout and reconnects',
    () async {
      final server = await _TestSseServer.start((srv, request) async {
        // Commit the headers with one comment ping (the first non-empty
        // write is what sends them under bufferOutput=false), then stay
        // silent — the dead-connection detection is what fires.
        final response = request.response;
        response.bufferOutput = false;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/event-stream',
        );
        response.write(': ping\n\n');
        await response.flush();
        srv.open.add(response);
      });
      addTearDown(server.stop);

      final logs = <String>[];
      final connection = SseConnection(
        url: Uri.parse(server.url),
        onEvent: (_) {},
        onLog: logs.add,
        options: _fastOptions,
      );
      final running = connection.run();
      await _waitUntil(
        () => logs.any((line) => line.contains('connection dead')),
        reason: 'the dead-connection detection never fired',
      );
      await _waitUntil(
        () => server.connectionCount >= 2,
        reason: 'the loop never reconnected after the dead connection',
      );
      connection.stop();
      await running;

      expect(logs.any((line) => line.contains('connection dead')), isTrue);
      expect(server.connectionCount, greaterThanOrEqualTo(2));
    },
  );

  test('traffic (pings) resets the dead timer', () async {
    final server = await _TestSseServer.start((srv, request) async {
      final response = request.response;
      response.bufferOutput = false;
      response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
      await response.flush();
      srv.open.add(response);
    });
    addTearDown(server.stop);

    // A ping every 100 ms against a 300 ms dead timeout: the connection
    // must stay up well past the timeout.
    final pingTimer = Timer.periodic(const Duration(milliseconds: 100), (
      timer,
    ) {
      for (final response in server.open.toList()) {
        try {
          response.write(': ping\n\n');
        } on SocketException {
          server.open.remove(response);
        }
      }
    });
    addTearDown(pingTimer.cancel);

    final logs = <String>[];
    final connection = SseConnection(
      url: Uri.parse(server.url),
      onEvent: (_) {},
      onLog: logs.add,
      options: _fastOptions,
    );
    final running = connection.run();
    await Future<void>.delayed(const Duration(milliseconds: 900));
    connection.stop();
    await running;

    expect(logs.any((line) => line.contains('connection dead')), isFalse);
    expect(
      server.connectionCount,
      1,
      reason: 'pings kept the single connection alive',
    );
  });

  test('immediate failures escalate the backoff (50→100→200→200)', () async {
    final server = await _TestSseServer.start((srv, request) async {
      // Established, then closed at once: the attempt runs ~0 ms, below
      // backoffBase, so the schedule escalates instead of resetting.
      await request.response.close();
    });
    addTearDown(server.stop);

    final logs = <String>[];
    final connection = SseConnection(
      url: Uri.parse(server.url),
      onEvent: (_) {},
      onLog: logs.add,
      options: _fastOptions,
    );
    final running = connection.run();
    await _waitUntil(
      () =>
          logs.where((line) => line.startsWith('reconnecting in')).length >= 4,
      reason: 'the backoff never reached four delays',
    );
    connection.stop();
    await running;

    final delays = logs
        .where((line) => line.startsWith('reconnecting in'))
        .map(
          (line) => int.parse(line.split(' ')[2]),
        ) // "reconnecting in 50 ms (...)"
        .toList();
    expect(delays.take(4), [50, 100, 200, 200]);
    // Never above the cap.
    expect(delays.every((delay) => delay <= 200), isTrue);
  });

  test('a non-200 endpoint rejects the attempt', () async {
    final server = await _TestSseServer.start((srv, request) async {
      request.response.statusCode = HttpStatus.internalServerError;
      await request.response.close();
    });
    addTearDown(server.stop);

    final logs = <String>[];
    final connection = SseConnection(
      url: Uri.parse(server.url),
      onEvent: (_) {},
      onLog: logs.add,
      options: _fastOptions,
    );
    final running = connection.run();
    await _waitUntil(
      () => logs.any((line) => line.contains('HTTP 500')),
      reason: 'the 500 was never logged',
    );
    connection.stop();
    await running;

    expect(logs.any((line) => line.contains('HTTP 500')), isTrue);
    expect(logs.any((line) => line.startsWith('reconnecting in')), isTrue);
  });

  test('an unreadable payload is logged and skipped, not dispatched', () async {
    final server = await _TestSseServer.start((srv, request) async {
      final response = request.response;
      response.bufferOutput = false;
      response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
      response.write('data: not-json\n\n');
      await response.flush();
      srv.open.add(response);
    });
    addTearDown(server.stop);

    final events = <BridgeEvent>[];
    final logs = <String>[];
    final connection = SseConnection(
      url: Uri.parse(server.url),
      onEvent: events.add,
      onLog: logs.add,
      options: _fastOptions,
    );
    final running = connection.run();
    await _waitUntil(
      () => logs.any((line) => line.contains('unreadable event payload')),
      reason: 'the unreadable payload was never logged',
    );
    connection.stop();
    await running;

    expect(events, isEmpty);
    expect(
      logs.any((line) => line.contains('unreadable event payload')),
      isTrue,
    );
  });

  test('stop() ends the loop promptly', () async {
    final server = await _TestSseServer.start((srv, request) async {
      // One comment ping commits the headers (so the client reaches
      // 'SSE connected'), then silence — stop() must cut the wait.
      final response = request.response;
      response.bufferOutput = false;
      response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
      response.write(': ping\n\n');
      await response.flush();
      srv.open.add(response);
    });
    addTearDown(server.stop);

    final logs = <String>[];
    final connection = SseConnection(
      url: Uri.parse(server.url),
      onEvent: (_) {},
      onLog: logs.add,
      options: const SseConnectionOptions(
        // Long enough that the test would hang if stop() did not cut in.
        deadTimeout: Duration(seconds: 30),
      ),
    );
    final running = connection.run();
    await _waitUntil(
      () => logs.any((line) => line.contains('SSE connected')),
      reason: 'the connection never established',
    );
    final stoppedAt = DateTime.now();
    connection.stop();
    await running;

    expect(
      DateTime.now().difference(stoppedAt),
      lessThan(const Duration(seconds: 2)),
    );
    expect(logs.last, 'SSE connection loop stopped');
  });
}
