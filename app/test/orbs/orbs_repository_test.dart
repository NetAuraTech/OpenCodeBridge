import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/orbs/model/orb_catalogue.dart';
import 'package:opencodebridge/orbs/model/orb_preset.dart';

/// The stored row the scripted preset tier answers: the posted body's
/// fields echoed back, plus the derived usedBy (the list composes it — the
/// create/edit answers never carry it).
Map<String, Object?> _presetRow(Object? body) {
  final map = body is Map<String, Object?> ? body : const {};
  return {
    'name': map['name'],
    'toolchains': map['toolchains'] ?? const <String>[],
    'services': map['services'] ?? const <String>[],
    'packages': map['packages'] ?? const <String>[],
    'sources': map['sources'] ?? const <String>[],
    'usedBy': const <String>[],
  };
}

void main() {
  late HttpServer server;
  late Uri base;
  late OrbsRepository client;
  late List<String?> prQueries;
  late List<(String, String)> creates;
  late List<String> deleted;
  late List<String> deleteBodies;
  late int rebuildCalls;
  late int orphanScanCalls;
  late List<String> cleanupBodies;
  late List<(String, String)> orbActions;
  late List<String> presetMethods;
  late List<Map<String, Object?>> presetBodies;
  late List<String?> stackProjects;
  late List<Map<String, Object?>> defaultBodies;

  setUp(() async {
    prQueries = [];
    creates = [];
    deleted = [];
    deleteBodies = [];
    rebuildCalls = 0;
    orphanScanCalls = 0;
    cleanupBodies = [];
    orbActions = [];
    presetMethods = [];
    presetBodies = [];
    stackProjects = [];
    defaultBodies = [];
    server = await HttpServer.bind('127.0.0.1', 0);
    base = Uri.parse('http://127.0.0.1:${server.port}/');
    client = OrbsRepository(base);
    server.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      final freshMatch = RegExp(r'^/api/orbs/([^/]+)/fresh-state$')
          .firstMatch(path);
      if (request.method == 'POST' && freshMatch != null) {
        final id = freshMatch.group(1)!;
        orbActions.add((id, 'fresh-state'));
        response.headers.contentType = ContentType.json;
        if (id == 'refused-state') {
          response.statusCode = HttpStatus.badRequest;
          response.write(
            jsonEncode({
              'error': 'not_wakeable',
              'details': 'only a broken orb whose state dir is missing',
            }),
          );
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.ok;
        response.write(
          jsonEncode({
            'id': id,
            'name': 'dev',
            'project': 'p1',
            'branch': 'orb/$id',
            'state': 'running',
            'created': '2025-01-04T00:00:00Z',
            'url': 'http://127.0.0.1:49300',
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'GET' && path == '/api/orbs') {
        prQueries.add(request.uri.queryParameters['pr']);
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        response.write(
          jsonEncode([
            {
              'id': 'orb_1',
              'name': 'api',
              'project': 'p1',
              'branch': 'orb/orb_1',
              'state': 'running',
              'created': '2025-01-01T00:00:00Z',
              'url': 'http://127.0.0.1:49100',
              'image': 'orb:web-stack-abc123def456',
              'pr': {'state': 'open', 'url': 'https://github.com/o/r/pull/7'},
            },
            {
              'id': 'orb_2',
              'name': 'db',
              'project': 'p1',
              'branch': 'orb/orb_2',
              'state': 'orphan',
              'created': '2025-01-02T00:00:00Z',
            },
          ]),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs') {
        final raw = await utf8.decodeStream(request);
        String? project;
        String? name;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, Object?>) {
            project = decoded['project'] as String?;
            name = decoded['name'] as String?;
          }
        } catch (_) {}
        creates.add((project ?? '', name ?? ''));
        response.headers.contentType = ContentType.json;
        if (name == 'taken') {
          response.statusCode = HttpStatus.conflict;
          response.write(jsonEncode({'error': 'name_taken'}));
        } else if (name == 'refused') {
          response.statusCode = HttpStatus.badRequest;
          response.write(
            jsonEncode({'error': 'no_remote', 'details': 'no git remote'}),
          );
        } else if (name == 'failsboot') {
          response.statusCode = HttpStatus.badGateway;
          response.write(
            jsonEncode({
              'error': 'orb_boot_failed',
              'details': 'the container exited',
              'logTail': ['[orb] stage: cloning', 'fatal: bad url'],
            }),
          );
        } else if (name == 'unavailable') {
          response.statusCode = HttpStatus.serviceUnavailable;
          response.write(jsonEncode({'error': 'docker_unavailable'}));
        } else {
          response.statusCode = HttpStatus.created;
          response.write(
            jsonEncode({
              'id': 'orb_9',
              'name': name ?? '',
              'project': project ?? '',
              'branch': 'orb/orb_9',
              'state': 'running',
              'created': '2025-01-03T00:00:00Z',
              'url': 'http://127.0.0.1:49200',
            }),
          );
        }
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orb/image/rebuild') {
        rebuildCalls++;
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        // The retargeted sweep (issue #879) answers every rebuilt
        // preset's expected image.
        response.write(
          jsonEncode({
            'tags': ['orb:abc123', 'orb:def456'],
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'GET' && path == '/api/orb/image/orphans') {
        orphanScanCalls++;
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        // The orphan set (issue #934): the confirmation dialog's list,
        // each row with its size on disk.
        response.write(
          jsonEncode({
            'orphans': [
              {'tag': 'orb:gone-aaa111bbb222', 'sizeBytes': 2048},
              {'tag': 'orb:stale-bbb222ccc333', 'sizeBytes': 1024},
            ],
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orb/image/cleanup') {
        cleanupBodies.add(await utf8.decodeStream(request));
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        // The bridge re-validates at delete time: only part of the
        // confirmed tags may still be orphaned — the answer names what
        // actually went.
        response.write(
          jsonEncode({
            'deleted': ['orb:gone-aaa111bbb222'],
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'DELETE' && path.startsWith('/api/orbs/')) {
        final id = path.substring('/api/orbs/'.length);
        final raw = await utf8.decodeStream(request);
        deleteBodies.add(raw);
        response.headers.contentType = ContentType.json;
        if (id == 'missing') {
          response.statusCode = HttpStatus.notFound;
          response.write(jsonEncode({'error': 'not_found'}));
        } else if (id == 'exists') {
          response.statusCode = HttpStatus.conflict;
          response.write(jsonEncode({'error': 'orb_exists'}));
        } else if (id == 'refused') {
          response.statusCode = HttpStatus.conflict;
          response.write(
            jsonEncode({
              'error': 'deletion_refused',
              'id': 'refused',
              'reasons': ['dirty_tree', 'unpushed_commits'],
              'dirty': ['M src/app.dart'],
              'unpushedCount': 2,
            }),
          );
        } else {
          deleted.add(id);
          response.statusCode = HttpStatus.noContent;
        }
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs/orb_1/update') {
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        response.write(
          jsonEncode({
            'id': 'orb_1',
            'name': 'api',
            'project': 'p1',
            'branch': 'orb/orb_1',
            'state': 'running',
            'created': '2025-01-01T00:00:00Z',
            'url': 'http://127.0.0.1:49300',
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs/busy/update') {
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.badRequest;
        response.write(
          jsonEncode({
            'error': 'update_busy',
            'details': 'the orb has an active session',
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs/failsboot/update') {
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.badGateway;
        response.write(
          jsonEncode({
            'error': 'orb_boot_failed',
            'details': 'the container exited',
            'logTail': ['[orb] stage: starting', 'fatal: no good'],
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs/missing/update') {
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.notFound;
        response.write(jsonEncode({'error': 'not_found'}));
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs/orb_1/export') {
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        response.write(
          jsonEncode({'path': '/proj/one/api-orb_1-20250101-000000UTC.tar.gz'}),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orbs/nocheckout/export') {
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.badRequest;
        response.write(
          jsonEncode({
            'error': 'missing_checkout',
            'details': 'no checkout for the project',
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orb/presets') {
        final raw = await utf8.decodeStream(request);
        presetMethods.add('POST');
        final decoded = jsonDecode(raw);
        presetBodies.add(decoded is Map<String, Object?> ? decoded : const {});
        response.headers.contentType = ContentType.json;
        final name = decoded is Map<String, Object?> ? decoded['name'] : null;
        if (name == 'taken') {
          response.statusCode = HttpStatus.conflict;
          response.write(
            jsonEncode({'error': 'preset_name_taken', 'name': name}),
          );
        } else if (name == 'bad') {
          response.statusCode = HttpStatus.badRequest;
          response.write(
            jsonEncode({
              'error': 'invalid_preset',
              'details': 'the name is not a valid slug',
            }),
          );
        } else if (name == 'unknown-pick') {
          response.statusCode = HttpStatus.badRequest;
          response.write(
            jsonEncode({
              'error': 'toolchain_unknown',
              'pick': 'rust',
              'details': 'the catalogue does not carry rust',
            }),
          );
        } else {
          response.statusCode = HttpStatus.created;
          response.write(jsonEncode(_presetRow(decoded)));
        }
        await response.close();
        return;
      }
      if (request.method == 'PUT' && path == '/api/orb/presets') {
        final raw = await utf8.decodeStream(request);
        presetMethods.add('PUT');
        final decoded = jsonDecode(raw);
        presetBodies.add(decoded is Map<String, Object?> ? decoded : const {});
        response.headers.contentType = ContentType.json;
        final name = decoded is Map<String, Object?> ? decoded['name'] : null;
        if (name == 'missing') {
          response.statusCode = HttpStatus.notFound;
          response.write(
            jsonEncode({'error': 'preset_not_found', 'name': name}),
          );
        } else {
          response.statusCode = HttpStatus.ok;
          response.write(jsonEncode(_presetRow(decoded)));
        }
        await response.close();
        return;
      }
      if (request.method == 'DELETE' && path == '/api/orb/presets') {
        final raw = await utf8.decodeStream(request);
        presetMethods.add('DELETE');
        final decoded = jsonDecode(raw);
        presetBodies.add(decoded is Map<String, Object?> ? decoded : const {});
        response.headers.contentType = ContentType.json;
        final name = decoded is Map<String, Object?> ? decoded['name'] : null;
        if (name == 'missing') {
          response.statusCode = HttpStatus.notFound;
          response.write(
            jsonEncode({'error': 'preset_not_found', 'name': name}),
          );
        } else {
          // The delete succeeds while referenced: the answer carries the
          // projects whose image default names the preset.
          response.statusCode = HttpStatus.ok;
          response.write(
            jsonEncode({
              'name': name,
              'usedBy': ['p1'],
            }),
          );
        }
        await response.close();
        return;
      }
      if (request.method == 'GET' && path == '/api/orb/preset-builds') {
        // The eager-build status read (issue #935): one row per preset whose
        // image build is in flight or whose last eager build failed — a
        // building row and a failed row with its reason.
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        response.write(
          jsonEncode({
            'builds': [
              {'preset': 'mobile', 'state': 'building'},
              {
                'preset': 'legacy',
                'state': 'failed',
                'reason':
                    'the image build for orb:legacy-111111111111 failed '
                    '(docker build exited 1)',
              },
            ],
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'GET' && path == '/api/orb/catalogue') {
        // The catalogue read (issue #847): the app's Catalogue — the rows
        // the wizard's COMPOSITION chips render from (issue #869). The
        // `satisfiable` field (issue #907) is exercised here: the row
        // carries the statement, and the row without it degrades to
        // satisfiable (the older-bridge answer — the client's default).
        response.headers.contentType = ContentType.json;
        response.statusCode = HttpStatus.ok;
        response.write(
          jsonEncode({
            'entries': [
              {
                'name': 'node',
                'kind': 'toolchain',
                'version': '22.14.0',
                'satisfiable': true,
              },
              {
                'name': 'postgres',
                'kind': 'service',
                'version': '16',
                'satisfiable': false,
              },
              {'name': 'redis', 'kind': 'service', 'version': '7.4.0'},
            ],
          }),
        );
        await response.close();
        return;
      }
      if (request.method == 'GET' && path == '/api/orb/stacks') {
        // The stack detection read (issue #867): the project query names
        // the sheet's detection subject; an unknown project is the 404.
        final project = request.uri.queryParameters['project'];
        stackProjects.add(project);
        response.headers.contentType = ContentType.json;
        if (project == 'missing') {
          response.statusCode = HttpStatus.notFound;
          response.write(jsonEncode({'error': 'not_found'}));
        } else {
          response.statusCode = HttpStatus.ok;
          response.write(
            jsonEncode({
              'project': project,
              'stacks': [
                {'name': 'node', 'kind': 'toolchain', 'selected': true},
              ],
            }),
          );
        }
        await response.close();
        return;
      }
      if (request.method == 'POST' && path == '/api/orb/image-defaults') {
        // The image-default bind (issue #855's endpoint; the wizard's
        // confirm action is #871): the body names the project and the
        // preset; a name the tier does not carry is the family's named
        // 404, anything else stores the reference (the 200 echoes it).
        final raw = await utf8.decodeStream(request);
        final decoded = jsonDecode(raw);
        defaultBodies.add(decoded is Map<String, Object?> ? decoded : const {});
        response.headers.contentType = ContentType.json;
        final preset = decoded is Map<String, Object?>
            ? decoded['preset']
            : null;
        if (preset == 'ghost') {
          response.statusCode = HttpStatus.notFound;
          response.write(
            jsonEncode({'error': 'preset_not_found', 'name': preset}),
          );
        } else {
          response.statusCode = HttpStatus.ok;
          response.write(raw);
        }
        await response.close();
        return;
      }
      response.statusCode = HttpStatus.notFound;
      response.write(jsonEncode({'error': 'not_found'}));
      await response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  group('OrbsRepository list', () {
    test(
      'decodes the rows, the image tag and the PR included when served',
      () async {
        final rows = await client.list(includePr: true);
        expect(rows, [
          const OrbRecord(
            id: 'orb_1',
            name: 'api',
            project: 'p1',
            branch: 'orb/orb_1',
            state: 'running',
            created: '2025-01-01T00:00:00Z',
            url: 'http://127.0.0.1:49100',
            // The recorded image tag (issue #875): the preset orb's row
            // carries it; the legacy row below carries no key (null).
            image: 'orb:web-stack-abc123def456',
            pr: OrbPr(state: 'open', url: 'https://github.com/o/r/pull/7'),
          ),
          const OrbRecord(
            id: 'orb_2',
            name: 'db',
            project: 'p1',
            branch: 'orb/orb_2',
            state: 'orphan',
            created: '2025-01-02T00:00:00Z',
          ),
        ]);
      },
    );

    test('sends pr=1 only when the caller asks for the enrichment', () async {
      await client.list();
      await client.list(includePr: true);
      expect(prQueries, [null, '1']);
    });

    test('throws OrbsRepositoryError with the bridge status', () async {
      final failing = await HttpServer.bind('127.0.0.1', 0);
      try {
        failing.listen((request) async {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          request.response.write(jsonEncode({'error': 'docker_unavailable'}));
          await request.response.close();
        });
        await expectLater(
          OrbsRepository(Uri.parse('http://127.0.0.1:${failing.port}/')).list(),
          throwsA(
            isA<OrbsRepositoryError>().having(
              (e) => e.statusCode,
              'statusCode',
              HttpStatus.serviceUnavailable,
            ),
          ),
        );
      } finally {
        await failing.close(force: true);
      }
    });
  });

  group('OrbsRepository create', () {
    test('posts the project and name and decodes the 201 record', () async {
      final record = await client.create('p1', 'api');
      expect(
        record,
        const OrbRecord(
          id: 'orb_9',
          name: 'api',
          project: 'p1',
          branch: 'orb/orb_9',
          state: 'running',
          created: '2025-01-03T00:00:00Z',
          url: 'http://127.0.0.1:49200',
        ),
      );
      expect(creates, [('p1', 'api')]);
    });

    test('decodes the name_taken conflict', () async {
      await expectLater(
        client.create('p1', 'taken'),
        throwsA(
          isA<OrbCreateError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.conflict)
              .having((e) => e.code, 'code', OrbCreateError.nameTaken),
        ),
      );
    });

    test('decodes the up-front refusal with its details', () async {
      await expectLater(
        client.create('p1', 'refused'),
        throwsA(
          isA<OrbCreateError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badRequest)
              .having((e) => e.code, 'code', 'no_remote')
              .having((e) => e.details, 'details', 'no git remote'),
        ),
      );
    });

    test('decodes the failed boot with its log tail', () async {
      await expectLater(
        client.create('p1', 'failsboot'),
        throwsA(
          isA<OrbCreateError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badGateway)
              .having((e) => e.code, 'code', OrbCreateError.bootFailed)
              .having((e) => e.details, 'details', 'the container exited')
              .having((e) => e.logTail, 'logTail', [
                '[orb] stage: cloning',
                'fatal: bad url',
              ]),
        ),
      );
    });

    test(
      'decodes a 503 refusal as a create error with the wire code',
      () async {
        await expectLater(
          client.create('p1', 'unavailable'),
          throwsA(
            isA<OrbCreateError>()
                .having(
                  (e) => e.statusCode,
                  'statusCode',
                  HttpStatus.serviceUnavailable,
                )
                .having((e) => e.code, 'code', 'docker_unavailable'),
          ),
        );
      },
    );
  });

  group('OrbsRepository rebuild', () {
    test('returns every rebuilt preset\'s tag (issue #879)', () async {
      expect(await client.rebuildImage(), ['orb:abc123', 'orb:def456']);
      expect(rebuildCalls, 1);
    });
  });

  group('OrbsRepository orphan images (issue #934)', () {
    test('orphanImages decodes the orphan set with its sizes', () async {
      final orphans = await client.orphanImages();
      expect(
        [for (final o in orphans) o.tag],
        ['orb:gone-aaa111bbb222', 'orb:stale-bbb222ccc333'],
      );
      expect([for (final o in orphans) o.sizeBytes], [2048, 1024]);
      expect(orphanScanCalls, 1);
    });

    test('cleanupOrphanImages posts the confirmed tags and decodes the '
        'deleted list', () async {
      final deleted = await client.cleanupOrphanImages([
        'orb:gone-aaa111bbb222',
        'orb:stale-bbb222ccc333',
      ]);
      expect(deleted, ['orb:gone-aaa111bbb222']);
      expect(cleanupBodies, [
        '{"tags":["orb:gone-aaa111bbb222","orb:stale-bbb222ccc333"]}',
      ]);
    });

    test('the daemon refusal surfaces with the wire details, never '
        'swallowed', () async {
      // The failing server answers the family's 409: the refused tag and
      // the CLI's real reason (an image in use) — the repository carries
      // the wire `details` as its message, so the snackbar can name it.
      final failing = await HttpServer.bind('127.0.0.1', 0);
      try {
        failing.listen((request) async {
          request.response.statusCode = HttpStatus.conflict;
          request.response.write(
            jsonEncode({
              'error': 'image_delete_refused',
              'tag': 'orb:gone-aaa111bbb222',
              'details': 'image is being used by a container',
            }),
          );
          await request.response.close();
        });
        final repo = OrbsRepository(
          Uri.parse('http://127.0.0.1:${failing.port}/'),
        );
        await expectLater(
          repo.cleanupOrphanImages(['orb:gone-aaa111bbb222']),
          throwsA(
            isA<OrbsRepositoryError>()
                .having((e) => e.statusCode, 'statusCode', HttpStatus.conflict)
                .having(
                  (e) => e.message,
                  'message',
                  contains('image is being used'),
                ),
          ),
        );
        await expectLater(
          repo.orphanImages(),
          throwsA(
            isA<OrbsRepositoryError>().having(
              (e) => e.statusCode,
              'statusCode',
              HttpStatus.conflict,
            ),
          ),
        );
      } finally {
        await failing.close(force: true);
      }
    });
  });

  group('OrbsRepository deleteOrphan', () {
    test('deletes the id', () async {
      await client.deleteOrphan('orb_2');
      expect(deleted, ['orb_2']);
    });

    test('surfaces the 404 and 409 as OrbsRepositoryError', () async {
      await expectLater(
        client.deleteOrphan('missing'),
        throwsA(
          isA<OrbsRepositoryError>().having(
            (e) => e.statusCode,
            'statusCode',
            HttpStatus.notFound,
          ),
        ),
      );
      await expectLater(
        client.deleteOrphan('exists'),
        throwsA(
          isA<OrbsRepositoryError>().having(
            (e) => e.statusCode,
            'statusCode',
            HttpStatus.conflict,
          ),
        ),
      );
    });
  });

  group('OrbsRepository delete (protected deletion, issue #98)', () {
    test('a 204 is the removal; no body is sent when not forced', () async {
      await client.delete('orb_1');
      expect(deleted, ['orb_1']);
      expect(deleteBodies, ['']);
    });

    test('the force delete sends the force body', () async {
      await client.delete('orb_1', force: true);
      expect(deleted, ['orb_1']);
      expect(deleteBodies, ['{"force":true}']);
    });

    test(
      'a 409 deletion_refused is an OrbsRepositoryError with the wire code',
      () async {
        await expectLater(
          client.delete('refused'),
          throwsA(
            isA<OrbsRepositoryError>()
                .having((e) => e.statusCode, 'statusCode', HttpStatus.conflict)
                .having((e) => e.message, 'message', 'deletion_refused'),
          ),
        );
        expect(deleted, isEmpty);
      },
    );

    test('a 404 is an OrbsRepositoryError', () async {
      await expectLater(
        client.delete('missing'),
        throwsA(
          isA<OrbsRepositoryError>().having(
            (e) => e.statusCode,
            'statusCode',
            HttpStatus.notFound,
          ),
        ),
      );
      expect(deleted, isEmpty);
    });
  });

  group('OrbsRepository update (issue #98)', () {
    test('a 200 decodes the record', () async {
      final record = await client.update('orb_1');
      expect(
        record,
        const OrbRecord(
          id: 'orb_1',
          name: 'api',
          project: 'p1',
          branch: 'orb/orb_1',
          state: 'running',
          created: '2025-01-01T00:00:00Z',
          url: 'http://127.0.0.1:49300',
        ),
      );
    });

    test(
      'a 400 refusal is an OrbCreateError with its code and details',
      () async {
        await expectLater(
          client.update('busy'),
          throwsA(
            isA<OrbCreateError>()
                .having(
                  (e) => e.statusCode,
                  'statusCode',
                  HttpStatus.badRequest,
                )
                .having((e) => e.code, 'code', 'update_busy')
                .having(
                  (e) => e.details,
                  'details',
                  'the orb has an active session',
                ),
          ),
        );
      },
    );

    test('a failed re-boot is an OrbCreateError with the log tail', () async {
      await expectLater(
        client.update('failsboot'),
        throwsA(
          isA<OrbCreateError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badGateway)
              .having((e) => e.code, 'code', OrbCreateError.bootFailed)
              .having((e) => e.logTail, 'logTail', [
                '[orb] stage: starting',
                'fatal: no good',
              ]),
        ),
      );
    });

    test('a 404 is an OrbCreateError with the wire code', () async {
      await expectLater(
        client.update('missing'),
        throwsA(
          isA<OrbCreateError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.notFound)
              .having((e) => e.code, 'code', 'not_found'),
        ),
      );
    });
  });

  group('OrbsRepository export (issue #98)', () {
    test('a 200 returns the export path', () async {
      expect(
        await client.export('orb_1'),
        '/proj/one/api-orb_1-20250101-000000UTC.tar.gz',
      );
    });

    test(
      'a 400 refusal is an OrbCreateError with its code and details',
      () async {
        await expectLater(
          client.export('nocheckout'),
          throwsA(
            isA<OrbCreateError>()
                .having(
                  (e) => e.statusCode,
                  'statusCode',
                  HttpStatus.badRequest,
                )
                .having((e) => e.code, 'code', 'missing_checkout')
                .having(
                  (e) => e.details,
                  'details',
                  'no checkout for the project',
                ),
          ),
        );
      },
    );
  });

  group('OrbsRepository startWithFreshState (issue #102)', () {
    test('posts the action and decodes the record', () async {
      final record = await client.startWithFreshState('orb_5');
      expect(orbActions, [('orb_5', 'fresh-state')]);
      expect(record.state, 'running');
      expect(record.url, 'http://127.0.0.1:49300');
    });

    test(
      'a 400 refusal is an OrbCreateError with its code and details',
      () async {
        await expectLater(
          client.startWithFreshState('refused-state'),
          throwsA(
            isA<OrbCreateError>()
                .having(
                  (e) => e.statusCode,
                  'statusCode',
                  HttpStatus.badRequest,
                )
                .having((e) => e.code, 'code', 'not_wakeable'),
          ),
        );
      },
    );
  });

  group('OrbsRepository presets (issue #866)', () {
    test('create posts the descriptor and decodes the 201 row', () async {
      final record = await client.createPreset(
        name: 'mobile',
        toolchains: ['flutter'],
        services: ['postgres'],
      );
      expect(presetMethods, ['POST']);
      expect(presetBodies, [
        {
          'name': 'mobile',
          'toolchains': ['flutter'],
          'services': ['postgres'],
          'packages': <String>[],
          'sources': <String>[],
        },
      ]);
      expect(
        record,
        const OrbPresetRecord(
          name: 'mobile',
          toolchains: ['flutter'],
          services: ['postgres'],
        ),
      );
    });

    test('decodes the preset_name_taken conflict', () async {
      await expectLater(
        client.createPreset(name: 'taken'),
        throwsA(
          isA<OrbPresetError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.conflict)
              .having((e) => e.code, 'code', OrbPresetError.nameTaken),
        ),
      );
    });

    test('decodes the invalid_preset refusal with its details', () async {
      await expectLater(
        client.createPreset(name: 'bad'),
        throwsA(
          isA<OrbPresetError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badRequest)
              .having((e) => e.code, 'code', 'invalid_preset')
              .having(
                (e) => e.details,
                'details',
                'the name is not a valid slug',
              ),
        ),
      );
    });

    test('decodes the toolchain_unknown refusal with its details', () async {
      await expectLater(
        client.createPreset(name: 'unknown-pick'),
        throwsA(
          isA<OrbPresetError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badRequest)
              .having((e) => e.code, 'code', 'toolchain_unknown')
              .having(
                (e) => e.details,
                'details',
                'the catalogue does not carry rust',
              ),
        ),
      );
    });

    test('edit puts the replacement and decodes the 200 row', () async {
      final record = await client.editPreset(
        name: 'web-stack',
        toolchains: ['python'],
      );
      expect(presetMethods, ['PUT']);
      expect(presetBodies, [
        {
          'name': 'web-stack',
          'toolchains': ['python'],
          'services': <String>[],
          'packages': <String>[],
          'sources': <String>[],
        },
      ]);
      expect(record.name, 'web-stack');
      expect(record.toolchains, ['python']);
    });

    test('a 404 preset_not_found on edit is an OrbPresetError', () async {
      await expectLater(
        client.editPreset(name: 'missing'),
        throwsA(
          isA<OrbPresetError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.notFound)
              .having((e) => e.code, 'code', OrbPresetError.notFound),
        ),
      );
    });

    test('presetBuildStatus decodes the in-flight and failed rows', () async {
      // The eager-build status read (issue #935): one row per preset
      // whose image build is in flight or whose last eager build failed.
      final statuses = await client.presetBuildStatus();
      expect(statuses, hasLength(2));
      expect(statuses[0].preset, 'mobile');
      expect(statuses[0].isBuilding, isTrue);
      expect(statuses[0].isFailed, isFalse);
      expect(statuses[0].reason, isNull);
      expect(statuses[1].preset, 'legacy');
      expect(statuses[1].isFailed, isTrue);
      expect(
        statuses[1].reason,
        'the image build for orb:legacy-111111111111 failed '
        '(docker build exited 1)',
      );
    });

    test('delete posts the name body and decodes the usedBy answer', () async {
      final result = await client.deletePreset('web-stack');
      expect(presetMethods, ['DELETE']);
      expect(presetBodies, [
        {'name': 'web-stack'},
      ]);
      expect(result.name, 'web-stack');
      expect(result.usedBy, ['p1']);
    });

    test('a 404 preset_not_found on delete is an OrbPresetError', () async {
      await expectLater(
        client.deletePreset('missing'),
        throwsA(
          isA<OrbPresetError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.notFound)
              .having((e) => e.code, 'code', OrbPresetError.notFound),
        ),
      );
    });
  });

  group('OrbsRepository catalogue and stack reads (issue #869)', () {
    test('listCatalogue decodes the catalogue entries — name, kind, pin, '
        'satisfiable (issue #907)', () async {
      expect(await client.listCatalogue(), [
        const OrbCatalogueRow(
          name: 'node',
          kind: OrbCatalogueKind.toolchain,
          version: '22.14.0',
          satisfiable: true,
        ),
        const OrbCatalogueRow(
          name: 'postgres',
          kind: OrbCatalogueKind.service,
          version: '16',
          satisfiable: false,
        ),
        // The row without the field degrades to satisfiable (the
        // older-bridge answer — the client's default).
        const OrbCatalogueRow(
          name: 'redis',
          kind: OrbCatalogueKind.service,
          version: '7.4.0',
        ),
      ]);
    });

    test('listStacks sends the project query and decodes the stacks', () async {
      expect(await client.listStacks('p1'), [
        const OrbStackRow(name: 'node', kind: OrbCatalogueKind.toolchain),
      ]);
      expect(stackProjects, ['p1']);
    });

    test(
      'a failed stack read is an OrbsRepositoryError with the status',
      () async {
        await expectLater(
          client.listStacks('missing'),
          throwsA(
            isA<OrbsRepositoryError>().having(
              (e) => e.statusCode,
              'statusCode',
              HttpStatus.notFound,
            ),
          ),
        );
      },
    );
  });

  group('OrbsRepository image default (issue #871)', () {
    test('setImageDefault posts the project and the preset', () async {
      await client.setImageDefault('p1', 'web-stack');
      expect(defaultBodies, [
        {'project': 'p1', 'preset': 'web-stack'},
      ]);
    });

    test('a 404 preset_not_found is an OrbPresetError', () async {
      await expectLater(
        client.setImageDefault('p1', 'ghost'),
        throwsA(
          isA<OrbPresetError>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.notFound)
              .having((e) => e.code, 'code', OrbPresetError.notFound),
        ),
      );
    });

    test('the confirm new flow creates the preset and then binds it', () async {
      // The wizard's confirm action is the same sequence as the sheet's:
      // a create over the preset API, then a bind of the just-created
      // name over the image-defaults API.
      await client.createPreset(
        name: 'web-new',
        toolchains: ['node'],
        services: ['postgres'],
      );
      await client.setImageDefault('p1', 'web-new');
      expect(presetMethods, ['POST']);
      expect(presetBodies.last, {
        'name': 'web-new',
        'toolchains': ['node'],
        'services': ['postgres'],
        'packages': <String>[],
        'sources': <String>[],
      });
      expect(defaultBodies, [
        {'project': 'p1', 'preset': 'web-new'},
      ]);
    });

    test('the confirm picked flow binds the picked preset as-is', () async {
      await client.setImageDefault('p1', 'web-stack');
      expect(presetMethods, isEmpty);
      expect(defaultBodies, [
        {'project': 'p1', 'preset': 'web-stack'},
      ]);
    });
  });
}
