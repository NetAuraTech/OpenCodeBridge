import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/fs/fs_service.dart';
import 'package:opencodebridge/bridge/fs/linux_fs_service.dart';

import '../../support/posix_skip.dart';

void main() {
  group('LinuxFsService', () {
    late Directory tmp;
    late File mountsFile;
    late LinuxFsService service;

    // The whole file exercises the Linux fs implementation — the
    // permission-denial fixtures are chmod-based POSIX behavior
    // (issue #539's skip family). The root-sandbox self-skips below stay
    // the root family's; this guard is the host-OS family's.
    setUp(() => skipOnNonPosixHost());

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('fs-service');
      mountsFile = File('${tmp.path}/mounts');
      service = LinuxFsService(mountsPath: mountsFile.path);
    });

    tearDown(() async {
      await tmp.delete(recursive: true);
    });

    test(
      'drives keeps the real mounts, drops pseudo fstypes and unmounted',
      () async {
        final a = Directory('${tmp.path}/a')..createSync();
        final b = Directory('${tmp.path}/b')..createSync();
        final gone = Directory('${tmp.path}/gone');
        final mem = Directory('${tmp.path}/mem')..createSync();
        mountsFile.writeAsStringSync(
          [
            '/\t${tmp.path}\text4\trw 0 0',
            '/dev/loop0\t${a.path}\text4\trw,relatime 0 0',
            '/dev/loop1\t${b.path}\txfs\trw 0 0',
            '/dev/loop2\t${gone.path}\text4\trw 0 0',
            'tmpfs\t${mem.path}\ttmpfs\trw,relatime 0 0',
          ].join('\n'),
        );
        expect(await service.drives(), [tmp.path, a.path, b.path]);
      },
    );

    test(
      'drives returns an empty list when the mount table is unreadable',
      () async {
        expect(await service.drives(), isEmpty);
      },
    );

    test('drives skips a mountpoint it cannot stat', () async {
      if (_runningAsRoot()) {
        // markTestSkipped marks the result skipped but does NOT abort the
        // body, so the trailing expect() would still run and fail as root.
        markTestSkipped('permission denial cannot be exercised as root');
        return;
      }
      final locked = Directory('${tmp.path}/locked')..createSync();
      Directory('${locked.path}/inner').createSync();
      Process.runSync('chmod', ['0', locked.path]);
      try {
        mountsFile.writeAsStringSync(
          [
            '/\t${tmp.path}\text4\trw 0 0',
            '/dev/loop3\t${locked.path}/inner\text4\trw 0 0',
          ].join('\n'),
        );
        expect(await service.drives(), [tmp.path]);
      } finally {
        // Restored so tearDown can delete the tree.
        Process.runSync('chmod', ['755', locked.path]);
      }
    });

    test('createDirectory creates the empty directory', () async {
      await service.createDirectory('${tmp.path}/new');
      final created = Directory('${tmp.path}/new');
      expect(created.existsSync(), isTrue);
      expect(created.listSync(), isEmpty);
    });

    test('createDirectory rejects a non-absolute path with badPath', () async {
      final error = await capture(() => service.createDirectory('rel/new'));
      expect(error, isA<FsError>());
      expect(error!.kind, FsErrorKind.badPath);
    });

    test('createDirectory maps a missing parent to notFound', () async {
      final error = await capture(
        () => service.createDirectory('${tmp.path}/nope/new'),
      );
      expect(error, isA<FsError>());
      expect(error!.kind, FsErrorKind.notFound);
      expect(error.path, '${tmp.path}/nope');
    });

    test('createDirectory maps an existing entry to alreadyExists', () async {
      Directory('${tmp.path}/existing').createSync();
      final error = await capture(
        () => service.createDirectory('${tmp.path}/existing'),
      );
      expect(error, isA<FsError>());
      expect(error!.kind, FsErrorKind.alreadyExists);
    });

    test(
      'createDirectory maps a permission denial to permissionDenied',
      () async {
        if (_runningAsRoot()) {
          // markTestSkipped marks the result skipped but does NOT abort the
          // body, so the trailing expect() would still run and fail as root.
          markTestSkipped('permission denial cannot be exercised as root');
          return;
        }
        final locked = Directory('${tmp.path}/locked')..createSync();
        Process.runSync('chmod', ['0', locked.path]);
        try {
          final error = await capture(
            () => service.createDirectory('${locked.path}/new'),
          );
          expect(error, isA<FsError>());
          expect(error!.kind, FsErrorKind.permissionDenied);
        } finally {
          // Restored so tearDown can delete the tree.
          Process.runSync('chmod', ['755', locked.path]);
        }
      },
    );

    test(
      'subdirectories lists subdirectories only, full paths, sorted',
      () async {
        Directory('${tmp.path}/b').createSync();
        Directory('${tmp.path}/a').createSync();
        File('${tmp.path}/note.txt').createSync();
        Directory('${tmp.path}/B').createSync();
        expect(await service.subdirectories(tmp.path), [
          '${tmp.path}/B',
          '${tmp.path}/a',
          '${tmp.path}/b',
        ]);
      },
    );

    test('subdirectories rejects a non-absolute path with badPath', () async {
      final error = await capture(() => service.subdirectories('relative/dir'));
      expect(error, isA<FsError>());
      expect(error!.kind, FsErrorKind.badPath);
    });

    test('subdirectories maps a missing directory to notFound', () async {
      final error = await capture(
        () => service.subdirectories('${tmp.path}/nope'),
      );
      expect(error, isA<FsError>());
      expect(error!.kind, FsErrorKind.notFound);
    });

    test('subdirectories maps a path that is a file to notFound', () async {
      final file = File('${tmp.path}/note.txt')..createSync();
      final error = await capture(() => service.subdirectories(file.path));
      expect(error, isA<FsError>());
      expect(error!.kind, FsErrorKind.notFound);
    });

    test(
      'subdirectories maps a permission denial to permissionDenied',
      () async {
        if (_runningAsRoot()) {
          // markTestSkipped marks the result skipped but does NOT abort the
          // body, so the trailing expect() would still run and fail as root.
          markTestSkipped('permission denial cannot be exercised as root');
          return;
        }
        final locked = Directory('${tmp.path}/locked')..createSync();
        Process.runSync('chmod', ['0', locked.path]);
        try {
          final error = await capture(
            () => service.subdirectories(locked.path),
          );
          expect(error, isA<FsError>());
          expect(error!.kind, FsErrorKind.permissionDenied);
        } finally {
          // Restored so tearDown can delete the tree.
          Process.runSync('chmod', ['755', locked.path]);
        }
      },
    );
  });
}

Future<FsError?> capture(Future<void> Function() call) async {
  try {
    await call();
    return null;
  } on FsError catch (e) {
    return e;
  }
}

/// Whether the test runs as root, under which a mode-000 directory is still
/// listable and the permission denial cannot be exercised.
bool _runningAsRoot() {
  try {
    final out = Process.runSync('id', ['-u'], runInShell: true);
    return out.exitCode == 0 && out.stdout.toString().trim() == '0';
  } on Object {
    return false;
  }
}
