import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_binary.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';

/// The app-managed opencode binary's Windows artifact tests (issue #542,
/// spec #536): the pinned Windows release asset, the app data directory, the
/// no-op making-executable — Windows-shaped assertions through the injected
/// download/extract/setter fakes and the fake host-platform adapter, on Linux,
/// no Windows machine needed.
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('opencodebridge-opencode');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<OpencodeBinary> binaryWith({
    List<Uri>? downloads,
    List<(String archive, File target)>? extractions,
    List<String>? madeExecutable,
    bool failDownload = false,
  }) async {
    return OpencodeBinary(
      dir: dir,
      windows: true,
      resolveArch: () async => 'x64',
      downloader: (Uri url, File target) async {
        downloads?.add(url);
        if (failDownload) throw const SocketException('no network');
        await target.writeAsString('the zip archive');
      },
      extractor: (String archive, File target) async {
        extractions?.add((archive, target));
        await target.writeAsString('the opencode binary');
      },
      makeExecutable: (String path) async => madeExecutable?.add(path),
    );
  }

  group('OpencodeBinary.ensure on Windows (issue #542)', () {
    test('downloads the pinned Windows asset into the app data directory', () async {
      final downloads = <Uri>[];
      final extractions = <(String archive, File target)>[];
      final madeExecutable = <String>[];
      final ensured = await (await binaryWith(
        downloads: downloads,
        extractions: extractions,
        madeExecutable: madeExecutable,
      )).ensure();

      // The real GitHub release URL: the Windows asset is a zip (the tag
      // carries the `v` prefix, like the Linux tarball).
      expect(downloads, [
        Uri.parse(
          'https://github.com/anomalyco/opencode/releases/download/'
          'v${OpencodeBinary.pinnedVersion}/opencode-windows-x64.zip',
        ),
      ]);
      // The archive is extracted (the zip holds `opencode.exe`), the extracted
      // file is staged and promoted onto the binary.
      expect(
        extractions.single.$1,
        joinUnderHome(dir.path, 'opencode.exe.download.tar.gz'),
      );
      expect(madeExecutable, [
        joinUnderHome(dir.path, 'opencode.exe.download'),
      ]);

      expect(ensured.path, joinUnderHome(dir.path, 'opencode.exe'));
      expect(await ensured.readAsString(), 'the opencode binary');
      expect(
        await File(joinUnderHome(dir.path, 'version')).readAsString(),
        OpencodeBinary.pinnedVersion,
      );
    });

    test('the Windows app data directory is under the profile', () {
      final host = FakeHostPlatformAdapter(home: r'C:\Users\tester');

      final binary = OpencodeBinary(host: host, windows: true);

      expect(
        binary.dir.path,
        r'C:\Users\tester\AppData\Local\opencodebridge\opencode',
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

        final binary = OpencodeBinary(host: host, windows: true);

        expect(
          binary.dir.path,
          r'D:\appdata\Local\opencodebridge\opencode',
          reason: 'the app suffix hangs off the adapter data dir',
        );
      });

      test('the Linux data dir resolves under the scripted XDG shape', () {
        final host = FakeHostPlatformAdapter(
          home: '/home/tester',
          dataDirectory: '/srv/xdg-data',
        );

        final binary = OpencodeBinary(host: host, windows: false);

        expect(
          binary.dir.path,
          '/srv/xdg-data/opencodebridge/opencode',
          reason: 'the app suffix hangs off the adapter data dir',
        );
      });

      test('the arch maps the host fact to the opencode asset vocabulary', () {
        // The x86_64 spelling differs per release asset: opencode's is `x64`
        // (cloudflared's is `amd64`) — the mapping lives with the resolver,
        // the fact lives in the adapter.
        expect(OpencodeBinary.assetArch(HostArchitecture.amd64), 'x64');
        expect(OpencodeBinary.assetArch(HostArchitecture.arm64), 'arm64');
        expect(
          OpencodeBinary.assetArch(HostArchitecture.armhf),
          'x64',
          reason: 'opencode ships no armhf asset: the common default',
        );
      });
    });

    test('a failed download leaves no binary behind', () async {
      final binary = await binaryWith(failDownload: true);

      await expectLater(binary.ensure(), throwsA(isA<OpencodeBinaryError>()));
      expect(
        File(joinUnderHome(dir.path, 'opencode.exe')).existsSync(),
        isFalse,
      );
      expect(
        File(joinUnderHome(dir.path, 'opencode.exe.download')).existsSync(),
        isFalse,
      );
      expect(
        File(joinUnderHome(dir.path, 'opencode.exe.download.tar.gz'))
            .existsSync(),
        isFalse,
      );
    });
  });

  group('OpencodeBinary Windows defaults (issue #542)', () {
    test(
      'the Windows extract pulls the archive member with the host tool',
      () async {
        // A real zip (built with the host's tar) holding `opencode.exe`: the
        // extraction seam runs the host's zip tool and lands the member.
        final archive = File(joinUnderHome(dir.path, 'archive.zip'));
        final staging = await Directory.systemTemp.createTemp('zip-member');
        addTearDown(() => staging.deleteSync(recursive: true));
        final member = File(joinUnderHome(staging.path, 'opencode.exe'));
        await member.writeAsString('the opencode binary');
        await Process.run('tar', [
          '-a',
          '-cf',
          archive.path,
          '-C',
          staging.path,
          'opencode.exe',
        ]);
        final target = File(joinUnderHome(dir.path, 'opencode.exe'));

        await OpencodeBinary.extractWindowsArchiveMember(
          archive.path,
          'opencode.exe',
          target,
        );

        expect(await target.readAsString(), 'the opencode binary');
      },
    );
  });
}
