import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';

/// The contract-level tests of the host-platform adapter seam (issue #537,
/// spec #536): the fact list the contract covers, and the identity
/// classification — driven through the injected adapter, no Windows machine
/// needed. The per-implementation behavior lives in the adapter's own test
/// files.
void main() {
  group('the host-platform adapter contract (issue #537)', () {
    test('the interface compiles as the ticket\'s fact list', () {
      // Ticket #537's fact list, one member each: home directory, data
      // directory, CPU architecture (issue #621), process termination
      // (lifecycle semantics — terminate/force, not raw signals), pid
      // liveness, process-identity classification, port-holder resolution,
      // executable resolution and making-executable, archive handling,
      // browser opening, PATH lookup. A missing member fails to compile;
      // this probe pins the list in the suite as the acceptance criterion.
      const HostPlatformAdapter adapter = _ContractProbe();
      expect(adapter.homeDirectory, '/home/tester');
      expect(adapter.dataDirectory, '/home/tester/.local/share');
      expect(adapter.architecture, HostArchitecture.amd64);
      expect(
        adapter.processHasIdentity(42, HostProcessIdentity.cloudflared),
        isFalse,
      );
      expect(
        adapter.processHasIdentity(42, HostProcessIdentity.opencode),
        isFalse,
      );
      expect(adapter.isCloudflaredProcess(42), isFalse);
    });
  });
}

/// The minimal in-test implementation: proves the interface compiles as the
/// ticket's fact list and gives the identity enum a readable surface.
class _ContractProbe implements HostPlatformAdapter {
  const _ContractProbe();

  @override
  String get homeDirectory => '/home/tester';

  @override
  String get dataDirectory => '/home/tester/.local/share';

  @override
  HostArchitecture get architecture => HostArchitecture.amd64;

  @override
  Future<bool> terminatePid(int pid) async => true;

  @override
  Future<bool> forceKillPid(int pid) async => true;

  @override
  bool isPidAlive(int pid) => true;

  @override
  bool processHasIdentity(int pid, HostProcessIdentity identity) => false;

  @override
  bool isCloudflaredProcess(int pid) => false;

  @override
  Future<PortHolder?> resolvePortHolder(int port) async => null;

  @override
  Future<String?> findOnPath(String executable) async => null;

  @override
  Future<void> makeExecutable(String path) async {}

  @override
  Future<void> extractArchiveMember(
    String archive,
    String member,
    File target,
  ) async {}

  @override
  Future<void> openBrowser(Uri url) async {}
}
