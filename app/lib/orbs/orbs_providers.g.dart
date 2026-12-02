// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'orbs_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
/// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
/// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
/// orphan cleanup, and the image rebuild) lives for the app's life, **seeded
/// by the app root** once there is a bridge to point at — the root's
/// imperative boot builds the repository at the current base URI and Access
/// header provider, and hands it in here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [OrbsRepository] holds no resources of its own, so there is no teardown
/// to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `orbsProvider.overrideWithValue(fake)`.

@ProviderFor(Orbs)
final orbsProvider = OrbsProvider._();

/// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
/// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
/// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
/// orphan cleanup, and the image rebuild) lives for the app's life, **seeded
/// by the app root** once there is a bridge to point at — the root's
/// imperative boot builds the repository at the current base URI and Access
/// header provider, and hands it in here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [OrbsRepository] holds no resources of its own, so there is no teardown
/// to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `orbsProvider.overrideWithValue(fake)`.
final class OrbsProvider extends $NotifierProvider<Orbs, OrbsRepository?> {
  /// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
  /// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
  /// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
  /// orphan cleanup, and the image rebuild) lives for the app's life, **seeded
  /// by the app root** once there is a bridge to point at — the root's
  /// imperative boot builds the repository at the current base URI and Access
  /// header provider, and hands it in here.
  ///
  /// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
  /// repository is no longer a field passed down the shell's callback chain; it
  /// is the provider's state, and the tab's presentation reads it through
  /// `ref.watch(orbsProvider)`. `null` until the root seeds it (no bridge, or
  /// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
  /// kept-alive provider goes away (the container tearing down at app exit) —
  /// the [OrbsRepository] holds no resources of its own, so there is no teardown
  /// to perform.
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `orbsProvider.overrideWithValue(fake)`.
  OrbsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'orbsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$orbsHash();

  @$internal
  @override
  Orbs create() => Orbs();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(OrbsRepository? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<OrbsRepository?>(value),
    );
  }
}

String _$orbsHash() => r'fa0aaae3979d9bc94ff745ce8dfd34ae119eac67';

/// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
/// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
/// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
/// orphan cleanup, and the image rebuild) lives for the app's life, **seeded
/// by the app root** once there is a bridge to point at — the root's
/// imperative boot builds the repository at the current base URI and Access
/// header provider, and hands it in here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [OrbsRepository] holds no resources of its own, so there is no teardown
/// to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `orbsProvider.overrideWithValue(fake)`.

abstract class _$Orbs extends $Notifier<OrbsRepository?> {
  OrbsRepository? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<OrbsRepository?, OrbsRepository?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<OrbsRepository?, OrbsRepository?>,
              OrbsRepository?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The Orbs tab's per-tab state (ADR-0011, tab scope): the fetched orb cards
/// and the per-orb session counts — the data the grid renders — plus each
/// load's / action's in-flight flags and last error. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's state
/// lives at the scope that owns it instead of on a `State` object that the
/// `IndexedStack`'s keep-alive behaviour would never dispose. The hand-rolled
/// `_orbs` / `_sessionCounts` / `_loading` / `_error` / `_loadInFlight` /
/// `_rebuildBusy` and the per-action in-flight sets (`_stoppingIds`,
/// `_wakingIds`, `_creatingSessionIds`, `_updatingIds`, `_deletingIds`,
/// `_freshStatingIds`) are replaced by this state.
///
/// The plain [OrbsRepository] is read through the app-level [orbsProvider];
/// this notifier owns the tab's data state and the loads/actions that
/// populate and mutate it. The in-flight **creation** lives on the tab-scoped
/// autoDispose [orbCreationProvider] (the sheet renders it through
/// `ref.watch`, so the staged boot log re-renders the sheet alone, not the
/// grid behind it); this controller keeps only its bookkeeping — the
/// creation's epoch (a new wizard supersedes an in-flight one) and the
/// known-id set at POST time — so closing the sheet mid-boot lets the create
/// run to completion and reload the grid.

@ProviderFor(OrbsTabController)
final orbsTabControllerProvider = OrbsTabControllerProvider._();

/// The Orbs tab's per-tab state (ADR-0011, tab scope): the fetched orb cards
/// and the per-orb session counts — the data the grid renders — plus each
/// load's / action's in-flight flags and last error. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's state
/// lives at the scope that owns it instead of on a `State` object that the
/// `IndexedStack`'s keep-alive behaviour would never dispose. The hand-rolled
/// `_orbs` / `_sessionCounts` / `_loading` / `_error` / `_loadInFlight` /
/// `_rebuildBusy` and the per-action in-flight sets (`_stoppingIds`,
/// `_wakingIds`, `_creatingSessionIds`, `_updatingIds`, `_deletingIds`,
/// `_freshStatingIds`) are replaced by this state.
///
/// The plain [OrbsRepository] is read through the app-level [orbsProvider];
/// this notifier owns the tab's data state and the loads/actions that
/// populate and mutate it. The in-flight **creation** lives on the tab-scoped
/// autoDispose [orbCreationProvider] (the sheet renders it through
/// `ref.watch`, so the staged boot log re-renders the sheet alone, not the
/// grid behind it); this controller keeps only its bookkeeping — the
/// creation's epoch (a new wizard supersedes an in-flight one) and the
/// known-id set at POST time — so closing the sheet mid-boot lets the create
/// run to completion and reload the grid.
final class OrbsTabControllerProvider
    extends $NotifierProvider<OrbsTabController, OrbsTabState> {
  /// The Orbs tab's per-tab state (ADR-0011, tab scope): the fetched orb cards
  /// and the per-orb session counts — the data the grid renders — plus each
  /// load's / action's in-flight flags and last error. It is **tab-scoped**
  /// (auto-disposed when the tab's provider scope goes away), so the tab's state
  /// lives at the scope that owns it instead of on a `State` object that the
  /// `IndexedStack`'s keep-alive behaviour would never dispose. The hand-rolled
  /// `_orbs` / `_sessionCounts` / `_loading` / `_error` / `_loadInFlight` /
  /// `_rebuildBusy` and the per-action in-flight sets (`_stoppingIds`,
  /// `_wakingIds`, `_creatingSessionIds`, `_updatingIds`, `_deletingIds`,
  /// `_freshStatingIds`) are replaced by this state.
  ///
  /// The plain [OrbsRepository] is read through the app-level [orbsProvider];
  /// this notifier owns the tab's data state and the loads/actions that
  /// populate and mutate it. The in-flight **creation** lives on the tab-scoped
  /// autoDispose [orbCreationProvider] (the sheet renders it through
  /// `ref.watch`, so the staged boot log re-renders the sheet alone, not the
  /// grid behind it); this controller keeps only its bookkeeping — the
  /// creation's epoch (a new wizard supersedes an in-flight one) and the
  /// known-id set at POST time — so closing the sheet mid-boot lets the create
  /// run to completion and reload the grid.
  OrbsTabControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'orbsTabControllerProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$orbsTabControllerHash();

  @$internal
  @override
  OrbsTabController create() => OrbsTabController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(OrbsTabState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<OrbsTabState>(value),
    );
  }
}

String _$orbsTabControllerHash() => r'4e80afd74943214846caee4804cdc5ca3469e668';

/// The Orbs tab's per-tab state (ADR-0011, tab scope): the fetched orb cards
/// and the per-orb session counts — the data the grid renders — plus each
/// load's / action's in-flight flags and last error. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's state
/// lives at the scope that owns it instead of on a `State` object that the
/// `IndexedStack`'s keep-alive behaviour would never dispose. The hand-rolled
/// `_orbs` / `_sessionCounts` / `_loading` / `_error` / `_loadInFlight` /
/// `_rebuildBusy` and the per-action in-flight sets (`_stoppingIds`,
/// `_wakingIds`, `_creatingSessionIds`, `_updatingIds`, `_deletingIds`,
/// `_freshStatingIds`) are replaced by this state.
///
/// The plain [OrbsRepository] is read through the app-level [orbsProvider];
/// this notifier owns the tab's data state and the loads/actions that
/// populate and mutate it. The in-flight **creation** lives on the tab-scoped
/// autoDispose [orbCreationProvider] (the sheet renders it through
/// `ref.watch`, so the staged boot log re-renders the sheet alone, not the
/// grid behind it); this controller keeps only its bookkeeping — the
/// creation's epoch (a new wizard supersedes an in-flight one) and the
/// known-id set at POST time — so closing the sheet mid-boot lets the create
/// run to completion and reload the grid.

abstract class _$OrbsTabController extends $Notifier<OrbsTabState> {
  OrbsTabState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<OrbsTabState, OrbsTabState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<OrbsTabState, OrbsTabState>,
              OrbsTabState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
