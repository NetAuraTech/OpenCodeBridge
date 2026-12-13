import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_cli.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';
import 'package:opencodebridge/core/host/windows_host_platform_adapter.dart';

/// The Windows adapter's shape tests (issue #537): the contract members
/// exist and the injected profile drives the home — the Windows-shaped
/// outcomes the fake-driven domain tests assert, at the adapter itself. The
/// real Windows behavior (tasklist, `where`, the shell opener) is the
/// `windows-latest` CI job's surface (ticket #539); on Linux the adapter is
/// exercised through [FakeHostPlatformAdapter].
void main() {
  group('WindowsHostPlatformAdapter (issue #537)', () {
    test('implements the contract', () {
      final adapter = WindowsHostPlatformAdapter(profile: r'C:\Users\dev');
      expect(adapter, isA<HostPlatformAdapter>());
    });

    test('the injected profile is the home directory', () {
      final adapter = WindowsHostPlatformAdapter(profile: r'C:\Users\dev');
      expect(adapter.homeDirectory, r'C:\Users\dev');
    });

    group('the environment facts (issue #621)', () {
      // The two new members are pure reads over the injected environment —
      // the LOCALAPPDATA and PROCESSOR_ARCHITECTURE branches the fake-driven
      // tests script — so these run on every host, no skip (the ambient
      // branch is the windows-latest leg's surface, pinned by the default-
      // path resolver tests).

      test('the data directory is the scripted LOCALAPPDATA', () {
        final adapter = WindowsHostPlatformAdapter(
          environment: {'LOCALAPPDATA': r'D:\AppData\Local'},
        );

        expect(adapter.dataDirectory, r'D:\AppData\Local');
      });

      test('the data directory falls back to the profile AppData\\Local', () {
        // The historical fallback: the injected profile's join when
        // LOCALAPPDATA is unset.
        final adapter = WindowsHostPlatformAdapter(
          profile: r'C:\Users\dev',
          environment: const {},
        );

        expect(
          adapter.dataDirectory,
          r'C:\Users\dev\AppData\Local',
          reason: 'the profile join, the home own separator',
        );
      });

      test('the architecture is the scripted PROCESSOR_ARCHITECTURE', () {
        final arm = WindowsHostPlatformAdapter(
          environment: {'PROCESSOR_ARCHITECTURE': 'ARM64'},
        );
        final amd = WindowsHostPlatformAdapter(
          environment: {'PROCESSOR_ARCHITECTURE': 'AMD64'},
        );
        final unknown = WindowsHostPlatformAdapter(
          environment: {'PROCESSOR_ARCHITECTURE': 'LOONGONG64'},
        );

        expect(arm.architecture, HostArchitecture.arm64);
        expect(amd.architecture, HostArchitecture.amd64);
        expect(
          unknown.architecture,
          HostArchitecture.amd64,
          reason: 'anything unknown takes the common default',
        );
      });
    });

    test(
      'making-executable is a no-op (Windows has no executable bit)',
      () async {
        final adapter = WindowsHostPlatformAdapter();
        // No throw, no side effect: the no-op is the Windows mapping of the
        // executable-bit setter (the ticket's "no-op chmod").
        await adapter.makeExecutable(r'C:\tools\cloudflared.exe');
      },
    );

    test('archive extraction is unsupported (the Windows artifacts are plain '
        'executables)', () async {
      final adapter = WindowsHostPlatformAdapter();
      final dir = await Directory.systemTemp.createTemp(
        'opencodebridge-win-adapter',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/opencode');
      await target.writeAsString('x');

      await expectLater(
        () => adapter.extractArchiveMember('a.tar.gz', 'opencode', target),
        throwsUnsupportedError,
      );
    });

    group('the tasklist liveness read (issue #596)', () {
      test('a live spawned process reads alive, a dead one reads dead (the '
          'pid is the row\'s second cell)', () async {
        if (!Platform.isWindows) {
          markTestSkipped(
            'the liveness read drives the real `tasklist` output, which does '
            'not exist on this host OS',
          );
          return;
        }
        final adapter = WindowsHostPlatformAdapter();
        final child = await Process.start('cmd', [
          '/c',
          'ping -n 30 127.0.0.1 >nul',
        ]);
        try {
          // The live read: the pid IS in the tasklist row — the row's pid
          // cell, not its tail (the tail is the memory column, and reading
          // it made every live process read dead).
          expect(adapter.isPidAlive(child.pid), isTrue);
        } finally {
          child.kill();
          await child.exitCode;
        }
        expect(
          adapter.isPidAlive(child.pid),
          isFalse,
          reason: 'the exited pid is gone from tasklist',
        );
        // A pid that never existed.
        expect(adapter.isPidAlive(0x7FFFFFFD), isFalse);
      });
    });

    group('the PATH candidate pick (issue #592)', () {
      test('the npm-shaped PATH — the extension-less shim first — resolves '
          'the spawnable hit', () {
        // The exact `where opencode` order an npm install leaves on the
        // host: the POSIX shim, then npm's .cmd wrapper, then a .exe that
        // an older install left behind.
        const lines = [
          r'C:\Users\dev\AppData\Roaming\npm\opencode',
          r'C:\Users\dev\AppData\Roaming\npm\opencode.cmd',
          r'C:\Users\dev\AppData\Roaming\npm\opencode.exe',
        ];
        expect(
          spawnablePathHit(lines),
          r'C:\Users\dev\AppData\Roaming\npm\opencode.cmd',
          reason:
              'the shim is not spawnable; the first spawnable hit is '
              'the .cmd wrapper — the binary npm actually installed',
        );
      });

      test('a real binary hit keeps where order (git / docker unchanged)', () {
        // The lookups that already resolve a native binary first keep their
        // answer — the pick drops only the unspawnable lines.
        expect(
          spawnablePathHit([r'C:\Program Files\Git\cmd\git.exe']),
          r'C:\Program Files\Git\cmd\git.exe',
        );
        expect(
          spawnablePathHit([
            r'C:\Users\dev\AppData\Local\WinGet\Links\docker.exe',
            r'C:\wsl-bin\docker.bat',
          ]),
          r'C:\Users\dev\AppData\Local\WinGet\Links\docker.exe',
          reason: 'where order is kept: the .exe hit stands',
        );
      });

      test('the bare first line stays the fallback when no line carries an '
          'executable extension', () {
        expect(
          spawnablePathHit([r'\opt\tools\somebinary']),
          r'\opt\tools\somebinary',
        );
        expect(spawnablePathHit(const <String>[]), isNull);
      });

      test('the .ps1 npm shim is not picked (a direct spawn of it fails the '
          'same way)', () {
        expect(
          spawnablePathHit([
            r'C:\Users\dev\AppData\Roaming\npm\opencode.ps1',
            r'C:\Users\dev\AppData\Roaming\npm\opencode.cmd',
          ]),
          r'C:\Users\dev\AppData\Roaming\npm\opencode.cmd',
        );
      });

      test('findOnPath over an npm-shaped fixture PATH resolves the .cmd '
          '(the real where, the injected fixture)', () async {
        if (!Platform.isWindows) {
          markTestSkipped(
            'the fixture drives the Windows adapter\'s real `where` lookup, '
            'which does not exist on this host OS',
          );
          return;
        }
        final bin = await Directory.systemTemp.createTemp('ocb592-path');
        try {
          // The npm shape: the extension-less shim written first, the
          // .cmd wrapper after (the fixture dir replaces the process PATH
          // for the child `where`).
          await File('${bin.path}/opencode')
              .writeAsString('#!/bin/sh\nexit 0\n');
          await File('${bin.path}/opencode.cmd')
              .writeAsString('@echo off\necho fixture cmd\r\nexit /b 0\r\n');
          final adapter = WindowsHostPlatformAdapter(path: bin.path);
          final found = await adapter.findOnPath('opencode');
          // The identity of the hit, not its spelling: `where` prints its own
          // separator and its own casing of the path (the CI runner's temp
          // dir is the 8.3 form, `where` resolves the long form), and the
          // injected PATH holds only this fixture — so the spawnable hit is
          // proven by the file it names.
          expect(found, isNotNull);
          expect(hostPathBasename(found!), 'opencode.cmd');
          expect(File(found).existsSync(), isTrue);
        } finally {
          bin.deleteSync(recursive: true);
        }
      });

      test(
        'findHostOpencode over the adapter resolves the spawnable .cmd '
        'and Process.run runs it (the case-4 spawn, the host proof)',
        () async {
          if (!Platform.isWindows) {
            markTestSkipped(
              'the spawn proof runs where dart:io can run a .cmd '
              '(the windows-latest job)',
            );
            return;
          }
          final bin = await Directory.systemTemp.createTemp('ocb592-spawn');
          try {
            await File('${bin.path}/opencode')
                .writeAsString('#!/bin/sh\nexit 0\n');
            await File('${bin.path}/opencode.cmd').writeAsString(
              '@echo off\necho opencode vfixture\r\nexit /b 0\r\n',
            );
            final resolved = await findHostOpencode(
              adapter: WindowsHostPlatformAdapter(path: bin.path),
            );
            // The identity of the hit, not its spelling (`where` resolves the
            // long form of the fixture dir while the injected PATH/Temp name
            // can carry the 8.3 form — the CI runner): the spawn below is the
            // proof that the resolved candidate is npm's .cmd, not the shim.
            expect(resolved, isNotNull);
            expect(hostPathBasename(resolved!), 'opencode.cmd');
            // The candidate the booter spawns is the one dart:io can run.
            final result = await Process.run(
              resolved,
              const <String>[],
              runInShell: false,
            );
            expect(result.exitCode, 0, reason: result.stderr.toString());
            expect(result.stdout.toString(), contains('opencode vfixture'));
          } finally {
            bin.deleteSync(recursive: true);
          }
        },
      );
    });

    test('the browser opener quotes the URL for cmd (the shell metacharacters '
        'of a legal URL are not handed to the shell)', () {
      // A URL carrying `&` (legal in query strings — Uri does not escape it):
      // unquoted, cmd would treat it as a command separator and break the
      // hand-off; the argv keeps the whole URL inside one quoted token. (`>`
      // is escaped by Uri.parse itself — %3E — a second layer of safety.)
      final argv = browserOpenArgv(
        Uri.parse('https://example.com/login?a=1&b=2'),
      );
      expect(argv, ['/c', 'start', '', '"https://example.com/login?a=1&b=2"']);
      expect(argv.last.startsWith('"'), isTrue);
      expect(argv.last.endsWith('"'), isTrue);
    });
  });
}
