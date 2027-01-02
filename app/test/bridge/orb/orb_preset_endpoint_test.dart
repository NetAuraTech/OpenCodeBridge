import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

import '../../support/inert_orb_builder.dart';

/// The image-preset endpoints (spec #846, issues #850/#864): `POST
/// /api/orb/presets` creates a preset — the name is validated (globally
/// unique, path-safe lowercase slug, ≤64 chars, the `base` prefix reserved)
/// and the toolchain/service picks against the app's Catalogue — and the
/// descriptor is stored atomically under the app-owned config dir's preset
/// tier; `GET /api/orb/presets` answers the stored presets, each carrying
/// its `usedBy` (the projects whose image default names it, issue #864);
/// `PUT /api/orb/presets` replaces a stored descriptor in full — the name
/// is the immutable reference key, an edit never renames (issue #864);
/// `DELETE /api/orb/presets` removes one — it succeeds while referenced,
/// the answer warning the referencing projects (issue #864). Tested at the
/// bridge HTTP seam (the One boundary), prior art: the catalogue endpoint
/// test (`orb_catalogue_endpoint_test.dart`) and the orb endpoint test
/// family (`orb_endpoint_test.dart`).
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

Future<(int, String)> _putRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.putUrl(base.replace(path: path));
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

Future<(int, String)> _deleteRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.deleteUrl(base.replace(path: path));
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

Future<(int, String)> _patch(Uri base, String path) async {
  final client = HttpClient();
  try {
    final request = await client.patchUrl(base.replace(path: path));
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
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      // Issue #935: the create kicks the preset's eager background build —
      // the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(port: 0, presets: store, orb: builder);
    });

    tearDown(() async {
      await server.stop();
      // Issue #935: the kicks are fire-and-forget — their materialize can
      // land after the HTTP answer; settle the builder's eager window
      // before the throwaway dir's delete (a late write would race it).
      await settleEagerKicks(builder);
      await dir.delete(recursive: true);
    });

    test('201 with the stored row; the descriptor file holds it, the name '
        'the filename', () async {
      const body = {
        'name': 'dev',
        // Satisfiable picks only (the store validates them at create —
        // #910): node + python toolchains (#851/#857), the mysql service
        // (#859). The recipe-less entries are refused, not stored.
        'toolchains': ['node', 'python'],
        'services': ['mysql'],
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
        // Issue #915: the regex is the contract, never the message — no
        // refusal in the family carries the raw slug pattern.
        expect(decoded['details'], isNot(contains('[a-z0-9]')));
      }
    });

    test('the slug refusal states the rule in words — the raw regex is never '
        'the message (issue #915)', () async {
      // The reason is the human rule, not the pattern: a name outside the
      // slug alphabet is told what the name must be (issue #915).
      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'Dev'}),
      );

      expect(status, 400);
      final decoded = jsonDecode(body) as Map<String, Object?>;
      expect(
        decoded['details'],
        contains('must start with a lowercase letter or a digit'),
      );
      expect(decoded['details'], contains('no capitals, no spaces'));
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
    late OrbImageDefaultStore imageDefaults;
    late BridgeServer server;
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      // Issue #864: the list answers each preset's usedBy — the reference
      // side is hermetic here (the app-owned state file in the temp dir,
      // never the host's).
      imageDefaults = OrbImageDefaultStore(
        file: File('${dir.path}/image-defaults.json'),
      );
      // Issue #935: the create/edit kicks the preset's eager background
      // build — the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(
        port: 0,
        presets: store,
        imageDefaults: imageDefaults,
        orb: builder,
      );
    });

    tearDown(() async {
      await server.stop();
      // Issue #935: the kicks are fire-and-forget — their materialize can
      // land after the HTTP answer; settle the builder's eager window
      // before the throwaway dir's delete (a late write would race it).
      await settleEagerKicks(builder);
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
          'services': ['mysql'],
        }),
      );

      final (status, body) = await _get(server.baseUri, 'api/orb/presets');

      expect(status, 200);
      expect(jsonDecode(body), {
        'presets': [
          {
            'name': 'alpha',
            'toolchains': <String>[],
            'services': ['mysql'],
            'packages': <String>[],
            'sources': <String>[],
            'usedBy': <String>[],
          },
          {
            'name': 'zeta',
            'toolchains': ['node'],
            'services': <String>[],
            'packages': <String>[],
            'sources': <String>[],
            'usedBy': <String>[],
          },
        ],
      });
    });

    test(
      'a referenced preset answers its usedBy projects (issue #864)',
      () async {
        // The reference side: the projects whose image default names each
        // preset — composed onto the row by the endpoint (the descriptor
        // files stay pure: usedBy is derived state, never stored).
        await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );
        await imageDefaults.set('prj_2', 'dev');
        await imageDefaults.set('prj_1', 'dev');
        await imageDefaults.set('prj_3', 'other');

        final (status, body) = await _get(server.baseUri, 'api/orb/presets');

        expect(status, 200);
        final presets =
            (jsonDecode(body) as Map<String, Object?>)['presets']! as List;
        expect(presets, hasLength(1));
        final dev = presets.single as Map<String, Object?>;
        expect(dev['name'], 'dev');
        // Sorted project ids — the deterministic answer.
        expect(dev['usedBy'], ['prj_1', 'prj_2']);
      },
    );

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

    test('PATCH is not the presets route (the method is part of it)', () async {
      // Issue #864: PUT (edit) and DELETE (delete) joined the path —
      // PATCH is still not claimed: the method remains part of the route.
      final (status, _) = await _patch(server.baseUri, 'api/orb/presets');

      expect(status, 404);
    });
  });

  group('PUT /api/orb/presets (issue #864)', () {
    late Directory dir;
    late OrbPresetStore store;
    late OrbImageDefaultStore imageDefaults;
    late BridgeServer server;
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      imageDefaults = OrbImageDefaultStore(
        file: File('${dir.path}/image-defaults.json'),
      );
      // Issue #935: the create/edit kicks the preset's eager background
      // build — the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(
        port: 0,
        presets: store,
        imageDefaults: imageDefaults,
        orb: builder,
      );
    });

    tearDown(() async {
      await server.stop();
      // Issue #935: the kicks are fire-and-forget — their materialize can
      // land after the HTTP answer; settle the builder's eager window
      // before the throwaway dir's delete (a late write would race it).
      await settleEagerKicks(builder);
      await dir.delete(recursive: true);
    });

    Future<void> seedDev() async {
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node'],
          'packages': ['build-essential'],
        }),
      );
    }

    test('200 with the replaced row — full replacement, no merge', () async {
      await seedDev();

      final (status, answer) = await _putRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'services': ['mysql'],
        }),
      );

      expect(status, 200);
      expect(jsonDecode(answer), {
        'name': 'dev',
        'toolchains': <String>[],
        'services': ['mysql'],
        'packages': <String>[],
        'sources': <String>[],
      });
      // The descriptor file holds exactly the replaced row: the absent
      // toolchains/packages became empty lists (no merge — the descriptor
      // is what the edit says it is), under the same name.
      final file = File('${dir.path}/presets/dev');
      expect(file.existsSync(), isTrue);
      expect(jsonDecode(file.readAsStringSync()), jsonDecode(answer));
    });

    test(
      'an edit never renames: the name is the immutable reference key',
      () async {
        await seedDev();

        // A "rename" is an edit under another name — the name the tier does
        // not carry resolves nowhere: the family's named 404, and the
        // original descriptor is untouched (the tier holds it, under its
        // key, before and after).
        final (status, body) = await _putRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev2',
            'toolchains': ['node'],
          }),
        );

        expect(status, 404);
        expect(jsonDecode(body), {'error': 'preset_not_found', 'name': 'dev2'});
        expect(File('${dir.path}/presets/dev').existsSync(), isTrue);
        expect(File('${dir.path}/presets/dev2').existsSync(), isFalse);
      },
    );

    test(
      'an unknown name is 404 preset_not_found — edit never creates',
      () async {
        final (status, body) = await _putRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'gone',
            'toolchains': ['node'],
          }),
        );

        expect(status, 404);
        expect(jsonDecode(body), {'error': 'preset_not_found', 'name': 'gone'});
        // The tier stayed as it was: nothing was written.
        expect(Directory('${dir.path}/presets').existsSync(), isFalse);
      },
    );

    test('an invalid pick on edit is refused, the descriptor stays', () async {
      await seedDev();

      final (status, body) = await _putRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['bogus'],
        }),
      );

      expect(status, 400);
      expect(
        (jsonDecode(body) as Map<String, Object?>)['error'],
        'toolchain_unknown',
      );
      // The stored descriptor is untouched by the refused edit — it still
      // holds exactly what the create stored.
      expect(jsonDecode(File('${dir.path}/presets/dev').readAsStringSync()), {
        'name': 'dev',
        'toolchains': ['node'],
        'services': <String>[],
        'packages': ['build-essential'],
        'sources': <String>[],
      });
    });

    test('a missing name is 400 invalid_body', () async {
      final (status, body) = await _putRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'toolchains': ['node'],
        }),
      );

      expect(status, 400);
      expect(jsonDecode(body), {'error': 'invalid_body'});
    });
  });

  group('DELETE /api/orb/presets (issue #864)', () {
    late Directory dir;
    late OrbPresetStore store;
    late OrbImageDefaultStore imageDefaults;
    late BridgeServer server;
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      imageDefaults = OrbImageDefaultStore(
        file: File('${dir.path}/image-defaults.json'),
      );
      // Issue #935: the create/edit kicks the preset's eager background
      // build — the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(
        port: 0,
        presets: store,
        imageDefaults: imageDefaults,
        orb: builder,
      );
    });

    tearDown(() async {
      await server.stop();
      // Issue #935: the kicks are fire-and-forget — their materialize can
      // land after the HTTP answer; settle the builder's eager window
      // before the throwaway dir's delete (a late write would race it).
      await settleEagerKicks(builder);
      await dir.delete(recursive: true);
    });

    test(
      '200 with the deleted name and its usedBy; the descriptor is gone',
      () async {
        await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );

        final (status, body) = await _deleteRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );

        expect(status, 200);
        expect(jsonDecode(body), {'name': 'dev', 'usedBy': <String>[]});
        expect(File('${dir.path}/presets/dev').existsSync(), isFalse);
      },
    );

    test('delete succeeds while referenced — usedBy warns, the reference '
        'stays stored', () async {
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'dev'}),
      );
      await imageDefaults.set('prj_1', 'dev');

      final (status, body) = await _deleteRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'dev'}),
      );

      expect(status, 200);
      // The warning rides the answer: the projects whose image default
      // named the preset.
      expect(jsonDecode(body), {
        'name': 'dev',
        'usedBy': ['prj_1'],
      });
      expect(File('${dir.path}/presets/dev').existsSync(), isFalse);
      // The reference stays stored (the store keeps references; the
      // consumer-side fallout — the spawn refusal, the invitation — is
      // the referencing tickets'): the default still answers its name.
      expect(imageDefaults.get('prj_1'), 'dev');
    });

    test('an unknown name is 404 preset_not_found', () async {
      final (status, body) = await _deleteRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'gone'}),
      );

      expect(status, 404);
      expect(jsonDecode(body), {'error': 'preset_not_found', 'name': 'gone'});
    });

    test('a missing name is 400 invalid_body', () async {
      final (status, body) = await _deleteRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({}),
      );

      expect(status, 400);
      expect(jsonDecode(body), {'error': 'invalid_body'});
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
      // Issue #935: the create kicks the preset's eager background build —
      // the inert seam settles it without docker, on every host.
      final builder = inertOrbBuilder(home);
      final server = await BridgeServer.start(
        port: 0,
        hostPlatform: adapter,
        orb: builder,
      );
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
        // Issue #935: settle the kick before the throwaway home's delete.
        await settleEagerKicks(builder);
        await home.delete(recursive: true);
      }
    });
  });

  group('POST/PUT /api/orb/presets — the recipe-only rule (issue #907, '
      'narrowed by #910)', () {
    // The store's satisfiability validation (issue #907, narrowed to
    // recipe-only by #910 / ADR-0017): a pick resolves only when the app
    // ships an install recipe for the entry ([OrbCatalogue.isSatisfiable] —
    // the base image carries mechanism only), and a pick the app carries no
    // recipe for is refused with the generator's named reason
    // (`preset_recipe_missing`), the same rule the create/bind validation
    // applies. Every catalogue entry carries a recipe now (#914 landed the
    // six remaining — php, rust, postgres, redis, typesense, mailhog,
    // ADR-0017's lot after flutter), so the real oracle answers every pick
    // satisfiable: the acceptance twin below runs the six through create +
    // edit, and the refusal routes through the store's seam — a tightening
    // oracle is the tests' route to the refusal.
    late Directory dir;
    late OrbPresetStore store;
    late BridgeServer server;
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-presets-recipe-only');
      store = OrbPresetStore(dir: Directory('${dir.path}/presets'));
      // Issue #935: the create/edit kicks the preset's eager background
      // build — the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(port: 0, presets: store, orb: builder);
    });

    tearDown(() async {
      await server.stop();
      // Issue #935: the kicks are fire-and-forget — their materialize can
      // land after the HTTP answer; settle the builder's eager window
      // before the throwaway dir's delete (a late write would race it).
      await settleEagerKicks(builder);
      await dir.delete(recursive: true);
    });

    test('a create whose pick carries no install recipe is refused, '
        'nothing stored (issue #907, narrowed by #910)', () async {
      // The refusal routes through the store's seam: a tightening oracle
      // (php unsatisfiable through it — every entry carries a recipe now,
      // #914) — the create refuses with the family's named reason, and the
      // tier stays empty: a descriptor no image could satisfy is never
      // stored.
      final seamDir = Directory('${dir.path}/presets-seam-create');
      final seamServer = await BridgeServer.start(
        port: 0,
        presets: OrbPresetStore(
          dir: seamDir,
          pickSatisfiable: (pick) => pick != 'php',
        ),
        // Issue #935: the accepted write kicks the eager build — the inert
        // seam settles it without docker, on every host.
        orb: inertOrbBuilder(dir),
      );
      try {
        final (status, body) = await _postRaw(
          seamServer.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': ['php'],
          }),
        );

        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'preset_recipe_missing');
        expect(refused['pick'], 'php');
        final details = refused['details'] as String?;
        expect(details, isNotNull);
        expect(details, contains('php'));
        expect(details, contains('recipe'));
        expect(File('${seamDir.path}/dev').existsSync(), isFalse);
      } finally {
        await seamServer.stop();
      }
    });

    test('an edit whose pick carries no install recipe is refused, the '
        'stored descriptor untouched (issue #907, narrowed by #910)', () async {
      // Seed a satisfiable descriptor (node — recipe #851), then edit it
      // onto a pick the tightening seam refuses: the refusal leaves the
      // stored descriptor as it was — the edit never half-replaces.
      final seamDir = Directory('${dir.path}/presets-seam-edit');
      // Issue #935: the accepted write kicks the eager build — the inert
      // seam settles it without docker, on every host.
      final seamBuilder = inertOrbBuilder(dir);
      final seamServer = await BridgeServer.start(
        port: 0,
        presets: OrbPresetStore(
          dir: seamDir,
          pickSatisfiable: (pick) => pick != 'php',
        ),
        orb: seamBuilder,
      );
      try {
        await _postRaw(
          seamServer.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': ['node'],
          }),
        );

        final (status, body) = await _putRaw(
          seamServer.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': ['php'],
          }),
        );

        expect(status, 400);
        final refused = jsonDecode(body) as Map<String, Object?>;
        expect(refused['error'], 'preset_recipe_missing');
        expect(refused['pick'], 'php');
        // The stored descriptor is untouched by the refused edit.
        final file = File('${seamDir.path}/dev');
        expect(file.existsSync(), isTrue);
        expect(jsonDecode(file.readAsStringSync()), {
          'name': 'dev',
          'toolchains': ['node'],
          'services': <String>[],
          'packages': <String>[],
          'sources': <String>[],
        });
      } finally {
        // Issue #935: the seeded create kicked the eager build — settle it
        // before the group tearDown deletes the dir its context roots at.
        await settleEagerKicks(seamBuilder);
        await seamServer.stop();
      }
    });

    test('a pick the app carries a recipe for is accepted — flutter (issue '
        '#912)', () async {
      // flutter's recipe landed (#912, ADR-0017's first recipe ticket —
      // flutter first, the repo is a Flutter app): the real oracle says the
      // pick resolves — no seam needed. The create accepts it, and an edit
      // onto it replaces the stored descriptor (the same surfaces the
      // recipe-less refusals above run through).
      final (createStatus, createBody) = await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['flutter'],
        }),
      );

      expect(createStatus, 201);
      expect(jsonDecode(createBody), {
        'name': 'dev',
        'toolchains': ['flutter'],
        'services': <String>[],
        'packages': <String>[],
        'sources': <String>[],
      });

      final (editStatus, editBody) = await _putRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['flutter', 'node'],
        }),
      );

      expect(editStatus, 200);
      expect(jsonDecode(editBody), {
        'name': 'dev',
        'toolchains': ['flutter', 'node'],
        'services': <String>[],
        'packages': <String>[],
        'sources': <String>[],
      });
      // The stored descriptor carries the edit.
      final file = File('${dir.path}/presets/dev');
      expect(jsonDecode(file.readAsStringSync()), jsonDecode(editBody));
    });

    test('the six remaining picks are accepted — create and edit (issue '
        '#914)', () async {
      // php, rust, postgres, redis, typesense, mailhog carry recipes now
      // (#914, ADR-0017's lot after flutter): the real oracle answers
      // every pick satisfiable — no seam needed. The create accepts each
      // (the toolchains field for php/rust, the services field for the
      // four services), and an edit onto each replaces the stored
      // descriptor (the same surfaces the flutter twin runs through). The
      // edit's companion pick rides the same tier as the pick (node is a
      // toolchain, mysql a service — the store validates both fields
      // against their kinds, #850).
      for (final (pick, field, companion) in [
        ('php', 'toolchains', 'node'),
        ('rust', 'toolchains', 'node'),
        ('postgres', 'services', 'mysql'),
        ('redis', 'services', 'mysql'),
        ('typesense', 'services', 'mysql'),
        ('mailhog', 'services', 'mysql'),
      ]) {
        final preset = 'app-$pick';
        final (createStatus, createBody) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': preset,
            field: [pick],
          }),
        );

        expect(createStatus, 201, reason: pick);
        expect(jsonDecode(createBody), {
          'name': preset,
          'toolchains': field == 'toolchains' ? [pick] : <String>[],
          'services': field == 'services' ? [pick] : <String>[],
          'packages': <String>[],
          'sources': <String>[],
        }, reason: pick);

        final (editStatus, editBody) = await _putRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': preset,
            field: [pick, companion],
          }),
        );

        expect(editStatus, 200, reason: pick);
        expect(jsonDecode(editBody), {
          'name': preset,
          'toolchains': field == 'toolchains' ? [pick, companion] : <String>[],
          'services': field == 'services' ? [pick, companion] : <String>[],
          'packages': <String>[],
          'sources': <String>[],
        }, reason: pick);
        // The stored descriptor carries the edit.
        final file = File('${dir.path}/presets/$preset');
        expect(
          jsonDecode(file.readAsStringSync()),
          jsonDecode(editBody),
          reason: pick,
        );
      }
    });
  });
}
