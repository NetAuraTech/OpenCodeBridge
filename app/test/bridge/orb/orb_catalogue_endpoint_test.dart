import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/orb/orb_embedded.dart';

/// The catalogue endpoint (spec #846, issue #847): `GET /api/orb/catalogue`
/// answers the app's Catalogue — the eight v1 entries whose install recipes
/// already exist in the shipped image, each with its name, its kind
/// (toolchain or service) and its resolved pinned version. Tested at the
/// bridge HTTP seam (the One boundary), prior art: the orb endpoint test
/// family (`orb_endpoint_test.dart`, `orb_rebuild_endpoint_test.dart`).
Future<(int, String)> _get(Uri base, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(base.replace(path: path));
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

Future<(int, String)> _post(Uri base, String path) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(base.replace(path: path));
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('GET /api/orb/catalogue (issue #847)', () {
    late BridgeServer server;

    setUp(() async {
      server = await BridgeServer.start(port: 0);
    });

    tearDown(() async {
      await server.stop();
    });

    test('200 with the eight v1 entries — name, kind, resolved pinned '
        'version', () async {
      // The pins are the shipped image's ARG defaults, hardcoded here as
      // the independent expectations (the issue #354 convention: the
      // endpoint resolves them off the Dockerfile and a hand-maintained
      // list must agree on both sides). The eight entries whose install
      // recipes already exist in the shipped image — node+npm, php,
      // flutter, rust (+ Tauri deps), postgres, redis, typesense, mailhog —
      // toolchains first, then the services.
      const expected = [
        {'name': 'node', 'kind': 'toolchain', 'version': '22.14.0'},
        {'name': 'php', 'kind': 'toolchain', 'version': '8.5'},
        {'name': 'flutter', 'kind': 'toolchain', 'version': '3.50.1'},
        {'name': 'rust', 'kind': 'toolchain', 'version': '1.100.1'},
        {'name': 'postgres', 'kind': 'service', 'version': '16'},
        {'name': 'redis', 'kind': 'service', 'version': '7.4.0'},
        {'name': 'typesense', 'kind': 'service', 'version': '28.0'},
        {'name': 'mailhog', 'kind': 'service', 'version': '1.0.1'},
      ];

      final (status, body) = await _get(server.baseUri, 'api/orb/catalogue');

      expect(status, 200);
      expect(jsonDecode(body), {'entries': expected});
    });

    test(
      'every entry answers an explicit version — no rolling latest',
      () async {
        // The catalogue's pin rule (spec §5.1, GLOSSARY Catalogue): every
        // entry is pinned to an explicit version by the app; a rolling
        // `latest` never appears anywhere in the catalogue.
        final (status, body) = await _get(server.baseUri, 'api/orb/catalogue');
        expect(status, 200);
        final decoded = jsonDecode(body) as Map<String, Object?>;
        final entries = decoded['entries']! as List<Object?>;
        expect(entries, hasLength(8));
        for (final entry in entries) {
          final row = entry! as Map<String, Object?>;
          final version = row['version']! as String;
          expect(version, isNotEmpty);
          expect(version, isNot(contains('latest')));
        }
      },
    );

    test(
      'the resolved versions are the pins the shipped image carries',
      () async {
        // The drift check (issue #354's single source of truth): the
        // catalogue resolves its versions from the embedded Dockerfile's ARG
        // defaults, so the version the endpoint answers for an entry must be
        // exactly the pin the image definition carries for it — never frozen
        // beside it.
        final pins = <String, String>{
          for (final line in OrbEmbedded.toolchain)
            line.substring(0, line.indexOf('=')): line.substring(
              line.indexOf('=') + 1,
            ),
        };
        const entryArgs = {
          'node': 'NODE_VERSION',
          'php': 'PHP_VERSION',
          'flutter': 'FLUTTER_VERSION',
          'rust': 'RUST_VERSION',
          'postgres': 'POSTGRES_VERSION',
          'redis': 'REDIS_VERSION',
          'typesense': 'TYPESENSE_VERSION',
          'mailhog': 'MAILHOG_VERSION',
        };

        final (status, body) = await _get(server.baseUri, 'api/orb/catalogue');
        expect(status, 200);
        final decoded = jsonDecode(body) as Map<String, Object?>;
        final entries = decoded['entries']! as List<Object?>;
        expect(entries, hasLength(entryArgs.length));
        for (final entry in entries) {
          final row = entry! as Map<String, Object?>;
          final name = row['name']! as String;
          expect(
            pins[entryArgs[name]],
            row['version'],
            reason: 'the $name entry answers the image definition\'s pin',
          );
        }
      },
    );

    test(
      'POST is not the catalogue route (the method is part of it)',
      () async {
        final (status, _) = await _post(server.baseUri, 'api/orb/catalogue');

        expect(status, 404);
      },
    );
  });
}
