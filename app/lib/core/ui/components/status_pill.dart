import 'package:material_ui/material_ui.dart';

// The app's status chips (issue #926): the three small state carriers the
// surfaces share — the pill (the state word on a rounded chip, the orb card
// and the container detail's header), the dot (the 8px colored circle the
// docker rows and the orb detail's session rows lead with), and the badge
// (the small tappable chip the orb card's PR marker carries). The caller
// resolves the color and the label (the localized state word) — the chips
// carry no vocabulary of their own.

/// The status pill: the state word on a rounded chip — the background a
/// low-opacity tint of the state color, the text the state color. It replaces
/// the state dot and the separate state-word row it stands in for.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color});

  /// The state word (the caller resolves it through the locale).
  final String label;

  /// The state's color — the chip's tint and its text.
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: color),
    ),
  );
}

/// The state dot: the 8px colored circle the compose service rows, the
/// container card, and the orb detail's session rows lead with.
class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// The badge: the small tappable chip (the orb card's PR marker — tapping it
/// opens the PR in an external browser). [onTap] `null` renders it inert.
/// Named [StatusBadge], not `Badge`: `material_ui` exports its own `Badge`,
/// and a file importing both libraries would hit an ambiguous import.
class StatusBadge extends StatelessWidget {
  const StatusBadge({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
  });

  /// The leading icon (the orb card's link glyph).
  final Widget icon;

  /// The badge's label (the caller resolves it — the orb card's `PR`).
  final String label;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(width: 3),
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    ),
  );
}
