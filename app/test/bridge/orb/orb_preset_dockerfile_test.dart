import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_catalogue.dart';
import 'package:opencodebridge/bridge/orb/orb_catalogue_recipes.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_dockerfile.dart';
import 'package:opencodebridge/bridge/orb/orb_preset_store.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

import '../../support/orb_dockerfile_harness.dart';
import '../../support/posix_skip.dart';

/// The generated preset Dockerfile (spec #846, issue #851): generation is
/// a pure function of the descriptor + the Catalogue recipe, tested at the
/// builder/build-context seam (the spec's testing decision), prior art:
/// `orb_image_builder_test.dart` and `orb_build_context_test.dart`. The
/// three acceptance criteria: the Dockerfile is `FROM orb:base-<hash>` +
/// the node layer + the pin ARG; the build-time pin enforcement fails the
/// build on version drift; the generation is deterministic (the output
/// verifiable without a build). Issue #907, narrowed by #910 / ADR-0017:
/// the base image carries mechanism only, so a pick resolves through the
/// install recipe alone — a pick whose entry carries no recipe yet is the
/// named refusal, under the real oracle.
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
      // The pin is the Catalogue's current pin (the entry's Dart constant —
      // the single source, ADR-0017 / issue #910): the generated ARG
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
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);

        // The produced versions match the pins: the enforcement passes.
        expect(
          await runInstructionUnderSh(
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
          await runInstructionUnderSh(
            script: enforcement.single,
            env: args,
            nodeVersion: '99.0.0',
            npmVersion: args['NPM_VERSION']!,
          ),
          isNot(0),
        );
        // An npm drift: the same verdict.
        expect(
          await runInstructionUnderSh(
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

    test('every catalogue entry carries an install recipe — the '
        'data-driven refusal set is empty (issue #914)', () {
      // ADR-0017's lot after flutter: php, rust, postgres, redis,
      // typesense and mailhog landed with #914 — every catalogue entry the
      // app ships installs through a recipe, so isSatisfiable answers true
      // for all of them (data-driven through recipeFor — no other lib
      // change) and the refusal set the generation loop covers is empty.
      for (final entry in OrbCatalogue.entries) {
        expect(
          OrbCatalogueRecipes.recipeFor(entry.name),
          isNotNull,
          reason: entry.name,
        );
        expect(
          OrbCatalogue.isSatisfiable(entry.name),
          isTrue,
          reason: entry.name,
        );
      }
    });

    test('a pick the oracle says is unsatisfiable is a named refusal — the '
        'seam routes it (issue #907, narrowed by #910 / ADR-0017)', () {
      // The base image carries mechanism only — the recipe is the whole
      // rule: a pick whose entry carries no recipe is refused at generation
      // with the pick named, never a silently dropped pick, and the same
      // reason the store's create/bind validation refuses. Every entry
      // carries a recipe now (#914), so the data-driven refusal loop covers
      // nothing real: the tests route the refusal through the generator's
      // [satisfiable] seam — the tightening seam (a permissive seam can
      // never bypass the recipe backstop).
      expect(
        () => OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: nodeDescriptor,
          satisfiable: (pick) => false,
        ),
        throwsA(
          isA<OrbPresetRecipeMissingError>()
              .having((e) => e.pick, 'pick', 'node')
              .having(
                (e) => e.message,
                'message',
                allOf(contains('node'), contains('recipe')),
              ),
        ),
      );
      // The service field refuses the same way — the descriptor's pick
      // field per kind (the wire's plural form, services), not the
      // catalogue row's kind word.
      expect(
        () => OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: {
            'name': 'app-mysql',
            'services': ['mysql'],
          },
          satisfiable: (pick) => pick != 'mysql',
        ),
        throwsA(
          isA<OrbPresetRecipeMissingError>()
              .having((e) => e.pick, 'pick', 'mysql')
              .having(
                (e) => e.message,
                'message',
                allOf(contains('mysql'), contains('recipe')),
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

  group('the apt layer (issue #891)', () {
    // The descriptor carrying free apt additions on top of a node pick —
    // the apt layer's subject in full: sources + packages + a catalogue
    // layer to order them after.
    const aptDescriptor = <String, Object?>{
      'name': 'apt-dev',
      'toolchains': ['node'],
      'services': <String>[],
      'packages': ['curl', 'jq'],
      'sources': ['deb https://packages.sury.org/php/ noble main'],
    };

    test('the descriptor\'s packages and sources ride the generated '
        'Dockerfile — the apt layer installs them after the catalogue '
        'layers', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: aptDescriptor,
      );

      // Criteria 1/4: the sources register first (the strict https deb
      // line into the preset's sources list — the shipped image's
      // sources.list.d idiom), then the packages install on top (the base
      // image's apt idiom: update, install --no-install-recommends, clean
      // the lists).
      expect(
        dockerfile,
        contains(
          'echo "deb https://packages.sury.org/php/ noble main" '
          '> /etc/apt/sources.list.d/orb-preset.list',
        ),
      );
      expect(dockerfile, contains('apt-get update'));
      expect(
        dockerfile,
        contains('apt-get install -y --no-install-recommends curl jq'),
      );
      expect(dockerfile, contains('rm -rf /var/lib/apt/lists/*'));
      // The apt layer is a proper RUN instruction — the continuations join
      // (the harness's parse), the shell docker runs per instruction.
      expect(
        dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('apt-get install')),
        hasLength(1),
      );
      // Criterion 1: the catalogue recipe layers come first, then the apt
      // additions — the node layer precedes the apt layer.
      expect(
        dockerfile.indexOf(r'node-v${NODE_VERSION}-linux-x64.tar.xz'),
        lessThan(dockerfile.indexOf('apt-get install')),
      );
    });

    test('the apt layer rides after the pin enforcement — the catalogue\'s '
        'story closes before the additions', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: aptDescriptor,
      );
      expect(
        dockerfile.indexOf('grep -q'),
        lessThan(dockerfile.indexOf('apt-get install')),
      );
    });

    test('packages alone install — no sources list, no echo', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: {
          'name': 'pkg-only',
          'packages': ['jq'],
        },
      );

      expect(
        dockerfile,
        contains('apt-get install -y --no-install-recommends jq'),
      );
      expect(dockerfile, isNot(contains('sources.list.d')));
      // No catalogue picks: no pin ARGs, no recipe layer, no enforcement —
      // the apt layer rides the base alone (the additions are enough
      // content for a layer of their own).
      expect(dockerfile, isNot(contains('ARG ')));
      expect(dockerfile, isNot(contains('grep -q')));
    });

    test('sources alone register the list — no install, no update', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: {
          'name': 'src-only',
          'sources': ['deb-src https://deb.debian.org/debian noble main'],
        },
      );

      expect(
        dockerfile,
        contains(
          'echo "deb-src https://deb.debian.org/debian noble main" '
          '> /etc/apt/sources.list.d/orb-preset.list',
        ),
      );
      expect(dockerfile, isNot(contains('apt-get install')));
      // Sources alone register the list without an update: the base
      // carries no apt lists (every layer cleans them), and the runtime's
      // apt reads the registration when it installs (spec §5.1).
      expect(dockerfile, isNot(contains('apt-get update')));
    });

    test('multiple sources append to one list — the first creates it', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: {
          'name': 'multi-src',
          'packages': ['php8.5-cli'],
          'sources': [
            'deb https://packages.sury.org/php/ noble main',
            'deb https://deb.debian.org/debian noble main',
          ],
        },
      );

      expect(
        dockerfile,
        contains(
          'echo "deb https://packages.sury.org/php/ noble main" '
          '> /etc/apt/sources.list.d/orb-preset.list',
        ),
      );
      expect(
        dockerfile,
        contains(
          'echo "deb https://deb.debian.org/debian noble main" '
          '>> /etc/apt/sources.list.d/orb-preset.list',
        ),
      );
    });

    test('the apt layer keeps the pure-function property — the same '
        'descriptor generates the same bytes', () {
      // Criterion 2 (§5.2): the apt additions are part of the descriptor,
      // so the same descriptor generates the same bytes — the output stays
      // verifiable without a build.
      final first = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: aptDescriptor,
      );
      final second = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: aptDescriptor,
      );
      expect(first, second);
    });

    test('a package outside the bare Debian token rule is a named refusal', () {
      // The content rules ride with the build that consumes them (the
      // store's #850 contract): a pin, an option or a metacharacter is
      // refused at generation — never a token riding into the RUN's shell
      // nor a silently dropped package.
      for (final token in [
        'curl=8.5.0',
        '--no-install-recommends',
        'curl; rm -rf /',
        'CURL',
      ]) {
        expect(
          () => OrbPresetDockerfile.generate(
            baseTag: 'orb:base-abc123def456',
            descriptor: {
              'name': 'bad-pkg',
              'packages': [token],
            },
          ),
          throwsA(
            isA<OrbPresetInvalidError>().having(
              (e) => e.message,
              'message',
              contains('bare Debian'),
            ),
          ),
          reason: 'the token "$token"',
        );
      }
    });

    test('a source outside the strict https deb/deb-src shape is a named '
        'refusal', () {
      for (final line in [
        'http://packages.sury.org/php/ noble main', // not https
        'deb [signed-by=/usr/share/keyrings/x.gpg] https://x/ noble main',
        'git https://x/ noble main', // not deb/deb-src
        'garbage', // not a deb line
        'deb https://x/\$(reboot) noble main', // a shell metacharacter
      ]) {
        expect(
          () => OrbPresetDockerfile.generate(
            baseTag: 'orb:base-abc123def456',
            descriptor: {
              'name': 'bad-src',
              'sources': [line],
            },
          ),
          throwsA(
            isA<OrbPresetInvalidError>().having(
              (e) => e.message,
              'message',
              contains('strict https'),
            ),
          ),
          reason: 'the line "$line"',
        );
      }
    });

    test('a malformed packages field is an invalid preset', () {
      // The descriptor's free-addition field is not a list: the descriptor
      // is invalid (the store's family, #850), never a silently empty
      // composition.
      expect(
        () => OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: {'name': 'dev', 'packages': 'curl'},
        ),
        throwsA(isA<OrbPresetInvalidError>()),
      );
    });
  });

  group('the mysql recipe (issue #859)', () {
    // The mysql pick: a service pick, nothing else — the recipe's layer in
    // isolation.
    const mysqlDescriptor = <String, Object?>{
      'name': 'mysql-app',
      'toolchains': <String>[],
      'services': ['mysql'],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the mysql pick generates the 8.4 LTS minimal tarball layer — the '
        'server and the clients', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: mysqlDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG
      // carries exactly the version the Catalogue resolves for the entry.
      final mysql = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'mysql',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG MYSQL_VERSION=${mysql['version']}'));
      // The 8.4 LTS **minimal** generic tarball — the footprint choice
      // (~80 MB vs ~834 MB full): the minimal variant excludes the debug
      // binaries and strips the debug symbols, at the exact pin in the
      // URL (no rolling latest, spec §5.1).
      expect(
        dockerfile,
        contains(
          r'mysql-${MYSQL_VERSION}-linux-glibc2.28-x86_64-minimal.tar.xz',
        ),
      );
      // The server and the clients: the tarball's bin tree (mysqld + the
      // client programs) rides into /usr/local/bin, and both the server
      // and the client binaries are exercised at build time.
      expect(dockerfile, contains('/usr/local/mysql/bin'));
      expect(dockerfile, contains('mysqld --version'));
      expect(dockerfile, contains('mysql --version'));
    });

    test(
      'the mysql pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the node recipe's idiom (spec §5.1): the
        // produced version is grepped against the pin ARG — a drift makes
        // the grep miss and the RUN (set -e) fail the build. Verified
        // without a build: the enforcement runs under /bin/sh against fake
        // mysqld/mysql answering the versions the real 8.4 LTS binaries
        // answer — the versions matching the pin pass, a drift fails.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: mysqlDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['MYSQL_VERSION']!;

        // The produced versions match the pin: the enforcement passes. The
        // fakes answer what every real 8.4 LTS binary answers — "Ver <the
        // three-component version> for Linux on x86_64 (…)": the tarball's
        // revision component never appears in a version output (verified
        // against both 8.4 LTS tarballs).
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {
              'mysqld':
                  'mysqld  Ver $pin for Linux on x86_64 '
                  '(MySQL Community Server - GPL)',
              'mysql':
                  'mysql  Ver $pin for Linux on x86_64 '
                  '(MySQL Community Server - GPL)',
            },
          ),
          0,
        );
        // A mysqld drift: the produced version differs from the pin — the
        // build fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {
              'mysqld':
                  'mysqld  Ver 99.0.0 for Linux on x86_64 '
                  '(MySQL Community Server - GPL)',
              'mysql':
                  'mysql  Ver $pin for Linux on x86_64 '
                  '(MySQL Community Server - GPL)',
            },
          ),
          isNot(0),
        );
        // A mysql drift: the same verdict.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {
              'mysqld':
                  'mysqld  Ver $pin for Linux on x86_64 '
                  '(MySQL Community Server - GPL)',
              'mysql':
                  'mysql  Ver 99.0.0 for Linux on x86_64 '
                  '(MySQL Community Server - GPL)',
            },
          ),
          isNot(0),
        );
      },
    );
  });

  group('the python recipe (issue #857)', () {
    // The python pick: a toolchain pick, nothing else — the recipe's layer
    // in isolation.
    const pythonDescriptor = <String, Object?>{
      'name': 'python-app',
      'toolchains': ['python'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the python pick generates the python-build-standalone install_only '
        'layer — the immutable tarball at the full pin', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: pythonDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — the
      // full version + build date (the immutable release's identity,
      // spec §5.1).
      final python = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'python',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG PYTHON_VERSION=${python['version']}'));
      // The python-build-standalone install_only tarball: the release tag
      // segment is the pin's build-date half (${PYTHON_VERSION#*+} strips
      // the version up to the `+`), the asset name the full pin — no
      // rolling latest, the immutable release is the pin.
      expect(
        dockerfile,
        contains(
          r'releases/download/${PYTHON_VERSION#*+}/cpython-${PYTHON_VERSION}'
          r'-x86_64-unknown-linux-gnu-install_only.tar.gz',
        ),
      );
      // The install: the tarball's python/ tree lands under /usr/local
      // stripped (the node idiom — bin/python3 on PATH, the stdlib beside
      // it), and the interpreter is exercised at build time.
      expect(
        dockerfile,
        contains(
          'tar -xzf /tmp/python.tar.gz -C /usr/local '
          '--strip-components=1',
        ),
      );
      expect(dockerfile, contains('python3 --version'));
    });

    test(
      'the python pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the mysql recipe's idiom (spec §5.1): the
        // produced version is grepped against the pin — a drift makes the
        // grep miss and the RUN (set -e) fail the build. The grep strips
        // the pin's build date (${PYTHON_VERSION%+*}): the binary answers
        // the version only — the build date is the tarball's identity and
        // never appears in `python3 --version` (verified against the
        // pinned tarball: its python3 answers "Python 3.13.18").
        // Verified without a build: the enforcement runs under /bin/sh
        // against a fake python3 answering what the real binary answers —
        // the versions matching the pin pass, a drift fails.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: pythonDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['PYTHON_VERSION']!;
        // The version half of the pin — what the real binary answers.
        final version = pin.split('+').first;

        // The produced version matches the pin: the enforcement passes.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'python3': 'Python $version'},
          ),
          0,
        );
        // A drift: the produced version differs from the pin — the build
        // fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'python3': 'Python 99.0.0'},
          ),
          isNot(0),
        );
      },
    );
  });

  group('the go recipe (issue #858)', () {
    // The go pick: a toolchain pick, nothing else — the recipe's layer in
    // isolation.
    const goDescriptor = <String, Object?>{
      'name': 'go-app',
      'toolchains': ['go'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the go pick generates the official tarball layer at the pinned '
        'version, sha256-verified before install', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: goDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARGs carry
      // exactly the pin and the published sha256 the Catalogue resolves
      // for the entry, never frozen copies beside them.
      final go = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'go',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG GO_VERSION=${go['version']}'));
      expect(dockerfile, contains('ARG GO_SHA256='));
      // The official dl.google.com/go tarball at the exact pin — the file
      // name carries the bare version, no `v` prefix (unlike node's
      // v-prefixed dist path and gh's v-prefixed tag), no rolling latest
      // (spec §5.1).
      expect(
        dockerfile,
        contains(
          r'https://dl.google.com/go/go${GO_VERSION}.linux-amd64.tar.gz',
        ),
      );
      // The published sha256 verified with `sha256sum -c` BEFORE install:
      // the checksum line reads the pinned ARG, and the verification runs
      // ahead of the tar extraction — a mismatch fails the build before a
      // byte of the tree lands.
      expect(
        dockerfile,
        contains(r'echo "${GO_SHA256}  /tmp/go.tar.gz" | sha256sum -c'),
      );
      expect(
        dockerfile.indexOf('sha256sum -c'),
        lessThan(dockerfile.indexOf('tar -C /usr/local')),
      );
      // The install: the tarball's go/ tree lands under /usr/local (the
      // go.dev procedure — never into an existing /usr/local/go), the bin
      // tree symlinks into /usr/local/bin (the catalogue recipes' install
      // idiom — go on PATH), and the toolchain is exercised at build time.
      expect(dockerfile, contains('tar -C /usr/local -xzf /tmp/go.tar.gz'));
      expect(dockerfile, contains('ln -s /usr/local/go/bin/* /usr/local/bin/'));
      expect(dockerfile, contains('go version'));
    });

    test(
      'the pinned sha256 verification fails the build on a mismatch',
      () async {
        // The verification the generated Dockerfile runs before install —
        // `echo "<pinned sha256>  <tarball>" | sha256sum -c` — carries the
        // build's verdict as its exit code (the harness's contract): the pin
        // matching the download passes, a mismatch fails the build (the
        // typesense pinned-checksum idiom, spec §5.1). Verified under /bin/sh
        // against a fixture file — the match case's checksum is an independent
        // literal (computed once against the fixture's content, never
        // recomputed by the test).
        if (skipOnNonPosixHost()) return;
        const fixture = 'go-catalogue-recipe-fixture';
        const publishedSha =
            'b6b32d44a509e81f8291b660b6c38e36ca62be095ed2e38248c44791a1552a2d';
        final root = await Directory.systemTemp.createTemp('oc-orb-go-sha-');
        try {
          final tarball = File('${root.path}/go.tar.gz')
            ..writeAsStringSync(fixture);
          // The pin matches the download: the verification passes.
          expect(
            await runInstructionUnderShWithFakes(
              script: 'echo "$publishedSha  ${tarball.path}" | sha256sum -c',
              env: {},
              fakes: {},
            ),
            0,
          );
          // A mismatch — the pinned checksum differs from the download: the
          // verification fails, and under `set -e` the build fails with it.
          expect(
            await runInstructionUnderShWithFakes(
              script:
                  'echo "0000000000000000000000000000000000000000000000000000000000000000'
                  '  ${tarball.path}" | sha256sum -c',
              env: {},
              fakes: {},
            ),
            isNot(0),
          );
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test('the go pin enforcement fails the build on version drift', () async {
      // The enforcement mirrors the mysql/python recipes' idiom (spec
      // §5.1): `go version` is grepped against the pin — a drift makes the
      // grep miss and the RUN (set -e) fail the build. The real binary
      // answers "go version go1.27.5 linux/amd64" (verified against the
      // pinned tarball — the bare version, no `v` prefix). Verified without
      // a build: under /bin/sh against a fake go answering what the real
      // binary answers.
      if (skipOnNonPosixHost()) return;
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: goDescriptor,
      );
      // The enforcement RUN: the generated RUN carrying the pin-check
      // idiom (the grep against the pin ARG) — exactly one.
      final enforcement = dockerfileRunInstructions(dockerfile)
          .where((run) => run.contains('grep -q'))
          .toList();
      expect(enforcement, hasLength(1));
      // The ARG defaults the Dockerfile pins — the environment docker
      // expands into the build (what the RUN sees).
      final args = dockerfileArgDefaults(dockerfile);
      final pin = args['GO_VERSION']!;

      // The produced version matches the pin: the enforcement passes.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {'go': 'go version go$pin linux/amd64'},
        ),
        0,
      );
      // A drift: the produced version differs from the pin — the build
      // fails.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {'go': 'go version go99.0.0 linux/amd64'},
        ),
        isNot(0),
      );
    });
  });

  group('the flutter recipe (issue #912)', () {
    // The flutter pick: a toolchain pick, nothing else — the recipe's layer
    // in isolation.
    const flutterDescriptor = <String, Object?>{
      'name': 'flutter-app',
      'toolchains': ['flutter'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the flutter pick generates the SDK clone layer — the tag clone '
        'under /opt/flutter, the symlinks onto PATH', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: flutterDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — the git
      // tag the clone answers, no rolling latest (spec §5.1).
      final flutter = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'flutter',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG FLUTTER_VERSION=${flutter['version']}'));
      // The base's pre-slimming flutter layer, ported: the shallow clone
      // at the pinned tag under /opt/flutter.
      expect(dockerfile, contains(r'--branch "${FLUTTER_VERSION}"'));
      expect(
        dockerfile,
        contains('https://github.com/flutter/flutter /opt/flutter'),
      );
      // The repo's install idiom — no ENV: the SDK's own scripts resolve
      // their location through the symlinks (verified against the pinned
      // tag), so bin/flutter + bin/dart ride into /usr/local/bin (the
      // other recipes' bin trees the same way), and both tools are
      // exercised at build time.
      expect(
        dockerfile,
        contains('ln -s /opt/flutter/bin/flutter /usr/local/bin/flutter'),
      );
      expect(
        dockerfile,
        contains('ln -s /opt/flutter/bin/dart /usr/local/bin/dart'),
      );
      expect(dockerfile, contains('flutter --version'));
      expect(dockerfile, contains('dart --version'));
      // No custom ENV rides — the catalogue recipes' idiom: the SDK's
      // scripts resolve their own location, the symlinks carry it on PATH.
      expect(dockerfile, isNot(contains('ENV ')));
    });

    test(
      'the flutter pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the other recipes' idiom (spec §5.1):
        // `flutter --version` is grepped against the pin — a drift makes
        // the grep miss and the RUN (set -e) fail the build. The real tool
        // answers "Flutter <the version> • channel …" (verified against
        // the pinned tag — the version on the first line, exactly what the
        // base's layer's check met). Verified without a build: under
        // /bin/sh against a fake flutter answering what the real tool
        // answers.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: flutterDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['FLUTTER_VERSION']!;

        // The produced version matches the pin: the enforcement passes.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'flutter': 'Flutter $pin • channel stable'},
          ),
          0,
        );
        // A drift: the produced version differs from the pin — the build
        // fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'flutter': 'Flutter 99.0.0 • channel stable'},
          ),
          isNot(0),
        );
      },
    );
  });

  group('the php recipe (issue #914)', () {
    // The php pick: a toolchain pick, nothing else — the recipe's layer in
    // isolation.
    const phpDescriptor = <String, Object?>{
      'name': 'php-app',
      'toolchains': ['php'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the php pick generates the sury.org archive layer — keyring + '
        'sources.list + the four php packages at the pin', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: phpDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — 8.5 is
      // not in noble's archive (its repos stop at 8.3), so the pin rides
      // the sury.org archive, no rolling latest (spec §5.1).
      final php = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'php',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG PHP_VERSION=${php['version']}'));
      // The base's pre-slimming php layer, ported verbatim: the signed-by
      // keyring + the sources.list entry, then the four packages at the
      // pin (cli, common, mbstring, xml), the lists cleaned (the base
      // image's apt idiom).
      expect(dockerfile, contains('https://packages.sury.org/php/apt.gpg'));
      expect(
        dockerfile,
        contains('deb [signed-by=/usr/share/keyrings/sury-php.gpg]'),
      );
      expect(dockerfile, contains('https://packages.sury.org/php/ noble main'));
      expect(dockerfile, contains(r'php${PHP_VERSION}-cli'));
      expect(dockerfile, contains(r'php${PHP_VERSION}-common'));
      expect(dockerfile, contains(r'php${PHP_VERSION}-mbstring'));
      expect(dockerfile, contains(r'php${PHP_VERSION}-xml'));
      expect(dockerfile, contains('rm -rf /var/lib/apt/lists/*'));
    });

    test('the php pin enforcement fails the build on version drift', () async {
      // The enforcement mirrors the other recipes' idiom (spec §5.1):
      // `php --version` is grepped against the pin — a drift makes the grep
      // miss and the RUN (set -e) fail the build. The real binary answers
      // "PHP <the version> (cli) …" — the grep anchors the pin at the
      // line's head. Verified without a build: under /bin/sh against a
      // fake php answering what the real binary answers.
      if (skipOnNonPosixHost()) return;
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: phpDescriptor,
      );
      // The enforcement RUN: the generated RUN carrying the pin-check
      // idiom (the grep against the pin ARG) — exactly one.
      final enforcement = dockerfileRunInstructions(dockerfile)
          .where((run) => run.contains('grep -q'))
          .toList();
      expect(enforcement, hasLength(1));
      // The ARG defaults the Dockerfile pins — the environment docker
      // expands into the build (what the RUN sees).
      final args = dockerfileArgDefaults(dockerfile);
      final pin = args['PHP_VERSION']!;

      // The produced version matches the pin: the enforcement passes.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {'php': 'PHP $pin.2 (cli)'},
        ),
        0,
      );
      // A drift: the produced version differs from the pin — the build
      // fails.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {'php': 'PHP 99.0.0 (cli)'},
        ),
        isNot(0),
      );
    });
  });

  group('the rust recipe (issue #914)', () {
    // The rust pick: a toolchain pick, nothing else — the recipe's layer in
    // isolation.
    const rustDescriptor = <String, Object?>{
      'name': 'rust-app',
      'toolchains': ['rust'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the rust pick generates the rustup layer — the pinned toolchain '
        'under CARGO_HOME/RUSTUP_HOME, the Tauri 2 prerequisites and the C '
        'build deps re-installed in the recipe\'s own RUN', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: rustDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — the
      // default toolchain rustup installs, no rolling stable (spec §5.1).
      final rust = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'rust',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG RUST_VERSION=${rust['version']}'));
      // The Tauri 2 Linux prerequisites + the C build deps the base's
      // system layer carried for the Rust crates — re-installed inside the
      // recipe's own RUN (the mysql recipe's apt idiom; the base stays
      // mechanism-only, nothing rides back into it).
      expect(
        dockerfile,
        contains('apt-get install -y --no-install-recommends'),
      );
      for (final pkg in [
        'libwebkit2gtk-4.1-dev',
        'libxdo-dev',
        'libayatana-appindicator3-dev',
        'librsvg2-dev',
        'pkg-config',
        'libssl-dev',
        'libudev-dev',
      ]) {
        expect(dockerfile, contains(pkg), reason: pkg);
      }
      expect(dockerfile, contains('rm -rf /var/lib/apt/lists/*'));
      // The rustup install at the pinned toolchain (minimal profile), the
      // env sourced, the tools exercised at build time (the base's layer).
      expect(
        dockerfile,
        contains(r'--default-toolchain "${RUST_VERSION}" --profile minimal'),
      );
      expect(dockerfile, contains(r'. "$HOME/.cargo/env"'));
      expect(dockerfile, contains('rustc --version'));
      expect(dockerfile, contains('cargo --version'));
      // The catalogue recipes' install idiom — no custom ENV: the toolchain
      // lives under the installer's defaults (CARGO_HOME/RUSTUP_HOME) and
      // the bin tree symlinks into /usr/local/bin (cargo/rustc/rustup on
      // PATH for every shell, the shims resolving their location through
      // the symlink target — the flutter recipe's shape).
      expect(dockerfile, contains('ln -s /root/.cargo/bin/* /usr/local/bin/'));
      expect(dockerfile, isNot(contains('ENV ')));
    });

    test('the rust pin enforcement fails the build on version drift', () async {
      // The enforcement mirrors the other recipes' idiom (spec §5.1):
      // `rustc --version` and `cargo --version` are grepped against the
      // pin — a drift makes a grep miss and the RUN (set -e) fail the
      // build. The real binaries answer "rustc/cargo <the version> …" —
      // the same pinned toolchain answers both. Verified without a build:
      // under /bin/sh against fake rustc/cargo answering what the real
      // binaries answer.
      if (skipOnNonPosixHost()) return;
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: rustDescriptor,
      );
      // The enforcement RUN: the generated RUN carrying the pin-check
      // idiom (the grep against the pin ARG) — exactly one.
      final enforcement = dockerfileRunInstructions(dockerfile)
          .where((run) => run.contains('grep -q'))
          .toList();
      expect(enforcement, hasLength(1));
      // The ARG defaults the Dockerfile pins — the environment docker
      // expands into the build (what the RUN sees).
      final args = dockerfileArgDefaults(dockerfile);
      final pin = args['RUST_VERSION']!;

      // The produced versions match the pin: the enforcement passes.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {
            'rustc': 'rustc $pin (abc1234 2026-01-01)',
            'cargo': 'cargo $pin (abc1234 2026-01-01)',
          },
        ),
        0,
      );
      // A rustc drift: the produced version differs from the pin — the
      // build fails.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {
            'rustc': 'rustc 99.0.0 (abc1234 2026-01-01)',
            'cargo': 'cargo $pin (abc1234 2026-01-01)',
          },
        ),
        isNot(0),
      );
      // A cargo drift: the same verdict.
      expect(
        await runInstructionUnderShWithFakes(
          script: enforcement.single,
          env: args,
          fakes: {
            'rustc': 'rustc $pin (abc1234 2026-01-01)',
            'cargo': 'cargo 99.0.0 (abc1234 2026-01-01)',
          },
        ),
        isNot(0),
      );
    });
  });

  group('the postgres recipe (issue #914)', () {
    // The postgres pick: a service pick, nothing else — the recipe's layer
    // in isolation.
    const postgresDescriptor = <String, Object?>{
      'name': 'postgres-app',
      'toolchains': <String>[],
      'services': ['postgres'],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the postgres pick generates the pgdg repo layer — the keyring + '
        'sources.list at the pinned major', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: postgresDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — the
      // pinned major, no rolling latest (spec §5.1).
      final postgres = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'postgres',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(
        dockerfile,
        contains('ARG POSTGRES_VERSION=${postgres['version']}'),
      );
      // The base's pre-slimming postgres layer, ported verbatim: the
      // official pgdg repo at the pinned major — the keyring + the
      // sources.list entry (the signed-by idiom), then postgresql-<major>
      // (the server, the clients and the postgres service user the
      // entrypoint probes — #862 unchanged), the lists cleaned.
      expect(
        dockerfile,
        contains('https://www.postgresql.org/media/keys/ACCC4CF8.asc'),
      );
      expect(
        dockerfile,
        contains(
          'deb [signed-by=/usr/share/postgresql-common/pgdg/'
          'apt.postgresql.org.asc]',
        ),
      );
      expect(
        dockerfile,
        contains('http://apt.postgresql.org/pub/repos/apt noble-pgdg main'),
      );
      expect(dockerfile, contains(r'"postgresql-${POSTGRES_VERSION}"'));
      expect(dockerfile, contains('rm -rf /var/lib/apt/lists/*'));
    });

    test(
      'the postgres pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the other recipes' idiom (spec §5.1):
        // `pg_config --version` is grepped against the pin — a drift makes
        // the grep miss and the RUN (set -e) fail the build. The real
        // binary answers "PostgreSQL <the major>.<minor>" — the grep
        // carries the major (the catalogue's pin). Verified without a
        // build: under /bin/sh against a fake pg_config answering what the
        // real binary answers.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: postgresDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['POSTGRES_VERSION']!;

        // The produced version matches the pin: the enforcement passes —
        // the minor rolls within the pinned major, the fake answers a
        // minor beside the pin (the enforcement's form).
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'pg_config': 'PostgreSQL $pin.11'},
          ),
          0,
        );
        // A drift: the produced version differs from the pin — the build
        // fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'pg_config': 'PostgreSQL 99.0'},
          ),
          isNot(0),
        );
      },
    );
  });

  group('the redis recipe (issue #914)', () {
    // The redis pick: a service pick, nothing else — the recipe's layer in
    // isolation.
    const redisDescriptor = <String, Object?>{
      'name': 'redis-app',
      'toolchains': <String>[],
      'services': ['redis'],
      'packages': <String>[],
      'sources': <String>[],
    };

    test(
      'the redis pick generates the source-build layer — the tag clone + '
      'make install, the build deps re-installed in the recipe\'s own RUN',
      () {
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: redisDescriptor,
        );

        // The catalogue's resolved pin (the entry's Dart constant — the
        // single source, ADR-0017 / issue #910): the generated ARG carries
        // exactly the version the Catalogue resolves for the entry — the
        // git tag the clone answers, no rolling latest (spec §5.1).
        final redis = OrbCatalogue.resolved().firstWhere(
          (row) => row['name'] == 'redis',
        );
        expect(dockerfile, contains('FROM orb:base-abc123def456'));
        expect(dockerfile, contains('ARG REDIS_VERSION=${redis['version']}'));
        // The build deps the slimming moved out of the base (they back the
        // source build) — re-installed inside the recipe's own RUN (the
        // mysql recipe's apt idiom; the base stays mechanism-only, nothing
        // rides back into it).
        expect(
          dockerfile,
          contains(
            'apt-get install -y --no-install-recommends build-essential make '
            'libc6-dev',
          ),
        );
        expect(dockerfile, contains('rm -rf /var/lib/apt/lists/*'));
        // The base's pre-slimming redis layer, ported verbatim: the tag
        // clone + make + make install (the server, the clients and the
        // sentinel land in /usr/local/bin — the binaries the entrypoint
        // probes, #862 unchanged), the source tree cleaned, the server
        // exercised at build time.
        expect(dockerfile, contains(r'--branch "${REDIS_VERSION}"'));
        expect(
          dockerfile,
          contains('https://github.com/redis/redis /usr/src/redis'),
        );
        expect(dockerfile, contains('make -C /usr/src/redis'));
        expect(dockerfile, contains('make -C /usr/src/redis install'));
        expect(dockerfile, contains('rm -rf /usr/src/redis'));
        expect(dockerfile, contains('redis-server --version'));
      },
    );

    test(
      'the redis pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the other recipes' idiom (spec §5.1):
        // `redis-server --version` is grepped against the pin — a drift
        // makes the grep miss and the RUN (set -e) fail the build. The
        // real binary answers "Redis server v=<the version> …" — the grep
        // carries the `v=`. Verified without a build: under /bin/sh
        // against a fake redis-server answering what the real binary
        // answers.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: redisDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['REDIS_VERSION']!;

        // The produced version matches the pin: the enforcement passes.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {
              'redis-server':
                  'Redis server v=$pin sha=0 malloc=jemalloc bits=64 '
                  'build=abc123',
            },
          ),
          0,
        );
        // A drift: the produced version differs from the pin — the build
        // fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {
              'redis-server':
                  'Redis server v=99.0.0 sha=0 malloc=jemalloc bits=64 '
                  'build=abc123',
            },
          ),
          isNot(0),
        );
      },
    );
  });

  group('the typesense recipe (issue #914)', () {
    // The typesense pick: a service pick, nothing else — the recipe's
    // layer in isolation.
    const typesenseDescriptor = <String, Object?>{
      'name': 'typesense-app',
      'toolchains': <String>[],
      'services': ['typesense'],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the typesense pick generates the static-binary layer — the pinned '
        'md5 verified before install', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: typesenseDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — no
      // rolling latest (spec §5.1).
      final typesense = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'typesense',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(
        dockerfile,
        contains('ARG TYPESENSE_VERSION=${typesense['version']}'),
      );
      // The official release tarball on dl.typesense.org at the exact pin.
      expect(
        dockerfile,
        contains(
          r'https://dl.typesense.org/releases/${TYPESENSE_VERSION}/'
          r'typesense-server-${TYPESENSE_VERSION}-linux-amd64.tar.gz',
        ),
      );
      // The pinned md5 verified BEFORE install: the tarball carries the
      // binary + its md5 sidecar, the comparison fails the build on a
      // mismatch (a tampered or wrong-version binary never lands) — and
      // the verification runs ahead of the install.
      expect(dockerfile, contains('typesense-server typesense-server.md5.txt'));
      expect(dockerfile, contains('md5sum /tmp/typesense-server'));
      expect(
        dockerfile.indexOf('md5sum'),
        lessThan(dockerfile.indexOf('install /tmp/typesense-server')),
      );
      // The server binary installs into /usr/local/bin (the binary the
      // entrypoint probes, #862 unchanged), the temp tree cleaned.
      expect(
        dockerfile,
        contains(
          'install /tmp/typesense-server /usr/local/bin/typesense-server',
        ),
      );
      expect(
        dockerfile,
        contains(
          'rm -rf /tmp/typesense.tar.gz /tmp/typesense-server '
          '/tmp/typesense-server.md5.txt',
        ),
      );
    });

    test(
      'the typesense pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the other recipes' idiom (spec §5.1):
        // the server's version output is grepped against the pin — a drift
        // makes the grep miss and the RUN (set -e) fail the build. The
        // real binary answers its version on stdout/stderr ("Typesense
        // <the version> …" — the base's own check merged both streams).
        // Verified without a build: under /bin/sh against a fake
        // typesense-server answering what the real binary answers.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: typesenseDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['TYPESENSE_VERSION']!;

        // The produced version matches the pin: the enforcement passes.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'typesense-server': 'Typesense $pin'},
          ),
          0,
        );
        // A drift: the produced version differs from the pin — the build
        // fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'typesense-server': 'Typesense 99.0'},
          ),
          isNot(0),
        );
      },
    );
  });

  group('the mailhog recipe (issue #914)', () {
    // The mailhog pick: a service pick, nothing else — the recipe's layer
    // in isolation.
    const mailhogDescriptor = <String, Object?>{
      'name': 'mailhog-app',
      'toolchains': <String>[],
      'services': ['mailhog'],
      'packages': <String>[],
      'sources': <String>[],
    };

    test('the mailhog pick generates the release-binary layer — the official '
        'binary at the pinned version', () {
      final dockerfile = OrbPresetDockerfile.generate(
        baseTag: 'orb:base-abc123def456',
        descriptor: mailhogDescriptor,
      );

      // The catalogue's resolved pin (the entry's Dart constant — the
      // single source, ADR-0017 / issue #910): the generated ARG carries
      // exactly the version the Catalogue resolves for the entry — no
      // rolling latest (spec §5.1).
      final mailhog = OrbCatalogue.resolved().firstWhere(
        (row) => row['name'] == 'mailhog',
      );
      expect(dockerfile, contains('FROM orb:base-abc123def456'));
      expect(dockerfile, contains('ARG MAILHOG_VERSION=${mailhog['version']}'));
      // The base's pre-slimming mailhog layer, ported verbatim: the
      // official release binary at the exact version, straight into
      // /usr/local/bin (the binary the entrypoint probes, #862
      // unchanged), made executable, exercised at build time.
      expect(
        dockerfile,
        contains(
          r'https://github.com/mailhog/MailHog/releases/download/'
          r'v${MAILHOG_VERSION}/MailHog_linux_amd64',
        ),
      );
      expect(dockerfile, contains('chmod +x /usr/local/bin/mailhog'));
      expect(dockerfile, contains('mailhog -version'));
    });

    test(
      'the mailhog pin enforcement fails the build on version drift',
      () async {
        // The enforcement mirrors the other recipes' idiom (spec §5.1):
        // `mailhog -version` is grepped against the pin — a drift makes the
        // grep miss and the RUN (set -e) fail the build. The grep is
        // case-insensitive (the base's own idiom). Verified without a
        // build: under /bin/sh against a fake mailhog answering what the
        // real binary answers.
        if (skipOnNonPosixHost()) return;
        final dockerfile = OrbPresetDockerfile.generate(
          baseTag: 'orb:base-abc123def456',
          descriptor: mailhogDescriptor,
        );
        // The enforcement RUN: the generated RUN carrying the pin-check
        // idiom (the grep against the pin ARG) — exactly one.
        final enforcement = dockerfileRunInstructions(dockerfile)
            .where((run) => run.contains('grep -q'))
            .toList();
        expect(enforcement, hasLength(1));
        // The ARG defaults the Dockerfile pins — the environment docker
        // expands into the build (what the RUN sees).
        final args = dockerfileArgDefaults(dockerfile);
        final pin = args['MAILHOG_VERSION']!;

        // The produced version matches the pin: the enforcement passes.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'mailhog': 'MailHog $pin'},
          ),
          0,
        );
        // A drift: the produced version differs from the pin — the build
        // fails.
        expect(
          await runInstructionUnderShWithFakes(
            script: enforcement.single,
            env: args,
            fakes: {'mailhog': 'MailHog 99.0.0'},
          ),
          isNot(0),
        );
      },
    );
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
