/// The host-platform adapter contract (issue #537, spec #536, ADR-0002's
/// per-OS adapter decision made concrete): the single seam through which the
/// app and the bridge read every host-side fact they need — home directory,
/// process termination (lifecycle semantics, not raw signals), pid liveness,
/// process-identity classification, port-holder resolution, executable
/// resolution and making-executable, archive handling, browser opening, and
/// PATH lookup.
///
/// The contract lives in the client half's shared `lib/core/` layer because
/// the sound module (client half) consumes the same PATH lookup; the bridge
/// re-exports it from its core bottom layer (`lib/bridge/core/`), the
/// sanctioned home of host facts, so bridge domains depend on the contract
/// through the edge they already have. One boundary, one contract: domains
/// depend on this interface, never on inline `Platform` checks.
///
/// The implementations are the per-OS adapters: [LinuxHostPlatformAdapter]
/// (today's code behind the contract, behavior-preserving) and
/// [WindowsHostPlatformAdapter] (the basic Windows adapter). Both are
/// injected at the composition roots; the tests drive Windows-shaped
/// behavior through [FakeHostPlatformAdapter] without a Windows machine.
library;

import 'dart:io';

/// The process listening on a port, as resolved on the host.
class PortHolder {
  const PortHolder({required this.pid, required this.isCloudflared});

  /// The pid of the listening process.
  final int pid;

  /// Whether the listener is a cloudflared process (an orphaned tunnel).
  final bool isCloudflared;
}

/// The process identities the host facts classify by (issue #537): the
/// app-managed long-lived children the bridge supervises and never signals
/// blindly.
enum HostProcessIdentity {
  /// A cloudflared process (argv[0] named `cloudflared`, app-managed or
  /// installed) — an orphaned tunnel.
  cloudflared,

  /// An opencode process (argv[0] named `opencode`, a host install or the
  /// app-managed binary) — the host opencode service.
  opencode,

  /// Anything else (including a pid that cannot be read or is gone).
  other,
}

/// The host-platform adapter (issue #537): every host-side fact the app and
/// the bridge read, behind one contract. Implementations are the per-OS
/// adapters ([LinuxHostPlatformAdapter], [WindowsHostPlatformAdapter]);
/// domains depend on this interface, never on inline `Platform` checks.
///
/// The member list mirrors the ticket's fact list one-for-one: home
/// directory, process termination, pid liveness, process-identity
/// classification, port-holder resolution, executable resolution and
/// making-executable, archive handling, browser opening, and PATH lookup.
abstract interface class HostPlatformAdapter {
  /// The user's home directory — the root of every app-owned config/state
  /// path (tunnel config, credentials dir, session order, AFK state, tasks
  /// file, orb state root, orb build context) and of the config-copy sources
  /// the orb service mounts.
  String get homeDirectory;

  /// Sends the graceful termination to the pid (the first step of the
  /// terminate-then-force lifecycle). Returns whether the signal was
  /// delivered; `false` means the pid is gone or unsignalable.
  Future<bool> terminatePid(int pid);

  /// Force-terminates the pid — the escalation step of the lifecycle, used
  /// when the graceful attempt was ignored past the grace window.
  Future<bool> forceKillPid(int pid);

  /// Whether the process [pid] is alive on the host.
  bool isPidAlive(int pid);

  /// Whether the process [pid] runs the [identity]'s binary (argv[0]
  /// classification): the identity check the port-holder stop and the
  /// orphan-handling paths make before they signal anything.
  bool processHasIdentity(int pid, HostProcessIdentity identity);

  /// Whether the process [pid] is a cloudflared process.
  bool isCloudflaredProcess(int pid);

  /// Resolves who listens on [port], or `null` when nothing does.
  Future<PortHolder?> resolvePortHolder(int port);

  /// The full path of [executable] on the host's `PATH`, or `null` when it
  /// is not on the `PATH`.
  Future<String?> findOnPath(String executable);

  /// Makes [path] executable (the executable-bit setter of the app-managed
  /// binary modules).
  Future<void> makeExecutable(String path);

  /// Extracts the [member] of the tar.gz [archive] into the [target] file.
  Future<void> extractArchiveMember(String archive, String member, File target);

  /// Opens [url] in the host's default browser.
  Future<void> openBrowser(Uri url);
}
