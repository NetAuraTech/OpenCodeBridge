import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/afk_skill.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_binary.dart';
import 'package:opencodebridge/bridge/orb/orb_agent_tools.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';
import 'package:opencodebridge/notify/model/firebase_service_account.dart';

/// The adapter-routed path builders (issue #605, the #596 pattern): every
/// app-owned path resolves through the host-platform adapter's home — the
/// injected adapter when the component takes one, the ambient adapter
/// otherwise — so the Windows writer and the Windows reader point at the
/// same file under the profile, never a `/`-rooted path (no `HOME` exists on
/// a Windows host). Cross-platform by construction: the home is injected, no
/// host fact, no skip.
void main() {
  const windowsHome = r'C:\Users\dev';
  const linuxHome = '/home/dev';

  String norm(String path) => path.replaceAll(r'\', '/');

  group('issue #605: the order store routes through the adapter home', () {
    test('the order file hangs off the Windows profile', () {
      final adapter = FakeHostPlatformAdapter(home: windowsHome);
      final store = SessionOrderStore(host: adapter);

      expect(
        norm(store.file.path),
        r'C:/Users/dev/.config/opencodebridge/session-order.json',
        reason: 'the order file lives under the profile',
      );
    });

    test('the order file hangs off the Linux home', () {
      final adapter = FakeHostPlatformAdapter(home: linuxHome);
      final store = SessionOrderStore(host: adapter);

      expect(
        store.file.path,
        '$linuxHome/.config/opencodebridge/session-order.json',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });
  });

  group(
    'issue #605: the orb build context routes through the adapter home',
    () {
      test('the build-context dir hangs off the Windows profile', () {
        final adapter = FakeHostPlatformAdapter(home: windowsHome);
        final context = OrbBuildContext(host: adapter);

        expect(
          norm(context.dir.path),
          r'C:/Users/dev/.config/opencodebridge/orb',
          reason: 'the build-context dir lives under the profile',
        );
      });

      test('the build-context dir hangs off the Linux home', () {
        final adapter = FakeHostPlatformAdapter(home: linuxHome);
        final context = OrbBuildContext(host: adapter);

        expect(
          context.dir.path,
          '$linuxHome/.config/opencodebridge/orb',
          reason: 'the historical \$HOME shape, now the adapter home',
        );
      });
    },
  );

  group('issue #605: the orb agent tools route through the adapter home', () {
    test('the plugins dir hangs off the Windows profile', () {
      final adapter = FakeHostPlatformAdapter(home: windowsHome);
      final dir = OrbAgentTools.hostDir(adapter);

      expect(
        norm(dir.path),
        r'C:/Users/dev/.config/opencode/plugins',
        reason: 'the plugins dir lives under the profile',
      );
    });

    test('the plugins dir hangs off the Linux home', () {
      final adapter = FakeHostPlatformAdapter(home: linuxHome);
      final dir = OrbAgentTools.hostDir(adapter);

      expect(
        dir.path,
        '$linuxHome/.config/opencode/plugins',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });
  });

  group('issue #889: the afk skill routes through the adapter home', () {
    test('the skills dir hangs off the Windows profile', () {
      final adapter = FakeHostPlatformAdapter(home: windowsHome);
      final dir = AfkSkill.hostDir(adapter);

      expect(
        norm(dir.path),
        r'C:/Users/dev/.config/opencode/skills/afk',
        reason: 'the skill dir lives under the profile',
      );
    });

    test('the skills dir hangs off the Linux home', () {
      final adapter = FakeHostPlatformAdapter(home: linuxHome);
      final dir = AfkSkill.hostDir(adapter);

      expect(
        dir.path,
        '$linuxHome/.config/opencode/skills/afk',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });
  });

  group('issue #605: the opencode binary routes through the adapter home', () {
    test('the Windows install dir hangs off the profile', () {
      final adapter = FakeHostPlatformAdapter(home: windowsHome);
      final binary = OpencodeBinary(host: adapter, windows: true);

      expect(
        binary.dir.path,
        r'C:\Users\dev\AppData\Local\opencodebridge\opencode',
        reason: 'the install dir hangs off the adapter home',
      );
    });

    test('the Linux install dir hangs off the home', () {
      // The POSIX shape is pinned explicitly (`windows: false`): the data
      // root's shape (`.local/share` vs `AppData\Local`) follows the flag,
      // not the running OS, so the test holds on the windows-latest leg
      // too.
      final adapter = FakeHostPlatformAdapter(home: linuxHome);
      final binary = OpencodeBinary(host: adapter, windows: false);

      expect(
        norm(binary.dir.path),
        '$linuxHome/.local/share/opencodebridge/opencode',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });
  });

  group('issue #605: the firebase service account routes through the '
      'adapter home', () {
    test('the default path hangs off the Windows profile', () {
      final adapter = FakeHostPlatformAdapter(home: windowsHome);

      expect(
        norm(FirebaseServiceAccount.defaultPath(adapter)),
        r'C:/Users/dev/.config/opencodebridge/firebase/service-account.json',
        reason: 'the app-owned file lives under the profile',
      );
    });

    test('the default path hangs off the Linux home', () {
      final adapter = FakeHostPlatformAdapter(home: linuxHome);

      expect(
        FirebaseServiceAccount.defaultPath(adapter),
        '$linuxHome/.config/opencodebridge/firebase/service-account.json',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });

    test('resolvePath falls through to the adapter-routed default', () {
      final adapter = FakeHostPlatformAdapter(home: linuxHome);

      expect(
        FirebaseServiceAccount.resolvePath(
          environment: const {},
          host: adapter,
        ),
        '$linuxHome/.config/opencodebridge/firebase/service-account.json',
        reason: 'no explicit path, no env var: the adapter-routed default',
      );
    });
  });

  group('issue #605: the no-adapter default resolves through the ambient '
      'adapter', () {
    // The default the bridge's own defaults use: the running host's adapter
    // (the composition root's seam), not an inline env read. The assertion
    // is host-shaped on purpose — the contract it pins is that the path
    // hangs off the ambient adapter home, whatever the host (#596's shape).
    String trimmedHome() =>
        hostPlatformAdapter().homeDirectory.replaceAll(RegExp(r'[/\\]$'), '');

    test('the order store hangs off the ambient adapter home', () {
      expect(
        SessionOrderStore().file.path,
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });

    test('the orb build context hangs off the ambient adapter home', () {
      expect(
        OrbBuildContext().dir.path,
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });

    test('the orb agent tools hang off the ambient adapter home', () {
      expect(
        OrbAgentTools.hostDir().path,
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });

    test('the afk skill hangs off the ambient adapter home', () {
      expect(
        AfkSkill.hostDir().path,
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });

    test('the firebase service account hangs off the ambient adapter home', () {
      expect(
        FirebaseServiceAccount.defaultPath(),
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });
  });
}
