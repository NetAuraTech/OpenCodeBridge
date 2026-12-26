// The structured view's one row of the chat list: it renders a row projection (issue #283) and nothing
// else - no role classification of its own.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _Row - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

import '../../model/row_projection.dart';
import 'compaction_pane.dart';
import 'message_pane.dart';
import 'retry_notice.dart';
import 'turn_failure_block.dart';
import 'turn_stopped_line.dart';
import 'turn_stats_footer.dart';

/// One row of the chat list (issue #283): renders a [RowProjection] — the
/// derived what-the-row-carries — and nothing else. The classification that
/// decides which children a row carries lives in the projection
/// ([computeRowProjections]); this widget contains no role classification
/// cascade. The in-flow lines ride their row in the order the projection
/// carries them: the "Turn stopped" line, the provider retry line, the
/// terminal failure block, and finally the turn-stats footer.
class MessageRow extends StatelessWidget {
  const MessageRow({
    super.key,
    required this.projection,
    required this.onCopy,
    this.onOrb = false,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// The row's projection: its kind, its in-flow lines, its footer (and its
  /// live flag), its in-flight flags, and its copy-key eligibility.
  final RowProjection projection;

  /// Puts the row's plain text on the clipboard (issue #198); offered to
  /// the panes only when [RowProjection.copyKey] is set.
  final Future<void> Function() onCopy;

  /// True when the viewed session lives on an orb (issue #761): passed
  /// through to the [MessagePane], which attributes the user-role rows to
  /// the host instead of the human. The row itself classifies nothing.
  final bool onOrb;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final projection = this.projection;
    final footer = TurnStatsFooter(
      label: projection.footer,
      active: projection.live,
    );
    final copyKey = projection.copyKey;
    final copy = copyKey == null ? null : onCopy;
    switch (projection.kind) {
      case RowKind.idleMarker:
        // The turn-boundary marker carries no content of its own — unless
        // the Turn it closed carries an in-flow line:
        //  - a neutral "Turn stopped" line when the turn was interrupted
        //    (issue #206, matching #164) — a stop is not a failure;
        //  - the terminal error block (issue #157) when the failed Turn's
        //    error rides on the marker itself (the non-retryable case,
        //    probe Q3: no assistant row exists to carry it).
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (projection.stopped) TurnStoppedLine(l10n: l10n),
            if (projection.failure != null)
              TurnFailureBlock(failure: projection.failure!, l10n: l10n),
            footer,
          ],
        );
      case RowKind.compactionMarker:
        // The marker's copy button (issue #198): only when it carries a
        // summary.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CompactionPane(
              message: projection.message,
              inFlight: projection.compactionInFlight,
              copyKey: copyKey,
              onCopy: copy,
              l10n: l10n,
            ),
            footer,
          ],
        );
      case RowKind.messageRow:
        final failure = projection.failure;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MessagePane(
              message: projection.message,
              inFlight: projection.inFlight,
              onOrb: onOrb,
              copyKey: copyKey,
              onCopy: copy,
              l10n: l10n,
            ),
            // The row's in-flow status lines (issue #206), rendered from the
            // loaded row itself — the durable state is the source of truth,
            // so a turn launched or settled by another client shows its
            // line as soon as the history is read:
            //  - the in-flight provider retry (issue #156): the amber
            //    `Retry due · attempt N · …` line, present only while the
            //    row carries a `retry` — gone (no trace) the moment it
            //    clears;
            //  - the terminal error block (issue #157) when the failed
            //    Turn's terminal error rides on this row (the exhausted-
            //    retry case, probe Q3: the assistant's terminal error,
            //    content was attempted).
            if (projection.retry != null)
              RetryNotice(retry: projection.retry!, l10n: l10n),
            if (failure != null) TurnFailureBlock(failure: failure, l10n: l10n),
            footer,
          ],
        );
    }
  }
}
