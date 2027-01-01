import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';
import '../../../core/ui/theme.dart';

import '../../model/pending_prompt.dart';

/// The pending (undelivered) prompts for the open session (issue #778):
/// prompts sent while the bridge was unreachable, persisted client-side and
/// shown until cancelled or replayed (#779). One row per pending prompt,
/// each cancellable before replay.
class PendingPromptPanel extends StatelessWidget {
  const PendingPromptPanel({
    super.key,
    required this.pending,
    required this.onCancel,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// This session's undelivered prompts; empty renders nothing.
  final List<PendingPrompt> pending;

  /// Cancels a pending prompt by id.
  final void Function(String promptId) onCancel;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    if (pending.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('pending-prompt-panel'),
      margin: const EdgeInsets.fromLTRB(
        2 * mockupPadding,
        mockupSpacing,
        2 * mockupPadding,
        mockupSpacing,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final prompt in pending)
            Padding(
              key: ValueKey('pending-prompt-row-${prompt.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.schedule, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.t(AppStringKey.pendingNotDelivered),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        key: ValueKey('pending-prompt-cancel-${prompt.id}'),
                        onPressed: () => onCancel(prompt.id),
                        child: Text(l10n.t(AppStringKey.cancel)),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 26, top: 4),
                    child: Text(
                      prompt.text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
