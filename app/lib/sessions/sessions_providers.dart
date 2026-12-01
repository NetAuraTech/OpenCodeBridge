import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'events_client.dart';
import 'sessions_repository.dart';

part 'sessions_providers.g.dart';

/// The app-level, kept-alive home of the bridge's sessions data layer
/// (issue #467, ADR-0011): the plain [SessionsRepository] (the home list, the
/// per-session detail, the create/move/delete/archive/pin actions) lives for
/// the app's life, **seeded by the app root** once there is a bridge to point
/// at — the root's imperative boot builds the repository at the current base
/// URI and Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled sessions threading** (ADR-0011): the Sessions
/// tab's repository is no longer a field passed down the shell's callback
/// chain; it is the provider's state, and the tab's presentation reads it
/// through `ref.watch(sessionsProvider)`. `null` until the root seeds it (no
/// bridge, or the tunnel URL cleared); the `ref.onDispose` drops the reference
/// when the kept-alive provider goes away (the container tearing down at app
/// exit) — the [SessionsRepository] holds no resources of its own, so there is
/// no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `sessionsProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class Sessions extends _$Sessions {
  SessionsRepository? _bound;

  /// The repository, or `null` until the root seeds it.
  SessionsRepository? get repository => _bound;

  @override
  SessionsRepository? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds (or clears) the provider from the repository the app root built at
  /// the current base URI, or `null` on a re-entry (server mode, or the tunnel
  /// URL cleared). Replaces the previous binding, so a re-entry never leaves a
  /// consumer pointing at a stale base.
  void bind(SessionsRepository? repository) {
    _bound = repository;
    state = repository;
  }
}

/// The app-level, kept-alive home of the bridge's **one shared SSE event
/// source** (issue #467, ADR-0011): the single [EventsClient] (spec §8,
/// endpoint 14) lives for the app's life, **seeded by the app root** once
/// there is a bridge to point at, and every consumer — the Sessions tab, the
/// home list, the Docker and Orbs tabs, and the desktop session sounds —
/// listens to *this* stream: one SSE connection serves the whole app, never a
/// per-tab connection.
///
/// The provider owns the connection's lifetime: [bind] connects the source it
/// is handed ([EventSource.connect] is idempotent) and disconnects the
/// previous one on a re-entry (a new base), so a re-entry never leaves a
/// consumer pointed at a stale connection; the `ref.onDispose` disconnects the
/// bound source when the container tears down at app exit.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `eventsSourceProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class EventsSource extends _$EventsSource {
  EventSource? _bound;

  /// The source, or `null` until the root seeds it.
  EventSource? get source => _bound;

  @override
  EventSource? build() {
    // Structural disposal: disconnect the bound source when the kept-alive
    // provider goes away (the container tears down at app exit).
    ref.onDispose(() {
      unawaited(_bound?.disconnect());
      _bound = null;
    });
    return null;
  }

  /// Seeds (or clears) the provider from the source the app root built at the
  /// current base URI, or `null` on a re-entry (server mode, or the tunnel URL
  /// cleared). Connects the new source and disconnects the previous one, so a
  /// re-entry never leaves a consumer pointed at a stale connection; a
  /// re-bind of the identical instance is a no-op.
  void bind(EventSource? source) {
    if (_bound == source) return;
    final previous = _bound;
    _bound = source;
    state = source;
    if (previous != null) unawaited(previous.disconnect());
    if (source != null) unawaited(source.connect());
  }
}
