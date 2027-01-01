import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app/app_info.dart';
import '../../core/app/app_mode.dart';
import '../../core/ui/components/app_card.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
// Hide the `AppMode` notifier class: this file only wants the enum.
import '../../core/app/app_providers.dart' hide AppMode;
import '../../notify/presentation/notify_section.dart';
import '../../tunnel/presentation/tunnel_section.dart';
import '../settings_providers.dart';
import '../settings_repository.dart';
import 'bridge_profiles_section.dart';

/// The Settings tab (spec: section 13, reshaped for the Tailscale pivot —
/// ADR-0014, issue #656), now the settings domain's presentation: the theme
/// choice (issue #49: Light, Dark, or System), host connection (client mode:
/// the named bridge profiles, issue #774), the tunnel section — the tunnel domain's own
/// presentation ([TunnelSection], issue #709: the Tailscale lifecycle state,
/// the `tailscale serve` state, the daemon lifecycle controls, the
/// re-configure control), the notifications section — the notify domain's
/// own presentation ([NotifySection], issue #710: the per-event push
/// toggles, the session-sound toggle, the Firebase project / service-account
/// setup) — and the app version. The "Connect" login section is gone: on a
/// tailnet it can never succeed. After issue #711 the tab holds no domain
/// UI left: every section except the app's own (the theme, the host
/// connection, the About) is rendered from its owning domain.
///
/// All of its app-level inputs come from the app-level kept-alive providers
/// (ADR-0011, issue #469) instead of being threaded down the shell's
/// callback chain: the persisted settings from [appSettingsProvider], the
/// mode entry (the mode, the local bridge URI) from [appModeProvider], and
/// the root's imperative actions (the re-configure hook, the push
/// re-registration) from [appActionsProvider]. The moved sections' own
/// seams live in their domains' presentation files.
class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key, this.serviceAccountPath});

  /// Where the service account file lives, forwarded to the notify domain's
  /// [NotifySection] (issue #710; the app-owned default path unless given —
  /// tests point it at a temp dir). Pure pass-through: the seam's behavior
  /// lives in the notify domain.
  final String? serviceAccountPath;

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

/// The Settings tab reads its persisted settings from the app-level kept-alive
/// [appSettingsProvider] (ADR-0011) instead of receiving them down the shell's
/// callback chain: `ref.watch` re-reads the repository live, so a change made
/// in the tab (the bridge profiles, the toggles, the theme) is what the next
/// build shows. `null` until the app root seeds it (the settings still
/// loading).
class _SettingsTabState extends ConsumerState<SettingsTab> {
  @override
  Widget build(BuildContext context) {
    // The tab's persisted settings, read live from the app-level kept-alive
    // provider (ADR-0011) — not threaded down the shell's callback chain.
    // `null` only while the app root is still loading them.
    final settings = ref.watch(appSettingsProvider);
    if (settings == null) {
      return const Padding(
        padding: EdgeInsets.all(2 * mockupPadding),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    // The mode entry (the mode, the local bridge URI) and the root's
    // imperative actions, from the app-level kept-alive providers
    // (issue #469): the sections below read them instead of the shell
    // threading the mode and the callbacks down. `null` mode is the
    // not-chosen state (the screen is up), which the sections' comparisons
    // treat as neither client nor server.
    final entry = ref.watch(appModeProvider);
    final actions = ref.watch(appActionsProvider);
    final mode = entry.mode;
    final l10n = AppLocalizations(settings.locale);
    // The mobile first-launch explanation (issue #656, spec #652): client
    // mode only, shown once until dismissed — the phone cannot install
    // Tailscale itself; the host computer's tailnet is what makes remote
    // access work.
    final showTailscaleExplainer =
        mode == AppMode.client && !settings.tailscaleExplainerDismissed;

    final generalPage = _SettingsPage(
      key: const PageStorageKey<String>('settings-general'),
      children: [
        AppCard(
          title: l10n.t(AppStringKey.theme),
          child: _ThemeSection(
            settings: settings,
            l10n: l10n,
            onChanged: actions.onThemeModeChanged,
          ),
        ),
        AppCard(
          title: l10n.t(AppStringKey.language),
          child: _LanguageSection(
            settings: settings,
            l10n: l10n,
            onChanged: actions.onLocaleChanged,
            onRelaunchApp: actions.onRelaunchApp,
          ),
        ),
        AppCard(
          title: l10n.t(AppStringKey.about),
          child: Text('OpenCodeBridge v$kAppVersion'),
        ),
      ],
    );

    final connectionPage = _SettingsPage(
      key: const PageStorageKey<String>('settings-connection'),
      children: [
        // The first-launch explainer sits at the top of the connection tab
        // (the mockup): it explains remote access, which lives here.
        if (showTailscaleExplainer)
          _TailscaleExplainerCard(
            l10n: l10n,
            onDismiss: () {
              setState(() => settings.tailscaleExplainerDismissed = true);
            },
          ),
        // The mockup's order: the tunnel card, then the host connection.
        const TunnelSection(),
        // Bridge profiles (issue #774): client mode only, managed by the
        // settings domain's [BridgeProfilesSection]; server mode stays
        // loopback-only and shows the local bridge below.
        if (mode == AppMode.client)
          BridgeProfilesSection(
            settings: settings,
            healthProbe: actions.bridgeProfileHealthProbe,
            onSwitched: actions.onBridgeProfileSwitched,
          )
        else
          Padding(
            padding: const EdgeInsets.all(2 * mockupPadding),
            child: Text(
              '${l10n.t(AppStringKey.localBridge)}: ${entry.localBridgeUri}',
            ),
          ),
      ],
    );

    final notificationsPage = _SettingsPage(
      key: const PageStorageKey<String>('settings-notifications'),
      children: [NotifySection(serviceAccountPath: widget.serviceAccountPath)],
    );

    final tabs = <_SettingsTabSpec>[
      _SettingsTabSpec(
        key: const ValueKey<String>('settings-tab-general'),
        label: l10n.t(AppStringKey.settingsGeneral),
        page: generalPage,
      ),
      _SettingsTabSpec(
        key: const ValueKey<String>('settings-tab-connection'),
        label: l10n.t(AppStringKey.settingsConnection),
        page: connectionPage,
      ),
      _SettingsTabSpec(
        key: const ValueKey<String>('settings-tab-notifications'),
        label: l10n.t(AppStringKey.settingsNotifications),
        page: notificationsPage,
      ),
    ];

    return DefaultTabController(
      key: ValueKey('settings-tabs-${tabs.length}'),
      length: tabs.length,
      // The [Builder] puts the tab row *under* the controller: the State's
      // own build context sits above the returned widget, so a lookup from
      // it finds no ancestor controller.
      child: Builder(
        builder: (context) => Column(
          children: [
            // The page header: the title over the tab pills, both at the
            // page's left edge like the other tabs' headers.
            Padding(
              padding: const EdgeInsets.fromLTRB(
                2 * mockupPadding,
                2 * mockupPadding,
                2 * mockupPadding,
                mockupSpacing,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l10n.t(AppStringKey.settings),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
            _buildTabRow(context, tabs),
            Expanded(
              child: TabBarView(children: [for (final tab in tabs) tab.page]),
            ),
          ],
        ),
      ),
    );
  }

  /// The mockup's tab row: the selected tab a tinted rounded rectangle
  /// hugging its label, the others plain text. Built by hand — the
  /// framework [TabBar]'s indicator renders as a stray blob under this
  /// theme's tab styling. Scrollable so the labels stay readable on phone
  /// widths (issue #804: responsive presentation). [context] must sit
  /// below the [DefaultTabController] (the caller's [Builder]).
  Widget _buildTabRow(BuildContext context, List<_SettingsTabSpec> tabs) {
    final controller = DefaultTabController.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 2 * mockupPadding),
        child: Row(
          children: [
            for (var i = 0; i < tabs.length; i++) ...[
              if (i > 0) const SizedBox(width: mockupSpacing),
              _TabPill(
                key: tabs[i].key,
                label: tabs[i].label,
                selected: controller.index == i,
                onTap: () => controller.animateTo(i),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One tab pill of the settings tab row (the mockup): the selected tab a
/// tinted rounded rectangle hugging its label, the others plain text.
class _TabPill extends StatelessWidget {
  const _TabPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.25)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(mockupButtonRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(mockupButtonRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              color: selected ? scheme.onSurface : scheme.outline,
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsTabSpec {
  const _SettingsTabSpec({
    required this.key,
    required this.label,
    required this.page,
  });

  final Key key;
  final String label;
  final Widget page;
}

/// One settings tab page: the mockup's card stack — the cards separated by
/// the page gap, inside the content column's edge padding.
class _SettingsPage extends StatelessWidget {
  const _SettingsPage({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(2 * mockupPadding),
    children: [
      for (var i = 0; i < children.length; i++) ...[
        // The uniform layout gap between the cards — the same one every
        // other tab uses between its elements.
        if (i > 0) const SizedBox(height: mockupSpacing),
        children[i],
      ],
    ],
  );
}

/// The theme choice (issue #49): Light, Dark, or System (follow the OS).
/// The choice persists on change and re-applies live across the app (no
/// restart), so every screen follows it.
class _ThemeSection extends StatefulWidget {
  const _ThemeSection({
    required this.settings,
    required this.l10n,
    required this.onChanged,
  });

  final SettingsRepository settings;
  final AppLocalizations l10n;

  /// Re-themes the whole app live after the choice is persisted (issue
  /// #49); `null` leaves the choice persisted but unapplied until a relaunch.
  final VoidCallback? onChanged;

  @override
  State<_ThemeSection> createState() => _ThemeSectionState();
}

class _ThemeSectionState extends State<_ThemeSection> {
  late ThemeMode _selected = widget.settings.themeMode;

  @override
  Widget build(BuildContext context) => RadioGroup<ThemeMode>(
    groupValue: _selected,
    onChanged: (value) {
      if (value == null) return;
      setState(() => _selected = value);
      widget.settings.themeMode = value;
      widget.onChanged?.call();
    },
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        RadioListTile<ThemeMode>(
          value: ThemeMode.light,
          title: Text(widget.l10n.t(AppStringKey.light)),
        ),
        RadioListTile<ThemeMode>(
          value: ThemeMode.dark,
          title: Text(widget.l10n.t(AppStringKey.dark)),
        ),
        RadioListTile<ThemeMode>(
          value: ThemeMode.system,
          title: Text(widget.l10n.t(AppStringKey.system)),
          subtitle: Text(widget.l10n.t(AppStringKey.followOs)),
        ),
      ],
    ),
  );
}

/// The language choice (issue #784): English or French. The choice
/// persists on change; the app is only partially translated until the next
/// launch, so the change prompts the user to relaunch or continue with the
/// partial language (issue #804).
class _LanguageSection extends StatefulWidget {
  const _LanguageSection({
    required this.settings,
    required this.l10n,
    required this.onChanged,
    this.onRelaunchApp,
  });

  final SettingsRepository settings;
  final AppLocalizations l10n;

  /// Re-localizes the whole app live after the choice is persisted
  /// (issue #784); `null` leaves the choice persisted but unapplied
  /// until a relaunch.
  final VoidCallback? onChanged;

  /// Soft-relaunches the app (issue #804) when the user confirms the
  /// language-switch prompt's "Relaunch the app" action; `null` is a no-op
  /// (the choice still persists for the next launch).
  final VoidCallback? onRelaunchApp;

  @override
  State<_LanguageSection> createState() => _LanguageSectionState();
}

class _LanguageSectionState extends State<_LanguageSection> {
  late AppLocale _selected = widget.settings.locale;

  Future<void> _onChanged(AppLocale? value) async {
    if (value == null || value == _selected) return;
    setState(() => _selected = value);
    widget.settings.locale = value;
    widget.onChanged?.call();
    if (!mounted) return;
    // The prompt speaks the locale the UI was already showing: the rest of
    // the app has not relaunched yet, so it stays readable in the current
    // (still mostly translated) language.
    final l10n = widget.l10n;
    final relaunch = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('language-switch-dialog'),
        title: Text(l10n.t(AppStringKey.languageSwitchTitle)),
        content: Text(l10n.t(AppStringKey.languageSwitchBody)),
        actions: [
          TextButton(
            key: const ValueKey('language-switch-continue'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.t(AppStringKey.languageSwitchContinue)),
          ),
          FilledButton(
            key: const ValueKey('language-switch-relaunch'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.t(AppStringKey.languageSwitchRelaunch)),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (relaunch == true) {
      widget.onRelaunchApp?.call();
    }
  }

  @override
  Widget build(BuildContext context) => RadioGroup<AppLocale>(
    groupValue: _selected,
    onChanged: _onChanged,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final locale in AppLocale.values)
          RadioListTile<AppLocale>(
            key: ValueKey('locale-${locale.code}'),
            value: locale,
            title: Text(locale.label),
          ),
      ],
    ),
  );
}

/// The mobile first-launch explanation (issue #656, spec #652): client
/// mode only, shown at the top of Settings until dismissed — the phone
/// cannot install Tailscale for the user; the host computer's tailnet is
/// what makes remote access work. The dismiss is persisted
/// ([SettingsRepository.tailscaleExplainerDismissed]), so it shows once.
class _TailscaleExplainerCard extends StatelessWidget {
  const _TailscaleExplainerCard({required this.l10n, required this.onDismiss});

  final AppLocalizations l10n;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => AppCard(
    key: const ValueKey('tailscale-explainer'),
    title: l10n.t(AppStringKey.tailscaleExplainerTitle),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.t(AppStringKey.tailscaleExplainerBody),
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
        const SizedBox(height: mockupSpacing),
        OutlinedButton(
          key: const ValueKey('tailscale-explainer-dismiss'),
          onPressed: onDismiss,
          child: Text(l10n.t(AppStringKey.tailscaleExplainerGotIt)),
        ),
      ],
    ),
  );
}
