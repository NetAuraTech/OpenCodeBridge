import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../afk/presentation/afk_section.dart';
import '../../core/app/app_info.dart';
import '../../core/app/app_mode.dart';
import '../../core/ui/locale.dart';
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
/// the named bridge profiles, issue #774), the AFK agent section — the afk domain's own
/// presentation ([AfkSection], issue #711: the parallel-orbs cap and the
/// model, server mode only), the tunnel section — the tunnel domain's own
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
        padding: EdgeInsets.all(16),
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
    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        if (showTailscaleExplainer)
          _TailscaleExplainerCard(
            onDismiss: () {
              setState(() => settings.tailscaleExplainerDismissed = true);
            },
          ),
        _SectionLabel(l10n.t(AppStringKey.theme)),
        _ThemeSection(
          settings: settings,
          l10n: l10n,
          onChanged: actions.onThemeModeChanged,
        ),
        const SizedBox(height: 8),
        _SectionLabel(l10n.t(AppStringKey.language)),
        _LanguageSection(
          settings: settings,
          onChanged: actions.onLocaleChanged,
        ),
        const SizedBox(height: 8),
        _SectionLabel(l10n.t(AppStringKey.hostConnection)),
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
            padding: const EdgeInsets.all(16),
            child: Text(
              '${l10n.t(AppStringKey.localBridge)}: ${entry.localBridgeUri}',
            ),
          ),
        const SizedBox(height: 8),
        // The AFK agent (spec #376, T1): a server-mode-only section (the AFK
        // system runs on the host that owns the bridge; client mode has no
        // bridge to arm it on). It sits after "Host connection" and holds the
        // arming toggle (default off), the parallel-orbs cap (1–10, default 5),
        // and the model (free text; empty = inherit the service's default) —
        // the afk domain's own presentation ([AfkSection], issue #711); the
        // server-mode branch below is the tab's render seam, the section's
        // behavior lives in the afk domain.
        if (mode == AppMode.server) ...[
          _SectionLabel(l10n.t(AppStringKey.afkAgent)),
          const AfkSection(),
          const SizedBox(height: 8),
        ],
        _SectionLabel(l10n.t(AppStringKey.tunnel)),
        const TunnelSection(),
        const SizedBox(height: 8),
        _SectionLabel(l10n.t(AppStringKey.notifications)),
        NotifySection(serviceAccountPath: widget.serviceAccountPath),
        const SizedBox(height: 8),
        _SectionLabel(l10n.t(AppStringKey.about)),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text('OpenCodeBridge v$kAppVersion'),
        ),
      ],
    );
  }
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
/// persists on change and re-applies live across the app (no restart),
/// like the theme.
class _LanguageSection extends StatefulWidget {
  const _LanguageSection({required this.settings, required this.onChanged});

  final SettingsRepository settings;

  /// Re-localizes the whole app live after the choice is persisted
  /// (issue #784); `null` leaves the choice persisted but unapplied
  /// until a relaunch.
  final VoidCallback? onChanged;

  @override
  State<_LanguageSection> createState() => _LanguageSectionState();
}

class _LanguageSectionState extends State<_LanguageSection> {
  late AppLocale _selected = widget.settings.locale;

  @override
  Widget build(BuildContext context) => RadioGroup<AppLocale>(
    groupValue: _selected,
    onChanged: (value) {
      if (value == null) return;
      setState(() => _selected = value);
      widget.settings.locale = value;
      widget.onChanged?.call();
    },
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

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );
}

/// The mobile first-launch explanation (issue #656, spec #652): client
/// mode only, shown at the top of Settings until dismissed — the phone
/// cannot install Tailscale for the user; the host computer's tailnet is
/// what makes remote access work. The dismiss is persisted
/// ([SettingsRepository.tailscaleExplainerDismissed]), so it shows once.
class _TailscaleExplainerCard extends StatelessWidget {
  const _TailscaleExplainerCard({required this.onDismiss});

  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => Card(
    key: const ValueKey('tailscale-explainer'),
    margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Tailscale is required for remote access',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            'This app connects to your host computer over your private '
            'tailnet. Tailscale must be installed and signed in on that '
            'computer — the app cannot install it on the host for you. '
            'It must also be installed and signed in on this device to '
            'reach the tailnet. Install Tailscale on both the host and '
            'this device, sign them in to your tailnet, then add its '
            'tailnet URL as a bridge profile below.',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const ValueKey('tailscale-explainer-dismiss'),
              onPressed: onDismiss,
              child: const Text('Got it'),
            ),
          ),
        ],
      ),
    ),
  );
}
