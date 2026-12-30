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
/// orphan cleanup, and the image rebuild) lives for the app's life, **built
/// here from the shared base** (issue #708): [build] watches
/// [bridgeBaseProvider] and constructs the repository at the current base —
/// the domain provider is the only place that knows how the repository is
/// built and how long it lives (ADR-0011), and the root writes the single base
/// value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base. The
/// [OrbsRepository] holds no resources of its own, so there is no teardown to
/// perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `orbsProvider.overrideWithValue(fake)`.

@ProviderFor(Orbs)
final orbsProvider = OrbsProvider._();

/// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
/// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
/// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
/// orphan cleanup, and the image rebuild) lives for the app's life, **built
/// here from the shared base** (issue #708): [build] watches
/// [bridgeBaseProvider] and constructs the repository at the current base —
/// the domain provider is the only place that knows how the repository is
/// built and how long it lives (ADR-0011), and the root writes the single base
/// value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base. The
/// [OrbsRepository] holds no resources of its own, so there is no teardown to
/// perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `orbsProvider.overrideWithValue(fake)`.
final class OrbsProvider extends $NotifierProvider<Orbs, OrbsRepository?> {
  /// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
  /// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
  /// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
  /// orphan cleanup, and the image rebuild) lives for the app's life, **built
  /// here from the shared base** (issue #708): [build] watches
  /// [bridgeBaseProvider] and constructs the repository at the current base —
  /// the domain provider is the only place that knows how the repository is
  /// built and how long it lives (ADR-0011), and the root writes the single base
  /// value per (re-)entry instead of seeding a repository here.
  ///
  /// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
  /// repository is no longer a field passed down the shell's callback chain; it
  /// is the provider's state, and the tab's presentation reads it through
  /// `ref.watch(orbsProvider)`. `null` while no base is bound (no bridge, or
  /// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
  /// the fresh base, so a consumer never points at a stale base. The
  /// [OrbsRepository] holds no resources of its own, so there is no teardown to
  /// perform.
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

String _$orbsHash() => r'357ec75e052694c5dd57149efbad07ae17c0ae7a';

/// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
/// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
/// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
/// orphan cleanup, and the image rebuild) lives for the app's life, **built
/// here from the shared base** (issue #708): [build] watches
/// [bridgeBaseProvider] and constructs the repository at the current base —
/// the domain provider is the only place that knows how the repository is
/// built and how long it lives (ADR-0011), and the root writes the single base
/// value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base. The
/// [OrbsRepository] holds no resources of its own, so there is no teardown to
/// perform.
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

/// The Orbs tab's Image presets section state (spec #846, issue #865): the
/// fetched presets — the section renders each row's name and its composition
/// summary from them — the load flag, and the last error. **Tab-scoped**
/// (auto-disposed) like the tab's other state: the tab keeps it alive with a
/// no-op listen (the [orbCreationProvider] pattern) and kicks the load off on
/// its mount, its re-entry re-bind, and its refresh; the section widget
/// renders it through `ref.watch`. The plain [OrbsRepository] is read through
/// the app-level [orbsProvider] — the same bridge API the agent's
/// `orb_presets` tool lists from (the UI and the tool are clients of one
/// boundary). The create/edit/delete flows (#866) and the wizard (#868–#871)
/// build on this same state; this ticket is the list.

@ProviderFor(OrbPresets)
final orbPresetsProvider = OrbPresetsProvider._();

/// The Orbs tab's Image presets section state (spec #846, issue #865): the
/// fetched presets — the section renders each row's name and its composition
/// summary from them — the load flag, and the last error. **Tab-scoped**
/// (auto-disposed) like the tab's other state: the tab keeps it alive with a
/// no-op listen (the [orbCreationProvider] pattern) and kicks the load off on
/// its mount, its re-entry re-bind, and its refresh; the section widget
/// renders it through `ref.watch`. The plain [OrbsRepository] is read through
/// the app-level [orbsProvider] — the same bridge API the agent's
/// `orb_presets` tool lists from (the UI and the tool are clients of one
/// boundary). The create/edit/delete flows (#866) and the wizard (#868–#871)
/// build on this same state; this ticket is the list.
final class OrbPresetsProvider
    extends $NotifierProvider<OrbPresets, OrbPresetsState> {
  /// The Orbs tab's Image presets section state (spec #846, issue #865): the
  /// fetched presets — the section renders each row's name and its composition
  /// summary from them — the load flag, and the last error. **Tab-scoped**
  /// (auto-disposed) like the tab's other state: the tab keeps it alive with a
  /// no-op listen (the [orbCreationProvider] pattern) and kicks the load off on
  /// its mount, its re-entry re-bind, and its refresh; the section widget
  /// renders it through `ref.watch`. The plain [OrbsRepository] is read through
  /// the app-level [orbsProvider] — the same bridge API the agent's
  /// `orb_presets` tool lists from (the UI and the tool are clients of one
  /// boundary). The create/edit/delete flows (#866) and the wizard (#868–#871)
  /// build on this same state; this ticket is the list.
  OrbPresetsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'orbPresetsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$orbPresetsHash();

  @$internal
  @override
  OrbPresets create() => OrbPresets();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(OrbPresetsState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<OrbPresetsState>(value),
    );
  }
}

String _$orbPresetsHash() => r'3a062e22f53a4bc5b45e6ef178116eeb8d95012f';

/// The Orbs tab's Image presets section state (spec #846, issue #865): the
/// fetched presets — the section renders each row's name and its composition
/// summary from them — the load flag, and the last error. **Tab-scoped**
/// (auto-disposed) like the tab's other state: the tab keeps it alive with a
/// no-op listen (the [orbCreationProvider] pattern) and kicks the load off on
/// its mount, its re-entry re-bind, and its refresh; the section widget
/// renders it through `ref.watch`. The plain [OrbsRepository] is read through
/// the app-level [orbsProvider] — the same bridge API the agent's
/// `orb_presets` tool lists from (the UI and the tool are clients of one
/// boundary). The create/edit/delete flows (#866) and the wizard (#868–#871)
/// build on this same state; this ticket is the list.

abstract class _$OrbPresets extends $Notifier<OrbPresetsState> {
  OrbPresetsState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<OrbPresetsState, OrbPresetsState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<OrbPresetsState, OrbPresetsState>,
              OrbPresetsState,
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
