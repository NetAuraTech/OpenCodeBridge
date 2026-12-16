import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_binary_resolver.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';

import '../../support/posix_skip.dart';

/// The one host-binary PATH resolver's behavior (spec #698 candidate 3,
/// ticket #703): the two-branch rule the four call sites (git, gh, docker,
/// opencode) collapsed onto it — the adapter branch routes through
/// [HostPlatformAdapter.findOnPath] (driven here through the fake adapter,
/// the same seam the domain tests pin), and the test-pinned branch keeps the
/// direct exec-bit scan the Linux-adapter internals pin
/// (`linux_host_platform_adapter_test` precedent).
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ocb-host-binary-test-');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  File fakeBinary(Directory dir, String name) {
    final file = File('${dir.path}/$name')..writeAsStringSync('#!/bin/sh\n');
    Process.runSync('chmod', ['755', file.path]);
    return file;
  }

  group('the adapter branch (issue #537)', () {
    // The resolver names the binary and tries the bare name, then the `.exe`
    // spelling, through the adapter's `findOnPath` — driven through the fake
    // adapter, so the group never skips (the fake IS the seam; no host
    // internals are read).
    test('the bare name resolves through findOnPath', () async {
      final adapter = FakeHostPlatformAdapter();
      adapter.pathHits['gh'] = '/opt/bin/gh';

      expect(await resolveHostBinary('gh', adapter: adapter), '/opt/bin/gh');
    });

    test('the bare name missing falls through to the .exe spelling', () async {
      final adapter = FakeHostPlatformAdapter();
      adapter.pathHits['git.exe'] = r'C:\Program Files\Git\cmd\git.exe';

      expect(
        await resolveHostBinary('git', adapter: adapter),
        r'C:\Program Files\Git\cmd\git.exe',
      );
    });

    test('a binary absent from the PATH resolves null', () async {
      final adapter = FakeHostPlatformAdapter();
      adapter.pathHits['docker'] = null;

      expect(await resolveHostBinary('docker', adapter: adapter), isNull);
    });
  });

  posixSkipGroup('the test-pinned branch (the direct exec-bit scan)', () {
    // The pinned branch is the POSIX exec-bit scan (`:` split, mode & 0x49)
    // over fixtures chmod-755'd `sh` scripts — the Linux-implementation
    // internals (issue #539's skip family), the same shape the four call
    // sites' own tests pin.
    test('finds an executable on the given PATH', () async {
      final bin = Directory('${tmp.path}/bin')..createSync();
      final binary = fakeBinary(bin, 'docker');

      final found = await resolveHostBinary(
        'docker',
        path: '${bin.path}:${tmp.path}/empty',
      );
      expect(found, binary.path);
    });

    test('skips an entry without the exec bit', () async {
      final bin = Directory('${tmp.path}/bin')..createSync();
      File('${bin.path}/docker').writeAsStringSync('#!/bin/sh\n');
      // No chmod: the file is created without the exec bit.

      expect(await resolveHostBinary('docker', path: bin.path), isNull);
    });

    test('skips a directory entry named docker', () async {
      Directory('${tmp.path}/docker').createSync();

      expect(await resolveHostBinary('docker', path: tmp.path), isNull);
    });

    test('returns null when the PATH has no binary', () async {
      expect(
        await resolveHostBinary('docker', path: '${tmp.path}/missing'),
        isNull,
      );
    });

    test('a non-null path never touches the ambient adapter', () async {
      // The pinned branch's contract (why the branch exists): the tests pin
      // the exec-bit internals without an adapter — an injected adapter that
      // would answer a different hit proves the pinned branch wins.
      final bin = Directory('${tmp.path}/bin')..createSync();
      fakeBinary(bin, 'git');
      final adapter = FakeHostPlatformAdapter()
        ..pathHits['git'] = '/nonexistent/ambient-git';

      expect(
        await resolveHostBinary('git', path: bin.path, adapter: adapter),
        '${bin.path}/git',
      );
    });

    test('windows: true scans the .exe spelling without an exec bit', () async {
      // The Windows-shaped pinned branch (issue #542): `;`-separated PATH,
      // `name.exe` candidate, and the file existing IS the hit — Windows
      // executables carry no executable bit. Driven on any host.
      final bin = Directory('${tmp.path}/win-bin')..createSync();
      final exe = File('${bin.path}/opencode.exe')
        ..writeAsStringSync('the windows binary');

      expect(
        await resolveHostBinary('opencode', path: bin.path, windows: true),
        exe.path,
      );
      // The bare name is not scanned on the Windows shape (a fixture dir
      // holding only a bare name resolves null):
      final bareOnly = Directory('${tmp.path}/bare-only')..createSync();
      fakeBinary(bareOnly, 'opencode');
      expect(
        await resolveHostBinary('opencode', path: bareOnly.path, windows: true),
        isNull,
      );
    });
  });
}
