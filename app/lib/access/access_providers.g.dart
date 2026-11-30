// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'access_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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

@ProviderFor(AccessSession)
final accessSessionProvider = AccessSessionProvider._();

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
final class AccessSessionProvider
    extends $NotifierProvider<AccessSession, AccessService?> {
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

String _$accessSessionHash() => r'1d0521db5467dab70ef55b1bb5773dd707671663';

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
