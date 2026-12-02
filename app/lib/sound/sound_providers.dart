import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'session_sound.dart';

part 'sound_providers.g.dart';

/// The app-level, kept-alive home of the desktop session-sound service
/// (issue #469): the root binds the live [SessionSoundService] at boot
/// (its toggle reads the live settings on every event), re-aims it at the
/// shared event source on every (re)seed, and never holds the service in a
/// field — [ref.onDispose] detaches it when the kept-alive provider goes
/// away (the container tearing down at app exit).
///
/// **Replaces the hand-rolled sound threading**: the service is no longer a
/// root field created in the boot and detached in the dispose; it is the
/// provider's state, bound through [SessionSound.bind].
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `sessionSoundProvider.overrideWithValue(service)` — an override value is
/// not disposed by the container, so a test-owned fake keeps its own manual
/// `detach`.
@Riverpod(keepAlive: true)
class SessionSound extends _$SessionSound {
  SessionSoundService? _service;

  /// The live service, or `null` until the root binds one. Mirrors the
  /// provider's state (kept in sync by [bind]); read through it when the
  /// consumer already holds the notifier.
  SessionSoundService? get service => _service;

  @override
  SessionSoundService? build() {
    // Structural disposal: detach the live service when the kept-alive
    // provider goes away (the container tears down at app exit).
    ref.onDispose(() {
      unawaited(_service?.detach());
      _service = null;
    });
    return null;
  }

  /// Attaches [service] (a re-bind of the same instance is a no-op),
  /// detaching the previous one first. Called by the root at boot.
  void bind(SessionSoundService? service) {
    if (identical(_service, service)) return;
    unawaited(_service?.detach());
    _service = service;
    state = service;
  }
}
