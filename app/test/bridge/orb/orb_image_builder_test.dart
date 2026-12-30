import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_catalogue.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

import '../../support/orb_dockerfile_harness.dart';
import '../../support/posix_skip.dart';

/// A scripted docker CLI child.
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

/// The DockerRunner/DockerSpawner seam, scripted.
class _FakeDocker {
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> spawned = [];
  final List<String> emitted = [];
  final List<DockerCliResult> runResults = [];
  DockerCliResult runResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  /// The next children the spawner returns, in order.
  final List<_FakeProcess> processes = [];

  /// The error the next spawn throws (`null` for none).
  Object? spawnError;

  (DockerRunner, DockerSpawner) bind() => (_run, _spawn);

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    return runResults.isNotEmpty ? runResults.removeAt(0) : runResult;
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

/// The `docker image inspect` answers of the seam's fakes: the image is
/// missing (the daemon's "No such image" — the builder's missing verdict),
/// or present (the reuse verdict).
const DockerCliResult _missingImage = DockerCliResult(
  exitCode: 1,
  stdout: '',
  stderr: 'Error response from daemon: No such image',
);
const DockerCliResult _presentImage = DockerCliResult(
  exitCode: 0,
  stdout: '[]',
  stderr: '',
);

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
  group('OrbImageBuilder (issue #92)', () {
    late Directory dir;
    late OrbBuildContext context;
    late _FakeDocker docker;
    late String tag;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-build');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    Future<OrbImageBuilder> builderFor(void Function(String)? emit) async {
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      return OrbImageBuilder(
        context: context,
        run: run,
        spawn: spawn,
        emit: emit == null ? null : FunctionEventPublisher(emit),
      );
    }

    test(
      'the built tag is orb:base-<12 hex characters> (issue #849)',
      () async {
        final builder = await builderFor(null);
        // The mechanism base image's tag: the reserved `base` prefix + the
        // 12-hex content hash of the base tier.
        expect(
          builder.expectedTag,
          matches(RegExp(r'^orb:base-[0-9a-f]{12}$')),
        );
      },
    );

    test('ensureImage builds when the image is missing', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      // `docker image inspect` of a missing image exits non-zero.
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such image',
      );
      final child = _FakeProcess();
      docker.processes.add(child);

      final pending = builder.ensureImage();
      await _until(() => docker.spawnArgs.isNotEmpty);
      child.exit(0);

      expect(await pending, tag);
      expect(docker.runArgs, [
        ['image', 'inspect', tag],
      ]);
      // The build context is the base tier (issue #848), not the root.
      expect(docker.spawnArgs, [
        ['build', '-t', tag, joinUnderHome(dir.path, 'base')],
      ]);
    });

    test('ensureImage reuses the image when it is present', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      docker.runResult = const DockerCliResult(
        exitCode: 0,
        stdout: '[]',
        stderr: '',
      );

      expect(await builder.ensureImage(), tag);
      expect(docker.runArgs, [
        ['image', 'inspect', tag],
      ]);
      expect(docker.spawnArgs, isEmpty);
    });

    test('rebuild always builds, even when the image is present', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      docker.runResult = const DockerCliResult(
        exitCode: 0,
        stdout: '[]',
        stderr: '',
      );
      final child = _FakeProcess();
      docker.processes.add(child);

      final pending = builder.rebuild();
      await _until(() => docker.spawnArgs.isNotEmpty);
      child.exit(0);

      expect(await pending, tag);
      expect(docker.runArgs, isEmpty); // No inspect: a rebuild never probes.
      expect(docker.spawnArgs, [
        ['build', '-t', tag, joinUnderHome(dir.path, 'base')],
      ]);
    });

    test('concurrent ensureImage calls build the tag once — the per-tag build '
        'lock (issue #849)', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such image',
      );
      final first = _FakeProcess();
      final second = _FakeProcess();
      docker.processes
        ..add(first)
        ..add(second);

      final a = builder.ensureImage();
      await _until(() => docker.spawnArgs.isNotEmpty);
      // The second caller arrives while the first build is in flight: its
      // inspect answers "missing" too, and its build joins the in-flight
      // one instead of spawning a duplicate.
      final b = builder.ensureImage();
      await _until(() => docker.runArgs.length == 2);
      first.exit(0);
      second.exit(0);

      expect(await a, tag);
      expect(await b, tag);
      // One `docker build` for the tag: the lock serialized the two
      // callers (a duplicate spawn would answer 2).
      expect(docker.spawnArgs, hasLength(1));
    });

    test(
      'rebuild joins the in-flight build of the same tag (issue #849)',
      () async {
        final builder = await builderFor(null);
        tag = builder.expectedTag;
        docker.runResult = const DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'Error response from daemon: No such image',
        );
        final first = _FakeProcess();
        final second = _FakeProcess();
        docker.processes
          ..add(first)
          ..add(second);

        final a = builder.ensureImage();
        await _until(() => docker.spawnArgs.isNotEmpty);
        // A rebuild racing the in-flight build joins it: no second spawn,
        // and no inspect (a rebuild never probes).
        final b = builder.rebuild();
        first.exit(0);
        second.exit(0);

        expect(await a, tag);
        expect(await b, tag);
        expect(docker.runArgs, hasLength(1)); // Only the ensure's inspect.
        expect(docker.spawnArgs, hasLength(1));
      },
    );

    test('a failed build releases the lock — the next caller builds again '
        '(issue #849)', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such image',
      );
      final first = _FakeProcess();
      docker.processes.add(first);

      final a = builder.ensureImage();
      await _until(() => docker.spawnArgs.isNotEmpty);
      first.exit(1);
      await expectLater(a, throwsA(isA<OrbImageBuildError>()));

      // The failure is not cached: the lock released when the build
      // settled, so the next caller builds the tag again.
      final second = _FakeProcess();
      docker.processes.add(second);
      final b = builder.ensureImage();
      await _until(() => docker.spawnArgs.length == 2);
      second.exit(0);

      expect(await b, tag);
      expect(docker.spawnArgs, hasLength(2));
    });

    test('the build logs stream as orb.image.build events', () async {
      final events = <Map<String, Object?>>[];
      final builder = await builderFor(
        (payload) => events.add(jsonDecode(payload) as Map<String, Object?>),
      );
      tag = builder.expectedTag;
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such image',
      );
      final child = _FakeProcess();
      docker.processes.add(child);

      final pending = builder.ensureImage();
      await _until(() => docker.spawnArgs.isNotEmpty);
      child.stdout.add('Step 1/14 : RUN apt-get update');
      await _until(() => events.length == 1);
      child.stderr.add('warning: something noisy');
      child.exit(0);
      await pending;

      expect(events, hasLength(2));
      for (final event in events) {
        expect(event['type'], 'orb.image.build');
      }
      expect(events[0]['data'], {
        'tag': tag,
        'line': 'Step 1/14 : RUN apt-get update',
      });
      expect(events[1]['data'], {
        'tag': tag,
        'line': 'warning: something noisy',
      });
    });

    test('a non-zero build exit is an OrbImageBuildError', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such image',
      );
      final child = _FakeProcess();
      docker.processes.add(child);

      final pending = builder.ensureImage();
      await _until(() => docker.spawnArgs.isNotEmpty);
      child.stdout.add('step 3/14: some output');
      child.stderr.add('step 3/14: ERROR');
      child.exit(1);

      await expectLater(
        pending,
        throwsA(
          isA<OrbImageBuildError>()
              .having((e) => e.tag, 'tag', tag)
              .having((e) => e.exitCode, 'exitCode', 1),
        ),
      );
    });

    test('a daemon failure on inspect is a DockerUnavailableError', () async {
      final builder = await builderFor(null);
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );

      await expectLater(
        builder.ensureImage(),
        throwsA(isA<DockerUnavailableError>()),
      );
      expect(docker.spawnArgs, isEmpty);
    });

    test('a daemon failure on spawn is a DockerUnavailableError', () async {
      final builder = await builderFor(null);
      tag = builder.expectedTag;
      docker.spawnError = const DockerUnavailableError(
        'Cannot connect to the Docker daemon',
      );

      await expectLater(
        builder.rebuild(),
        throwsA(isA<DockerUnavailableError>()),
      );
      expect(docker.spawnArgs, [
        ['build', '-t', tag, joinUnderHome(dir.path, 'base')],
      ]);
    });

    test('without an emit the build output is still drained', () async {
      final builder = await builderFor(null);
      docker.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such image',
      );
      final child = _FakeProcess();
      docker.processes.add(child);

      final pending = builder.ensureImage();
      await _until(() => docker.spawnArgs.isNotEmpty);
      child.stdout.add('a lot of build output');
      child.stderr.add('more output');
      child.exit(0);

      expect(await pending, builder.expectedTag);
    });
  });

  group('OrbImageBuilder preset images (issue #852)', () {
    // The tracer bullet's descriptor (spec #846): the node pick, nothing
    // else — the catalogue's v1 recipe, the first preset image, built
    // end-to-end from the generated Dockerfile.
    const nodeDescriptor = <String, Object?>{
      'name': 'node-dev',
      'toolchains': ['node'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    late Directory dir;
    late OrbBuildContext context;
    late _FakeDocker docker;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-preset-build');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    Future<OrbImageBuilder> builderFor(void Function(String)? emit) async {
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      docker = _FakeDocker();
      final (run, spawn) = docker.bind();
      return OrbImageBuilder(
        context: context,
        run: run,
        spawn: spawn,
        emit: emit == null ? null : FunctionEventPublisher(emit),
      );
    }

    /// The generated Dockerfile the preset image builds from — the
    /// materialized context under `images/<slug>/` (issue #851).
    File generatedDockerfile(String slug) =>
        File(joinUnderHome(context.imagesDir.path, '$slug/Dockerfile'));

    test('the preset image builds as orb:<slug>-<12 hex characters> — the '
        'tag is the content hash of the preset context (issue #852)', () async {
      final builder = await builderFor(null);
      // Both inspects answer "missing": the base builds, then the preset.
      docker.runResult = _missingImage;
      final base = _FakeProcess();
      final preset = _FakeProcess();
      docker.processes
        ..add(base)
        ..add(preset);

      final pending = builder.ensurePresetImage(nodeDescriptor);
      await _until(() => docker.spawnArgs.length == 1);
      base.exit(0);
      await _until(() => docker.spawnArgs.length == 2);
      preset.exit(0);

      final tag = await pending;
      expect(tag, matches(RegExp(r'^orb:node-dev-[0-9a-f]{12}$')));

      // The tag's hash is the preset context's content hash, computed here
      // independently of the app's own rule: the generated Dockerfile — the
      // whole context (issue #851's single file) — relative path, NUL,
      // bytes, NUL (the base tier's hashing rule, issue #849).
      final bytes = BytesBuilder()
        ..add(utf8.encode('Dockerfile'))
        ..add(const [0])
        ..add(generatedDockerfile('node-dev').readAsBytesSync())
        ..add(const [0]);
      final hash = sha256.convert(bytes.takeBytes()).toString();
      expect(tag, 'orb:node-dev-${hash.substring(0, 12)}');

      // The tag tracks the context's content: an edit of the generated
      // Dockerfile moves it — the new tag builds without touching the
      // existing image (the base tier's rule, issue #849).
      await generatedDockerfile('node-dev').writeAsString('FROM edited\n');
      expect(context.expectedPresetTag('node-dev'), isNot(tag));
    });

    test('the ensure chain builds the base first, then the preset image from '
        'its generated context (issues #849/#851/#852)', () async {
      final builder = await builderFor(null);
      docker.runResult = _missingImage;
      final base = _FakeProcess();
      final preset = _FakeProcess();
      docker.processes
        ..add(base)
        ..add(preset);

      final pending = builder.ensurePresetImage(nodeDescriptor);
      await _until(() => docker.spawnArgs.length == 1);
      base.exit(0);
      await _until(() => docker.spawnArgs.length == 2);
      preset.exit(0);
      await pending;

      // The inspects, in order: the base tag, then the preset tag.
      expect(docker.runArgs, [
        ['image', 'inspect', context.expectedTag()],
        ['image', 'inspect', context.expectedPresetTag('node-dev')],
      ]);
      // The builds, in order: the base tier's context, then the generated
      // `images/<slug>/` context — the two-tier layout's tiers (issue
      // #848), the preset's materialized by issue #851's generator.
      expect(docker.spawnArgs, [
        ['build', '-t', context.expectedTag(), joinUnderHome(dir.path, 'base')],
        [
          'build',
          '-t',
          context.expectedPresetTag('node-dev'),
          joinUnderHome(dir.path, 'images/node-dev'),
        ],
      ]);
      // The Dockerfile the preset builds from: FROM the base tag, the node
      // layer at the catalogue pin (issue #851's generation).
      expect(
        generatedDockerfile('node-dev').readAsStringSync(),
        contains('FROM ${context.expectedTag()}'),
      );
    });

    test(
      'ensurePresetImage reuses the preset image when it is present',
      () async {
        final builder = await builderFor(null);
        docker.runResults.addAll([_presentImage, _presentImage]);

        expect(
          await builder.ensurePresetImage(nodeDescriptor),
          context.expectedPresetTag('node-dev'),
        );
        expect(docker.spawnArgs, isEmpty); // Nothing builds.
      },
    );

    test('a present base is not rebuilt — only the missing preset image '
        'builds', () async {
      final builder = await builderFor(null);
      docker.runResults.addAll([_presentImage, _missingImage]);
      final preset = _FakeProcess();
      docker.processes.add(preset);

      final pending = builder.ensurePresetImage(nodeDescriptor);
      await _until(() => docker.spawnArgs.length == 1);
      preset.exit(0);

      expect(await pending, context.expectedPresetTag('node-dev'));
      expect(docker.runArgs, [
        ['image', 'inspect', context.expectedTag()],
        ['image', 'inspect', context.expectedPresetTag('node-dev')],
      ]);
      // One build: the preset's, from its generated context — the base is
      // present, so the chain does not rebuild it.
      expect(docker.spawnArgs, [
        [
          'build',
          '-t',
          context.expectedPresetTag('node-dev'),
          joinUnderHome(dir.path, 'images/node-dev'),
        ],
      ]);
    });

    test('build-time pin enforcement passes for node at the catalogue pin '
        '(issue #852, spec §5.1)', () async {
      if (skipOnNonPosixHost()) return;
      final builder = await builderFor(null);
      docker.runResults.addAll([_presentImage, _missingImage]);
      final preset = _FakeProcess();
      docker.processes.add(preset);

      final pending = builder.ensurePresetImage(nodeDescriptor);
      await _until(() => docker.spawnArgs.length == 1);
      preset.exit(0);
      await pending;

      // The materialized context — the artefact docker builds — carries the
      // node layer at the catalogue's resolved pin, and the enforcement RUN
      // greps the produced version against it (the recipe's checks).
      final dockerfile = generatedDockerfile('node-dev').readAsStringSync();
      final node = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'node',
      );
      expect(dockerfile, contains('ARG NODE_VERSION=${node['version']}'));
      final enforcement = dockerfileRunInstructions(dockerfile)
          .where((run) => run.contains('grep -q'))
          .toList();
      expect(enforcement, hasLength(1));
      final args = dockerfileArgDefaults(dockerfile);
      expect(args['NODE_VERSION'], node['version']);

      // The enforcement passes when the produced versions match the pins —
      // the tracer bullet: the built image shows node at the catalogue pin.
      expect(
        await runInstructionUnderSh(
          script: enforcement.single,
          env: args,
          nodeVersion: args['NODE_VERSION']!,
          npmVersion: args['NPM_VERSION']!,
        ),
        0,
      );
      // A drifted version fails the build — the enforcement's verdict.
      expect(
        await runInstructionUnderSh(
          script: enforcement.single,
          env: args,
          nodeVersion: '99.0.0',
          npmVersion: args['NPM_VERSION']!,
        ),
        isNot(0),
      );
    });

    test('a failing preset build propagates as OrbImageBuildError with its '
        'streamed log (issue #852)', () async {
      final events = <Map<String, Object?>>[];
      final builder = await builderFor(
        (payload) => events.add(jsonDecode(payload) as Map<String, Object?>),
      );
      docker.runResults.addAll([_presentImage, _missingImage]);
      final preset = _FakeProcess();
      docker.processes.add(preset);

      final pending = builder.ensurePresetImage(nodeDescriptor);
      await _until(() => docker.spawnArgs.length == 1);
      preset.stdout.add('Step 1/2 : FROM orb:base-abc123def456');
      await _until(() => events.length == 1);
      preset.stderr.add('step 2/2: ERROR: InstallFailed');
      preset.exit(1);

      final tag = context.expectedPresetTag('node-dev');
      await expectLater(
        pending,
        throwsA(
          isA<OrbImageBuildError>()
              .having((e) => e.tag, 'tag', tag)
              .having((e) => e.exitCode, 'exitCode', 1),
        ),
      );
      // The failure's log streamed with the preset tag — the build-log
      // events, like the base's (issue #849).
      expect(events, hasLength(2));
      for (final event in events) {
        expect(event['type'], 'orb.image.build');
        expect((event['data'] as Map<String, Object?>)['tag'], tag);
      }
      expect(
        events.map((event) => (event['data'] as Map<String, Object?>)['line']),
        containsAll([
          'Step 1/2 : FROM orb:base-abc123def456',
          'step 2/2: ERROR: InstallFailed',
        ]),
      );
    });
  });
}
