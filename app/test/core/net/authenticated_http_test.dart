import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/net/authenticated_http.dart';

void main() {
  group('bridgeRequest', () {
    late HttpServer server;
    late Uri uri;
    late List<String> seenAuthHeaders;

    setUp(() async {
      seenAuthHeaders = [];
      server = await HttpServer.bind('127.0.0.1', 0);
      uri = Uri.parse('http://127.0.0.1:${server.port}/api/health');
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test(
      'sends no Authorization header (the Access seam is deleted)',
      () async {
        server.listen((req) async {
          seenAuthHeaders.add(req.headers.value('Authorization') ?? '<none>');
          req.response.statusCode = HttpStatus.ok;
          await req.response.close();
        });
        final client = HttpClient();
        try {
          final response = await bridgeRequest(client, 'GET', uri);
          expect(response.statusCode, HttpStatus.ok);
          await response.drain<void>();
        } finally {
          client.close(force: true);
        }
        expect(seenAuthHeaders, ['<none>']);
      },
    );

    test('a 401 is returned as-is — no refresh, no retry', () async {
      var requests = 0;
      server.listen((req) async {
        requests++;
        seenAuthHeaders.add(req.headers.value('Authorization') ?? '<none>');
        req.response.statusCode = HttpStatus.unauthorized;
        await req.response.close();
      });
      final client = HttpClient();
      try {
        final response = await bridgeRequest(client, 'GET', uri);
        expect(response.statusCode, HttpStatus.unauthorized);
        await response.drain<void>();
      } finally {
        client.close(force: true);
      }
      expect(requests, 1, reason: 'the retry branch is gone: one request only');
    });

    test('posts the body and content type on the request', () async {
      server.listen((req) async {
        final body = await _read(req);
        seenAuthHeaders.add(req.headers.value('Authorization') ?? '<none>');
        expect(req.headers.contentType?.mimeType, 'application/json');
        expect(body, '"{}"');
        req.response.statusCode = HttpStatus.ok;
        await req.response.close();
      });
      final client = HttpClient();
      try {
        final response = await bridgeRequest(
          client,
          'POST',
          uri,
          body: '"{}"',
          contentType: ContentType.json,
        );
        expect(response.statusCode, HttpStatus.ok);
        await response.drain<void>();
      } finally {
        client.close(force: true);
      }
    });
  });
}

Future<String> _read(HttpRequest request) async {
  final bytes = <int>[];
  await for (final chunk in request) {
    bytes.addAll(chunk);
  }
  return const Utf8Decoder().convert(bytes);
}
