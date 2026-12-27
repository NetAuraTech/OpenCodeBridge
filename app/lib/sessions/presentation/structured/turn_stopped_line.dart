// The structured view's the neutral in-chat line of a STOPPED turn (issue #206): a plain "Turn
// stopped" line on the closing marker of an interrupted turn - deliberately
// distinct from the red failure block (a stop is not a failure).
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _TurnStoppedLine - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

/// The neutral in-chat line of a STOPPED turn (issue #206): on the closing
/// `idle` marker of a Turn whose `outcome` is `interrupted`, a plain "Turn
/// stopped" line — the in-chat half of issue #164's cancel outcome (whose push
/// reads "Turn stopped"). It is deliberately distinct from the red
/// [_TurnFailureBlock]: an interrupted turn is not a failure (the user stopped
/// it, or the turn was interrupted), so it carries no error block and no
/// provider copy. Rendered from the durable marker alone (like the failure
/// block), so a turn stopped from another client is visible as soon as the
/// history is read, and it survives a reopen. A succeeded Turn carries no line
/// of its own: its content and the frozen turn-stats footer already mark its
/// end.
class TurnStoppedLine extends StatelessWidget {
  const TurnStoppedLine({
    super.key,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('turn-stopped'),
      padding: const EdgeInsets.only(left: 4, top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.stop_circle_outlined, size: 16, color: scheme.outline),
          const SizedBox(width: 8),
          Text(
            l10n.t(AppStringKey.turnStopped),
            style: TextStyle(fontSize: 13, color: scheme.outline),
          ),
        ],
      ),
    );
  }
}
