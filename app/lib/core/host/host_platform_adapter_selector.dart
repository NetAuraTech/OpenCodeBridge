/// The host-platform adapter selection (issue #537, spec #536): the one
/// place that maps the running host OS to its [HostPlatformAdapter]
/// implementation — the composition root's adapter seam. The domains never
/// pick an implementation and never check `Platform` for a host fact; they
/// depend on the contract and read the instance the root injects.
library;

import 'dart:io' show Platform;

import 'host_platform_adapter.dart';
import 'linux_host_platform_adapter.dart';
import 'windows_host_platform_adapter.dart';

/// The [HostPlatformAdapter] for the host this process runs on: the Linux
/// adapter on Linux (today's code behind the contract), the Windows adapter
/// on Windows (the basic Windows host), and an [UnsupportedError] elsewhere
/// (the app ships for Linux, Windows, and Android; the bridge is desktop
/// server mode, and Android never runs the bridge half).
HostPlatformAdapter hostPlatformAdapter() {
  if (Platform.isLinux) return LinuxHostPlatformAdapter();
  if (Platform.isWindows) return WindowsHostPlatformAdapter();
  throw UnsupportedError(
    'no host-platform adapter for ${Platform.operatingSystem}',
  );
}
