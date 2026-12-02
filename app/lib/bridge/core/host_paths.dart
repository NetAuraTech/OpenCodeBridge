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

/// The user's home directory, for the bridge's per-user config/state paths.
/// Server mode is Linux-host only (ADR-0002), so `HOME` is the reliable source.
String homeDirectory() => Platform.environment['HOME'] ?? '/';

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
