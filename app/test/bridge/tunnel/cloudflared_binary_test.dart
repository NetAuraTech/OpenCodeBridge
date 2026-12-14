import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('opencodebridge-cloudflared');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<CloudflaredBinary> binaryWith({
    List<Uri>? downloads,
    bool failDownload = false,
    List<String>? chmods,
    bool windows = false,
  }) async {
    final downloadLog = downloads ?? <Uri>[];
    final chmodLog = chmods ?? <String>[];
    return CloudflaredBinary(
      dir: dir,
      windows: windows,
      resolveArch: () async => 'amd64',
      downloader: (Uri url, File target) async {
        downloadLog.add(url);
        if (failDownload) throw const SocketException('no network');
        await target.writeAsString('the cloudflared binary');
      },
      makeExecutable: (String path) async => chmodLog.add(path),
    );
  }

  group('CloudflaredBinary.ensure', () {
    test('returns the pinned binary without downloading', () async {
      final binary = File(joinUnderHome(dir.path, 'cloudflared'));
      await File(joinUnderHome(dir.path, 'version'))
          .writeAsString(CloudflaredBinary.pinnedVersion);
      await binary.writeAsString('pinned');

      final ensured = await (await binaryWith()).ensure();

      expect(ensured.path, binary.path);
      expect(await binary.readAsString(), 'pinned');
    });

    test('downloads the pinned asset when the binary is missing', () async {
      final downloads = <Uri>[];
      final chmods = <String>[];
      final ensured = await (await binaryWith(
        downloads: downloads,
        chmods: chmods,
      )).ensure();

      // The real GitHub release URL: cloudflared tags carry no `v` prefix.
      expect(downloads, [
        Uri.parse(
          'https://github.com/cloudflare/cloudflared/releases/download/'
          '${CloudflaredBinary.pinnedVersion}/cloudflared-linux-amd64',
        ),
      ]);
      expect(chmods, [joinUnderHome(dir.path, 'cloudflared.download')]);
      expect(await ensured.readAsString(), 'the cloudflared binary');
      expect(
        await File(joinUnderHome(dir.path, 'version')).readAsString(),
        CloudflaredBinary.pinnedVersion,
      );
    });

    test('re-downloads an outdated binary', () async {
      await File(joinUnderHome(dir.path, 'cloudflared')).writeAsString('old');
      await File(joinUnderHome(dir.path, 'version')).writeAsString('2020.1.1');
      final downloads = <Uri>[];

      final ensured = await (await binaryWith(downloads: downloads)).ensure();

      expect(downloads.length, 1);
      expect(await ensured.readAsString(), 'the cloudflared binary');
    });

    test('a failed download leaves no binary behind', () async {
      final binary = await binaryWith(failDownload: true);

      await expectLater(
        binary.ensure(),
        throwsA(isA<CloudflaredBinaryError>()),
      );
      expect(
        File(joinUnderHome(dir.path, 'cloudflared')).existsSync(),
        isFalse,
      );
      expect(
        File(joinUnderHome(dir.path, 'cloudflared.download')).existsSync(),
        isFalse,
      );
    });
  });

  group('CloudflaredBinary.ensure on Windows (issue #542)', () {
    test(
      'downloads the pinned Windows asset into the app data directory',
      () async {
        final downloads = <Uri>[];
        final chmods = <String>[];
        final ensured = await (await binaryWith(
          downloads: downloads,
          chmods: chmods,
          windows: true,
        )).ensure();

        // The real GitHub release URL: cloudflared tags carry no `v` prefix,
        // and the Windows asset is the raw `cloudflared-windows-<arch>.exe`
        // (no archive, no extractor — issue #542).
        expect(downloads, [
          Uri.parse(
            'https://github.com/cloudflare/cloudflared/releases/download/'
            '${CloudflaredBinary.pinnedVersion}/cloudflared-windows-amd64.exe',
          ),
        ]);
        // Making-executable is the adapter's no-op on Windows — but the seam
        // still records the call (the staged file passes through it).
        expect(chmods, [joinUnderHome(dir.path, 'cloudflared.exe.download')]);
        expect(ensured.path, joinUnderHome(dir.path, 'cloudflared.exe'));
        expect(await ensured.readAsString(), 'the cloudflared binary');
        expect(
          await File(joinUnderHome(dir.path, 'version')).readAsString(),
          CloudflaredBinary.pinnedVersion,
        );
      },
    );

    test('the Windows app data directory is under the profile', () {
      final host = FakeHostPlatformAdapter(home: r'C:\Users\tester');

      final binary = CloudflaredBinary(host: host, windows: true);

      expect(
        binary.dir.path,
        r'C:\Users\tester\AppData\Local\opencodebridge\cloudflared',
      );
    });

    group('the adapter-routed host facts (issue #621)', () {
      // The data dir and the arch resolve through the adapter's members —
      // the raw XDG/LOCALAPPDATA and PROCESSOR_ARCHITECTURE reads moved
      // into the per-OS adapters. The Windows shape is testable on a Linux
      // host with no ambient environment: the scripted fact, not the
      // process environment, is what the resolver reads.

      test('the data dir resolves under the scripted LOCALAPPDATA shape', () {
        final host = FakeHostPlatformAdapter(
          home: r'C:\Users\tester',
          dataDirectory: r'D:\appdata\Local',
        );

        final binary = CloudflaredBinary(host: host, windows: true);

        expect(
          binary.dir.path,
          r'D:\appdata\Local\opencodebridge\cloudflared',
          reason: 'the app suffix hangs off the adapter data dir',
        );
      });

      test('the Linux data dir resolves under the scripted XDG shape', () {
        final host = FakeHostPlatformAdapter(
          home: '/home/tester',
          dataDirectory: '/srv/xdg-data',
        );

        final binary = CloudflaredBinary(host: host, windows: false);

        expect(
          binary.dir.path,
          '/srv/xdg-data/opencodebridge/cloudflared',
          reason: 'the app suffix hangs off the adapter data dir',
        );
      });

      test(
        'the arch maps the host fact to the cloudflared asset vocabulary',
        () {
          // The x86_64 spelling differs per release asset: cloudflared's is
          // `amd64` (opencode's is `x64`) — the mapping lives with the
          // resolver, the fact lives in the adapter. cloudflared does ship an
          // armhf asset, so that fact maps through.
          expect(CloudflaredBinary.assetArch(HostArchitecture.amd64), 'amd64');
          expect(CloudflaredBinary.assetArch(HostArchitecture.arm64), 'arm64');
          expect(CloudflaredBinary.assetArch(HostArchitecture.armhf), 'armhf');
        },
      );
    });

    test('a failed download leaves no binary behind (Windows)', () async {
      final binary = await binaryWith(failDownload: true, windows: true);

      await expectLater(
        binary.ensure(),
        throwsA(isA<CloudflaredBinaryError>()),
      );
      expect(
        File(joinUnderHome(dir.path, 'cloudflared.exe')).existsSync(),
        isFalse,
      );
      expect(
        File(joinUnderHome(dir.path, 'cloudflared.exe.download')).existsSync(),
        isFalse,
      );
    });
  });

  group('CloudflaredBinary.pinnedVersion', () {
    test('is pinned in the source', () {
      expect(CloudflaredBinary.pinnedVersion, '2026.10.7');
    });
  });
}
