// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'access_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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

@ProviderFor(AccessSession)
final accessSessionProvider = AccessSessionProvider._();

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
final class AccessSessionProvider
    extends $NotifierProvider<AccessSession, AccessService?> {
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
  AccessSessionProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'accessSessionProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$accessSessionHash();

  @$internal
  @override
  AccessSession create() => AccessSession();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AccessService? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AccessService?>(value),
    );
  }
}

String _$accessSessionHash() => r'd5fa249fc586ffeea6deba2e3277ef6815e5783c';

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

abstract class _$AccessSession extends $Notifier<AccessService?> {
  AccessService? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AccessService?, AccessService?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AccessService?, AccessService?>,
              AccessService?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
