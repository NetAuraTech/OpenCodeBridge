import 'package:material_ui/material_ui.dart';

import '../../core/ui/theme.dart';

/// The settings page's card shell (the mockup follow-up): the same surface
/// as the other tabs' cards — low surface, hairline border, 12px radius, the
/// app's card padding — with the mockup's semibold title over the content.
/// The sections of the settings tabs that answer for themselves (notify,
/// tunnel, bridge profiles) render their own cards through this shell, so
/// the whole settings page reads as one family of cards.
///
/// A [Material] carries the shell's fill so the tiles inside (the radio and
/// checkbox rows) paint their ink on it — a colored [Container] would hide
/// their splashes (the framework's debug assertion).
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.5 * mockupPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: mockupSpacing),
            child,
          ],
        ),
      ),
    );
  }
}

/// The settings page's input idiom (the mockup): the label above the field,
/// the field an outlined rounded box. [child] is the field itself (a
/// [TextField] or the dropdown's bordered container); its decoration must
/// use [settingsFieldBorder] so every field reads the same.
class SettingsField extends StatelessWidget {
  const SettingsField({
    super.key,
    required this.label,
    required this.child,
    this.fill = false,
  });

  final String label;
  final Widget child;

  /// When true the field expands to fill the parent's height — use it in a
  /// stretch row wrapped in an [IntrinsicHeight] so sibling fields of
  /// different intrinsic heights (a dropdown beside text fields) share one
  /// height. The parent must give a bounded height ([Expanded] needs it).
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: scheme.outline)),
        const SizedBox(height: mockupPadding / 2),
        if (fill) Expanded(child: child) else child,
      ],
    );
  }
}

/// The fill the settings fields carry: the app's background color, not the
/// card's surface — the field reads as a well of the page inside the card
/// (the mockup), in both themes.
Color settingsFieldFill(BuildContext context) =>
    Theme.of(context).colorScheme.surface;

/// The outlined, rounded border the settings fields use (the mockup): the
/// hairline outline at the button radius, so the fields sit in the same
/// visual family as the buttons and cards.
OutlineInputBorder settingsFieldBorder(BuildContext context) =>
    OutlineInputBorder(
      borderRadius: BorderRadius.circular(mockupButtonRadius),
      borderSide: BorderSide(
        color: Theme.of(context).colorScheme.outlineVariant,
      ),
    );
