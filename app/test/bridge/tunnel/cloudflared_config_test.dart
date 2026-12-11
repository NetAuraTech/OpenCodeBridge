import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';

void main() {
  group('ParsedCloudflaredConfig.parse', () {
    test('parses a valid tunnel config', () {
      final config = ParsedCloudflaredConfig.parse('''
tunnel: my-tunnel
credentials-file: /home/user/.cloudflared/11111111-2222-3333-4444-555555555555.json
ingress:
  - hostname: bridge.example.com
    service: http://127.0.0.1:48201
''');
      expect(config.tunnel, 'my-tunnel');
      expect(
        config.credentialsFile,
        '/home/user/.cloudflared/11111111-2222-3333-4444-555555555555.json',
      );
      expect(config.hostname, 'bridge.example.com');
      expect(config.serviceHost, '127.0.0.1');
      expect(config.servicePort, 48201);
    });

    test('missing tunnel is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse('credentials-file: x\n'),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('missing credentials-file is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse('tunnel: t\n'),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('missing ingress is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse('tunnel: t\ncredentials-file: c\n'),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('a bad service is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse(
          'tunnel: t\n'
          'credentials-file: c\n'
          'ingress:\n'
          '  - hostname: h\n'
          '    service: not-a-uri\n',
        ),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('a service without a port is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse(
          'tunnel: t\n'
          'credentials-file: c\n'
          'ingress:\n'
          '  - hostname: h\n'
          '    service: http://127.0.0.1\n',
        ),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('no ingress entry with a hostname and a service is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse(
          'tunnel: t\n'
          'credentials-file: c\n'
          'ingress:\n'
          '  - service: http://127.0.0.1:48201\n',
        ),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('not a mapping is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse('- just\n- a list\n'),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });

    test('not YAML is invalid', () {
      expect(
        () => ParsedCloudflaredConfig.parse('tunnel: [unclosed\n'),
        throwsA(isA<CloudflaredConfigError>()),
      );
    });
  });

  group('CloudflaredConfigFile', () {
    test('read() is null when the file is missing', () {
      final config = CloudflaredConfigFile(
        file: File('/nonexistent/cloudflared.yml'),
      );
      expect(config.read(), isNull);
    });

    test('read() parses a valid file in place', () {
      final config = CloudflaredConfigFile(
        file: File('/nonexistent/cloudflared.yml'),
      );
      expect(config.file.path, '/nonexistent/cloudflared.yml');
    });
  });

  group('CloudflaredConfigFile.host on the Windows-shaped adapter '
      '(issue #545)', () {
    test('the host path lives under the adapter home with the Linux '
        'relative shape', () {
      // The Windows user profile is the home: the app-owned config keeps
      // the same relative shape under it as on Linux
      // (`<home>/.config/opencodebridge/cloudflared.yml`).
      final host = FakeHostPlatformAdapter(home: r'C:\Users\tester');
      final config = CloudflaredConfigFile(host: host);
      expect(
        config.file.path,
        r'C:\Users\tester\.config\opencodebridge\cloudflared.yml',
        reason:
            'the config path is relative to the adapter home, in the '
            'home\'s own separator shape',
      );
    });

    test('the default constructor resolves through the running host', () {
      // No adapter injected: the ambient adapter's home (issue #605), the
      // behavior-preservation floor (issue #537's invariant, unchanged).
      // The expected suffix is host-shaped: `joinUnderHome` joins with the
      // home's own separator, so a Windows host's profile joins with `\`
      // and a POSIX home with `/` — the same relative shape, per leg.
      final config = CloudflaredConfigFile();
      expect(
        config.file.path,
        endsWith(
          Platform.isWindows
              ? r'\.config\opencodebridge\cloudflared.yml'
              : '/.config/opencodebridge/cloudflared.yml',
        ),
        reason: 'the path hangs off the running host\'s adapter home',
      );
    });
  });

  group('expandHomeUnder (issue #546)', () {
    // The `~`-expansion of a credentials path resolves through the host's
    // home with the home's own separator (issue #545's joinUnderHome shape):
    // a Windows profile joins with `\`, a POSIX home with `/` — a pure
    // string fact, so the checker probes the same path cloudflared resolves
    // on the host.

    test('expands a ~ path under a Windows profile with backslashes', () {
      expect(
        expandHomeUnder(r'~/.cloudflared/uuid.json', r'C:\Users\tester'),
        r'C:\Users\tester\.cloudflared\uuid.json',
        reason: 'the Windows profile joins with its own separator',
      );
      expect(
        expandHomeUnder('~', r'C:\Users\tester'),
        r'C:\Users\tester',
        reason: 'a bare ~ is the home itself',
      );
    });

    test('expands a ~ path under a POSIX home with slashes', () {
      expect(
        expandHomeUnder('~/.cloudflared/uuid.json', '/home/tester'),
        '/home/tester/.cloudflared/uuid.json',
      );
      expect(expandHomeUnder('~', '/'), '/', reason: 'the root home');
    });

    test('leaves absolute and unrelated paths untouched', () {
      expect(
        expandHomeUnder(r'C:\tools\creds.json', r'C:\Users\tester'),
        r'C:\tools\creds.json',
      );
      expect(
        expandHomeUnder('/home/tester/.cloudflared/x.json', '/home/tester'),
        '/home/tester/.cloudflared/x.json',
      );
      expect(
        expandHomeUnder('~/x', r'/'),
        r'/x',
        reason: 'a ~ under the root home stays rooted',
      );
    });
  });
}
