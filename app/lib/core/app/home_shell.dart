import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../notify/deep_link.dart';
import '../../notify/deep_link_target.dart';
import '../../notify/notification_center_providers.dart';
import '../../notify/presentation/notification_center_panel.dart';
import '../net/net_providers.dart';
import '../ui/connection_indicator.dart';
import '../ui/locale.dart';
import '../../settings/settings_providers.dart';
import 'app_providers.dart';
import 'bridge_down_banner.dart';
import '../../docker/presentation/docker_tab.dart';
import '../../orbs/presentation/orbs_tab.dart';
import '../../sessions/presentation/sessions_tab.dart';
import '../../settings/presentation/settings_tab.dart';

/// The 4-tab information architecture (spec: section 13, section 9):
/// Sessions (default), Orbs, Docker, Settings — with the discreet connection
/// indicator in the footer, right of the Settings item.
///
/// The shell takes no constructor params at all (issue #469): its
/// dependencies are the app-level providers — the connection monitor
/// ([connectionMonitorProvider]) and the navigation state
/// ([homeNavigationProvider]) — and its imperative effects go through the
/// providers' notifiers (the deep-link target, the home navigation) or the
/// kept-alive [externalOpenerProvider] (an external link's URL). The former
/// dozen-parameter callback chain from the root is gone.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  /// Opens an external deep link's URL in the browser and clears the one-shot
  /// (the target stays on the provider only until it is opened). The opener
  /// comes from the kept-alive [externalOpenerProvider]; a failure is a
  /// no-op (the one-shot is still consumed).
  void _openExternal(DeepLink target) {
    final opener = ref.read(externalOpenerProvider);
    unawaited(opener(Uri.parse(target.id)).catchError((_) {}));
    ref.read(deepLinkTargetProvider.notifier).consume();
  }

  /// Opens the notification center (issue #782): marks every retained
  /// entry as seen, then shows the panel as a dialog over the tabs.
  void _openNotificationCenter() {
    ref.read(notificationCenterProvider.notifier).markAllRead();
    final l10n = AppLocalizations(
      ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.t(AppStringKey.notifications)),
        content: const SizedBox(
          width: 520,
          height: 480,
          child: NotificationCenterPanel(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.t(AppStringKey.close)),
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    // The provider is a stable owner (kept alive across remounts): a target
    // set while the shell was away is still on it (the tabs open it on their
    // next load), never dropped. A `ref.listen` does not replay an
    // already-set target, so a remount (or a cold start whose link was
    // buffered by the service) re-reads the provider once here and handles
    // it: an external target is opened in the browser (there is no tab to
    // switch to); a session / container target's tab is computed by the
    // autoDispose [homeNavigationProvider]'s build, which re-reads the same
    // target on every remount.
    final target = ref.read(deepLinkTargetProvider);
    if (target != null && target.isExternal) {
      // A cold-start tap on an external link: open it, not switch a tab.
      _openExternal(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final monitor = ref.watch(connectionMonitorProvider);
    final nav = ref.watch(homeNavigationProvider);
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final unread = ref.watch(notificationCenterProvider).unreadCount;
    // A tapped notification (issue #24): switch to its tab. The target to
    // open is on the provider (the notify layer put it there) — an external
    // target is opened in the browser (there is no in-app tab to switch to);
    // a session / container target lands on its tab through the navigation
    // notifier, and the target's own tab consumes the one-shot when it opens
    // it (issue #287).
    ref.listen(deepLinkTargetProvider, (previous, next) {
      if (next == null) return; // Consumed (or never set): no action.
      if (next.isExternal) {
        _openExternal(next);
        return;
      }
      // Docker sits behind the Orbs tab.
      ref
          .read(homeNavigationProvider.notifier)
          .selectTab(next.isSession ? 0 : 2);
    });
    return Scaffold(
      // No app bar anymore: nothing else consumes the top safe-area inset, so
      // the body keeps it out (the same geometry the former AppBar provided);
      // the bottom inset stays with the bottom bar.
      body: SafeArea(
        top: true,
        child: Column(
          children: [
            // The bridge-down error surface (issue #513, ADR-0013): the
            // visible error + manual relaunch banner, above the tabs — it
            // shows only in server mode when the app-owned bridge child is
            // unreachable (the root reports it on [bridgeStatusProvider]);
            // client mode never shows it. The discreet connection indicator
            // in the footer stays (the banner is not its replacement).
            const BridgeDownBanner(),
            Expanded(
              child: IndexedStack(
                index: nav.tab,
                // The tabs take no app-level params (issue #469): their
                // dependencies are the app-level kept-alive providers.
                children: const [
                  SessionsTab(),
                  OrbsTab(),
                  DockerTab(),
                  SettingsTab(),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: Stack(
        // The bar keeps its full width; the indicator is centred on its right
        // edge, inside the bar — never floating off it.
        children: [
          NavigationBar(
            selectedIndex: nav.tab,
            onDestinationSelected: (index) =>
                ref.read(homeNavigationProvider.notifier).selectTab(index),
            destinations: [
              NavigationDestination(
                icon: Icon(Icons.chat_bubble_outline),
                selectedIcon: Icon(Icons.chat_bubble),
                label: l10n.t(AppStringKey.sessions),
              ),
              NavigationDestination(
                icon: Icon(Icons.public_outlined),
                selectedIcon: Icon(Icons.public),
                label: l10n.t(AppStringKey.orbs),
              ),
              NavigationDestination(
                icon: Icon(Icons.inventory_2_outlined),
                selectedIcon: Icon(Icons.inventory_2),
                label: l10n.t(AppStringKey.docker),
              ),
              NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings),
                label: l10n.t(AppStringKey.settings),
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
                animation: monitor,
                builder: (context, _) =>
                    ConnectionIndicator(state: monitor.state, l10n: l10n),
              ),
            ),
          ),
          // The notification center's bell (issue #782), left of the
          // connection indicator: the unread count badges it, and a tap
          // opens the center.
          Positioned(
            top: 0,
            bottom: 0,
            right: 36,
            child: Center(
              child: unread == 0
                  ? IconButton(
                      key: const Key('notification-bell'),
                      icon: const Icon(Icons.notifications_outlined),
                      onPressed: _openNotificationCenter,
                    )
                  : Badge(
                      label: Text(l10n.formatNumber(unread)),
                      child: IconButton(
                        key: const Key('notification-bell'),
                        icon: const Icon(Icons.notifications_outlined),
                        onPressed: _openNotificationCenter,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
