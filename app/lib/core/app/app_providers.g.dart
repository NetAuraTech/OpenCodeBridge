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

/// The state of the app-owned bridge child process as the **user-facing
/// bridge-down error surface** (issue #513, ADR-0013's crash policy) sees
/// it: `null` when there is no server-mode child to go down (client mode,
/// or the child is up), or when a relaunch is in flight (the relaunch owns
/// the surface then — the spinner state), and a [BridgeDownError] when the
/// child was up and is now unreachable, or when a relaunch failed.
///
/// The root owns the state (it is the only piece that knows the launcher's
/// lifecycle and reads the connection monitor); the shell's banner reads it
/// through `ref.watch(bridgeStatusProvider)`. A test's
/// constructor-injection fake maps one-to-one onto an override:
/// `bridgeStatusProvider.overrideWithValue(error)`.

@ProviderFor(BridgeStatus)
final bridgeStatusProvider = BridgeStatusProvider._();

/// The state of the app-owned bridge child process as the **user-facing
/// bridge-down error surface** (issue #513, ADR-0013's crash policy) sees
/// it: `null` when there is no server-mode child to go down (client mode,
/// or the child is up), or when a relaunch is in flight (the relaunch owns
/// the surface then — the spinner state), and a [BridgeDownError] when the
/// child was up and is now unreachable, or when a relaunch failed.
///
/// The root owns the state (it is the only piece that knows the launcher's
/// lifecycle and reads the connection monitor); the shell's banner reads it
/// through `ref.watch(bridgeStatusProvider)`. A test's
/// constructor-injection fake maps one-to-one onto an override:
/// `bridgeStatusProvider.overrideWithValue(error)`.
final class BridgeStatusProvider
    extends $NotifierProvider<BridgeStatus, BridgeDownError?> {
  /// The state of the app-owned bridge child process as the **user-facing
  /// bridge-down error surface** (issue #513, ADR-0013's crash policy) sees
  /// it: `null` when there is no server-mode child to go down (client mode,
  /// or the child is up), or when a relaunch is in flight (the relaunch owns
  /// the surface then — the spinner state), and a [BridgeDownError] when the
  /// child was up and is now unreachable, or when a relaunch failed.
  ///
  /// The root owns the state (it is the only piece that knows the launcher's
  /// lifecycle and reads the connection monitor); the shell's banner reads it
  /// through `ref.watch(bridgeStatusProvider)`. A test's
  /// constructor-injection fake maps one-to-one onto an override:
  /// `bridgeStatusProvider.overrideWithValue(error)`.
  BridgeStatusProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'bridgeStatusProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$bridgeStatusHash();

  @$internal
  @override
  BridgeStatus create() => BridgeStatus();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(BridgeDownError? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<BridgeDownError?>(value),
    );
  }
}

String _$bridgeStatusHash() => r'1d563d8ed26ba5c9809074ae7ef5b2cc527332f0';

/// The state of the app-owned bridge child process as the **user-facing
/// bridge-down error surface** (issue #513, ADR-0013's crash policy) sees
/// it: `null` when there is no server-mode child to go down (client mode,
/// or the child is up), or when a relaunch is in flight (the relaunch owns
/// the surface then — the spinner state), and a [BridgeDownError] when the
/// child was up and is now unreachable, or when a relaunch failed.
///
/// The root owns the state (it is the only piece that knows the launcher's
/// lifecycle and reads the connection monitor); the shell's banner reads it
/// through `ref.watch(bridgeStatusProvider)`. A test's
/// constructor-injection fake maps one-to-one onto an override:
/// `bridgeStatusProvider.overrideWithValue(error)`.

abstract class _$BridgeStatus extends $Notifier<BridgeDownError?> {
  BridgeDownError? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<BridgeDownError?, BridgeDownError?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<BridgeDownError?, BridgeDownError?>,
              BridgeDownError?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The app-level, kept-alive home of the root's imperative app actions
/// (issue #469): the [AppActionsBag] the presentation reads through
/// `ref.watch(appActionsProvider)` instead of receiving the callbacks down
/// the shell's callback chain.
///
/// **Replaces the hand-rolled actions threading**: the six shell callbacks
/// are no longer constructor params passed from the root to the shell and
/// on to the Settings tab; they are the provider's state, bound once by the
/// root in its `initState` — the closures read the root's live fields at
/// call time, so the binding stays valid as those fields change underneath
/// (a re-entry, a new notifications service). The `ref.onDispose` drops the
/// bag when the kept-alive provider goes away (the container tearing down at
/// app exit).

@ProviderFor(AppActions)
final appActionsProvider = AppActionsProvider._();

/// The app-level, kept-alive home of the root's imperative app actions
/// (issue #469): the [AppActionsBag] the presentation reads through
/// `ref.watch(appActionsProvider)` instead of receiving the callbacks down
/// the shell's callback chain.
///
/// **Replaces the hand-rolled actions threading**: the six shell callbacks
/// are no longer constructor params passed from the root to the shell and
/// on to the Settings tab; they are the provider's state, bound once by the
/// root in its `initState` — the closures read the root's live fields at
/// call time, so the binding stays valid as those fields change underneath
/// (a re-entry, a new notifications service). The `ref.onDispose` drops the
/// bag when the kept-alive provider goes away (the container tearing down at
/// app exit).
final class AppActionsProvider
    extends $NotifierProvider<AppActions, AppActionsBag> {
  /// The app-level, kept-alive home of the root's imperative app actions
  /// (issue #469): the [AppActionsBag] the presentation reads through
  /// `ref.watch(appActionsProvider)` instead of receiving the callbacks down
  /// the shell's callback chain.
  ///
  /// **Replaces the hand-rolled actions threading**: the six shell callbacks
  /// are no longer constructor params passed from the root to the shell and
  /// on to the Settings tab; they are the provider's state, bound once by the
  /// root in its `initState` — the closures read the root's live fields at
  /// call time, so the binding stays valid as those fields change underneath
  /// (a re-entry, a new notifications service). The `ref.onDispose` drops the
  /// bag when the kept-alive provider goes away (the container tearing down at
  /// app exit).
  AppActionsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'appActionsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$appActionsHash();

  @$internal
  @override
  AppActions create() => AppActions();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AppActionsBag value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AppActionsBag>(value),
    );
  }
}

String _$appActionsHash() => r'66259f2974137dbd4977d6880a117b62e3f225bb';

/// The app-level, kept-alive home of the root's imperative app actions
/// (issue #469): the [AppActionsBag] the presentation reads through
/// `ref.watch(appActionsProvider)` instead of receiving the callbacks down
/// the shell's callback chain.
///
/// **Replaces the hand-rolled actions threading**: the six shell callbacks
/// are no longer constructor params passed from the root to the shell and
/// on to the Settings tab; they are the provider's state, bound once by the
/// root in its `initState` — the closures read the root's live fields at
/// call time, so the binding stays valid as those fields change underneath
/// (a re-entry, a new notifications service). The `ref.onDispose` drops the
/// bag when the kept-alive provider goes away (the container tearing down at
/// app exit).

abstract class _$AppActions extends $Notifier<AppActionsBag> {
  AppActionsBag build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AppActionsBag, AppActionsBag>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AppActionsBag, AppActionsBag>,
              AppActionsBag,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The shell's navigation state (issue #469): the visible tab and the
/// one-shot orb highlight. AutoDispose, so its lifetime is the shell's —
/// the tab and the highlight are fresh on every remount (a re-login, a
/// reconnect) — and the initial tab comes from the one-shot deep-link target
/// at mount: a container target lands on Docker (it sits behind the Orbs
/// tab), a session target on Sessions; an external target is the shell's to
/// open in the browser, not to navigate to. The tabs never override it in a
/// test: they drive it through `.notifier` (`selectTab`, `orbChipTapped`, …).

@ProviderFor(HomeNavigation)
final homeNavigationProvider = HomeNavigationProvider._();

/// The shell's navigation state (issue #469): the visible tab and the
/// one-shot orb highlight. AutoDispose, so its lifetime is the shell's —
/// the tab and the highlight are fresh on every remount (a re-login, a
/// reconnect) — and the initial tab comes from the one-shot deep-link target
/// at mount: a container target lands on Docker (it sits behind the Orbs
/// tab), a session target on Sessions; an external target is the shell's to
/// open in the browser, not to navigate to. The tabs never override it in a
/// test: they drive it through `.notifier` (`selectTab`, `orbChipTapped`, …).
final class HomeNavigationProvider
    extends $NotifierProvider<HomeNavigation, HomeNavigationState> {
  /// The shell's navigation state (issue #469): the visible tab and the
  /// one-shot orb highlight. AutoDispose, so its lifetime is the shell's —
  /// the tab and the highlight are fresh on every remount (a re-login, a
  /// reconnect) — and the initial tab comes from the one-shot deep-link target
  /// at mount: a container target lands on Docker (it sits behind the Orbs
  /// tab), a session target on Sessions; an external target is the shell's to
  /// open in the browser, not to navigate to. The tabs never override it in a
  /// test: they drive it through `.notifier` (`selectTab`, `orbChipTapped`, …).
  HomeNavigationProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'homeNavigationProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$homeNavigationHash();

  @$internal
  @override
  HomeNavigation create() => HomeNavigation();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(HomeNavigationState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<HomeNavigationState>(value),
    );
  }
}

String _$homeNavigationHash() => r'd912939fd1ba0b2bc2c2831139db6b930ab2c083';

/// The shell's navigation state (issue #469): the visible tab and the
/// one-shot orb highlight. AutoDispose, so its lifetime is the shell's —
/// the tab and the highlight are fresh on every remount (a re-login, a
/// reconnect) — and the initial tab comes from the one-shot deep-link target
/// at mount: a container target lands on Docker (it sits behind the Orbs
/// tab), a session target on Sessions; an external target is the shell's to
/// open in the browser, not to navigate to. The tabs never override it in a
/// test: they drive it through `.notifier` (`selectTab`, `orbChipTapped`, …).

abstract class _$HomeNavigation extends $Notifier<HomeNavigationState> {
  HomeNavigationState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<HomeNavigationState, HomeNavigationState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<HomeNavigationState, HomeNavigationState>,
              HomeNavigationState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The app's external URL opener (issue #469): the [BrowserOpener] the shell
/// uses for an external deep link's URL (an AFK run's PR push, spec #376 T5)
/// — the device's browser on Android, the desktop's default opener
/// elsewhere. Kept alive for the app's life; a test overrides it with a
/// recording (or rejecting) fake:
/// `externalOpenerProvider.overrideWith((ref) => (url) async {...})`.

@ProviderFor(externalOpener)
final externalOpenerProvider = ExternalOpenerProvider._();

/// The app's external URL opener (issue #469): the [BrowserOpener] the shell
/// uses for an external deep link's URL (an AFK run's PR push, spec #376 T5)
/// — the device's browser on Android, the desktop's default opener
/// elsewhere. Kept alive for the app's life; a test overrides it with a
/// recording (or rejecting) fake:
/// `externalOpenerProvider.overrideWith((ref) => (url) async {...})`.

final class ExternalOpenerProvider
    extends $FunctionalProvider<BrowserOpener, BrowserOpener, BrowserOpener>
    with $Provider<BrowserOpener> {
  /// The app's external URL opener (issue #469): the [BrowserOpener] the shell
  /// uses for an external deep link's URL (an AFK run's PR push, spec #376 T5)
  /// — the device's browser on Android, the desktop's default opener
  /// elsewhere. Kept alive for the app's life; a test overrides it with a
  /// recording (or rejecting) fake:
  /// `externalOpenerProvider.overrideWith((ref) => (url) async {...})`.
  ExternalOpenerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'externalOpenerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$externalOpenerHash();

  @$internal
  @override
  $ProviderElement<BrowserOpener> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  BrowserOpener create(Ref ref) {
    return externalOpener(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(BrowserOpener value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<BrowserOpener>(value),
    );
  }
}

String _$externalOpenerHash() => r'9b10f83c859c4224da0c2475e7dca7fb7985f3f3';

/// Whether server mode can run on this host (issue #538's phase-1 gate,
/// spec #536): server mode is Linux-host only (ADR-0002); the Windows host
/// lands in phase 2, so it is gated with a visible explanation on the mode
/// choice screen instead of a silently broken server. The composition root
/// reads this predicate and injects it into [ModeChoiceScreen] — the
/// presentation stays platform-check-free, and the host-platform adapter
/// (#537) can absorb the host fact later. Kept alive for the app's life; a
/// test overrides it:
/// `serverModeSupportedProvider.overrideWithValue(() => false)`.

@ProviderFor(serverModeSupported)
final serverModeSupportedProvider = ServerModeSupportedProvider._();

/// Whether server mode can run on this host (issue #538's phase-1 gate,
/// spec #536): server mode is Linux-host only (ADR-0002); the Windows host
/// lands in phase 2, so it is gated with a visible explanation on the mode
/// choice screen instead of a silently broken server. The composition root
/// reads this predicate and injects it into [ModeChoiceScreen] — the
/// presentation stays platform-check-free, and the host-platform adapter
/// (#537) can absorb the host fact later. Kept alive for the app's life; a
/// test overrides it:
/// `serverModeSupportedProvider.overrideWithValue(() => false)`.

final class ServerModeSupportedProvider
    extends
        $FunctionalProvider<
          ServerModeSupported,
          ServerModeSupported,
          ServerModeSupported
        >
    with $Provider<ServerModeSupported> {
  /// Whether server mode can run on this host (issue #538's phase-1 gate,
  /// spec #536): server mode is Linux-host only (ADR-0002); the Windows host
  /// lands in phase 2, so it is gated with a visible explanation on the mode
  /// choice screen instead of a silently broken server. The composition root
  /// reads this predicate and injects it into [ModeChoiceScreen] — the
  /// presentation stays platform-check-free, and the host-platform adapter
  /// (#537) can absorb the host fact later. Kept alive for the app's life; a
  /// test overrides it:
  /// `serverModeSupportedProvider.overrideWithValue(() => false)`.
  ServerModeSupportedProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'serverModeSupportedProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$serverModeSupportedHash();

  @$internal
  @override
  $ProviderElement<ServerModeSupported> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  ServerModeSupported create(Ref ref) {
    return serverModeSupported(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ServerModeSupported value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ServerModeSupported>(value),
    );
  }
}

String _$serverModeSupportedHash() =>
    r'a33ad1a5860e3801ec2c57a7609fcf19afbf6e9e';
