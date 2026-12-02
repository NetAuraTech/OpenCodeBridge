// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the app's mode (issue #469): the
/// root's imperative boot seeds the entry when it makes (or re-makes) the
/// choice — server success, server failure, or client entry — and the
/// presentation reads it through `ref.watch(appModeProvider)` instead of
/// receiving the mode down the shell's callback chain. The mode is `null`
/// until the root seeds it: the mode choice screen is up (desktop), or the
/// spinner (client-only platforms).
///
/// **Replaces the hand-rolled mode threading**: the mode, the local bridge
/// URI, and the server error are no longer root fields passed to the shell
/// and the mode choice screen; they are the provider's state, and the
/// [ref.onDispose] drops the entry when the kept-alive provider goes away
/// (the container tearing down at app exit).
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `appModeProvider.overrideWithValue(entry)`.

@ProviderFor(AppMode)
final appModeProvider = AppModeProvider._();

/// The app-level, kept-alive home of the app's mode (issue #469): the
/// root's imperative boot seeds the entry when it makes (or re-makes) the
/// choice — server success, server failure, or client entry — and the
/// presentation reads it through `ref.watch(appModeProvider)` instead of
/// receiving the mode down the shell's callback chain. The mode is `null`
/// until the root seeds it: the mode choice screen is up (desktop), or the
/// spinner (client-only platforms).
///
/// **Replaces the hand-rolled mode threading**: the mode, the local bridge
/// URI, and the server error are no longer root fields passed to the shell
/// and the mode choice screen; they are the provider's state, and the
/// [ref.onDispose] drops the entry when the kept-alive provider goes away
/// (the container tearing down at app exit).
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `appModeProvider.overrideWithValue(entry)`.
final class AppModeProvider extends $NotifierProvider<AppMode, AppModeEntry> {
  /// The app-level, kept-alive home of the app's mode (issue #469): the
  /// root's imperative boot seeds the entry when it makes (or re-makes) the
  /// choice — server success, server failure, or client entry — and the
  /// presentation reads it through `ref.watch(appModeProvider)` instead of
  /// receiving the mode down the shell's callback chain. The mode is `null`
  /// until the root seeds it: the mode choice screen is up (desktop), or the
  /// spinner (client-only platforms).
  ///
  /// **Replaces the hand-rolled mode threading**: the mode, the local bridge
  /// URI, and the server error are no longer root fields passed to the shell
  /// and the mode choice screen; they are the provider's state, and the
  /// [ref.onDispose] drops the entry when the kept-alive provider goes away
  /// (the container tearing down at app exit).
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `appModeProvider.overrideWithValue(entry)`.
  AppModeProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'appModeProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$appModeHash();

  @$internal
  @override
  AppMode create() => AppMode();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AppModeEntry value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AppModeEntry>(value),
    );
  }
}

String _$appModeHash() => r'f68902d3d2b0b1db5e20fe554e9d8c93f88ec555';

/// The app-level, kept-alive home of the app's mode (issue #469): the
/// root's imperative boot seeds the entry when it makes (or re-makes) the
/// choice — server success, server failure, or client entry — and the
/// presentation reads it through `ref.watch(appModeProvider)` instead of
/// receiving the mode down the shell's callback chain. The mode is `null`
/// until the root seeds it: the mode choice screen is up (desktop), or the
/// spinner (client-only platforms).
///
/// **Replaces the hand-rolled mode threading**: the mode, the local bridge
/// URI, and the server error are no longer root fields passed to the shell
/// and the mode choice screen; they are the provider's state, and the
/// [ref.onDispose] drops the entry when the kept-alive provider goes away
/// (the container tearing down at app exit).
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `appModeProvider.overrideWithValue(entry)`.

abstract class _$AppMode extends $Notifier<AppModeEntry> {
  AppModeEntry build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AppModeEntry, AppModeEntry>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AppModeEntry, AppModeEntry>,
              AppModeEntry,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
