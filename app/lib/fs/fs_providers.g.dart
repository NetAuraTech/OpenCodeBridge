// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'fs_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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

@ProviderFor(Fs)
final fsProvider = FsProvider._();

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
final class FsProvider extends $NotifierProvider<Fs, FsRepository?> {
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
  FsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'fsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$fsHash();

  @$internal
  @override
  Fs create() => Fs();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(FsRepository? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<FsRepository?>(value),
    );
  }
}

String _$fsHash() => r'b5c26037dac03a8c46cecf205e7c3f2bda153a58';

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

abstract class _$Fs extends $Notifier<FsRepository?> {
  FsRepository? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<FsRepository?, FsRepository?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<FsRepository?, FsRepository?>,
              FsRepository?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
