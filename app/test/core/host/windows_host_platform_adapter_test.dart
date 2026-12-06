import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
  });
}
