// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'fs_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the bridge's filesystem data layer
/// (issue #54, ADR-0011): the plain [FsRepository] (the "New project"
/// file-picker API) lives for the app's life, **built here from the shared
/// base** (issue #708): [build] watches [bridgeBaseProvider] and constructs
/// the repository at the current base — the domain provider is the only place
/// that knows how the repository is built and how long it lives (ADR-0011),
/// and the root writes the single base value per (re-)entry instead of
/// seeding a repository here.
///
/// **Replaces the hand-rolled filesystem threading** (ADR-0011): the picker's
/// filesystem is no longer a field passed down the callback chain; it is the
/// provider's state, and the consumers read it through
/// `ref.watch(fsProvider)`. `null` while no base is bound (no bridge, or a
/// re-entry that has not pointed at a new one yet); a re-entry's new base
/// rebuilds the repository at the fresh base, so a consumer never points at a
/// stale base. The [FsRepository] holds no resources of its own, so there is
/// no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `fsProvider.overrideWithValue(fake)`.

@ProviderFor(Fs)
final fsProvider = FsProvider._();

/// The app-level, kept-alive home of the bridge's filesystem data layer
/// (issue #54, ADR-0011): the plain [FsRepository] (the "New project"
/// file-picker API) lives for the app's life, **built here from the shared
/// base** (issue #708): [build] watches [bridgeBaseProvider] and constructs
/// the repository at the current base — the domain provider is the only place
/// that knows how the repository is built and how long it lives (ADR-0011),
/// and the root writes the single base value per (re-)entry instead of
/// seeding a repository here.
///
/// **Replaces the hand-rolled filesystem threading** (ADR-0011): the picker's
/// filesystem is no longer a field passed down the callback chain; it is the
/// provider's state, and the consumers read it through
/// `ref.watch(fsProvider)`. `null` while no base is bound (no bridge, or a
/// re-entry that has not pointed at a new one yet); a re-entry's new base
/// rebuilds the repository at the fresh base, so a consumer never points at a
/// stale base. The [FsRepository] holds no resources of its own, so there is
/// no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `fsProvider.overrideWithValue(fake)`.
final class FsProvider extends $NotifierProvider<Fs, FsRepository?> {
  /// The app-level, kept-alive home of the bridge's filesystem data layer
  /// (issue #54, ADR-0011): the plain [FsRepository] (the "New project"
  /// file-picker API) lives for the app's life, **built here from the shared
  /// base** (issue #708): [build] watches [bridgeBaseProvider] and constructs
  /// the repository at the current base — the domain provider is the only place
  /// that knows how the repository is built and how long it lives (ADR-0011),
  /// and the root writes the single base value per (re-)entry instead of
  /// seeding a repository here.
  ///
  /// **Replaces the hand-rolled filesystem threading** (ADR-0011): the picker's
  /// filesystem is no longer a field passed down the callback chain; it is the
  /// provider's state, and the consumers read it through
  /// `ref.watch(fsProvider)`. `null` while no base is bound (no bridge, or a
  /// re-entry that has not pointed at a new one yet); a re-entry's new base
  /// rebuilds the repository at the fresh base, so a consumer never points at a
  /// stale base. The [FsRepository] holds no resources of its own, so there is
  /// no teardown to perform.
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

String _$fsHash() => r'f98019f13aad5cc50db66c8e595f3dd2aab9e785';

/// The app-level, kept-alive home of the bridge's filesystem data layer
/// (issue #54, ADR-0011): the plain [FsRepository] (the "New project"
/// file-picker API) lives for the app's life, **built here from the shared
/// base** (issue #708): [build] watches [bridgeBaseProvider] and constructs
/// the repository at the current base — the domain provider is the only place
/// that knows how the repository is built and how long it lives (ADR-0011),
/// and the root writes the single base value per (re-)entry instead of
/// seeding a repository here.
///
/// **Replaces the hand-rolled filesystem threading** (ADR-0011): the picker's
/// filesystem is no longer a field passed down the callback chain; it is the
/// provider's state, and the consumers read it through
/// `ref.watch(fsProvider)`. `null` while no base is bound (no bridge, or a
/// re-entry that has not pointed at a new one yet); a re-entry's new base
/// rebuilds the repository at the fresh base, so a consumer never points at a
/// stale base. The [FsRepository] holds no resources of its own, so there is
/// no teardown to perform.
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
