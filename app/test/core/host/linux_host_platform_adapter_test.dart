import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';
import 'package:opencodebridge/core/host/linux_host_platform_adapter.dart';

import '../../support/posix_skip.dart';

/// The Linux adapter's behavior against the real host (issue #537): the
/// ticket's behavior-preserving invariant — today's `/proc`-based facts
/// behind the contract. The pid of the test process (dart:io has no
/// current-pid API; `/proc/self` is a symlink to `/proc/<pid>`).
int get selfPid => int.parse(Link('/proc/self').targetSync().split('/').last);

void main() {
  final adapter = LinuxHostPlatformAdapter();

  // The environment facts (issue #621): the XDG data-home reads are pure
  // environment reads over the injected map — host-agnostic, so they run on
  // every host, no skip (mirroring the Windows-side group's no-skip
  // posture). The CPU-architecture fact differs from its Windows
  // counterpart: the Linux adapter resolves it through a `uname -m`
  // shell-out (no ambient architecture variable to inject), so that one test
  // is guarded by its own named reason — the `uname` binary does not exist on
  // a non-POSIX host, and it is not one of the family's internals the shared
  // [kPosixHostSkipReason] names.
  group('the environment facts (issue #621)', () {
    test(r'the data directory is $XDG_DATA_HOME when set', () {
      // The injected environment scripts the XDG fact without one — the
      // historical read, now the adapter's.
      final scripted = LinuxHostPlatformAdapter(
        environment: {'XDG_DATA_HOME': '/srv/data', 'HOME': '/home/x'},
      );

      expect(scripted.dataDirectory, '/srv/data');
    });

    test(r'the data directory falls back to $HOME/.local/share', () {
      final scripted = LinuxHostPlatformAdapter(
        environment: {'HOME': '/home/x'},
      );

      expect(scripted.dataDirectory, '/home/x/.local/share');
    });

    test('the architecture resolves the running host machine name', () {
      if (!isPosixHost) {
        markTestSkipped(
          'the architecture read drives the Linux adapter\'s real '
          '`uname -m` resolution, which does not exist on this host OS',
        );
        return;
      }
      // The real `uname -m` shell-out (the existing per-OS resolution):
      // the answer is the running host's machine mapped to the asset
      // vocabulary — the common default on every CI leg.
      final machine = Process.runSync('uname', ['-m']).stdout.toString().trim();
      final expected = switch (machine) {
        'aarch64' || 'arm64' => HostArchitecture.arm64,
        'armv7l' => HostArchitecture.armhf,
        _ => HostArchitecture.amd64,
      };

      expect(adapter.architecture, expected);
    });
  });

  // The whole file's remainder exercises the Linux adapter against the real
  // host — /proc, chmod, tar, `sh` (issue #539's skip family). The contract
  // and the fake-driven adapter tests never skip. The group-level skip
  // ([posixSkipGroup]) is a real skip on a non-POSIX host — the body
  // never runs (a per-test `markTestSkipped` in a setUp only marks the
  // result; the body still executes and crashes on `/proc`).
  posixSkipGroup(
    'LinuxHostPlatformAdapter (issue #537, behavior-preserving)',
    () {
      test(r'homeDirectory reads $HOME like today'
          's host_paths seam', () {
        expect(adapter.homeDirectory, Platform.environment['HOME'] ?? '/');
      });

      test('isPidAlive is true for the test process, false for a dead pid', () {
        expect(adapter.isPidAlive(selfPid), isTrue);
        expect(adapter.isPidAlive(-1), isFalse);
      });

      test('processHasIdentity is false for the test runner itself', () {
        // The behavior-preserving invariant: an unreadable or foreign pid
        // classifies as no identity (today's `isCloudflaredProcess` /
        // `isOpencodeProcess` return false the same way).
        expect(
          adapter.processHasIdentity(selfPid, HostProcessIdentity.cloudflared),
          isFalse,
        );
        expect(
          adapter.processHasIdentity(selfPid, HostProcessIdentity.opencode),
          isFalse,
        );
        expect(adapter.isCloudflaredProcess(selfPid), isFalse);
      });

      test(
        'resolvePortHolder finds the live listener, not cloudflared',
        () async {
          final server = await HttpServer.bind('127.0.0.1', 0);
          addTearDown(() => server.close(force: true));
          // Give the listener a moment to be visible in /proc/net/tcp.
          await Future<void>.delayed(const Duration(milliseconds: 50));

          final holder = await adapter.resolvePortHolder(server.port);

          expect(holder, isNotNull);
          expect(holder!.pid, selfPid);
          expect(holder.isCloudflared, isFalse);
        },
      );

      test('resolvePortHolder resolves null for a quiet port', () async {
        final server = await HttpServer.bind('127.0.0.1', 0);
        final port = server.port;
        await server.close(force: true);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(await adapter.resolvePortHolder(port), isNull);
      });

      test('terminatePid/forceKillPid report false for a dead pid', () async {
        // A pid that never existed: the signal cannot be delivered, the
        // adapter reports false (the delivered shape is covered by the
        // lifecycle tests that spawn their own child).
        expect(await adapter.terminatePid(999999), isFalse);
        expect(await adapter.forceKillPid(999999), isFalse);
      });

      test(
        'findOnPath resolves a real PATH executable and misses a fake one',
        () async {
          // `sh` is on every POSIX PATH; the fake name is not.
          expect(await adapter.findOnPath('sh'), isNotNull);
          expect(
            await adapter.findOnPath('opencodebridge-no-such-binary'),
            isNull,
          );
        },
      );

      test('makeExecutable sets the executable bit (chmod 755)', () async {
        final dir = await Directory.systemTemp.createTemp(
          'opencodebridge-host-adapter',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final target = File('${dir.path}/script');
        await target.writeAsString('#!/bin/sh\n');

        await adapter.makeExecutable(target.path);

        final stat = target.statSync();
        expect((stat.mode & 0x49) != 0, isTrue);
      });

      test('extractArchiveMember extracts the member of a tar.gz', () async {
        final dir = await Directory.systemTemp.createTemp(
          'opencodebridge-host-adapter',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final archive = '${dir.path}/archive.tar.gz';
        final memberDir = '${dir.path}/stage';
        await Directory(memberDir).create(recursive: true);
        await File('$memberDir/member').writeAsString('the member bytes');
        final tar = await Process.run('tar', [
          '-czf',
          archive,
          '-C',
          memberDir,
          'member',
        ]);
        expect(tar.exitCode, 0, reason: 'tar failed to build the fixture');

        final target = File('${dir.path}/extracted');
        await adapter.extractArchiveMember(archive, 'member', target);

        expect(await target.readAsString(), 'the member bytes');
      });
    },
  ); // posixSkipGroup
}
