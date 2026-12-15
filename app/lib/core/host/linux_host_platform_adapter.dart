/// The Linux host-platform adapter (issue #537, spec #536): today's host
/// facts behind the [HostPlatformAdapter] contract — behavior-preserving,
/// the code moved, not rewritten. The `/proc`-based port-holder resolution,
/// the pid liveness check, the argv[0] identity classification, the
/// `chmod 755` executable-bit setter, the tar extraction, the `xdg-open`
/// browser opener, and the `which`-equivalent PATH lookup all live here;
/// the Windows host is the sibling adapter ([WindowsHostPlatformAdapter]),
/// not a core refactor (ADR-0002's per-OS adapter decision).
library;

import 'dart:async';
import 'dart:io';

import 'host_platform_adapter.dart';

/// The Linux implementation of the [HostPlatformAdapter] contract: the
/// existing host facts (ticket #463's `core/host_process.dart` +
/// `core/host_paths.dart` seams) behind the contract, behavior-preserving.
class LinuxHostPlatformAdapter implements HostPlatformAdapter {
  /// The Linux adapter for the real host. [environment] overrides the
  /// process environment (the tests script the XDG data home without one):
  /// the same injection shape as the Windows adapter's [profile]/[path].
  LinuxHostPlatformAdapter({Map<String, String>? environment})
    // ignore: prefer_initializing_formals
    : _environment = environment;

  final Map<String, String>? _environment;

  /// The process environment the facts read (the injected map in the tests,
  /// the real one otherwise).
  Map<String, String> get _env => _environment ?? Platform.environment;

  @override
  String get homeDirectory => _env['HOME'] ?? '/';

  @override
  String get dataDirectory {
    // The XDG data home with its existing fallback: `$XDG_DATA_HOME`, else
    // `$HOME/.local/share` (the historical join, separator included).
    final xdg = _env['XDG_DATA_HOME'];
    if (xdg != null) return xdg;
    return '$homeDirectory/.local/share';
  }

  @override
  HostArchitecture get architecture {
    // The existing per-OS resolution (issue #542's `uname -m` shell-out):
    // the machine name maps to the release-asset vocabulary; anything
    // unknown (or an unrunnable `uname`) takes the common default.
    try {
      final result = Process.runSync('uname', ['-m']);
      if (result.exitCode == 0) {
        switch (result.stdout.toString().trim()) {
          case 'aarch64':
          case 'arm64':
            return HostArchitecture.arm64;
          case 'armv7l':
            return HostArchitecture.armhf;
          case 'x86_64':
          default:
            return HostArchitecture.amd64;
        }
      }
    } catch (_) {
      // Fall through to the common default.
    }
    return HostArchitecture.amd64;
  }

  @override
  Future<bool> terminatePid(int pid) => _signalPid(pid, ProcessSignal.sigterm);

  @override
  Future<bool> forceKillPid(int pid) => _signalPid(pid, ProcessSignal.sigkill);

  @override
  bool isPidAlive(int pid) => Directory('/proc/$pid').existsSync();

  @override
  bool processHasIdentity(int pid, HostProcessIdentity identity) =>
      switch (identity) {
        HostProcessIdentity.cloudflared => _argv0Matches(pid, 'cloudflared'),
        HostProcessIdentity.opencode => _argv0Matches(pid, 'opencode'),
        HostProcessIdentity.other => false,
      };

  @override
  bool isCloudflaredProcess(int pid) => _argv0Matches(pid, 'cloudflared');

  @override
  Future<PortHolder?> resolvePortHolder(int port) async {
    final inodes = _listenInodes(port);
    if (inodes.isEmpty) return null;
    for (final pid in _processPids()) {
      if (_pidHoldsSocket(pid, inodes)) {
        return PortHolder(pid: pid, isCloudflared: isCloudflaredProcess(pid));
      }
    }
    return null;
  }

  @override
  Future<String?> findOnPath(String executable) async {
    final pathValue = Platform.environment['PATH'] ?? '';
    for (final dir in pathValue.split(':')) {
      if (dir.isEmpty) continue;
      try {
        final candidate = File('$dir/$executable');
        final stat = candidate.statSync();
        if (stat.type != FileSystemEntityType.file) continue;
        if ((stat.mode & 0x49) == 0) continue; // No exec bit (u/g/o).
        return candidate.path;
      } on FileSystemException {
        // Missing file or broken symlink: not this entry.
        continue;
      }
    }
    return null;
  }

  @override
  Future<void> makeExecutable(String path) async {
    final result = await Process.run('chmod', ['755', path]);
    if (result.exitCode != 0) {
      throw StateError('could not make the binary executable');
    }
  }

  @override
  Future<void> extractArchiveMember(
    String archive,
    String member,
    File target,
  ) async {
    // The member is streamed to stdout as raw bytes (the archive member is
    // a binary file); the tar's exit code is the only verdict.
    final result = await Process.run('tar', ['-xOf', archive, member]);
    if (result.exitCode != 0) {
      throw StateError(
        'the archive could not be extracted: '
        '${result.stderr.toString().trim()}',
      );
    }
    final stdout = result.stdout;
    await target.writeAsBytes(
      stdout is List<int> ? stdout : (stdout as String).codeUnits,
    );
  }

  @override
  Future<void> openBrowser(Uri url) async {
    // Desktop Linux: hands the URL to the desktop's default opener. The
    // process exits right after handing off; its streams are drained so a
    // full pipe cannot hold it up. Inlined here (not imported from
    // core/net/browser_opener.dart) because the bridge child compiles this
    // adapter with plain `dart compile exe`: browser_opener.dart pulls
    // url_launcher, which needs dart:ui and is not a pure-Dart library.
    final process = await Process.start('xdg-open', [url.toString()]);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    await process.exitCode;
  }

  /// The argv[0] basename of [pid]'s process, `null` when unreadable.
  String? _argv0Base(int pid) {
    try {
      final cmdline = File('/proc/$pid/cmdline').readAsStringSync();
      final first = cmdline.split('\x00').first;
      if (first.isEmpty) return null;
      return first.split('/').last;
    } catch (_) {
      return null;
    }
  }

  /// Whether process [pid]'s argv[0] basename is [name] or starts with
  /// `name-` (the app-managed binary's versioned suffix).
  bool _argv0Matches(int pid, String name) {
    final base = _argv0Base(pid);
    return base == name || (base?.startsWith('$name-') ?? false);
  }

  Future<bool> _signalPid(int pid, ProcessSignal signal) async {
    try {
      return Process.killPid(pid, signal);
    } catch (_) {
      return false;
    }
  }

  /// The socket inodes of the tcp listeners on [port], from
  /// `/proc/net/tcp` and `/proc/net/tcp6`.
  Set<int> _listenInodes(int port) {
    final inodes = <int>{};
    final target = port.toRadixString(16);
    for (final table in ['/proc/net/tcp', '/proc/net/tcp6']) {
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
      for (final entry in Directory('/proc').listSync()) {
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
      for (final fd in Directory('/proc/$pid/fd').listSync()) {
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
}
