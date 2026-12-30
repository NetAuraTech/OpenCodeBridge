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

/// The Orbs tab's Image presets section state (spec #846, issues #865 and
/// #866): the fetched presets — the section renders each row's name, its
/// composition summary and its references from them — the load flag, and
/// the last error. **Tab-scoped** (auto-disposed) like the tab's other
/// state: the tab keeps it alive with a no-op listen (the
/// [orbCreationProvider] pattern) and kicks the load off on its mount, its
/// re-entry re-bind, and its refresh; the section widget renders it through
/// `ref.watch`. The plain [OrbsRepository] is read through the app-level
/// [orbsProvider] — the same bridge API the agent's `orb_presets` tool
/// writes from (the UI and the tool are clients of one boundary). **The
/// CRUD (#866)**: the section's create/edit/delete flows run through this
/// notifier's mutations — the tier reloads on success, and the named
/// refusals (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
/// `preset_not_found`) surface as their snackbar message; the wizard
/// (#868–#871) builds on the same state.

@ProviderFor(OrbPresets)
final orbPresetsProvider = OrbPresetsProvider._();

/// The Orbs tab's Image presets section state (spec #846, issues #865 and
/// #866): the fetched presets — the section renders each row's name, its
/// composition summary and its references from them — the load flag, and
/// the last error. **Tab-scoped** (auto-disposed) like the tab's other
/// state: the tab keeps it alive with a no-op listen (the
/// [orbCreationProvider] pattern) and kicks the load off on its mount, its
/// re-entry re-bind, and its refresh; the section widget renders it through
/// `ref.watch`. The plain [OrbsRepository] is read through the app-level
/// [orbsProvider] — the same bridge API the agent's `orb_presets` tool
/// writes from (the UI and the tool are clients of one boundary). **The
/// CRUD (#866)**: the section's create/edit/delete flows run through this
/// notifier's mutations — the tier reloads on success, and the named
/// refusals (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
/// `preset_not_found`) surface as their snackbar message; the wizard
/// (#868–#871) builds on the same state.
final class OrbPresetsProvider
    extends $NotifierProvider<OrbPresets, OrbPresetsState> {
  /// The Orbs tab's Image presets section state (spec #846, issues #865 and
  /// #866): the fetched presets — the section renders each row's name, its
  /// composition summary and its references from them — the load flag, and
  /// the last error. **Tab-scoped** (auto-disposed) like the tab's other
  /// state: the tab keeps it alive with a no-op listen (the
  /// [orbCreationProvider] pattern) and kicks the load off on its mount, its
  /// re-entry re-bind, and its refresh; the section widget renders it through
  /// `ref.watch`. The plain [OrbsRepository] is read through the app-level
  /// [orbsProvider] — the same bridge API the agent's `orb_presets` tool
  /// writes from (the UI and the tool are clients of one boundary). **The
  /// CRUD (#866)**: the section's create/edit/delete flows run through this
  /// notifier's mutations — the tier reloads on success, and the named
  /// refusals (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
  /// `preset_not_found`) surface as their snackbar message; the wizard
  /// (#868–#871) builds on the same state.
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

String _$orbPresetsHash() => r'b3f96ae50895e66512fd0c27731ae937e8cc0c24';

/// The Orbs tab's Image presets section state (spec #846, issues #865 and
/// #866): the fetched presets — the section renders each row's name, its
/// composition summary and its references from them — the load flag, and
/// the last error. **Tab-scoped** (auto-disposed) like the tab's other
/// state: the tab keeps it alive with a no-op listen (the
/// [orbCreationProvider] pattern) and kicks the load off on its mount, its
/// re-entry re-bind, and its refresh; the section widget renders it through
/// `ref.watch`. The plain [OrbsRepository] is read through the app-level
/// [orbsProvider] — the same bridge API the agent's `orb_presets` tool
/// writes from (the UI and the tool are clients of one boundary). **The
/// CRUD (#866)**: the section's create/edit/delete flows run through this
/// notifier's mutations — the tier reloads on success, and the named
/// refusals (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
/// `preset_not_found`) surface as their snackbar message; the wizard
/// (#868–#871) builds on the same state.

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

/// The Orbs tab's **invitation section** state (spec #846, issue #872): the
/// projects **without** an image default — the invitation names exactly
/// those (a project with a default is not listed; when every project has
/// one the section hides) — plus the fold state. **Persistent by
/// construction**: no dismiss button, no snooze, no "seen" flag anywhere —
/// the section's presence follows the data, so it re-appears whenever a
/// project lacks a default (the human dismisses it by configuring a
/// default, not by dismissing the section); the fold hides the rows, never
/// the section. **Tab-scoped** (auto-disposed) like the tab's other state:
/// the tab keeps it alive with a no-op listen and kicks the load off on its
/// mount, its re-entry re-bind, and its refresh; the section widget renders
/// it through `ref.watch`.
///
/// The read: the projects the sessions API lists (the same source the
/// create wizard's picker reads), then one image-default fetch per project —
/// the #855 store's client-side read answers the stored preset name or
/// `null`, and the absence **is** the invitation state. The project lists
/// are small checkouts, so the per-project reads are the faithful reading
/// of "a project without a default is one whose default preset name is
/// null/unset".

@ProviderFor(OrbInvitation)
final orbInvitationProvider = OrbInvitationProvider._();

/// The Orbs tab's **invitation section** state (spec #846, issue #872): the
/// projects **without** an image default — the invitation names exactly
/// those (a project with a default is not listed; when every project has
/// one the section hides) — plus the fold state. **Persistent by
/// construction**: no dismiss button, no snooze, no "seen" flag anywhere —
/// the section's presence follows the data, so it re-appears whenever a
/// project lacks a default (the human dismisses it by configuring a
/// default, not by dismissing the section); the fold hides the rows, never
/// the section. **Tab-scoped** (auto-disposed) like the tab's other state:
/// the tab keeps it alive with a no-op listen and kicks the load off on its
/// mount, its re-entry re-bind, and its refresh; the section widget renders
/// it through `ref.watch`.
///
/// The read: the projects the sessions API lists (the same source the
/// create wizard's picker reads), then one image-default fetch per project —
/// the #855 store's client-side read answers the stored preset name or
/// `null`, and the absence **is** the invitation state. The project lists
/// are small checkouts, so the per-project reads are the faithful reading
/// of "a project without a default is one whose default preset name is
/// null/unset".
final class OrbInvitationProvider
    extends $NotifierProvider<OrbInvitation, OrbInvitationState> {
  /// The Orbs tab's **invitation section** state (spec #846, issue #872): the
  /// projects **without** an image default — the invitation names exactly
  /// those (a project with a default is not listed; when every project has
  /// one the section hides) — plus the fold state. **Persistent by
  /// construction**: no dismiss button, no snooze, no "seen" flag anywhere —
  /// the section's presence follows the data, so it re-appears whenever a
  /// project lacks a default (the human dismisses it by configuring a
  /// default, not by dismissing the section); the fold hides the rows, never
  /// the section. **Tab-scoped** (auto-disposed) like the tab's other state:
  /// the tab keeps it alive with a no-op listen and kicks the load off on its
  /// mount, its re-entry re-bind, and its refresh; the section widget renders
  /// it through `ref.watch`.
  ///
  /// The read: the projects the sessions API lists (the same source the
  /// create wizard's picker reads), then one image-default fetch per project —
  /// the #855 store's client-side read answers the stored preset name or
  /// `null`, and the absence **is** the invitation state. The project lists
  /// are small checkouts, so the per-project reads are the faithful reading
  /// of "a project without a default is one whose default preset name is
  /// null/unset".
  OrbInvitationProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'orbInvitationProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$orbInvitationHash();

  @$internal
  @override
  OrbInvitation create() => OrbInvitation();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(OrbInvitationState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<OrbInvitationState>(value),
    );
  }
}

String _$orbInvitationHash() => r'0850c72c4b561dce710075a75b2301be0f148bd2';

/// The Orbs tab's **invitation section** state (spec #846, issue #872): the
/// projects **without** an image default — the invitation names exactly
/// those (a project with a default is not listed; when every project has
/// one the section hides) — plus the fold state. **Persistent by
/// construction**: no dismiss button, no snooze, no "seen" flag anywhere —
/// the section's presence follows the data, so it re-appears whenever a
/// project lacks a default (the human dismisses it by configuring a
/// default, not by dismissing the section); the fold hides the rows, never
/// the section. **Tab-scoped** (auto-disposed) like the tab's other state:
/// the tab keeps it alive with a no-op listen and kicks the load off on its
/// mount, its re-entry re-bind, and its refresh; the section widget renders
/// it through `ref.watch`.
///
/// The read: the projects the sessions API lists (the same source the
/// create wizard's picker reads), then one image-default fetch per project —
/// the #855 store's client-side read answers the stored preset name or
/// `null`, and the absence **is** the invitation state. The project lists
/// are small checkouts, so the per-project reads are the faithful reading
/// of "a project without a default is one whose default preset name is
/// null/unset".

abstract class _$OrbInvitation extends $Notifier<OrbInvitationState> {
  OrbInvitationState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<OrbInvitationState, OrbInvitationState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<OrbInvitationState, OrbInvitationState>,
              OrbInvitationState,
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

String _$orbsTabControllerHash() => r'92f35d17580ae6a476110a276231cccc86458462';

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
