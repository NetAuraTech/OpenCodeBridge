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

/// The eager preset build's status surface (issue #935): creating or editing
/// a preset kicks its image build **in the background** on the bridge
/// ([OrbImageBuilder.kickPresetBuild] — the build takes minutes, it never
/// blocks the HTTP answer), and `GET /api/orb/preset-builds` answers the
/// trackers: one `building` row per preset whose build is in flight (the
/// eager kicks' window — the whole ensure chain, the base build included —
/// and the per-tag lock's in-flight preset builds) and one `failed` row per
/// preset whose last eager build failed, its `reason` the badge's tap text.
/// A failed eager build **keeps the preset** (the descriptor is valid, the
/// lazy path is the safety net — no rollback); a success retires the failure.
/// Tested at the bridge HTTP seam (the One boundary), prior art: the rebuild
/// endpoint test (`orb_rebuild_endpoint_test.dart`) and the preset endpoint
/// tests (`orb_preset_endpoint_test.dart`).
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

/// The DockerRunner/DockerSpawner seam, scripted — tag-aware, so concurrent
/// kicks never race for an answer: `docker image inspect` answers the
/// mechanism base per [basePresent] (the ensure chain's head, issue #849)
/// and every preset tag missing (each build spawns), and `docker build`
/// hands back one fake child per tag — the test drives each child's exit.
class _FakeDocker {
  final List<List<String>> runArgs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> spawned = [];
  final Map<String, List<_FakeProcess>> _byTag = {};

  /// Whether `docker image inspect` answers the mechanism base present (the
  /// default — the ensure chain reuses it); `false` makes the base build.
  bool basePresent = true;

  (DockerRunner, DockerSpawner) bind() => (_run, _spawn);

  /// The newest fake child spawned for [tag] — the test drives its exit.
  _FakeProcess processFor(String tag) => _byTag[tag]!.last;

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    final tag = argv.last;
    // The base tag names no preset (issue #849's tier — the reserved `base`
    // prefix); every preset tag is missing, so each ensure chain builds it.
    if (OrbBuildContext.presetSlugOf(tag) == null) {
      return basePresent ? _presentImage : _missingImage;
    }
    return _missingImage;
  }

  Future<DockerProcess> _spawn(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    spawnArgs.add(List.of(argv));
    final tag = argv[2];
    final process = _FakeProcess();
    (_byTag[tag] ??= <_FakeProcess>[]).add(process);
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

Future<(int, String)> _putRaw(Uri base, String path, String body) async {
  final client = HttpClient();
  try {
    final request = await client.putUrl(base.replace(path: path));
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

/// The status surface's rows: `GET /api/orb/preset-builds` answers
/// `{"builds": […]}`.
Future<List<Map<String, Object?>>> _builds(Uri base) async {
  final (status, body) = await _get(base, 'api/orb/preset-builds');
  expect(status, 200);
  final decoded = jsonDecode(body) as Map<String, Object?>;
  return [
    for (final row in decoded['builds']! as List) row! as Map<String, Object?>,
  ];
}

/// Polls the status surface until [done] answers it — the settle is async
/// (the kick's window drops at the settle, the failure records afresh).
Future<List<Map<String, Object?>>> _buildsUntil(
  Uri base,
  bool Function(List<Map<String, Object?>> rows) done, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    final rows = await _builds(base);
    if (done(rows)) return rows;
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for the build status (last answer: $rows)');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

/// On a host with the docker CLI on PATH the bridge default builds a real
/// orb builder, so the no-builder path is not observable there: the test
/// marks itself skipped and returns true.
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
  group('GET /api/orb/preset-builds (issue #935)', () {
    late Directory dir;
    late OrbBuildContext context;
    late OrbPresetStore store;
    late _FakeDocker docker;
    late BridgeServer server;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-preset-builds');
      context = OrbBuildContext(dir: dir);
      await context.materialize();
      // The preset tier under the same context root the injected builder
      // hashes (the two-tier layout, issue #848) — hermetic: the kicks
      // never read the host's real preset tier.
      store = OrbPresetStore(dir: context.presetsDir);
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

    test('create kicks the eager build — the answer is immediate while the '
        'build runs, the status shows the loader until the settle', () async {
      // The base is missing: the kick's window covers the whole ensure
      // chain — the base build (the chain's head, issue #849) included —
      // so the loader stands from the kick, not only from the preset
      // tag's own build.
      docker.basePresent = false;
      await start(orb: builder());

      final pending = _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node'],
        }),
      );
      // The kick's ensure chain reaches the base build and stalls on the
      // fake child — the answer must not wait for it (the build takes
      // minutes on a real host; the POST never blocks).
      await _until(() => docker.spawnArgs.length == 1);
      final (status, answer) = await pending;

      expect(status, 201);
      expect(jsonDecode(answer), {
        'name': 'dev',
        'toolchains': ['node'],
        'services': <String>[],
        'packages': <String>[],
        'sources': <String>[],
      });
      // The loader stands from the kick — the eager window, base build
      // included (the status surface answers it, not the tag lock alone).
      expect(await _builds(server.baseUri), [
        {'preset': 'dev', 'state': 'building'},
      ]);
      // The chain's head: the base builds from the base tier…
      expect(docker.spawnArgs[0], [
        'build',
        '-t',
        context.expectedTag(),
        joinUnderHome(dir.path, 'base'),
      ]);
      docker.processFor(context.expectedTag()).exit(0);
      // …then the preset image builds from its generated context.
      await _until(() => docker.spawnArgs.length == 2);
      expect(docker.spawnArgs[1], [
        'build',
        '-t',
        context.expectedPresetTag('dev'),
        joinUnderHome(dir.path, 'images/dev'),
      ]);
      docker.processFor(context.expectedPresetTag('dev')).exit(0);
      // The settle: the kick's window drops — the answer stands empty.
      expect(
        await _buildsUntil(server.baseUri, (rows) => rows.isEmpty),
        isEmpty,
      );
      // The kick never touches the tier: the descriptor stands.
      expect(File(joinUnderHome(dir.path, 'presets/dev')).existsSync(), true);
    });

    test('the lazy ensure chain surfaces its preset tag — the base tag names '
        'no preset, so a base build alone answers nothing', () async {
      // The lazy path (no kick — [OrbImageBuilder.ensurePresetImage]
      // called directly): only the per-tag lock tracks it, and the base
      // tag names no preset ([OrbBuildContext.presetSlugOf] maps a preset
      // tag to its preset — the base's maps to null), so the base build
      // answers no row; the preset's own build does.
      docker.basePresent = false;
      // One builder — the one the server serves the status of (the lazy
      // ensure rides the same instance the trackers live on).
      final build = builder();
      await start(orb: build);

      final pending = build.ensurePresetImage({
        'name': 'dev',
        'toolchains': ['node'],
        'services': <String>[],
        'packages': <String>[],
        'sources': <String>[],
      });
      await _until(() => docker.spawnArgs.length == 1);
      // The base build in flight: no row — the base tag names no preset.
      expect(await _builds(server.baseUri), isEmpty);
      docker.processFor(context.expectedTag()).exit(0);
      await _until(() => docker.spawnArgs.length == 2);
      // The preset's build in flight: its tag maps to the preset.
      expect(await _builds(server.baseUri), [
        {'preset': 'dev', 'state': 'building'},
      ]);
      docker.processFor(context.expectedPresetTag('dev')).exit(0);
      expect(await pending, context.expectedPresetTag('dev'));
      expect(
        await _buildsUntil(server.baseUri, (rows) => rows.isEmpty),
        isEmpty,
      );
    });

    test('edit kicks the same build — the moved descriptor builds under its '
        'new tag', () async {
      await start(orb: builder());
      // The create's kick builds the descriptor as it stands.
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node'],
        }),
      );
      await _until(() => docker.spawnArgs.length == 1);
      docker.processFor(context.expectedPresetTag('dev')).exit(0);
      expect(
        await _buildsUntil(server.baseUri, (rows) => rows.isEmpty),
        isEmpty,
      );
      final firstTag = docker.spawnArgs[0][2];

      // The edit's kick (issue #935's symmetry): the descriptor move
      // changes the generated context's content — the expected tag moves
      // with it, and the image follows without waiting for a spawn.
      final (status, _) = await _putRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'services': ['mysql'],
        }),
      );
      expect(status, 200);
      await _until(() => docker.spawnArgs.length == 2);
      // The loader stands for the edit's kick.
      expect(await _builds(server.baseUri), [
        {'preset': 'dev', 'state': 'building'},
      ]);
      // The second build's tag is the moved one: the descriptor's new
      // composition hashes differently, and the tag is the expected one
      // of the re-materialized context.
      final secondTag = docker.spawnArgs[1][2];
      expect(secondTag, isNot(firstTag));
      expect(secondTag, context.expectedPresetTag('dev'));
      docker.processFor(secondTag).exit(0);
      expect(
        await _buildsUntil(server.baseUri, (rows) => rows.isEmpty),
        isEmpty,
      );
    });

    test('a failed eager build keeps the preset — the status names the '
        'reason, the descriptor stands', () async {
      await start(orb: builder());
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node'],
        }),
      );
      await _until(() => docker.spawnArgs.length == 1);
      // The build fails — the failure never escapes the kick (it is
      // fire-and-forget by contract); the status surface carries it.
      docker.processFor(context.expectedPresetTag('dev')).exit(1);

      final rows = await _buildsUntil(
        server.baseUri,
        (rows) => rows.length == 1 && rows.single['state'] == 'failed',
      );
      expect(rows.single['preset'], 'dev');
      // The reason is the badge's tap text: the failed build's tag and
      // exit code (the family's named error).
      final reason = rows.single['reason']! as String;
      expect(reason, contains(context.expectedPresetTag('dev')));
      expect(reason, contains('exited 1'));
      // A failed eager build KEEPS the preset — no rollback (the
      // descriptor is valid, the failure is environmental; the lazy path
      // is the safety net: the next spawn re-tries and surfaces the
      // real error there).
      expect(File(joinUnderHome(dir.path, 'presets/dev')).existsSync(), true);
    });

    test('a new kick supersedes the failed row — the loader wins while the '
        'build runs, the success retires the failure', () async {
      await start(orb: builder());
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'toolchains': ['node'],
        }),
      );
      await _until(() => docker.spawnArgs.length == 1);
      docker.processFor(context.expectedPresetTag('dev')).exit(1);
      await _buildsUntil(
        server.baseUri,
        (rows) => rows.length == 1 && rows.single['state'] == 'failed',
      );

      // The edit re-kicks: the new kick retires the recorded failure —
      // the loader supersedes the stale failure while its build runs,
      // and the row answers `building` only.
      final (status, _) = await _putRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({
          'name': 'dev',
          'services': ['mysql'],
        }),
      );
      expect(status, 200);
      expect(await _builds(server.baseUri), [
        {'preset': 'dev', 'state': 'building'},
      ]);
      await _until(() => docker.spawnArgs.length == 2);
      docker.processFor(docker.spawnArgs[1][2]).exit(0);
      // The success retires the failure for good (any successful build
      // of the preset does — the badge is the failed build's).
      expect(
        await _buildsUntil(server.baseUri, (rows) => rows.isEmpty),
        isEmpty,
      );
    });

    test('the rows are sorted by preset name — two failed presets each carry '
        'their reason', () async {
      await start(orb: builder());
      // Two kicks, created out of order: the answer is deterministic,
      // by name (the tier's order).
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'zeta'}),
      );
      await _postRaw(
        server.baseUri,
        'api/orb/presets',
        jsonEncode({'name': 'alpha'}),
      );
      await _until(() => docker.spawnArgs.length == 2);
      docker.processFor(context.expectedPresetTag('zeta')).exit(1);
      docker.processFor(context.expectedPresetTag('alpha')).exit(1);

      final rows = await _buildsUntil(
        server.baseUri,
        (rows) => rows.length == 2 && rows.every((r) => r['state'] == 'failed'),
      );
      // Sorted by preset name — the deterministic answer.
      expect([for (final row in rows) row['preset']], ['alpha', 'zeta']);
      expect(
        rows[0]['reason']! as String,
        contains(context.expectedPresetTag('alpha')),
      );
      expect(
        rows[1]['reason']! as String,
        contains(context.expectedPresetTag('zeta')),
      );
    });

    test('nothing in flight, nothing failed — the empty list', () async {
      await start(orb: builder());

      expect(await _builds(server.baseUri), isEmpty);
    });

    test(
      'no builder wired — the empty list, whatever the tier holds',
      () async {
        // The status surface is a pure read of the image builder's trackers:
        // with no builder there is nothing to build and nothing tracked.
        await start();
        await store.create(name: 'dev', toolchains: ['node']);

        expect(await _builds(server.baseUri), isEmpty);
      },
    );

    test(
      'a host without the docker CLI stores the preset and kicks nothing',
      () async {
        if (await _hostHasDockerCli()) return;
        // No docker CLI: the bridge builds no builder — the create still
        // stores the descriptor (the tier stands) and nothing kicks (the
        // lazy path stays the only build route).
        await start();

        final (status, _) = await _postRaw(
          server.baseUri,
          'api/orb/presets',
          jsonEncode({
            'name': 'dev',
            'toolchains': ['node'],
          }),
        );

        expect(status, 201);
        expect(File(joinUnderHome(dir.path, 'presets/dev')).existsSync(), true);
        expect(await _builds(server.baseUri), isEmpty);
      },
    );
  });
}
