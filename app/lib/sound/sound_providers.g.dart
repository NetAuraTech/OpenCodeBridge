// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sound_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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

@ProviderFor(SessionSound)
final sessionSoundProvider = SessionSoundProvider._();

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
final class SessionSoundProvider
    extends $NotifierProvider<SessionSound, SessionSoundService?> {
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
  SessionSoundProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sessionSoundProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sessionSoundHash();

  @$internal
  @override
  SessionSound create() => SessionSound();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(SessionSoundService? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<SessionSoundService?>(value),
    );
  }
}

String _$sessionSoundHash() => r'2bfaaa057601e59cca6ba437442732560ebe0879';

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

abstract class _$SessionSound extends $Notifier<SessionSoundService?> {
  SessionSoundService? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<SessionSoundService?, SessionSoundService?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<SessionSoundService?, SessionSoundService?>,
              SessionSoundService?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
