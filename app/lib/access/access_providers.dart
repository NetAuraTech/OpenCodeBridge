import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'access_service.dart';

part 'access_providers.g.dart';

/// The app-level, kept-alive home of the Cloudflare Access login (issue #23,
/// ADR-0011): the plain [AccessService] (the use case) lives for the app's
/// life, **seeded by the app root** once a client entry has a tunnel URL.
///
/// The root keeps its imperative orchestration of the boot in this phase, and
/// keeps its own app-level "reprobe on login" listener on the session (issue
/// #41) — the root's collapse to providers is a later phase. This provider
/// only owns the session's app-level lifetime and is the seam the presentation
/// reads it through: the access login is no longer threaded to the Settings
/// tab down the shell's callback chain as a hand-rolled field. Its state is
/// the [AccessService] itself (or `null` in server mode / without a tunnel
/// URL), so the tab reads it with `ref.watch(accessSessionProvider)`; the
/// `ref.onDispose` drops the reference when the kept-alive provider goes away
/// (the container tearing down at app exit) — the [AccessService] holds no
/// platform resources of its own, so there is no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `accessSessionProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class AccessSession extends _$AccessSession {
  AccessService? _bound;

  /// The active session, or `null` when there is no tunnel URL / in server
  /// mode.
  AccessService? get service => _bound;

  @override
  AccessService? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds (or clears) the provider from a session the app root built on a
  /// client entry, or `null` on a re-entry (server mode, or the tunnel URL
  /// cleared). Replaces the previous binding, so a re-entry never leaves the
  /// tab pointing at a stale session.
  void bind(AccessService? session) {
    _bound = session;
    state = session;
  }
}
