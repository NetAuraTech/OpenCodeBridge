import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';

import '../../support/service_descriptor_skip.dart';

/// The stack-detection endpoint (spec #846, issue #867): `GET
/// /api/orb/stacks` with the `project` query answers the stacks the
/// project's checkout declares — the root-level manifests of the host
/// working tree mapped to catalogue picks (pubspec→flutter, package.json→node,
/// go.mod→go, Cargo.toml→rust, src-tauri→rust, requirements/pyproject→python)
/// and the `.env` services the entrypoint's exact detection set declares with
/// a local host (the local-host rule — a non-local host is never proposed).
/// Every detection answers pre-selected (the human prunes in the wizard), the
/// read is fresh at every open (no caching), and the scan is root only (the
/// monorepo gap is accepted — stacks can be added manually). Tested at the
/// bridge HTTP seam (the One boundary), prior art: the catalogue endpoint test
/// (`orb_catalogue_endpoint_test.dart`) and the orb endpoint test family
/// (`orb_endpoint_test.dart`).
Future<(int, String)> _get(Uri base, String raw) async {
  final client = HttpClient();
  try {
    // The path may carry its query (`api/orb/stacks?project=p1`): `Uri.replace`
    // takes the path and the query as separate components (a `?` inside the
    // path is percent-encoded on the wire, not parsed as a query — the
    // prior art passes the query through `query:`), so the pair is split here.
    final split = raw.indexOf('?');
    final path = split < 0 ? raw : raw.substring(0, split);
    final query = split < 0 ? null : raw.substring(split + 1);
    final request = await client.getUrl(base.replace(path: path, query: query));
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

Future<(int, String)> _post(Uri base, String raw) async {
  final client = HttpClient();
  try {
    final split = raw.indexOf('?');
    final path = split < 0 ? raw : raw.substring(0, split);
    final query = split < 0 ? null : raw.substring(split + 1);
    final request = await client.postUrl(
      base.replace(path: path, query: query),
    );
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

/// The [OpencodeService] seam: `projects()` returns a scripted project list,
/// or throws a scripted service error. The rest is never called.
class _FakeService extends OpencodeService {
  List<OpencodeProject> projectsResult = const [];
  OpencodeServiceError? projectsError;

  @override
  Future<List<OpencodeProject>> projects() async {
    final error = projectsError;
    if (error != null) throw error;
    return projectsResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('GET /api/orb/stacks (issue #867)', () {
    late Directory checkout;
    late _FakeService service;
    late BridgeServer server;

    setUp(() async {
      checkout = await Directory.systemTemp.createTemp('oc-orb-stacks');
      service = _FakeService();
      service.projectsResult = [
        OpencodeProject(id: 'p1', name: 'proj-one', canonical: checkout.path),
      ];
      server = await BridgeServer.start(
        port: 0,
        sessions: SessionsRepository(
          service: service,
          orderStore: _InMemoryOrderStore(),
        ),
      );
    });

    tearDown(() async {
      await server.stop();
      // The checkout may already be gone (the "checkout gone from the host"
      // test deletes it as its subject): the cleanup never fails the test.
      if (checkout.existsSync()) {
        await checkout.delete(recursive: true);
      }
    });

    test('200 with the detected stacks — root manifests and .env services, '
        'all pre-selected', () async {
      // The catalogue's order (the enumeration #847 pinned): the toolchains
      // first (node, php, flutter, rust, python, go), then the services
      // (postgres, redis, typesense, mailhog, mysql) — the deterministic
      // answer, and every row carries its catalogue kind and the
      // pre-selection (the human prunes in the wizard).
      File('${checkout.path}/pubspec.yaml').writeAsStringSync('name: app');
      File('${checkout.path}/package.json').writeAsStringSync('{}');
      File('${checkout.path}/.env')
          .writeAsStringSync('REDIS_HOST=127.0.0.1\nMYSQL_HOST=localhost\n');

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );

      expect(status, 200);
      expect(jsonDecode(body), {
        'project': 'p1',
        'stacks': [
          {'name': 'node', 'kind': 'toolchain', 'selected': true},
          {'name': 'flutter', 'kind': 'toolchain', 'selected': true},
          {'name': 'redis', 'kind': 'service', 'selected': true},
          {'name': 'mysql', 'kind': 'service', 'selected': true},
        ],
      });
    });

    test('every root manifest maps to its catalogue pick — src-tauri folds '
        'into rust (the rust entry carries the Tauri deps)', () async {
      File('${checkout.path}/composer.json').writeAsStringSync('{}');
      File('${checkout.path}/go.mod').writeAsStringSync('module x');
      File('${checkout.path}/Cargo.toml').writeAsStringSync('[package]');
      Directory('${checkout.path}/src-tauri').createSync();
      File('${checkout.path}/requirements.txt').writeAsStringSync('');
      File('${checkout.path}/pyproject.toml').writeAsStringSync('[project]');

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );

      expect(status, 200);
      // rust is proposed once: Cargo.toml and src-tauri/ both signal it.
      expect(jsonDecode(body), {
        'project': 'p1',
        'stacks': [
          {'name': 'php', 'kind': 'toolchain', 'selected': true},
          {'name': 'rust', 'kind': 'toolchain', 'selected': true},
          {'name': 'python', 'kind': 'toolchain', 'selected': true},
          {'name': 'go', 'kind': 'toolchain', 'selected': true},
        ],
      });
    });

    test('the local-host rule — a non-local host is never proposed', () async {
      // The entrypoint's exact detection set (spec §6.4): the host keys that
      // declare each service; only a host in {127.0.0.1, localhost, ::1} is
      // proposed — a non-local host is logged and ignored by the entrypoint,
      // so detection never proposes it.
      File('${checkout.path}/.env').writeAsStringSync(
        'PG_HOST=db.example.com\n'
        'REDIS_HOST=127.0.0.1\n'
        'TYPESENSE_HOST=::1\n'
        'MAILHOG_HOST=mail.example.com\n'
        'MYSQL_HOST=127.0.0.1\n',
      );

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );

      expect(status, 200);
      expect(jsonDecode(body), {
        'project': 'p1',
        'stacks': [
          {'name': 'redis', 'kind': 'service', 'selected': true},
          {'name': 'typesense', 'kind': 'service', 'selected': true},
          {'name': 'mysql', 'kind': 'service', 'selected': true},
        ],
      });
    });

    test(
      'the .env detection mirrors the entrypoint: export, quotes, trailing '
      'whitespace, the last line wins, later files win, *.example skipped',
      () async {
        File('${checkout.path}/.env').writeAsStringSync(
          'export REDIS_HOST="localhost" \n'
          'MAILHOG_HOST=mail.example.com\n'
          'MAILHOG_HOST=127.0.0.1\n'
          'PGHOST=127.0.0.1\n',
        );
        File('${checkout.path}/.env.local')
            .writeAsStringSync('REDIS_HOST=cache.example.com\n');
        File('${checkout.path}/.env.example')
            .writeAsStringSync('MYSQL_HOST=127.0.0.1\n');

        final (status, body) = await _get(
          server.baseUri,
          'api/orb/stacks?project=p1',
        );

        expect(status, 200);
        // redis: the later .env.local declares a non-local host — never
        // proposed (later files win). mailhog: the last matching line in the
        // file wins (the entrypoint's `tail -n 1`). postgres: PGHOST — the
        // entrypoint's fallback key — with a local host. mysql: only
        // .env.example declares it — documentation, never a declaration.
        expect(jsonDecode(body), {
          'project': 'p1',
          'stacks': [
            {'name': 'postgres', 'kind': 'service', 'selected': true},
            {'name': 'mailhog', 'kind': 'service', 'selected': true},
          ],
        });
      },
    );

    test('detection is fresh at every open — no caching', () async {
      // The first open sees nothing; the manifest lands between the two
      // opens and the second open detects it — the read runs per request,
      // never a stored detection.
      final (firstStatus, firstBody) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );
      expect(firstStatus, 200);
      expect(jsonDecode(firstBody), {'project': 'p1', 'stacks': []});

      File('${checkout.path}/package.json').writeAsStringSync('{}');

      final (secondStatus, secondBody) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );
      expect(secondStatus, 200);
      expect(jsonDecode(secondBody), {
        'project': 'p1',
        'stacks': [
          {'name': 'node', 'kind': 'toolchain', 'selected': true},
        ],
      });
    });

    test('root only — a subdirectory manifest is not scanned', () async {
      // The monorepo gap is accepted (issue #867): the scan never descends —
      // a manifest under a subdirectory is not a declaration of the root.
      Directory('${checkout.path}/sub').createSync();
      File('${checkout.path}/sub/package.json').writeAsStringSync('{}');
      File('${checkout.path}/sub/pubspec.yaml').writeAsStringSync('name: app');
      Directory('${checkout.path}/sub/src-tauri').createSync();

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'project': 'p1', 'stacks': []});
    });

    test('a checkout gone from the host answers an empty list', () async {
      // The project is known; its working tree is not — nothing is detected,
      // and the wizard's composition starts empty (stacks can be added
      // manually).
      await checkout.delete(recursive: true);

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'project': 'p1', 'stacks': []});
    });

    test('a missing project query is 400 invalid_body', () async {
      final (status, body) = await _get(server.baseUri, 'api/orb/stacks');

      expect(status, 400);
      expect(jsonDecode(body), {'error': 'invalid_body'});
    });

    test('an unknown project is 404 not_found', () async {
      final (status, body) = await _get(
        server.baseUri,
        'api/orb/stacks?project=nope',
      );

      expect(status, 404);
      expect(jsonDecode(body), {'error': 'not_found'});
    });

    test('a service 404 is a 404; any other service error is 502', () async {
      // The project resolution is the raw read (the create's shape): a 404
      // service error is a 404, any other a 502 — the degrading empty list
      // cannot tell the two apart.
      service.projectsError = const OpencodeServiceError(404, 'nope');
      final (status404, body404) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );
      expect(status404, 404);
      expect(jsonDecode(body404), {'error': 'not_found'});

      service.projectsError = const OpencodeServiceError(500, 'boom');
      final (status502, body502) = await _get(
        server.baseUri,
        'api/orb/stacks?project=p1',
      );
      expect(status502, 502);
      expect(jsonDecode(body502), {'error': 'opencode_unreachable'});
    });

    test('503 opencode_unavailable without a sessions repository', () async {
      // The project→checkout resolution needs the sessions contract; without
      // one the read names its unavailability (the create's shape).
      if (hostHasServiceDescriptor()) return;
      final bare = await BridgeServer.start(port: 0);
      try {
        final (status, body) = await _get(
          bare.baseUri,
          'api/orb/stacks?project=p1',
        );
        expect(status, 503);
        expect(jsonDecode(body), {'error': 'opencode_unavailable'});
      } finally {
        await bare.stop();
      }
    });

    test('POST is not the stacks route (the method is part of it)', () async {
      final (status, _) = await _post(server.baseUri, 'api/orb/stacks');

      expect(status, 404);
    });
  });
}

/// An in-memory [SessionOrderStore] for tests that construct a
/// [SessionsRepository] but never touch the order store (issue #271: the store
/// is required at construction). It keeps the positions in memory, never the
/// app-owned file, so a test's store does not leak onto the host.
class _InMemoryOrderStore implements SessionOrderStore {
  final Map<String, num> _positions = {};

  @override
  File get file => throw StateError('in-memory store has no file');

  @override
  Map<String, num> load() => Map<String, num>.from(_positions);

  @override
  Future<void> set(String id, num position) async {
    _positions[id] = position;
  }

  @override
  Future<void> clear(String id) async {
    _positions.remove(id);
  }
}
