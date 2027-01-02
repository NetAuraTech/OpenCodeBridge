import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_dockerfile.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

/// The bridge's orphan-image cleanup (issue #934), over the docker fake
/// seam: `GET /api/orb/image/orphans` answers the orphan set by the settled
/// rule — every `orb:*` image that is NEITHER (a) the current expected base
/// tag, NOR (b) the expected tag of a stored preset, NOR (c) referenced by a
/// stored orb record (running or stopped) — and `POST /api/orb/image/cleanup`
/// deletes exactly the confirmed tags, re-validating each against the
/// CURRENT orphan set at delete time. The destructive action reads before it
/// deletes (the confirmation dialog's list), and the daemon's real refusal
/// (an image in use) surfaces as the named 409 `image_delete_refused`, never
/// swallowed. Tested at the bridge HTTP seam (the One boundary), prior art:
/// the rebuild endpoint tests (`orb_rebuild_endpoint_test.dart`) — same
/// injection ([BridgeServer.start]'s `orb:` parameter carries the builder
/// over the scripted docker seam), same error family.
///
/// A scripted docker CLI seam, routed by command shape: the cleanup's reads
/// and deletes are distinct docker invocations (`image ls`, `ps -a`,
/// `image inspect`, `image rm`), and the fake answers each by its argv — no
/// positional queue to keep in step.
class _FakeDocker {
  final List<List<String>> runArgs = [];

  /// The `docker image ls` answer: the repository:tag lines the daemon
  /// lists — the sweep filters the `orb:` prefix client-side, so whatever
  /// else the daemon holds never rides.
  List<String> images = [];

  /// The `docker ps -a` answer: the `ocb.image` label values of the labeled
  /// containers, running OR stopped (an empty line is a legacy orb — no
  /// label — which references no tag; docker's in-use refusal is the
  /// backstop for those).
  List<String> labels = [];

  /// The `docker image inspect <tag>` sizes, by tag: a tag absent from the
  /// map answers the daemon's "No such image" — the list-then-inspect
  /// race's skip (gone between the two reads is not an orphan to delete).
  Map<String, int> sizes = {};

  /// The `docker image rm <tag>` refusals, by tag: the tag answers the
  /// refusal's stderr — the daemon's real reason (an image in use).
  final Map<String, String> refusals = {};

  /// The tags whose `docker image rm` answers "No such image" — gone between
  /// the sweep's read and its delete: the silent success (the goal state,
  /// not a refusal).
  final Set<String> goneAtRm = {};

  /// The error the next run throws (cleared once thrown) — the daemon-down
  /// path.
  Object? runError;

  (DockerRunner, DockerSpawner) bind() => (_run, _spawn);

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    final error = runError;
    if (error != null) {
      runError = null;
      throw error;
    }
    if (argv.length >= 2 && argv[0] == 'image' && argv[1] == 'ls') {
      return DockerCliResult(
        exitCode: 0,
        stdout: images.join('\n'),
        stderr: '',
      );
    }
    if (argv[0] == 'ps') {
      return DockerCliResult(
        exitCode: 0,
        stdout: labels.join('\n'),
        stderr: '',
      );
    }
    if (argv.length >= 3 && argv[0] == 'image' && argv[1] == 'inspect') {
      final size = sizes[argv[2]];
      if (size == null) {
        return DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'Error response from daemon: No such image',
        );
      }
      return DockerCliResult(exitCode: 0, stdout: '$size', stderr: '');
    }
    if (argv.length >= 3 && argv[0] == 'image' && argv[1] == 'rm') {
      final tag = argv[2];
      final refusal = refusals[tag];
      if (refusal != null) {
        return DockerCliResult(exitCode: 1, stdout: '', stderr: refusal);
      }
      if (goneAtRm.contains(tag)) {
        return DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'Error response from daemon: No such image',
        );
      }
      return DockerCliResult(exitCode: 0, stdout: tag, stderr: '');
    }
    return DockerCliResult(exitCode: 0, stdout: '', stderr: '');
  }

  Future<DockerProcess> _spawn(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    // The cleanup reads and deletes; it never builds — a spawn here would
    // be a bug the test surfaces, not a scripted answer.
    throw StateError('the cleanup seam never spawns a build');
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
  late Directory dir;
  late OrbBuildContext context;
  late OrbPresetStore store;
  late _FakeDocker docker;
  late BridgeServer server;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('oc-orb-orphan');
    context = OrbBuildContext(dir: dir);
    await context.materialize();
    // The preset tier under the same context root the injected builder
    // hashes (the two-tier layout, issue #848) — hermetic: the sweep never
    // reads the host's real preset tier.
    store = OrbPresetStore(dir: Directory(joinUnderHome(dir.path, 'presets')));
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

  OrbImageBuilder builder({bool Function(String pick)? pickSatisfiable}) {
    final (run, spawn) = docker.bind();
    return OrbImageBuilder(
      context: context,
      run: run,
      spawn: spawn,
      pickSatisfiable: pickSatisfiable,
    );
  }

  /// The `docker image inspect`/`rm` tags the seam saw, in call order.
  List<String> imageCalls(String verb) => [
    for (final argv in docker.runArgs)
      if (argv.length >= 3 && argv[0] == 'image' && argv[1] == verb) argv[2],
  ];

  group('GET /api/orb/image/orphans (issue #934)', () {
    test('the three keep-cases never ride: the base tag, every stored '
        'preset\'s expected tag, and every labeled orb record\'s image', () async {
      final descriptor = await store.create(
        name: 'alpha',
        toolchains: ['node'],
      );
      // The expected tag hashes the GENERATED context's content (issue
      // #852): materialize the descriptor first — the sweep materializes the
      // same descriptor to the same content — so the listed tag is the one
      // the keep set computes.
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: descriptor,
      );
      docker.images = [
        context.expectedTag(), // (a) the current expected base tag — kept
        context.expectedPresetTag(
          'alpha',
        ), // (b) the stored preset's tag — kept
        'orb:ref-aaa111bbb222', // (c) a labeled container's image — kept
        'orb:stale-bbb222ccc333', // orphan
        'orb:gone-aaa111bbb222', // orphan
        'alpine:latest', // not an orb image — filtered client-side
      ];
      // The empty line is a legacy orb (no `ocb.image` label): it references
      // no tag, so it keeps nothing (docker's in-use refusal is its backstop).
      docker.labels = ['orb:ref-aaa111bbb222', ''];
      docker.sizes = {
        'orb:stale-bbb222ccc333': 1024,
        'orb:gone-aaa111bbb222': 2048,
      };
      await start(orb: builder());

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image/orphans',
      );

      expect(status, 200);
      // The orphan set, sorted by tag, each row with its size on disk.
      expect(jsonDecode(body), {
        'orphans': [
          {'tag': 'orb:gone-aaa111bbb222', 'sizeBytes': 2048},
          {'tag': 'orb:stale-bbb222ccc333', 'sizeBytes': 1024},
        ],
      });
      // Only the orphans were inspected for their size — the keep-cases
      // never reach the inspect.
      expect(imageCalls('inspect'), [
        'orb:gone-aaa111bbb222',
        'orb:stale-bbb222ccc333',
      ]);
    });

    test('an image gone between the list and the inspect is skipped', () async {
      docker.images = [context.expectedTag(), 'orb:ghost-999999999999'];
      // No size scripted for the ghost: its inspect answers the daemon's
      // "No such image" — gone mid-sweep, not an orphan to delete.
      await start(orb: builder());

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image/orphans',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'orphans': <Object>[]});
      expect(imageCalls('inspect'), ['orb:ghost-999999999999']);
    });

    test('a preset whose recipe is missing keeps every image of its slug '
        '(conservative — the tag cannot be computed)', () async {
      // The descriptor is written straight to the tier (the transitional
      // state: a pick the app carries no install recipe for — issue #907):
      // the builder's tightened oracle makes the generation refuse, so the
      // preset's expected tag cannot be computed and every `orb:beta-*`
      // image is kept until the recipe lands.
      await File(joinUnderHome(store.dir.path, 'beta')).writeAsString(
        '{"name": "beta", "toolchains": ["node"], '
        '"services": [], "packages": [], "sources": []}\n',
      );
      docker.images = [
        context.expectedTag(),
        'orb:beta-aaa111bbb222',
        'orb:beta-def444555666',
      ];
      await start(orb: builder(pickSatisfiable: (_) => false));

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image/orphans',
      );

      expect(status, 200);
      // Both beta images are kept — the base by (a), nothing else orphans.
      expect(jsonDecode(body), {'orphans': <Object>[]});
      expect(imageCalls('inspect'), isEmpty);
    });

    test('an empty image list answers 200 with an empty orphan list', () async {
      await start(orb: builder());

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image/orphans',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'orphans': <Object>[]});
      // Nothing listed, nothing to keep or delete: one `image ls`, no more.
      expect(docker.runArgs, [
        ['image', 'ls', '--format', '{{.Repository}}:{{.Tag}}'],
      ]);
    });

    test('a daemon failure is 502 docker_unreachable', () async {
      docker.runError = const DockerUnavailableError(
        'Cannot connect to the Docker daemon',
      );
      await start(orb: builder());

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image/orphans',
      );

      expect(status, 502);
      expect(jsonDecode(body), {'error': 'docker_unreachable'});
    });

    test('503 docker_unavailable when the host has no docker CLI', () async {
      if (await _hostHasDockerCli()) return;
      await start();

      final (status, body) = await _get(
        server.baseUri,
        'api/orb/image/orphans',
      );

      expect(status, 503);
      expect(jsonDecode(body), {'error': 'docker_unavailable'});
    });

    test('POST is not the orphans route', () async {
      await start(orb: builder());

      final (status, _) = await _postRaw(
        server.baseUri,
        'api/orb/image/orphans',
        '',
      );

      expect(status, 404);
      expect(docker.runArgs, isEmpty);
    });
  });

  group('POST /api/orb/image/cleanup (issue #934)', () {
    test('deletes the confirmed orphan tags and answers with the deleted '
        'list', () async {
      docker.images = [
        context.expectedTag(),
        'orb:gone-aaa111bbb222',
        'orb:stale-bbb222ccc333',
      ];
      docker.sizes = {
        'orb:gone-aaa111bbb222': 2048,
        'orb:stale-bbb222ccc333': 1024,
      };
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": ["orb:gone-aaa111bbb222", "orb:stale-bbb222ccc333"]}',
      );

      expect(status, 200);
      expect(jsonDecode(body), {
        'deleted': ['orb:gone-aaa111bbb222', 'orb:stale-bbb222ccc333'],
      });
      // One `docker image rm` per confirmed orphan tag.
      expect(imageCalls('rm'), [
        'orb:gone-aaa111bbb222',
        'orb:stale-bbb222ccc333',
      ]);
    });

    test('re-validates at delete time — a tag no longer orphaned is skipped, '
        'never deleted', () async {
      // The confirm cannot race the rule into a deletion: at delete time the
      // orphan set is recomputed, and a tag it no longer answers (now
      // referenced by an orb record, or gone) is skipped.
      docker.images = [context.expectedTag(), 'orb:ref-aaa111bbb222'];
      docker.labels = ['orb:ref-aaa111bbb222']; // referenced now — kept
      docker.sizes = {'orb:ref-aaa111bbb222': 512};
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": ["orb:ref-aaa111bbb222", "${context.expectedTag()}"]}',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'deleted': <String>[]});
      // Nothing removed — not the referenced tag, not the base tag.
      expect(imageCalls('rm'), isEmpty);
    });

    test('the first refusal stops the sweep and surfaces the daemon\'s real '
        'reason (409 image_delete_refused)', () async {
      docker.images = ['orb:gone-aaa111bbb222', 'orb:stale-bbb222ccc333'];
      docker.sizes = {
        'orb:gone-aaa111bbb222': 2048,
        'orb:stale-bbb222ccc333': 1024,
      };
      docker.refusals['orb:gone-aaa111bbb222'] =
          'Error response from daemon: conflict: unable to remove '
          'repository reference: image is being used by a container';
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": ["orb:gone-aaa111bbb222", "orb:stale-bbb222ccc333"]}',
      );

      expect(status, 409);
      final refused = jsonDecode(body) as Map<String, Object?>;
      expect(refused['error'], 'image_delete_refused');
      // The refused tag and the CLI's real reason — never swallowed.
      expect(refused['tag'], 'orb:gone-aaa111bbb222');
      expect(refused['details'], contains('image is being used'));
      // The sweep stops at the first refusal: the second tag never removed.
      expect(imageCalls('rm'), ['orb:gone-aaa111bbb222']);
    });

    test('an image gone at delete answers silently — the goal state, not a '
        'refusal', () async {
      docker.images = ['orb:gone-aaa111bbb222'];
      docker.sizes = {'orb:gone-aaa111bbb222': 2048};
      docker.goneAtRm.add('orb:gone-aaa111bbb222');
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": ["orb:gone-aaa111bbb222"]}',
      );

      expect(status, 200);
      expect(jsonDecode(body), {
        'deleted': ['orb:gone-aaa111bbb222'],
      });
    });

    test('a malformed tags field is 400 invalid_body', () async {
      await start(orb: builder());

      final (notAList, _) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": "nope"}',
      );
      final (nonStrings, _) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": [1, 2]}',
      );

      expect(notAList, 400);
      expect(nonStrings, 400);
      expect(docker.runArgs, isEmpty);
    });

    test('an absent tags field is the empty list — nothing deleted', () async {
      // The field's optional-field convention (the preset endpoints'):
      // absent carries no picks, so nothing is confirmed and nothing goes.
      docker.images = [context.expectedTag()];
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{}',
      );

      expect(status, 200);
      expect(jsonDecode(body), {'deleted': <String>[]});
      expect(imageCalls('rm'), isEmpty);
    });

    test('a daemon failure is 502 docker_unreachable', () async {
      docker.runError = const DockerUnavailableError(
        'Cannot connect to the Docker daemon',
      );
      await start(orb: builder());

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": ["orb:gone-aaa111bbb222"]}',
      );

      expect(status, 502);
      expect(jsonDecode(body), {'error': 'docker_unreachable'});
    });

    test('503 docker_unavailable when the host has no docker CLI', () async {
      if (await _hostHasDockerCli()) return;
      await start();

      final (status, body) = await _postRaw(
        server.baseUri,
        'api/orb/image/cleanup',
        '{"tags": ["orb:gone-aaa111bbb222"]}',
      );

      expect(status, 503);
      expect(jsonDecode(body), {'error': 'docker_unavailable'});
    });
  });
}
