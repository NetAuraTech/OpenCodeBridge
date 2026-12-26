import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_providers.dart';
import '../../settings/settings_providers.dart';
import '../ui/locale.dart';

/// The visible bridge-down error surface (issue #513, ADR-0013's crash
/// policy): the banner the shell shows when the app-owned bridge child
/// process is unreachable — the child was up and died (crash, kill), or a
/// manual relaunch failed. It is **not** the discreet connection indicator
/// (the dot in the footer stays): this is the error state the ADR demands —
/// visible, with the **Relaunch bridge** action that spawns a fresh child
/// and reconnects the UI without an app restart.
///
/// The state lives on the kept-alive [bridgeStatusProvider] (the root owns
/// it: it knows the launcher's lifecycle and reads the connection monitor);
/// the shell reads it through `ref.watch`. Client mode never shows it —
/// there is no local bridge to relaunch (the root never reports the state
/// outside server mode).
class BridgeDownBanner extends ConsumerWidget {
  const BridgeDownBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = ref.watch(bridgeStatusProvider);
    if (error == null) return const SizedBox.shrink();
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.error_outline, color: scheme.onErrorContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  error.message,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonal(
                key: const ValueKey('bridge-relaunch-button'),
                onPressed: error.onRelaunch == null
                    ? null
                    : () => unawaited(error.onRelaunch!()),
                child: Text(l10n.t(AppStringKey.relaunchBridge)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
