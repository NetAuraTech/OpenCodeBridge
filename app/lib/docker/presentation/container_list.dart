import 'package:material_ui/material_ui.dart';

import '../../core/ui/components/app_card.dart';
import '../../core/ui/components/status_pill.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../model/container.dart';

/// The card-grid geometry of the Docker tab's two sections (issue #918 — the
/// Orbs tab's responsive idiom): the cards read two-up on a wide surface and
/// collapse to a single column when narrow. The spacing is the app's gap unit
/// ([mockupSpacing]), the one rhythm every gap carries.
const double dockerGridPadding = mockupSpacing;

/// The width a card needs to read beside its sibling — the compose project
/// card's width; two columns need twice it plus the grid's padding.
const double dockerGridCardWidth = 280;

/// The container card's compact width (the mockup's container cards — the
/// #918 follow-up): a compact card carrying the state dot, the name, the
/// uptime and the « state · image » line, so several read per row on a wide
/// surface instead of the compose card's two-up width.
const double dockerCompactCardWidth = 190;

/// The grid's column count for a surface [maxWidth] (issue #918): the cards
/// flow at [cardWidth], capped at [maxColumns] when one is given — the
/// compose section reads two-up at most (issue #918's default), the
/// container cards flow several per row (the mockup's compact cards, the
/// #918 follow-up). One column when narrow — the same responsive idiom as
/// the Orbs tab's [LayoutBuilder].
int dockerGridColumns(
  double maxWidth, {
  double cardWidth = dockerGridCardWidth,
  int? maxColumns,
}) {
  final fitted = (maxWidth - dockerGridPadding * 3) ~/ cardWidth;
  var columns = fitted < 2 ? 1 : fitted;
  if (maxColumns != null && columns > maxColumns) columns = maxColumns;
  return columns;
}

/// The Docker tab's card grid: [cards] laid out in rows of
/// [dockerGridColumns] columns (issue #918). The cards carry their own margin
/// (half the padding), so the gaps land at [dockerGridPadding] and the grid's
/// edges align with the section titles' padding. The defaults are the compose
/// section's geometry (the two-up cap); the container cards pass the compact
/// width with no cap so they flow several per row (the mockup, the #918
/// follow-up).
Widget dockerCardGrid({
  required double maxWidth,
  required List<Widget> cards,
  double cardWidth = dockerGridCardWidth,
  int? maxColumns = 2,
}) {
  final columns = dockerGridColumns(
    maxWidth,
    cardWidth: cardWidth,
    maxColumns: maxColumns,
  );
  final rows = <Widget>[];
  for (var start = 0; start < cards.length; start += columns) {
    final row = <Widget>[];
    for (var slot = 0; slot < columns; slot++) {
      final index = start + slot;
      // A short last row keeps the card's column width (an empty slot holds
      // the space instead of stretching the card).
      row.add(
        Expanded(
          child: index < cards.length ? cards[index] : const SizedBox.shrink(),
        ),
      );
    }
    // Equal heights in a row (the #918 follow-up): IntrinsicHeight sizes the
    // row to its tallest card and stretch makes every card fill it — the card
    // surface grows downward only (its content stays top-aligned, the spare
    // height collects at the card's bottom).
    rows.add(
      IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: row,
        ),
      ),
    );
  }
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: dockerGridPadding / 2),
    child: Column(children: rows),
  );
}

/// One container card of the Docker tab's Containers section (issue #918's
/// mockup, the follow-up): the state dot + the name (w600) with the uptime
/// on the right, and the state word + " · " + the image — one outline line,
/// the mockup's `actif · orborbit-dev-…` prefix. Tapping the card opens the
/// detail.
///
/// One piece of the Docker tab's presentation (issue #465's decomposition):
/// a pure card widget — the tab wires the tap (opening the detail) and reads
/// the rows from the tab's per-tab state.
class DockerContainerCard extends StatelessWidget {
  const DockerContainerCard({
    super.key,
    required this.container,
    required this.onTap,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final DockerContainer container;
  final VoidCallback onTap;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        // The card's tap ink stays off (issue #926's review): the shell
        // Material would paint the splash where the opaque Container used
        // to hide it — the card reads its tap by opening the detail.
        splashFactory: NoSplash.splashFactory,
        child: Padding(
          padding: const EdgeInsets.all(dockerGridPadding / 2),
          child: AppCard(
            key: ValueKey('container-${container.name}'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Row 1 (the mockup): the state dot + the name on the left,
                // the uptime on the right.
                Row(
                  children: [
                    StatusDot(
                      key: ValueKey(
                        'container-state-${container.name}-${container.state.wire}',
                      ),
                      color: stateColor(container.state),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        container.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (container.uptime != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        container.uptime!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: scheme.outline),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                // Row 2 (the mockup): the state word as the state · image
                // prefix — one outline line, ellipsis. The state word carries
                // the state the pill used to; the dot carries its color.
                Text(
                  '${l10n.dockerState(container.state)} · ${container.image}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The shared state→color mapping of the Docker tab's presentation (the
/// container card's dot, the compose service rows' dot, and the detail
/// badge agree on it).
Color stateColor(DockerState state) => switch (state) {
  DockerState.running => Colors.green,
  DockerState.paused => Colors.orange,
  DockerState.restarting => Colors.blue,
  DockerState.dead => Colors.red,
  _ => Colors.grey,
};
