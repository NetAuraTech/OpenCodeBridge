import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

/// The image-preset endpoints (spec #846, issue #850): `POST
/// /api/orb/presets` creates a preset — the name is validated (globally
/// unique, path-safe lowercase slug, ≤64 chars, the `base` prefix reserved
/// for the base tag) and the toolchain/service picks against the app's
/// Catalogue — and the descriptor is stored atomically under the app-owned
/// config dir's preset tier; `GET /api/orb/presets` answers the stored
/// presets. Tested at the bridge HTTP seam (the One boundary), prior art:
/// the catalogue endpoint test (`orb_catalogue_endpoint_test.dart`) and the
/// orb endpoint test family (`orb_endpoint_test.dart`).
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

Future<(int, String)> _postRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(base.replace(path: path));
    request.headers.contentType = ContentType.json;
    if (body.isNotEmpty) {
      request.write(body);
    }
    final response = await request.close();
    final raw = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, raw);
  } finally {
    client.close(force: true);
  }
}

Future<(int, String)> _put(Uri base, String path) async {
  final client = HttpClient();
  try {
    final request = await client.putUrl(base.replace(path: path));
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('POST /api/orb/presets (issue #850)', () {
    late Directory dir;
    late OrbPresetStore store;
    late BridgeServer server;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      server = await BridgeServer.start(port: 0, presets: store);
    });

    tearDown(() async {
      await server.stop();
      await dir.delete(recursive: true);
    });

    test('201 with the stored row; the descriptor file holds it, the name '
        'the filename', () async {
      const body = {
        'name': 'dev',
        'toolchains': ['node', 'flutter'],
        'services': ['postgres'],
        'packages': ['build-essential'],
        'sources': ['deb https://packages.example.com/ubuntu noble main'],
      };

      final (status, answer) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode(body),
      );

      expect(status, 201);
      expect(jsonDecode(answer), body);
      // The descriptor lives under the preset tier, named after the preset
      // (the name is the immutable reference key and the filename).
      final file = File('${dir.path}/presets/dev');
      expect(file.existsSync(), isTrue);
      expect(jsonDecode(file.readAsStringSync()), body);
    });

    test(
      'the picks are optional — a bare name creates an empty preset',
      () async {
        final (status, answer) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'bare'}),
        );

        expect(status, 201);
        expect(jsonDecode(answer), {
          'name': 'bare',
          'toolchains': <String>[],
          'services': <String>[],
          'packages': <String>[],
          'sources': <String>[],
        });
      },
    );

    test('a pick outside the catalogue is 400 toolchain_unknown', () async {
      // Names that are not (and will not be) catalogue entries: the pick
      // validates against the Catalogue (#847), never a hand-maintained
      // list.
      for (final pick in const ['bogus', 'zzz-not-a-toolchain']) {
        final (status, body) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': [pick],
          }),
        );

        expect(status, 400, reason: 'the pick "$pick" is not catalogue-known');
        final decoded = jsonDecode(body) as Map<String, Object?>;
        expect(decoded['error'], 'toolchain_unknown');
        expect(decoded['pick'], pick);
        expect(decoded['details'], isNotEmpty);
      }
      // The refusal stored nothing.
      expect(File('${dir.path}/presets/dev').existsSync(), isFalse);
    });

    test('a service-field pick outside the catalogue is 400 '
        'toolchain_unknown', () async {
      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'services': ['bogus'],
        }),
      );

      expect(status, 400);
      final decoded = jsonDecode(body) as Map<String, Object?>;
      expect(decoded['error'], 'toolchain_unknown');
      expect(decoded['pick'], 'bogus');
    });

    test(
      'a catalogue entry in the wrong field is 400 invalid_preset',
      () async {
        // The catalogue distinguishes the two kinds (GLOSSARY Catalogue):
        // a service picked as a toolchain — or a toolchain picked as a
        // service — is an invalid descriptor, not an unknown pick.
        final (status, body) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': ['postgres'],
          }),
        );
        expect(status, 400);
        expect(jsonDecode(body)['error'], 'invalid_preset');

        final (status2, body2) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'services': ['node'],
          }),
        );
        expect(status2, 400);
        expect(jsonDecode(body2)['error'], 'invalid_preset');

        expect(File('${dir.path}/presets/dev').existsSync(), isFalse);
      },
    );

    test('slug validation: an invalid name is 400 invalid_preset', () async {
      for (final name in [
        '', // empty
        'Dev', // uppercase
        '-dev', // a leading hyphen
        'de_v', // an underscore
        'dev.example', // a dot (not path-safe as a bare segment)
        'dev/evil', // a path separator — the slug is the filename
        'base', // the reserved prefix
        'base-dev', // the reserved prefix
        'basefoo', // the reserved prefix
        'a' * 65, // longer than 64 characters
      ]) {
        final (status, body) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': name}),
        );

        expect(status, 400, reason: 'the name "$name" is not a valid slug');
        final decoded = jsonDecode(body) as Map<String, Object?>;
        expect(decoded['error'], 'invalid_preset');
        expect(decoded['details'], isNotEmpty);
      }
    });

    test(
      'valid slugs are accepted — including the 64-character bound',
      () async {
        for (final name in ['dev', 'node2', 'a-b', '0abc', 'a' * 64]) {
          final (status, _) = await _postRaw(
            server.baseUri,
            'api/orb/presets',
            jsonEncode({'name': name}),
          );

          expect(status, 201, reason: 'the name "$name" is a valid slug');
        }
      },
    );

    test('a taken name is 409 preset_name_taken — the name is globally '
        'unique', () async {
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'dev'}),
      );

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'dev'}),
      );

      expect(status, 409);
      expect(jsonDecode(body), {'error': 'preset_name_taken', 'name': 'dev'});
    });

    test('a missing name is 400 invalid_body', () async {
      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'toolchains': ['node'],
        }),
      );

      expect(status, 400);
      expect(jsonDecode(body), {'error': 'invalid_body'});
    });

    test('a non-JSON body is 400 invalid_body', () async {
      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        'not json{',
      );

      expect(status, 400);
      expect(jsonDecode(body), {'error': 'invalid_body'});
    });

    test('a malformed field is 400 invalid_body', () async {
      for (final body in [
        jsonEncode({
          'name': 'dev',
          'toolchains': 'node',
        }), // a string, not a list
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node', 42],
        }), // a non-string entry
        jsonEncode({'name': 'dev', 'packages': {}}), // an object
      ]) {
        final (status, answer) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          body,
        );

        expect(status, 400);
        expect(jsonDecode(answer), {'error': 'invalid_body'});
      }
      expect(File('${dir.path}/presets/dev').existsSync(), isFalse);
    });

    test('the write is atomic: the descriptor lands whole and no staging '
        'file remains', () async {
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node'],
        }),
      );

      // The atomic replace (stage + rename) leaves either no descriptor or
      // the complete one: the tier holds exactly the descriptor file, and
      // no staging file survives the write.
      final entities = Directory('${dir.path}/presets').listSync();
      expect(entities, hasLength(1));
      expect(hostPathBasename((entities.single as File).path), 'dev');
    });
  });

  group('GET /api/orb/presets (issue #850)', () {
    late Directory dir;
    late OrbPresetStore store;
    late BridgeServer server;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      server = await BridgeServer.start(port: 0, presets: store);
    });

    tearDown(() async {
      await server.stop();
      await dir.delete(recursive: true);
    });

    test('200 with the stored presets, by name', () async {
      // Created out of order: the list is deterministic, by name.
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'zeta',
          'toolchains': ['node'],
        }),
      );
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'alpha',
          'services': ['redis'],
        }),
      );

      final (status, body) = await _get(server.baseUri, 'api/orb/presets');

      expect(status, 200);
      expect(jsonDecode(body), {
        'presets': [
          {
            'name': 'alpha',
            'toolchains': <String>[],
            'services': ['redis'],
            'packages': <String>[],
            'sources': <String>[],
          },
          {
            'name': 'zeta',
            'toolchains': ['node'],
            'services': <String>[],
            'packages': <String>[],
            'sources': <String>[],
          },
        ],
      });
    });

    test('an empty tier answers an empty list', () async {
      final (status, body) = await _get(server.baseUri, 'api/orb/presets');

      expect(status, 200);
      expect(jsonDecode(body), {'presets': []});
    });

    test('a file that is not a descriptor is not a preset', () async {
      Directory('${dir.path}/presets').createSync(recursive: true);
      File('${dir.path}/presets/not-a-descriptor').writeAsStringSync('garbage');

      final (status, body) = await _get(server.baseUri, 'api/orb/presets');

      expect(status, 200);
      expect(jsonDecode(body), {'presets': []});
    });

    test('a descriptor whose name disagrees with its filename is not that '
        'preset', () async {
      // The name is the reference key and the filename: a file holding a
      // different name is not an addressable preset.
      Directory('${dir.path}/presets').createSync(recursive: true);
      File('${dir.path}/presets/renamed')
          .writeAsStringSync(jsonEncode({'name': 'dev', 'toolchains': []}));

      final (status, body) = await _get(server.baseUri, 'api/orb/presets');

      expect(status, 200);
      expect(jsonDecode(body), {'presets': []});
    });

    test('PUT is not the presets route (the method is part of it)', () async {
      final (status, _) = await _put(server.baseUri, 'api/orb/presets');

      expect(status, 404);
    });
  });

  group('the default preset store (issue #850)', () {
    test('the bridge default stores descriptors under the app-owned config '
        'dir', () async {
      // No injected store: the bridge builds the default over the host's
      // app-owned context root (~/.config/opencodebridge/orb/, issue
      // #848's two-tier layout) — driven here through a fake home.
      final home = await Directory.systemTemp.createTemp('oc-orb-home');
      final adapter = FakeHostPlatformAdapter(home: home.path);
      final server = await BridgeServer.start(port: 0, hostPlatform: adapter);
      try {
        final (status, _) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );

        expect(status, 201);
        final context = OrbBuildContext(host: adapter);
        expect(
          File(joinUnderHome(context.presetsDir.path, 'dev')).existsSync(),
          isTrue,
          reason: 'the descriptor lands in the app-owned preset tier',
        );
      } finally {
        await server.stop();
        await home.delete(recursive: true);
      }
    });
  });
}
