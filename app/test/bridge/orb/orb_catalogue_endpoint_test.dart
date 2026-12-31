import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';

/// The catalogue endpoint (spec #846, issue #847): `GET /api/orb/catalogue`
/// answers the app's Catalogue — the eleven entries (the eight whose
/// install recipes shipped in the image, plus mysql (issue #859), python
/// (issue #857) and go (issue #858, the third entry whose recipe lands in a
/// preset image)), each with its name, its kind (toolchain or service), its
/// resolved pinned version and the additive `satisfiable` statement (issue
/// #907, narrowed to recipe-only by #910 / ADR-0017: whether the app ships
/// an install recipe for the entry — the base image carries mechanism
/// only). Tested at the bridge HTTP seam (the One
/// boundary), prior art:
/// the orb endpoint test family (`orb_endpoint_test.dart`,
/// `orb_rebuild_endpoint_test.dart`).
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

    test('200 with the catalogue\'s entries — name, kind, resolved pinned '
        'version, satisfiable', () async {
      // The pins are the Catalogue's Dart constants, hardcoded here as the
      // independent expectations (the arbiter since ADR-0017 / issue #910:
      // the endpoint resolves them off the catalogue — the base Dockerfile
      // carries no catalogue-entry ARGs anymore — and a hand-maintained
      // list must agree on both sides). The eight entries whose install
      // recipes shipped in the image — node+npm, php, flutter, rust (+ Tauri
      // deps), postgres, redis, typesense, mailhog — toolchains first, then
      // the services — plus python (issue #857), the toolchain whose recipe
      // lands in a preset image: the python-build-standalone install_only
      // tarball, pinned to the full version + build date (the immutable
      // release's identity), and mysql (issue #859), the service whose
      // recipe lands in a preset image: the 8.4 LTS minimal generic
      // tarball, pinned to the version the tarball and its binaries both
      // carry (the tarball line's revision component never appears in a
      // version output — verified against the tarballs), and go (issue
      // #858), the toolchain whose recipe lands in a preset image: the
      // official dl.google.com/go tarball, pinned to the bare version (no
      // `v` prefix) with its published sha256 verified before install,
      // and flutter (issue #912), the toolchain whose recipe lands first
      // after the base slim: the SDK pinned to a git tag, shallow-cloned
      // under /opt/flutter with its bin tree symlinked onto PATH.
      // The `satisfiable` field (issue #907, narrowed by #910): every
      // entry carries an install recipe now — node (#851), python (#857),
      // go (#858), mysql (#859), flutter (#912 — the first recipe to land
      // after the base slim, ADR-0017's sequencing: flutter first, the repo
      // is a Flutter app) and the six remaining — php, rust, postgres,
      // redis, typesense, mailhog (#914, ADR-0017's lot after flutter):
      // the rows all answer satisfiable, every entry pickable.
      const expected = [
        {
          'name': 'node',
          'kind': 'toolchain',
          'version': '22.14.0',
          'satisfiable': true,
        },
        {
          'name': 'php',
          'kind': 'toolchain',
          'version': '8.5',
          'satisfiable': true,
        },
        {
          'name': 'flutter',
          'kind': 'toolchain',
          'version': '3.50.1',
          'satisfiable': true,
        },
        {
          'name': 'rust',
          'kind': 'toolchain',
          'version': '1.100.1',
          'satisfiable': true,
        },
        {
          'name': 'python',
          'kind': 'toolchain',
          'version': '3.13.18+20261215',
          'satisfiable': true,
        },
        {
          'name': 'go',
          'kind': 'toolchain',
          'version': '1.27.5',
          'satisfiable': true,
        },
        {
          'name': 'postgres',
          'kind': 'service',
          'version': '16',
          'satisfiable': true,
        },
        {
          'name': 'redis',
          'kind': 'service',
          'version': '7.4.0',
          'satisfiable': true,
        },
        {
          'name': 'typesense',
          'kind': 'service',
          'version': '28.0',
          'satisfiable': true,
        },
        {
          'name': 'mailhog',
          'kind': 'service',
          'version': '1.0.1',
          'satisfiable': true,
        },
        {
          'name': 'mysql',
          'kind': 'service',
          'version': '8.4.13',
          'satisfiable': true,
        },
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
        expect(entries, hasLength(11));
        for (final entry in entries) {
          final row = entry! as Map<String, Object?>;
          final version = row['version']! as String;
          expect(version, isNotEmpty);
          expect(version, isNot(contains('latest')));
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
