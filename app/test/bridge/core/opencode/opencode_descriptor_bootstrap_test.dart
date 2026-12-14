import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/host_paths.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_descriptor_bootstrap.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service_boot.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';

/// The descriptor bootstrap (issue #620): the one module that reads the
/// host's `service.json`, parses its `{url, password}` shape, and applies the
/// wildcard→loopback connect rule. These tests replace the old lockstep
/// equivalence test (the two clients' `fromHost` asserting they agree): one
/// implementation, one test — the clients' `fromHost` are one-liners over
/// [readHostOpencodeDescriptor] now, and the adapter-routed state path has
/// the one home in [defaultDescriptorStatePath].
void main() {
  const relative = '.local/state/opencode/service.json';
  const password = 'secret';

  Future<File> writeDescriptor(
    Directory root,
    Object document, {
    String name = 'service.json',
  }) async {
    final file = File('${root.path}/$name');
    await file.writeAsString(
      document is String ? document : jsonEncode(document),
    );
    return file;
  }

  group('readHostOpencodeDescriptor (issue #620)', () {
    test('the descriptor file yields the connectable url + password', () async {
      final dir = await Directory.systemTemp.createTemp('ocb620-read');
      addTearDown(() => dir.delete(recursive: true));
      final file = await writeDescriptor(dir, {
        'url': 'http://127.0.0.1:4096',
        'password': password,
        // Extra keys ride along unread (the CLI's own fields).
        'pid': 4242,
      });

      final credentials = await readHostOpencodeDescriptor(
        statePath: file.path,
      );

      expect(credentials.url, 'http://127.0.0.1:4096');
      expect(credentials.password, password);
    });

    test('the 0.0.0.0 listen url connects as loopback (issue #591)', () async {
      final dir = await Directory.systemTemp.createTemp('ocb620-wildcard');
      addTearDown(() => dir.delete(recursive: true));
      final file = await writeDescriptor(dir, {
        'url': 'http://0.0.0.0:4096',
        'password': password,
      });

      final credentials = await readHostOpencodeDescriptor(
        statePath: file.path,
      );

      expect(credentials.url, 'http://127.0.0.1:4096');
    });

    test(
      'the [::] listen url connects as loopback IPv6 (issue #591)',
      () async {
        final dir = await Directory.systemTemp.createTemp('ocb620-v6');
        addTearDown(() => dir.delete(recursive: true));
        final file = await writeDescriptor(dir, {
          'url': 'http://[::]:4200',
          'password': password,
        });

        final credentials = await readHostOpencodeDescriptor(
          statePath: file.path,
        );

        expect(credentials.url, 'http://[::1]:4200');
      },
    );

    test('a concrete host url is passed through as written', () async {
      final dir = await Directory.systemTemp.createTemp('ocb620-concrete');
      addTearDown(() => dir.delete(recursive: true));
      final file = await writeDescriptor(dir, {
        'url': 'http://opencode.local:4200',
        'password': password,
      });

      final credentials = await readHostOpencodeDescriptor(
        statePath: file.path,
      );

      expect(credentials.url, 'http://opencode.local:4200');
    });

    test(
      'a missing descriptor throws the existing service error (status 0)',
      () async {
        final dir = await Directory.systemTemp.createTemp('ocb620-missing');
        addTearDown(() => dir.delete(recursive: true));

        await expectLater(
          readHostOpencodeDescriptor(statePath: '${dir.path}/service.json'),
          throwsA(
            isA<OpencodeServiceError>().having(
              (e) => e.statusCode,
              'statusCode',
              0,
            ),
          ),
        );
      },
    );

    test('a malformed descriptor throws the existing service error', () async {
      final dir = await Directory.systemTemp.createTemp('ocb620-malformed');
      addTearDown(() => dir.delete(recursive: true));

      // Not JSON at all.
      final notJson = await writeDescriptor(dir, '{not json');
      await expectLater(
        readHostOpencodeDescriptor(statePath: notJson.path),
        throwsA(isA<OpencodeServiceError>()),
      );

      // JSON, but not a descriptor record (no url/password pair).
      final noCredentials = await writeDescriptor(dir, {'pid': 1});
      await expectLater(
        readHostOpencodeDescriptor(statePath: noCredentials.path),
        throwsA(isA<OpencodeServiceError>()),
      );

      // A non-object document.
      final notAnObject = await writeDescriptor(dir, '[1, 2, 3]');
      await expectLater(
        readHostOpencodeDescriptor(statePath: notAnObject.path),
        throwsA(isA<OpencodeServiceError>()),
      );
    });
  });

  group('parseOpencodeDescriptorRecord (issue #620)', () {
    test('a descriptor record parses with the connectable url', () {
      final parsed = parseOpencodeDescriptorRecord({
        'url': 'http://0.0.0.0:4096',
        'password': password,
      });

      expect(parsed, isNotNull);
      expect(parsed!.url, 'http://127.0.0.1:4096');
      expect(parsed.password, password);
    });

    test(
      'a non-record parses as null (the caller decides: absent or error)',
      () {
        expect(parseOpencodeDescriptorRecord(null), isNull);
        expect(parseOpencodeDescriptorRecord('[1]'), isNull);
        expect(parseOpencodeDescriptorRecord({'pid': 1}), isNull);
        expect(
          parseOpencodeDescriptorRecord({'url': '', 'password': 'p'}),
          isNull,
        );
        expect(parseOpencodeDescriptorRecord({'url': 'http://h:1'}), isNull);
        // An empty password is a password (the shape rule is url non-empty).
        expect(
          parseOpencodeDescriptorRecord({'url': 'http://h:1', 'password': ''}),
          isNotNull,
        );
      },
    );
  });

  group('the adapter-routed default state path (issue #596, one home)', () {
    test('a Windows-shaped adapter home resolves service.json under the '
        'profile — the file the booter writes', () {
      final adapter = FakeHostPlatformAdapter(home: r'C:\Users\dev');

      final resolved = defaultDescriptorStatePath(adapter);

      expect(resolved, r'C:\Users\dev\.local\state\opencode\service.json');
      // The booter's write target resolves to the same one file.
      expect(OpencodeServiceBooter.descriptorFile(adapter).path, resolved);
    });

    test('a Linux-shaped adapter home resolves the historical home path', () {
      final adapter = FakeHostPlatformAdapter(home: '/home/dev');

      expect(defaultDescriptorStatePath(adapter), '/home/dev/$relative');
      expect(
        OpencodeServiceBooter.descriptorFile(adapter).path,
        '/home/dev/$relative',
      );
    });

    test('the no-adapter default resolves through the ambient adapter', () {
      // The default the bridge's own defaults use: the running host's
      // adapter (the composition root's seam), not an inline env read. The
      // assertion is host-shaped on purpose — the contract it pins is that
      // the bootstrap's default and the booter's write target resolve the
      // one same file, whatever the host.
      final resolved = defaultDescriptorStatePath();
      expect(
        resolved,
        OpencodeServiceBooter.descriptorFile().path,
        reason: 'the bootstrap and the booter share the ambient resolution',
      );
      final home = hostPlatformAdapter().homeDirectory;
      expect(
        resolved,
        startsWith(home.replaceAll(RegExp(r'[/\\]$'), '')),
        reason: 'the path hangs off the ambient adapter home',
      );
    });

    test('the default is the host_paths descriptor path', () {
      // The bootstrap does not re-resolve: the state path stays the one
      // host_paths helper (issue #596's adapter-routed resolution).
      final adapter = FakeHostPlatformAdapter(home: '/home/dev');
      expect(
        defaultDescriptorStatePath(adapter),
        opencodeDescriptorPath(adapter),
      );
    });
  });

  group('the bootstrap reads what the booter writes (issue #620)', () {
    test('a descriptor at the booter\'s default write path reads back '
        'through the module', () async {
      // The production route (bridge_server.dart's defaults): the clients
      // resolve the descriptor through the injected adapter's home — the one
      // the booter writes it under. Cross-platform by construction: the home
      // is injected, no host fact, no skip.
      final home = await Directory.systemTemp.createTemp('ocb620-home');
      addTearDown(() => home.delete(recursive: true));
      final adapter = FakeHostPlatformAdapter(home: home.path);

      // The descriptor at the booter's write path under the injected home —
      // exactly what the app's own boot writes.
      final descriptor = OpencodeServiceBooter.descriptorFile(adapter);
      await descriptor.parent.create(recursive: true);
      await descriptor.writeAsString(
        jsonEncode({'url': 'http://127.0.0.1:4096', 'password': password}),
      );

      final credentials = await readHostOpencodeDescriptor(host: adapter);
      expect(credentials.url, 'http://127.0.0.1:4096');
      expect(credentials.password, password);
    });
  });

  group('kOpencodeBasicUser (issue #620)', () {
    test('the one Basic-auth username the shared service expects', () {
      // The clients used to carry a duplicated `_user` constant each; the
      // bootstrap owns the one copy.
      expect(kOpencodeBasicUser, 'opencode');
    });
  });
}
