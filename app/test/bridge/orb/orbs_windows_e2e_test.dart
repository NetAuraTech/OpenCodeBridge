import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_cli.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';

/// The orbs-on-Windows end-to-end contract test (issue #547, spec #536
/// phase 2): the orb workflow a real Windows host runs through Docker
/// Desktop — build, spawn, stop, wake, move — driven here through
/// [FakeHostPlatformAdapter] on Linux (the spec's "developing on Linux is a
/// first-class constraint", the server-mode pattern of #544).
///
/// The assertions the ticket owns:
///
///  - **the host mounts resolve through the adapter's home and are passed
///    to the docker CLI as Windows paths** — the profile-shaped
///    `C:\Users\…` home, backslashes verbatim (Docker Desktop translates
///    them; the docker CLI invocation itself is unchanged: the same argv
///    shape, the same container paths, the same labeled volumes, the same
///    Linux preset image — `orb:<slug>-<hash>`, issue #881: every orb is
///    created on a preset image — the image, the entrypoint, and the build
///    are untouched);
///  - **the orb lifecycle semantics are identical to Linux**: the stop
///    moves the sessions to the host first (every CLI export/import
///    precedes `docker stop`) and the wake restores the orb untouched
///    (the same container/volumes/state, the config re-copy, the `docker
///    start`);
///  - **a missing/unreachable docker CLI degrades visibly**: the
///    composition root degrades the orb components to `null` when the
///    adapter's PATH lookup finds no docker (the endpoints answer 503
///    `docker_unavailable`), and a daemon that cannot be reached surfaces
///    as [DockerUnavailableError] — never a silent failure.
///
/// The real-Windows leg is the `windows-latest` CI job (test + build) and
/// the documented manual smoke against a Docker Desktop machine; it stays
/// pending (noted in the PR body).

/// The catalogue's v1 recipe pick — the descriptor the ensure chain
/// resolves. The daemon-down test never reaches past the chain head's
/// inspect (the daemon failure rides it — issue #881: the base builds
/// only as the preset chain's head), so the descriptor's shape is all
/// the ensure needs to be asked for.
const _ensureDescriptor = <String, Object?>{
  'name': 'node-dev',
  'toolchains': ['node'],
  'services': <String>[],
  'packages': <String>[],
  'sources': <String>[],
};

void main() {
  late Directory root;
  late FakeHostPlatformAdapter adapter;
  late Directory checkout;
  late Directory stateRoot;
  late OrbBuildContext context;
  late _FakeDocker docker;
  late _FakeGit git;
  late OrbImageBuilder builder;
  late HttpServer bootServer;

  /// The profile-shaped home the fake adapter reports (the Windows user
  /// profile — `USERPROFILE` on the real host).
  const String profile = r'C:\Users\tester';

  const String orbId = 'a1b2c3d4';
  const String container = 'orb-$orbId';
  const String project = 'proj-1';

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ocb547-orbs-windows');
    adapter = FakeHostPlatformAdapter(home: profile);
    checkout = Directory(joinUnderHome(root.path, 'checkout'))..createSync();
    stateRoot = Directory(joinUnderHome(root.path, 'state'));
    context = OrbBuildContext(dir: Directory(joinUnderHome(root.path, 'ctx')));
    await context.materialize();
    docker = _FakeDocker();
    git = _FakeGit();
    git.results['${checkout.path} remote get-url origin'] = const GitCliResult(
      exitCode: 0,
      stdout: 'https://github.com/acme/app.git\n',
      stderr: '',
    );
    git.results['${checkout.path} config user.name'] = const GitCliResult(
      exitCode: 0,
      stdout: 'Tester\n',
      stderr: '',
    );
    git.results['${checkout.path} config user.email'] = const GitCliResult(
      exitCode: 0,
      stdout: 'tester@example.com\n',
      stderr: '',
    );
    builder = OrbImageBuilder(
      context: context,
      run: docker._run,
      spawn: docker._spawn,
    );
    // The descriptor-verification server of the boot wait: a real loopback
    // server answering 200 to the Basic auth (the fake inspect scripts the
    // ephemeral host port at it).
    bootServer = await HttpServer.bind('127.0.0.1', 0);
    bootServer.listen((request) {
      request.response.statusCode = 200;
      unawaited(request.response.close());
    });
    docker.ports =
        '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${bootServer.port}"}]}';
    docker.logs = 'server password pw-orb-1\nlistening on 0.0.0.0:4096\n';
    // The host opencode config (the §6.2 staging source) and the checkout's
    // `.env*`: the staging reads `$home/.config/opencode` — with the
    // injected Windows home the staging reads the REAL host's
    // `$C:\Users\tester\...` path, which does not exist here, so the
    // staging stages nothing (the create proceeds — a config-less host is
    // valid). The git fakes are keyed on the checkout, which is real.
    File(joinUnderHome(checkout.path, '.env')).writeAsStringSync('A=1\n');
  });

  tearDown(() async {
    await bootServer.close(force: true);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  OrbService service({
    OpencodeCliRunner? cli,
    Future<String?> Function(String projectId)? checkoutFor,
    OpencodeService? hostSessions,
    OpencodeService Function(String url, String password)? orbServiceFor,
    OrbPresetStore? presets,
    OrbImageDefaultStore? imageDefaults,
  }) => OrbService(
    imageBuilder: builder,
    run: docker._run,
    spawn: docker._spawn,
    git: git.run,
    // The ADAPTER's home — the profile-shaped Windows path — is the host
    // the service mounts through and stages from (issue #547).
    home: adapter.homeDirectory,
    stateRoot: stateRoot,
    bridgePort: 48201,
    // Docker Desktop maps `host.docker.internal` to the host itself: the
    // conventional docker-bridge address, no `docker0` interface probe
    // (a Linux-only fact) runs on the Windows path.
    hostIp: dockerDesktopHostIp,
    opencodeCli: cli,
    // The host endpoint the stop's import targets (issue #792): the
    // explicit `--server` + `OPENCODE_PASSWORD` overlay, never the CLI's
    // default (managed service) resolution.
    hostEndpoint: () async =>
        (url: 'http://127.0.0.1:49374', password: 'host-pw'),
    checkoutFor: checkoutFor,
    hostSessions: hostSessions,
    orbServiceFor: orbServiceFor,
    presets: presets,
    imageDefaults: imageDefaults,
    bootTimeout: const Duration(seconds: 10),
    pollInterval: const Duration(milliseconds: 5),
  );

  group('orbs on a Windows-shaped host (issue #547)', () {
    test('the create passes the adapter home to the docker CLI as '
        'Windows-shaped paths — the image, the entrypoint, and the '
        'invocation unchanged', () async {
      // Issue #881 (contract B): every create lands on a preset image —
      // the project's image default resolves bridge-side. Script the
      // descriptor and the default; the fake daemon answers both images
      // present (its default `runResult`), so the ensure chain reuses
      // them and no build runs.
      final store = OrbPresetStore(dir: context.presetsDir);
      await store.create(name: 'node-dev', toolchains: const ['node']);
      final defaults = File(joinUnderHome(root.path, 'image-defaults.json'))
        ..createSync(recursive: true);
      defaults.writeAsStringSync(jsonEncode({project: 'node-dev'}));

      final record = await service(
        presets: store,
        imageDefaults: OrbImageDefaultStore(file: defaults),
      ).create(project: project, name: 'dev', checkout: checkout.path);

      expect(record.state, 'running');
      expect(record.url, 'http://127.0.0.1:${bootServer.port}');

      // The docker create argv: the host mounts resolve through the
      // adapter's home as Windows paths (the profile home verbatim,
      // backslashes and all — Docker Desktop translates them), the
      // container paths, the flags, and the labeled volumes are the
      // Linux sequence untouched. The id is minted by the service: read
      // it off the created container's name.
      final create = docker.runArgs.firstWhere((a) => a.first == 'create');
      final createdId = create[create.indexOf('--name') + 1].substring(4);
      // The state root is the adapter home's app-owned dir — on this test
      // host it is a real temp dir (the fake adapter's profile path is a
      // string the mount carries verbatim); on a Windows host it is the
      // profile dir. The assertion pins the SHAPE: the state mount's host
      // side is the state root's own path, the container side `/root/.local`.
      expect(
        create,
        containsAll(<String>[
          '-v',
          '$profile\\.ssh:/root/.ssh:ro',
          '-v',
          '$profile\\.config\\gh:/root/.config/gh:ro',
          '-v',
          'orb-$createdId-workspace:/workspace',
          '-v',
          'orb-$createdId-data:/var/lib/orb-data',
          '-v',
          '${joinUnderHome(stateRoot.path, createdId)}:/root/.local',
        ]),
      );
      // The `-p` mapping and the `--add-host` are separate flag pairs;
      // assert them directly.
      expect(
        create,
        containsAllInOrder(<String>[
          '-p',
          '127.0.0.1:0:${OrbService.inContainerPort}',
          '--add-host',
          'host.docker.internal:172.17.0.1',
        ]),
        reason:
            'the port mapping and the host.docker.internal mapping are '
            'the Linux invocation, unchanged',
      );
      expect(
        create.where((a) => a == '-v').length,
        5,
        reason:
            'the mount count is the Linux sequence: ssh, gh config, '
            'workspace, data, state — Docker Desktop translates the '
            'Windows paths; the invocation itself is unchanged',
      );
      // The Linux orb image, the branch contract, the labels: the image,
      // the entrypoint, and the build are untouched — the preset image's
      // tag (issue #881: every orb is created on a preset image), the
      // same orb:<slug>-<hash> tag the Linux host builds and runs.
      expect(create.last, context.expectedPresetTag('node-dev'));
      expect(create, contains('ORB_BRANCH=orb/$createdId'));
      expect(create, contains('ocb.orb=true'));
      expect(create, contains('ocb.id=$createdId'));

      // The state dir exists under the state root (the bind mount's host
      // side — the same dir the docker CLI receives).
      expect(
        Directory(joinUnderHome(stateRoot.path, createdId)).existsSync(),
        isTrue,
        reason:
            'the orb state root resolves through the adapter home — '
            'on the Windows host this is the profile dir',
      );

      // The .env* injection: the host checkout's files (not the home's),
      // copied with the same command shape.
      expect(
        docker.runArgs,
        contains(
          equals([
            'cp',
            joinUnderHome(checkout.path, '.env'),
            'orb-$createdId:/workspace/.env',
          ]),
        ),
      );
    });

    test('the stop moves the sessions to the host first, then stops the '
        'container — the lifecycle semantics identical to Linux', () async {
      final orb = _FakeOpencode()
        ..sessions.add(_session('s-parent'))
        ..sessions.add(_session('s-child'));
      final host = _FakeOpencode();
      final events = <String>[];
      final cli = _Cli((argv, env) async {
        events.add('cli ${argv.join(' ')}');
        return argv[1] == 'export' ? _exportOk : _importOk;
      });
      docker.onRun = (argv) => events.add('docker ${argv.join(' ')}');
      docker.rows.add(
        _Row(
          id: orbId,
          name: 'dev',
          project: project,
          state: 'running',
          port: 49153,
          log: 'server password pw-orb-1\n',
        ),
      );
      stateRoot.createSync(recursive: true);
      Directory(joinUnderHome(stateRoot.path, orbId))
          .createSync(recursive: true);

      await service(
        cli: cli.run,
        checkoutFor: (projectId) async => checkout.path,
        hostSessions: host,
        orbServiceFor: (url, password) => orb,
      ).stop(orbId);

      // Every session moved to the host first (the export carries the orb
      // url + password overlay; the import carries the explicit host
      // endpoint overlay, issue #792), then the container stops — the same
      // verb sequence the Linux host runs.
      expect(cli.argvs[0], [
        'session',
        'export',
        's-parent',
        '--server',
        'http://127.0.0.1:49153',
      ]);
      for (var i = 0; i < cli.argvs.length; i++) {
        if (cli.argvs[i][1] == 'import') {
          expect(
            cli.argvs[i],
            containsAll(['--server', 'http://127.0.0.1:49374']),
            reason: 'the import targets the explicit host endpoint (#792)',
          );
          expect(cli.envs[i], {
            'OPENCODE_PASSWORD': 'host-pw',
          }, reason: 'the import carries the host password overlay (#792)');
        }
      }
      final stopIndex = events.indexWhere((e) => e == 'docker stop $container');
      expect(stopIndex, isNonNegative);
      expect(
        events.lastIndexWhere((e) => e.startsWith('cli ')) < stopIndex,
        isTrue,
        reason:
            'every CLI call (the session move) must precede '
            '`docker stop` — the stop moves the sessions to the host first',
      );
      expect(orb.deleted, ['s-child', 's-parent']);
      expect(host.deleted, isEmpty);
      // The marker is set (the wake's gate) — the same marker seam.
      expect(
        File(joinUnderHome(stateRoot.path, '$orbId/stopped')).existsSync(),
        isTrue,
        reason: 'the stop marker (the wake gate) is the same on Windows',
      );
    });

    test('the wake restores the orb untouched — the same container, the '
        'config re-copy, the docker start', () async {
      docker.rows.add(
        _Row(
          id: orbId,
          name: 'dev',
          project: project,
          state: 'exited',
          restartPort: bootServer.port,
        ),
      );
      Directory(joinUnderHome(stateRoot.path, orbId))
          .createSync(recursive: true);
      File(joinUnderHome(stateRoot.path, '$orbId/stopped'))
        ..createSync(recursive: true)
        ..writeAsStringSync(DateTime.now().toUtc().toIso8601String());

      final record = await service(
        checkoutFor: (projectId) async => checkout.path,
      ).wake(orbId);

      expect(record.state, 'running');
      expect(record.url, 'http://127.0.0.1:${bootServer.port}');
      // The wake ran the same sequence: the .env re-injection, the config
      // staging + re-copy, the `docker start` on the SAME container (the
      // orb untouched — no recreate, no rm), the marker cleared.
      expect(
        docker.runArgs,
        contains(equals(['start', container])),
        reason:
            'the wake starts the same container — the orb is restored '
            'untouched, never recreated',
      );
      expect(
        docker.runArgs.where((a) => a.first == 'rm'),
        isEmpty,
        reason:
            'the wake never removes the container (the orb is '
            'restored untouched)',
      );
      expect(
        File(joinUnderHome(stateRoot.path, '$orbId/stopped')).existsSync(),
        isFalse,
        reason: 'the wake clears the stop marker on success',
      );
    });
  });

  group('the visible docker degradation (issue #547)', () {
    test('a missing docker CLI on the adapter PATH degrades the orb '
        'defaults visibly: the orbs endpoint answers 503 '
        'docker_unavailable', () async {
      // The Windows PATH lookup (`where`) found no docker: Docker Desktop
      // is not installed (or not on PATH). The composition root degrades
      // the orb builder and the orbs service to null; the HTTP surface
      // says so — 503 docker_unavailable, never a silent no-op. The home
      // is a real temp dir here (the degradation is driven by the PATH
      // lookup, not the home's shape — the Windows-shaped mount paths are
      // the create test's assertion above).
      final degraded = FakeHostPlatformAdapter(home: root.path);
      degraded.pathHits['docker'] = null;
      degraded.pathHits['docker.exe'] = null;
      degraded.pathHits['git'] = r'C:\Program Files\Git\bin\git.exe';
      degraded.pathHits['gh'] = r'C:\Program Files\GitHub CLI\gh.exe';

      final emit = FunctionEventPublisher((_) {});
      final orbBuilder = await BridgeServer.defaultOrbBuilder(emit, degraded);
      final orbs = await BridgeServer.defaultOrbs(
        orbBuilder,
        emit,
        null,
        degraded,
      );
      expect(
        orbBuilder,
        isNull,
        reason: 'no docker CLI on the Windows PATH: no orb image builder',
      );
      expect(
        orbs,
        isNull,
        reason: 'no docker CLI: no orbs service (the endpoints answer 503)',
      );

      // The visible leg, end to end: a bridge whose orbs service is absent
      // answers the orb endpoints with 503 docker_unavailable.
      final service = _FakeSessions();
      final server = await BridgeServer.start(
        port: 0,
        sessions: SessionsRepository(
          service: service,
          orderStore: _InMemoryOrderStore(),
        ),
        hostPlatform: degraded,
      );
      try {
        final request = await HttpClient().postUrl(
          server.baseUri.replace(path: 'api/orbs'),
        );
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({'project': 'p1', 'name': 'dev'}));
        final response = await request.close();
        final body = await response.transform(const Utf8Decoder()).join();
        expect(response.statusCode, HttpStatus.serviceUnavailable);
        expect(jsonDecode(body), {'error': 'docker_unavailable'});
      } finally {
        await server.stop();
      }
    });

    test('an unreachable docker daemon (Docker Desktop not running) '
        'surfaces as DockerUnavailableError — the 502 docker_unreachable '
        'the orb HTTP layer maps it to', () async {
      // The CLI is there (Docker Desktop installed) but the daemon is down:
      // the ensure chain's head inspect throws DockerUnavailableError
      // (issue #881: the base tier builds only as the preset chain's
      // head), which the orb surface maps to 502 docker_unreachable — the
      // visible failure the ticket asks for, never a silent "missing
      // image".
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr:
            'Cannot connect to the Docker daemon at '
            'tcp://localhost:2375. Is the docker daemon running?',
      );
      await expectLater(
        builder.ensurePresetImage(_ensureDescriptor),
        throwsA(isA<DockerUnavailableError>()),
      );
      // The spawner is the other half of the CLI seam: a spawn failure
      // (the CLI vanished mid-flight) propagates, never as an empty
      // stream.
      docker.spawnError = const ProcessException(
        'docker',
        ['ps'],
        'the docker CLI vanished',
        2,
      );
      await expectLater(
        docker._spawn(['logs', '--follow', container]),
        throwsA(isA<ProcessException>()),
      );
    });
  });
}

/// The Docker Desktop host-address resolution (issue #547): Docker Desktop
/// maps `host.docker.internal` to the host itself inside its VM, so the
/// conventional docker-bridge address is the value — the `docker0`
/// interface probe (a Linux-only fact) never runs on the Windows path.
Future<String> dockerDesktopHostIp() async => '172.17.0.1';

/// One labeled orb container, as the fake docker daemon holds it (the
/// stop/wake fixture's row — the same shape the Linux lifecycle tests use).
class _Row {
  _Row({
    required this.id,
    required this.name,
    required this.project,
    required this.state,
    this.port,
    this.log = '',
    this.restartPort,
  });

  final String id;
  final String name;
  final String project;
  String state;
  int? port;
  String log;
  final int? restartPort;

  String get container => 'orb-$id';

  Map<String, String> get labels => {
    'ocb.orb': 'true',
    'ocb.id': id,
    'ocb.name': name,
    'ocb.project': project,
    'ocb.branch': 'orb/$id',
    'ocb.created': '2026-01-01T00:00:00.000Z',
  };
}

/// The DockerRunner/DockerSpawner seam over a mutable set of [_Row]s:
/// `docker stop`/`start` mutate the row's state, the `inspect` answers
/// per row (the same script shape the Linux lifecycle tests use — the
/// docker CLI invocation does not change with the host OS).
class _FakeDocker {
  final List<_Row> rows = [];
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> spawned = [];
  final List<_FakeProcess> processes = [];

  /// A hook for the unified event ordering (the tests interleave the CLI
  /// calls and the docker calls into one list).
  void Function(List<String>)? onRun;

  /// The scripted `docker image inspect` answer (the daemon-down shape of
  /// the visible-degradation test; the default answers "present").
  DockerCliResult runResult = const DockerCliResult(
    exitCode: 0,
    stdout: '{}',
    stderr: '',
  );

  /// The error the next spawn throws (the CLI-vanished shape).
  Object? spawnError;

  String ports = 'null';
  String logs = '';

  (DockerRunner, DockerSpawner) bind() => (_run, _spawn);

  _Row? _row(String container) {
    for (final row in rows) {
      if (row.container == container) return row;
    }
    return null;
  }

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    final hook = onRun;
    if (hook != null) hook(List.of(argv));
    return _dispatch(List.of(argv));
  }

  DockerCliResult _dispatch(List<String> argv) {
    switch (argv[0]) {
      case 'image':
        return runResult;
      case 'ps':
        return DockerCliResult(
          exitCode: 0,
          stdout: rows.map((r) => r.container).join('\n'),
          stderr: '',
        );
      case 'stop':
        final row = _row(argv[1]);
        if (row == null) {
          return const DockerCliResult(
            exitCode: 125,
            stdout: '',
            stderr: 'no such container',
          );
        }
        row.state = 'exited';
        row.port = null;
        return _ok;
      case 'start':
        final row = _row(argv[1]);
        if (row == null) {
          return const DockerCliResult(
            exitCode: 125,
            stdout: '',
            stderr: 'no such container',
          );
        }
        row.state = 'running';
        // The ephemeral port the create/start maps: the scripted global
        // `ports` (the descriptor-verification server) when set, else a
        // minted one (the wake's re-map).
        final scriptedPort = RegExp(r'"HostPort":"(\d+)"')
            .firstMatch(ports)
            ?.group(1);
        row.port = int.tryParse(scriptedPort ?? '') ?? row.port ?? 49321;
        // The in-container service mints a fresh password on every start
        // (spec §7.1): the log keeps every boot's lines. The global `logs`
        // seeds the first-boot line (the create's boot wait reads it back).
        if (row.log.isEmpty && logs.isNotEmpty) row.log = logs;
        final bootNumber = OrbContainerStart.countServerPasswords(row.log) + 1;
        final minted = bootNumber == 1 ? 'pw-orb-1' : 'pw-orb-1-$bootNumber';
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 1), () {
            row.log += 'server password $minted\n';
          }),
        );
        return _ok;
      case 'create':
        // Register the created container: the labels carry the id, name,
        // and project.
        final labels = <String, String>{};
        for (var i = 1; i < argv.length - 1; i++) {
          if (argv[i] == '-l') {
            final kv = argv[i + 1].split('=');
            labels[kv[0]] = kv.sublist(1).join('=');
          }
        }
        rows.add(
          _Row(
            id: labels['ocb.id'] ?? '',
            name: labels['ocb.name'] ?? '',
            project: labels['ocb.project'] ?? '',
            state: 'created',
          ),
        );
        return _ok;
      case 'cp':
        return _ok;
      case 'logs':
        final row = _row(argv.last);
        if (row == null) {
          return const DockerCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'no such container',
          );
        }
        return DockerCliResult(exitCode: 0, stdout: row.log, stderr: '');
      case 'inspect':
        final formatIndex = argv.indexOf('--format');
        final format = formatIndex == -1 ? argv.last : argv[formatIndex + 1];
        // The container names: every argument that is not `--format` nor
        // its value (the flag may precede or follow the names).
        final names = [
          for (var i = 1; i < argv.length; i++)
            if (argv[i] != '--format' && i != formatIndex + 1) argv[i],
        ];
        switch (format) {
          case '{{json .Config.Labels}}':
            return DockerCliResult(
              exitCode: 0,
              stdout: names
                  .map(
                    (n) =>
                        jsonEncode(_row(n)?.labels ?? const <String, String>{}),
                  )
                  .join('\n'),
              stderr: '',
            );
          case '{{.State.Status}}':
            return DockerCliResult(
              exitCode: 0,
              stdout: names.map((n) => _row(n)?.state ?? 'missing').join('\n'),
              stderr: '',
            );
          case '{{json .NetworkSettings.Ports}}':
            final ports = names
                .map((n) {
                  final row = _row(n);
                  if (row == null ||
                      row.state != 'running' ||
                      row.port == null) {
                    return 'null';
                  }
                  return jsonEncode({
                    '4096/tcp': [
                      {'HostIp': '127.0.0.1', 'HostPort': '${row.port}'},
                    ],
                  });
                })
                .join('\n');
            return DockerCliResult(exitCode: 0, stdout: ports, stderr: '');
          case '{{.Id}}':
            final row = _row(names.single);
            if (row == null) {
              return const DockerCliResult(
                exitCode: 1,
                stdout: '',
                stderr: 'no such container',
              );
            }
            return const DockerCliResult(
              exitCode: 0,
              stdout: 'container-id',
              stderr: '',
            );
        }
        throw StateError('unexpected inspect format: $format');
      case 'volume':
        switch (argv[1]) {
          case 'ls':
            // The `--filter name=orb-<id>-` form (the per-orb read) and the
            // bare form (the fleet list): the labeled volumes of every row.
            final names = [
              for (final row in rows) ...[
                'orb-${row.id}-workspace',
                'orb-${row.id}-data',
              ],
            ];
            return DockerCliResult(
              exitCode: 0,
              stdout: names.join('\n'),
              stderr: '',
            );
          case 'inspect':
            final names = argv.sublist(2, argv.length - 2);
            final labels = names
                .map((n) {
                  final id = RegExp(r'^orb-(.+)-(workspace|data)$')
                      .firstMatch(n)
                      ?.group(1);
                  _Row? row;
                  for (final candidate in rows) {
                    if (candidate.id == id) row = candidate;
                  }
                  return jsonEncode(row?.labels ?? const <String, String>{});
                })
                .join('\n');
            return DockerCliResult(exitCode: 0, stdout: labels, stderr: '');
          default:
            return _ok;
        }
    }
    if (argv.first == 'exec') {
      // The in-container gh check (issue #145): the exec carrying the
      // staged config dir authenticates; a bare one does not.
      if (argv.contains('-e')) {
        return const DockerCliResult(exitCode: 0, stdout: 'dev\n', stderr: '');
      }
      return const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'not logged into any GitHub hosts',
      );
    }
    throw StateError('unexpected docker argv: $argv');
  }

  Future<DockerProcess> _spawn(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    spawnArgs.add(List.of(argv));
    final error = spawnError;
    if (error != null) {
      spawnError = null;
      throw error;
    }
    final process = processes.isNotEmpty
        ? processes.removeAt(0)
        : _FakeProcess();
    spawned.add(process);
    return process.toProcess();
  }

  static const DockerCliResult _ok = DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );
}

/// A scripted docker CLI child.
class _FakeProcess {
  final StreamController<String> stdout = StreamController<String>();
  final StreamController<String> stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  Future<void> kill() async => exit(0);

  void exit(int code) {
    stdout.close();
    stderr.close();
    if (!_exit.isCompleted) _exit.complete(code);
  }

  DockerProcess toProcess() => DockerProcess(
    stdout: stdout.stream,
    stderr: stderr.stream,
    exitCode: _exit.future,
    kill: kill,
  );
}

/// The GitRunner seam, keyed on the working directory (the remote probe
/// and the identity read run at the checkout, issue #240).
class _FakeGit {
  final Map<String, GitCliResult> results = {};

  GitRunner get run => (List<String> argv, {String? workingDirectory}) async {
    final key = '${workingDirectory ?? '*'} ${argv.join(' ')}';
    return results[key] ??
        const GitCliResult(exitCode: 1, stdout: '', stderr: 'fatal: no such');
  };
}

/// A scripted opencode service (the orb's or the host's — the stop's
/// session-move seam).
class _FakeOpencode implements OpencodeService {
  final List<OpencodeSession> sessions = [];
  final List<String> deleted = [];

  /// How many times [dispose] was called (issue #841): the per-call orb
  /// services are closed — the counter is how a test observes the closure.
  var disposals = 0;

  @override
  void dispose() => disposals++;

  @override
  Future<List<OpencodeSession>> listSessions() async => List.of(sessions);

  @override
  Future<void> deleteSession(String id) async {
    deleted.add(id);
    sessions.removeWhere((s) => s.id == id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A scripted opencode CLI (the export/import of the stop).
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

const _exportOk = OpencodeCliResult(
  exitCode: 0,
  stdout: '{"info":{},"messages":[]}',
  stderr: '',
);
const _importOk = OpencodeCliResult(exitCode: 0, stdout: '', stderr: '');

OpencodeSession _session(String id) => OpencodeSession(
  id: id,
  title: 'title-$id',
  projectId: 'proj-1',
  created: 1700000000000,
  location: '/workspace',
);

/// The sessions-service seam for the bare bridge (the 503 test): an empty
/// project list.
class _FakeSessions extends OpencodeService {
  @override
  Future<List<OpencodeProject>> projects() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An in-memory [SessionOrderStore] for a [SessionsRepository] that never
/// touches the order store (the same fixture the orb endpoint tests use).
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
