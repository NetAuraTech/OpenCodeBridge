import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_http_service.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service_boot.dart';
import 'package:opencodebridge/bridge/events/opencode_http_event_service.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';

/// The descriptor **read** path (issue #596): the sessions/event clients
/// resolve `service.json` through the host-platform adapter's home — the one
/// home the booter's write path already uses — so writer and reader point at
/// the same file on every host. Cross-platform by construction: the home is
/// injected, no host fact, no skip.
void main() {
  const relative = '.local/state/opencode/service.json';

  group('the adapter-routed descriptor path (issue #596)', () {
    test('a Windows-shaped adapter home resolves service.json under the '
        'profile — the same file the booter writes', () {
      final adapter = FakeHostPlatformAdapter(home: r'C:\Users\dev');

      final read = OpencodeHttpService.defaultStatePath(adapter);
      final eventRead = OpencodeHttpEventService.defaultStatePath(adapter);
      final written = OpencodeServiceBooter.descriptorFile(adapter).path;

      // The reader aims at the profile-shaped path, not the `/`-rooted
      // HOME fallback (no `HOME` exists on a Windows host).
      expect(read, r'C:\Users\dev\.local\state\opencode\service.json');
      // The writer and the reader resolve the one same file.
      expect(read, written);
      expect(eventRead, written);
    });

    test('a Linux-shaped adapter home resolves the historical home path', () {
      final adapter = FakeHostPlatformAdapter(home: '/home/dev');

      expect(
        OpencodeHttpService.defaultStatePath(adapter),
        '/home/dev/$relative',
      );
      expect(
        OpencodeHttpEventService.defaultStatePath(adapter),
        '/home/dev/$relative',
      );
      expect(
        OpencodeServiceBooter.descriptorFile(adapter).path,
        '/home/dev/$relative',
      );
    });

    test('the no-adapter default resolves through the ambient adapter', () {
      // The default the bridge's own defaults use: the running host's
      // adapter (the composition root's seam), not an inline env read. The
      // assertion is host-shaped on purpose — the contract it pins is that
      // reader and writer resolve the one same file, whatever the host.
      final read = OpencodeHttpService.defaultStatePath();
      expect(
        read,
        OpencodeServiceBooter.descriptorFile().path,
        reason: 'the booter and the reader share the ambient resolution',
      );
      expect(
        read,
        OpencodeHttpEventService.defaultStatePath(),
        reason: 'the event client reads the same file',
      );
      final home = hostPlatformAdapter().homeDirectory;
      expect(
        read,
        startsWith(home.replaceAll(RegExp(r'[/\\]$'), '')),
        reason: 'the path hangs off the ambient adapter home',
      );
    });
  });
}
