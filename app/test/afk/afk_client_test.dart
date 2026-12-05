import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/afk/afk_client.dart';
import 'package:opencodebridge/afk/model/afk_settings.dart';

void main() {
  late HttpServer server;
  late Uri base;
  String? method;
  String? path;
  String? rawBody;
  Map<String, Object?>? body;
  String? authHeader;
  var status = 200;
  Object? responseBody = {'sessions': <String>[]};

  setUp(() async {
    method = null;
    path = null;
    rawBody = null;
    body = null;
    authHeader = null;
    status = 200;
    responseBody = {'sessions': <String>[]};
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://${server.address.host}:${server.port}/');
    server.listen((request) async {
      method = request.method;
      path = request.uri.path;
      rawBody = await utf8.decodeStream(request);
      if (rawBody != null && rawBody!.isNotEmpty) {
        body = jsonDecode(rawBody!) as Map<String, Object?>;
      }
      authHeader = request.headers.value('authorization');
      request.response.statusCode = status;
      request.response.write(jsonEncode(responseBody));
      await request.response.close();
    });
  });

  tearDown(() async => server.close(force: true));

  group('AfkClient.syncSettings', () {
    test('POSTs the settings to the settings-sync path', () async {
      await AfkClient(base).syncSettings(
        const AfkSettings(
          armedRepos: {'owner/repo'},
          parallelOrbs: 3,
          model: 'zhipu/glm-4.7',
        ),
      );
      expect(method, 'POST');
      expect(path, '/api/afk/settings');
      expect(body, {
        'armedRepos': ['owner/repo'],
        'parallelOrbs': 3,
        'model': 'zhipu/glm-4.7',
      });
    });

    test('preserves the armed-repos order on the wire', () async {
      // The persisted order is the contract (the order-preserving set the
      // domain holds): the wire list carries it in that order.
      await AfkClient(base).syncSettings(
        const AfkSettings(armedRepos: {'zeta/repo', 'alpha/repo', 'mid/repo'}),
      );
      expect(body!['armedRepos'], ['zeta/repo', 'alpha/repo', 'mid/repo']);
    });

    test('sends the Access Authorization header when provided', () async {
      await AfkClient(
        base,
        auth: ({bool forceRefresh = false}) async => 'Bearer test-token',
      ).syncSettings(const AfkSettings());
      expect(authHeader, 'Bearer test-token');
    });

    test('returns the ensured session ids from the answer', () async {
      // The endpoint answers the ids the handoff ensured — one per newly
      // armed repo, `null` where a checkout could not be resolved yet.
      responseBody = {
        'sessions': ['sess_a', null, 'sess_c'],
      };
      final ids = await AfkClient(base).syncSettings(
        const AfkSettings(armedRepos: {'a/repo', 'b/repo', 'c/repo'}),
      );
      expect(ids, ['sess_a', null, 'sess_c']);
    });

    test('an empty sessions list is an empty result', () async {
      final ids = await AfkClient(base).syncSettings(const AfkSettings());
      expect(ids, isEmpty);
    });

    test('a non-200 answer is an AfkClientError with the status', () async {
      status = 400;
      Object? error;
      try {
        await AfkClient(base).syncSettings(const AfkSettings());
      } catch (e) {
        error = e;
      }
      expect(error, isA<AfkClientError>());
      expect((error as AfkClientError).statusCode, 400);
    });

    test('an unreachable bridge is an AfkClientError(0)', () async {
      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close(force: true);

      Object? error;
      try {
        await AfkClient(Uri.parse('http://${server.address.host}:$port/'))
            .syncSettings(const AfkSettings());
      } catch (e) {
        error = e;
      }
      expect(error, isA<AfkClientError>());
      expect((error as AfkClientError).statusCode, 0);
    });
  });
}
