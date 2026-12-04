import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../access/browser_opener.dart';
import '../../notify/deep_link_target.dart';
import 'app_mode.dart' as app_mode;

part 'app_providers.g.dart';

/// The mode's facts (issue #469): the chosen mode ([AppModeEntry.mode],
/// `null` until the root has made a choice — and the mode choice screen is
/// up — or a server-mode start failed and the choice screen stays),
/// [localBridgeUri] (where the app-owned bridge child process listens in
/// server mode, issue #512; carried as-is in client mode, where it is the
/// previous server bridge's URI if a server entry ran before it), and
/// [serverError] (the last bridge-start failure the mode choice screen
/// shows).
///
/// The enum import is prefixed (`as app_mode`) because this library's
/// notifier class carries the enum's name; the field's own name must not
/// shadow the prefix, so the enum's type goes through it.
class AppModeEntry {
  const AppModeEntry({this.mode, this.localBridgeUri, this.serverError});

  final app_mode.AppMode? mode;
  final Uri? localBridgeUri;
  final String? serverError;
}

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
@Riverpod(keepAlive: true)
class AppMode extends _$AppMode {
  AppModeEntry _bound = const AppModeEntry();

  /// The entry, or the empty one until the root seeds it.
  AppModeEntry get entry => _bound;

  @override
  AppModeEntry build() {
    // Structural disposal: drop the entry when the kept-alive provider goes
    // away (the container tears down at app exit).
    ref.onDispose(() => _bound = const AppModeEntry());
    return const AppModeEntry();
  }

  /// Seeds the provider with the entry of the (re-)entry the root is making:
  /// the chosen mode (`null` on a failed server start), the local bridge
  /// URI, and the server error. Replaces the previous seed, so a re-entry
  /// never leaves a consumer pointed at a stale choice.
  void bind(AppModeEntry entry) {
    _bound = entry;
    state = entry;
  }
}

/// The root's imperative app actions (issue #469): the callbacks the root
/// keeps for its imperative boot — re-pointing the connection at a committed
/// tunnel URL, the push re-registration / project commit / service-account
/// commit, the AFK settings hand to the bridge child over the #511 HTTP
/// handoffs, and the live re-theme on a persisted choice change.
///
/// The bag is the kept-alive home of those callbacks: the root binds it once
/// (its [AppActions.bind]) with closures that read its live fields at call
/// time, and the presentation calls `actions.onXxx?.call()` instead of
/// receiving the callbacks down the shell's callback chain. Every field is
/// `null`-tolerant exactly as the old shell's constructor params were
/// (client mode leaves several of them `null`); a `null` field is a no-op.
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `appActionsProvider.overrideWithValue(bag)` (the value form — the
/// `bind` call writes `state`, which a notifier created inside
/// `overrideWith`'s create function has not yet initialized).
class AppActionsBag {
  const AppActionsBag({
    this.onTunnelUrlCommitted,
    this.onNotifyToggled,
    this.onPushProjectCommitted,
    this.onServiceAccountCommitted,
    this.onThemeModeChanged,
    this.onAfkChanged,
  });

  /// Re-points the connection at the tunnel URL after it is committed.
  final void Function()? onTunnelUrlCommitted;

  /// Re-registers this device's push with the Settings toggles as they are
  /// now (issue #24); the Settings tab calls it on every toggle change.
  final void Function()? onNotifyToggled;

  /// Restarts this device's push flow with the Settings as they are now
  /// (issue #24); the Settings tab calls it when the user saves the Firebase
  /// project.
  final void Function()? onPushProjectCommitted;

  /// Reloads the running bridge's push dispatch with the freshly saved
  /// service account (issue #24, server mode); the Settings tab calls it
  /// when the user saves the service account.
  final void Function()? onServiceAccountCommitted;

  /// Re-themes the whole app live from the persisted choice (issue #49);
  /// the Settings tab's Theme section and the structured view's `/themes`
  /// command call it after the choice is persisted.
  final void Function()? onThemeModeChanged;

  /// Hands the AFK settings to the bridge child process over the #511
  /// `POST api/afk/settings` handoff on every change (spec #376, T1, server
  /// mode): the next orb spawn reads the new cap, the next AFK session
  /// creation the new model. The Settings tab's AFK section and the Sessions
  /// tab's per-project arm toggle call it; `null` in client mode (the bridge
  /// runs on the host, not here).
  final void Function()? onAfkChanged;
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
@Riverpod(keepAlive: true)
class AppActions extends _$AppActions {
  AppActionsBag _bound = const AppActionsBag();

  /// The bag, or the empty one until the root binds it.
  AppActionsBag get bag => _bound;

  @override
  AppActionsBag build() {
    // Structural disposal: drop the bag when the kept-alive provider goes
    // away (the container tears down at app exit).
    ref.onDispose(() => _bound = const AppActionsBag());
    return const AppActionsBag();
  }

  /// Binds the root's imperative callbacks (once, in the root's `initState`).
  /// Replaces the previous bag, so a re-bind never leaves a consumer pointed
  /// at a stale closure set.
  void bind(AppActionsBag bag) {
    _bound = bag;
    state = bag;
  }
}

/// The shell's navigation facts (issue #469): the current tab and the
/// one-shot orb highlight (the session → orb navigation, spec §9.2).
class HomeNavigationState {
  const HomeNavigationState({this.tab = 0, this.orbHighlight});

  /// The visible tab: 0 Sessions, 1 Orbs, 2 Docker, 3 Settings.
  final int tab;

  /// The one-shot orb highlight: the orb id whose card the Orbs tab should
  /// highlight, set when the Sessions tab's chip is tapped; consumed through
  /// [HomeNavigation.highlightConsumed] so a later identical tap is a new
  /// event.
  final String? orbHighlight;

  /// A copy with [tab] / [orbHighlight] replaced when given;
  /// [clearHighlight] forces the one-shot to `null` (distinct from "keep" —
  /// `orbHighlight: null` alone would leave the previous highlight in place).
  HomeNavigationState copyWith({
    int? tab,
    String? orbHighlight,
    bool clearHighlight = false,
  }) {
    return HomeNavigationState(
      tab: tab ?? this.tab,
      orbHighlight: clearHighlight ? null : (orbHighlight ?? this.orbHighlight),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HomeNavigationState &&
      other.tab == tab &&
      other.orbHighlight == orbHighlight;

  @override
  int get hashCode => Object.hash(tab, orbHighlight);
}

/// The shell's navigation state (issue #469): the visible tab and the
/// one-shot orb highlight. AutoDispose, so its lifetime is the shell's —
/// the tab and the highlight are fresh on every remount (a re-login, a
/// reconnect) — and the initial tab comes from the one-shot deep-link target
/// at mount: a container target lands on Docker (it sits behind the Orbs
/// tab), a session target on Sessions; an external target is the shell's to
/// open in the browser, not to navigate to. The tabs never override it in a
/// test: they drive it through `.notifier` (`selectTab`, `orbChipTapped`, …).
@Riverpod()
class HomeNavigation extends _$HomeNavigation {
  @override
  HomeNavigationState build() {
    // The one-shot deep-link target at mount (issue #287): a non-external,
    // non-session target is a container — Docker, which sits behind the Orbs
    // tab. A session target (or no target) keeps Sessions, the default tab.
    // An external target is not a tab: the shell's `initState` opens it (and
    // consumes the one-shot), so by the time this build runs it is gone.
    final target = ref.read(deepLinkTargetProvider);
    return HomeNavigationState(
      tab: target != null && !target.isExternal && !target.isSession ? 2 : 0,
    );
  }

  /// Switches to tab [tab] (0 Sessions, 1 Orbs, 2 Docker, 3 Settings): the
  /// bottom bar's destination taps, and a tapped notification's tab (the
  /// deep-link listen in the shell).
  void selectTab(int tab) {
    state = state.copyWith(tab: tab);
  }

  /// The structured view's `/settings` command (issue #46): land on the
  /// Settings tab.
  void openSettings() {
    state = state.copyWith(tab: 3);
  }

  /// The session → orb navigation (spec §9.2): switch to the Orbs tab and
  /// mark [orbId]'s card to be highlighted — the one-shot the Orbs tab
  /// applies and then clears through [highlightConsumed].
  void orbChipTapped(String orbId) {
    state = state.copyWith(tab: 1, orbHighlight: orbId);
  }

  /// The Orbs tab has applied the highlight: clear the one-shot (the tab
  /// stays where it is), so a later identical tap is a new event.
  void highlightConsumed() {
    state = state.copyWith(clearHighlight: true);
  }
}

/// The app's external URL opener (issue #469): the [BrowserOpener] the shell
/// uses for an external deep link's URL (an AFK run's PR push, spec #376 T5)
/// — the device's browser on Android, the desktop's default opener
/// elsewhere. Kept alive for the app's life; a test overrides it with a
/// recording (or rejecting) fake:
/// `externalOpenerProvider.overrideWith((ref) => (url) async {...})`.
@Riverpod(keepAlive: true)
BrowserOpener externalOpener(Ref ref) => defaultBrowserOpener();
