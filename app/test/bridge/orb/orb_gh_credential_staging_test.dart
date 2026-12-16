// The gh-credential staging module's own test surface (spec #698 candidate 2,
// ticket #701): the host-token staging and the in-container gh proof, tested
// through the module's own seams — the host gh runner ([GhRunner], faked per
// argv), the docker runner (a scripted `docker exec` answer), the marker
// store (the real [FileOrbMarkerStore] over a temp state root), and the
// event publisher (a recorded payload). No new seam: every seam the module
// runs on is an existing one, scripted here directly — the module is the
// unit under test, not the service that delegates to it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository_contract.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/bridge/orb/orb_gh_credential_staging.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/orbs/model/orb_state_machine.dart';

/// The GhRunner seam, scripted by the argv (the `auth status` / `auth token`
/// reads, issues #120/#145).
class _FakeGh {
  final List<List<String>> args = [];
  final Map<String, GitCliResult> results = {};

  GhRunner get run => (List<String> argv) async {
    args.add(List.of(argv));
    return results[argv.join(' ')] ??
        const GitCliResult(exitCode: 0, stdout: '', stderr: '');
  };
}

/// The DockerRunner seam, scripted for the `exec` probe (the in-container
/// `gh api user`, issue #145). Every argv is recorded; the scripted answer
/// [execResult] answers every `exec` (null = an unscripted exec fails — the
/// tokenless-mount shape).
class _FakeDocker {
  final List<List<String>> runArgs = [];
  DockerCliResult? execResult;

  Future<DockerCliResult> run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    if (argv.first == 'exec') {
      return execResult ??
          const DockerCliResult(
            exitCode: 1,
            stdout: '',
            stderr:
                'To get started with GitHub CLI, please run:  gh auth login',
          );
    }
    throw StateError('unexpected docker argv: $argv');
  }
}

/// The payload sink for the failure events (issue #145's boot-log line).
class _RecordingPublisher implements EventPublisher {
  final List<String> payloads = [];

  @override
  void emit(String rawPayload) => payloads.add(rawPayload);
}

void main() {
  group('the gh-credential staging module (issue #120/#145, ticket #701)', () {
    late Directory root;
    late Directory stateRoot;
    late _FakeGh gh;
    late _FakeDocker docker;
    late _RecordingPublisher emit;
    late OrbGhCredentialStaging staging;

    /// The host's gh answers the status probe with one active github.com
    /// login ([login]), and the token read answers [token].
    void hostGh({
      String login = 'dev',
      String token = 'gho_SECRET',
      List<Map<String, Object?>>? hosts,
    }) {
      gh.results['auth status --json hosts'] = GitCliResult(
        exitCode: 0,
        stdout: hosts == null
            ? '{"hosts":{"github.com":[{"state":"success","active":true,'
                  '"host":"github.com","login":"$login",'
                  '"tokenSource":"keyring"}]}}'
            : jsonEncode({
                'hosts': {'github.com': hosts},
              }),
        stderr: '',
      );
      gh.results['auth token --user $login'] = GitCliResult(
        exitCode: 0,
        stdout: '$token\n',
        stderr: '',
      );
    }

    OrbGhCredentialStaging build({
      GhRunner? ghRunner,
      bool noGh = false,
      DockerCliResult? execResult,
      EventPublisher? emitter,
    }) {
      return OrbGhCredentialStaging(
        gh: noGh ? null : (ghRunner ?? gh.run),
        run: docker.run,
        stateRoot: stateRoot,
        markers: FileOrbMarkerStore(stateRoot),
        emit: emitter ?? emit,
      );
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('oc-gh-staging');
      stateRoot = Directory(joinUnderHome(root.path, 'state'))..createSync();
      gh = _FakeGh();
      docker = _FakeDocker();
      emit = _RecordingPublisher();
      staging = build();
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    group('stage (issue #120, spec §4)', () {
      test('stages the host token as a container-local gh config and clears '
          'the stale markers', () async {
        hostGh();
        // A stale push-failed verdict from before the stage: a passing
        // stage clears it (the next push re-proves it).
        File(joinUnderHome(stateRoot.path, 'a1/push-failed'))
          ..createSync(recursive: true)
          ..writeAsStringSync('git push origin HEAD failed\n');

        final staged = await staging.stage('a1');

        expect(staged, isTrue);
        final hosts = File(joinUnderHome(stateRoot.path, 'a1/gh/hosts.yml'));
        expect(hosts.existsSync(), isTrue);
        expect(
          hosts.readAsStringSync(),
          allOf([
            contains('github.com:'),
            contains('oauth_token: gho_SECRET'),
            contains('user: dev'),
          ]),
        );
        expect(
          File(joinUnderHome(stateRoot.path, 'a1/push-failed')).existsSync(),
          isFalse,
          reason: 'a passing stage clears the stale push-failed verdict',
        );
        expect(gh.args.map((a) => a.join(' ')), [
          'auth status --json hosts',
          'auth token --user dev',
        ]);
        expect(emit.payloads, isEmpty);
      });

      test('a host without gh stages nothing and blames no credentials '
          '(issue #145)', () async {
        final stager = build(noGh: true);

        expect(await stager.stage('a1'), isFalse);
        expect(
          Directory(joinUnderHome(stateRoot.path, 'a1/gh')).existsSync(),
          isFalse,
        );
        expect(
          File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed')).existsSync(),
          isFalse,
          reason: 'no gh on PATH is not a credential failure',
        );
      });

      test('a dead token read records the cause and stages nothing '
          '(issue #145)', () async {
        hostGh();
        gh.results['auth token --user dev'] = const GitCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'The token in default is invalid.',
        );

        expect(await staging.stage('a1'), isFalse);
        expect(
          Directory(joinUnderHome(stateRoot.path, 'a1/gh')).existsSync(),
          isFalse,
        );
        final marker = File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed'));
        expect(marker.existsSync(), isTrue);
        expect(
          marker.readAsStringSync(),
          contains('The token in default is invalid.'),
        );
        // The cause also rides the boot-log stream (issue #145).
        expect(
          emit.payloads.single,
          contains('[orb] gh auth: The token in default is invalid.'),
        );
      });

      test('a logged-out host (no github.com entry) is named, not silent '
          '(issue #145)', () async {
        gh.results['auth status --json hosts'] = const GitCliResult(
          exitCode: 0,
          stdout: '{"hosts":{}}',
          stderr: '',
        );

        expect(await staging.stage('a1'), isFalse);
        final marker = File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed'));
        expect(marker.existsSync(), isTrue);
        expect(
          marker.readAsStringSync(),
          contains('no github.com login on the host'),
        );
      });

      test('a multi-credential keyring stages the ACTIVE login\'s token, not '
          'the first entry\'s (issue #145)', () async {
        hostGh(
          hosts: [
            {'state': 'success', 'active': false, 'login': 'stale'},
            {'state': 'success', 'active': true, 'login': 'dev'},
            {'state': 'success', 'active': false, 'login': 'older'},
          ],
        );

        expect(await staging.stage('a1'), isTrue);
        final hosts = await File(
          joinUnderHome(stateRoot.path, 'a1/gh/hosts.yml'),
        ).readAsString();
        expect(hosts, contains('oauth_token: gho_SECRET'));
        expect(hosts, contains('user: dev'));
        expect(
          gh.args.map((a) => a.join(' ')),
          contains('auth token --user dev'),
          reason: 'the token read is scoped to the ACTIVE login',
        );
      });

      test('a token read that is not a plain scalar stages nothing (the '
          'staged file is YAML the container reads)', () async {
        hostGh(token: 'not a token');

        expect(await staging.stage('a1'), isFalse);
        expect(
          Directory(joinUnderHome(stateRoot.path, 'a1/gh')).existsSync(),
          isFalse,
        );
        final marker = File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed'));
        expect(marker.existsSync(), isTrue);
        expect(
          marker.readAsStringSync(),
          contains('the host gh token read back is not a token'),
        );
      });
    });

    group('verify (issue #145, spec §4)', () {
      test(
        'nothing staged: the probe is skipped and no marker is written',
        () async {
          final result = await staging.verify('a1', 'orb-a1');

          expect(result.ok, isTrue);
          expect(result.cause, isNull);
          expect(docker.runArgs, isEmpty);
        },
      );

      test('a staged config is probed in-container with GH_CONFIG_DIR passed '
          'explicitly (docker exec does not inherit the entrypoint export)', () async {
        hostGh();
        await staging.stage('a1');
        docker.execResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'dev\n',
          stderr: '',
        );

        final result = await staging.verify('a1', 'orb-a1');

        expect(result.ok, isTrue);
        expect(
          docker.runArgs.single.join(' '),
          contains(
            '-e GH_CONFIG_DIR=${OrbGhCredentialStaging.inContainerGhConfigDir}',
          ),
        );
        expect(docker.runArgs.single.join(' '), contains('gh api user'));
        expect(docker.runArgs.single.join(' '), contains('orb-a1'));
      });

      test('a refusal inside the orb is recorded with its cause and does '
          'not throw (the boot is never failed by the check)', () async {
        hostGh();
        await staging.stage('a1');
        docker.execResult = const DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'HTTP 401: Bad credentials (https://api.github.com/user)\n',
        );

        final result = await staging.verify('a1', 'orb-a1');

        expect(result.ok, isFalse);
        expect(result.cause, contains('HTTP 401: Bad credentials'));
        expect(
          File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed'))
              .readAsStringSync(),
          contains('HTTP 401: Bad credentials'),
        );
      });

      test('a passing probe clears a stale gh-auth-failed marker', () async {
        hostGh();
        await staging.stage('a1');
        File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed'))
            .writeAsStringSync('stale cause\n');
        docker.execResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'dev\n',
          stderr: '',
        );

        final result = await staging.verify('a1', 'orb-a1');

        expect(result.ok, isTrue);
        expect(
          File(joinUnderHome(stateRoot.path, 'a1/gh-auth-failed')).existsSync(),
          isFalse,
        );
      });
    });
  });
}
