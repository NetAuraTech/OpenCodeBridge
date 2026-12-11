import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_binary.dart';
import 'package:opencodebridge/bridge/orb/orb_agent_tools.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/sessions/order_store.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_preconditions.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';
import 'package:opencodebridge/notify/model/firebase_service_account.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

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

  group('issue #605: the tunnel paths route through the adapter home', () {
    test('the cloudflared install dir hangs off the Windows profile', () {
      // The Windows data root is the profile's AppData\Local (issue #542):
      // the install dir resolves under the injected adapter's profile, not
      // the `/`-rooted HOME fallback.
      final adapter = FakeHostPlatformAdapter(home: windowsHome);
      final binary = CloudflaredBinary(host: adapter, windows: true);

      expect(
        binary.dir.path,
        r'C:\Users\dev\AppData\Local\opencodebridge\cloudflared',
        reason: 'the install dir hangs off the adapter home',
      );
    });

    test('the cloudflared install dir hangs off the Linux home', () {
      // The POSIX shape is pinned explicitly (`windows: false`): the data
      // root's shape (`.local/share` vs `AppData\Local`) is driven by the
      // flag, which otherwise defaults to the RUNNING OS — on the
      // windows-latest CI leg the default would take the Windows shape
      // regardless of the injected Linux home. The injected adapter wins
      // over the process environment, so this pins the shape per case.
      final adapter = FakeHostPlatformAdapter(home: linuxHome);
      final binary = CloudflaredBinary(host: adapter, windows: false);

      expect(
        norm(binary.dir.path),
        '$linuxHome/.local/share/opencodebridge/cloudflared',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });

    test('the cloudflared config file hangs off the Windows profile', () {
      final adapter = FakeHostPlatformAdapter(home: windowsHome);
      final config = CloudflaredConfigFile(host: adapter);

      expect(
        config.file.path,
        r'C:\Users\dev\.config\opencodebridge\cloudflared.yml',
        reason: 'the config lives under the profile, the home own separator',
      );
    });

    test('the cloudflared config file hangs off the Linux home', () {
      final adapter = FakeHostPlatformAdapter(home: linuxHome);
      final config = CloudflaredConfigFile(host: adapter);

      expect(
        config.file.path,
        '$linuxHome/.config/opencodebridge/cloudflared.yml',
        reason: 'the historical \$HOME shape, now the adapter home',
      );
    });

    test('the preconditions checker probes credentials under the adapter home', () async {
      // The credentials `~`-expansion resolves through the injected
      // adapter's home (issue #545's home, now issue #605's routing): under
      // a Windows-profile-shaped adapter home the `~/.cloudflared/<uuid>.json`
      // the config carries expands to the profile — the file the host writes
      // it at — and the checker finds it (the credentials step is met). The
      // adapter home is a real Linux dir here (the fake drives the shape;
      // the filesystem stays Linux), so the round exercises the resolution.
      final dir = await Directory.systemTemp.createTemp('ocb605-creds');
      addTearDown(() => dir.delete(recursive: true));
      const uuid = '11111111-2222-3333-4444-555555555555';

      final adapter = FakeHostPlatformAdapter(home: dir.path);
      await Directory('${dir.path}/.cloudflared').create();
      await File('${dir.path}/.cloudflared/$uuid.json')
          .writeAsString('{"TunnelID": "$uuid"}');
      final configFile = File('${dir.path}/cloudflared.yml');
      await configFile.writeAsString(
        'tunnel: my-tunnel\n'
        'credentials-file: ~/.cloudflared/$uuid.json\n'
        'ingress:\n'
        '  - hostname: bridge.example.com\n'
        '    service: http://127.0.0.1:48201\n',
      );
      final binaryDir = Directory('${dir.path}/bin');
      await binaryDir.create();
      await File('${binaryDir.path}/cloudflared').writeAsString('b');
      await File('${binaryDir.path}/version')
          .writeAsString(CloudflaredBinary.pinnedVersion);

      final check = await TunnelPreconditionChecker(
        binary: CloudflaredBinary(
          dir: binaryDir,
          resolveArch: () async => 'amd64',
          downloader: (Uri url, File target) async {},
        ),
        configFile: CloudflaredConfigFile(file: configFile),
        bridgePort: 48201,
        host: adapter,
        dnsResolves: (String hostname) async => true,
        accessProbe: (String hostname) async => AccessVerdict.enforcing,
      ).check();

      expect(
        check.missing.map((step) => step.id),
        isNot(contains(TunnelSetupStep.credentials)),
        reason:
            'the ~ credentials-file expanded under the adapter home: '
            '${check.missing.map((step) => step.message).join('; ')}',
      );
    });
  });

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
      // The POSIX shape is pinned explicitly (`windows: false`), the same
      // as the cloudflared case above: the data root's shape follows the
      // flag, not the running OS, so the test holds on the windows-latest
      // leg too.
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

    test('the cloudflared config hangs off the ambient adapter home', () {
      expect(
        CloudflaredConfigFile().file.path,
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });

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

    test('the firebase service account hangs off the ambient adapter home', () {
      expect(
        FirebaseServiceAccount.defaultPath(),
        startsWith(trimmedHome()),
        reason: 'the path hangs off the ambient adapter home',
      );
    });
  });
}
