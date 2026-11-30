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
/// stream) lives for the app's life, **seeded by the app root** once there is
/// a bridge to point at — the root's imperative boot builds the repository at
/// the current base URI and Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [DockerRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `dockerProvider.overrideWithValue(fake)`.

@ProviderFor(Docker)
final dockerProvider = DockerProvider._();

/// The app-level, kept-alive home of the bridge's docker data layer
/// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
/// the start/stop/restart actions, the compose projects, and the live log
/// stream) lives for the app's life, **seeded by the app root** once there is
/// a bridge to point at — the root's imperative boot builds the repository at
/// the current base URI and Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [DockerRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `dockerProvider.overrideWithValue(fake)`.
final class DockerProvider
    extends $NotifierProvider<Docker, DockerRepository?> {
  /// The app-level, kept-alive home of the bridge's docker data layer
  /// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
  /// the start/stop/restart actions, the compose projects, and the live log
  /// stream) lives for the app's life, **seeded by the app root** once there is
  /// a bridge to point at — the root's imperative boot builds the repository at
  /// the current base URI and Access header provider, and hands it in here.
  ///
  /// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
  /// repository is no longer a field passed down the shell's callback chain; it
  /// is the provider's state, and the tab's presentation reads it through
  /// `ref.watch(dockerProvider)`. `null` until the root seeds it (no bridge, or
  /// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
  /// kept-alive provider goes away (the container tearing down at app exit) —
  /// the [DockerRepository] holds no resources of its own, so there is no
  /// teardown to perform.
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

String _$dockerHash() => r'bbc26cdf8922886529d72a7b3152491bcebfd52f';

/// The app-level, kept-alive home of the bridge's docker data layer
/// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
/// the start/stop/restart actions, the compose projects, and the live log
/// stream) lives for the app's life, **seeded by the app root** once there is
/// a bridge to point at — the root's imperative boot builds the repository at
/// the current base URI and Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [DockerRepository] holds no resources of its own, so there is no
/// teardown to perform.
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
    r'e6c6987470203be343ebfb4f51e0c67145c0911a';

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
