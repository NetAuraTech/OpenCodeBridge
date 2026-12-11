/// The bridge's host path helpers (v1.0.0, ticket #463): domain-agnostic host
/// facts every bridge domain reads (the per-user config/state paths under
/// `$HOME`), plus the one client model (the Firebase service account) that
/// resolves its app-owned file the same way.
///
/// These used to live in `bridge/sessions/paths.dart`, which made **every**
/// other domain import the sessions domain just for the home directory — the
/// cross-cutting edge that kept the sessions↔core graph from being acyclic.
/// They are a host fact, not a domain fact, so they live in the bridge's core
/// bottom layer (`bridge/core/`), which is the one place every domain may
/// import without creating a sibling-implementation edge.
library;

import 'dart:io';

import '../../core/host/host_platform_adapter.dart';
import '../../core/host/host_platform_adapter_selector.dart';
import '../../core/host/host_path_join.dart';

/// The user's home directory, for the bridge's per-user config/state paths.
/// The historical `$HOME` read: kept as the Linux adapter's home (the
/// documented fallback shape), not as a path builder's source — every
/// app-owned path resolves through the host-platform adapter (issue #605,
/// the #596 pattern): the injected adapter's home when the component takes
/// one, the ambient adapter otherwise — never an inline `Platform.environment["HOME"]`
/// read in a domain. See [opencodeDescriptorPath].
String homeDirectory() => Platform.environment['HOME'] ?? '/';

/// The opencode service descriptor (`service.json`) under the state dir.
String opencodeDescriptorPath([HostPlatformAdapter? host]) =>
    joinUnderHome(_adapterHome(host), '.local/state/opencode/service.json');

/// The app's ownership marker (`opencodebridge-child.json`) under the state
/// dir.
String opencodeMarkerPath([HostPlatformAdapter? host]) => joinUnderHome(
  _adapterHome(host),
  '.local/state/opencode/opencodebridge-child.json',
);

/// The adapter's home, with a root home (`/`, the drive-root `\`) trimmed so
/// the join keeps one separator (the historical `'${home}/…'` shape).
String _adapterHome(HostPlatformAdapter? host) {
  final home = (host ?? hostPlatformAdapter()).homeDirectory;
  return home == '/' || home == r'\'
      ? home.substring(0, home.length - 1)
      : home;
}

final RegExp _windowsDrive = RegExp(r'^[A-Za-z]:[\\/]');

/// Whether [path] is absolute on a host the bridge runs on: POSIX
/// (`/…`) or a Windows drive-letter form (`C:\…` or `C:/…`).
///
/// A pure path predicate shared by two domains (the fs domain's path
/// validation and the sessions domain's `directory` resolution), so it lives
/// in the bridge's core bottom layer rather than either (ticket #463,
/// "move a pure helper to a shared home"): keeping it in `fs/fs_service.dart`
/// made the sessions domain import the fs domain for a predicate with no fs
/// logic behind it. `fs_service.dart` re-exports it, so the fs domain's own
/// surface is unchanged.
bool isAbsolutePath(String path) =>
    path.startsWith('/') || _windowsDrive.hasMatch(path);
