/// The one host-binary PATH resolver (spec #698 candidate 3, ticket #703):
/// the single owner of the "resolve a host CLI by name" rule — the
/// host-platform adapter's [HostPlatformAdapter.findOnPath] for the
/// production lookup, and the direct exec-bit scan for the test-pinned PATH.
/// A new host CLI binary **names** its binary here; it never re-implements
/// the scan.
///
/// The rule was re-implemented at four call sites — `findHostGit` (the orb
/// domain), `findHostGh` (extracted into `orb_gh_credential_staging.dart`,
/// ticket #701), `findHostDocker` (the docker domain), and
/// `findHostOpencode` (the opencode core) — each with its own copy of the
/// `:`-split, `mode & 0x49` exec-bit loop. They collapse onto this module:
/// one exec-bit rule, one owner; the exec-bit test pin has one seam.
///
/// The module lives in the client half's shared `lib/core/host/` layer for
/// the same reason the [HostPlatformAdapter] contract does: the sound module
/// (client half) reads the same PATH lookup, and the bridge domains reach the
/// host core through the edge they already have.
library;

import 'dart:io';

import 'host_platform_adapter.dart';
import 'host_platform_adapter_selector.dart';

/// Resolves the host CLI binary [name] on this host's PATH, or `null` when
/// it is not found. The two-branch resolver (spec #698 candidate 3):
///
/// - the **production branch** routes through the host-platform adapter's
///   [HostPlatformAdapter.findOnPath] — the per-OS PATH shape (`:`-joined
///   POSIX vs `;`-joined Windows, the exec-bit rule, the `.exe` suffix)
///   lives in the adapter alone (issue #537's contract: the domains depend
///   on the seam, never on inline `Platform` checks); the adapter is
///   [adapter], or the ambient adapter when neither [adapter] nor [path] is
///   given;
/// - the **test-pinned branch** ([path] non-null) keeps the direct scan the
///   per-OS-internal tests pin: a POSIX exec-bit scan (`:`-split, the
///   `0x49` u/g/o exec bits) on a POSIX-shaped PATH, and the Windows-shaped
///   scan (`;`-split, `name.exe`, no exec-bit check — Windows executables
///   carry none, issue #542) when [windows] is set. The tests pin the
///   Linux-adapter exec-bit internals and must not depend on the ambient
///   adapter, so the pinned branch never routes through it.
///
/// [windows] overrides the platform the pinned branch scans for (tests drive
/// the Windows shape with `windows: true` on any host); it is read only when
/// [path] is non-null — the production branch scans the real platform shape.
Future<String?> resolveHostBinary(
  String name, {
  String? path,
  bool? windows,
  HostPlatformAdapter? adapter,
}) async {
  if (path != null) {
    final isWindows = windows ?? Platform.isWindows;
    final separator = isWindows ? ';' : ':';
    final fileName = isWindows ? '$name.exe' : name;
    for (final dir in path.split(separator)) {
      if (dir.isEmpty) continue;
      try {
        final candidate = File('$dir/$fileName');
        final stat = candidate.statSync();
        if (stat.type != FileSystemEntityType.file) continue;
        // Windows executables carry no executable bit (issue #542).
        if (!isWindows && (stat.mode & 0x49) == 0) {
          continue; // No exec bit (u/g/o).
        }
        return candidate.path;
      } on FileSystemException {
        // Missing file or broken symlink: not this entry.
        continue;
      }
    }
    return null;
  }
  final host = adapter ?? hostPlatformAdapter();
  return await host.findOnPath(name) ?? await host.findOnPath('$name.exe');
}
