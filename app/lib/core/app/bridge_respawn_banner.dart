import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_providers.dart';

/// The visible bounded auto-respawn notice (issue #834): the banner the
/// shell shows while the app-owned bridge child is being restarted
/// automatically and after the restart succeeds ("Bridge restarted
/// (attempt 1/3)"). It is informational — no manual action — while the
/// terminal failure after the cap falls back to [BridgeDownBanner].
///
/// The state lives on the kept-alive [bridgeRespawnProvider]; the root owns
/// it from the launcher's respawn events. Client mode never shows it (there
/// is no local bridge to restart).
class BridgeRespawnBanner extends ConsumerWidget {
  const BridgeRespawnBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(bridgeRespawnProvider);
    if (notice == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('bridge-respawn-banner'),
      color: scheme.secondaryContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(
                notice.isRestarting ? Icons.sync : Icons.check_circle_outline,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  notice.message,
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
