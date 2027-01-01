import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_embedded.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_dockerfile.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

void main() {
  group('OrbBuildContext.materialize (issue #92)', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-ctx');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('writes the embedded files into the base tier when the dir is '
        'missing', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      for (final entry in OrbEmbedded.files.entries) {
        final file = File('${dir.path}/base/${entry.key}');
        expect(
          file.readAsStringSync(),
          entry.value,
          reason: 'the ${entry.key} comes from the embedded copy',
        );
      }
    });

    test('materializes the two-tier layout: base/, presets/, images/ '
        '(issue #848)', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      expect(
        context.baseDir.existsSync(),
        isTrue,
        reason: 'the mechanism base tier holds the embedded files',
      );
      expect(
        context.presetsDir.existsSync(),
        isTrue,
        reason: 'the preset descriptor tier (issue #850) exists, empty',
      );
      expect(
        context.imagesDir.existsSync(),
        isTrue,
        reason: 'the generated per-preset context tier (issue #851) exists',
      );
      for (final entry in OrbEmbedded.files.entries) {
        expect(
          File('${dir.path}/base/${entry.key}').existsSync(),
          isTrue,
          reason: '${entry.key} materializes under base/',
        );
      }
    });

    test(
      'the materialized boot script starts at the shebang (issue #145)',
      () async {
        // The bridge builds the image from this dir. A leading newline (or a
        // BOM) before `#!/bin/sh` runs the script fine but the image's
        // `docker exec`/`exec` form fatals with `exec format error` — the
        // failure a hand-written context hit. The embedded value must start at
        // byte 0 with the shebang.
        const key = 'orb-entrypoint.sh';
        final context = OrbBuildContext(dir: dir);
        await context.materialize();
        final written = File('${dir.path}/base/$key').readAsBytesSync();
        expect(written.sublist(0, 10), ascii.encode('#!/bin/sh\n'));
        expect(written, utf8.encode(OrbEmbedded.files[key]!));
      },
    );

    test('replaces an existing file when it differs from the embedded copy '
        '(issue #932)', () async {
      // The un-pin: the Dockerfile is the app's artefact like every other
      // embedded file — a stale on-disk copy is replaced whenever the
      // embedded content differs, so an app update's base definition reaches
      // every host instead of stranding it on the version that first
      // materialized the file. No preservation of user edits: the maintainer
      // never hand-edits the base Dockerfile.
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      final embeddedTag = context.expectedTag();
      final file = File('${dir.path}/base/Dockerfile');
      await file.writeAsString('ARG OPENCODE_VERSION=9.9.9\n');
      await context.materialize();
      expect(
        file.readAsStringSync(),
        OrbEmbedded.files['Dockerfile'],
        reason: 'the embedded copy replaces the stale on-disk one',
      );
      // The replacement restores the embedded content's hash: the tag moves
      // back to it (the stranded copy's tag goes with the copy).
      expect(context.expectedTag(), embeddedTag);
    });

    test('a stale boot script and a stale Dockerfile are both replaced on '
        'the next startup (issues #145, #932)', () async {
      // The defect: the app's own code (the entrypoint) was written
      // create-if-missing like the user's Dockerfile, so an install created
      // at 2026-11-05 froze a 60-line entrypoint forever — #94's services,
      // #120's GH_CONFIG_DIR export and #149's shell probe never reached any
      // orb, and the image tag stayed in sync with that frozen file by
      // construction. The app's code must follow the app — and since #932
      // the Dockerfile is the app's code too: the last create-if-missing pin
      // stranded hosts on a stale base whose toolchains collided with the
      // preset recipes.
      final stale =
          '#!/bin/sh\n'
          '# Orb container entrypoint (issue #93),\n'
          'exec opencode serve --hostname 0.0.0.0 --port 4096\n';
      Directory('${dir.path}/base').createSync(recursive: true);
      File('${dir.path}/base/orb-entrypoint.sh').writeAsStringSync(stale);
      final staleDockerfile = 'ARG OPENCODE_VERSION=9.9.9\n';
      File('${dir.path}/base/Dockerfile').writeAsStringSync(staleDockerfile);

      final context = OrbBuildContext(dir: dir);
      await context.materialize();

      // The app's code follows the app...
      expect(
        File('${dir.path}/base/orb-entrypoint.sh').readAsStringSync(),
        OrbEmbedded.files['orb-entrypoint.sh'],
        reason: 'a stale entrypoint must be upgraded, not frozen',
      );
      // ... and it is NOT the stale bytes (the anti-tautology half).
      expect(
        File('${dir.path}/base/orb-entrypoint.sh').readAsStringSync(),
        isNot(stale),
      );
      expect(
        File('${dir.path}/base/orb-entrypoint.sh').readAsStringSync(),
        contains('GH_CONFIG_DIR'),
      );
      expect(
        File('${dir.path}/base/orb-entrypoint.sh').readAsStringSync(),
        contains('stage: shell'),
      );
      // ... and so does the Dockerfile (#932): the stale copy is replaced
      // by the embedded one, not kept — the base tier tracks the app.
      expect(
        File('${dir.path}/base/Dockerfile').readAsStringSync(),
        OrbEmbedded.files['Dockerfile'],
      );
      expect(
        File('${dir.path}/base/Dockerfile').readAsStringSync(),
        isNot(staleDockerfile),
      );
    });

    test('is stable across startups: the tag does not change', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      final first = context.expectedTag();
      await context.materialize(); // The next app startup.
      expect(context.expectedTag(), first);
    });

    test('the tag is orb:base-<12 hex characters> (issue #849)', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      expect(
        context.expectedTag(),
        matches(RegExp(r'^orb:base-[0-9a-f]{12}$')),
      );
    });

    test('an on-disk edit changes the tag (the new tag builds without '
        'touching the existing image)', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      final before = context.expectedTag();
      await File('${dir.path}/base/Dockerfile')
          .writeAsString('ARG OPENCODE_VERSION=2.1.5\n');
      expect(context.expectedTag(), isNot(before));
    });

    test('the tag tracks the base tier — the preset tiers (empty until the '
        'preset system lands) never move it (issue #848)', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      final before = context.expectedTag();
      // A preset descriptor (issue #850) is not part of the built image —
      // its arrival must not churn the tag of the image built from base/.
      await File('${dir.path}/presets/node').writeAsString('{}');
      expect(context.expectedTag(), before);
      // A base-tier edit does move it: the tag is the content hash of the
      // build context, which is the base tier.
      await File('${dir.path}/base/orb-entrypoint.sh')
          .writeAsString('#!/bin/sh\n');
      expect(context.expectedTag(), isNot(before));
    });

    test('reset = delete the files: the next materialize restores the '
        'embedded copy and the original tag', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      final first = context.expectedTag();
      await dir.delete(recursive: true);
      await context.materialize();
      expect(context.expectedTag(), first);
      expect(
        File('${dir.path}/base/Dockerfile').readAsStringSync(),
        OrbEmbedded.files['Dockerfile'],
      );
    });
  });

  group('OrbBuildContext preset tags (issue #852)', () {
    // The tracer bullet's descriptor: the node pick, nothing else.
    const nodeDescriptor = <String, Object?>{
      'name': 'node-dev',
      'toolchains': ['node'],
    };

    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('oc-orb-preset-tag');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('the preset tag is orb:<slug>-<12 hex characters>', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );

      // The single `orb` docker repo, the preset's slug, the 12-hex content
      // hash of its generated context (issue #851's materialization).
      expect(
        context.expectedPresetTag('node-dev'),
        matches(RegExp(r'^orb:node-dev-[0-9a-f]{12}$')),
      );
    });

    test('the preset tag tracks the generated context: the same descriptor '
        'regenerates the same tag, an edited context moves it', () async {
      final context = OrbBuildContext(dir: dir);
      await context.materialize();
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );
      final first = context.expectedPresetTag('node-dev');

      // The same descriptor regenerates the same context: the tag is
      // stable across the lazy builds (the tag does not churn).
      await OrbPresetDockerfile.materialize(
        context: context,
        descriptor: nodeDescriptor,
      );
      expect(context.expectedPresetTag('node-dev'), first);

      // The generated file's content moves the tag: the preset image is in
      // sync with its context by construction (the base tier's rule,
      // issue #849).
      final file = File(
        joinUnderHome(context.imagesDir.path, 'node-dev/Dockerfile'),
      );
      await file.writeAsString('FROM orb:base-000000000000\n');
      expect(context.expectedPresetTag('node-dev'), isNot(first));
    });
  });

  group('OrbEmbedded.toolchain (issue #354)', () {
    // The pins are the spec §5.1 values, hardcoded here as the independent
    // expectations: a parser that reads them off the Dockerfile and a list
    // that is hand-maintained in prose must agree on both sides. Since
    // ADR-0017 (issue #910) the base image carries **mechanism only** — the
    // surfaced pins are the mechanism's own implementation pins, in the
    // Dockerfile's order; the catalogue entries' pins live as Dart constants
    // in the Catalogue and never surface here.
    const expectedPins = [
      'NODE_VERSION=22.14.0',
      'NPM_VERSION=10.9.2',
      'OPENCODE_VERSION=2.2.7',
      'GIT_VERSION=2.43',
      'GH_VERSION=2.103.3',
    ];

    test('the surfaced toolchain is the Dockerfile ARG defaults', () {
      // The base image is an image, not a toolchain, so it is not surfaced.
      expect(OrbEmbedded.toolchain, expectedPins);
    });

    test('a changed image definition changes the surfaced toolchain '
        '(the drift is observable)', () {
      // The drift-proof (issue #354, acceptance #3): the visible toolchain
      // is produced from the image definition, so a Dockerfile that bumps a
      // pin (or adds one) surfaces the bump — the parser reads the file,
      // it does not echo a second list.
      final dockerfile = OrbEmbedded.files['Dockerfile']!;
      final bumped = dockerfile
          .replaceFirst('NODE_VERSION=22.14.0', 'NODE_VERSION=22.15.0')
          .replaceFirst('GH_VERSION=2.103.3', 'GH_VERSION=2.104.0');
      expect(bumped, isNot(dockerfile));
      final parsed = OrbEmbedded.parseToolchain(bumped);
      expect(parsed, isNot(OrbEmbedded.toolchain));
      expect(parsed, contains('NODE_VERSION=22.15.0'));
      expect(parsed, contains('GH_VERSION=2.104.0'));
      expect(parsed, isNot(contains('NODE_VERSION=22.14.0')));
      expect(parsed, isNot(contains('GH_VERSION=2.103.3')));
      // Every other pin still reads off the definition.
      expect(
        parsed,
        containsAll(
          expectedPins.where(
            (p) => !p.startsWith('NODE_VERSION') && !p.startsWith('GH_VERSION'),
          ),
        ),
      );
    });
  });

  group('OrbEmbedded (issue #92)', () {
    test('the Dockerfile is not pinned — the app owns the whole base tier '
        '(issue #932)', () {
      // The un-pin's vocabulary half: no user-owned carve-out remains, so
      // every embedded file is re-written whenever it differs from the
      // embedded copy — a hand-edit of the on-disk Dockerfile is replaced
      // at the next startup, never preserved.
      expect(
        OrbEmbedded.pinnedFiles,
        isNot(contains('Dockerfile')),
        reason: 'the Dockerfile belongs to the app, not the user',
      );
      expect(
        OrbEmbedded.pinnedFiles,
        isEmpty,
        reason: 'the Dockerfile was the only pin — #932 un-pinned it',
      );
    });

    test('the Dockerfile pins the mechanism as ARGs with defaults — and '
        'carries no catalogue-entry ARG (ADR-0017, issue #910)', () {
      final dockerfile = OrbEmbedded.files['Dockerfile']!;
      for (final arg in [
        'BASE_IMAGE=ubuntu:24.04',
        'NODE_VERSION=22.14.0',
        'NPM_VERSION=10.9.2',
        'OPENCODE_VERSION=2.2.7',
        'GIT_VERSION=2.43',
        'GH_VERSION=2.103.3',
      ]) {
        expect(dockerfile, contains('ARG $arg'), reason: 'missing pin: $arg');
      }
      // The catalogue's pins live as Dart constants in the Catalogue — no
      // catalogue-entry ARG rides the base image anymore: the parse (#354)
      // is deprecated for catalogue entries, and a stray ARG would be a
      // second source to drift.
      for (final arg in [
        'PHP_VERSION',
        'FLUTTER_VERSION',
        'RUST_VERSION',
        'PYTHON_VERSION',
        'GO_VERSION',
        'GO_SHA256',
        'POSTGRES_VERSION',
        'REDIS_VERSION',
        'TYPESENSE_VERSION',
        'MAILHOG_VERSION',
        'MYSQL_VERSION',
      ]) {
        expect(
          dockerfile,
          isNot(contains('ARG $arg')),
          reason: 'the base carries no catalogue pin: $arg',
        );
      }
    });

    test('installs opencode v2 from @opencode/cli', () {
      final dockerfile = OrbEmbedded.files['Dockerfile']!;
      expect(dockerfile, contains(r'@opencode/cli@${OPENCODE_VERSION}'));
    });

    test('the base image is mechanism only — no catalogue-entry install '
        'layer remains (ADR-0017, issue #910)', () {
      // Every catalogue entry installs through a preset-layer recipe; the
      // base carries the mandatory mechanism and nothing pickable. The
      // markers below are the removed layers' fingerprints — a regression
      // reintroducing one fails here. Comment lines are stripped first:
      // the Dockerfile's own comments name the moved deps to point readers
      // at the recipes, and prose is not an install layer.
      final instructions = OrbEmbedded.files['Dockerfile']!
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('#'))
          .join('\n');
      for (final marker in [
        'packages.sury.org', // the php layer's repository
        'flutter/flutter', // the flutter layer's git clone
        'sh.rustup.rs', // the rust layer's rustup install
        'apt.postgresql.org', // the postgres layer's pgdg repository
        '/usr/src/redis', // the redis layer's source build
        'dl.typesense.org', // the typesense layer's static binary
        'MailHog', // the mailhog layer's release binary
        'libwebkit2gtk', // the Tauri 2 prerequisites layer
        'build-essential', // the toolchain build deps
      ]) {
        expect(
          instructions,
          isNot(contains(marker)),
          reason: 'the base carries mechanism only — no "$marker"',
        );
      }
    });

    test('the entrypoint does the full boot prep and then serves opencode '
        '(issue #94)', () {
      final entrypoint = OrbEmbedded.files['orb-entrypoint.sh'];
      // The installers (spec §6.3).
      expect(entrypoint, contains('npm ci'));
      expect(entrypoint, contains('npm install'));
      expect(entrypoint, contains('composer install'));
      expect(entrypoint, contains('flutter pub get'));
      // The local services (spec §6.4), bound to loopback in-container.
      expect(entrypoint, contains('pg_ctl'));
      expect(
        entrypoint,
        contains('redis-server --daemonize yes --bind 127.0.0.1'),
      );
      expect(entrypoint, contains('typesense-server'));
      expect(entrypoint, contains('mailhog'));
      // mysql (issue #860): the service user, the loopback bind, the gate.
      expect(entrypoint, contains('runuser -u mysql'));
      expect(entrypoint, contains('--bind-address=127.0.0.1'));
      expect(entrypoint, contains('mysqladmin ping'));
      // The health gate (spec §6.5) as a named constant.
      expect(entrypoint, contains('SERVICE_HEALTH_TIMEOUT_SECONDS=30'));
      // The boot stages (spec §9.3/§9.4).
      expect(entrypoint, contains('[orb] stage:'));
      // Serve opencode on the fixed in-container port (spec §2.9).
      expect(entrypoint, contains('exec opencode serve'));
    });
  });
}
