// The per-orb update's image provenance (issue #876, spec #846 §2.8
// amendment): the update action recreates the container on the orb's OWN
// recorded image — the `ocb.image` label the create stamped (issues
// #853/#856) — never the project's image default (a creation-only fact,
// #856), over the same volumes (the workspace preserved), and carries the
// label forward so the provenance survives the recreate. A legacy orb (no
// label — kept on the retired all-in-one image) updates on its OWN image,
// read from the container as-is, when the project carries no image default
// (issue #881: the all-in-one image is never rebuilt — the build path is
// retired — and never replaced, spec story 29). The migration onto a
// configured default (issue #877, spec #846 §2.8 reconciliation, decision
// 6) is tested here too: a legacy update migrates onto the project's
// configured image default — the preset's image built lazily through the
// two-tier ensure chain, and the `ocb.image` label stamped on the recreated
// container (the orb is no longer legacy) — while the no-default legacy
// update keeps its own image. The delete
// fallout (issue #878, spec #846 §2.8) is tested here too: an orb whose
// OWN referenced preset was deleted (#864) keeps its image, and its update
// refuses with the family's named `OrbPresetNotFoundError` — the
// descriptor is gone, there is nothing to update onto, and the refusal
// settles nothing (no build, no container touched). Wake keeps
// the image: a woken orb is not recreated (the create-only pattern
// `branch` established, issue #853).
//
// The seam is the real OrbService over a fake docker CLI (the orb service
// seam): the assertions are the docker argv the update issues and the
// container rows it leaves behind — the same facts real docker sees.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_image_default_store.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_dockerfile.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/bridge/orb/orb_service.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

/// A scripted docker CLI child (the boot follow stream).
class _FakeProcess {
  final StreamController<String> stdout = StreamController<String>();
  final StreamController<String> stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  DockerProcess toProcess() => DockerProcess(
    stdout: stdout.stream,
    stderr: stderr.stream,
    exitCode: _exit.future,
    kill: kill,
  );

  Future<void> kill() async {
    exit(0);
  }

  void exit(int code) {
    stdout.close();
    stderr.close();
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

/// One labeled orb container row, as the fake docker daemon holds it.
class _Row {
  _Row({
    required this.id,
    this.name = '',
    this.project = '',
    this.state = 'running',
    this.port,
    this.log = '',
    this.restartPort,
    this.image,
  });

  final String id;
  final String name;
  final String project;
  String state;
  int? port;
  String log;
  final bool volumes = true;

  /// Whether `docker start` brings the orb up (a password line lands in
  /// the log); every row in these tests boots.
  final bool bootable = true;

  /// The ephemeral port a `docker start` re-maps to; `null` keeps the
  /// current port (or one is minted).
  final int? restartPort;

  /// The orb's own image tag — the `ocb.image` label (issues #853/#856);
  /// `null` is the legacy orb (no label — the retired all-in-one image).
  final String? image;

  String get container => 'orb-$id';

  Map<String, String> get labels => {
    'ocb.orb': 'true',
    'ocb.id': id,
    'ocb.name': name,
    'ocb.project': project,
    'ocb.branch': 'orb/$id',
    'ocb.created': '2026-01-01T00:00:00.000Z',
    'ocb.image': ?image,
  };
}

/// The DockerRunner/DockerSpawner seam over a mutable set of [_Row]s:
/// `docker stop`/`start`/`rm` mutate the rows, the `inspect` formats answer
/// per row, `docker create` registers a new row from its labels.
class _FakeDocker {
  final List<_Row> rows = [];
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> processes = [];

  /// The image tags `docker image inspect` answers as missing — the
  /// migration's lazy-build case (issue #877) where a tier is gone and the
  /// two-tier ensure chain builds it.
  final Set<String> missingImages = {};

  /// The container's own image reference (`{{.Config.Image}}`) — the legacy
  /// orb's recreate tag (issue #881: read as-is, never ensured, never
  /// built); `null` answers the exit-1 `no such container` (the unreadable
  /// reference the named `orb_image_unreadable` refusal triggers on).
  String? containerImage;

  /// The container env the `inspect --format '{{json .Config.Env}}'`
  /// answers (the update's recreate re-applies it); `null` answers an
  /// empty env.
  String? containerEnv;

  /// The ephemeral port a `docker create`d orb re-maps to at its start.
  int? defaultRestartPort;

  /// The names passed to `volume rm`, in order (the update never removes
  /// a volume — the workspace is preserved).
  final List<String> volumeRmNames = [];

  static const DockerCliResult ok = DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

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
    return _dispatch(List.of(argv));
  }

  DockerCliResult _dispatch(List<String> argv) {
    switch (argv[0]) {
      case 'image':
        // `image inspect <tag>`: missing when the test scripted the tag,
        // present otherwise.
        final tag = argv.length > 2 ? argv[2] : '';
        if (missingImages.contains(tag)) {
          return DockerCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'No such image: $tag',
          );
        }
        return const DockerCliResult(exitCode: 0, stdout: '{}', stderr: '');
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
        return ok;
      case 'rm':
        rows.removeWhere((r) => r.container == argv.last);
        return ok;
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
        row.port = row.restartPort ?? row.port ?? 49321;
        if (row.bootable) {
          // The in-container service mints a fresh password on every
          // start, and the line lands in the log once the service is up.
          final bootNumber =
              OrbContainerStart.countServerPasswords(row.log) + 1;
          final minted = bootNumber == 1 ? 'pw-orb-1' : 'pw-orb-1-$bootNumber';
          unawaited(
            Future<void>.delayed(const Duration(milliseconds: 1), () {
              row.log += 'server password $minted\n';
            }),
          );
        }
        return ok;
      case 'cp':
        return ok;
      case 'create':
        // Register the created container: the labels carry the id, the
        // name, the project, and the orb's own image when the create
        // named one (the `ocb.image` label, issues #853/#856).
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
            restartPort: defaultRestartPort,
            image: labels['ocb.image'],
          ),
        );
        return ok;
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
        // `--format <fmt>` may precede or follow the names.
        final formatIndex = argv.indexOf('--format');
        final format = formatIndex == -1 ? argv.last : argv[formatIndex + 1];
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
          case '{{json .Config.Env}}':
            return DockerCliResult(
              exitCode: 0,
              stdout: containerEnv ?? '[]',
              stderr: '',
            );
          case '{{.Config.Image}}':
            // The container's own image reference (issue #881: the legacy
            // update's recreate tag, read as-is); unset answers the exit-1.
            {
              final imgRow = _row(names.single);
              if (imgRow == null || containerImage == null) {
                return const DockerCliResult(
                  exitCode: 1,
                  stdout: '',
                  stderr: 'no such container',
                );
              }
              return DockerCliResult(
                exitCode: 0,
                stdout: containerImage!,
                stderr: '',
              );
            }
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
            final names = [
              for (final row in rows)
                if (row.volumes) ...[
                  'orb-${row.id}-workspace',
                  'orb-${row.id}-data',
                ],
            ];
            return DockerCliResult(
              exitCode: 0,
              stdout: names.join('\n'),
              stderr: '',
            );
          case 'rm':
            volumeRmNames.add(argv[2]);
            return ok;
          default:
            return ok;
        }
      case 'exec':
        // The in-container gh check (issue #145): the env-carrying exec
        // authenticates, a bare one fails (nothing is staged in these
        // tests — gh is unwired — so the verify never reaches here).
        if (argv.contains('-e')) {
          return const DockerCliResult(
            exitCode: 0,
            stdout: 'dev\n',
            stderr: '',
          );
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
    final process = processes.isNotEmpty
        ? processes.removeAt(0)
        : _FakeProcess();
    return process.toProcess();
  }
}

/// The GitRunner seam — the update never probes git, so every call failing
/// is the correct script (an unexpected git call would surface as one).
class _FakeGit {
  GitRunner get run =>
      (List<String> argv, {String? workingDirectory}) async =>
          const GitCliResult(exitCode: 1, stdout: '', stderr: 'no git here');
}

/// The orb's opencode service for the update's busy check (spec §2.10.1):
/// no active session, no session at all — the orb is not busy.
class _IdleOrbService implements OpencodeService {
  var disposals = 0;

  @override
  void dispose() => disposals++;

  @override
  Future<Set<String>> activeSessionIds() async => {};

  @override
  Future<List<OpencodeSession>> listSessions() async => [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The orb's opencode service for the update's busy check (spec §2.10.1):
/// an active session — the orb is busy, the update must refuse (issue
/// #877: the refusal lands before the migration, nothing is built or
/// recreated).
class _BusyOrbService implements OpencodeService {
  var disposals = 0;

  @override
  void dispose() => disposals++;

  @override
  Future<Set<String>> activeSessionIds() async => {'sess-1'};

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  group('OrbService update provenance (issue #876)', () {
    late Directory root;
    late Directory home;
    late Directory stateRoot;
    late OrbBuildContext context;
    late OrbImageBuilder builder;
    late _FakeDocker docker;
    late _FakeGit git;

    const orbId = 'a1b2c3d4';
    const project = 'proj-1';

    /// The orb's own recorded image tag — a preset image (issues #853/
    /// #856): distinct from the base image's expected tag.
    const ownTag = 'orb:dev-0123456789ab';

    /// The preset the labeled orbs' own tags name (issues #853/#856): the
    /// tag's slug IS the preset's immutable name (#850), so `orb:dev-…`
    /// names `dev` — the #878 tests create it and then delete it (the
    /// descriptor gone from the tier).
    const ownPreset = 'dev';

    /// The preset the project's image default names in the migration
    /// tests (issue #877): a catalogue toolchain (`node` — its recipe
    /// ships in the image), so the generated context and the preset tag
    /// are real.
    const presetName = 'node-dev';

    setUp(() async {
      root = await Directory.systemTemp.createTemp('oc-orb-prov');
      home = Directory(joinUnderHome(root.path, 'home'))..createSync();
      stateRoot = Directory(joinUnderHome(root.path, 'state'));
      context = OrbBuildContext(
        dir: Directory(joinUnderHome(root.path, 'ctx')),
      );
      await context.materialize();
      git = _FakeGit();
      docker = _FakeDocker();
      builder = OrbImageBuilder(
        context: context,
        run: docker._run,
        spawn: docker._spawn,
      );
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    /// A labeled orb container row (the update's subject), its
    /// descriptor's password in its log so a running row composes
    /// `running` (not `preparing`).
    _Row addOrb({
      String id = orbId,
      String state = 'running',
      int? port,
      String? log,
      int? restartPort,
      String name = 'dev',
      String? image,
    }) {
      final row = _Row(
        id: id,
        name: name,
        project: project,
        state: state,
        port: port,
        log: log ?? 'server password pw-orb-1\n',
        restartPort: restartPort,
        image: image,
      );
      docker.rows.add(row);
      return row;
    }

    void stateDir([String id = orbId]) {
      Directory(joinUnderHome(stateRoot.path, id)).createSync(recursive: true);
    }

    void setMarker() {
      File(joinUnderHome(stateRoot.path, '$orbId/stopped'))
        ..createSync(recursive: true)
        ..writeAsStringSync(DateTime.now().toUtc().toIso8601String());
    }

    bool markerPresent() =>
        File(joinUnderHome(stateRoot.path, '$orbId/stopped')).existsSync();

    void hostConfig() {
      final config = Directory(joinUnderHome(home.path, '.config/opencode'));
      config.createSync(recursive: true);
      File(joinUnderHome(config.path, 'opencode.jsonc'))
          .writeAsStringSync('{\n  "model": "test"\n}\n');
      File(joinUnderHome(config.path, 'service.json'))
          .writeAsStringSync('{}\n');
    }

    /// The app-owned image-defaults file (issue #855's store, under the
    /// fake home) — the path [writeImageDefault] writes and the store the
    /// migration tests wire reads.
    File imageDefaultsFile() => File(
      joinUnderHome(home.path, '.config/opencodebridge/image-defaults.json'),
    );

    /// The project's image default (issue #855's store file, under the
    /// fake home): the preset [preset] the project falls back to when a
    /// spawn names none. Written for the migration tests (issue #877: a
    /// legacy orb's update migrates onto it) and, on the labeled-orb
    /// tests, to pin that the update never consults it.
    void writeImageDefault(String preset) {
      final file = imageDefaultsFile()..createSync(recursive: true);
      file.writeAsStringSync(jsonEncode({project: preset}));
    }

    /// The preset descriptor store over the fake context's preset tier
    /// (issue #850) — the seam [OrbService.update]'s migration resolves
    /// the default through (issue #877).
    OrbPresetStore presets() => OrbPresetStore(dir: context.presetsDir);

    /// The image-default store over the fake home's state file (issue
    /// #855) — the seam [OrbService.update]'s migration reads the
    /// project's default from (issue #877).
    OrbImageDefaultStore imageDefaults() =>
        OrbImageDefaultStore(file: imageDefaultsFile());

    /// Script the migration's preset side (issue #877): the preset
    /// descriptor created ([presetName], a catalogue toolchain), the
    /// project's image default written to it, the generated context
    /// pre-materialized (so [OrbBuildContext.expectedPresetTag] can
    /// compute the tag the builder will produce — the materialization is
    /// deterministic, the same bytes), both images scripted missing (the
    /// lazy two-tier ensure chain builds them), and two pre-exited build
    /// processes queued (the base build, then the preset build). Returns
    /// the preset image tag the update must land on.
    Future<String> scriptMigration() async {
      final store = presets();
      await store.create(name: presetName, toolchains: const ['node']);
      writeImageDefault(presetName);
      final descriptor = await store.require(presetName);
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: descriptor,
      );
      final presetTag = context.expectedPresetTag(presetName);
      docker.missingImages
        ..add(context.expectedTag())
        ..add(presetTag);
      docker.processes
        ..add(_FakeProcess()..exit(0))
        ..add(_FakeProcess()..exit(0));
      return presetTag;
    }

    /// The container env the update's recreate re-applies (the repo and
    /// the commit identity, spec §3.1).
    void orbEnv() {
      docker.containerEnv = jsonEncode([
        'ORB_ID=$orbId',
        'ORB_REPO_URL=https://github.com/acme/app.git',
        'ORB_GIT_NAME=dev',
        'ORB_GIT_EMAIL=dev@example.com',
        'ORB_BRANCH=orb/$orbId',
      ]);
    }

    Future<HttpServer> bootServer() async {
      final http = await HttpServer.bind('127.0.0.1', 0);
      http.listen((request) {
        request.response.statusCode = 200;
        unawaited(request.response.close());
      });
      return http;
    }

    OrbService service({
      OpencodeService Function(String url, String password)? orbServiceFor,
      OrbPresetStore? presets,
      OrbImageDefaultStore? imageDefaults,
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
        hostIp: () async => '10.1.2.3',
        orbServiceFor: orbServiceFor,
        presets: presets,
        imageDefaults: imageDefaults,
        bootTimeout: const Duration(minutes: 10),
        pollInterval: const Duration(milliseconds: 5),
      );
    }

    /// The `docker create` argv the update issued (the recreate).
    List<String> createArgv() =>
        docker.runArgs.firstWhere((a) => a.first == 'create');

    test('update recreates the orb on its own recorded image — the '
        '`ocb.image` label, never the base image, and the label rides '
        'forward (issue #876)', () async {
      addOrb(state: 'exited', image: ownTag);
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      final record = await service().update(orbId);

      // The stopped orb is recreated (not started) and stays stopped;
      // the marker is untouched.
      expect(record.state, 'stopped');
      expect(markerPresent(), isTrue);
      // The recreate lands on the orb's OWN recorded image — the base
      // image's tag is never consulted (no ensure, no build: the orb's
      // image exists, the orb was created on it).
      expect(createArgv().last, ownTag);
      expect(
        docker.runArgs.where((a) => a.first == 'image'),
        isEmpty,
        reason:
            'the update must not ensure any image — the orb\'s own '
            'recorded image is the recreate tag, as-is',
      );
      expect(
        docker.spawnArgs.every((a) => a.first != 'build'),
        isTrue,
        reason: 'nothing rebuilds: the orb\'s image is reused',
      );
      // The provenance rides forward: the recreated container keeps
      // the `ocb.image` label (the create's pattern).
      expect(docker.rows.single.labels['ocb.image'], ownTag);
      expect(docker.rows.single.id, orbId);
    });

    test('update never consults the project\'s image default — a default '
        'naming another preset changes nothing (issue #876)', () async {
      addOrb(state: 'exited', image: ownTag);
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();
      // The project carries an image default naming a DIFFERENT preset
      // (issue #856's spawn fallback): the update must never consult
      // it — the orb's own provenance is the only image it follows.
      writeImageDefault('prod');
      // The tier carries the orb's OWN preset (issue #878's resolve): the
      // update resolves `dev` — its recorded tag's slug — against the
      // store and proceeds on the recorded tag; the default (`prod`)
      // stays unconsulted.
      await presets().create(name: ownPreset, toolchains: const ['node']);

      // The migration seams are wired (issue #877): a LABELED orb's
      // update never consults the default, so the migration never runs —
      // a leak would resolve `prod` through the preset store (the tier
      // carries no such preset: the named `preset_not_found` would
      // throw), which is exactly what this test pins cannot happen.
      final record = await service(
        presets: presets(),
        imageDefaults: imageDefaults(),
      ).update(orbId);

      expect(record.state, 'stopped');
      expect(createArgv().last, ownTag);
      expect(
        docker.runArgs.every((a) => !a.join(' ').contains('prod')),
        isTrue,
        reason: 'the project default is never consulted by the update',
      );
      expect(
        docker.spawnArgs.every((a) => !a.join(' ').contains('prod')),
        isTrue,
        reason: 'no preset/default image is built for the update',
      );
      expect(docker.rows.single.labels['ocb.image'], ownTag);
    });

    test('a running orb updates on its own image and comes back running '
        '(issue #876)', () async {
      final http = await bootServer();
      docker.defaultRestartPort = http.port;
      addOrb(state: 'running', port: 49321, image: ownTag);
      stateDir();
      hostConfig();
      orbEnv();

      final record = await service(
        orbServiceFor: (url, password) => _IdleOrbService(),
      ).update(orbId);
      await http.close(force: true);

      // The running orb comes back running, with a fresh boot — on its
      // own recorded image, nothing else built.
      expect(record.state, 'running');
      expect(record.url, isNotNull);
      expect(createArgv().last, ownTag);
      expect(
        docker.spawnArgs.every((a) => a.first != 'build'),
        isTrue,
        reason: 'nothing rebuilds: the orb\'s image is reused',
      );
      expect(docker.rows.single.labels['ocb.image'], ownTag);
    });

    test('a legacy orb with no image default updates on its own image — '
        'never rebuilt, never replaced — and stays legacy (issue #876, '
        '#881)', () async {
      // The retired all-in-one orb: no `ocb.image` label, and the project
      // carries NO image default (issue #877's no-default branch): the
      // recreate lands on the container's OWN image, read as-is — the
      // retired all-in-one image is never rebuilt (issue #881: the build
      // path is gone) and never replaced (spec story 29), and the recreate
      // stays legacy (no stamp).
      addOrb(state: 'exited');
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();
      // The container's own image reference — the retired all-in-one image
      // the orb sits on.
      docker.containerImage = 'orb:abc123';

      final record = await service(
        presets: presets(),
        imageDefaults: imageDefaults(),
      ).update(orbId);

      expect(record.state, 'stopped');
      // The stopped orb stays stopped: the marker is untouched.
      expect(markerPresent(), isTrue);
      // Nothing is built and nothing is ensured: the all-in-one build path
      // is retired, and the orb's own image rides as-is.
      expect(
        docker.spawnArgs.every((a) => a.first != 'build'),
        isTrue,
        reason: 'the retired all-in-one image is never rebuilt',
      );
      expect(
        docker.runArgs.where((a) => a.first == 'image'),
        isEmpty,
        reason: 'no image is ensured — the orb\'s own image rides as-is',
      );
      expect(createArgv().last, 'orb:abc123');
      // The recreated container stays legacy: no `ocb.image` label is
      // written (the create's pattern — only a named image labels).
      expect(docker.rows.single.labels.containsKey('ocb.image'), isFalse);
    });

    test(
      'a legacy orb with no image default and an unreadable image '
      'reference refuses — the recreation settles nothing (issue #881)',
      () async {
        // The retired all-in-one orb, no image default, and the container's
        // own image reference cannot be read (`Config.Image` exits 1): the
        // named `orb_image_unreadable` refusal — the orb keeps its image
        // until the fact reads again, and nothing is removed or recreated.
        addOrb(state: 'exited');
        stateDir();
        setMarker();
        hostConfig();
        orbEnv();
        // containerImage unset: the inspect answers the exit-1.

        await expectLater(
          service(
            presets: presets(),
            imageDefaults: imageDefaults(),
          ).update(orbId),
          throwsA(
            isA<OrbRefusalError>().having(
              (e) => e.code,
              'code',
              OrbRefusalError.orbImageUnreadable,
            ),
          ),
        );
        // Nothing settled: the container stays, the marker stays, no stop,
        // no rm, no create, no build.
        expect(docker.rows.single.state, 'exited');
        expect(markerPresent(), isTrue);
        expect(docker.runArgs.any((a) => a.first == 'create'), isFalse);
        expect(docker.runArgs.any((a) => a.first == 'rm'), isFalse);
        expect(docker.spawnArgs, isEmpty);
      },
    );

    test('a legacy orb with a configured image default migrates onto it — '
        'the preset image built lazily, the `ocb.image` label stamped '
        '(issue #877)', () async {
      // The retired all-in-one orb, and the project carries an image
      // default: the update migrates the orb onto the default's preset
      // image (the two-tier ensure chain builds both tiers lazily),
      // stamps the `ocb.image` label on the recreate — the orb is no
      // longer legacy (spec #846 §2.8 reconciliation, decision 6: the
      // migration is the human-explicit update, never automatic).
      final presetTag = await scriptMigration();
      addOrb(state: 'exited');
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      final record = await service(
        presets: presets(),
        imageDefaults: imageDefaults(),
      ).update(orbId);

      expect(record.state, 'stopped');
      // The stopped orb stays stopped: the marker is untouched.
      expect(markerPresent(), isTrue);
      // The two-tier ensure chain ran: the base image, then the preset
      // image from its generated context (both were missing).
      expect(docker.spawnArgs, [
        ['build', '-t', context.expectedTag(), context.baseDir.path],
        ['build', '-t', presetTag, context.presetContextDir(presetName).path],
      ]);
      // The recreate lands on the preset image tag, and stamps the
      // label: the recreated container is no longer legacy.
      expect(createArgv().last, presetTag);
      expect(presetTag, matches('^orb:$presetName-[0-9a-f]{12}\$'));
      expect(docker.rows.single.labels['ocb.image'], presetTag);
      // The workspace is preserved: the orb's own volumes, none removed.
      expect(
        docker.volumeRmNames,
        isEmpty,
        reason: 'the migration never removes a volume',
      );
    });

    test('a running legacy orb with a configured default migrates and '
        'comes back running on the preset image (issue #877)', () async {
      final http = await bootServer();
      docker.defaultRestartPort = http.port;
      final presetTag = await scriptMigration();
      addOrb(state: 'running', port: 49321);
      stateDir();
      hostConfig();
      orbEnv();

      final record = await service(
        orbServiceFor: (url, password) => _IdleOrbService(),
        presets: presets(),
        imageDefaults: imageDefaults(),
      ).update(orbId);
      await http.close(force: true);

      // The running orb comes back running, with a fresh boot — on the
      // preset image the migration resolved, stamped.
      expect(record.state, 'running');
      expect(record.url, isNotNull);
      // The two-tier ensure chain ran: the base, then the preset; the
      // boot follows the fresh container's log.
      expect(docker.spawnArgs.take(2), [
        ['build', '-t', context.expectedTag(), context.baseDir.path],
        ['build', '-t', presetTag, context.presetContextDir(presetName).path],
      ]);
      expect(docker.spawnArgs.last, ['logs', '--follow', 'orb-$orbId']);
      expect(createArgv().last, presetTag);
      expect(docker.rows.single.labels['ocb.image'], presetTag);
    });

    test('the migration is per-orb — updating one legacy orb never '
        'touches another orb of the same project (issue #877)', () async {
      const otherId = 'e5f6a7b8';
      final presetTag = await scriptMigration();
      final other = addOrb(id: otherId, state: 'exited');
      stateDir(otherId);
      addOrb(state: 'exited');
      stateDir();

      final record = await service(
        presets: presets(),
        imageDefaults: imageDefaults(),
      ).update(orbId);

      expect(record.id, orbId);
      // The other orb's row is the very one added — untouched: still
      // legacy, no recreate, and no docker argv names it.
      expect(docker.rows.firstWhere((r) => r.id == otherId), same(other));
      expect(other.labels.containsKey('ocb.image'), isFalse);
      expect(
        [
          ...docker.runArgs,
          ...docker.spawnArgs,
        ].where((a) => a.join(' ').contains('orb-$otherId')),
        isEmpty,
        reason: 'the migration touches only the updated orb',
      );
      // The updated orb is the one that migrated onto the default.
      expect(
        docker.rows.firstWhere((r) => r.id == orbId).labels['ocb.image'],
        presetTag,
      );
    });

    test('a busy legacy orb refuses the update — no migration, no '
        'recreate (issue #877)', () async {
      await scriptMigration();
      final row = addOrb(state: 'running', port: 49321);
      stateDir();
      hostConfig();
      orbEnv();
      final busy = _BusyOrbService();

      await expectLater(
        service(
          orbServiceFor: (url, password) => busy,
          presets: presets(),
          imageDefaults: imageDefaults(),
        ).update(orbId),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.updateBusy,
          ),
        ),
      );

      // The refusal settles nothing: the row is the very one added —
      // still legacy — and no container was stopped, removed, or
      // created, and no image built (the busy check precedes the
      // migration).
      expect(docker.rows.single, same(row));
      expect(row.labels.containsKey('ocb.image'), isFalse);
      expect(
        docker.runArgs.where((a) => a.first == 'stop' || a.first == 'rm'),
        isEmpty,
        reason: 'the busy refusal never touches the container',
      );
      expect(
        docker.spawnArgs,
        isEmpty,
        reason: 'the busy refusal never builds',
      );
      expect(busy.disposals, 1, reason: 'the busy-check service is closed');
    });

    test('a default referencing a deleted preset refuses the migration '
        'with the named error — nothing built, nothing touched '
        '(issue #877)', () async {
      // The store keeps references (issue #855/#864): a preset deleted
      // after being referenced stays referenced — the consumer-side
      // fallout is this ticket's: the update refuses with the family's
      // named `preset_not_found`, never a silent fallback.
      final store = presets();
      await store.create(name: presetName, toolchains: const ['node']);
      writeImageDefault(presetName);
      await store.delete(presetName);
      addOrb(state: 'exited');
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      await expectLater(
        service(presets: store, imageDefaults: imageDefaults()).update(orbId),
        throwsA(
          isA<OrbPresetNotFoundError>().having(
            (e) => e.name,
            'name',
            presetName,
          ),
        ),
      );

      // The refusal settles nothing: the row is untouched, no image
      // built, no container touched.
      expect(docker.rows.single.labels.containsKey('ocb.image'), isFalse);
      expect(
        docker.spawnArgs,
        isEmpty,
        reason: 'nothing is built for a dead reference',
      );
      expect(
        docker.runArgs.where(
          (a) => a.first == 'stop' || a.first == 'rm' || a.first == 'create',
        ),
        isEmpty,
      );
    });

    test('a legacy orb with a default but no preset store wired refuses '
        'with the named image_unavailable — nothing touched (issue '
        '#877)', () async {
      // The spawn's pattern (issue #853): a default naming a preset with
      // no pipeline wired is the named refusal, never a silent fallback.
      writeImageDefault(presetName);
      addOrb(state: 'exited');
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      await expectLater(
        service(imageDefaults: imageDefaults()).update(orbId),
        throwsA(
          isA<OrbRefusalError>().having(
            (e) => e.code,
            'code',
            OrbRefusalError.imageUnavailable,
          ),
        ),
      );

      // The refusal settles nothing: the row is untouched, no image
      // built, no container touched.
      expect(docker.rows.single.labels.containsKey('ocb.image'), isFalse);
      expect(docker.spawnArgs, isEmpty);
      expect(
        docker.runArgs.where(
          (a) => a.first == 'stop' || a.first == 'rm' || a.first == 'create',
        ),
        isEmpty,
      );
    });

    test('a stopped orb whose own preset was deleted refuses the update '
        'with the named error — it keeps its image, nothing touched '
        '(issue #878)', () async {
      // The store keeps references (issue #864): the preset an orb was
      // built from can be deleted after the fact — the descriptor is
      // gone, so the update has nothing to update onto: the family's
      // named `preset_not_found` (the #877 migration edge's error,
      // generalized to the orb's OWN provenance), and the orb keeps its
      // image until the human acts (spec #846: built orbs keep their
      // image; the refusal is a STOP, not a destructive action).
      final store = presets();
      await store.create(name: ownPreset, toolchains: const ['node']);
      await store.delete(ownPreset);
      final row = addOrb(state: 'exited', image: ownTag);
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      await expectLater(
        service(presets: store).update(orbId),
        throwsA(
          isA<OrbPresetNotFoundError>().having(
            (e) => e.name,
            'name',
            ownPreset,
          ),
        ),
      );

      // The refusal settles nothing: the row is the very one added —
      // still labeled with its own tag — the stop marker is untouched,
      // and no container was stopped, removed, or recreated, no image
      // built, no volume removed.
      expect(docker.rows.single, same(row));
      expect(row.labels['ocb.image'], ownTag);
      expect(markerPresent(), isTrue);
      expect(
        docker.runArgs.where(
          (a) => a.first == 'stop' || a.first == 'rm' || a.first == 'create',
        ),
        isEmpty,
        reason: 'the refusal never touches the container',
      );
      expect(
        docker.spawnArgs,
        isEmpty,
        reason: 'nothing is built for a dead reference',
      );
      expect(
        docker.volumeRmNames,
        isEmpty,
        reason: 'the refusal never removes a volume',
      );
    });

    test('a running orb whose own preset was deleted keeps running — the '
        'update refuses before anything is touched (issue #878)', () async {
      final store = presets();
      await store.create(name: ownPreset, toolchains: const ['node']);
      await store.delete(ownPreset);
      final row = addOrb(state: 'running', port: 49321, image: ownTag);
      stateDir();
      hostConfig();
      orbEnv();

      await expectLater(
        service(
          orbServiceFor: (url, password) => _IdleOrbService(),
          presets: store,
        ).update(orbId),
        throwsA(
          isA<OrbPresetNotFoundError>().having(
            (e) => e.name,
            'name',
            ownPreset,
          ),
        ),
      );

      // The built orb keeps running on its image until the human acts:
      // the row is the very one added — still running, same port, same
      // label — and nothing was stopped, removed, recreated, or built.
      expect(docker.rows.single, same(row));
      expect(row.state, 'running');
      expect(row.port, 49321);
      expect(row.labels['ocb.image'], ownTag);
      expect(
        docker.runArgs.where(
          (a) => a.first == 'stop' || a.first == 'rm' || a.first == 'create',
        ),
        isEmpty,
        reason: 'the refusal never touches the running container',
      );
      expect(docker.spawnArgs, isEmpty);
      expect(docker.volumeRmNames, isEmpty);
    });

    test('the refusal is per-orb — another orb of the same project '
        'updates on its own image while the dead one refuses '
        '(issue #878)', () async {
      const otherId = 'e5f6a7b8';
      const otherTag = 'orb:prod-0123456789ab';
      final store = presets();
      await store.create(name: ownPreset, toolchains: const ['node']);
      await store.create(name: 'prod', toolchains: const ['node']);
      await store.delete(ownPreset);
      final dead = addOrb(state: 'exited', image: ownTag);
      stateDir();
      final alive = addOrb(id: otherId, state: 'exited', image: otherTag);
      stateDir(otherId);
      setMarker();
      hostConfig();
      orbEnv();

      // The orb whose preset was deleted refuses — the named error,
      // nothing touched: its row is the very one added.
      await expectLater(
        service(presets: store).update(orbId),
        throwsA(
          isA<OrbPresetNotFoundError>().having(
            (e) => e.name,
            'name',
            ownPreset,
          ),
        ),
      );
      expect(docker.rows.firstWhere((r) => r.id == orbId), same(dead));

      // The other orb is untouched by the refusal and updates on its
      // OWN image — its preset resolves, the recreate lands on its tag,
      // the label rides forward.
      final record = await service(presets: store).update(otherId);
      expect(record.state, 'stopped');
      expect(createArgv().last, otherTag);
      expect(
        docker.rows.firstWhere((r) => r.id == otherId).labels['ocb.image'],
        otherTag,
      );
      expect(
        docker.rows.firstWhere((r) => r.id == otherId),
        isNot(same(alive)),
        reason: 'the other orb is recreated on its own image',
      );
      // The dead orb's row survived the other's update: still labeled,
      // never stopped, removed, or recreated — and no volume went.
      expect(docker.rows.firstWhere((r) => r.id == orbId), same(dead));
      expect(dead.labels['ocb.image'], ownTag);
      expect(
        docker.volumeRmNames,
        isEmpty,
        reason: 'neither update removes a volume',
      );
    });

    test('a labeled orb whose tag names no preset updates on its recorded '
        'tag — the check never refuses what it cannot resolve '
        '(issue #878)', () async {
      // The reserved base vocabulary (#849): `orb:base-<hash>` names the
      // mechanism base, not a preset — no descriptor to resolve, so the
      // update proceeds on the recorded tag. The refusal is for a preset
      // reference the tier cannot carry, never for a tag outside the
      // preset scheme.
      const baseTag = 'orb:base-0123456789ab';
      addOrb(state: 'exited', image: baseTag);
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      final record = await service(presets: presets()).update(orbId);

      expect(record.state, 'stopped');
      expect(createArgv().last, baseTag);
      expect(docker.rows.single.labels['ocb.image'], baseTag);
      expect(docker.volumeRmNames, isEmpty);
    });

    test('the update recreates on the SAME volume — the workspace is '
        'preserved, no volume is removed or created (issue #876)', () async {
      addOrb(state: 'exited', image: ownTag);
      stateDir();
      setMarker();
      hostConfig();
      orbEnv();

      await service().update(orbId);

      // The recreate mounts the orb's own workspace + data volumes —
      // the code lives in the volume and is preserved (spec §2.8).
      final create = createArgv().join(' ');
      expect(create, contains('orb-$orbId-workspace:/workspace'));
      expect(create, contains('orb-$orbId-data:/var/lib/orb-data'));
      expect(
        docker.volumeRmNames,
        isEmpty,
        reason: 'the update never removes a volume',
      );
      expect(
        docker.runArgs.any(
          (a) => a.length > 1 && a[0] == 'volume' && a[1] == 'create',
        ),
        isFalse,
        reason:
            'the update never creates a volume — it reuses the '
            'orb\'s own',
      );
    });

    test('wake keeps the orb\'s image — no recreate, no build, no image '
        'ensure (issue #876)', () async {
      final http = await bootServer();
      final row = addOrb(
        state: 'exited',
        restartPort: http.port,
        image: ownTag,
      );
      stateDir();
      setMarker();
      hostConfig();

      final record = await service().wake(orbId);
      await http.close(force: true);

      // A woken orb is not recreated: it keeps its running container's
      // image (the create-only pattern `branch` established, #853 —
      // wake never builds, never re-images).
      expect(record.state, 'running');
      expect(
        docker.runArgs.any((a) => a.first == 'create' || a.first == 'rm'),
        isFalse,
        reason: 'wake never recreates the container',
      );
      expect(
        docker.runArgs.any((a) => a.first == 'image'),
        isFalse,
        reason: 'wake never ensures an image',
      );
      expect(
        docker.spawnArgs.every((a) => a.first != 'build'),
        isTrue,
        reason: 'wake never builds',
      );
      // The row survived with its provenance label intact.
      expect(docker.rows.single, same(row));
      expect(docker.rows.single.labels['ocb.image'], ownTag);
    });
  });
}
