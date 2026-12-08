import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_cli.dart';

import '../../../support/posix_skip.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ocb-opencode-cli-test-');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  File fakeOpencode(Directory dir, {String? content}) {
    final file = File('${dir.path}/opencode')
      ..writeAsStringSync(
        content ??
            '#!/bin/sh\n'
                r'echo "argv: $*"'
                '\n'
                r'echo "PASSWORD: ${OPENCODE_PASSWORD:-<unset>}"'
                '\n',
      );
    Process.runSync('chmod', ['+x', file.path]);
    return file;
  }

  group('findHostOpencode', () {
    // The PATH scan is the POSIX exec-bit scan (`:` split, mode & 0x49)
    // and the fixtures are `sh` scripts made executable with chmod — the
    // Linux-implementation internals (issue #539's skip family).
    setUp(() => skipOnNonPosixHost());

    test('finds an executable on the given PATH', () async {
      final bin = Directory('${tmp.path}/bin')..createSync();
      fakeOpencode(bin);
      final found = await findHostOpencode(
        path: '${bin.path}:${tmp.path}/empty',
      );
      expect(found, equals('${bin.path}/opencode'));
    });

    test('skips an entry without the exec bit', () async {
      final bin = Directory('${tmp.path}/bin')..createSync();
      File('${bin.path}/opencode').writeAsStringSync('#!/bin/sh\n');
      // No chmod: the file is created without the exec bit.
      final found = await findHostOpencode(path: bin.path);
      expect(found, isNull);
    });

    test('skips a directory entry named opencode', () async {
      final dir = Directory('${tmp.path}/opencode')..createSync();
      final found = await findHostOpencode(path: dir.parent.path);
      expect(found, isNull);
    });

    test('returns null when the PATH has no opencode', () async {
      final found = await findHostOpencode(path: '${tmp.path}/missing');
      expect(found, isNull);
    });
  });

  group('hostOpencodeRunner', () {
    // The runner executes the `sh` script fixture directly — a POSIX
    // fixture, not the contract (issue #539's skip family).
    setUp(() => skipOnNonPosixHost());

    test('runs the CLI and reports exit code, stdout, stderr', () async {
      final bin = Directory('${tmp.path}/bin')..createSync();
      final file = File('${bin.path}/opencode')
        ..writeAsStringSync(
          '#!/bin/sh\necho out-line\necho err-line >&2\nexit 3\n',
        );
      Process.runSync('chmod', ['+x', file.path]);
      final runner = hostOpencodeRunner(file.path);
      final result = await runner(['session', 'export', 'abc123']);
      expect(result.exitCode, 3);
      expect(result.stdout, 'out-line\n');
      expect(result.stderr, 'err-line\n');
    });

    test(
      'overlays env on the parent environment (not a replacement)',
      () async {
        // The parent environment must survive the overlay: HOME is the
        // bridge's own (this test process') environment, plus the overlay key.
        final bin = Directory('${tmp.path}/bin')..createSync();
        final file = File('${bin.path}/opencode')
          ..writeAsStringSync(
            '#!/bin/sh\n'
            r'echo "PASSWORD: ${OPENCODE_PASSWORD:-<unset>}"'
            '\n'
            r'echo "HOME: ${HOME:-<unset>}"'
            '\n',
          );
        Process.runSync('chmod', ['+x', file.path]);
        final runner = hostOpencodeRunner(file.path);
        final result = await runner(
          ['session', 'export', 'abc123'],
          env: {'OPENCODE_PASSWORD': 's3cret'},
        );
        expect(result.stdout, contains('PASSWORD: s3cret'));
        expect(
          result.stdout,
          contains('HOME: ${Platform.environment['HOME']}'),
        );
      },
    );

    test(
      'inherits the parent environment untouched when env is null',
      () async {
        final bin = Directory('${tmp.path}/bin')..createSync();
        final file = File('${bin.path}/opencode')
          ..writeAsStringSync(
            '#!/bin/sh\n'
            r'echo "HOME: ${HOME:-<unset>}"'
            '\n',
          );
        Process.runSync('chmod', ['+x', file.path]);
        final runner = hostOpencodeRunner(file.path);
        final result = await runner(['session', 'import', 'x.json']);
        expect(
          result.stdout,
          contains('HOME: ${Platform.environment['HOME']}'),
        );
      },
    );
  });
}
