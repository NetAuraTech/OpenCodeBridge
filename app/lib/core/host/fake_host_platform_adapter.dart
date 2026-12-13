/// The injectable fake host-platform adapter (issue #537): drives
/// Windows-shaped behavior — paths, lifecycle calls, identity
/// classification — through the [HostPlatformAdapter] contract on any host,
/// no Windows machine needed (the spec's "developing on Linux is a
/// first-class constraint"). The tests record what the domain asked for and
/// script what the host answers.
library;

import 'dart:io';

import 'host_path_join.dart';
import 'host_platform_adapter.dart';

/// One recorded lifecycle call: the pid and the step
/// ([LifecycleStep.terminate] or [LifecycleStep.force]).
class HostLifecycleCall {
  const HostLifecycleCall(this.pid, this.step);

  final int pid;
  final LifecycleStep step;

  @override
  bool operator ==(Object other) =>
      other is HostLifecycleCall && other.pid == pid && other.step == step;

  @override
  int get hashCode => Object.hash(pid, step);

  @override
  String toString() => '${step.name}($pid)';
}

/// The lifecycle step of a [HostLifecycleCall].
enum LifecycleStep { terminate, force }

/// The fake [HostPlatformAdapter]: every fact is scripted, every call
/// recorded.
class FakeHostPlatformAdapter implements HostPlatformAdapter {
  /// The home directory the fake reports (Windows-shaped: a profile path).
  String home;

  /// The data directory the fake reports (issue #621). `null` keeps the
  /// home's own fallback shape — a Windows profile joins `AppData\Local`, a
  /// POSIX home `.local/share`, the same separator decision
  /// [joinUnderHome] makes; a scripted value always wins, so the resolver
  /// tests drive the fact without any ambient environment.
  String? scriptDataDirectory;

  /// The CPU architecture the fake reports (issue #621): scripted like every
  /// other fact, defaulting to the common architecture.
  HostArchitecture scriptArchitecture = HostArchitecture.amd64;

  /// The pid liveness answers, by pid.
  final Map<int, bool> alive = {};

  /// The identity answers, by (pid, identity).
  final Map<int, HostProcessIdentity> identities = {};

  /// The port-holder answers, by port.
  final Map<int, PortHolder?> portHolders = {};

  /// The PATH-lookup answers, by executable name.
  final Map<String, String?> pathHits = {};

  /// The recorded lifecycle calls, in order.
  final List<HostLifecycleCall> lifecycleCalls = [];

  /// The recorded `makeExecutable` calls, in order.
  final List<String> madeExecutable = [];

  /// The recorded `extractArchiveMember` calls, in order.
  final List<(String archive, String member, String target)> extractions = [];

  /// The recorded `openBrowser` calls, in order.
  final List<Uri> opened = [];

  /// When set, [terminatePid] and [forceKillPid] answer it (the delivery
  /// verdict); `null` answers `true` (the pid took the signal).
  bool? killVerdict;

  FakeHostPlatformAdapter({
    this.home = r'C:\Users\tester',
    String? dataDirectory,
    HostArchitecture architecture = HostArchitecture.amd64,
  }) : scriptDataDirectory = dataDirectory,
       scriptArchitecture = architecture;

  @override
  String get homeDirectory => home;

  @override
  String get dataDirectory =>
      scriptDataDirectory ??
      (home.contains(r'\')
          ? joinUnderHome(home, 'AppData/Local')
          : joinUnderHome(home, '.local/share'));

  @override
  HostArchitecture get architecture => scriptArchitecture;

  @override
  Future<bool> terminatePid(int pid) async {
    lifecycleCalls.add(HostLifecycleCall(pid, LifecycleStep.terminate));
    return killVerdict ?? true;
  }

  @override
  Future<bool> forceKillPid(int pid) async {
    lifecycleCalls.add(HostLifecycleCall(pid, LifecycleStep.force));
    return killVerdict ?? true;
  }

  @override
  bool isPidAlive(int pid) => alive[pid] ?? false;

  @override
  bool processHasIdentity(int pid, HostProcessIdentity identity) =>
      identities[pid] == identity;

  @override
  bool isCloudflaredProcess(int pid) =>
      processHasIdentity(pid, HostProcessIdentity.cloudflared);

  @override
  Future<PortHolder?> resolvePortHolder(int port) async => portHolders[port];

  @override
  Future<String?> findOnPath(String executable) async =>
      pathHits.containsKey(executable) ? pathHits[executable] : null;

  @override
  Future<void> makeExecutable(String path) async => madeExecutable.add(path);

  @override
  Future<void> extractArchiveMember(
    String archive,
    String member,
    File target,
  ) async => extractions.add((archive, member, target.path));

  @override
  Future<void> openBrowser(Uri url) async => opened.add(url);
}
