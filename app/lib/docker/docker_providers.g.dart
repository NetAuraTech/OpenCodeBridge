// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'docker_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the bridge's docker data layer
/// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
/// the start/stop/restart actions, the compose projects, and the live log
/// stream) lives for the app's life, **built here from the shared base**
/// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
/// repository at the current base — the domain provider is the only place
/// that knows how the repository is built and how long it lives (ADR-0011),
/// and the root writes the single base value per (re-)entry instead of
/// seeding a repository here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `dockerProvider.overrideWithValue(fake)`.

@ProviderFor(Docker)
final dockerProvider = DockerProvider._();

/// The app-level, kept-alive home of the bridge's docker data layer
/// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
/// the start/stop/restart actions, the compose projects, and the live log
/// stream) lives for the app's life, **built here from the shared base**
/// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
/// repository at the current base — the domain provider is the only place
/// that knows how the repository is built and how long it lives (ADR-0011),
/// and the root writes the single base value per (re-)entry instead of
/// seeding a repository here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `dockerProvider.overrideWithValue(fake)`.
final class DockerProvider
    extends $NotifierProvider<Docker, DockerRepository?> {
  /// The app-level, kept-alive home of the bridge's docker data layer
  /// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
  /// the start/stop/restart actions, the compose projects, and the live log
  /// stream) lives for the app's life, **built here from the shared base**
  /// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
  /// repository at the current base — the domain provider is the only place
  /// that knows how the repository is built and how long it lives (ADR-0011),
  /// and the root writes the single base value per (re-)entry instead of
  /// seeding a repository here.
  ///
  /// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
  /// repository is no longer a field passed down the shell's callback chain; it
  /// is the provider's state, and the tab's presentation reads it through
  /// `ref.watch(dockerProvider)`. `null` while no base is bound (no bridge, or
  /// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
  /// the fresh base, so a consumer never points at a stale base.
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `dockerProvider.overrideWithValue(fake)`.
  DockerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'dockerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$dockerHash();

  @$internal
  @override
  Docker create() => Docker();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(DockerRepository? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<DockerRepository?>(value),
    );
  }
}

String _$dockerHash() => r'2d7dc3e07f5fbd093bb897665b5269886ea63472';

/// The app-level, kept-alive home of the bridge's docker data layer
/// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
/// the start/stop/restart actions, the compose projects, and the live log
/// stream) lives for the app's life, **built here from the shared base**
/// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
/// repository at the current base — the domain provider is the only place
/// that knows how the repository is built and how long it lives (ADR-0011),
/// and the root writes the single base value per (re-)entry instead of
/// seeding a repository here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `dockerProvider.overrideWithValue(fake)`.

abstract class _$Docker extends $Notifier<DockerRepository?> {
  DockerRepository? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<DockerRepository?, DockerRepository?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<DockerRepository?, DockerRepository?>,
              DockerRepository?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The Docker tab's per-tab state (ADR-0011, tab scope): the fetched container
/// rows and the compose projects — the data the list and the compose section
/// render — plus each load's in-flight / last-error flags. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's
/// state lives at the scope that owns it instead of on a `State` object that
/// the `IndexedStack`'s keep-alive behaviour would never dispose. The hand-
/// rolled `_rows` / `_composeProjects` / `_loading` / `_error` /
/// `_composeLoading` / `_composeError` fields are replaced by this provider.
///
/// The plain [DockerRepository] is read through the app-level [dockerProvider];
/// this notifier only owns the tab's data state and the loads that populate it
/// (the pull-to-refresh and the detail's re-fetch both drive [refreshAll]).

@ProviderFor(DockerTabController)
final dockerTabControllerProvider = DockerTabControllerProvider._();

/// The Docker tab's per-tab state (ADR-0011, tab scope): the fetched container
/// rows and the compose projects — the data the list and the compose section
/// render — plus each load's in-flight / last-error flags. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's
/// state lives at the scope that owns it instead of on a `State` object that
/// the `IndexedStack`'s keep-alive behaviour would never dispose. The hand-
/// rolled `_rows` / `_composeProjects` / `_loading` / `_error` /
/// `_composeLoading` / `_composeError` fields are replaced by this provider.
///
/// The plain [DockerRepository] is read through the app-level [dockerProvider];
/// this notifier only owns the tab's data state and the loads that populate it
/// (the pull-to-refresh and the detail's re-fetch both drive [refreshAll]).
final class DockerTabControllerProvider
    extends $NotifierProvider<DockerTabController, DockerTabState> {
  /// The Docker tab's per-tab state (ADR-0011, tab scope): the fetched container
  /// rows and the compose projects — the data the list and the compose section
  /// render — plus each load's in-flight / last-error flags. It is **tab-scoped**
  /// (auto-disposed when the tab's provider scope goes away), so the tab's
  /// state lives at the scope that owns it instead of on a `State` object that
  /// the `IndexedStack`'s keep-alive behaviour would never dispose. The hand-
  /// rolled `_rows` / `_composeProjects` / `_loading` / `_error` /
  /// `_composeLoading` / `_composeError` fields are replaced by this provider.
  ///
  /// The plain [DockerRepository] is read through the app-level [dockerProvider];
  /// this notifier only owns the tab's data state and the loads that populate it
  /// (the pull-to-refresh and the detail's re-fetch both drive [refreshAll]).
  DockerTabControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'dockerTabControllerProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$dockerTabControllerHash();

  @$internal
  @override
  DockerTabController create() => DockerTabController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(DockerTabState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<DockerTabState>(value),
    );
  }
}

String _$dockerTabControllerHash() =>
    r'1965846305bbbd533510152d9c533e062b7c5096';

/// The Docker tab's per-tab state (ADR-0011, tab scope): the fetched container
/// rows and the compose projects — the data the list and the compose section
/// render — plus each load's in-flight / last-error flags. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's
/// state lives at the scope that owns it instead of on a `State` object that
/// the `IndexedStack`'s keep-alive behaviour would never dispose. The hand-
/// rolled `_rows` / `_composeProjects` / `_loading` / `_error` /
/// `_composeLoading` / `_composeError` fields are replaced by this provider.
///
/// The plain [DockerRepository] is read through the app-level [dockerProvider];
/// this notifier only owns the tab's data state and the loads that populate it
/// (the pull-to-refresh and the detail's re-fetch both drive [refreshAll]).

abstract class _$DockerTabController extends $Notifier<DockerTabState> {
  DockerTabState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<DockerTabState, DockerTabState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<DockerTabState, DockerTabState>,
              DockerTabState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
