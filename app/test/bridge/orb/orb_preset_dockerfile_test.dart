import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_catalogue.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_dockerfile.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

import '../../support/posix_skip.dart';

/// The generated preset Dockerfile (spec #846, issue #851): generation is
/// a pure function of the descriptor + the Catalogue recipe, tested at the
/// builder/build-context seam (the spec's testing decision), prior art:
/// `orb_image_builder_test.dart` and `orb_build_context_test.dart`. The
/// three acceptance criteria: the Dockerfile is `FROM orb:base-<hash>` +
/// the node layer + the pin ARG; the build-time pin enforcement fails the
/// build on version drift; the generation is deterministic (the output
/// verifiable without a build).
void main() {
  // The tracer bullet's descriptor: the node pick, nothing else.
  const nodeDescriptor = <String, Object?>{
    'name': 'node-dev',
    'toolchains': ['node'],
    'services': <String>[],
    'packages': <String>[],
    'sources': <String>[],
  };

  group('OrbPresetDockerfile.generate (issue #851)', () {
    test('the generated Dockerfile is FROM orb:base-<hash> + the node layer '
        '+ the pin ARG', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: nodeDescriptor,
      );

      // Criterion 1: FROM the shared base image, the node layer, the
      // pin ARG — the node recipe is the official tarball install at the
      // pinned version, npm pinned beside it (the shipped image's
      // mechanism).
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG NODE_VERSION='));
      expect(dockerfile, contains(r'node-v${NODE_VERSION}-linux-x64.tar.xz'));
      expect(dockerfile, contains(r'npm@${NPM_VERSION}'));
    });

    test('the pin ARG carries the catalogue\'s resolved pin for the entry', () {
      // The pin is the Catalogue's current pin (the embedded Dockerfile's
      // ARG default — the single source, issue #354): the generated ARG
      // carries exactly the version the Catalogue resolves for the
      // entry, never a frozen copy beside it.
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: nodeDescriptor,
      );
      final node = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'node',
      );

      expect(dockerfile, contains('ARG NODE_VERSION=${node['version']}'));
    });

    test(
      'build-time pin enforcement fails the build on version drift',
      () async {
        // Criterion 2: the enforcement RUN mirrors the shipped image's
        // pin-check idiom — the produced version is grepped against the
        // pin ARG; a drift makes the grep miss and the RUN (set -e) fail
        // the build. Verified without a build: the generated enforcement
        // runs under /bin/sh against a fake toolchain (the entrypoint
        // harness's precedent) — the versions matching the pins pass, a
        // drifted version fails.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: nodeDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARGs) — exactly one.
        final enforcement = _runInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = _argDefaults(dockerfile);

        // The produced versions match the pins: the enforcement passes.
        expect(
          await _runUnderSh(
            script: enforcement.single,
            env: args,
            nodeVersion: args['NODE_VERSION']!,
            npmVersion: args['NPM_VERSION']!,
          ),
          0,
        );
        // A node drift: the produced version differs from the pin — the
        // build fails.
        expect(
          await _runUnderSh(
            script: enforcement.single,
            env: args,
            nodeVersion: '99.0.0',
            npmVersion: args['NPM_VERSION']!,
          ),
          isNot(0),
        );
        // An npm drift: the same verdict.
        expect(
          await _runUnderSh(
            script: enforcement.single,
            env: args,
            nodeVersion: args['NODE_VERSION']!,
            npmVersion: '99.0.0',
          ),
          isNot(0),
        );
      },
    );

    test('generation is deterministic from descriptor + catalogue recipe', () {
      // Criterion 3: the same descriptor generates the same bytes — and
      // a different descriptor generates a different Dockerfile (the
      // output tracks the descriptor, verifiable without a build).
      final first = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: nodeDescriptor,
      );
      final second = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: nodeDescriptor,
      );
      expect(first, second);

      final bare = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: {'name': 'bare'},
      );
      expect(bare, isNot(first));
    });

    test('a pick whose entry carries no recipe yet is a named refusal', () {
      // The Catalogue carries php (#847) but the app ships no recipe for
      // it yet: generation refuses with the pick named, never a
      // Dockerfile silently missing the layer.
      expect(
        () => OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: {
            'name': 'php-dev',
            'toolchains': ['php'],
          },
        ),
        throwsA(
          isA<OrbPresetRecipeMissingError>().having(
            (e) => e.pick,
            'pick',
            'php',
          ),
        ),
      );
    });

    test('a pick outside the catalogue is a named refusal', () {
      // The store refuses unknown picks at create (#850); a descriptor
      // that reached the generator any other way is refused here too —
      // never a silently dropped pick.
      expect(
        () => OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: {
            'name': 'dev',
            'toolchains': ['bogus'],
          },
        ),
        throwsA(
          isA<OrbToolchainUnknownError>().having(
            (e) => e.pick,
            'pick',
            'bogus',
          ),
        ),
      );
    });

    test('a malformed pick field is an invalid preset', () {
      // The descriptor's pick field is not a list: the descriptor is
      // invalid (the store's family, #850), never a silently empty
      // composition.
      expect(
        () => OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: {'name': 'dev', 'toolchains': 'node'},
        ),
        throwsA(isA<OrbPresetInvalidError>()),
      );
    });

    test('a bare descriptor generates the base alone — no layers, no pins', () {
      // The empty preset (issue #850 allows a bare name): the image is
      // the mechanism base — no pick layers, no pin ARGs, no
      // enforcement.
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: {'name': 'bare'},
      );

      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, isNot(contains('ARG ')));
      expect(dockerfile, isNot(contains('RUN ')));
    });
  });

  group('the generated context materializes (issue #851)', () {
    late Directory dir;
    late OrbBuildContext context;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-preset-ctx');
      context = OrbBuildContext(dir: dir);
      await context.materialize(); // The startup materialization.
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('the generated Dockerfile lands under images/<slug>/ and its FROM '
        'carries the base tag', () async {
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );

      final file = File(
        joinUnderHome(context.imagesDir.path, 'node-dev/Dockerfile'),
      );
      expect(file.existsSync(), isTrue);
      final content = file.readAsStringSync();
      expect(content, contains('FROM ${context.expectedTag()}'));
      expect(content, contains('ARG NODE_VERSION='));
    });

    test('materialize is deterministic — the same descriptor writes the same '
        'bytes', () async {
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );
      final first = File(
        joinUnderHome(context.imagesDir.path, 'node-dev/Dockerfile'),
      ).readAsStringSync();
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );
      final second = File(
        joinUnderHome(context.imagesDir.path, 'node-dev/Dockerfile'),
      ).readAsStringSync();

      expect(second, first);
    });

    test('a changed descriptor overwrites the generated context — the '
        'artefact follows the descriptor', () async {
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: {'name': 'node-dev'}, // The same slug, bare now.
      );

      final content = File(
        joinUnderHome(context.imagesDir.path, 'node-dev/Dockerfile'),
      ).readAsStringSync();
      expect(content, isNot(contains('ARG NODE_VERSION=')));
      expect(content, contains('FROM ${context.expectedTag()}'));
    });
  });
}

/// The Dockerfile's RUN instructions, line continuations joined — the
/// shell docker runs per instruction.
List<String> _runInstructions(String dockerfile) {
  final instructions = <String>[];
  final buffer = StringBuffer();
  var collecting = false;
  for (final raw in dockerfile.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    var continues = false;
    if (line.endsWith('\\')) {
      continues = true;
      line = line.substring(0, line.length - 1).trimRight();
    }
    if (!collecting) {
      if (!line.startsWith('RUN ')) continue;
      collecting = true;
      buffer.clear();
      buffer.write(line.substring(4));
    } else {
      buffer.write(line);
    }
    if (continues) {
      buffer.write(' ');
    } else {
      instructions.add(buffer.toString());
      collecting = false;
    }
  }
  return instructions;
}

/// The Dockerfile's ARG defaults — the environment docker expands into the
/// build (the ARGs a RUN sees).
Map<String, String> _argDefaults(String dockerfile) {
  final args = <String, String>{};
  for (final line in dockerfile.split('\n')) {
    final match = RegExp(r'^ARG (\w+)=(\S+)').firstMatch(line);
    if (match == null) continue;
    final name = match.group(1);
    final version = match.group(2);
    if (name == null || version == null) continue;
    args[name] = version;
  }
  return args;
}

/// Runs one generated RUN instruction under /bin/sh with the Dockerfile's
/// ARG defaults exported and a fake `node`/`npm` on PATH answering the
/// given versions — the enforcement's shell semantics (the entrypoint
/// harness's precedent): docker runs the RUN under `set -e`, so the exit
/// code here is the build's verdict.
Future<int> _runUnderSh({
  required String script,
  required Map<String, String> env,
  required String nodeVersion,
  required String npmVersion,
}) async {
  final root = await Directory.systemTemp.createTemp('oc-orb-pin-');
  try {
    final bin = Directory('${root.path}/bin')..createSync();
    _fakeTool(bin, 'node', 'v$nodeVersion');
    _fakeTool(bin, 'npm', npmVersion);
    final result = await Process.run(
      '/bin/sh',
      ['-c', script],
      environment: {
        ...env,
        // The `:` PATH separator (the POSIX list separator — the
        // entrypoint harness's convention), the fake toolchain first.
        'PATH': '${bin.path}:${Platform.environment['PATH']!}',
      },
    );
    return result.exitCode;
  } finally {
    await root.delete(recursive: true);
  }
}

/// A fake tool answering [version] to `--version` (the entrypoint
/// harness's fake-toolchain pattern).
void _fakeTool(Directory bin, String name, String version) {
  final file = File('${bin.path}/$name')
    ..writeAsStringSync('#!/bin/sh\nprintf \'%s\\n\' \'$version\'\n');
  Process.runSync('chmod', ['+x', file.path]);
}
