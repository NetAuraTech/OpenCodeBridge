import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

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
/// wraps the screen in the app's [UncontrolledProviderScope], so both are
/// already there when it is up.
class ModeChoiceScreen extends ConsumerStatefulWidget {
  const ModeChoiceScreen({
    super.key,
    required this.onSelected,
    required this.serverModeSupported,
  });

  /// Called with the chosen mode when the user presses Start.
  final ValueChanged<AppMode> onSelected;

  /// Whether server mode can run on this host (issue #538's phase-1 gate):
  /// when `false`, the server radio is disabled with a visible explanation
  /// and Start launches client mode. The screen stays dumb — the composition
  /// root injects the host's answer (a small platform-check-free predicate
  /// today, the host-platform adapter #537's seam later), so the gate is a
  /// host fact, never a platform check hidden in the presentation.
  final ServerModeSupported serverModeSupported;

  @override
  ConsumerState<ModeChoiceScreen> createState() => _ModeChoiceScreenState();
}

class _ModeChoiceScreenState extends ConsumerState<ModeChoiceScreen> {
  /// The user's current choice: the persisted previous mode (the settings
  /// provider) or the first-launch default, set on the first build.
  AppMode? _selected;

  /// First-launch default: the serving desktop serves (an unsupported host
  /// falls back to the client preselection in [build] — the gate).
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
    // The phase-1 server gate (issue #538): an unsupported host disables the
    // server radio with a visible explanation; a persisted server mode falls
    // back to the client preselection so Start never launches a gated mode.
    final serverSupported = widget.serverModeSupported();
    _selected ??= settings.lastMode ?? _defaultMode;
    if (!serverSupported && _selected == AppMode.server) {
      _selected = AppMode.client;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('OpenCodeBridge')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'How do you want to run?',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 4),
              Text(
                'Your choice is preselected at the next launch.',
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
                      enabled: serverSupported,
                      title: const Text('Server'),
                      subtitle: Text(
                        serverSupported
                            ? 'Host the bridge on this machine (localhost '
                                  'only, remote through the tunnel).'
                            : 'Server mode is not supported on this host '
                                  'yet.',
                      ),
                    ),
                    RadioListTile<AppMode>(
                      value: AppMode.client,
                      title: const Text('Client'),
                      subtitle: const Text(
                        'Connect to a bridge at the tunnel URL from Settings.',
                      ),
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
              FilledButton(onPressed: _start, child: const Text('Start')),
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
