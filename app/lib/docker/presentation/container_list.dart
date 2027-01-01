import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../model/container.dart';

/// The card-grid geometry of the Docker tab's two sections (issue #918 — the
/// Orbs tab's responsive idiom): the cards read two-up on a wide surface and
/// collapse to a single column when narrow.
const double dockerGridPadding = 12;

/// The width a card needs to read beside its sibling — the Orbs tab's card
/// width; two columns need twice it plus the grid's padding.
const double dockerGridCardWidth = 280;

/// The grid's column count for a surface [maxWidth] (issue #918): two columns
/// once two cards fit side by side, one when narrow — the same responsive
/// idiom as the Orbs tab's [LayoutBuilder].
int dockerGridColumns(double maxWidth) =>
    (maxWidth - dockerGridPadding * 3) ~/ dockerGridCardWidth < 2 ? 1 : 2;

/// The Docker tab's card grid: [cards] laid out in rows of
/// [dockerGridColumns] columns (issue #918). The cards carry their own margin
/// (half the padding), so the gaps land at [dockerGridPadding] and the grid's
/// edges align with the section titles' padding.
Widget dockerCardGrid({required double maxWidth, required List<Widget> cards}) {
  final columns = dockerGridColumns(maxWidth);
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
    rows.add(Row(children: row));
  }
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: dockerGridPadding / 2),
    child: Column(children: rows),
  );
}

/// One container card of the Docker tab's Containers section (issue #918's
/// mockup): the name (w600) with the [state pill] on the right — the state
/// word on a low-opacity tint of the state color, the row's dot's replacement
/// — the image (outline) below, and the uptime — or the state word when there
/// is no uptime — on the right. Tapping the card opens the detail.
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
        child: Container(
          key: ValueKey('container-${container.name}'),
          margin: const EdgeInsets.all(dockerGridPadding / 2),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      container.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusPill(state: container.state, l10n: l10n),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      container.image,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: scheme.outline),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    container.uptime ?? l10n.dockerState(container.state),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: scheme.outline),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The container's state pill (issue #918's mockup): the state word on a
/// low-opacity tint of the state color, the text in the state color — the
/// row's dot's replacement. The tint reads in both themes through the shared
/// [stateColor] mapping (the detail badge's tint idiom).
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.state, required this.l10n});

  final DockerState state;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final color = stateColor(state);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        l10n.dockerState(state),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// The shared state→color mapping of the Docker tab's presentation (the
/// container card's pill and the detail badge agree on it).
Color stateColor(DockerState state) => switch (state) {
  DockerState.running => Colors.green,
  DockerState.paused => Colors.orange,
  DockerState.restarting => Colors.blue,
  DockerState.dead => Colors.red,
  _ => Colors.grey,
};
