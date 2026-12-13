import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';

/// The fake adapter's contract tests (issue #537): Windows-shaped outcomes —
/// profile paths, the terminate-then-force lifecycle call order, identity
/// classification — asserted on Linux, no Windows machine needed (the spec's
/// "developing on Linux is a first-class constraint").
void main() {
  group('FakeHostPlatformAdapter (issue #537, Windows-shaped on Linux)', () {
    test('reports a Windows-shaped home directory', () {
      final adapter = FakeHostPlatformAdapter(home: r'C:\Users\dev');
      expect(adapter.homeDirectory, r'C:\Users\dev');
    });

    test('scripts the data directory and the architecture (issue #621)', () {
      // The two new facts are scripted like every other one: a scripted
      // data dir wins, the default keeps the XDG fallback shape under the
      // scripted home; the architecture scripts per host shape.
      final scripted = FakeHostPlatformAdapter(
        home: r'C:\Users\dev',
        dataDirectory: r'D:\appdata',
        architecture: HostArchitecture.arm64,
      );
      expect(scripted.dataDirectory, r'D:\appdata');
      expect(scripted.architecture, HostArchitecture.arm64);

      final defaulted = FakeHostPlatformAdapter(home: '/home/dev');
      expect(defaulted.dataDirectory, '/home/dev/.local/share');
      expect(defaulted.architecture, HostArchitecture.amd64);
    });

    test('records the terminate-then-force lifecycle call order', () async {
      final adapter = FakeHostPlatformAdapter();
      adapter.killVerdict = false; // The graceful attempt is ignored.

      final graceful = await adapter.terminatePid(4242);
      final forced = await adapter.forceKillPid(4242);

      expect(graceful, isFalse);
      expect(forced, isFalse);
      expect(adapter.lifecycleCalls, [
        const HostLifecycleCall(4242, LifecycleStep.terminate),
        const HostLifecycleCall(4242, LifecycleStep.force),
      ]);
    });

    test('classifies process identities as scripted', () {
      final adapter = FakeHostPlatformAdapter()
        ..identities[100] = HostProcessIdentity.cloudflared
        ..identities[200] = HostProcessIdentity.opencode;

      expect(
        adapter.processHasIdentity(100, HostProcessIdentity.cloudflared),
        isTrue,
      );
      expect(
        adapter.processHasIdentity(100, HostProcessIdentity.opencode),
        isFalse,
      );
      expect(
        adapter.processHasIdentity(200, HostProcessIdentity.opencode),
        isTrue,
      );
      expect(adapter.isCloudflaredProcess(100), isTrue);
      expect(adapter.isCloudflaredProcess(200), isFalse);
      // An unscripted pid has no identity.
      expect(
        adapter.processHasIdentity(300, HostProcessIdentity.cloudflared),
        isFalse,
      );
    });

    test('resolves port holders and PATH lookups as scripted', () async {
      final adapter = FakeHostPlatformAdapter()
        ..portHolders[20241] = const PortHolder(pid: 999, isCloudflared: true)
        ..pathHits['cloudflared'] = r'C:\tools\cloudflared.exe'
        ..pathHits['missing'] = null;

      final holder = await adapter.resolvePortHolder(20241);
      expect(holder, isNotNull);
      expect(holder!.pid, 999);
      expect(holder.isCloudflared, isTrue);
      expect(await adapter.resolvePortHolder(20242), isNull);

      expect(
        await adapter.findOnPath('cloudflared'),
        r'C:\tools\cloudflared.exe',
      );
      expect(await adapter.findOnPath('missing'), isNull);
      expect(await adapter.findOnPath('unknown'), isNull);
    });

    test('records making-executable, extractions, and browser opens', () async {
      final adapter = FakeHostPlatformAdapter();
      final target = File('/tmp/x');

      await adapter.makeExecutable(r'C:\tools\cloudflared.exe');
      await adapter.extractArchiveMember('a.tar.gz', 'opencode', target);
      await adapter.openBrowser(Uri.parse('https://example.com/login'));

      expect(adapter.madeExecutable, [r'C:\tools\cloudflared.exe']);
      expect(adapter.extractions, [('a.tar.gz', 'opencode', target.path)]);
      expect(adapter.opened, [Uri.parse('https://example.com/login')]);
    });

    test('isPidAlive answers as scripted', () {
      final adapter = FakeHostPlatformAdapter()..alive[7] = true;
      expect(adapter.isPidAlive(7), isTrue);
      expect(adapter.isPidAlive(8), isFalse);
    });
  });
}
