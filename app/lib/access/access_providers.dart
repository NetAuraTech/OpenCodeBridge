import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'access_service.dart';

part 'access_providers.g.dart';

/// The app-level, kept-alive home of the Cloudflare Access login (issue #23,
/// ADR-0011): the plain [AccessService] (the use case — it keeps its
/// hand-rolled listener surface, which the three non-settings tabs consume by
/// constructor in this phase) lives for the app's life, **seeded by the app
/// root** once a client entry has a tunnel URL (the root keeps its imperative
/// orchestration of the boot in this phase).
///
/// The provider's state is the [AccessService] itself (or `null` in server
/// mode / without a tunnel URL), so the Settings presentation reads it with
/// `ref.watch(accessSessionProvider)` — the access login is no longer threaded
/// to it down the shell's callback chain as a hand-rolled listener object.
///
/// It **replaces the hand-rolled app-level listener** (ADR-0011): the
/// "reprobe the connection monitor now that the token is in hand" callback
/// (issue #41) the app root used to hold on the session via
/// `session.addListener(...)` and never removed is now attached by the
/// provider and removed by `ref.onDispose` when the kept-alive provider goes
/// away (a re-entry, or the container tearing down at app exit) — so the
/// app-level login listener can no longer outlive the app (ADR-0011/0012).
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `accessSessionProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class AccessSession extends _$AccessSession {
  AccessService? _bound;

  /// The app-level "reprobe on login" callback the root hands over; attached
  /// to the bound session and removed by `ref.onDispose`.
  void Function()? _reprobe;

  /// The active session, or `null` when there is no tunnel URL / in server
  /// mode. Also the provider's state.
  AccessService? get service => _bound;

  @override
  AccessService? build() {
    // Structural disposal: detach the app-level login listener and drop the
    // reference when the kept-alive provider goes away.
    ref.onDispose(_unlisten);
    return null;
  }

  /// Seeds (or clears) the provider from a session the app root built on a
  /// client entry, or `null` on a re-entry (server mode, or the tunnel URL
  /// cleared). [reprobe] is the app-level callback (issue #41) attached to
  /// the session here and removed by `ref.onDispose`. Replaces the previous
  /// binding, so a re-entry never leaves a listener on a stale session.
  void bind(AccessService? session, [void Function()? reprobe]) {
    _unlisten();
    _bound = session;
    _reprobe = reprobe;
    if (session != null) session.addListener(_onState);
    state = session;
  }

  void _onState(AccessLoginState next) {
    if (next == AccessLoginState.loggedIn) _reprobe?.call();
  }

  void _unlisten() {
    final bound = _bound;
    _bound = null;
    _reprobe = null;
    bound?.removeListener(_onState);
  }
}
