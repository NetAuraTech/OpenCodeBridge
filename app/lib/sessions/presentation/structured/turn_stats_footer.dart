// The structured view's a turn's stats footer (issue #121's frozen labels, issue #124's live one).
// While the turn is active the footer carries the activity indicator (issue #161)
// between the duration and the compaction count.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _TurnStatsFooter - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import 'turn_activity_indicator.dart';

/// The turn's stats footer (issue #121's frozen labels, issue #124's live
/// one): `duration · N compactions · X.X tok/s`, dimmed under the turn's
/// last row. While the Turn is Active ([active]) the footer carries the
/// activity indicator (issue #161) between the duration and the compaction
/// count — a track of small squares with a larger one ping-ponging across —
/// and the full live label (duration, compactions, and the throughput that
/// settles in as each step completes) is still shown. A `null` label renders
/// nothing (an empty row keeps the lazy list's item count stable).
class TurnStatsFooter extends StatelessWidget {
  const TurnStatsFooter({super.key, required this.label, this.active = false});

  final String? label;

  /// True for the LIVE footer (the newest turn, still running): the activity
  /// indicator (issue #161) rides between the duration and the compaction
  /// count. Frozen footers (closed turns) keep the plain, pre-joined label.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    if (label == null || label.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    // The live label is rendered as its parts so the indicator can ride
    // between them (between the duration and the compaction count, issue
    // #161); the frozen labels stay the plain, pre-joined string.
    final parts = active ? label.split(' · ') : <String>[label];
    final sepStyle = TextStyle(fontSize: 11, color: scheme.outline);
    Widget sep() => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text('·', style: sepStyle),
    );
    final children = <Widget>[
      for (var k = 0; k < parts.length; k++) ...[
        Text(parts[k], style: TextStyle(fontSize: 11, color: scheme.outline)),
        if (k == 0 && active) ...[
          // The activity indicator, its own field between the duration and
          // the compaction count, with a separator on each side.
          sep(),
          const Padding(
            padding: EdgeInsets.only(left: 6),
            child: TurnActivityIndicator(),
          ),
          sep(),
        ] else if (k < parts.length - 1)
          sep(),
      ],
    ];
    return Padding(
      // Sits under the turn's last message: the label hugs the message it
      // describes, and the pane's own bottom padding keeps the next turn
      // clear.
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        key: const ValueKey('turn-stats'),
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}
