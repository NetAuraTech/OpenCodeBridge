import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/notify/notify_client.dart';
import 'package:opencodebridge/notify/notify_kind.dart';
import 'package:opencodebridge/notify/quiet_hours.dart';

void main() {
  late HttpServer server;
  late Uri base;
  String? method;
  String? path;
  String? rawBody;
  Map<String, Object?>? body;
  String? authHeader;
  var status = 200;

  setUp(() async {
    method = null;
    path = null;
    rawBody = null;
    body = null;
    authHeader = null;
    status = 200;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://${server.address.host}:${server.port}/');
    server.listen((request) async {
      method = request.method;
      path = request.uri.path;
      rawBody = await utf8.decodeStream(request);
      // The reload endpoint reads no body: an empty raw body leaves `body`
      // null (a JSON decode of '' would throw in the capture itself).
      if (rawBody != null && rawBody!.isNotEmpty) {
        body = jsonDecode(rawBody!) as Map<String, Object?>;
      }
      authHeader = request.headers.value('authorization');
      request.response.statusCode = status;
      request.response.write(jsonEncode({}));
      await request.response.close();
    });
  });

  tearDown(() async => server.close(force: true));

  group('NotifyClient.registerDevice', () {
    test(
      'POSTs the token and the enabled events to the device-token path',
      () async {
        await NotifyClient(base).registerDevice('tok_1', {
          NotifyKind.turnEnded,
          NotifyKind.permissionAsked,
        });
        expect(body, {
          'token': 'tok_1',
          'events': ['turnEnded', 'permissionAsked'],
        });
        expect(authHeader, isNull);
      },
    );

    test(
      'POSTs the quiet-hours schedule alongside the events (#783)',
      () async {
        await NotifyClient(base).registerDevice(
          'tok_1',
          {NotifyKind.turnEnded},
          quietHours: const QuietHours(
            enabled: true,
            startMinutes: 1320,
            endMinutes: 420,
            timezone: 'Europe/Paris',
          ),
        );
        expect(body, {
          'token': 'tok_1',
          'events': ['turnEnded'],
          'quietHours': {
            'enabled': true,
            'start': '22:00',
            'end': '07:00',
            'timezone': 'Europe/Paris',
          },
        });
      },
    );

    test('a non-200 answer is a NotifyClientError with the status', () async {
      status = 400;
      Object? error;
      try {
        await NotifyClient(base).registerDevice('tok_1', {});
      } catch (e) {
        error = e;
      }
      expect(error, isA<NotifyClientError>());
      expect((error as NotifyClientError).statusCode, 400);
    });

    test('an unreachable bridge is a NotifyClientError(0)', () async {
      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close(force: true);

      Object? error;
      try {
        await NotifyClient(Uri.parse('http://${server.address.host}:$port/'))
            .registerDevice('tok_1', {});
      } catch (e) {
        error = e;
      }
      expect(error, isA<NotifyClientError>());
      expect((error as NotifyClientError).statusCode, 0);
    });
  });

  group('NotifyClient.reload', () {
    test('POSTs to the reload path with no body', () async {
      await NotifyClient(base).reload();
      expect(method, 'POST');
      expect(path, '/api/notify/reload');
      // The endpoint reads no body (issue #511): the client sends none.
      expect(rawBody, isEmpty);
    });

    test('a non-200 answer is a NotifyClientError with the status', () async {
      status = 500;
      Object? error;
      try {
        await NotifyClient(base).reload();
      } catch (e) {
        error = e;
      }
      expect(error, isA<NotifyClientError>());
      expect((error as NotifyClientError).statusCode, 500);
    });

    test('an unreachable bridge is a NotifyClientError(0)', () async {
      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close(force: true);

      Object? error;
      try {
        await NotifyClient(Uri.parse('http://${server.address.host}:$port/'))
            .reload();
      } catch (e) {
        error = e;
      }
      expect(error, isA<NotifyClientError>());
      expect((error as NotifyClientError).statusCode, 0);
    });
  });
}
