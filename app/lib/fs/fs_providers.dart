import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'fs_repository.dart';

part 'fs_providers.g.dart';

/// The app-level, kept-alive home of the bridge's filesystem data layer
/// (issue #54, ADR-0011): the plain [FsRepository] (the "New project"
/// file-picker API) lives for the app's life, **seeded by the app root** once
/// there is a bridge to point at — the root's imperative boot builds the
/// repository at the current base URI and Access header provider, and hands
/// it in here.
///
/// **Replaces the hand-rolled filesystem threading** (ADR-0011): the picker's
/// filesystem is no longer a field passed down the callback chain; it is the
/// provider's state, and the consumers read it through
/// `ref.watch(fsProvider)`. `null` until the root seeds it (no bridge, or a
/// re-entry that has not pointed at a new one yet); the `ref.onDispose` drops
/// the reference when the kept-alive provider goes away (the container tearing
/// down at app exit) — the [FsRepository] holds no resources of its own, so
/// there is no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `fsProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class Fs extends _$Fs {
  FsRepository? _bound;

  /// The repository, or `null` until the root seeds it.
  FsRepository? get repository => _bound;

  @override
  FsRepository? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds (or clears) the provider from the repository the app root built at
  /// the current base URI, or `null` on a re-entry (server mode, or the tunnel
  /// URL cleared). Replaces the previous binding, so a re-entry never leaves a
  /// consumer pointing at a stale base.
  void bind(FsRepository? repository) {
    _bound = repository;
    state = repository;
  }
}
