// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sessions_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The app-level, kept-alive home of the bridge's sessions data layer
/// (issue #467, ADR-0011): the plain [SessionsRepository] (the home list, the
/// per-session detail, the create/move/delete/archive/pin actions) lives for
/// the app's life, **built here from the shared base** (issue #708): [build]
/// watches [bridgeBaseProvider] and constructs the repository at the current
/// base — the domain provider is the only place that knows how the repository
/// is built and how long it lives (ADR-0011), and the root writes the single
/// base value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled sessions threading** (ADR-0011): the Sessions
/// tab's repository is no longer a field passed down the shell's callback
/// chain; it is the provider's state, and the tab's presentation reads it
/// through `ref.watch(sessionsProvider)`. `null` while no base is bound (no
/// bridge, or the tunnel URL cleared); a re-entry's new base rebuilds the
/// repository at the fresh base, so a consumer never points at a stale base.
/// The [SessionsRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `sessionsProvider.overrideWithValue(fake)`.

@ProviderFor(Sessions)
final sessionsProvider = SessionsProvider._();

/// The app-level, kept-alive home of the bridge's sessions data layer
/// (issue #467, ADR-0011): the plain [SessionsRepository] (the home list, the
/// per-session detail, the create/move/delete/archive/pin actions) lives for
/// the app's life, **built here from the shared base** (issue #708): [build]
/// watches [bridgeBaseProvider] and constructs the repository at the current
/// base — the domain provider is the only place that knows how the repository
/// is built and how long it lives (ADR-0011), and the root writes the single
/// base value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled sessions threading** (ADR-0011): the Sessions
/// tab's repository is no longer a field passed down the shell's callback
/// chain; it is the provider's state, and the tab's presentation reads it
/// through `ref.watch(sessionsProvider)`. `null` while no base is bound (no
/// bridge, or the tunnel URL cleared); a re-entry's new base rebuilds the
/// repository at the fresh base, so a consumer never points at a stale base.
/// The [SessionsRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `sessionsProvider.overrideWithValue(fake)`.
final class SessionsProvider
    extends $NotifierProvider<Sessions, SessionsRepository?> {
  /// The app-level, kept-alive home of the bridge's sessions data layer
  /// (issue #467, ADR-0011): the plain [SessionsRepository] (the home list, the
  /// per-session detail, the create/move/delete/archive/pin actions) lives for
  /// the app's life, **built here from the shared base** (issue #708): [build]
  /// watches [bridgeBaseProvider] and constructs the repository at the current
  /// base — the domain provider is the only place that knows how the repository
  /// is built and how long it lives (ADR-0011), and the root writes the single
  /// base value per (re-)entry instead of seeding a repository here.
  ///
  /// **Replaces the hand-rolled sessions threading** (ADR-0011): the Sessions
  /// tab's repository is no longer a field passed down the shell's callback
  /// chain; it is the provider's state, and the tab's presentation reads it
  /// through `ref.watch(sessionsProvider)`. `null` while no base is bound (no
  /// bridge, or the tunnel URL cleared); a re-entry's new base rebuilds the
  /// repository at the fresh base, so a consumer never points at a stale base.
  /// The [SessionsRepository] holds no resources of its own, so there is no
  /// teardown to perform.
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `sessionsProvider.overrideWithValue(fake)`.
  SessionsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sessionsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sessionsHash();

  @$internal
  @override
  Sessions create() => Sessions();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(SessionsRepository? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<SessionsRepository?>(value),
    );
  }
}

String _$sessionsHash() => r'702591499c1d4f7f7599253d36fdef1fa29dbed6';

/// The app-level, kept-alive home of the bridge's sessions data layer
/// (issue #467, ADR-0011): the plain [SessionsRepository] (the home list, the
/// per-session detail, the create/move/delete/archive/pin actions) lives for
/// the app's life, **built here from the shared base** (issue #708): [build]
/// watches [bridgeBaseProvider] and constructs the repository at the current
/// base — the domain provider is the only place that knows how the repository
/// is built and how long it lives (ADR-0011), and the root writes the single
/// base value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled sessions threading** (ADR-0011): the Sessions
/// tab's repository is no longer a field passed down the shell's callback
/// chain; it is the provider's state, and the tab's presentation reads it
/// through `ref.watch(sessionsProvider)`. `null` while no base is bound (no
/// bridge, or the tunnel URL cleared); a re-entry's new base rebuilds the
/// repository at the fresh base, so a consumer never points at a stale base.
/// The [SessionsRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `sessionsProvider.overrideWithValue(fake)`.

abstract class _$Sessions extends $Notifier<SessionsRepository?> {
  SessionsRepository? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<SessionsRepository?, SessionsRepository?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<SessionsRepository?, SessionsRepository?>,
              SessionsRepository?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The app-level, kept-alive home of the bridge's **one shared SSE event
/// source** (issue #467, ADR-0011): the single [EventsClient] (spec §8,
/// endpoint 14) lives for the app's life, **built here from the shared base**
/// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
/// source at the current base — the domain provider is the only place that
/// knows how the source is built and how long it lives (ADR-0011), and the
/// root writes the single base value per (re-)entry instead of seeding a
/// source here.
///
/// The provider owns the connection's lifetime: it connects the source it
/// built ([EventSource.connect] is idempotent) and disconnects the previous
/// one on a re-entry (the base moved, so the rebuild replaced it), so a
/// re-entry never leaves a consumer pointed at a stale connection; the
/// `ref.onDispose` disconnects the built source when the container tears down
/// at app exit. `null` while no base is bound (no bridge, or the tunnel URL
/// cleared). Every consumer — the Sessions tab, the home list, the Docker and
/// Orbs tabs, and the desktop session sounds — listens to *this* stream: one
/// SSE connection serves the whole app, never a per-tab connection.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `eventsSourceProvider.overrideWithValue(fake)`.

@ProviderFor(EventsSource)
final eventsSourceProvider = EventsSourceProvider._();

/// The app-level, kept-alive home of the bridge's **one shared SSE event
/// source** (issue #467, ADR-0011): the single [EventsClient] (spec §8,
/// endpoint 14) lives for the app's life, **built here from the shared base**
/// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
/// source at the current base — the domain provider is the only place that
/// knows how the source is built and how long it lives (ADR-0011), and the
/// root writes the single base value per (re-)entry instead of seeding a
/// source here.
///
/// The provider owns the connection's lifetime: it connects the source it
/// built ([EventSource.connect] is idempotent) and disconnects the previous
/// one on a re-entry (the base moved, so the rebuild replaced it), so a
/// re-entry never leaves a consumer pointed at a stale connection; the
/// `ref.onDispose` disconnects the built source when the container tears down
/// at app exit. `null` while no base is bound (no bridge, or the tunnel URL
/// cleared). Every consumer — the Sessions tab, the home list, the Docker and
/// Orbs tabs, and the desktop session sounds — listens to *this* stream: one
/// SSE connection serves the whole app, never a per-tab connection.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `eventsSourceProvider.overrideWithValue(fake)`.
final class EventsSourceProvider
    extends $NotifierProvider<EventsSource, EventSource?> {
  /// The app-level, kept-alive home of the bridge's **one shared SSE event
  /// source** (issue #467, ADR-0011): the single [EventsClient] (spec §8,
  /// endpoint 14) lives for the app's life, **built here from the shared base**
  /// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
  /// source at the current base — the domain provider is the only place that
  /// knows how the source is built and how long it lives (ADR-0011), and the
  /// root writes the single base value per (re-)entry instead of seeding a
  /// source here.
  ///
  /// The provider owns the connection's lifetime: it connects the source it
  /// built ([EventSource.connect] is idempotent) and disconnects the previous
  /// one on a re-entry (the base moved, so the rebuild replaced it), so a
  /// re-entry never leaves a consumer pointed at a stale connection; the
  /// `ref.onDispose` disconnects the built source when the container tears down
  /// at app exit. `null` while no base is bound (no bridge, or the tunnel URL
  /// cleared). Every consumer — the Sessions tab, the home list, the Docker and
  /// Orbs tabs, and the desktop session sounds — listens to *this* stream: one
  /// SSE connection serves the whole app, never a per-tab connection.
  ///
  /// A test's constructor-injection fake maps one-to-one onto an override:
  /// `eventsSourceProvider.overrideWithValue(fake)`.
  EventsSourceProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'eventsSourceProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$eventsSourceHash();

  @$internal
  @override
  EventsSource create() => EventsSource();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(EventSource? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<EventSource?>(value),
    );
  }
}

String _$eventsSourceHash() => r'83f5f683babcb307182dc72f1734c3f711241785';

/// The app-level, kept-alive home of the bridge's **one shared SSE event
/// source** (issue #467, ADR-0011): the single [EventsClient] (spec §8,
/// endpoint 14) lives for the app's life, **built here from the shared base**
/// (issue #708): [build] watches [bridgeBaseProvider] and constructs the
/// source at the current base — the domain provider is the only place that
/// knows how the source is built and how long it lives (ADR-0011), and the
/// root writes the single base value per (re-)entry instead of seeding a
/// source here.
///
/// The provider owns the connection's lifetime: it connects the source it
/// built ([EventSource.connect] is idempotent) and disconnects the previous
/// one on a re-entry (the base moved, so the rebuild replaced it), so a
/// re-entry never leaves a consumer pointed at a stale connection; the
/// `ref.onDispose` disconnects the built source when the container tears down
/// at app exit. `null` while no base is bound (no bridge, or the tunnel URL
/// cleared). Every consumer — the Sessions tab, the home list, the Docker and
/// Orbs tabs, and the desktop session sounds — listens to *this* stream: one
/// SSE connection serves the whole app, never a per-tab connection.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `eventsSourceProvider.overrideWithValue(fake)`.

abstract class _$EventsSource extends $Notifier<EventSource?> {
  EventSource? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<EventSource?, EventSource?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<EventSource?, EventSource?>,
              EventSource?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The Sessions tab's per-tab state (ADR-0011, tab scope): the list's load
/// lifecycle (the rows themselves live in the tab's [HomeListState] module,
/// not here), each load's / action's in-flight flags and last error, and the
/// decorative side-facts the rows read against (the orb records for the chips,
/// the AFK project list). It is **tab-scoped** (auto-disposed when the tab's
/// provider scope goes away), so the tab's state lives at the scope that owns
/// it instead of on a `State` object that the `IndexedStack`'s keep-alive
/// behaviour would never dispose.
///
/// The bridge's sessions repository is read through the app-level
/// [sessionsProvider]; this notifier owns the tab's data state and the
/// loads/actions that populate and mutate it. The app root binds the app-level
/// AFK context (mode, change callback, git-identity reader) once through
/// [bindAfk]; the tab's presentation reads everything else through
/// `ref.watch(sessionsTabControllerProvider)` and the controller's [list].

@ProviderFor(SessionsTabController)
final sessionsTabControllerProvider = SessionsTabControllerProvider._();

/// The Sessions tab's per-tab state (ADR-0011, tab scope): the list's load
/// lifecycle (the rows themselves live in the tab's [HomeListState] module,
/// not here), each load's / action's in-flight flags and last error, and the
/// decorative side-facts the rows read against (the orb records for the chips,
/// the AFK project list). It is **tab-scoped** (auto-disposed when the tab's
/// provider scope goes away), so the tab's state lives at the scope that owns
/// it instead of on a `State` object that the `IndexedStack`'s keep-alive
/// behaviour would never dispose.
///
/// The bridge's sessions repository is read through the app-level
/// [sessionsProvider]; this notifier owns the tab's data state and the
/// loads/actions that populate and mutate it. The app root binds the app-level
/// AFK context (mode, change callback, git-identity reader) once through
/// [bindAfk]; the tab's presentation reads everything else through
/// `ref.watch(sessionsTabControllerProvider)` and the controller's [list].
final class SessionsTabControllerProvider
    extends $NotifierProvider<SessionsTabController, SessionsTabState> {
  /// The Sessions tab's per-tab state (ADR-0011, tab scope): the list's load
  /// lifecycle (the rows themselves live in the tab's [HomeListState] module,
  /// not here), each load's / action's in-flight flags and last error, and the
  /// decorative side-facts the rows read against (the orb records for the chips,
  /// the AFK project list). It is **tab-scoped** (auto-disposed when the tab's
  /// provider scope goes away), so the tab's state lives at the scope that owns
  /// it instead of on a `State` object that the `IndexedStack`'s keep-alive
  /// behaviour would never dispose.
  ///
  /// The bridge's sessions repository is read through the app-level
  /// [sessionsProvider]; this notifier owns the tab's data state and the
  /// loads/actions that populate and mutate it. The app root binds the app-level
  /// AFK context (mode, change callback, git-identity reader) once through
  /// [bindAfk]; the tab's presentation reads everything else through
  /// `ref.watch(sessionsTabControllerProvider)` and the controller's [list].
  SessionsTabControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sessionsTabControllerProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sessionsTabControllerHash();

  @$internal
  @override
  SessionsTabController create() => SessionsTabController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(SessionsTabState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<SessionsTabState>(value),
    );
  }
}

String _$sessionsTabControllerHash() =>
    r'3ef681571b5be8675d8a10d90bb4bbaf635effe6';

/// The Sessions tab's per-tab state (ADR-0011, tab scope): the list's load
/// lifecycle (the rows themselves live in the tab's [HomeListState] module,
/// not here), each load's / action's in-flight flags and last error, and the
/// decorative side-facts the rows read against (the orb records for the chips,
/// the AFK project list). It is **tab-scoped** (auto-disposed when the tab's
/// provider scope goes away), so the tab's state lives at the scope that owns
/// it instead of on a `State` object that the `IndexedStack`'s keep-alive
/// behaviour would never dispose.
///
/// The bridge's sessions repository is read through the app-level
/// [sessionsProvider]; this notifier owns the tab's data state and the
/// loads/actions that populate and mutate it. The app root binds the app-level
/// AFK context (mode, change callback, git-identity reader) once through
/// [bindAfk]; the tab's presentation reads everything else through
/// `ref.watch(sessionsTabControllerProvider)` and the controller's [list].

abstract class _$SessionsTabController extends $Notifier<SessionsTabState> {
  SessionsTabState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<SessionsTabState, SessionsTabState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<SessionsTabState, SessionsTabState>,
              SessionsTabState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
