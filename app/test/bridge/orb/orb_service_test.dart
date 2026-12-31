import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/orbs/model/orb.dart';

/// A scripted docker CLI child.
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
/// (the create flow and the boot loop interleave their commands).
class _FakeDocker {
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> spawned = [];

  /// The next children the spawner returns, in order.
  final List<_FakeProcess> processes = [];

  /// The error the next spawn throws (`null` for none).
  Object? spawnError;

  DockerCliResult psResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  DockerCliResult stateResult = const DockerCliResult(
    exitCode: 0,
    stdout: 'running\n',
    stderr: '',
  );

  /// The `docker logs <container>` full output (the boot wait's password
  /// source and the failure tail).
  String logs = '';

  /// Per-container full logs (the list's preparing derivation): the
  /// container name is the key; [logs] is the fallback when the map has no
  /// entry for the container.
  final Map<String, String> containerLogs = {};

  /// The `{{json .NetworkSettings.Ports}}` inspect output (one line per
  /// container in the multi-arg form).
  String ports = 'null';

  DockerCliResult containerLabelsResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  DockerCliResult volumeLsResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  DockerCliResult volumeInspectResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  /// The `volume rm <name>` result (the orphan cleanup).
  DockerCliResult volumeRmResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  /// The image tags `docker image inspect` answers as missing (issue
  /// #881): the throwaway substrate resolves against the mechanism base
  /// when present; a missing one (with no readable own image) is the
  /// named `throwaway_image_missing` refusal's trigger.
  final Set<String> missingImages = {};

  /// The names passed to `volume rm`, in order (the orphan cleanup).
  final List<String> volumeRmNames = [];

  /// The `docker inspect orb-<id> --format {{.Id}}` result (the orphan
  /// cleanup's container probe).
  DockerCliResult inspectIdResult = const DockerCliResult(
    exitCode: 1,
    stdout: '',
    stderr: 'no such container',
  );

  /// Scripts the `docker exec` inside the orb (the staged-credential
  /// check, issue #145). `null` answers: interpreted as `exit 0, no
  /// output` — the default (a good orb).
  DockerCliResult Function(List<String> argv)? execRespond;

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
    if (command == 'image') {
      // `image inspect <tag>`: missing when the test scripted the tag
      // (issue #881), present otherwise.
      final tag = argv.length > 2 ? argv[2] : '';
      if (missingImages.contains(tag)) {
        return const DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'No such image',
        );
      }
      return const DockerCliResult(exitCode: 0, stdout: '[]', stderr: '');
    }
    if (command == 'ps') return psResult;
    if (command == 'volume') {
      if (argv[1] == 'create') {
        return const DockerCliResult(exitCode: 0, stdout: '', stderr: '');
      }
      if (argv[1] == 'ls') return volumeLsResult;
      if (argv[1] == 'inspect') return volumeInspectResult;
      if (argv[1] == 'rm') {
        volumeRmNames.add(argv[2]);
        return volumeRmResult;
      }
    }
    if (command == 'create' || command == 'cp' || command == 'start') {
      return const DockerCliResult(exitCode: 0, stdout: '', stderr: '');
    }
    if (command == 'logs') {
      // `docker logs <container>` (the full log): per-container when the
      // test scripted one, the shared [logs] otherwise.
      final container = argv[argv.length - 1];
      return DockerCliResult(
        exitCode: 0,
        stdout: containerLogs[container] ?? logs,
        stderr: '',
      );
    }
    if (command == 'inspect') {
      final format = argv[argv.indexOf('--format') + 1];
      if (format == '{{.State.Status}}') return stateResult;
      if (format == '{{.Id}}') return inspectIdResult;
      if (format == '{{json .NetworkSettings.Ports}}') {
        return DockerCliResult(exitCode: 0, stdout: ports, stderr: '');
      }
      if (format == '{{json .Config.Labels}}') return containerLabelsResult;
    }
    if (command == 'exec') {
      // The in-container gh check (`docker exec -e GH_CONFIG_DIR=… <c> gh
      // api user --jq .login`, issue #145). A scripted answer wins; else an
      // exec that carries the staged config dir authenticates (a login), and
      // one that does not reads the tokenless mount and fails — exactly what
      // an orb without the export does.
      final scripted = execRespond?.call(argv);
      if (scripted != null) return scripted;
      if (argv.contains('-e')) {
        return const DockerCliResult(exitCode: 0, stdout: 'dev\n', stderr: '');
      }
      return const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr:
            'To get started with GitHub CLI, please run:  gh auth login\n'
            'Alternatively, populate the GH_TOKEN environment variable',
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
}

/// The GitRunner seam, scripted by the working directory + argv (the remote
/// probe and the identity read run at the checkout; `null` is the bridge's
/// own directory — no git call answers there, an unscripted call is a
/// `fatal: no such config`-shaped failure). [home] is the host's `$HOME`
/// (the global git config layer): a `config` read at the checkout falls back
/// to the global entry there, the same two-layer walk real `git config`
/// does on its own (issue #240).
class _FakeGit {
  final List<(String?, List<String>)> calls = [];

  final Map<String, GitCliResult> results = {};

  String? home;

  GitRunner get run => (List<String> argv, {String? workingDirectory}) async {
    calls.add((workingDirectory, List.of(argv)));
    final key = '${workingDirectory ?? '*'} ${argv.join(' ')}';
    final scripted = results[key];
    if (scripted != null) return scripted;
    final global = home;
    if (workingDirectory != null &&
        global != null &&
        argv.length == 2 &&
        argv.first == 'config' &&
        results.containsKey('$global ${argv.join(' ')}')) {
      return results['$global ${argv.join(' ')}']!;
    }
    return const GitCliResult(
      exitCode: 1,
      stdout: '',
      stderr: 'fatal: no such config',
    );
  };
}

/// The GhRunner seam, scripted by the argv (the PR-state read, issue #96).
class _FakeGh {
  final List<List<String>> args = [];
  final Map<String, GitCliResult> results = {};

  GhRunner get run => (List<String> argv) async {
    args.add(List.of(argv));
    return results[argv.join(' ')] ??
        const GitCliResult(exitCode: 0, stdout: '', stderr: '');
  };
}

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for the condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  group('OrbService (issue #93)', () {
    late Directory root;
    late Directory home;
    late Directory checkout;
    late Directory stateRoot;
    late OrbBuildContext context;
    late OrbImageBuilder builder;
    late OrbPresetStore presetStore;
    late OrbImageDefaultStore imageDefaultsStore;
    late _FakeDocker docker;
    late _FakeGit git;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('oc-orb-service');
      home = Directory(joinUnderHome(root.path, 'home'))..createSync();
      checkout = Directory(joinUnderHome(root.path, 'checkout'))..createSync();
      stateRoot = Directory(joinUnderHome(root.path, 'state'));
      context = OrbBuildContext(
        dir: Directory(joinUnderHome(root.path, 'ctx')),
      );
      await context.materialize();
      // The git calls run at the project checkout (the remote probe and the
      // identity read, issue #240): the fake is keyed on the working
      // directory, with the `$HOME` layer as the global fallback.
      git = _FakeGit()..home = home.path;
      git.results['${checkout.path} remote get-url origin'] =
          const GitCliResult(
            exitCode: 0,
            stdout: 'https://github.com/acme/app.git\n',
            stderr: '',
          );
      git.results['${checkout.path} config user.name'] = const GitCliResult(
        exitCode: 0,
        stdout: 'HeinTouchableFR\n',
        stderr: '',
      );
      git.results['${checkout.path} config user.email'] = const GitCliResult(
        exitCode: 0,
        stdout: 'HeinTouchableFR@users.noreply.github.com\n',
        stderr: '',
      );
      git.results['${home.path} config user.name'] = const GitCliResult(
        exitCode: 0,
        stdout: 'Lhomme Aymeric\n',
        stderr: '',
      );
      git.results['${home.path} config user.email'] = const GitCliResult(
        exitCode: 0,
        stdout: 'aymeric@example.com\n',
        stderr: '',
      );
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      builder = OrbImageBuilder(context: context, run: run, spawn: spawn);
      // Issue #881: the create resolves the project's image default
      // bridge-side — the tier carries the default's preset descriptor
      // and the defaults file names it for the tests' project (the
      // images are present on the fake: the ensure chain reuses, builds
      // nothing).
      presetStore = OrbPresetStore(dir: context.presetsDir);
      await presetStore.create(name: 'dev', toolchains: const ['node']);
      imageDefaultsStore = OrbImageDefaultStore(
        file:
            File(
                joinUnderHome(
                  home.path,
                  '.config/opencodebridge/image-defaults.json',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync(jsonEncode({'proj-1': 'dev'})),
      );
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    OrbService service({
      Duration? bootTimeout,
      Duration? pollInterval,
      void Function(String)? emit,
      GhRunner? gh,
      Future<String?> Function(String projectId)? repoFor,
      Future<List<OrbCredential>> Function()? hostCredentials,
    }) {
      final (run, spawn) = docker.bind();
      return OrbService(
        imageBuilder: builder,
        run: run,
        spawn: spawn,
        git: git.run,
        home: home.path,
        stateRoot: stateRoot,
        bridgePort: 48201,
        emit: emit == null ? null : FunctionEventPublisher(emit),
        hostIp: () async => '10.1.2.3',
        gh: gh,
        repoFor: repoFor,
        hostCredentials: hostCredentials,
        presets: presetStore,
        imageDefaults: imageDefaultsStore,
        bootTimeout: bootTimeout ?? const Duration(minutes: 10),
        pollInterval: pollInterval ?? const Duration(milliseconds: 5),
      );
    }

    void hostConfig({bool withPlugins = true}) {
      final config = Directory(joinUnderHome(home.path, '.config/opencode'));
      config.createSync(recursive: true);
      File(joinUnderHome(config.path, 'opencode.jsonc'))
          .writeAsStringSync('{\n  "model": "test"\n}\n');
      File(joinUnderHome(config.path, 'service.json'))
          .writeAsStringSync('{}\n');
      if (withPlugins) {
        Directory(joinUnderHome(config.path, 'plugins')).createSync();
        File(joinUnderHome(config.path, 'plugins/p.txt'))
            .writeAsStringSync('plugin\n');
      }
    }

    void checkoutEnv() {
      File(joinUnderHome(checkout.path, '.env')).writeAsStringSync('A=1\n');
      File(joinUnderHome(checkout.path, '.env.local'))
          .writeAsStringSync('B=2\n');
      File(joinUnderHome(checkout.path, '.env.example'))
          .writeAsStringSync('EXAMPLE\n');
    }

    test(
      'create runs the full bridge-owned sequence and returns the descriptor',
      () async {
        checkoutEnv();
        hostConfig();

        // The real local server the descriptor verification hits (the fake
        // inspect scripts the ephemeral host port at it).
        const password = 'pw-secret-123';
        final http = await HttpServer.bind('127.0.0.1', 0);
        var requests = 0;
        http.listen((request) {
          requests++;
          final auth = request.headers.value('authorization') ?? '';
          request.response.statusCode =
              auth ==
                  'Basic ${base64.encode(utf8.encode('opencode:$password'))}'
              ? 200
              : 401;
          unawaited(request.response.close());
        });
        final port = http.port;
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
        docker.logs = 'server password $password\nlistening on 0.0.0.0:4096\n';

        final record = await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        );
        await http.close(force: true);

        // The descriptor verified exactly once, with the Basic auth.
        expect(requests, 1);
        expect(record.url, 'http://127.0.0.1:$port');
        expect(record.state, 'running');

        final create = docker.runArgs.firstWhere((a) => a.first == 'create');
        final container = create[2];
        final id = container.substring('orb-'.length);
        // No named branch (issue #353): the internal `orb/<id>` default is
        // the one branch contract's fallback value, carried on the labels
        // and baked into the hook through the `ORB_BRANCH` env.
        expect(create, contains('ORB_BRANCH=orb/$id'));
        final createdIndex = create.indexWhere(
          (element) => element.startsWith('ocb.created='),
        );
        expect(createdIndex, isNonNegative);
        final created = create[createdIndex];
        final actualCreate = List.of(create)..[createdIndex] = 'ocb.created=*';
        // Issue #881: every create lands on a preset image — the resolved
        // tag the project's image default names (the tier's 'dev' preset).
        final presetTag = context.expectedPresetTag('dev');
        expect(actualCreate, [
          'create',
          '--name',
          container,
          '-p',
          '127.0.0.1:0:${OrbService.inContainerPort}',
          '--add-host',
          'host.docker.internal:10.1.2.3',
          '-v',
          '${hostMountPath(home.path, '.ssh')}:/root/.ssh:ro',
          '-v',
          '${hostMountPath(home.path, '.config/gh')}:/root/.config/gh:ro',
          '-v',
          'orb-$id-workspace:/workspace',
          '-v',
          'orb-$id-data:/var/lib/orb-data',
          '-v',
          '${joinUnderHome(stateRoot.path, id)}:/root/.local',
          '-e',
          'ORB_ID=$id',
          '-e',
          'ORB_REPO_URL=https://github.com/acme/app.git',
          '-e',
          'ORB_GIT_NAME=HeinTouchableFR',
          '-e',
          'ORB_GIT_EMAIL=HeinTouchableFR@users.noreply.github.com',
          '-e',
          'ORB_BRANCH=orb/$id',
          '-l',
          'ocb.orb=true',
          '-l',
          'ocb.id=$id',
          '-l',
          'ocb.name=dev',
          '-l',
          'ocb.project=proj-1',
          '-l',
          'ocb.branch=orb/$id',
          // Issue #881: the create stamps the resolved tag — every orb is
          // born labeled (no new legacy orb).
          '-l',
          'ocb.image=$presetTag',
          '-l',
          'ocb.created=*',
          presetTag,
        ]);

        // The state dir exists (the bind mount) and the volumes are labeled.
        expect(
          Directory(joinUnderHome(stateRoot.path, id)).existsSync(),
          isTrue,
        );
        for (final suffix in const ['workspace', 'data']) {
          final volume = docker.runArgs.firstWhere(
            (a) => a.first == 'volume' && a[3] == 'orb-$id-$suffix',
          );
          final volumeCreated = volume.indexWhere(
            (element) => element.startsWith('ocb.created='),
          );
          final actualVolume = List.of(volume)
            ..[volumeCreated] = 'ocb.created=*';
          expect(actualVolume, [
            'volume',
            'create',
            '--name',
            'orb-$id-$suffix',
            '--label',
            'ocb.orb=true',
            '--label',
            'ocb.id=$id',
            '--label',
            'ocb.name=dev',
            '--label',
            'ocb.project=proj-1',
            '--label',
            'ocb.branch=orb/$id',
            '--label',
            'ocb.created=*',
          ]);
        }

        // The `.env*` injection: `.env` + `.env.*`, never `*.example`.
        final copies = docker.runArgs.where((a) => a.first == 'cp').toList();
        expect(
          copies,
          containsAll([
            [
              'cp',
              joinUnderHome(checkout.path, '.env'),
              '$container:/workspace/.env',
            ],
            [
              'cp',
              joinUnderHome(checkout.path, '.env.local'),
              '$container:/workspace/.env.local',
            ],
          ]),
        );
        expect(copies.where((a) => a.last.contains('.example')), isEmpty);

        // The host opencode config, staged outside the per-orb state dir
        // (the state dir is bind-mounted into the container), the bridge
        // URL injected, the service descriptor never copied.
        final staged = joinUnderHome(stateRoot.path, 'staged-$id');
        final stagedConfig = File(joinUnderHome(staged, 'opencode.jsonc'));
        expect(stagedConfig.existsSync(), isTrue);
        final configText = stagedConfig.readAsStringSync();
        expect(
          configText,
          contains('"bridgeUrl": "http://host.docker.internal:48201"'),
        );
        expect(configText, contains('"model": "test"'));
        // The host config file itself is never modified (#117).
        expect(
          File(joinUnderHome(home.path, '.config/opencode/opencode.jsonc'))
              .readAsStringSync(),
          isNot(contains('host.docker.internal')),
        );
        expect(
          File(joinUnderHome(staged, 'service.json')).existsSync(),
          isFalse,
        );
        expect(
          File(joinUnderHome(staged, 'plugins/p.txt')).existsSync(),
          isTrue,
        );
        // The staged entries ride in per TOP-LEVEL entry: directories as
        // the merge form (`<src>/. -> <dest>/`: a plain directory cp into an
        // existing destination lands inside it — `plugins/plugins/… — on
        // the wake re-copy), files plain (overwrite). A per-file copy would
        // fail in the created (not started) container where the parent
        // directory does not exist yet.
        expect(
          copies,
          containsAll([
            [
              'cp',
              joinUnderHome(staged, 'opencode.jsonc'),
              '$container:/root/.config/opencode/opencode.jsonc',
            ],
            [
              'cp',
              joinUnderHome(staged, 'plugins/.'),
              '$container:/root/.config/opencode/plugins/',
            ],
          ]),
        );
        expect(copies.where((a) => a.last.contains('service.json')), isEmpty);
        // Copy-if-exists: no host auth.json on this fake host.
        expect(copies.where((a) => a.last.endsWith('auth.json')), isEmpty);

        // The start, and the boot wait's follow stream (killed at the end).
        expect(
          docker.runArgs,
          containsAll([
            ['start', container],
          ]),
        );
        expect(docker.spawnArgs, [
          ['logs', '--follow', container],
        ]);
        expect(docker.spawned, hasLength(1));
        expect(docker.spawned[0].killed, isTrue);

        // The record carries the full label set (no password, ADR-0001).
        expect(record.id, id);
        expect(record.name, 'dev');
        expect(record.project, 'proj-1');
        expect(record.branch, 'orb/$id');
        expect(record.created, created.substring('ocb.created='.length));
        // Issue #881: the record carries the resolved preset tag — no new
        // legacy orb is born.
        expect(record.image, presetTag);

        // The up-front refusals ran before the image ensure: the run order
        // is ps, the ensure chain's two inspects (the mechanism base, then
        // the preset — issue #881's bridge-side resolution), the two
        // volumes, create, the cps, start.
        final firstRun = docker.runArgs.take(6).toList();
        expect(firstRun.first.first, 'ps');
        expect(firstRun[1], ['image', 'inspect', builder.expectedTag]);
        expect(firstRun[2], ['image', 'inspect', presetTag]);
        expect(firstRun.where((a) => a.first == 'volume').length, 2);
      },
    );

    test('create refuses when the project carries no image default — the '
        "refusal carries the tier's names (issue #881)", () async {
      // Issue #881 (contract B): no implicit all-in-one fallback — a
      // project with no image default is refused with the tier's
      // available preset names (the spawn's shape, issue #880), and the
      // refusal settles nothing: no container, no volumes.
      await expectLater(
        service().create(
          project: 'no-default',
          name: 'dev',
          checkout: checkout.path,
        ),
        throwsA(
          isA<OrbImageRequiredError>().having((e) => e.presets, 'presets', [
            'dev',
          ]),
        ),
      );
      expect(docker.runArgs.any((a) => a.first == 'create'), isFalse);
      expect(docker.runArgs.any((a) => a.first == 'volume'), isFalse);
    });

    test('create refuses when the bridge has no preset image pipeline wired '
        '(issue #881)', () async {
      // The unwired bridge: the named `image_unavailable` refusal (the
      // family's pattern, issue #853) — there is no implicit image to
      // fall back to, and the refusal settles nothing.
      final (run, spawn) = docker.bind();
      final unwired = OrbService(
        imageBuilder: builder,
        run: run,
        spawn: spawn,
        git: git.run,
        home: home.path,
        stateRoot: stateRoot,
        bridgePort: 48201,
        bootTimeout: const Duration(minutes: 10),
        pollInterval: const Duration(milliseconds: 5),
      );
      await expectLater(
        unwired.create(project: 'proj-1', name: 'dev', checkout: checkout.path),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.imageUnavailable,
          ),
        ),
      );
      expect(docker.runArgs.any((a) => a.first == 'create'), isFalse);
    });

    test('create refuses a configured default with no preset store wired '
        '(issue #881)', () async {
      // A default configured on the project, the preset store unwired:
      // the named `image_unavailable` refusal — the default names a
      // preset the bridge cannot resolve, never a fallback image.
      final (run, spawn) = docker.bind();
      final unwired = OrbService(
        imageBuilder: builder,
        run: run,
        spawn: spawn,
        git: git.run,
        home: home.path,
        stateRoot: stateRoot,
        bridgePort: 48201,
        imageDefaults: imageDefaultsStore,
        bootTimeout: const Duration(minutes: 10),
        pollInterval: const Duration(milliseconds: 5),
      );
      await expectLater(
        unwired.create(project: 'proj-1', name: 'dev', checkout: checkout.path),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.imageUnavailable,
          ),
        ),
      );
      expect(docker.runArgs.any((a) => a.first == 'create'), isFalse);
    });

    test(
      'create honors a named branch (issue #353): labels + ORB_BRANCH env',
      () async {
        checkoutEnv();
        hostConfig();

        const password = 'pw-named';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          request.response.statusCode =
              request.headers.value('authorization') ==
                  'Basic ${base64.encode(utf8.encode('opencode:$password'))}'
              ? 200
              : 401;
          unawaited(request.response.close());
        });
        final port = http.port;
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
        docker.logs = 'server password $password\nlistening on 0.0.0.0:4096\n';

        final record = await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
          branch: 't353-branch-contract',
        );
        await http.close(force: true);

        // The named branch is the single branch the orb's work lives on.
        expect(record.branch, 't353-branch-contract');

        final create = docker.runArgs.firstWhere((a) => a.first == 'create');
        // The hook bakes the named branch through the ORB_BRANCH env (the
        // entrypoint's push target, issue #353).
        expect(create, contains('ORB_BRANCH=t353-branch-contract'));
        // The container label carries the named branch (the report's source).
        expect(create, contains('ocb.branch=t353-branch-contract'));
        // Both volumes are labeled with the named branch too.
        for (final suffix in const ['workspace', 'data']) {
          final volume = docker.runArgs.firstWhere(
            (a) => a.first == 'volume' && a[3] == 'orb-${record.id}-$suffix',
          );
          expect(volume, contains('ocb.branch=t353-branch-contract'));
        }
      },
    );

    test('the host auth.json is copied in when it exists', () async {
      hostConfig(withPlugins: false);
      File(joinUnderHome(home.path, '.local/share/opencode/auth.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{}\n');
      const password = 'pw';
      final http = await HttpServer.bind('127.0.0.1', 0);
      http.listen((request) {
        request.response.statusCode = 200;
        unawaited(request.response.close());
      });
      final port = http.port;
      docker.ports = '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
      docker.logs = 'server password $password\n';

      await service().create(
        project: 'proj-1',
        name: 'dev',
        checkout: checkout.path,
      );
      await http.close(force: true);

      final container = docker.runArgs.firstWhere(
        (a) => a.first == 'create',
      )[2];
      expect(
        docker.runArgs.where((a) => a.first == 'cp'),
        containsAll([
          [
            'cp',
            joinUnderHome(home.path, '.local/share/opencode/auth.json'),
            '$container:/root/.local/share/opencode/auth.json',
          ],
        ]),
      );
    });

    group('the global compatibility skill roots (issue #350)', () {
      /// The host's two global compatibility skill roots: a `tdd` skill and a
      /// dotfile under `~/.agents/skills`, a `pr` skill under
      /// `~/.claude/skills` — and, under `~/.claude`, a `settings.json` plus a
      /// `projects/` state dir that must NOT ride into the orb (only `skills/`
      /// is staged).
      void compatRoots() {
        final agents = Directory(joinUnderHome(home.path, '.agents/skills'))
          ..createSync(recursive: true);
        File(joinUnderHome(agents.path, 'tdd/SKILL.md'))
          ..createSync(recursive: true)
          ..writeAsStringSync('---\nname: tdd\n---\ntdd body\n');
        File(joinUnderHome(agents.path, '.hidden-note'))
            .writeAsStringSync('dot\n');
        final claude = Directory(joinUnderHome(home.path, '.claude'))
          ..createSync();
        File(joinUnderHome(claude.path, 'skills/pr/SKILL.md'))
          ..createSync(recursive: true)
          ..writeAsStringSync('---\nname: pr\n---\npr body\n');
        File(joinUnderHome(claude.path, 'settings.json'))
            .writeAsStringSync('{}\n');
        Directory(joinUnderHome(claude.path, 'projects')).createSync();
      }

      test('create stages ~/.agents/skills and ~/.claude/skills (only skills) '
          'and rides them to their native orb paths', () async {
        hostConfig(withPlugins: false);
        compatRoots();
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          request.response.statusCode = 200;
          unawaited(request.response.close());
        });
        final port = http.port;
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
        docker.logs = 'server password pw\n';

        await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        );
        await http.close(force: true);

        final container = docker.runArgs.firstWhere(
          (a) => a.first == 'create',
        )[2];
        final id = container.substring('orb-'.length);
        final staged = joinUnderHome(stateRoot.path, 'staged-$id');

        // Each root's skills/ is staged, with its dotfiles intact…
        expect(
          File(joinUnderHome(staged, '.agents/skills/tdd/SKILL.md'))
              .existsSync(),
          isTrue,
        );
        expect(
          File(joinUnderHome(staged, '.agents/skills/.hidden-note'))
              .existsSync(),
          isTrue,
        );
        expect(
          File(joinUnderHome(staged, '.claude/skills/pr/SKILL.md'))
              .existsSync(),
          isTrue,
        );
        // …but the rest of the root (Claude state/credentials) never is:
        expect(
          File(joinUnderHome(staged, '.claude/settings.json')).existsSync(),
          isFalse,
        );
        expect(
          Directory(joinUnderHome(staged, '.claude/projects')).existsSync(),
          isFalse,
        );

        // They ride to their NATIVE orb paths (not into the opencode config
        // dir), as the top-level-dir merge form.
        final copies = docker.runArgs.where((a) => a.first == 'cp').toList();
        expect(
          copies,
          containsAll([
            [
              'cp',
              joinUnderHome(staged, '.agents/.'),
              '$container:/root/.agents/',
            ],
            [
              'cp',
              joinUnderHome(staged, '.claude/.'),
              '$container:/root/.claude/',
            ],
          ]),
        );
        // …and the §6.2 config entries still land where they always did.
        expect(
          copies,
          containsAll([
            [
              'cp',
              joinUnderHome(staged, 'opencode.jsonc'),
              '$container:/root/.config/opencode/opencode.jsonc',
            ],
          ]),
        );
        expect(copies.where((a) => a.last.contains('service.json')), isEmpty);
      });

      test(
        'create leaves the orb untouched when neither compat root exists',
        () async {
          hostConfig(withPlugins: false);
          final http = await HttpServer.bind('127.0.0.1', 0);
          http.listen((request) {
            request.response.statusCode = 200;
            unawaited(request.response.close());
          });
          final port = http.port;
          docker.ports =
              '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
          docker.logs = 'server password pw\n';

          await service().create(
            project: 'proj-1',
            name: 'dev',
            checkout: checkout.path,
          );
          await http.close(force: true);

          final container = docker.runArgs.firstWhere(
            (a) => a.first == 'create',
          )[2];
          final id = container.substring('orb-'.length);
          final staged = joinUnderHome(stateRoot.path, 'staged-$id');

          expect(
            Directory(joinUnderHome(staged, '.agents')).existsSync(),
            isFalse,
          );
          expect(
            Directory(joinUnderHome(staged, '.claude')).existsSync(),
            isFalse,
          );
          final copies = docker.runArgs.where((a) => a.first == 'cp').toList();
          expect(
            copies.where((a) => a.last.contains('/root/.agents')),
            isEmpty,
          );
          expect(
            copies.where((a) => a.last.contains('/root/.claude')),
            isEmpty,
          );
        },
      );
    });

    test('the boot streams orb.boot events', () async {
      final events = <Map<String, Object?>>[];
      hostConfig(withPlugins: false);
      const password = 'pw';
      final http = await HttpServer.bind('127.0.0.1', 0);
      http.listen((request) {
        request.response.statusCode = 200;
        unawaited(request.response.close());
      });
      final port = http.port;
      docker.ports = '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
      // The log starts WITHOUT the password line: the boot wait keeps
      // polling (the log child stays open) until the test has streamed its
      // lines and only then does the password line land — the create
      // cannot complete mid-stream and close the child under the test.
      docker.logs = '';
      final child = _FakeProcess();
      docker.processes.add(child);

      final pending = service(
        emit: (payload) =>
            events.add(jsonDecode(payload) as Map<String, Object?>),
      ).create(project: 'proj-1', name: 'dev', checkout: checkout.path);
      await _until(() => docker.spawnArgs.isNotEmpty);
      child.stdout.add('cloning the remote');
      child.stderr.add('fetch origin');
      child.exit(0);
      docker.logs = 'server password $password\n';
      final record = await pending;
      await http.close(force: true);

      expect(events, isNotEmpty);
      for (final event in events) {
        expect(event['type'], 'orb.boot');
      }
      expect(
        events.map((e) => e['data']),
        containsAll([
          {'id': record.id, 'line': 'cloning the remote'},
          {'id': record.id, 'line': 'fetch origin'},
        ]),
      );
    });

    test(
      'a name taken in the project is refused before anything else',
      () async {
        docker.psResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'other\ndev\n',
          stderr: '',
        );

        await expectLater(
          service().create(
            project: 'proj-1',
            name: 'dev',
            checkout: checkout.path,
          ),
          throwsA(
            isA<OrbNameTakenError>()
                .having((e) => e.project, 'project', 'proj-1')
                .having((e) => e.name, 'name', 'dev'),
          ),
        );
        expect(docker.runArgs, [
          [
            'ps',
            '-a',
            '--filter',
            'label=ocb.orb=true',
            '--filter',
            'label=ocb.project=proj-1',
            '--format',
            '{{.Label "ocb.name"}}',
          ],
        ]);
        expect(docker.spawnArgs, isEmpty);
        expect(git.calls, isEmpty);
      },
    );

    test('a project with no remote is refused', () async {
      git.results['${checkout.path} remote get-url origin'] =
          const GitCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'error: No remote named origin',
          );

      await expectLater(
        service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.noRemote,
          ),
        ),
      );
      expect(docker.runArgs, hasLength(1)); // The name-taken ps only.
    });

    test('a non-GitHub remote is refused', () async {
      git.results['${checkout.path} remote get-url origin'] =
          const GitCliResult(
            exitCode: 0,
            stdout: 'https://gitlab.com/acme/app.git\n',
            stderr: '',
          );

      await expectLater(
        service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.nonGithubRemote,
          ),
        ),
      );
      expect(docker.runArgs, hasLength(1));
    });

    test('a missing git identity is refused only when the repo AND the global '
        'config lack it (issue #240)', () async {
      // The setUp scripts both layers (repo at the checkout, global at
      // $HOME); both answers are now "no such config".
      git.results.remove('${checkout.path} config user.name');
      git.results.remove('${checkout.path} config user.email');
      git.results.remove('${home.path} config user.name');
      git.results.remove('${home.path} config user.email');

      await expectLater(
        service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        ),
        throwsA(
          isA<OrbRefusalError>()
              .having((e) => e.code, 'code', OrbRefusalError.missingGitIdentity)
              .having(
                (e) => e.message,
                'message',
                'no git identity in the project checkout or the global '
                    'git config (user.name / user.email) — the orb '
                    'commits as the checkout identity (spec §3.1); set '
                    'it and retry',
              ),
        ),
      );
      // The reads ran at the checkout (git falls back to the global
      // config on its own — there is no $HOME probe).
      expect(
        git.calls.where((c) => c.$2.first == 'config' && c.$1 == checkout.path),
        hasLength(2),
      );
      expect(git.calls.where((c) => c.$1 != checkout.path), isEmpty);
      expect(docker.runArgs, hasLength(1));
    });

    test('the identity is the checkout git identity: repo-local wins over the '
        'global (issue #240)', () async {
      checkoutEnv();
      hostConfig();
      const password = 'pw-ident-123';
      final http = await HttpServer.bind('127.0.0.1', 0);
      http.listen((request) {
        final auth = request.headers.value('authorization') ?? '';
        request.response.statusCode =
            auth == 'Basic ${base64.encode(utf8.encode('opencode:$password'))}'
            ? 200
            : 401;
        unawaited(request.response.close());
      });
      docker.ports =
          '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
      docker.logs = 'server password $password\n';

      await service().create(
        project: 'proj-1',
        name: 'dev',
        checkout: checkout.path,
      );
      await http.close(force: true);

      // The repo-pinned values (the GitHub noreply address) beat the
      // different global ones (the setUp default).
      final create = docker.runArgs.firstWhere((a) => a.first == 'create');
      expect(
        create,
        containsAllInOrder([
          '-e',
          'ORB_GIT_NAME=HeinTouchableFR',
          '-e',
          'ORB_GIT_EMAIL=HeinTouchableFR@users.noreply.github.com',
        ]),
      );
      // The read ran at the checkout, never at $HOME.
      expect(git.calls.where((c) => c.$2.first == 'config'), hasLength(2));
      for (final call in git.calls) {
        expect(call.$1, checkout.path);
      }
    });

    test(
      'a global-only identity falls back to the global value (issue #240)',
      () async {
        checkoutEnv();
        hostConfig();
        const password = 'pw-global-123';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          final auth = request.headers.value('authorization') ?? '';
          request.response.statusCode =
              auth ==
                  'Basic ${base64.encode(utf8.encode('opencode:$password'))}'
              ? 200
              : 401;
          unawaited(request.response.close());
        });
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
        docker.logs = 'server password $password\n';

        // The repo pins nothing: the reads fall back to the global layer.
        git.results.remove('${checkout.path} config user.name');
        git.results.remove('${checkout.path} config user.email');

        final record = await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        );
        await http.close(force: true);

        // The global value is used for both keys.
        final create = docker.runArgs.firstWhere((a) => a.first == 'create');
        expect(
          create,
          containsAllInOrder([
            '-e',
            'ORB_GIT_NAME=Lhomme Aymeric',
            '-e',
            'ORB_GIT_EMAIL=aymeric@example.com',
          ]),
        );
        expect(record.state, 'running');
      },
    );

    test(
      'a seeded create passes ORB_BASE_BRANCH and the ocb.base label',
      () async {
        checkoutEnv();
        hostConfig();
        const password = 'pw-seed-123';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          final auth = request.headers.value('authorization') ?? '';
          request.response.statusCode =
              auth ==
                  'Basic ${base64.encode(utf8.encode('opencode:$password'))}'
              ? 200
              : 401;
          unawaited(request.response.close());
        });
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
        docker.logs = 'server password $password\n';

        final record = await service().create(
          project: 'proj-1',
          name: 'variant',
          checkout: checkout.path,
          base: 'orb/seedid',
        );
        await http.close(force: true);

        expect(record.base, 'orb/seedid');
        final create = docker.runArgs.firstWhere((a) => a.first == 'create');
        expect(
          create,
          containsAllInOrder(['-e', 'ORB_BASE_BRANCH=orb/seedid']),
        );
        expect(create, containsAllInOrder(['-l', 'ocb.base=orb/seedid']));
        for (final suffix in const ['workspace', 'data']) {
          final volume = docker.runArgs.firstWhere(
            (a) => a.first == 'volume' && a[3] == 'orb-${record.id}-$suffix',
          );
          expect(volume, contains('--label'));
          expect(volume, contains('ocb.base=orb/seedid'));
        }
      },
    );

    test(
      'seedBranch: a stopped seed with a pushed branch resolves its branch',
      () async {
        // The seed's row: a stopped orb of the project.
        docker.psResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'orb-seed9\n',
          stderr: '',
        );
        docker.containerLabelsResult = DockerCliResult(
          exitCode: 0,
          stdout: jsonEncode({
            'ocb.orb': 'true',
            'ocb.id': 'seed9',
            'ocb.name': 'parent',
            'ocb.project': 'proj-1',
            'ocb.branch': 'orb/seed9',
            'ocb.created': '2026-11-04T00:00:00.000Z',
          }),
          stderr: '',
        );
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'exited\n',
          stderr: '',
        );
        docker.volumeLsResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'orb-seed9-workspace\norb-seed9-data\n',
          stderr: '',
        );
        docker.volumeInspectResult = DockerCliResult(
          exitCode: 0,
          stdout: [
            for (final _ in [0, 1])
              jsonEncode({
                'ocb.orb': 'true',
                'ocb.id': 'seed9',
                'ocb.name': 'parent',
                'ocb.project': 'proj-1',
                'ocb.branch': 'orb/seed9',
                'ocb.created': '2026-11-04T00:00:00.000Z',
              }),
          ].join('\n'),
          stderr: '',
        );
        // ls-remote finds the branch on the remote (the parent may be
        // stopped — the probe never touches the container).
        git.results['${checkout.path} ls-remote --heads origin orb/seed9'] =
            const GitCliResult(
              exitCode: 0,
              stdout: 'deadbeef\trefs/heads/orb/seed9\n',
              stderr: '',
            );

        final base = await service().seedBranch(
          project: 'proj-1',
          seed: 'parent',
          checkout: checkout.path,
        );
        expect(base, 'orb/seed9');
        // The probe ran from the project checkout, against origin.
        expect(git.calls.last.$1, checkout.path);
        expect(git.calls.last.$2, [
          'ls-remote',
          '--heads',
          'origin',
          'orb/seed9',
        ]);
      },
    );

    test('seedBranch: a branch never pushed is refused', () async {
      docker.psResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-seed9\n',
        stderr: '',
      );
      docker.containerLabelsResult = DockerCliResult(
        exitCode: 0,
        stdout: jsonEncode({
          'ocb.orb': 'true',
          'ocb.id': 'seed9',
          'ocb.name': 'parent',
          'ocb.project': 'proj-1',
          'ocb.branch': 'orb/seed9',
          'ocb.created': '2026-11-04T00:00:00.000Z',
        }),
        stderr: '',
      );
      docker.stateResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'exited\n',
        stderr: '',
      );
      docker.volumeLsResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-seed9-workspace\norb-seed9-data\n',
        stderr: '',
      );
      docker.volumeInspectResult = DockerCliResult(
        exitCode: 0,
        stdout:
            '${jsonEncode({'ocb.orb': 'true', 'ocb.id': 'seed9', 'ocb.name': 'parent', 'ocb.project': 'proj-1', 'ocb.branch': 'orb/seed9', 'ocb.created': '2026-11-04T00:00:00.000Z'})}\n'
            '${jsonEncode({'ocb.orb': 'true', 'ocb.id': 'seed9', 'ocb.name': 'parent', 'ocb.project': 'proj-1', 'ocb.branch': 'orb/seed9', 'ocb.created': '2026-11-04T00:00:00.000Z'})}',
        stderr: '',
      );
      // The remote has no such branch (no commits pushed): empty output.
      git.results['${checkout.path} ls-remote --heads origin orb/seed9'] =
          const GitCliResult(exitCode: 0, stdout: '', stderr: '');

      await expectLater(
        service().seedBranch(
          project: 'proj-1',
          seed: 'parent',
          checkout: checkout.path,
        ),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.seedNotPushed,
          ),
        ),
      );
    });

    test('seedBranch: no orb with that name resolves null', () async {
      final base = await service().seedBranch(
        project: 'proj-1',
        seed: 'ghost',
        checkout: checkout.path,
      );
      expect(base, isNull);
      // No remote probe ran for a nonexistent seed.
      expect(git.calls.where((c) => c.$2.first == 'ls-remote'), isEmpty);
    });

    test(
      'a container exiting during boot is an OrbBootError with the tail',
      () async {
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'exited\n',
          stderr: '',
        );
        docker.logs = 'cloning the remote\nfatal: repository not found\n';

        await expectLater(
          service().create(
            project: 'proj-1',
            name: 'dev',
            checkout: checkout.path,
          ),
          throwsA(
            isA<OrbBootError>()
                .having(
                  (e) => e.detail,
                  'detail',
                  'the orb container exited during boot',
                )
                .having((e) => e.logTail, 'logTail', [
                  'cloning the remote',
                  'fatal: repository not found',
                ]),
          ),
        );
        expect(docker.spawned[0].killed, isTrue);
      },
    );

    test(
      'a boot exiting at the shell probe names the reason (issue #149)',
      () async {
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'exited\n',
          stderr: '',
        );
        docker.logs =
            '[orb] stage: shell\n'
            '[orb] FATAL: no usable shell — the agent could not run a '
            'command\n[orb] shell: tried sh -c \'printf ok\'\n'
            '[orb] shell: exit 127\n';

        await expectLater(
          service().create(
            project: 'proj-1',
            name: 'dev',
            checkout: checkout.path,
          ),
          throwsA(
            isA<OrbBootError>().having(
              (e) => e.detail,
              'detail',
              contains('no usable shell'),
            ),
          ),
        );
      },
    );

    test('a boot that never comes up times out', () async {
      docker.logs = 'starting...'; // No `server password` line, ever.

      await expectLater(
        service(bootTimeout: const Duration(milliseconds: 300))
            .create(project: 'proj-1', name: 'dev', checkout: checkout.path),
        throwsA(
          isA<OrbBootError>().having(
            (e) => e.detail,
            'detail',
            startsWith('the orb did not come up within'),
          ),
        ),
      );
      expect(docker.spawned[0].killed, isTrue);
    });

    test('a create that fails after the container was created removes it — '
        'the spawn atomicity (issue #757, part 1)', () async {
      // The boot-exit shape (the container exists, the boot fails): the
      // create must not leave the container behind — a failed spawn's
      // container survives as an orphan with no creating-edge record,
      // permanently outside every spawn tree (#757's cascade).
      docker.stateResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'exited\n',
        stderr: '',
      );
      docker.logs = 'cloning the remote\nfatal: repository not found\n';

      await expectLater(
        service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        ),
        throwsA(isA<OrbBootError>()),
      );

      // The container the create made is removed (best-effort cleanup):
      // the `rm -f orb-<id>` ran, keyed on the same id the create minted.
      final create = docker.runArgs.firstWhere((a) => a.first == 'create');
      final container = create[2];
      final id = container.substring('orb-'.length);
      expect(docker.runArgs.where((a) => a.first == 'rm').toList(), [
        ['rm', '-f', container],
      ], reason: 'the failed create removed the container it created');
      expect(container, 'orb-$id');
    });

    test('a successful create never removes its container (the cleanup is the '
        'failure window only, issue #757, part 1)', () async {
      checkoutEnv();
      hostConfig();
      const password = 'pw-secret-123';
      final http = await HttpServer.bind('127.0.0.1', 0);
      http.listen((request) {
        request.response.statusCode = 200;
        unawaited(request.response.close());
      });
      docker.ports =
          '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
      docker.logs = 'server password $password\n';

      await service().create(
        project: 'proj-1',
        name: 'dev',
        checkout: checkout.path,
      );
      await http.close(force: true);

      expect(
        docker.runArgs.where((a) => a.first == 'rm'),
        isEmpty,
        reason: 'a booted orb is never removed by the create path',
      );
    });

    test('a descriptor that does not accept yet is retried until it does', () async {
      const password = 'pw';
      final http = await HttpServer.bind('127.0.0.1', 0);
      var requests = 0;
      http.listen((request) {
        requests++;
        // The first hit is refused (the server not accepting yet); after
        // it, the auth verifies.
        final accept = requests > 1;
        final auth = request.headers.value('authorization') ?? '';
        request.response.statusCode =
            accept &&
                auth ==
                    'Basic ${base64.encode(utf8.encode('opencode:$password'))}'
            ? 200
            : 401;
        unawaited(request.response.close());
      });
      final port = http.port;
      docker.ports = '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
      docker.logs = 'server password $password\n';

      final record = await service().create(
        project: 'proj-1',
        name: 'dev',
        checkout: checkout.path,
      );
      await http.close(force: true);

      expect(requests, greaterThan(1));
      expect(record.url, 'http://127.0.0.1:$port');
    });

    test('list composes running, stopped, broken, and orphan rows', () async {
      const created = '2026-11-04T00:00:00.000Z';
      String labels(String id, String name) => jsonEncode({
        'ocb.orb': 'true',
        'ocb.id': id,
        'ocb.name': name,
        'ocb.project': 'p1',
        'ocb.branch': 'orb/$id',
        'ocb.created': created,
      });

      const a = 'aaaaaaaaaaaaaaaa';
      const b = 'bbbbbbbbbbbbbbbb';
      const c = 'cccccccccccccccc';
      const d = 'dddddddddddddddd';
      const e = 'eeeeeeeeeeeeeeee';
      docker.psResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-$a\norb-$b\norb-$c\norb-$d\n',
        stderr: '',
      );
      docker.containerLabelsResult = DockerCliResult(
        exitCode: 0,
        stdout:
            '${labels(a, 'dev')}\n${labels(b, 'beta')}\n'
            '${labels(c, 'gamma')}\n${labels(d, 'delta')}\n',
        stderr: '',
      );
      docker.stateResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'running\nstopped\nstopped\nstopped\n',
        stderr: '',
      );
      docker.ports = '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"39999"}]}\nnull\nnull\nnull\n';
      // a's full log carries the password line, so it is `running` (not
      // `preparing`).
      docker.containerLogs['orb-$a'] =
          '[orb] stage: ready\nserver password pw\n';
      // c has no workspace volume (broken:workspace), d has its volumes but
      // its state dir is removed (broken:state), e's volumes have no
      // container (orphan), b's state dir exists (clean stopped).
      docker.volumeLsResult = DockerCliResult(
        exitCode: 0,
        stdout:
            'orb-$a-workspace\norb-$a-data\norb-$b-workspace\norb-$b-data\n'
            'orb-$d-workspace\norb-$d-data\norb-$e-workspace\norb-$e-data\n',
        stderr: '',
      );
      docker.volumeInspectResult = DockerCliResult(
        exitCode: 0,
        stdout: [
          for (final (id, name) in [
            (a, 'dev'),
            (a, 'dev'),
            (b, 'beta'),
            (b, 'beta'),
            (d, 'delta'),
            (d, 'delta'),
            (e, 'epsilon'),
            (e, 'epsilon'),
          ])
            labels(id, name),
        ].join('\n'),
        stderr: '',
      );
      Directory(joinUnderHome(stateRoot.path, b)).createSync(recursive: true);

      final rows = await service().list();

      expect(rows, [
        OrbRecord(
          id: a,
          name: 'dev',
          project: 'p1',
          branch: 'orb/$a',
          state: 'running',
          created: created,
          url: 'http://127.0.0.1:39999',
        ),
        OrbRecord(
          id: b,
          name: 'beta',
          project: 'p1',
          branch: 'orb/$b',
          state: 'stopped',
          created: created,
        ),
        OrbRecord(
          id: c,
          name: 'gamma',
          project: 'p1',
          branch: 'orb/$c',
          state: 'broken:workspace',
          created: created,
        ),
        OrbRecord(
          id: d,
          name: 'delta',
          project: 'p1',
          branch: 'orb/$d',
          state: 'broken:state',
          created: created,
        ),
        OrbRecord(
          id: e,
          name: 'epsilon',
          project: 'p1',
          branch: 'orb/$e',
          state: 'orphan',
          created: created,
        ),
      ]);
    });

    test(
      'the list row carries the recorded image tag; a legacy orb carries none',
      () async {
        const created = '2026-11-04T00:00:00.000Z';
        String labels(String id, String name, {String? image}) => jsonEncode({
          'ocb.orb': 'true',
          'ocb.id': id,
          'ocb.name': name,
          'ocb.project': 'p1',
          'ocb.branch': 'orb/$id',
          'ocb.created': created,
          'ocb.image': ?image,
        });

        const a = 'aaaaaaaaaaaaaaaa';
        const b = 'bbbbbbbbbbbbbbbb';
        docker.psResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'orb-$a\norb-$b\n',
          stderr: '',
        );
        docker.containerLabelsResult = DockerCliResult(
          exitCode: 0,
          // a was created from the `web-stack` preset (issue #853 stamped
          // its `ocb.image` label at create); b is a legacy orb kept on
          // the retired all-in-one image — no label recorded (issue #875:
          // the row carries the tag the label holds, and none otherwise).
          stdout:
              '${labels(a, 'dev', image: 'orb:web-stack-abc123def456')}\n'
              '${labels(b, 'beta')}\n',
          stderr: '',
        );
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'stopped\nstopped\n',
          stderr: '',
        );
        docker.ports = 'null\nnull\n';
        docker.volumeLsResult = DockerCliResult(
          exitCode: 0,
          stdout:
              'orb-$a-workspace\norb-$a-data\norb-$b-workspace\norb-$b-data\n',
          stderr: '',
        );
        Directory(joinUnderHome(stateRoot.path, a)).createSync(recursive: true);
        Directory(joinUnderHome(stateRoot.path, b)).createSync(recursive: true);

        final rows = await service().list();

        expect(rows.map((row) => row.image), [
          'orb:web-stack-abc123def456',
          null,
        ]);
      },
    );

    test(
      'list marks a not-yet-booted container as preparing with the stage',
      () async {
        const created = '2026-11-04T00:00:00.000Z';
        String labels(String id, String name) => jsonEncode({
          'ocb.orb': 'true',
          'ocb.id': id,
          'ocb.name': name,
          'ocb.project': 'p1',
          'ocb.branch': 'orb/$id',
          'ocb.created': created,
        });

        const a = 'aaaaaaaaaaaaaaaa';
        const b = 'bbbbbbbbbbbbbbbb';
        docker.psResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'orb-$a\norb-$b\n',
          stderr: '',
        );
        docker.containerLabelsResult = DockerCliResult(
          exitCode: 0,
          stdout: '${labels(a, 'dev')}\n${labels(b, 'beta')}\n',
          stderr: '',
        );
        // a was created but never started; b is running but its boot is
        // still in flight (no `server password` line yet, last stage
        // `installing`).
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'created\nrunning\n',
          stderr: '',
        );
        docker.ports = 'null\nnull\n';
        docker.containerLogs['orb-$b'] =
            '[orb] stage: cloning\n[orb] stage: installing\n';
        docker.volumeLsResult = DockerCliResult(
          exitCode: 0,
          stdout:
              'orb-$a-workspace\norb-$a-data\norb-$b-workspace\norb-$b-data\n',
          stderr: '',
        );

        final rows = await service().list();

        expect(rows, [
          const OrbRecord(
            id: a,
            name: 'dev',
            project: 'p1',
            branch: 'orb/$a',
            state: 'preparing',
            created: created,
          ),
          const OrbRecord(
            id: b,
            name: 'beta',
            project: 'p1',
            branch: 'orb/$b',
            state: 'preparing:installing',
            created: created,
          ),
        ]);
      },
    );

    test('list surfaces an orb whose boot died at the shell probe as '
        'broken:shell with the reason (issue #149)', () async {
      const created = '2026-11-04T00:00:00.000Z';
      String labels(String id, String name) => jsonEncode({
        'ocb.orb': 'true',
        'ocb.id': id,
        'ocb.name': name,
        'ocb.project': 'p1',
        'ocb.branch': 'orb/$id',
        'ocb.created': created,
      });

      const a = 'aaaaaaaaaaaaaaaa';
      const b = 'bbbbbbbbbbbbbbbb';
      docker.psResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-$a\norb-$b\n',
        stderr: '',
      );
      docker.containerLabelsResult = DockerCliResult(
        exitCode: 0,
        stdout: '${labels(a, 'dev')}\n${labels(b, 'beta')}\n',
        stderr: '',
      );
      // Both exited; a's boot failed at the shell probe (the entrypoint left
      // the marker), b is a plain stopped orb.
      docker.stateResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'exited\nexited\n',
        stderr: '',
      );
      docker.ports = 'null\nnull\n';
      docker.volumeLsResult = DockerCliResult(
        exitCode: 0,
        stdout:
            'orb-$a-workspace\norb-$a-data\norb-$b-workspace\norb-$b-data\n',
        stderr: '',
      );
      Directory(joinUnderHome(stateRoot.path, a)).createSync(recursive: true);
      Directory(joinUnderHome(stateRoot.path, b)).createSync(recursive: true);
      File(joinUnderHome(stateRoot.path, '$a/no-shell'))
          .writeAsStringSync("no usable shell: sh -c 'printf ok' exited 127\n");

      final rows = await service().list();

      final byId = {for (final row in rows) row.id: row};
      expect(byId[a]!.state, 'broken:shell');
      expect(byId[a]!.bootReason, contains('no usable shell'));
      expect(byId[a]!.url, isNull);
      expect(byId[b]!.state, 'stopped');
      expect(byId[b]!.bootReason, isNull);
    });

    test('list with includePr enriches the rows with their PR', () async {
      const created = '2026-11-04T00:00:00.000Z';
      String labels(String id, String name) => jsonEncode({
        'ocb.orb': 'true',
        'ocb.id': id,
        'ocb.name': name,
        'ocb.project': 'p1',
        'ocb.branch': 'orb/$id',
        'ocb.created': created,
      });

      const a = 'aaaaaaaaaaaaaaaa';
      const b = 'bbbbbbbbbbbbbbbb';
      docker.psResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-$a\norb-$b\n',
        stderr: '',
      );
      docker.containerLabelsResult = DockerCliResult(
        exitCode: 0,
        stdout: '${labels(a, 'dev')}\n${labels(b, 'beta')}\n',
        stderr: '',
      );
      docker.stateResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'running\nrunning\n',
        stderr: '',
      );
      docker.ports = 'null\nnull\n';
      final log = 'server password pw\n';
      docker.containerLogs['orb-$a'] = log;
      docker.containerLogs['orb-$b'] = log;
      docker.volumeLsResult = const DockerCliResult(
        exitCode: 0,
        stdout: '',
        stderr: '',
      );

      final gh = _FakeGh();
      gh.results['pr view orb/$a --repo acme/app --json state,url'] =
          const GitCliResult(
            exitCode: 0,
            stdout:
                '{"state":"OPEN","url":"https://github.com/acme/app/pull/7"}',
            stderr: '',
          );
      gh.results['pr view orb/$b --repo acme/app --json state,url'] =
          const GitCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'no pull requests found',
          );

      final rows = await service(
        gh: gh.run,
        repoFor: (projectId) async => projectId == 'p1' ? 'acme/app' : null,
      ).list(includePr: true);

      expect(rows, [
        const OrbRecord(
          id: a,
          name: 'dev',
          project: 'p1',
          branch: 'orb/$a',
          state: 'running',
          created: created,
          pr: OrbPr(state: 'open', url: 'https://github.com/acme/app/pull/7'),
        ),
        const OrbRecord(
          id: b,
          name: 'beta',
          project: 'p1',
          branch: 'orb/$b',
          state: 'running',
          created: created,
        ),
      ]);
      expect(gh.args, hasLength(2));
    });

    test('list without includePr never queries gh', () async {
      const created = '2026-11-04T00:00:00.000Z';
      const a = 'aaaaaaaaaaaaaaaa';
      docker.psResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-$a\n',
        stderr: '',
      );
      docker.containerLabelsResult = DockerCliResult(
        exitCode: 0,
        stdout: jsonEncode({
          'ocb.orb': 'true',
          'ocb.id': a,
          'ocb.name': 'dev',
          'ocb.project': 'p1',
          'ocb.branch': 'orb/$a',
          'ocb.created': created,
        }),
        stderr: '',
      );
      docker.stateResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'running\n',
        stderr: '',
      );
      docker.ports = 'null\n';
      docker.containerLogs['orb-$a'] = 'server password pw\n';
      docker.volumeLsResult = const DockerCliResult(
        exitCode: 0,
        stdout: '',
        stderr: '',
      );

      final gh = _FakeGh();

      final rows = await service(
        gh: gh.run,
        repoFor: (projectId) async => 'acme/app',
      ).list();

      expect(gh.args, isEmpty);
      expect(rows.single.pr, isNull);
    });

    group('the staged gh credentials (issue #120)', () {
      /// The host gh answers the status probe and the token read (the
      /// keyring case: the mounted `hosts.yml` carries no token, the bridge
      /// injects the host's token as a container-local gh config).
      _FakeGh hostGh({String token = 'gho_SECRET\n'}) {
        final gh = _FakeGh();
        gh.results['auth status --json hosts'] = const GitCliResult(
          exitCode: 0,
          stdout:
              '{"hosts":{"github.com":[{"state":"success","active":true,'
              '"host":"github.com","login":"dev","tokenSource":"keyring"}]}}',
          stderr: '',
        );
        gh.results['auth token --user dev'] = GitCliResult(
          exitCode: 0,
          stdout: token,
          stderr: '',
        );
        return gh;
      }

      Future<({String id, _FakeGh gh})> createWithGh(_FakeGh gh) async {
        const password = 'pw';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          request.response.statusCode = 200;
          unawaited(request.response.close());
        });
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
        docker.logs = 'server password $password\n';
        await service(gh: gh.run)
            .create(project: 'proj-1', name: 'dev', checkout: checkout.path);
        await http.close(force: true);
        final container = docker.runArgs.firstWhere((a) => a.first == 'create');
        return (id: container[2].substring('orb-'.length), gh: gh);
      }

      test(
        'create stages a container-local gh config from the host token',
        () async {
          // The bridge reads the host's gh state (which reaches the
          // keyring) and stages a container-local gh config on the state
          // dir mount — the orb's gh (and the push credential helper)
          // read the staged config, not the tokenless mount.
          final (id: id, gh: gh) = await createWithGh(hostGh());
          expect(
            gh.args
                .map((a) => a.join(' '))
                .where(
                  (a) =>
                      a == 'auth status --json hosts' ||
                      a == 'auth token --user dev',
                )
                .toList(),
            ['auth status --json hosts', 'auth token --user dev'],
          );
          final hosts = File(joinUnderHome(stateRoot.path, '$id/gh/hosts.yml'));
          expect(hosts.existsSync(), isTrue);
          expect(
            hosts.readAsStringSync(),
            allOf([
              contains('github.com:'),
              contains('oauth_token: gho_SECRET'),
              contains('user: dev'),
            ]),
          );
        },
      );

      test('a create without a host gh runner stages nothing (never '
          'refuses)', () async {
        // No gh on the host PATH: the ssh mount can still carry the push —
        // creation proceeds, nothing is staged.
        const password = 'pw';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          request.response.statusCode = 200;
          unawaited(request.response.close());
        });
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
        docker.logs = 'server password $password\n';
        await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        );
        await http.close(force: true);
        final create = docker.runArgs.firstWhere((a) => a.first == 'create');
        final id = create[2].substring('orb-'.length);
        expect(
          Directory(joinUnderHome(stateRoot.path, '$id/gh')).existsSync(),
          isFalse,
        );
      });

      test('a login whose token is gone stages nothing and is flagged '
          '(issue #145)', () async {
        final gh = _FakeGh();
        gh.results['auth status --json hosts'] = const GitCliResult(
          exitCode: 0,
          stdout:
              '{"hosts":{"github.com":[{"state":"success","active":true,'
              '"host":"github.com","login":"dev","tokenSource":"keyring"}]}}',
          stderr: '',
        );
        gh.results['auth token --user dev'] = const GitCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'no oauth token found for github.com',
        );
        final (id: id, gh: _) = await createWithGh(gh);
        expect(
          Directory(joinUnderHome(stateRoot.path, '$id/gh')).existsSync(),
          isFalse,
        );
        final marker = File(
          joinUnderHome(stateRoot.path, '$id/gh-auth-failed'),
        );
        expect(marker.existsSync(), isTrue);
        expect(
          marker.readAsStringSync(),
          contains('no oauth token found for github.com'),
        );
      });

      test('a logged-in host gh whose config file already carries a token '
          'still gets the injection (one mechanism)', () async {
        // The bridge never parses the mounted file: whenever the host gh
        // can produce a token for github.com, the container-local config
        // is staged — the mount may carry a stale token, the staged copy
        // is host-authoritative.
        final (id: id, gh: _) = await createWithGh(hostGh());
        expect(
          File(joinUnderHome(stateRoot.path, '$id/gh/hosts.yml')).existsSync(),
          isTrue,
        );
        expect(
          File(joinUnderHome(stateRoot.path, '$id/gh-auth-failed'))
              .existsSync(),
          isFalse,
        );
      });

      test('a multi-credential keyring stages the ACTIVE login\'s token, not '
          'the first entry\'s (issue #145)', () async {
        // The host keeps several credentials in the keyring; gh lists them
        // in an order that need not put the active one first. The staged
        // file must carry the active login and its token — the wrong token
        // is exactly the "401 in the orb, the host is fine" report.
        final gh = _FakeGh();
        gh.results['auth status --json hosts'] = const GitCliResult(
          exitCode: 0,
          stdout:
              '{"hosts":{"github.com":['
              '{"state":"success","active":false,"host":"github.com",'
              '"login":"stale","tokenSource":"keyring"},'
              '{"state":"success","active":true,"host":"github.com",'
              '"login":"dev","tokenSource":"keyring"},'
              '{"state":"success","active":false,"host":"github.com",'
              '"login":"older","tokenSource":"keyring"}]}}',
          stderr: '',
        );
        gh.results['auth token --user dev'] = const GitCliResult(
          exitCode: 0,
          stdout: 'gho_SECRET\n',
          stderr: '',
        );

        final (id: id, gh: _) = await createWithGh(gh);
        final staged = await File(
          joinUnderHome(stateRoot.path, '$id/gh/hosts.yml'),
        ).readAsString();

        expect(staged, contains('oauth_token: gho_SECRET'));
        expect(staged, contains('user: dev'));

        expect(
          gh.args.map((a) => a.join(' ')),
          contains('auth token --user dev'),
          reason: 'the token read is scoped to the ACTIVE login',
        );
      });

      test('a host gh whose token read fails leaves no silent marker: the '
          'orb is flagged gh-auth-failed at boot (issue #145)', () async {
        // The staging degrades SILENTLY today: `gh auth token` fails in the
        // bridge (no keyring on its session bus, a rotated-out login…), we
        // return without a word, the orb boots with just the tokenless
        // read-only mount and the agent discovers a dead gh mid-task —
        // every API call answering 401. The failure must land on the orb's
        // state dir at boot instead, like the push marker (#120).
        final gh = _FakeGh();
        gh.results['auth status --json hosts'] = const GitCliResult(
          exitCode: 0,
          stdout:
              '{"hosts":{"github.com":[{"state":"success","active":true,'
              '"host":"github.com","login":"dev","tokenSource":"keyring"}]}}',
          stderr: '',
        );
        gh.results['auth token --user dev'] = const GitCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'The token in default is invalid.',
        );

        final (id: id, gh: _FakeGh()) = await createWithGh(gh);

        expect(
          File(joinUnderHome(stateRoot.path, '$id/gh-auth-failed'))
              .existsSync(),
          isTrue,
          reason: 'a silent stage failure must surface, not be swallowed',
        );
        expect(
          File(joinUnderHome(stateRoot.path, '$id/gh/hosts.yml')).existsSync(),
          isFalse,
        );
      });
    });

    group('the provider-credential sync (issue #138)', () {
      /// A fake orb server script: answers `GET /api/credential` with
      /// [stored] and records every `POST /api/credential` body. Requests
      /// to any other path answer 200 (the descriptor verification).
      Future<({HttpServer http, List<Map<String, Object?>> posts})> orbServer({
        List<Map<String, Object?>> stored = const [],
      }) async {
        final posts = <Map<String, Object?>>[];
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          if (request.uri.path == '/api/credential' &&
              request.method == 'GET') {
            request.response
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'data': stored}));
          } else if (request.uri.path == '/api/credential' &&
              request.method == 'POST') {
            unawaited(
              request
                  .cast<List<int>>()
                  .transform(const Utf8Decoder())
                  .join()
                  .then((body) {
                    posts.add(jsonDecode(body) as Map<String, Object?>);
                    request.response.statusCode = 200;
                    unawaited(request.response.close());
                  }),
            );
            return;
          } else {
            request.response.statusCode = 200;
          }
          unawaited(request.response.close());
        });
        return (http: http, posts: posts);
      }

      void bootAgainst(int port) {
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"$port"}]}';
        docker.logs = 'server password pw\n';
      }

      test('create pushes the host credentials into the orb server', () async {
        hostConfig(withPlugins: false);
        final (http: http, posts: posts) = await orbServer();
        bootAgainst(http.port);
        var reads = 0;
        final record = await service(
          hostCredentials: () async {
            reads++;
            return const [
              OrbCredential(
                integrationId: 'amd',
                value: {'type': 'key', 'key': 'rc-secret'},
                label: 'AMD',
              ),
            ];
          },
        ).create(project: 'proj-1', name: 'dev', checkout: checkout.path);
        await http.close(force: true);

        expect(record.state, 'running');
        expect(reads, 1);
        expect(posts, [
          {
            'integrationID': 'amd',
            'value': {'type': 'key', 'key': 'rc-secret'},
            'activate': true,
            'label': 'AMD',
          },
        ]);
      });

      test(
        'a credential the orb already holds unchanged is not reposted',
        () async {
          hostConfig(withPlugins: false);
          final (http: http, posts: posts) = await orbServer(
            stored: const [
              {
                'id': 'cred-1',
                'integrationID': 'amd',
                'label': 'AMD',
                'active': true,
                'value': {'type': 'key', 'key': 'rc-secret'},
              },
            ],
          );
          bootAgainst(http.port);
          await service(
            hostCredentials: () async => const [
              OrbCredential(
                integrationId: 'amd',
                value: {'type': 'key', 'key': 'rc-secret'},
                label: 'AMD',
              ),
            ],
          ).create(project: 'proj-1', name: 'dev', checkout: checkout.path);
          await http.close(force: true);
          expect(posts, isEmpty);
        },
      );

      test('a rotated host value IS reposted (host-authoritative)', () async {
        hostConfig(withPlugins: false);
        final (http: http, posts: posts) = await orbServer(
          stored: const [
            {
              'id': 'cred-1',
              'integrationID': 'amd',
              'active': true,
              'value': {'type': 'key', 'key': 'old-key'},
            },
          ],
        );
        bootAgainst(http.port);
        await service(
          hostCredentials: () async => const [
            OrbCredential(
              integrationId: 'amd',
              value: {'type': 'key', 'key': 'new-key'},
            ),
          ],
        ).create(project: 'proj-1', name: 'dev', checkout: checkout.path);
        await http.close(force: true);
        expect(posts.single['value'], {'type': 'key', 'key': 'new-key'});
        expect(posts.single['activate'], true);
      });

      test(
        'no host credentials: the create proceeds, nothing is posted',
        () async {
          hostConfig(withPlugins: false);
          final (http: http, posts: posts) = await orbServer();
          bootAgainst(http.port);
          final events = <Map<String, Object?>>[];
          final record = await service(
            emit: (payload) =>
                events.add(jsonDecode(payload) as Map<String, Object?>),
            hostCredentials: () async => const [],
          ).create(project: 'proj-1', name: 'dev', checkout: checkout.path);
          await http.close(force: true);
          expect(record.state, 'running');
          expect(posts, isEmpty);
          // No warning: an empty host store is not a failure.
          expect(
            events
                .map(
                  (e) => '${(e['data'] as Map<String, Object?>)['line'] ?? ''}',
                )
                .where((l) => l.contains('credential')),
            isEmpty,
          );
        },
      );

      test('a failing host read never fails the boot — it warns', () async {
        hostConfig(withPlugins: false);
        final (http: http, posts: posts) = await orbServer();
        bootAgainst(http.port);
        final events = <Map<String, Object?>>[];
        final record = await service(
          emit: (payload) =>
              events.add(jsonDecode(payload) as Map<String, Object?>),
          hostCredentials: () async => throw StateError('descriptor gone'),
        ).create(project: 'proj-1', name: 'dev', checkout: checkout.path);
        await http.close(force: true);
        expect(record.state, 'running');
        expect(posts, isEmpty);
        expect(
          events
              .map(
                (e) => '${(e['data'] as Map<String, Object?>)['line'] ?? ''}',
              )
              .where((l) => l.contains('credential sync')),
          isNotEmpty,
        );
      });

      test('the default reader takes the credentials from the host service '
          'descriptor', () async {
        hostConfig(withPlugins: false);
        // The host's shared-service descriptor + its credential route.
        final hostService = await HttpServer.bind('127.0.0.1', 0);
        hostService.listen((request) {
          if (request.uri.path == '/api/credential') {
            request.response
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'data': [
                    {
                      'id': 'cred-1',
                      'integrationID': 'amd',
                      'label': 'AMD',
                      'active': true,
                      'value': {'type': 'key', 'key': 'rc-secret'},
                    },
                  ],
                }),
              );
          } else {
            request.response.statusCode = 200;
          }
          unawaited(request.response.close());
        });
        Directory(joinUnderHome(home.path, '.local/state/opencode'))
            .createSync(recursive: true);
        File(joinUnderHome(home.path, '.local/state/opencode/service.json'))
            .writeAsStringSync(
              jsonEncode({
                'url': 'http://127.0.0.1:${hostService.port}',
                'password': 'host-pw',
              }),
            );
        final (http: http, posts: posts) = await orbServer();
        bootAgainst(http.port);
        // No hostCredentials seam: the descriptor-backed default reads.
        await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        );
        await http.close(force: true);
        await hostService.close(force: true);
        expect(posts, [
          {
            'integrationID': 'amd',
            'value': {'type': 'key', 'key': 'rc-secret'},
            'activate': true,
            'label': 'AMD',
          },
        ]);
      });
      test(
        'the default reader connects the descriptor url through the loopback '
        'form (issue #591)',
        () async {
          hostConfig(withPlugins: false);
          // The descriptor's url the opencode CLI (v2.5.1) records: the
          // LISTEN address. Connecting to 0.0.0.0 is invalid on Windows
          // (errno 10057), so the read must aim at 127.0.0.1 — the loopback
          // form of the wildcard. The fake server records the request's
          // Host: the raw form would carry `0.0.0.0:<port>`, the normalized
          // form `127.0.0.1:<port>`.
          final hostService = await HttpServer.bind('127.0.0.1', 0);
          String? hostHeader;
          hostService.listen((request) {
            hostHeader ??= request.headers.value('host');
            if (request.uri.path == '/api/credential') {
              request.response
                ..headers.contentType = ContentType.json
                ..write(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'cred-1',
                        'integrationID': 'amd',
                        'label': 'AMD',
                        'active': true,
                        'value': {'type': 'key', 'key': 'rc-secret'},
                      },
                    ],
                  }),
                );
            } else {
              request.response.statusCode = 200;
            }
            unawaited(request.response.close());
          });
          Directory(joinUnderHome(home.path, '.local/state/opencode'))
              .createSync(recursive: true);
          File(joinUnderHome(home.path, '.local/state/opencode/service.json'))
              .writeAsStringSync(
                jsonEncode({
                  'url': 'http://0.0.0.0:${hostService.port}',
                  'password': 'host-pw',
                }),
              );
          final (http: http, posts: posts) = await orbServer();
          bootAgainst(http.port);
          // No hostCredentials seam: the descriptor-backed default reads.
          await service().create(
            project: 'proj-1',
            name: 'dev',
            checkout: checkout.path,
          );
          await http.close(force: true);
          // The read succeeded (a raw 0.0.0.0 connect would fail on
          // Windows, and the Host header proves the authority the request
          // actually carried here), against the loopback form. Read before
          // closing: a closed server no longer answers `port`.
          expect(hostHeader, '127.0.0.1:${hostService.port}');
          expect(posts, [
            {
              'integrationID': 'amd',
              'value': {'type': 'key', 'key': 'rc-secret'},
              'activate': true,
              'label': 'AMD',
            },
          ]);
          await hostService.close(force: true);
        },
      );
    });

    group('the push-failure surfacing (issue #120)', () {
      Future<List<OrbRecord>> listTwoRunning({
        bool markerOnA = false,
        bool markerOnB = false,
      }) async {
        const created = '2026-11-04T00:00:00.000Z';
        const a = 'aaaaaaaaaaaaaaaa';
        const b = 'bbbbbbbbbbbbbbbb';
        String labels(String id, String name) => jsonEncode({
          'ocb.orb': 'true',
          'ocb.id': id,
          'ocb.name': name,
          'ocb.project': 'p1',
          'ocb.branch': 'orb/$id',
          'ocb.created': created,
        });
        docker.psResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'orb-$a\norb-$b\n',
          stderr: '',
        );
        docker.containerLabelsResult = DockerCliResult(
          exitCode: 0,
          stdout: '${labels(a, 'dev')}\n${labels(b, 'beta')}\n',
          stderr: '',
        );
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'running\nrunning\n',
          stderr: '',
        );
        docker.ports = 'null\nnull\n';
        docker.containerLogs['orb-$a'] = 'server password pw\n';
        docker.containerLogs['orb-$b'] = 'server password pw\n';
        docker.volumeLsResult = const DockerCliResult(
          exitCode: 0,
          stdout: '',
          stderr: '',
        );
        if (markerOnA) {
          Directory(joinUnderHome(stateRoot.path, a))
              .createSync(recursive: true);
          File(joinUnderHome(stateRoot.path, '$a/push-failed'))
              .writeAsStringSync(
                'git push origin HEAD:refs/heads/orb/$a failed\n',
              );
        }
        if (markerOnB) {
          Directory(joinUnderHome(stateRoot.path, b))
              .createSync(recursive: true);
          File(joinUnderHome(stateRoot.path, '$b/push-failed'))
              .writeAsStringSync('x\n');
        }
        return service().list();
      }

      test('a row whose state dir carries the push-failed marker is '
          'pushFailing', () async {
        final rows = await listTwoRunning(markerOnA: true);
        expect(rows.firstWhere((r) => r.name == 'dev').pushFailing, isTrue);
        expect(rows.firstWhere((r) => r.name == 'beta').pushFailing, isFalse);
      });

      test('a row without the marker is not pushFailing', () async {
        final rows = await listTwoRunning();
        expect(rows.every((r) => !r.pushFailing), isTrue);
      });
    });
    group('the gh-auth failure surfacing (issue #145)', () {
      Future<List<OrbRecord>> listTwoRunning({String? ghReasonOnA}) async {
        const created = '2026-11-04T00:00:00.000Z';
        const a = 'aaaaaaaaaaaaaaaa';
        const b = 'bbbbbbbbbbbbbbbb';
        String labels(String id, String name) => jsonEncode({
          'ocb.orb': 'true',
          'ocb.id': id,
          'ocb.name': name,
          'ocb.project': 'p1',
          'ocb.branch': 'orb/$id',
          'ocb.created': created,
        });
        docker.psResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'orb-$a\norb-$b\n',
          stderr: '',
        );
        docker.containerLabelsResult = DockerCliResult(
          exitCode: 0,
          stdout: '${labels(a, 'dev')}\n${labels(b, 'beta')}\n',
          stderr: '',
        );
        for (final id in [a, b]) {
          Directory(joinUnderHome(stateRoot.path, id))
              .createSync(recursive: true);
        }
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'running\nrunning\n',
          stderr: '',
        );
        docker.ports = 'null\nnull\n';
        docker.containerLogs['orb-$a'] = 'server password pw\n';
        docker.containerLogs['orb-$b'] = 'server password pw\n';
        docker.volumeLsResult = const DockerCliResult(
          exitCode: 0,
          stdout: '',
          stderr: '',
        );
        if (ghReasonOnA != null) {
          File(joinUnderHome(stateRoot.path, '$a/gh-auth-failed'))
              .writeAsStringSync(ghReasonOnA);
        }
        return service().list();
      }

      test('a row whose state dir carries the gh-auth-failed marker exposes '
          'its cause', () async {
        final rows = await listTwoRunning(
          ghReasonOnA: 'The token in default is invalid.',
        );
        final dev = rows.firstWhere((r) => r.name == 'dev');
        expect(
          dev.ghAuthFailed,
          'The token in default is invalid.',
          reason: 'the card says why, not just that gh is broken',
        );
        expect(dev.state, 'running', reason: 'the cause is not the state');
      });

      test('a row without the marker has no gh-auth failure', () async {
        final rows = await listTwoRunning();
        expect(rows.every((r) => r.ghAuthFailed == null), isTrue);
      });

      test('an empty marker still says the failure exists', () async {
        final rows = await listTwoRunning(ghReasonOnA: '  \n');
        expect(
          rows.firstWhere((r) => r.name == 'dev').ghAuthFailed,
          'gh could not authenticate',
        );
      });

      test('the record round-trips the cause through JSON', () {
        const record = OrbRecord(
          id: 'orb_1',
          name: 'dev',
          project: 'p1',
          branch: 'orb/orb_1',
          state: 'running',
          created: '2025-01-01T00:00:00Z',
          ghAuthFailed: 'The token in default is invalid.',
        );
        expect(
          OrbRecord.fromJson(jsonDecode(jsonEncode(record.toJson())))
              .ghAuthFailed,
          'The token in default is invalid.',
        );
        // Absent for a healthy orb (the wire stays unchanged).
        const healthy = OrbRecord(
          id: 'orb_1',
          name: 'dev',
          project: 'p1',
          branch: 'orb/orb_1',
          state: 'running',
          created: '2025-01-01T00:00:00Z',
        );
        expect(healthy.toJson().containsKey('ghAuthFailed'), isFalse);
      });
    });

    test('deleteOrphan removes the orphan volumes and the state dir', () async {
      const id = 'eeeeeeeeeeeeeeee';
      // No container: the inspect probe exits 1.
      docker.inspectIdResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'no such container',
      );
      docker.volumeLsResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-$id-workspace\norb-$id-data\n',
        stderr: '',
      );
      final stateDir = Directory(joinUnderHome(stateRoot.path, id))
        ..createSync(recursive: true);

      await service().deleteOrphan(id);

      expect(docker.volumeRmNames, ['orb-$id-workspace', 'orb-$id-data']);
      expect(stateDir.existsSync(), isFalse);
    });

    test('deleteOrphan refuses a live container', () async {
      const id = 'eeeeeeeeeeeeeeee';
      docker.inspectIdResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'cid',
        stderr: '',
      );

      await expectLater(
        service().deleteOrphan(id),
        throwsA(isA<OrbExistsError>()),
      );
      expect(docker.volumeRmNames, isEmpty);
    });

    test('deleteOrphan reports a missing orphan', () async {
      const id = 'eeeeeeeeeeeeeeee';
      docker.inspectIdResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'no such container',
      );
      docker.volumeLsResult = const DockerCliResult(
        exitCode: 0,
        stdout: '',
        stderr: '',
      );

      await expectLater(
        service().deleteOrphan(id),
        throwsA(isA<OrbOrphanNotFoundError>()),
      );
    });

    test('deleteOrphan surfaces the daemon failure', () async {
      const id = 'eeeeeeeeeeeeeeee';
      docker.inspectIdResult = const DockerCliResult(
        exitCode: 2,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );

      await expectLater(
        service().deleteOrphan(id),
        throwsA(isA<DockerUnavailableError>()),
      );
    });

    test('deleteOrphan refuses when no throwaway substrate resolves — '
        'the retirement builds nothing (issue #881)', () async {
      const id = 'eeeeeeeeeeeeeeee';
      // The orphan's container is gone (its image unreadable) and the
      // mechanism base is missing: resolve-only finds no substrate — the
      // named refusal settles nothing (it runs before the volumes go),
      // the orphan waits for a human.
      docker.inspectIdResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'no such container',
      );
      docker.volumeLsResult = const DockerCliResult(
        exitCode: 0,
        stdout: 'orb-$id-workspace\norb-$id-data\n',
        stderr: '',
      );
      docker.missingImages.add(builder.expectedTag);
      final stateDir = Directory(joinUnderHome(stateRoot.path, id))
        ..createSync(recursive: true);

      await expectLater(
        service().deleteOrphan(id),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.throwawayImageMissing,
          ),
        ),
      );
      expect(docker.volumeRmNames, isEmpty);
      expect(stateDir.existsSync(), isTrue);
    });

    test('an empty host is an empty list', () async {
      expect(await service().list(), isEmpty);
    });

    test('a daemon failure is a DockerUnavailableError', () async {
      docker.psResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );

      await expectLater(
        service().list(),
        throwsA(isA<DockerUnavailableError>()),
      );
    });

    test('rewriteLoopbackUrls swaps the loopback hosts only', () {
      // Provider baseURL + MCP server URL, port + path kept.
      expect(
        OrbContainerStart.rewriteLoopbackUrls(
          '{"baseURL": "http://localhost:8081/v1", '
          '"url": "http://127.0.0.1:3000/mcp", '
          '"baseURL2": "https://0.0.0.0:9/"}',
        ),
        '{"baseURL": "http://host.docker.internal:8081/v1", '
        '"url": "http://host.docker.internal:3000/mcp", '
        '"baseURL2": "https://host.docker.internal:9/"}',
      );
      // Remote URLs and loopback without a scheme pass through untouched.
      expect(
        OrbContainerStart.rewriteLoopbackUrls(
          '{"baseURL": "https://api.openai.com/v1", "note": "localhost dev"}',
        ),
        '{"baseURL": "https://api.openai.com/v1", "note": "localhost dev"}',
      );
      // A URL-less config (no provider block) survives untouched.
      expect(
        OrbContainerStart.rewriteLoopbackUrls('{"model": "test"}'),
        '{"model": "test"}',
      );
      // A loopback URL ending the string (no port/path) is still rewritten.
      expect(
        OrbContainerStart.rewriteLoopbackUrls('{"url": "http://localhost"}'),
        '{"url": "http://host.docker.internal"}',
      );
    });

    test(
      'the staging rewrites loopback provider URLs, remote ones untouched',
      () async {
        // A host config with a loopback provider + MCP server and a remote
        // provider (json, not jsonc — the rewrite must cover both names).
        final config = Directory(joinUnderHome(home.path, '.config/opencode'))
          ..createSync(recursive: true);
        const hostText =
            '{\n'
            '  "model": "local-machine/qwen",\n'
            '  "provider": {\n'
            '    "local-machine": {\n'
            '      "settings": { "baseURL": "http://localhost:8081/v1" }\n'
            '    },\n'
            '    "remote": {\n'
            '      "settings": { "baseURL": "https://api.example.com/v1" }\n'
            '    }\n'
            '  },\n'
            '  "mcp": { "local": { "url": "http://127.0.0.1:3000" } }\n'
            '}\n';
        File(joinUnderHome(config.path, 'opencode.json'))
            .writeAsStringSync(hostText);
        const password = 'pw';
        final http = await HttpServer.bind('127.0.0.1', 0);
        http.listen((request) {
          request.response.statusCode = 200;
          unawaited(request.response.close());
        });
        docker.ports =
            '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
        docker.logs = 'server password $password\n';

        await service().create(
          project: 'proj-1',
          name: 'dev',
          checkout: checkout.path,
        );
        await http.close(force: true);

        final container = docker.runArgs.firstWhere(
          (a) => a.first == 'create',
        )[2];
        final id = container.substring('orb-'.length);
        final stagedText = File(
          joinUnderHome(stateRoot.path, 'staged-$id/opencode.json'),
        ).readAsStringSync();
        // Loopback URLs rewritten to host.docker.internal, port kept.
        expect(
          stagedText,
          contains('"baseURL": "http://host.docker.internal:8081/v1"'),
        );
        expect(
          stagedText,
          contains('"url": "http://host.docker.internal:3000"'),
        );
        // The remote provider untouched, the rest of the config intact.
        expect(stagedText, contains('"baseURL": "https://api.example.com/v1"'));
        expect(stagedText, contains('"model": "local-machine/qwen"'));
        // The host config file itself is never modified.
        expect(
          File(joinUnderHome(config.path, 'opencode.json')).readAsStringSync(),
          hostText,
        );
      },
    );

    test('the staging survives a config without any provider block', () async {
      hostConfig(withPlugins: false);
      const password = 'pw';
      final http = await HttpServer.bind('127.0.0.1', 0);
      http.listen((request) {
        request.response.statusCode = 200;
        unawaited(request.response.close());
      });
      docker.ports =
          '{"4096/tcp":[{"HostIp":"127.0.0.1","HostPort":"${http.port}"}]}';
      docker.logs = 'server password $password\n';

      await service().create(
        project: 'proj-1',
        name: 'dev',
        checkout: checkout.path,
      );
      await http.close(force: true);

      final container = docker.runArgs.firstWhere(
        (a) => a.first == 'create',
      )[2];
      final id = container.substring('orb-'.length);
      final stagedText = File(
        joinUnderHome(stateRoot.path, 'staged-$id/opencode.jsonc'),
      ).readAsStringSync();
      // Untouched apart from the injected bridge URL.
      expect(stagedText, contains('"model": "test"'));
    });

    test('lastServerPassword takes the last line, or null', () {
      expect(
        OrbContainerStart.lastServerPassword(
          'a\nserver password one\nserver password two\n',
        ),
        'two',
      );
      expect(OrbContainerStart.lastServerPassword('nothing here'), isNull);
    });

    test('isGitHubRemote accepts the GitHub remote forms only', () {
      expect(
        OrbService.isGitHubRemote('https://github.com/acme/app.git'),
        isTrue,
      );
      expect(
        OrbService.isGitHubRemote('http://github.com/acme/app.git'),
        isTrue,
      );
      expect(OrbService.isGitHubRemote('git@github.com:acme/app.git'), isTrue);
      expect(
        OrbService.isGitHubRemote('ssh://git@github.com/acme/app.git'),
        isTrue,
      );
      expect(
        OrbService.isGitHubRemote('https://gitlab.com/acme/app.git'),
        isFalse,
      );
      expect(OrbService.isGitHubRemote('git@gitlab.com:acme/app.git'), isFalse);
      expect(OrbService.isGitHubRemote(''), isFalse);
    });

    test('lastStage takes the last stage word, or null', () {
      expect(
        OrbService.lastStage(
          '[orb] stage: cloning\n[orb] stage: installing\n[orb] other\n',
        ),
        'installing',
      );
      expect(
        OrbService.lastStage('[orb] stage: services\n[orb] stage: health\n'),
        'health',
      );
      expect(OrbService.lastStage('no stage lines here'), isNull);
    });

    test('githubRepo parses the four GitHub remote forms', () {
      expect(
        OrbService.githubRepo('https://github.com/acme/app.git'),
        'acme/app',
      );
      expect(OrbService.githubRepo('http://github.com/acme/app'), 'acme/app');
      expect(OrbService.githubRepo('git@github.com:acme/app.git'), 'acme/app');
      expect(
        OrbService.githubRepo('ssh://git@github.com/acme/app.git'),
        'acme/app',
      );
      expect(OrbService.githubRepo('https://gitlab.com/acme/app.git'), isNull);
      expect(OrbService.githubRepo('https://github.com/'), isNull);
      expect(OrbService.githubRepo('github.com/acme/app'), isNull);
      expect(OrbService.githubRepo(''), isNull);
    });

    // The dead-before-completion seam (issue #496): the raw container status
    // the task service's fleet-health read and death gate read. One
    // `docker inspect` (the status format doubles as the presence probe).
    group('containerState (issue #496)', () {
      test('answers the raw status for a running container', () async {
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'running\n',
          stderr: '',
        );
        final state = await service().containerState('a1b2c3');
        expect(state, 'running');
      });

      test('answers the raw status for a dead container', () async {
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'exited\n',
          stderr: '',
        );
        final state = await service().containerState('a1b2c3');
        expect(state, 'exited');
      });

      test('answers null for a missing container (an orphan)', () async {
        // `docker inspect` exits 1 for a missing container: the orphan.
        docker.stateResult = const DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'no such container',
        );
        final state = await service().containerState('a1b2c3');
        expect(state, isNull);
      });

      test('throws for a daemon failure (not a missing container)', () async {
        docker.stateResult = const DockerCliResult(
          exitCode: 125,
          stdout: '',
          stderr: 'Cannot connect to the Docker daemon',
        );
        expect(
          () => service().containerState('a1b2c3'),
          throwsA(isA<DockerUnavailableError>()),
        );
      });

      test('the container is named orb-<id>', () async {
        docker.stateResult = const DockerCliResult(
          exitCode: 0,
          stdout: 'running\n',
          stderr: '',
        );
        await service().containerState('a1b2c3');
        // The one inspect, against the orb-<id> container.
        final inspect = docker.runArgs.firstWhere(
          (argv) => argv.first == 'inspect',
        );
        expect(inspect, contains('orb-a1b2c3'));
        expect(inspect, contains('{{.State.Status}}'));
      });
    });
  });
}
