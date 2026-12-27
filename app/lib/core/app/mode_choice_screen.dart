import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import 'app_mode.dart';
// The commit's `AppMode` notifier class shadows the `AppMode` enum here:
// keep only the enum in scope (the provider is `appModeProvider`).
import 'app_providers.dart' hide AppMode;
import '../../settings/settings_providers.dart';

/// The desktop launch mode choice (spec: section 3, section 13).
///
/// Shown at every desktop launch: server or client, with the previous mode
/// preselected and persisted on Start.
///
/// No app-level params (issue #469): the persisted settings (the previous
/// mode's preselection) come from the app-level kept-alive
/// [appSettingsProvider], and the previous server-start failure from the
/// mode entry on [appModeProvider] — the root's `chosen == null` branch
/// wraps the screen in the hoisted [UncontrolledProviderScope]
/// (`_materialApp`, issue #590), so both are already there when it is up.
class ModeChoiceScreen extends ConsumerStatefulWidget {
  const ModeChoiceScreen({super.key, required this.onSelected});

  /// Called with the chosen mode when the user presses Start.
  final ValueChanged<AppMode> onSelected;

  @override
  ConsumerState<ModeChoiceScreen> createState() => _ModeChoiceScreenState();
}

class _ModeChoiceScreenState extends ConsumerState<ModeChoiceScreen> {
  /// The user's current choice: the persisted previous mode (the settings
  /// provider) or the first-launch default, set on the first build.
  AppMode? _selected;

  /// First-launch default: the serving desktop serves.
  static const AppMode _defaultMode = AppMode.server;

  @override
  Widget build(BuildContext context) {
    // The persisted settings, read live from the app-level kept-alive
    // provider (ADR-0011); `null` only while the app root is still loading
    // them (the screen is up behind a spinner-less guard then).
    final settings = ref.watch(appSettingsProvider);
    if (settings == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // The mode entry's server error (the previous attempt's failure, e.g.
    // the port already held by another instance) — `null` mode by
    // construction (the root only shows this screen while the choice is
    // pending or the server start failed).
    final entry = ref.watch(appModeProvider);
    _selected ??= settings.lastMode ?? _defaultMode;
    final l10n = AppLocalizations(settings.locale);
    return Scaffold(
      appBar: AppBar(title: const Text('OpenCodeBridge')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.t(AppStringKey.modeChoiceHeading),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 4),
              Text(
                l10n.t(AppStringKey.modeChoiceSubtitle),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              RadioGroup<AppMode>(
                groupValue: _selected,
                onChanged: (value) => setState(() => _selected = value!),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<AppMode>(
                      value: AppMode.server,
                      title: Text(l10n.t(AppStringKey.modeServer)),
                      subtitle: Text(l10n.t(AppStringKey.modeServerSubtitle)),
                    ),
                    RadioListTile<AppMode>(
                      value: AppMode.client,
                      title: Text(l10n.t(AppStringKey.modeClient)),
                      subtitle: Text(l10n.t(AppStringKey.modeClientSubtitle)),
                    ),
                  ],
                ),
              ),
              if (entry.serverError != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    entry.serverError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              FilledButton(
                onPressed: _start,
                child: Text(l10n.t(AppStringKey.modeStart)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _start() {
    final settings = ref.read(appSettingsProvider);
    final selected = _selected;
    if (settings == null || selected == null) return;
    settings.lastMode = selected;
    widget.onSelected(selected);
  }
}
