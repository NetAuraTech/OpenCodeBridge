import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

/// The bridge's global image rebuild (`POST /api/orb/image/rebuild`, spec
/// §5.3/§9.5, issue #92), retargeted to the preset tier (spec #846, issue
/// #879): the action rebuilds **every preset's expected image** —
/// `orb:<slug>-<hash>`, the tag scheme [OrbBuildContext.expectedPresetTag]
/// owns — so a catalogue bump reaches all projects on demand. The mechanism
/// base builds once (the ensure chain's head, issue #849), never per preset:
/// the sweep rebuilds the thin per-preset layer from each generated context
/// (issue #851). A preset whose build fails surfaces the named error (the
/// family's `docker_build_failed`, issue #854). Tested at the bridge HTTP
/// seam (the One boundary), prior art: the preset endpoint tests
/// (`orb_preset_endpoint_test.dart`) and the image builder tests
/// (`orb_image_builder_test.dart`).
///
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

  /// The `docker image inspect` answers the runner hands back, in order;
  /// [runResult] answers once the queue empties.
  final List<DockerCliResult> runResults = [];
  DockerCliResult runResult = _presentImage;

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

Future<(int, String)> _get(Uri base, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(base.replace(path: path));
    final response = await request.close();
    final body = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

Future<(int, String)> _postRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(base.replace(path: path));
    request.headers.contentType = ContentType.json;
    if (body.isNotEmpty) {
      request.write(body);
    }
    final response = await request.close();
    final raw = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, raw);
  } finally {
    client.close(force: true);
  }
}

/// On a host with the docker CLI on PATH the bridge default builds a real
/// orb builder, so the 503 path is not observable there: the test marks
/// itself skipped and returns true.
Future<bool> _hostHasDockerCli() async {
  if (await findHostDocker() != null) {
    markTestSkipped(
      'the host has a docker CLI on PATH, so the bridge default builds a '
      'real orb builder',
    );
    return true;
  }
  return false;
}

void main() {
  group('POST /api/orb/image/rebuild (issues #92, #879)', () {
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late _FakeDocker docker;
    late BridgeServer server;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-endpoint');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      // The preset tier under the same context root the injected builder
      // hashes (the two-tier layout, issue #848) — hermetic: the sweep
      // never reads the host's real preset tier.
      store = OrbPresetStore(
        dir: Directory(joinUnderHome(dir.path, 'presets')),
      );
      docker = _FakeDocker();
    });

    tearDown(() async {
      await server.stop();
      await dir.delete(recursive: true);
    });

    Future<BridgeServer> start({OrbImageBuilder? orb}) async {
      server = orb == null
          ? await BridgeServer.start(port: 0, presets: store)
          : await BridgeServer.start(port: 0, orb: orb, presets: store);
      return server;
    }

    OrbImageBuilder builder() {
      final (run, spawn) = docker.bind();
      return OrbImageBuilder(context: context, run: run, spawn: spawn);
    }

    test('200 with every preset\'s expected tag — each preset image rebuilds '
        'from its generated context', () async {
      // Two stored presets, created out of order: the sweep is
      // deterministic, by name (the store's list order).
      await store.create(name: 'zeta');
      await store.create(name: 'alpha', toolchains: ['node']);
      // The mechanism base is present for both presets: the ensure chain
      // inspects it, never rebuilds it (issue #849).
      docker.runResults.addAll([_presentImage, _presentImage]);
      final alpha = _FakeProcess();
      final zeta = _FakeProcess();
      docker.processes
        ..add(alpha)
        ..add(zeta);
      await start(orb: builder());

      final pending = _postRaw(server.baseUri, 'api/orb/image/rebuild', '');
      await _until(() => docker.spawnArgs.length == 1);
      alpha.exit(0);
      await _until(() => docker.spawnArgs.length == 2);
      zeta.exit(0);
      final (status, body) = await pending;

      expect(status, 200);
      // The answer names every rebuilt image: the expected tag of each
      // preset — orb:<slug>-<hash>, the tag scheme #852 owns.
      expect(jsonDecode(body), {
        'tags': [
          context.expectedPresetTag('alpha'),
          context.expectedPresetTag('zeta'),
        ],
      });
      // One build per preset, in name order, from the generated context
      // (images/<slug>/, issue #851) — the thin per-preset layer.
      expect(docker.spawnArgs, [
        [
          'build',
          '-t',
          context.expectedPresetTag('alpha'),
          joinUnderHome(dir.path, 'images/alpha'),
        ],
        [
          'build',
          '-t',
          context.expectedPresetTag('zeta'),
          joinUnderHome(dir.path, 'images/zeta'),
        ],
      ]);
      // The base is ensured (inspected once per preset — present, so
      // never rebuilt), never built by the sweep.
      expect(docker.runArgs, [
        ['image', 'inspect', context.expectedTag()],
        ['image', 'inspect', context.expectedTag()],
      ]);
    });

    test('the base builds once — never per preset (issue #849)', () async {
      await store.create(name: 'alpha');
      await store.create(name: 'zeta');
      // The base is missing when the first preset's ensure runs: it builds
      // once; the second preset's ensure finds it present — no second base
      // build (the two inspects, in order: missing, then present).
      docker.runResults.addAll([_missingImage, _presentImage]);
      final base = _FakeProcess();
      final alpha = _FakeProcess();
      final zeta = _FakeProcess();
      docker.processes
        ..add(base)
        ..add(alpha)
        ..add(zeta);
      await start(orb: builder());

      final pending = _postRaw(server.baseUri, 'api/orb/image/rebuild', '');
      await _until(() => docker.spawnArgs.length == 1);
      base.exit(0);
      await _until(() => docker.spawnArgs.length == 2);
      alpha.exit(0);
      await _until(() => docker.spawnArgs.length == 3);
      zeta.exit(0);
      final (status, body) = await pending;

      expect(status, 200);
      expect((jsonDecode(body) as Map<String, Object?>)['tags'], [
        context.expectedPresetTag('alpha'),
        context.expectedPresetTag('zeta'),
      ]);
      // Exactly one base build — the base tier's context (issue #848) —
      // then the two preset builds from their generated contexts.
      expect(docker.spawnArgs, [
        ['build', '-t', context.expectedTag(), joinUnderHome(dir.path, 'base')],
        [
          'build',
          '-t',
          context.expectedPresetTag('alpha'),
          joinUnderHome(dir.path, 'images/alpha'),
        ],
        [
          'build',
          '-t',
          context.expectedPresetTag('zeta'),
          joinUnderHome(dir.path, 'images/zeta'),
        ],
      ]);
    });

    test('a failed preset build is 502 docker_build_failed naming the cause '
        '(issue #854)', () async {
      await store.create(name: 'alpha', toolchains: ['node']);
      await store.create(name: 'zeta');
      docker.runResults.addAll([_presentImage]);
      final alpha = _FakeProcess();
      docker.processes.add(alpha);
      await start(orb: builder());

      final pending = _postRaw(server.baseUri, 'api/orb/image/rebuild', '');
      await _until(() => docker.spawnArgs.isNotEmpty);
      alpha.exit(1);
      final (status, body) = await pending;

      expect(status, 502);
      final failed = jsonDecode(body) as Map<String, Object?>;
      expect(failed['error'], 'docker_build_failed');
      // The cause is named: the failed build's tag and exit code.
      expect(failed['details'], contains(context.expectedPresetTag('alpha')));
      expect(failed['details'], contains('exited 1'));
      // The sweep stops at the failed build: the second preset never
      // builds.
      expect(docker.spawnArgs, hasLength(1));
    });

    test('a daemon failure is 502 docker_unreachable', () async {
      await store.create(name: 'alpha');
      docker.spawnError = const DockerUnavailableError(
        'Cannot connect to the Docker daemon',
      );
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/rebuild',
        '',
      );

      expect(status, 502);
      expect(jsonDecode(body), {'error': 'docker_unreachable'});
    });

    test('503 docker_unavailable when the host has no docker CLI', () async {
      if (await _hostHasDockerCli()) return;
      await start();

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/rebuild',
        '',
      );

      expect(status, 503);
      expect(jsonDecode(body), {'error': 'docker_unavailable'});
    });

    test('GET is not the rebuild route', () async {
      await start(orb: builder());

      final (status, _) = await _get(server.baseUri, 'api/orb/image/rebuild');

      expect(status, 404);
      expect(docker.spawnArgs, isEmpty);
    });

    test('an empty preset tier answers 200 with an empty tag list — nothing '
        'builds', () async {
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/rebuild',
        '',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'tags': <String>[]});
      // No preset, no build — and no ensure: the sweep is over the preset
      // tier, nothing else (the base rides the ensure chain at need).
      expect(docker.spawnArgs, isEmpty);
      expect(docker.runArgs, isEmpty);
    });
  });
}
