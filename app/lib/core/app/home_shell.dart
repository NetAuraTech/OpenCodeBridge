import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../notify/deep_link.dart';
import '../../notify/deep_link_target.dart';
import '../net/net_providers.dart';
import '../ui/connection_indicator.dart';
import '../ui/locale.dart';
import '../../settings/settings_providers.dart';
import 'app_providers.dart';
import 'bridge_down_banner.dart';
import 'bridge_respawn_banner.dart';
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
            // The bounded auto-respawn notice (issue #834, amending
            // ADR-0013's crash policy): the visible attempt banner while the
            // launcher restarts a crashed child and after it succeeds.
            const BridgeRespawnBanner(),
            // The terminal bridge-down error surface (issue #513, ADR-0013):
            // the visible error + manual relaunch banner, above the tabs — it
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
          HomeBottomBar(
            selectedIndex: nav.tab,
            onDestinationSelected: (index) =>
                ref.read(homeNavigationProvider.notifier).selectTab(index),
            labels: [
              l10n.t(AppStringKey.sessions),
              l10n.t(AppStringKey.orbs),
              l10n.t(AppStringKey.docker),
              l10n.t(AppStringKey.settings),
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
        ],
      ),
    );
  }
}

/// The shell's bottom bar (issue #919's mockup): the four destinations in a
/// row, the selected one wearing a **filled pill** — the scheme's primary
/// (the mockup's violet under the stock Material themes, light and dark
/// alike) — the others transparent. Same geometry as the stock
/// NavigationBar it replaces (80 px tall on the scheme's `surfaceContainer`),
/// so the connection indicator on the right edge keeps its spot; the same
/// four icon pairs (outlined unselected, filled selected) and labels.
///
/// [labels] carries exactly the shell's four tabs, in tab order (Sessions,
/// Orbs, Docker, Settings) — the icon pairs below are indexed by it.
class HomeBottomBar extends StatelessWidget {
  const HomeBottomBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.labels,
  });

  /// The selected tab's index (0..3).
  final int selectedIndex;

  /// A destination's tap: reports its index (0..3).
  final ValueChanged<int> onDestinationSelected;

  /// The four destination labels, in tab order (Sessions, Orbs, Docker,
  /// Settings).
  final List<String> labels;

  /// The destinations' icons, unselected (outlined) and selected (filled) —
  /// the pairs the stock bar carried (issue #919 keeps the icon set).
  static const List<IconData> _icons = [
    Icons.chat_bubble_outline,
    Icons.public_outlined,
    Icons.inventory_2_outlined,
    Icons.settings_outlined,
  ];
  static const List<IconData> _selectedIcons = [
    Icons.chat_bubble,
    Icons.public,
    Icons.inventory_2,
    Icons.settings,
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 80,
      color: scheme.surfaceContainer,
      child: Row(
        children: [
          for (var index = 0; index < labels.length; index++)
            Expanded(
              child: _BottomBarDestination(
                label: labels[index],
                icon: index == selectedIndex
                    ? _selectedIcons[index]
                    : _icons[index],
                selected: index == selectedIndex,
                onTap: () => onDestinationSelected(index),
              ),
            ),
        ],
      ),
    );
  }
}

/// One destination of [HomeBottomBar]: the whole cell is the tap target; the
/// pill around its icon and label is the visual — filled with the scheme's
/// primary when selected, transparent otherwise (issue #919's mockup). The
/// selected state is announced (button + selected), like the stock bar's.
class _BottomBarDestination extends StatelessWidget {
  const _BottomBarDestination({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.onPrimary : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: selected ? scheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 24, color: foreground),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(fontSize: 12, color: foreground),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
