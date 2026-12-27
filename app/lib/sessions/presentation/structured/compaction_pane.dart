// The structured view's one context-compaction marker of the history (endpoint 6): a divider between
// the compacted history and what followed, with the summary the compaction wrote.
// While the compaction runs its summary streams in token by token and the marker
// shows it.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _CompactionPane - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

import '../../model/message.dart';
import 'markdown.dart';

/// One context-compaction marker of the history (endpoint 6): a divider
/// between the compacted history and what followed, with the summary the
/// compaction wrote. While the compaction runs, its summary streams in token
/// by token (`session.compaction.delta`) and the marker shows it.
class CompactionPane extends StatelessWidget {
  const CompactionPane({
    super.key,
    required this.message,
    required this.inFlight,
    this.copyKey,
    this.onCopy,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final SessionMessage message;

  /// True while the session's compaction is streaming into this marker.
  final bool inFlight;

  /// The marker's copy button (issue #198), when the marker carries a
  /// summary and its index is known (see [_MessagePane.copyKey]).
  final String? copyKey;

  final Future<void> Function()? onCopy;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Divider(height: 1, color: scheme.outlineVariant)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (inFlight)
                      const SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      )
                    else
                      Icon(Icons.compress, size: 14, color: scheme.outline),
                    const SizedBox(width: 6),
                    Text(
                      inFlight
                          ? l10n.t(AppStringKey.compacting)
                          : l10n.t(AppStringKey.compactedContext),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.outline,
                      ),
                    ),
                    // The summary's copy button (issue #198), right of the
                    // label inside the divider's gap.
                    if (copyKey != null) ...[
                      const SizedBox(width: 6),
                      IconButton(
                        // The explicit `<String>` matters: the field is
                        // `String?`, and an inferred `ValueKey<String?>`
                        // would not match the `ValueKey<String>` the
                        // marker's copy key is searched by.
                        key: ValueKey<String>(copyKey!),
                        icon: const Icon(
                          Icons.copy_outlined,
                          size: 14,
                          color: Color(0xFF8F8F8F),
                        ),
                        tooltip: l10n.t(AppStringKey.copySummary),
                        splashRadius: 12,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: onCopy,
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(child: Divider(height: 1, color: scheme.outlineVariant)),
            ],
          ),
          if (message.text != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Markdown(
                data: message.text!,
                base: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}
