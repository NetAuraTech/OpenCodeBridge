/// The bridge's host process and port primitives (v1.0.0, ticket #463): the
/// domain-agnostic host facts the bridge's process and port handling reads —
/// sending a signal, checking a pid is alive, and resolving who listens on a
/// port. The process identity is no longer read here: the adapter's
/// `processHasIdentity` is the one classifier (issue #706).
///
/// These used to live in the tunnel domain (`tunnel/port_holder.dart` +
/// `tunnel/tunnel_supervisor.dart`) because the tunnel supervisor was their
/// first user. But the host opencode-service booter
/// (`core/opencode/opencode_service_boot.dart`) needs them too (the case-2
/// stop resolves a re-attached service's pid from the port and signals it),
/// which made the core bottom layer import the tunnel domain — the
/// `core → tunnel` edge that kept the graph from being acyclic. They are
/// host facts, not tunnel logic (the tunnel supervisor and the opencode
/// booter are both just consumers), so they live here in the bridge's core
/// bottom layer (`bridge/core/`).
library;

import 'dart:io';

import '../../core/host/host_platform_adapter.dart';

export '../../core/host/host_platform_adapter.dart' show PortHolder;

/// The `/proc` root for the Linux host reads below.
const String procPath = '/proc/';

/// Resolves who listens on [port], or `null` when nothing does.
typedef PortHolderProbe = Future<PortHolder?> Function(int port);

/// The default [PortHolderProbe] for the host (Linux, /proc). The port-holder
/// resolution carries only the pid: the process identity is one classifier's
/// read ([HostPlatformAdapter.processHasIdentity], issue #706 — the
/// standalone cloudflared `/proc` classifier is pruned with the pivot,
/// ADR-0014).
Future<PortHolder?> portHolderProbe(int port) async {
  final inodes = _listenInodes(port);
  if (inodes.isEmpty) return null;
  for (final pid in _processPids()) {
    if (_pidHoldsSocket(pid, inodes)) {
      return PortHolder(pid: pid);
    }
  }
  return null;
}

/// Sends a signal to the pid on the host.
Future<bool> hostKillPid(int pid, ProcessSignal signal) async {
  if (!Platform.isLinux) return false;
  try {
    return Process.killPid(pid, signal);
  } catch (_) {
    return false;
  }
}

/// Whether the process [pid] is alive on the host.
bool hostPidAlive(int pid) {
  if (!Platform.isLinux) return false;
  return Directory('$procPath$pid').existsSync();
}

/// The socket inodes of the tcp listeners on [port], from
/// `/proc/net/tcp` and `/proc/net/tcp6`.
Set<int> _listenInodes(int port) {
  final inodes = <int>{};
  final target = port.toRadixString(16);
  for (final table in ['$procPath/net/tcp', '$procPath/net/tcp6']) {
    String? content;
    try {
      content = File(table).readAsStringSync();
    } catch (_) {
      continue; // No such table on this kernel.
    }
    for (final line in content.split('\n').skip(1)) {
      final fields = line.trim().split(RegExp(r'\s+'));
      // sl local rem st tx:rx tr:tm retrsmt uid timeout inode ...
      if (fields.length < 10) continue;
      if (fields[1].split(':').last.toLowerCase() != target) continue;
      if (fields[3] != '0A') continue; // Not LISTEN.
      final inode = int.tryParse(fields[9]);
      if (inode != null && inode != 0) inodes.add(inode);
    }
  }
  return inodes;
}

List<int> _processPids() {
  final pids = <int>[];
  try {
    for (final entry in Directory(procPath).listSync()) {
      final pid = int.tryParse(entry.path.split('/').last);
      if (pid != null) pids.add(pid);
    }
  } catch (_) {
    // /proc not listable: no holder resolvable.
  }
  return pids;
}

/// Whether process [pid] has an open fd bound to one of [inodes]
/// (`socket:[<inode>]`).
bool _pidHoldsSocket(int pid, Set<int> inodes) {
  final wanted = inodes.map((i) => 'socket:[$i]').toSet();
  try {
    for (final fd in Directory('$procPath$pid/fd').listSync()) {
      try {
        // /proc/<pid>/fd/<n> is a symlink to its target; `socket:[<inode>]`
        // is the socket's listening fd.
        if (wanted.contains(Link(fd.path).targetSync())) return true;
      } catch (_) {
        // The fd vanished or is not a readable link.
      }
    }
  } catch (_) {
    // The process vanished mid-scan.
  }
  return false;
}
