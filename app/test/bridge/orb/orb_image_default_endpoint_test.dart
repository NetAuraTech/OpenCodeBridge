import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

import '../../support/inert_orb_builder.dart';

/// The per-project image-default endpoints (spec #846, issue #855): `POST
/// /api/orb/image-defaults` sets a project's image default — a reference to
/// a **stored** preset name (an unknown name is the preset family's named
/// 404 `preset_not_found`) — and `GET /api/orb/image-defaults?project=…`
/// reads it back (`preset: null` when the project has no default — the
/// invitation state, a fact, never an error). The default is stored per
/// project as a preset-name reference in the app-owned state file, behind
/// the bridge HTTP API — the One boundary (ADR-0001/ADR-0010). Tested at
/// the bridge HTTP seam, prior art: the preset endpoint test
/// (`orb_preset_endpoint_test.dart`) and the catalogue endpoint test
/// (`orb_catalogue_endpoint_test.dart`).
Future<(int, String)> _get(Uri base, String path, {String? query}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(base.replace(path: path, query: query));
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
  group('POST /api/orb/image-defaults (issue #855)', () {
    late Directory dir;
    late BridgeServer server;
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-image-defaults');
      // Issue #935: the preset writes kick the eager background build —
      // the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(
        port: 0,
        presets: OrbPresetStore(dir: Directory('${dir.path}/presets')),
        imageDefaults: OrbImageDefaultStore(
          file: File('${dir.path}/image-defaults.json'),
        ),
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
      'sets the default: 200 with the stored fact — the file holds the '
      'preset-name reference per project, and the GET reads it back',
      () async {
        // The referenced preset exists through the boundary first (#850's
        // endpoint): the default is a reference to a stored preset name.
        await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );

        final (status, answer) = await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          jsonEncode({'project': 'prj_1', 'preset': 'dev'}),
        );

        expect(status, 200);
        expect(jsonDecode(answer), {'project': 'prj_1', 'preset': 'dev'});
        // Stored per project as a preset-name reference (the acceptance
        // criterion's shape: project id → preset name).
        final file = File('${dir.path}/image-defaults.json');
        expect(jsonDecode(file.readAsStringSync()), {'prj_1': 'dev'});
        // The wizard's read answers it back.
        final (getStatus, getBody) = await _get(
          server.baseUri,
          'api/orb/image-defaults',
          query: 'project=prj_1',
        );
        expect(getStatus, 200);
        expect(jsonDecode(getBody), {'project': 'prj_1', 'preset': 'dev'});
      },
    );

    test(
      'a second set replaces the default — one reference per project',
      () async {
        await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );
        await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'node2'}),
        );

        await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          jsonEncode({'project': 'prj_1', 'preset': 'dev'}),
        );
        final (status, answer) = await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          jsonEncode({'project': 'prj_1', 'preset': 'node2'}),
        );

        expect(status, 200);
        expect(jsonDecode(answer), {'project': 'prj_1', 'preset': 'node2'});
        expect(
          jsonDecode(
            File('${dir.path}/image-defaults.json').readAsStringSync(),
          ),
          {'prj_1': 'node2'},
        );
      },
    );

    test('a reference to a preset whose pick carries a recipe is accepted — '
        'flutter (issue #912)', () async {
      // flutter's recipe landed (#912, ADR-0017's first recipe ticket —
      // flutter first, the repo is a Flutter app): the set surface's
      // validation accepts the flutter pick — the reference binds (the
      // acceptance twin of the recipe-less refusal below).
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['flutter'],
        }),
      );

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image-defaults',
        jsonEncode({'project': 'prj_1', 'preset': 'dev'}),
      );

      expect(status, 200);
      expect(jsonDecode(body), {'project': 'prj_1', 'preset': 'dev'});
    });

    test('a reference to a preset whose picks carry recipes is accepted — '
        'the six remaining (issue #914)', () async {
      // The six remaining entries land their recipes (#914, ADR-0017's lot
      // after flutter): the set surface's validation accepts each pick — the
      // reference binds (the acceptance twin of the recipe-less refusal in
      // the seam group below). The two tiers alike: toolchains for php and
      // rust, services for the rest.
      for (final (pick, field) in [
        ('php', 'toolchains'),
        ('rust', 'toolchains'),
        ('postgres', 'services'),
        ('redis', 'services'),
        ('typesense', 'services'),
        ('mailhog', 'services'),
      ]) {
        final preset = 'six-$pick';
        final (createStatus, _) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': preset,
            field: [pick],
          }),
        );
        expect(createStatus, 201, reason: pick);

        final (status, body) = await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          jsonEncode({'project': 'prj_$pick', 'preset': preset}),
        );

        expect(status, 200, reason: pick);
        expect(jsonDecode(body), {
          'project': 'prj_$pick',
          'preset': preset,
        }, reason: pick);
      }
    });

    test('an unknown preset name is 404 preset_not_found — and stores '
        'nothing', () async {
      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image-defaults',
        jsonEncode({'project': 'prj_1', 'preset': 'ghost'}),
      );

      expect(status, 404);
      expect(jsonDecode(body), {'error': 'preset_not_found', 'name': 'ghost'});
      // The refusal stored nothing: the project still has no default.
      final (getStatus, getBody) = await _get(
        server.baseUri,
        'api/orb/image-defaults',
        query: 'project=prj_1',
      );
      expect(getStatus, 200);
      expect(jsonDecode(getBody), {'project': 'prj_1', 'preset': null});
    });

    test('a malformed preset name is 404 preset_not_found — a name that '
        'cannot be a stored preset never resolves', () async {
      // The preset family's slug rules (#850): an uppercase name, the
      // reserved `base` prefix, a path separator, an over-long name — none
      // of them can be a descriptor filename, so none of them is a preset.
      for (final preset in ['Dev', 'base-x', 'dev/evil', 'x' * 65]) {
        final (status, body) = await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          jsonEncode({'project': 'prj_1', 'preset': preset}),
        );

        expect(status, 404, reason: 'the preset "$preset" cannot be stored');
        final decoded = jsonDecode(body) as Map<String, Object?>;
        expect(decoded['error'], 'preset_not_found');
        expect(decoded['name'], preset);
      }
      expect(File('${dir.path}/image-defaults.json').existsSync(), isFalse);
    });

    test('a missing or empty field is 400 invalid_body', () async {
      for (final body in [
        '{}', // both fields absent
        jsonEncode({'preset': 'dev'}), // no project
        jsonEncode({'project': 'prj_1'}), // no preset
        jsonEncode({'project': '', 'preset': 'dev'}), // an empty project
        jsonEncode({'project': 'prj_1', 'preset': ''}), // an empty preset
        jsonEncode({'project': 42, 'preset': 'dev'}), // a non-string project
        jsonEncode({'project': 'prj_1', 'preset': 42}), // a non-string preset
        'not json{', // a non-JSON body
      ]) {
        final (status, answer) = await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          body,
        );

        expect(status, 400, reason: 'the body "$body" is malformed');
        expect(jsonDecode(answer), {'error': 'invalid_body'});
      }
      expect(File('${dir.path}/image-defaults.json').existsSync(), isFalse);
    });
  });

  group('POST /api/orb/image-defaults — the recipe-only rule (issue #907, '
      'narrowed by #910)', () {
    // The set surface validates the stored descriptor's picks before the
    // reference binds (issue #907, narrowed to recipe-only by #910 /
    // ADR-0017): a pick the app carries no install recipe for is the
    // family's named 400 `preset_recipe_missing` — never a reference to a
    // preset that could never build an image. Every catalogue entry carries
    // a recipe now (issue #914), so the real oracle answers every pick
    // satisfiable — the refusal routes through the store's `pickSatisfiable`
    // seam: the out-of-band descriptor (a file that got there any other way
    // still resolves through `require`, which answers the row as stored)
    // carries php, the seam makes it unsatisfiable, and the endpoint's own
    // validation is what refuses the reference.
    late Directory dir;
    late BridgeServer server;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp(
        'oc-orb-image-defaults-recipe-only',
      );
      final presets = Directory('${dir.path}/presets');
      await presets.create(recursive: true);
      // The out-of-band descriptor: a stored preset whose pick the store's
      // oracle refuses through the seam — `require` resolves it (the file is
      // named after its name), the endpoint's validation refuses the
      // reference.
      File('${presets.path}/dev')
          .writeAsStringSync('{"name": "dev", "toolchains": ["php"]}');
      server = await BridgeServer.start(
        port: 0,
        presets: OrbPresetStore(
          dir: presets,
          pickSatisfiable: (pick) => pick != 'php',
        ),
        imageDefaults: OrbImageDefaultStore(
          file: File('${dir.path}/image-defaults.json'),
        ),
      );
    });

    tearDown(() async {
      await server.stop();
      await dir.delete(recursive: true);
    });

    test('an out-of-band pick the oracle refuses is refused, nothing stored '
        '(issue #907, narrowed by #910 — every entry carries a recipe now, '
        '#914, so the refusal routes through the oracle seam)', () async {
      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image-defaults',
        jsonEncode({'project': 'prj_1', 'preset': 'dev'}),
      );

      expect(status, 400);
      final refused = jsonDecode(body) as Map<String, Object?>;
      expect(refused['error'], 'preset_recipe_missing');
      expect(refused['pick'], 'php');
      final details = refused['details'] as String?;
      expect(details, isNotNull);
      expect(details, contains('php'));
      expect(details, contains('recipe'));
      // The refusal stored nothing: the project still has no default.
      final (getStatus, getBody) = await _get(
        server.baseUri,
        'api/orb/image-defaults',
        query: 'project=prj_1',
      );
      expect(getStatus, 200);
      expect(jsonDecode(getBody), {'project': 'prj_1', 'preset': null});
    });
  });

  group('GET /api/orb/image-defaults (issue #855)', () {
    late Directory dir;
    late BridgeServer server;
    late OrbImageBuilder builder;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-image-defaults');
      // Issue #935: the preset writes kick the eager background build —
      // the inert seam settles it without docker, on every host.
      builder = inertOrbBuilder(dir);
      server = await BridgeServer.start(
        port: 0,
        presets: OrbPresetStore(dir: Directory('${dir.path}/presets')),
        imageDefaults: OrbImageDefaultStore(
          file: File('${dir.path}/image-defaults.json'),
        ),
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

    test('a project without a default answers preset null — the invitation '
        'state, not an error', () async {
      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image-defaults',
        query: 'project=prj_1',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'project': 'prj_1', 'preset': null});
    });

    test('reads the stored default back', () async {
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'dev'}),
      );
      await _postRaw(
        server.baseUri,
        'api/orb/image-defaults',
        jsonEncode({'project': 'prj_1', 'preset': 'dev'}),
      );

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image-defaults',
        query: 'project=prj_1',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'project': 'prj_1', 'preset': 'dev'});
    });

    test('a missing project query is 400 invalid_body', () async {
      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image-defaults',
      );

      expect(status, 400);
      expect(jsonDecode(body), {'error': 'invalid_body'});
    });

    test(
      'a corrupt store file degrades to no default, never a throw',
      () async {
        // The tolerant read (the app-owned-file convention): a file that is
        // not the store's map reads as "no project has a default".
        File('${dir.path}/image-defaults.json').writeAsStringSync('garbage');

        final (status, body) = await _get(
          server.baseUri,
          'api/orb/image-defaults',
          query: 'project=prj_1',
        );

        expect(status, 200);
        expect(jsonDecode(body), {'project': 'prj_1', 'preset': null});
      },
    );

    test('PUT is not the route (the method is part of it)', () async {
      final (status, _) = await _put(server.baseUri, 'api/orb/image-defaults');

      expect(status, 404);
    });
  });

  group('the default store (issue #855)', () {
    test('the bridge default stores the defaults under the app-owned config '
        'dir', () async {
      // No injected stores: the bridge builds the defaults over the host's
      // app-owned state file (~/.config/opencodebridge/image-defaults.json,
      // the tasks.json / session-order.json area) — driven here
      // through a fake home.
      final home = await Directory.systemTemp.createTemp('oc-orb-home');
      final adapter = FakeHostPlatformAdapter(home: home.path);
      // Issue #935: the preset write kicks the eager background build —
      // the inert seam settles it without docker, on every host.
      final builder = inertOrbBuilder(home);
      final server = await BridgeServer.start(
        port: 0,
        hostPlatform: adapter,
        orb: builder,
      );
      try {
        await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({'name': 'dev'}),
        );
        final (status, _) = await _postRaw(
          server.baseUri,
          'api/orb/image-defaults',
          jsonEncode({'project': 'prj_1', 'preset': 'dev'}),
        );

        expect(status, 200);
        final file = File(
          joinUnderHome(
            adapter.home,
            '.config/opencodebridge/image-defaults.json',
          ),
        );
        expect(
          file.existsSync(),
          isTrue,
          reason: 'the default lands in the app-owned state file',
        );
        expect(jsonDecode(file.readAsStringSync()), {'prj_1': 'dev'});
      } finally {
        await server.stop();
        // Issue #935: settle the kick before the throwaway home's delete.
        await settleEagerKicks(builder);
        await home.delete(recursive: true);
      }
    });
  });
}
