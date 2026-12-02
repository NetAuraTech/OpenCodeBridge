import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app_mode.dart';
import '../net/connection_monitor.dart';
import '../../notify/deep_link.dart';
import '../../notify/deep_link_target.dart';
import '../ui/connection_indicator.dart';
import '../../docker/presentation/docker_tab.dart';
import '../../orbs/presentation/orbs_tab.dart';
import '../../sessions/presentation/sessions_tab.dart';
import '../../settings/presentation/settings_tab.dart';

/// The 4-tab information architecture (spec: section 13, section 9):
/// Sessions (default), Orbs, Docker, Settings — with the discreet connection
/// indicator in the footer, right of the Settings item.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({
    super.key,
    required this.monitor,
    required this.mode,
    this.localBridgeUri,
    this.onTunnelUrlCommitted,
    this.onExternalOpen,
    this.onNotifyToggled,
    this.onPushProjectCommitted,
    this.onServiceAccountCommitted,
    this.onThemeModeChanged,
    this.onAfkChanged,
  });

  final ConnectionMonitor monitor;
  final AppMode mode;

  /// Present in server mode: where the embedded bridge listens.
  final Uri? localBridgeUri;

  /// Re-points the connection at the tunnel URL after it is committed.
  final VoidCallback? onTunnelUrlCommitted;

  /// Opens an **external** deep link's URL in the browser (spec #376, T5):
  /// an AFK run's PR push deep-links to the PR's GitHub URL, opened outside
  /// the app. The shell (the deep-link target's tab-switching owner) calls
  /// it with the URL when the tapped target is external, and consumes the
  /// one-shot so a later identical link is a new event. `null` ⇒ the open is
  /// a no-op (the target is still consumed); the app backs it with a browser
  /// opener (the device's browser on Android, the default opener elsewhere).
  final Future<void> Function(Uri url)? onExternalOpen;

  /// Re-registers this device's push with the Settings toggles as they are
  /// now (issue #24); the Settings tab calls it on every toggle change.
  final VoidCallback? onNotifyToggled;

  /// Restarts this device's push flow with the Settings as they are now
  /// (issue #24); the Settings tab calls it when the user saves the Firebase
  /// project.
  final VoidCallback? onPushProjectCommitted;

  /// Reloads the running bridge's push dispatch with the freshly saved
  /// service account (issue #24, server mode); the Settings tab calls it
  /// when the user saves the service account.
  final VoidCallback? onServiceAccountCommitted;

  /// Re-themes the whole app live from the persisted choice (issue #49);
  /// the Settings tab's Theme section and the structured view's `/themes`
  /// command call it after the choice is persisted.
  final VoidCallback? onThemeModeChanged;

  /// Hands the AFK settings to the in-process bridge on every change (spec
  /// #376, T1, server mode): the next orb spawn reads the new cap, the next
  /// AFK session creation the new model. The Settings tab calls it; `null` in
  /// client mode (the bridge runs on the host, not here).
  final VoidCallback? onAfkChanged;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _tab = 0;

  /// The one-shot orb highlight (the session → orb navigation, spec §9.2):
  /// the orb id whose card the Orbs tab should highlight, set when the
  /// Sessions tab's chip is tapped; consumed by the Orbs tab (which reports
  /// back through `onHighlightConsumed` to clear it, so a later identical
  /// tap is a new event).
  String? _orbHighlight;

  /// Opens an external deep link's URL in the browser and clears the one-shot
  /// (the target stays on the provider only until it is opened). With no
  /// opener wired the open is a no-op (the one-shot is still consumed).
  void _openExternal(DeepLink target) {
    final opener = widget.onExternalOpen;
    if (opener != null) {
      unawaited(opener(Uri.parse(target.id)).catchError((_) {}));
    }
    ref.read(deepLinkTargetProvider.notifier).consume();
  }

  @override
  void initState() {
    super.initState();
    // The provider is a stable owner (kept alive across remounts): a target
    // set while the shell was away is still on it (the tabs open it on their
    // next load), never dropped. A `ref.listen` does not replay an
    // already-set target, so a remount (or a cold start whose link was
    // buffered by the service) re-reads the provider once here and lands on
    // the right tab; the listen in [build] switches the tab on later taps.
    final target = ref.read(deepLinkTargetProvider);
    if (target != null) {
      if (target.isExternal) {
        // A cold-start tap on an external link: open it, not switch a tab.
        _openExternal(target);
      } else {
        _tab = target.isSession ? 0 : 2; // Docker sits behind the Orbs tab.
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // A tapped notification (issue #24): switch to its tab. The target to
    // open is on the provider (the notify layer put it there) — the tab
    // reads it from there and clears it through [DeepLinkTarget.consume]
    // when it opens it (issue #287).
    ref.listen(deepLinkTargetProvider, (previous, next) {
      if (next == null) return; // Consumed (or never set): no tab switch.
      if (next.isExternal) {
        // An external link (an AFK run's PR, spec #376, T5): open it in the
        // browser — there is no in-app tab to switch to.
        _openExternal(next);
        return;
      }
      // Docker sits behind the Orbs tab.
      setState(() => _tab = next.isSession ? 0 : 2);
    });
    return Scaffold(
      // No app bar anymore: nothing else consumes the top safe-area inset, so
      // the body keeps it out (the same geometry the former AppBar provided);
      // the bottom inset stays with the bottom bar.
      body: SafeArea(
        top: true,
        child: IndexedStack(
          index: _tab,
          children: [
            SessionsTab(
              // The bridge's repositories, the shared event source, and the
              // app settings come from the app-level kept-alive providers
              // (issue #467); the shell only hands over its own concerns.
              onThemeModeChanged: widget.onThemeModeChanged,
              // The structured view's `/settings` command (issue #46): the view
              // closes itself, and the shell lands on the Settings tab.
              onOpenSettings: () {
                if (mounted) setState(() => _tab = 3);
              },
              // The session → orb navigation (spec §9.2): the chip reports the
              // orb id, the shell switches to the Orbs tab and highlights it.
              onOrbChipTapped: (orbId) {
                if (mounted) {
                  setState(() {
                    _orbHighlight = orbId;
                    _tab = 1;
                  });
                }
              },
              // The per-project AFK arm toggle (spec #407, T6): server mode
              // only, and it hands the fresh settings to the in-process bridge
              // through the same onAfkChanged path the Settings section uses.
              mode: widget.mode,
              onAfkChanged: widget.onAfkChanged,
            ),
            OrbsTab(
              highlight: _orbHighlight,
              onHighlightConsumed: () {
                if (mounted) setState(() => _orbHighlight = null);
              },
            ),
            DockerTab(),
            SettingsTab(
              mode: widget.mode,
              localBridgeUri: widget.localBridgeUri,
              onTunnelUrlCommitted: widget.onTunnelUrlCommitted,
              onNotifyToggled: widget.onNotifyToggled,
              onPushProjectCommitted: widget.onPushProjectCommitted,
              onServiceAccountCommitted: widget.onServiceAccountCommitted,
              onThemeModeChanged: widget.onThemeModeChanged,
              onAfkChanged: widget.onAfkChanged,
            ),
          ],
        ),
      ),
      bottomNavigationBar: Stack(
        // The bar keeps its full width; the indicator is centred on its right
        // edge, inside the bar — never floating off it.
        children: [
          NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (index) => setState(() => _tab = index),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.chat_bubble_outline),
                selectedIcon: Icon(Icons.chat_bubble),
                label: 'Sessions',
              ),
              NavigationDestination(
                icon: Icon(Icons.public_outlined),
                selectedIcon: Icon(Icons.public),
                label: 'Orbs',
              ),
              NavigationDestination(
                icon: Icon(Icons.inventory_2_outlined),
                selectedIcon: Icon(Icons.inventory_2),
                label: 'Docker',
              ),
              NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings),
                label: 'Settings',
              ),
            ],
          ),
          // The bridge status indicator, out of the app bar: right of the
          // Settings item, vertically centred on the bar (top/bottom + Center).
          // Rebuilds on every link-state change; the dot itself stays
          // deliberately small.
          Positioned(
            top: 0,
            bottom: 0,
            right: 8,
            child: Center(
              child: AnimatedBuilder(
                animation: widget.monitor,
                builder: (context, _) =>
                    ConnectionIndicator(state: widget.monitor.state),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
