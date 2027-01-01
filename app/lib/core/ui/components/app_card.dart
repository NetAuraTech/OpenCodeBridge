import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// The app's card padding (issue #926): the one inner padding every card
/// surface carries — the app's padding unit at 1.5x.
const double appCardPadding = 1.5 * mockupPadding;

/// The app's card shell (issue #926): the low surface, the hairline border at
/// the 12px radius, and the card padding — the one card every surface in the
/// app stands in (the settings sections, the container detail's cards, the
/// compose project cards, the container cards, the presets panel, the
/// invitation card and its mini-cards).
///
/// [highlighted] swaps the border for the amber one at twice the width (the
/// session → orb navigation's highlight on the orb card); [radius] drops
/// below the 12 default for the invitation's mini-cards. [title] is the
/// mockup's semibold heading over the content, at the app's gap unit below
/// it.
///
/// A [Material] carries the shell's fill so the tiles inside (the radio and
/// checkbox rows) paint their ink on it — a colored [Container] would hide
/// their splashes (the framework's debug assertion).
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    this.title,
    this.highlighted = false,
    this.radius = 12,
    required this.child,
  });

  /// The mockup's semibold heading over the content; `null` when the card
  /// carries its own header row (the orb card's, the presets panel's).
  final String? title;

  final Widget child;

  /// The amber highlight border (the orb card's session → orb highlight).
  final bool highlighted;

  /// The border's corner radius — 12 for every card, 10 for the invitation's
  /// mini-cards.
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final heading = title;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(
          color: highlighted ? Colors.amber : scheme.outlineVariant,
          width: highlighted ? 2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(appCardPadding),
        child: heading == null
            ? child
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    heading,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: mockupSpacing),
                  child,
                ],
              ),
      ),
    );
  }
}
