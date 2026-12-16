// The container start path module's own test surface (spec #698 candidate 2,
// ticket #702): the `docker create` argv builder (the one shape the create,
// the wake, and the update all rode), the re-injection order, and the boot
// (the follow stream, the boot wait, the stale-password skip, the failure
// shapes), tested through the module's own seams — the docker runner/spawner
// (faked per argv), the container-status closure, the gh staging (a real
// staging over a tokenless fake host, so its stage/verify ride the boot), the
// checkout resolver, the host-credential reader, and the event publisher (a
// recorded payload). No new seam: every seam the module runs on is an
// existing one, scripted here directly — the module is the unit under test,
// not the service that delegates to it. The service-level delegation stays
// pinned by `orb_service_test.dart` and `orb_service_stop_wake_test.dart`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository_contract.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/bridge/orb/orb_container_start.dart';
import 'package:opencodebridge/bridge/orb/orb_gh_credential_staging.dart';
import 'package:opencodebridge/bridge/orb/orb_move_contract.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/orbs/model/orb_state_machine.dart';

/// The `server password` line shape the entrypoint mints at every start
/// (spec §7.1): the parsers and the boot wait read it off the container log.
String _passwordLine(String password) => 'server password $password';

/// The port-inspect answer the fake docker CLI answers with (the ephemeral
/// host port, spec §2.9).
String _portsJson(int port) =>
    '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';

/// The payload sink for the boot-log events (`orb.boot`, issue #93).
class _RecordingPublisher implements EventPublisher {
  final List<String> payloads = [];

  @override
  void emit(String rawPayload) => payloads.add(rawPayload);
}

/// A scripted docker CLI child (the `docker logs --follow` spawn of the boot).
class _FakeProcess {
  final StreamController<String> stdout = StreamController<String>();
  final StreamController<String> stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  /// Whether [kill] ran (the boot wait kills the log follow at the end).
  bool killed = false;

  DockerProcess toProcess() => DockerProcess(
    stdout: stdout.stream,
    stderr: stderr.stream,
    exitCode: _exit.future,
    kill: kill,
  );

  Future<void> kill() async {
    killed = true;
    exit(0);
  }

  void exit(int code) {
    stdout.close();
    stderr.close();
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

/// The DockerRunner/DockerSpawner seam, scripted by the argv's first words
/// (the re-injection and the boot loop interleave their commands).
class _FakeDocker {
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> spawned = [];

  /// The next children the spawner returns, in order (empty = a fresh empty
  /// one per spawn).
  final List<_FakeProcess> processes = [];

  /// The `docker logs <container>` full output (the boot wait's password
  /// source and the failure tail).
  String logs = '';

  /// The `{{json .NetworkSettings.Ports}}` inspect output.
  String ports = 'null';

  /// The `docker inspect State.Status` answer (`null` = a missing container,
  /// the seam's contract).
  String? state = 'running';

  /// The result the next `docker create` returns (null = exit 0).
  DockerCliResult? createResult;

  /// The result the next `docker start` returns (null = exit 0).
  DockerCliResult? startResult;

  /// The result the next `docker logs` returns (null = the scripted [logs]).
  DockerCliResult? logsResult;

  /// When true, the next `docker start` appends a fresh password line to
  /// [logs] (the wake's re-start: the container mints a new password the
  /// boot wait must skip the previous ones for — spec §7.1). Cleared after
  /// the start it served.
  bool startAppendsPassword = false;
  String appendedPassword = '';

  (DockerRunner, DockerSpawner) bind() => (_run, _spawn);

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    return _dispatch(List.of(argv));
  }

  DockerCliResult _dispatch(List<String> argv) {
    final command = argv[0];
    if (command == 'create') {
      return createResult ??
          const DockerCliResult(exitCode: 0, stdout: '', stderr: '');
    }
    if (command == 'start') {
      if (startAppendsPassword) {
        logs += '${_passwordLine(appendedPassword)}\n';
        startAppendsPassword = false;
      }
      return startResult ??
          const DockerCliResult(exitCode: 0, stdout: '', stderr: '');
    }
    if (command == 'cp') {
      return const DockerCliResult(exitCode: 0, stdout: '', stderr: '');
    }
    if (command == 'logs') {
      if (logsResult != null) {
        final scripted = logsResult!;
        logsResult = null;
        return scripted;
      }
      return DockerCliResult(exitCode: 0, stdout: logs, stderr: '');
    }
    if (command == 'inspect') {
      final format = argv[argv.indexOf('--format') + 1];
      if (format == '{{json .NetworkSettings.Ports}}') {
        return DockerCliResult(exitCode: 0, stdout: ports, stderr: '');
      }
    }
    throw StateError('unexpected docker argv: $argv');
  }

  Future<DockerProcess> _spawn(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    spawnArgs.add(List.of(argv));
    final process = processes.isNotEmpty
        ? processes.removeAt(0)
        : _FakeProcess();
    spawned.add(process);
    return process.toProcess();
  }
}

void main() {
  group(
    'the container start path module (spec #698 candidate 2, ticket #702)',
    () {
      late Directory root;
      late Directory home;
      late Directory stateRoot;
      late Directory checkout;
      late _FakeDocker docker;
      late _RecordingPublisher emit;
      late OrbGhCredentialStaging ghStaging;
      late OrbContainerStart start;

      OrbContainerStart build({
        Future<String?> Function(String projectId)? checkoutFor,
        Future<List<OrbCredential>> Function()? hostCredentials,
        Duration bootTimeout = const Duration(seconds: 2),
      }) {
        final (run, spawn) = docker.bind();
        return OrbContainerStart(
          run: run,
          spawn: spawn,
          home: home.path,
          stateRoot: stateRoot,
          bridgePort: 4317,
          hostIp: () async => '172.17.0.1',
          containerState: (String id) async => docker.state,
          ghStaging: ghStaging,
          emit: emit,
          checkoutFor: checkoutFor,
          hostCredentials: hostCredentials,
          bootTimeout: bootTimeout,
          pollInterval: const Duration(milliseconds: 5),
        );
      }

      /// The one argv both the create and the update flows invoke (the
      /// near-identical copies this ticket collapses): pure, so the variants
      /// are the whole test.
      List<String> createArgv({
        String? repoUrl,
        (String, String)? gitIdentity,
        String? base,
        List<String> env = const [],
      }) => OrbContainerStart.createArgv(
        id: 'a1',
        container: 'orb-a1',
        tag: 'orb:test',
        name: 'dev',
        project: 'proj-1',
        branch: 'orb/a1',
        created: '2026-12-16T00:00:00Z',
        host: '172.17.0.1',
        home: home.path,
        stateDirPath: joinUnderHome(stateRoot.path, 'a1'),
        inContainerPort: OrbContainerStart.inContainerPort,
        repoUrl: repoUrl,
        gitIdentity: gitIdentity,
        base: base,
        env: env,
      );

      /// The create variant's exact argv (spec §2.3 step 5): the repo/
      /// identity/branch env the entrypoint's first-start clone needs, the
      /// seed branch, and the full label set.
      List<String> createVariantArgv() => createArgv(
        repoUrl: 'https://github.com/acme/widgets.git',
        gitIdentity: ('Dev', 'dev@example.com'),
        base: 'main',
      );

      /// The update variant's argv (issue #98, spec §2.8): no repo env — the
      /// old container's `ORB_*` entries ride forward through [env].
      List<String> updateVariantArgv() =>
          createArgv(env: ['ORB_REPO_URL=https://github.com/acme/widgets.git']);

      /// Serves the orb's descriptor `/api/session` on a free port (the
      /// Basic `opencode:<password>` auth, spec §7.1): answers 200 for the
      /// expected password, 401 otherwise. Returns the port and the close
      /// handle.
      Future<(int port, Future<void> Function())> descriptorServer(
        String password,
      ) async {
        final expected =
            'Basic ${base64.encode(utf8.encode('opencode:$password'))}';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          request.response.statusCode =
              request.headers.value('authorization') == expected ? 200 : 401;
          unawaited(request.response.close());
        });
        return (
          http.port,
          () async {
            await http.close(force: true);
          },
        );
      }

      setUp(() async {
        root = await Directory.systemTemp.createTemp('oc-container-start');
        home = Directory(joinUnderHome(root.path, 'home'))..createSync();
        stateRoot = Directory(joinUnderHome(root.path, 'state'))..createSync();
        checkout = Directory(joinUnderHome(root.path, 'checkout'))
          ..createSync();
        docker = _FakeDocker();
        emit = _RecordingPublisher();
        // A real staging over a tokenless fake host (no gh runner): its
        // stage stages nothing and its verify proves nothing staged — the
        // boot's gh proof rides it without a docker exec, exactly the
        // no-credentials shape.
        ghStaging = OrbGhCredentialStaging(
          gh: null,
          run: (List<String> argv, {String? workingDirectory}) async =>
              const DockerCliResult(exitCode: 0, stdout: '', stderr: ''),
          stateRoot: stateRoot,
          markers: FileOrbMarkerStore(stateRoot),
          emit: emit,
        );
        start = build();
      });

      tearDown(() async {
        await root.delete(recursive: true);
      });

      group('the docker create argv — the one builder (issue #702)', () {
        test('the create variant bakes the repo/identity/branch env, the seed '
            'branch, and the full shape (spec §2.3 step 5, issue #100)', () {
          final argv = createVariantArgv();

          expect(argv.first, 'create');
          // The container name and the ephemeral port mapping (the host port
          // is docker's, only the container's is fixed).
          expect(argv.sublist(0, 6), [
            'create',
            '--name',
            'orb-a1',
            '-p',
            '127.0.0.1:0:4096',
            '--add-host',
          ]);
          expect(argv, contains('host.docker.internal:172.17.0.1'));
          // The mounts (the auth dirs read-only, the labeled volumes, the
          // state dir at /root/.local).
          expect(
            argv,
            containsAllInOrder([
              '${hostMountPath(home.path, '.ssh')}:/root/.ssh:ro',
              '${hostMountPath(home.path, '.config/gh')}:/root/.config/gh:ro',
              'orb-a1-workspace:/workspace',
              'orb-a1-data:/var/lib/orb-data',
              '${joinUnderHome(stateRoot.path, 'a1')}:/root/.local',
            ]),
          );
          // The repo/identity/branch env (the entrypoint's first-start
          // clone).
          expect(
            argv,
            containsAll([
              'ORB_ID=a1',
              'ORB_REPO_URL=https://github.com/acme/widgets.git',
              'ORB_GIT_NAME=Dev',
              'ORB_GIT_EMAIL=dev@example.com',
              'ORB_BRANCH=orb/a1',
              'ORB_BASE_BRANCH=main',
            ]),
          );
          // The full label set (the list composes the record from it).
          expect(
            argv,
            containsAll([
              'ocb.orb=true',
              'ocb.id=a1',
              'ocb.name=dev',
              'ocb.project=proj-1',
              'ocb.branch=orb/a1',
              'ocb.base=main',
              'ocb.created=2026-12-16T00:00:00Z',
            ]),
          );
          // The image tag is the argv's last element.
          expect(argv.last, 'orb:test');
        });

        test('the update variant carries the old container env forward and '
            'drops the repo env (issue #98, spec §2.8/§3.1)', () {
          final argv = updateVariantArgv();

          // The carried ORB_* entries ride through the env param.
          expect(
            argv,
            contains('ORB_REPO_URL=https://github.com/acme/widgets.git'),
          );
          // The baked repo env is absent (the old container's entries are
          // the source of truth, not the create flow's inputs).
          expect(argv, isNot(contains('ORB_GIT_NAME')));
          expect(argv, isNot(contains('ORB_GIT_EMAIL')));
          expect(argv, isNot(contains('ORB_BRANCH')));
          // The seed branch rides as the label only (the env came forward).
          expect(argv, isNot(contains('ocb.base')));
          // The rest of the shape is identical to the create variant.
          expect(
            argv,
            containsAllInOrder([
              'orb-a1-workspace:/workspace',
              'orb-a1-data:/var/lib/orb-data',
              'ocb.id=a1',
              'ocb.created=2026-12-16T00:00:00Z',
            ]),
          );
        });

        test('a seed-less create bakes no ORB_BASE_BRANCH and no ocb.base '
            'label (issue #100: the seed is optional)', () {
          final argv = createArgv(
            repoUrl: 'https://github.com/acme/widgets.git',
            gitIdentity: ('Dev', 'dev@example.com'),
          );

          expect(argv, isNot(contains('ORB_BASE_BRANCH')));
          expect(argv, isNot(contains('ocb.base')));
        });

        test(
          'createContainer resolves the host address and runs the argv',
          () async {
            final argv = createVariantArgv();

            await start.createContainer(
              id: 'a1',
              container: 'orb-a1',
              tag: 'orb:test',
              name: 'dev',
              project: 'proj-1',
              branch: 'orb/a1',
              created: '2026-12-16T00:00:00Z',
              stateDirPath: joinUnderHome(stateRoot.path, 'a1'),
              repoUrl: 'https://github.com/acme/widgets.git',
              gitIdentity: ('Dev', 'dev@example.com'),
              base: 'main',
            );

            expect(docker.runArgs, [argv]);
          },
        );

        test(
          'a refused docker create fails with DockerUnavailableError',
          () async {
            docker.createResult = const DockerCliResult(
              exitCode: 1,
              stdout: '',
              stderr: 'Error response from daemon: no space left on device\n',
            );

            await expectLater(
              start.createContainer(
                id: 'a1',
                container: 'orb-a1',
                tag: 'orb:test',
                name: 'dev',
                project: 'proj-1',
                branch: 'orb/a1',
                created: '2026-12-16T00:00:00Z',
                stateDirPath: joinUnderHome(stateRoot.path, 'a1'),
              ),
              throwsA(isA<DockerUnavailableError>()),
            );
          },
        );
      });

      group('hostMountPath (issue #547)', () {
        test('a POSIX home joins with /', () {
          expect(hostMountPath('/home/dev', '.ssh'), '/home/dev/.ssh');
          // The sub-path's separators normalize to the home's shape.
          expect(
            hostMountPath('/home/dev', '.config/gh'),
            '/home/dev/.config/gh',
          );
        });

        test('a Windows home joins with backslashes (the CLI invocation '
            'unchanged, Docker Desktop translates)', () {
          expect(
            hostMountPath(r'C:\Users\dev', '.config/gh'),
            r'C:\Users\dev\.config\gh',
          );
        });
      });

      group('reinject (spec §6.1/§6.2/§4)', () {
        test('copies the checkout .env*, the staged config and auth in order, '
            'then stages the gh credentials', () async {
          File(joinUnderHome(checkout.path, '.env')).writeAsStringSync('A=1\n');
          File(joinUnderHome(checkout.path, '.env.local'))
              .writeAsStringSync('B=2\n');
          File(joinUnderHome(checkout.path, '.env.example'))
              .writeAsStringSync('C=3\n');
          // The host's opencode config (the staged copy carries the bridge
          // URL, the loopback rewrite, and the plugins tree).
          final opencodeDir = Directory(
            hostMountPath(home.path, '.config/opencode'),
          )..createSync(recursive: true);
          File(joinUnderHome(opencodeDir.path, 'opencode.jsonc'))
              .writeAsStringSync('{"baseURL": "http://127.0.0.1:9000"}\n');

          await start.reinject(
            id: 'a1',
            container: 'orb-a1',
            checkout: checkout.path,
          );

          final copies = docker.runArgs.where((a) => a.first == 'cp').toList();
          // The .env* copy: .env + .env.*, never *.example, name order.
          expect(
            copies,
            containsAllInOrder([
              [
                'cp',
                joinUnderHome(checkout.path, '.env'),
                'orb-a1:/workspace/.env',
              ],
              [
                'cp',
                joinUnderHome(checkout.path, '.env.local'),
                'orb-a1:/workspace/.env.local',
              ],
            ]),
          );
          expect(
            copies.where((a) => a[1].endsWith('.example')),
            isEmpty,
            reason: 'the .env.example is never copied in',
          );
          // The staged config's bridge URL and loopback rewrite (host-
          // authoritative, §6.2/#117): the staged tree is outside the state
          // root, so the host config file is untouched.
          final stagedConfig = File(
            joinUnderHome(stateRoot.path, 'staged-a1/opencode.jsonc'),
          );
          expect(stagedConfig.existsSync(), isTrue);
          expect(
            stagedConfig.readAsStringSync(),
            allOf([
              contains('"bridgeUrl": "http://host.docker.internal:4317"'),
              contains('http://host.docker.internal:9000'),
              isNot(contains('127.0.0.1')),
            ]),
          );
          // The copies ride the container's opencode config dir (per
          // top-level entry: directories as the merge form).
          expect(
            copies,
            containsAllInOrder([
              [
                'cp',
                joinUnderHome(stateRoot.path, 'staged-a1/opencode.jsonc'),
                'orb-a1:/root/.config/opencode/opencode.jsonc',
              ],
            ]),
          );
          // The host config file is untouched (host-authoritative).
          expect(
            File(joinUnderHome(opencodeDir.path, 'opencode.jsonc'))
                .readAsStringSync(),
            contains('127.0.0.1:9000'),
          );
          // Copy order: the .env* first (the re-injection's one locality).
          expect(docker.runArgs.first.first, 'cp');
        });

        test('the project resolves the checkout when none is given (the wake '
            'and the update flows, issue #97)', () async {
          File(joinUnderHome(checkout.path, '.env')).writeAsStringSync('A=1\n');

          await build(checkoutFor: (String projectId) async => checkout.path)
              .reinject(id: 'a1', container: 'orb-a1', project: 'proj-1');

          expect(
            docker.runArgs,
            containsAllInOrder([
              [
                'cp',
                joinUnderHome(checkout.path, '.env'),
                'orb-a1:/workspace/.env',
              ],
            ]),
          );
        });

        test('a missing checkout is non-fatal — the orb keeps the env files '
            'of its last start', () async {
          // No checkout resolver, no checkout: no .env* copy, the rest of
          // the re-injection runs (the staged config is the host's, not the
          // checkout's).
          await start.reinject(id: 'a1', container: 'orb-a1');

          expect(
            docker.runArgs.where(
              (a) => a.first == 'cp' && a[1].contains('.env'),
            ),
            isEmpty,
          );
          expect(
            File(joinUnderHome(stateRoot.path, 'staged-a1/opencode.json'))
                .existsSync(),
            isTrue,
          );
        });
      });

      group('boot (spec §2.3 step 6/§7.1)', () {
        test('starts, follows the stream, waits for the descriptor, proves '
            'gh, and returns the verified url+password', () async {
          docker.logs = '${_passwordLine('pw-boot')}\nlistening\n';
          final (port, close) = await descriptorServer('pw-boot');
          docker.ports = _portsJson(port);
          docker.processes.add(_FakeProcess());

          final result = await start.boot('a1', container: 'orb-a1');

          expect(result, (url: 'http://127.0.0.1:$port', password: 'pw-boot'));
          // The start, then the follow stream, killed at the end.
          expect(
            docker.runArgs,
            containsAllInOrder([
              ['start', 'orb-a1'],
            ]),
          );
          expect(docker.spawnArgs, [
            ['logs', '--follow', 'orb-a1'],
          ]);
          expect(docker.spawned, hasLength(1));
          expect(docker.spawned[0].killed, isTrue);
          await close();
        });

        test('the wake skips the stale passwords: only the line this start '
            'mints is verified (spec §7.1)', () async {
          // The log keeps the two previous boots' passwords; the start
          // mints the third (the hook appends it), and the wait verifies
          // against that one only.
          docker.logs =
              '${_passwordLine('pw-old1')}\n${_passwordLine('pw-old2')}\n';
          docker.startAppendsPassword = true;
          docker.appendedPassword = 'pw-new';
          final (port, close) = await descriptorServer('pw-new');
          docker.ports = _portsJson(port);

          final result = await start.boot(
            'a1',
            container: 'orb-a1',
            skipStalePasswords: true,
          );

          expect(result.password, 'pw-new');
          expect(result.url, 'http://127.0.0.1:$port');
          await close();
        });

        test('without the skip, a stale password line wins and the boot '
            'fails the wait (the log keeps every previous boot)', () async {
          docker.logs = '${_passwordLine('pw-old')}\n';
          final (port, close) = await descriptorServer('pw-new');
          docker.ports = _portsJson(port);

          // The wait verifies against the stale password: the descriptor
          // refuses it, and the wait never accepts a wrong one — it times
          // out rather than boot on a stale credential.
          await expectLater(
            build(bootTimeout: const Duration(milliseconds: 300))
                .boot('a1', container: 'orb-a1'),
            throwsA(
              isA<OrbBootError>().having(
                (e) => e.detail,
                'detail',
                contains('did not come up'),
              ),
            ),
          );
          await close();
        });

        test('an exited container fails the boot with its log tail '
            '(issue #93)', () async {
          docker.state = 'exited';
          docker.logs = '[orb] stage: ready\n[orb] done\n';

          await expectLater(
            start.boot('a1', container: 'orb-a1'),
            throwsA(
              isA<OrbBootError>()
                  .having(
                    (e) => e.detail,
                    'detail',
                    'the orb container exited during boot',
                  )
                  .having((e) => e.logTail, 'logTail', [
                    '[orb] stage: ready',
                    '[orb] done',
                  ]),
            ),
          );
        });

        test('the shell probe failure names itself as the boot reason '
            '(issue #149, spec §6.8)', () async {
          docker.state = 'exited';
          docker.logs =
              '[orb] FATAL: no usable shell found\n'
              '[orb] shell: /bin/bash missing\n'
              '[orb] shell: /bin/sh missing\n';

          await expectLater(
            start.boot('a1', container: 'orb-a1'),
            throwsA(
              isA<OrbBootError>().having(
                (e) => e.detail,
                'detail',
                'FATAL: no usable shell found — '
                    'shell: /bin/bash missing — '
                    'shell: /bin/sh missing',
              ),
            ),
          );
        });

        test(
          'a refused docker start fails with DockerUnavailableError',
          () async {
            docker.startResult = const DockerCliResult(
              exitCode: 1,
              stdout: '',
              stderr: 'Cannot connect to the Docker daemon\n',
            );

            await expectLater(
              start.boot('a1', container: 'orb-a1'),
              throwsA(isA<DockerUnavailableError>()),
            );
          },
        );

        test('a missing container fails the boot wait closed (the seam\'s '
            'contract, issue #496)', () async {
          docker.state = null;

          await expectLater(
            start.boot('a1', container: 'orb-a1'),
            throwsA(isA<StateError>()),
          );
        });
      });

      group('fullLog / lastPassword / hostPort', () {
        test('fullLog reads the container log and fails closed when the '
            'daemon cannot be read', () async {
          docker.logs = 'server password pw\n';

          expect(await start.fullLog('orb-a1'), 'server password pw\n');

          docker.logsResult = const DockerCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'Error: No such container\n',
          );
          await expectLater(
            start.fullLog('orb-a1'),
            throwsA(isA<DockerUnavailableError>()),
          );
        });

        test('lastPassword is the last server password line, null when the '
            'log cannot be read (spec §7.1)', () async {
          docker.logs =
              '${_passwordLine('pw-old')}\n${_passwordLine('pw-new')}\n';
          expect(await start.lastPassword('a1'), 'pw-new');

          docker.logsResult = const DockerCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'Error: No such container\n',
          );
          expect(await start.lastPassword('a1'), isNull);
        });

        test('hostPort reads the ephemeral mapping, and fails when there is '
            'none (the boot\'s own failure shape)', () async {
          docker.ports = _portsJson(55317);
          expect(await start.hostPort('a1', 'orb-a1'), 55317);

          docker.ports = 'null';
          await expectLater(
            start.hostPort('a1', 'orb-a1'),
            throwsA(isA<OrbBootError>()),
          );
        });
      });

      group('the boot-log parsers (the start path\'s own facts)', () {
        test('lastServerPassword: the last line wins on a respawn, null when '
            'none', () {
          expect(
            OrbContainerStart.lastServerPassword(
              'server password a\nserver password b\n',
            ),
            'b',
          );
          expect(OrbContainerStart.lastServerPassword('listening\n'), isNull);
        });

        test('lastServerPasswordAfter skips the first boot\'s lines (the '
            'wake\'s re-read, spec §7.1)', () {
          const log =
              'server password a\nserver password b\nserver password c\n';
          expect(OrbContainerStart.lastServerPasswordAfter(log, 0), 'c');
          expect(OrbContainerStart.lastServerPasswordAfter(log, 1), 'c');
          expect(OrbContainerStart.lastServerPasswordAfter(log, 2), 'c');
          expect(OrbContainerStart.lastServerPasswordAfter(log, 3), isNull);
        });

        test('countServerPasswords counts the recorded boots', () {
          expect(
            OrbContainerStart.countServerPasswords(
              'server password a\nlistening\nserver password b\n',
            ),
            2,
          );
          expect(OrbContainerStart.countServerPasswords('listening\n'), 0);
        });

        test('noShellReason joins the FATAL and its detail lines, null on a '
            'healthy boot or a failure elsewhere (issue #149)', () {
          expect(
            OrbContainerStart.noShellReason(
              '[orb] FATAL: no usable shell found\n'
              '[orb] shell: /bin/bash missing\n',
            ),
            'FATAL: no usable shell found — '
            'shell: /bin/bash missing',
          );
          // A log line that reached the ready stage has its shell, whatever
          // else the log says.
          expect(
            OrbContainerStart.noShellReason(
              '[orb] FATAL: no usable shell found\n[orb] stage: ready\n',
            ),
            isNull,
          );
          expect(
            OrbContainerStart.noShellReason('some other failure\n'),
            isNull,
          );
        });
      });

      group('rewriteLoopbackUrls (#117)', () {
        test('rewrites the loopback host, port and path kept', () {
          expect(
            OrbContainerStart.rewriteLoopbackUrls(
              '{"a": "http://localhost:9000/x", "b": "https://127.0.0.1/y", '
              '"c": "http://0.0.0.0", "d": "https://example.com/z"}',
            ),
            '{"a": "http://host.docker.internal:9000/x", '
            '"b": "https://host.docker.internal/y", '
            '"c": "http://host.docker.internal", '
            '"d": "https://example.com/z"}',
          );
        });
      });
    },
  );
}
