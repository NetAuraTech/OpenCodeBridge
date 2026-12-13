// The orb domain's project→checkout / repo resolver module (spec #617
// finding F5, issue #623): the one copy of the project-list rule the root's
// construction, the orb HTTP create, and the task module read. These tests
// drive the module with a fake sessions contract (the default degrading
// implementation and the raw read) and a fake git runner (the PR-badge
// derivation).
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/orb/orb_project_resolver.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository_contract.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

const _one = OpencodeProject(id: 'p1', name: 'one', canonical: '/proj/one');
const _two = OpencodeProject(id: 'p2', name: 'two', canonical: '/proj/two');

/// The scripted sessions contract: `projects()` answers the scripted list or
/// throws the scripted error. Nothing else is reached.
class _FakeBackend implements SessionsRepositoryContract {
  _FakeBackend(this._service);

  final OpencodeService _service;

  @override
  OpencodeService get service => _service;

  @override
  Future<List<Session>> list() async => const [];

  @override
  Future<SessionDetail> detailWithActive(String id) async =>
      throw UnimplementedError('not reached');
}

/// The scripted opencode service seam: `projects()` answers the scripted
/// list or throws the scripted error.
class _FakeOpencode extends OpencodeService {
  List<OpencodeProject> projectsResult = const [];
  Object? projectsError;
  int projectsCalls = 0;

  @override
  Future<List<OpencodeProject>> projects() async {
    projectsCalls++;
    final error = projectsError;
    if (error != null) throw error;
    return projectsResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The scripted git runner: records the argv and the working directory,
/// answers the scripted result (or throws the scripted error).
class _FakeGit {
  List<List<String>> calls = [];
  List<String?> workdirs = [];
  GitCliResult result = const GitCliResult(
    exitCode: 0,
    stdout: 'git@github.com:acme/app.git',
    stderr: '',
  );
  Object? error;

  Future<GitCliResult> call(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    calls.add(argv);
    workdirs.add(workingDirectory);
    final thrown = error;
    if (thrown != null) throw thrown;
    return result;
  }
}

void main() {
  group('projectListOf (the degrading read)', () {
    test('reads the project list through the sessions contract', () async {
      final service = _FakeOpencode()..projectsResult = const [_one, _two];
      final backend = _FakeBackend(service);

      final projects = await projectListOf(() => backend);

      expect(projects, const [_one, _two]);
      expect(service.projectsCalls, 1);
    });

    test('a null backend answers the empty list (no read at all)', () async {
      final service = _FakeOpencode()..projectsResult = const [_one];

      expect(await projectListOf(() => null), isEmpty);
      expect(service.projectsCalls, 0);
    });

    test('a failed read degrades to the empty list, never a throw', () async {
      final service = _FakeOpencode()
        ..projectsError = const OpencodeServiceError(500, 'boom');

      expect(await projectListOf(() => _FakeBackend(service)), isEmpty);
    });

    test(
      'the backend getter is read per invocation (the lazy re-arm shape)',
      () async {
        final service = _FakeOpencode()..projectsResult = const [_one];
        SessionsRepositoryContract? backend;
        final read = projectListOf(() => backend);
        // The getter is read when [projectListOf] is called (the call reads
        // the current backend, not one pinned earlier).
        expect(await read, isEmpty, reason: 'no backend at the call');
        backend = _FakeBackend(service);
        expect(await projectListOf(() => backend), const [_one]);
      },
    );
  });

  group('projectById', () {
    test('finds the row carrying the id', () async {
      final service = _FakeOpencode()..projectsResult = const [_one, _two];

      expect(await projectById(() => _FakeBackend(service), 'p2'), _two);
    });

    test('an unknown id is null', () async {
      final service = _FakeOpencode()..projectsResult = const [_one];

      expect(await projectById(() => _FakeBackend(service), 'nope'), isNull);
    });

    test('an unreadable list is null (the degraded read)', () async {
      final service = _FakeOpencode()
        ..projectsError = const OpencodeServiceError(500, 'boom');

      expect(await projectById(() => _FakeBackend(service), 'p1'), isNull);
    });
  });

  group('projectRow (the raw read)', () {
    test('finds the row carrying the id', () async {
      final service = _FakeOpencode()..projectsResult = const [_one, _two];

      expect(await projectRow(_FakeBackend(service), 'p1'), _one);
    });

    test('an unknown id is null', () async {
      final service = _FakeOpencode()..projectsResult = const [_one];

      expect(await projectRow(_FakeBackend(service), 'nope'), isNull);
    });

    test('a null backend is null (no read)', () async {
      expect(await projectRow(null, 'p1'), isNull);
    });

    test('a service error propagates (the caller maps it)', () async {
      final service = _FakeOpencode()
        ..projectsError = const OpencodeServiceError(502, 'down');

      expect(
        () => projectRow(_FakeBackend(service), 'p1'),
        throwsA(isA<OpencodeServiceError>()),
      );
    });
  });

  group('checkoutOf (the project→checkout rule)', () {
    test('answers the project canonical directory', () async {
      final service = _FakeOpencode()..projectsResult = const [_one, _two];

      expect(await checkoutOf(() => _FakeBackend(service), 'p1'), '/proj/one');
    });

    test(
      'an unknown project, an unreadable list, a null backend: null',
      () async {
        final down = _FakeOpencode()
          ..projectsError = const OpencodeServiceError(500, 'boom');
        expect(
          await checkoutOf(() => _FakeBackend(down), 'p1'),
          isNull,
          reason: 'the project list is unreadable',
        );
        expect(await checkoutOf(() => null, 'p1'), isNull);
        expect(
          await checkoutOf(() => _FakeBackend(_FakeOpencode()), 'p1'),
          isNull,
          reason: 'no project carries the id',
        );
      },
    );
  });

  group('checkoutResolver (the OrbService.checkoutFor seam)', () {
    test('hands the orb service the same rule', () async {
      final service = _FakeOpencode()..projectsResult = const [_one];
      final resolve = checkoutResolver(() => _FakeBackend(service));

      expect(await resolve('p1'), '/proj/one');
      expect(await resolve('nope'), isNull);
    });
  });

  group('githubRepoOf (the PR-badge derivation)', () {
    test(
      'reads the origin remote from the project checkout and parses it',
      () async {
        final service = _FakeOpencode()..projectsResult = const [_one];
        final git = _FakeGit();

        final repo = await githubRepoOf(
          () => _FakeBackend(service),
          git.call,
          'p1',
        );

        expect(repo, 'acme/app');
        expect(git.calls, [
          ['remote', 'get-url', 'origin'],
        ]);
        expect(git.workdirs, ['/proj/one']);
      },
    );

    test('every absence degrades to null, never a throw', () async {
      // No project carries the id.
      final noProject = _FakeOpencode();
      expect(
        await githubRepoOf(
          () => _FakeBackend(noProject),
          _FakeGit().call,
          'p1',
        ),
        isNull,
      );
      // The project list is unreadable.
      final down = _FakeOpencode()
        ..projectsError = const OpencodeServiceError(500, 'boom');
      expect(
        await githubRepoOf(() => _FakeBackend(down), _FakeGit().call, 'p1'),
        isNull,
      );
      // The remote probe exits non-zero (no origin remote).
      final noRemote = _FakeOpencode()..projectsResult = const [_one];
      final failing = _FakeGit()
        ..result = const GitCliResult(exitCode: 2, stdout: '', stderr: 'nope');
      expect(
        await githubRepoOf(() => _FakeBackend(noRemote), failing.call, 'p1'),
        isNull,
      );
      // The checkout is gone from the host (the git CLI throws).
      final gone = _FakeOpencode()..projectsResult = const [_one];
      final throwing = _FakeGit()..error = StateError('no such directory');
      expect(
        await githubRepoOf(() => _FakeBackend(gone), throwing.call, 'p1'),
        isNull,
      );
      // The url is not a GitHub remote.
      final gitlab = _FakeOpencode()..projectsResult = const [_one];
      final notGithub = _FakeGit()
        ..result = const GitCliResult(
          exitCode: 0,
          stdout: 'https://gitlab.com/acme/app.git',
          stderr: '',
        );
      expect(
        await githubRepoOf(() => _FakeBackend(gitlab), notGithub.call, 'p1'),
        isNull,
      );
      // A null backend.
      expect(await githubRepoOf(() => null, _FakeGit().call, 'p1'), isNull);
    });
  });

  group('repoResolver (the OrbService.repoFor seam)', () {
    test('hands the orb service the same derivation', () async {
      final service = _FakeOpencode()..projectsResult = const [_one];
      final git = _FakeGit();
      final resolve = repoResolver(() => _FakeBackend(service), git.call);

      expect(await resolve('p1'), 'acme/app');
      expect(await resolve('nope'), isNull);
    });
  });

  test(
    'the module keeps the OrbService.githubRepo parsing it delegates to',
    () {
      // The derivation delegates to the service's own parser (the four GitHub
      // remote forms); pinned here so a change of one shows up as a change of
      // the other.
      expect(
        OrbService.githubRepo('https://github.com/acme/app.git'),
        'acme/app',
      );
      expect(OrbService.githubRepo('git@github.com:acme/app'), 'acme/app');
      expect(OrbService.githubRepo('not-a-remote'), isNull);
    },
  );
}
