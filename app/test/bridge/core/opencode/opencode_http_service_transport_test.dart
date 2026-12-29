import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_http_service.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';

import '../../sessions/cancel_contract.dart';

/// The recorded request, as the fake transport saw it.
typedef Recorded = ({
  String method,
  Uri uri,
  String? body,
  String auth,
  Duration? timeout,
});

// The endpoint tests through the injected transport seam (issue #622): the
// client's endpoint behavior — the auth header, the cursor pagination, the
// interrupt-route probe, the wait-idle long-poll — exercised against a fake
// transport, with no socket and no real HTTP server. The local-server
// integration tests (`opencode_http_service_test.dart`) stay as the
// end-to-end regression leg; these are the seam's own tests.
void main() {
  const password = 'secret';
  final base = Uri.parse('http://opencode.test/');
  final expectedAuth =
      'Basic ${base64Encode(utf8.encode('opencode:$password'))}';

  group('OpencodeHttpService through the transport seam (issue #622)', () {
    test(
      'every request leaves through the seam with the service auth',
      () async {
        final requests = <Recorded>[];
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (request) async {
            requests.add(request);
            return (statusCode: 200, body: '{"data":[]}', timedOut: false);
          },
        );
        await service.listSessions();
        expect(requests, hasLength(1));
        final sent = requests.single;
        expect(sent.method, 'GET');
        expect(
          sent.uri,
          Uri.parse('http://opencode.test/api/session?order=desc'),
        );
        expect(sent.auth, expectedAuth);
        // A read carries no body.
        expect(sent.body, isNull);
        expect(sent.timeout, isNull);
      },
    );

    test('a write rides the seam as a JSON body with the same auth', () async {
      final requests = <Recorded>[];
      final service = OpencodeHttpService(
        baseUrl: base,
        password: password,
        transport: (request) async {
          requests.add(request);
          return (statusCode: 200, body: '{"data":{}}', timedOut: false);
        },
      );
      await service.prompt('ses_1', 'hello');
      expect(requests.single.method, 'POST');
      expect(
        requests.single.uri,
        Uri.parse('http://opencode.test/api/session/ses_1/prompt'),
      );
      expect(requests.single.auth, expectedAuth);
      expect(jsonDecode(requests.single.body!), {
        'text': 'hello',
        'delivery': 'steer',
      });
    });

    test(
      'a non-2xx reply is the typed OpencodeServiceError (auth 401)',
      () async {
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (_) async =>
              (statusCode: 401, body: 'unauthorized', timedOut: false),
        );
        await expectLater(
          service.activeSessionIds(),
          throwsA(
            isA<OpencodeServiceError>()
                .having((e) => e.statusCode, 'statusCode', 401)
                .having((e) => e.message, 'message', 'unauthorized'),
          ),
        );
      },
    );

    test('a transport failure is the status-0 taxonomy', () async {
      final service = OpencodeHttpService(
        baseUrl: base,
        password: password,
        transport: (_) async => throw const SocketFailure('service down'),
      );
      await expectLater(
        service.activeSessionIds(),
        throwsA(
          isA<OpencodeServiceError>()
              .having((e) => e.statusCode, 'statusCode', 0)
              .having((e) => e.message, 'message', contains('service down')),
        ),
      );
    });

    group('pagination', () {
      test(
        'listSessions walks the cursor pages and stops at the last one',
        () async {
          final uris = <Uri>[];
          final pages = [
            {
              'data': [
                {
                  'id': 'ses_2',
                  'title': 'b',
                  'projectID': 'p1',
                  'time': {'created': 200},
                  'location': {'directory': '/b'},
                },
                {
                  'id': 'ses_1',
                  'title': 'a',
                  'projectID': 'p1',
                  'time': {'created': 100},
                  'location': {'directory': '/a'},
                },
              ],
              'cursor': {'next': '2'},
            },
            {
              'data': [
                {
                  'id': 'ses_0',
                  'title': 'z',
                  'projectID': 'p1',
                  'time': {'created': 50},
                  'location': {'directory': '/z'},
                },
              ],
              'cursor': {'next': null},
            },
          ];
          var page = 0;
          final service = OpencodeHttpService(
            baseUrl: base,
            password: password,
            transport: (request) async {
              uris.add(request.uri);
              final body = jsonEncode(pages[page++]);
              return (statusCode: 200, body: body, timedOut: false);
            },
          );
          final sessions = await service.listSessions();
          expect(sessions.map((s) => s.id).toList(), [
            'ses_2',
            'ses_1',
            'ses_0',
          ]);
          // The cursor rides the query params; the last page (no `next`) ends
          // the walk — exactly two requests.
          expect(uris, [
            Uri.parse('http://opencode.test/api/session?order=desc'),
            Uri.parse('http://opencode.test/api/session?order=desc&cursor=2'),
          ]);
        },
      );

      test('getMessagesPage walks the pages, sorts chronologically, and '
          'carries the next cursor', () async {
        // The service serves newest-first; the client sorts the page back
        // chronological and surfaces the cursor to the older page.
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (request) async => (
            statusCode: 200,
            body: jsonEncode({
              'data': [
                {
                  'type': 'idle',
                  'id': 'm2',
                  'time': {'created': 4},
                  'outcome': 'succeeded',
                },
                {
                  'type': 'user',
                  'id': 'm1',
                  'time': {'created': 1},
                  'text': 'do the thing',
                },
              ],
              'cursor': {'next': '2'},
            }),
            timedOut: false,
          ),
        );
        final page = await service.getMessagesPage('ses_1', limit: 2);
        expect(page.messages.map((m) => m.id).toList(), ['m1', 'm2']);
        expect(page.nextCursor, '2');
      });
    });

    group('the interrupt-route probe (issue #160)', () {
      // The fake routes the POST interrupt and the GET session read; the
      // route's availability is scriptable so the probe's remember /
      // re-probe paths run without a socket.
      late List<Recorded> requests;
      late bool interruptRouteAvailable;
      late bool sessionExists;

      setUp(() {
        requests = [];
        interruptRouteAvailable = true;
        sessionExists = true;
      });

      OpencodeHttpService buildService() => OpencodeHttpService(
        baseUrl: base,
        password: password,
        transport: (request) async {
          requests.add(request);
          final path = request.uri.path;
          if (path == '/api/session/ses_1/interrupt' &&
              request.method == 'POST') {
            if (interruptRouteAvailable) {
              return (statusCode: 204, body: '', timedOut: false);
            }
            return (statusCode: 404, body: 'not found', timedOut: false);
          }
          if (path == '/api/session/ses_1' && request.method == 'GET') {
            if (sessionExists) {
              return (
                statusCode: 200,
                body: jsonEncode({
                  'data': {
                    'id': 'ses_1',
                    'title': 'one',
                    'projectID': 'p1',
                    'time': {'created': 100},
                    'location': {'directory': '/one'},
                  },
                }),
                timedOut: false,
              );
            }
            return (statusCode: 404, body: 'not found', timedOut: false);
          }
          return (statusCode: 404, body: 'not found', timedOut: false);
        },
      );

      test('an unsupported service (404 on /interrupt) refuses with '
          'CancelUnsupportedError, not a 404', () async {
        final service = buildService();
        interruptRouteAvailable = false;
        await expectLater(
          service.cancelTurn('ses_1'),
          throwsA(isA<CancelUnsupportedError>()),
        );
        // The 404 was disambiguated by reading the session (which exists),
        // so the missing route is the reportable fact.
        expect(requests.map((r) => '${r.method} ${r.uri.path}').toList(), [
          'POST /api/session/ses_1/interrupt',
          'GET /api/session/ses_1',
        ]);
      });

      test('a supported service (204) cancels and a repeated cancel adds no '
          'second probe request', () async {
        final service = buildService();
        await service.cancelTurn('ses_1'); // the first cancel proves the route
        await service.cancelTurn('ses_1'); // the remembered yes: no detail read
        expect(requests.map((r) => '${r.method} ${r.uri.path}').toList(), [
          'POST /api/session/ses_1/interrupt',
          'POST /api/session/ses_1/interrupt',
        ]);
        // Neither cancel fell into the disambiguation: no session reads.
        expect(
          requests.where(
            (r) => r.method == 'GET' && r.uri.path == '/api/session/ses_1',
          ),
          isEmpty,
        );
      });

      test('an unknown session on a route-proven 404 rethrows the service '
          '404 without disambiguation', () async {
        final service = buildService();
        await service.cancelTurn('ses_1'); // proves the route
        interruptRouteAvailable = false;
        sessionExists = false;
        await expectLater(
          service.cancelTurn('ses_missing'),
          throwsA(
            isA<OpencodeServiceError>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      });

      runCancelContract(
        'probe & remember (shared contract)',
        reset: () {
          requests = [];
          interruptRouteAvailable = true;
          sessionExists = true;
        },
        setInterruptRoute: (available) {
          interruptRouteAvailable = available;
        },
        service: buildService,
      );
    });

    group('the wait-idle long-poll', () {
      test(
        'a 204 answers idle, with the client-side timeout on the request',
        () async {
          final requests = <Recorded>[];
          final service = OpencodeHttpService(
            baseUrl: base,
            password: password,
            transport: (request) async {
              requests.add(request);
              return (statusCode: 204, body: '', timedOut: false);
            },
          );
          expect(
            await service.waitIdle(
              'ses_1',
              timeout: const Duration(seconds: 7),
            ),
            isTrue,
          );
          expect(requests.single.method, 'POST');
          expect(
            requests.single.uri,
            Uri.parse(
              'http://opencode.test/api/experimental/session/ses_1/wait',
            ),
          );
          // The hold is bounded client-side: the request carries the timeout.
          expect(requests.single.timeout, const Duration(seconds: 7));
        },
      );

      test('a 503 answers still-running', () async {
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (_) async => (statusCode: 503, body: '', timedOut: false),
        );
        expect(await service.waitIdle('ses_1'), isFalse);
      });

      test('a timed-out hold reads as still-running, not a failure', () async {
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (_) async => (statusCode: 0, body: '', timedOut: true),
        );
        expect(await service.waitIdle('ses_1'), isFalse);
      });

      test('an unexpected status is the typed service error', () async {
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (_) async =>
              (statusCode: 404, body: 'no such session', timedOut: false),
        );
        await expectLater(
          service.waitIdle('ses_1'),
          throwsA(
            isA<OpencodeServiceError>()
                .having((e) => e.statusCode, 'statusCode', 404)
                .having(
                  (e) => e.message,
                  'message',
                  'unexpected idle-wait status',
                ),
          ),
        );
      });

      test('a transport failure is the status-0 taxonomy', () async {
        final service = OpencodeHttpService(
          baseUrl: base,
          password: password,
          transport: (_) async => throw const SocketFailure('service down'),
        );
        await expectLater(
          service.waitIdle('ses_1'),
          throwsA(
            isA<OpencodeServiceError>().having(
              (e) => e.statusCode,
              'statusCode',
              0,
            ),
          ),
        );
      });
    });
  });

  group('the pooled HttpClient (issue #812)', () {
    test('one client per service: every request reuses the pooled client, '
        'closed only on dispose', () async {
      final client = _CountingHttpClient();
      final service = OpencodeHttpService(
        baseUrl: base,
        password: password,
        httpClient: client,
      );
      await service.listSessions();
      await service.listSessions();
      await service.projects();
      // Three requests, one client: the pool is opened once and reused —
      // the per-request client burned a file descriptor per request (the
      // EMFILE the issue reports).
      expect(client.openUrlCalls, 3);
      expect(client.closeCalls, 0);
      service.dispose();
      expect(client.closeCalls, 1);
      expect(client.closedWithForce, isTrue);
      // Idempotent: a second dispose is a no-op.
      service.dispose();
      expect(client.closeCalls, 1);
    });

    test('the injected transport seam builds no client at all', () async {
      final client = _CountingHttpClient();
      final service = OpencodeHttpService(
        baseUrl: base,
        password: password,
        transport: (_) async =>
            (statusCode: 200, body: '{"data":[]}', timedOut: false),
        httpClient: client,
      );
      await service.listSessions();
      expect(client.openUrlCalls, 0);
      service.dispose();
      expect(client.closeCalls, 1);
    });
  });
}

/// A fake transport failure, standing in for a socket-level error.
class SocketFailure implements Exception {
  const SocketFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A counting [HttpClient] fake (the repo's `noSuchMethod` fake pattern, as
/// the proxy-policy spy): records every `openUrl` and every `close`, and
/// answers a canned 200 with the empty list envelope. The unimplemented
/// surface of the interface throws on touch (the pooling tests never
/// reach it).
class _CountingHttpClient implements HttpClient {
  int openUrlCalls = 0;
  int closeCalls = 0;
  bool closedWithForce = false;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    openUrlCalls++;
    return _FakeRequest();
  }

  @override
  void close({bool force = false}) {
    closeCalls++;
    closedWithForce = force;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The pooled client's one request shape: the headers recorded, the write
/// a no-op (the pooling tests ride reads), the close answering the canned
/// 200.
class _FakeRequest implements HttpClientRequest {
  final _FakeHeaders _headers = _FakeHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  void write(Object? obj) {}

  @override
  Future<HttpClientResponse> close() async => _FakeResponse('{"data":[]}');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The header surface the pooled transport touches: `set` records, the
/// rest throws on touch.
class _FakeHeaders implements HttpHeaders {
  final Map<String, String> values = {};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = '$value';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The canned reply: a 200 whose body is the empty list envelope — a real
/// [Stream] surface (`listen` + `transform`) so the transport's
/// `transform(Utf8Decoder()).join()` decode runs unchanged.
class _FakeResponse implements HttpClientResponse {
  _FakeResponse(this._body);

  final String _body;

  @override
  int get statusCode => 200;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(_body)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Stream<R> transform<R>(StreamTransformer<List<int>, R> streamTransformer) =>
      streamTransformer.bind(this);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
