import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_cli.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_move_cluster.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/command.dart';

/// A scripted opencode CLI (the cluster's export/import runner seam).
class _Cli {
  _Cli(this.respond);

  final Future<OpencodeCliResult> Function(
    List<String> argv,
    Map<String, String>? env,
  )
  respond;
  final List<List<String>> argvs = [];
  final List<Map<String, String>?> envs = [];

  Future<OpencodeCliResult> run(
    List<String> argv, {
    Map<String, String>? env,
  }) async {
    argvs.add(List.of(argv));
    envs.add(env);
    return respond(argv, env);
  }
}

/// A scripted move source: the service the session is deleted from (the
/// cluster only reads its HTTP export and deletes from it).
class _FakeSource implements OpencodeService {
  /// The payload [read] answers (the issue #173 HTTP fallback); `null` and
  /// [readError] `null` answer the real service's 404.
  String? export;
  Object? readError;
  Object? deleteError;
  final List<String> deleted = [];

  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async {
    final error = readError;
    if (error != null) throw error;
    final payload = export;
    if (payload == null) {
      throw const OpencodeServiceError(404, 'no export for session');
    }
    return payload;
  }

  @override
  Future<void> deleteSession(String id) async {
    final error = deleteError;
    if (error != null) throw error;
    deleted.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A scripted docker CLI (the workspace export's runner seam).
class _FakeDocker {
  final List<List<String>> runArgs = [];

  /// The `volume ls` answer (the workspace-volume presence probe).
  String volumeStdout = '';
  int volumeExit = 0;

  /// The `inspect --format {{.Config.Image}}` answer (the container image
  /// read); [imageExit] non-zero makes the image unreadable.
  String imageStdout = '';
  int imageExit = 0;

  Future<DockerCliResult> run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    switch (argv[0]) {
      case 'volume':
        return DockerCliResult(
          exitCode: volumeExit,
          stdout: volumeStdout,
          stderr: volumeExit == 0 ? '' : 'volume ls failed',
        );
      case 'inspect':
        return DockerCliResult(
          exitCode: imageExit,
          stdout: imageStdout,
          stderr: '',
        );
      case 'image':
        // `image inspect <tag>` exit 0: the mechanism base is present (the
        // orphan's resolve-only substrate rides it — issue #881).
        return const DockerCliResult(exitCode: 0, stdout: '{}', stderr: '');
      default:
        return const DockerCliResult(exitCode: 0, stdout: '', stderr: '');
    }
  }
}

const _exportOk = OpencodeCliResult(
  exitCode: 0,
  stdout: '{"info":{},"messages":[]}',
  stderr: '',
);
const _importOk = OpencodeCliResult(exitCode: 0, stdout: '', stderr: '');
const _import409 = OpencodeCliResult(
  exitCode: 1,
  stdout: 'Error: 409 Conflict: session already exists',
  stderr: '',
);

OrbRecord _record({String state = 'running', String name = 'dev'}) => OrbRecord(
  id: 'a1b2c3d4',
  name: name,
  project: 'proj-1',
  branch: 'orb/a1b2c3d4',
  state: state,
  created: '2026-01-01T00:00:00.000Z',
);

/// A staged export file carrying [document], for the ordering helpers.
File _stagedFile(Directory dir, String name, Map<String, Object?> document) {
  final file = File(joinUnderHome(dir.path, '$name.json'))
    ..writeAsStringSync(jsonEncode(document));
  return file;
}

void main() {
  late Directory root;
  late OrbImageBuilder builder;
  late _FakeDocker docker;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('oc-orb-mc');
    final context = OrbBuildContext(
      dir: Directory(joinUnderHome(root.path, 'ctx')),
    );
    await context.materialize();
    docker = _FakeDocker();
    builder = OrbImageBuilder(
      context: context,
      run: docker.run,
      spawn: (List<String> argv, {String? workingDirectory}) async =>
          throw StateError('the build must never run'),
    );
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  /// A cluster over the scripted docker seam, with the container status
  /// read answering [containerStatus] (`null`: no container).
  OrbMoveCluster cluster({String? containerStatus = 'exited'}) =>
      OrbMoveCluster(
        run: docker.run,
        imageBuilder: builder,
        containerState: (String id) async => containerStatus,
      );

  // ----------------------------------------------------------------------
  // The generic session move (issue #97)

  group('moveSession (issue #97)', () {
    test('exports, imports with the target server + password, deletes from '
        'the source, and cleans the temp file', () async {
      final cli = _Cli((argv, env) async {
        if (argv[1] == 'export') return _exportOk;
        return _importOk;
      });
      final source = _FakeSource();
      await cluster().moveSession(
        cli: cli.run,
        session: 'ses-1',
        source: OpencodeEndpoint(service: source),
        target: OpencodeEndpoint(
          service: _unreachableSource,
          server: 'http://127.0.0.1:49153',
          password: 'pw-orb-1',
        ),
        directory: '/workspace',
      );

      expect(cli.argvs, hasLength(2));
      // The export runs against the source endpoint: no server flag, no
      // password overlay for a host source.
      expect(cli.argvs[0], ['session', 'export', 'ses-1']);
      expect(cli.envs[0], isNull);
      // The import carries the staged file, the target directory, and the
      // target's server overlay + password.
      expect(cli.argvs[1].take(2), ['session', 'import']);
      final staged = cli.argvs[1][2];
      expect(hostPathBasename(staged), matches(r'^ocb-move-ses-1-\d+\.json$'));
      expect(cli.argvs[1].skip(3).toList(), [
        '--directory',
        '/workspace',
        '--server',
        'http://127.0.0.1:49153',
      ]);
      expect(cli.envs[1], {'OPENCODE_PASSWORD': 'pw-orb-1'});
      // The delete landed after the import, and the staged file is gone.
      expect(source.deleted, ['ses-1']);
      expect(File(staged).existsSync(), isFalse);
    });

    test(
      'the export runs against the source endpoint (server + password)',
      () async {
        final cli = _Cli((argv, env) async {
          if (argv[1] == 'export') return _exportOk;
          return _importOk;
        });
        await cluster().moveSession(
          cli: cli.run,
          session: 'ses-1',
          source: OpencodeEndpoint(
            service: _FakeSource(),
            server: 'http://127.0.0.1:49154',
            password: 'pw-src',
          ),
          target: OpencodeEndpoint(service: _unreachableSource),
          directory: '/workspace',
        );

        expect(cli.argvs[0], [
          'session',
          'export',
          'ses-1',
          '--server',
          'http://127.0.0.1:49154',
        ]);
        expect(cli.envs[0], {'OPENCODE_PASSWORD': 'pw-src'});
        // The host target: no server flag, no password overlay.
        expect(cli.argvs[1].where((a) => a == '--server'), isEmpty);
        expect(cli.envs[1], isNull);
      },
    );

    test('a failed export is an OrbSessionMoveError with the CLI detail: no '
        'import, no delete', () async {
      final cli = _Cli(
        (argv, env) async => const OpencodeCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'boom: session not found',
        ),
      );
      final source = _FakeSource();
      await expectLater(
        cluster().moveSession(
          cli: cli.run,
          session: 'ses-1',
          source: OpencodeEndpoint(service: source),
          target: OpencodeEndpoint(service: _unreachableSource),
          directory: '/workspace',
        ),
        throwsA(
          isA<OrbSessionMoveError>()
              .having((e) => e.session, 'session', 'ses-1')
              .having((e) => e.detail, 'detail', 'boom: session not found'),
        ),
      );
      expect(cli.argvs, hasLength(1)); // The import never ran.
      expect(source.deleted, isEmpty);
    });

    test('a failed (non-409) import is an OrbSessionMoveError carrying the '
        'CLI output and the staged file summary (issue #137)', () async {
      final cli = _Cli((argv, env) async {
        if (argv[1] == 'export') return _exportOk;
        return const OpencodeCliResult(
          exitCode: 1,
          stdout: 'SchemaError: Expected a valid JSON string',
          stderr: '',
        );
      });
      final source = _FakeSource();
      await expectLater(
        cluster().moveSession(
          cli: cli.run,
          session: 'ses-1',
          source: OpencodeEndpoint(service: source),
          target: OpencodeEndpoint(service: _unreachableSource),
          directory: '/workspace',
        ),
        throwsA(
          isA<OrbSessionMoveError>().having(
            (e) => e.detail,
            'detail',
            allOf(
              contains('stdout: SchemaError: Expected a valid JSON string'),
              contains('staged file'),
            ),
          ),
        ),
      );
      expect(source.deleted, isEmpty); // The delete waits for the import.
    });

    test(
      'a 409 import is idempotent success: the delete still runs (issue #97)',
      () async {
        final cli = _Cli((argv, env) async {
          if (argv[1] == 'export') return _exportOk;
          return _import409;
        });
        final source = _FakeSource();
        await cluster().moveSession(
          cli: cli.run,
          session: 'ses-1',
          source: OpencodeEndpoint(service: source),
          target: OpencodeEndpoint(service: _unreachableSource),
          directory: '/workspace',
        );
        expect(source.deleted, ['ses-1']);
      },
    );

    test(
      'a 404 delete is tolerated — the session is already gone (issue #137)',
      () async {
        final cli = _Cli((argv, env) async {
          if (argv[1] == 'export') return _exportOk;
          return _importOk;
        });
        final source = _FakeSource()
          ..deleteError = const OpencodeServiceError(
            404,
            'delete of ses-1 was not accepted',
          );
        await cluster().moveSession(
          cli: cli.run,
          session: 'ses-1',
          source: OpencodeEndpoint(service: source),
          target: OpencodeEndpoint(service: _unreachableSource),
          directory: '/workspace',
        );
        // No throw: the move's end state either way.
      },
    );

    test(
      'a failed delete is an OrbSessionMoveError naming the failure',
      () async {
        final cli = _Cli((argv, env) async {
          if (argv[1] == 'export') return _exportOk;
          return _importOk;
        });
        final source = _FakeSource()
          ..deleteError = const OpencodeServiceError(500, 'orb went away');
        await expectLater(
          cluster().moveSession(
            cli: cli.run,
            session: 'ses-1',
            source: OpencodeEndpoint(service: source),
            target: OpencodeEndpoint(service: _unreachableSource),
            directory: '/workspace',
          ),
          throwsA(
            isA<OrbSessionMoveError>().having(
              (e) => e.detail,
              'detail',
              contains(
                'the session import succeeded but the deletion from the '
                'source failed',
              ),
            ),
          ),
        );
      },
    );
  });

  // ----------------------------------------------------------------------
  // The staged export's document shapes (issues #137, #144, #173)

  group('exportStaged (issues #137, #144, #173)', () {
    late File file;

    setUp(() {
      file = File(joinUnderHome(root.path, 'staged.json'));
    });

    test('a bare JSON document stages as-is', () async {
      final cli = _Cli(
        (argv, env) async => const OpencodeCliResult(
          exitCode: 0,
          stdout: '{"info":{"id":"ses-1"},"messages":[]}',
          stderr: '',
        ),
      );
      final extras = await cluster().exportStaged(
        cli.run,
        file,
        'ses-1',
        source: _FakeSource(),
      );
      expect(file.readAsStringSync(), '{"info":{"id":"ses-1"},"messages":[]}');
      expect(extras, isEmpty);
    });

    test('banner noise around the document still stages it', () async {
      final cli = _Cli(
        (argv, env) async => const OpencodeCliResult(
          exitCode: 0,
          stdout: 'WARN banner\n{"info":{"id":"ses-1"},"messages":[]}\nnoise',
          stderr: '',
        ),
      );
      await cluster().exportStaged(
        cli.run,
        file,
        'ses-1',
        source: _FakeSource(),
      );
      expect(file.readAsStringSync(), '{"info":{"id":"ses-1"},"messages":[]}');
    });

    test(
      'a wrapped payload (the JSON text as one JSON string) unwraps',
      () async {
        final cli = _Cli(
          (argv, env) async => OpencodeCliResult(
            exitCode: 0,
            stdout: jsonEncode('{"info":{"id":"ses-1"},"messages":[]}'),
            stderr: '',
          ),
        );
        await cluster().exportStaged(
          cli.run,
          file,
          'ses-1',
          source: _FakeSource(),
        );
        expect(
          file.readAsStringSync(),
          '{"info":{"id":"ses-1"},"messages":[]}',
        );
      },
    );

    test('a JSON array stages the first document and returns the rest '
        '(issue #144)', () async {
      final cli = _Cli(
        (argv, env) async => const OpencodeCliResult(
          exitCode: 0,
          stdout:
              '[{"info":{"id":"ses-1"},"messages":[]},'
              '{"info":{"id":"ses-2"},"messages":[]}]',
          stderr: '',
        ),
      );
      final extras = await cluster().exportStaged(
        cli.run,
        file,
        'ses-1',
        source: _FakeSource(),
      );
      expect(file.readAsStringSync(), '{"info":{"id":"ses-1"},"messages":[]}');
      expect(extras, ['{"info":{"id":"ses-2"},"messages":[]}']);
    });

    test('an empty CLI payload is recovered through the HTTP export '
        '(issue #173)', () async {
      final cli = _Cli(
        (argv, env) async =>
            const OpencodeCliResult(exitCode: 0, stdout: '', stderr: ''),
      );
      final source = _FakeSource()
        ..export = '{"info":{"id":"ses-1"},"messages":[]}';
      await cluster().exportStaged(cli.run, file, 'ses-1', source: source);
      expect(file.readAsStringSync(), '{"info":{"id":"ses-1"},"messages":[]}');
    });

    test('a truncated CLI export that HTTP cannot recover refuses with the '
        'truncation note (issue #173)', () async {
      final cli = _Cli(
        (argv, env) async => const OpencodeCliResult(
          exitCode: 0,
          stdout: '{"info":{"id":"ses-1","title":"cut',
          stderr: '',
        ),
      );
      final source = _FakeSource()
        ..readError = const OpencodeServiceError(404, 'no export');
      await expectLater(
        cluster().exportStaged(cli.run, file, 'ses-1', source: source),
        throwsA(
          isA<OrbSessionMoveError>().having(
            (e) => e.detail,
            'detail',
            allOf(
              contains('exited 0 without a bare JSON document'),
              contains('looks truncated'),
              contains('issue #173'),
              contains('no export'),
            ),
          ),
        ),
      );
    });

    test(
      'an exit-0 payload carrying no document refuses with the excerpt',
      () async {
        final cli = _Cli(
          (argv, env) async => const OpencodeCliResult(
            exitCode: 0,
            stdout: 'just some banner text, no JSON anywhere',
            stderr: '',
          ),
        );
        final source = _FakeSource();
        await expectLater(
          cluster().exportStaged(cli.run, file, 'ses-1', source: source),
          throwsA(
            isA<OrbSessionMoveError>().having(
              (e) => e.detail,
              'detail',
              allOf(
                contains('exited 0 without a bare JSON document'),
                contains('could not recover it'),
                contains('bytes:'),
              ),
            ),
          ),
        );
      },
    );
  });

  // ----------------------------------------------------------------------
  // The staged import's tolerance (issue #137)

  group('importStaged (issue #137)', () {
    late File file;

    setUp(() {
      file = File(joinUnderHome(root.path, 'staged.json'))
        ..writeAsStringSync('{"info":{},"messages":[]}');
    });

    test('a 409 on either channel is tolerated', () async {
      final cli = _Cli(
        (argv, env) async => const OpencodeCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'Error: conflict — session already exists',
        ),
      );
      await cluster().importStaged(
        cli.run,
        file,
        'ses-1',
        targetArgs: const ['--directory', '/workspace'],
      );
      // No throw: the session is already on the target.
    });

    test('the target args ride the import argv', () async {
      final cli = _Cli((argv, env) async => _importOk);
      await cluster().importStaged(
        cli.run,
        file,
        'ses-1',
        targetArgs: const ['--directory', '/workspace'],
        server: 'http://127.0.0.1:49153',
        password: 'pw-orb-1',
      );
      expect(cli.argvs.single, [
        'session',
        'import',
        file.path,
        '--directory',
        '/workspace',
        '--server',
        'http://127.0.0.1:49153',
      ]);
      expect(cli.envs.single, {'OPENCODE_PASSWORD': 'pw-orb-1'});
    });
  });

  // ----------------------------------------------------------------------
  // The parent-first ordering (issue #137)

  group('parentsFirst (issue #137)', () {
    late Directory dir;

    setUp(() {
      dir = Directory(joinUnderHome(root.path, 'staged'))..createSync();
    });

    test('a grandchild list orders parent-first, in the service order '
        'otherwise', () {
      final files = {
        'g': _stagedFile(dir, 'g', {
          'info': {'id': 'g', 'parentID': 'c'},
        }),
        'c': _stagedFile(dir, 'c', {
          'info': {'id': 'c', 'parentID': 'p'},
        }),
        'p': _stagedFile(dir, 'p', {
          'info': {'id': 'p'},
        }),
      };
      // The service's list is newest-first: exactly backwards.
      expect(OrbMoveCluster.parentsFirst(['g', 'c', 'p'], files), [
        'p',
        'c',
        'g',
      ]);
    });

    test('a parent outside the staged set does not constrain the order', () {
      final files = {
        'c': _stagedFile(dir, 'c', {
          'info': {'id': 'c', 'parentID': 'not-staged'},
        }),
        'p': _stagedFile(dir, 'p', {
          'info': {'id': 'p'},
        }),
      };
      expect(OrbMoveCluster.parentsFirst(['c', 'p'], files), ['c', 'p']);
    });

    test('a cycle keeps the remaining order', () {
      final files = {
        'a': _stagedFile(dir, 'a', {
          'info': {'id': 'a', 'parentID': 'b'},
        }),
        'b': _stagedFile(dir, 'b', {
          'info': {'id': 'b', 'parentID': 'a'},
        }),
      };
      expect(OrbMoveCluster.parentsFirst(['a', 'b'], files), ['a', 'b']);
    });

    test('an unreadable document carries no ordering constraint', () {
      final unreadable = File(joinUnderHome(dir.path, 'bad.json'))
        ..writeAsStringSync('not json');
      final files = {
        'x': unreadable,
        'p': _stagedFile(dir, 'p', {
          'info': {'id': 'p'},
        }),
      };
      expect(OrbMoveCluster.parentsFirst(['x', 'p'], files), ['x', 'p']);
    });
  });

  // ----------------------------------------------------------------------
  // The document id (issue #144)

  group('exportDocumentId (issue #144)', () {
    test('names the session id the document carries', () {
      expect(
        OrbMoveCluster.exportDocumentId('{"info":{"id":"ses-1"}}'),
        'ses-1',
      );
    });

    test('is null for a document naming none', () {
      expect(OrbMoveCluster.exportDocumentId('{"info":{}}'), isNull);
      expect(OrbMoveCluster.exportDocumentId('{"messages":[]}'), isNull);
      expect(OrbMoveCluster.exportDocumentId('not json'), isNull);
    });
  });

  // ----------------------------------------------------------------------
  // The workspace export (issue #98, spec §3.4)

  group('exportWorkspace (issue #98, spec §3.4)', () {
    late Directory checkout;

    setUp(() {
      checkout = Directory(joinUnderHome(root.path, 'checkout'))..createSync();
    });

    test('a running orb tars in place and is copied out (docker cp)', () async {
      final target = await cluster(containerStatus: 'running')
          .exportWorkspace(_record(state: 'running'), checkout.path);

      final name = hostPathBasename(target);
      expect(target, joinUnderHome(root.path, name));
      expect(name, matches(r'^dev-a1b2c3d4-\d{8}-\d{6}UTC\.tar\.gz$'));
      expect(docker.runArgs, [
        [
          'exec',
          'orb-a1b2c3d4',
          'tar',
          'czf',
          '/tmp/$name',
          '-C',
          '/workspace',
          '.',
        ],
        ['cp', 'orb-a1b2c3d4:/tmp/$name', target],
        ['exec', 'orb-a1b2c3d4', 'rm', '-f', '/tmp/$name'],
      ]);
    });

    test('a stopped orb exports through a throwaway tar container into the '
        'bind-mounted out dir', () async {
      docker.volumeStdout = 'orb-a1b2c3d4-workspace\n';
      docker.imageStdout = 'orb:abc123\n';

      final target = await cluster(containerStatus: 'exited')
          .exportWorkspace(_record(state: 'stopped'), checkout.path);

      final name = hostPathBasename(target);
      expect(target, joinUnderHome(root.path, name));
      expect(docker.runArgs.where((a) => a[0] == 'run').single, [
        'run',
        '--rm',
        '--entrypoint',
        'tar',
        '-v',
        'orb-a1b2c3d4-workspace:/ws',
        '-v',
        '${root.path}:/out',
        'orb:abc123',
        '-czf',
        '/out/$name',
        '-C',
        '/ws',
        '.',
      ]);
    });

    test('an orphan exports on the mechanism base image — resolve-only, '
        'never built (issue #881)', () async {
      var containerRead = false;
      docker.volumeStdout = 'orb-a1b2c3d4-workspace\n';
      final moveCluster = OrbMoveCluster(
        run: docker.run,
        imageBuilder: builder,
        containerState: (String id) async {
          containerRead = true;
          return null;
        },
      );

      final target = await moveCluster.exportWorkspace(
        _record(state: 'orphan'),
        checkout.path,
      );

      final name = hostPathBasename(target);
      expect(target, joinUnderHome(root.path, name));
      // The orphan never reads the container state: it has none.
      expect(containerRead, isFalse);
      expect(
        docker.runArgs.where((a) => a[0] == 'run').single[8],
        builder.expectedTag,
      );
    });

    test('a missing workspace volume refuses (missing_workspace)', () async {
      await expectLater(
        cluster().exportWorkspace(_record(state: 'stopped'), checkout.path),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.missingWorkspace)
              .having(
                (e) => e.message,
                'message',
                'the orb workspace volume is missing — there is nothing to '
                    'export',
              ),
        ),
      );
    });

    test('an unreadable container image refuses (missing_workspace)', () async {
      docker.volumeStdout = 'orb-a1b2c3d4-workspace\n';
      docker.imageExit = 1;

      await expectLater(
        cluster().exportWorkspace(_record(state: 'stopped'), checkout.path),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.missingWorkspace)
              .having(
                (e) => e.message,
                'message',
                'the orb container image cannot be read — the workspace '
                    'cannot be exported',
              ),
        ),
      );
    });

    test('a failed volume probe is a DockerUnavailableError', () async {
      docker.volumeExit = 1;

      await expectLater(
        cluster().exportWorkspace(_record(state: 'stopped'), checkout.path),
        throwsA(isA<DockerUnavailableError>()),
      );
    });

    test(
      'a non-orphan without a container fails closed (the torn read)',
      () async {
        await expectLater(
          cluster(containerStatus: null)
              .exportWorkspace(_record(state: 'stopped'), checkout.path),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'orb-a1b2c3d4 has no container (an orphan)',
            ),
          ),
        );
      },
    );
  });

  // ----------------------------------------------------------------------
  // The export file name (spec §3.4)

  group('exportFileName (spec §3.4)', () {
    test('is deterministic for a given name, id, and instant', () {
      final now = DateTime.utc(2026, 11, 6, 12, 30, 5);
      expect(
        OrbMoveCluster.exportFileName('My Repo', 'abcd1234', now),
        'my-repo-abcd1234-20261106-123005UTC.tar.gz',
      );
      expect(
        OrbMoveCluster.exportFileName('My Repo', 'abcd1234', now),
        OrbMoveCluster.exportFileName('My Repo', 'abcd1234', now),
      );
    });

    test('sanitizes the name part', () {
      final now = DateTime.utc(2026, 1, 2, 3, 4, 5);
      expect(
        OrbMoveCluster.exportFileName('My  Repo!!', 'x1', now),
        'my-repo-x1-20260102-030405UTC.tar.gz',
      );
      expect(
        OrbMoveCluster.exportFileName('..tricky..name..', 'x1', now),
        'tricky..name-x1-20260102-030405UTC.tar.gz',
      );
      expect(
        OrbMoveCluster.exportFileName('!!!', 'x1', now),
        'orb-x1-20260102-030405UTC.tar.gz',
      );
    });
  });
}

/// The move source the endpoint-less tests hand to a host target (never
/// reached: the export/import run through the scripted CLI).
class _UnreachableSource implements OpencodeService {
  const _UnreachableSource();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

final _unreachableSource = _UnreachableSource();
