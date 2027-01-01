import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// The app's labeled field (issue #926 — the settings page's input idiom,
/// generalized to every surface): the label above the field, the field an
/// outlined rounded box. [child] is the field itself (a [TextField] or the
/// dropdown's bordered container); its decoration must come from
/// [appFieldDecoration] so every field reads the same.
class LabeledField extends StatelessWidget {
  const LabeledField({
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

/// The fill the app's fields carry: the app's background color, not the
/// card's surface — the field reads as a well of the page inside the card
/// (the mockup), in both themes.
Color appFieldFill(BuildContext context) =>
    Theme.of(context).colorScheme.surface;

/// The outlined, rounded border the app's fields use (the mockup): the
/// hairline outline at the button radius, so the fields sit in the same
/// visual family as the buttons and cards.
OutlineInputBorder appFieldBorder(BuildContext context) => OutlineInputBorder(
  borderRadius: BorderRadius.circular(mockupButtonRadius),
  borderSide: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
);

/// The field decoration every field carries (issue #926): the fill, the
/// border in all three states, and the compact density — the theme's input
/// family token spelled out, so the stock-theme tests render the same field.
/// [helperText] (with [helperMaxLines]) and [hintText] are the optional
/// decorations the fields carry.
InputDecoration appFieldDecoration(
  BuildContext context, {
  String? helperText,
  int? helperMaxLines,
  String? hintText,
}) => InputDecoration(
  isDense: true,
  filled: true,
  fillColor: appFieldFill(context),
  border: appFieldBorder(context),
  enabledBorder: appFieldBorder(context),
  focusedBorder: appFieldBorder(context),
  helperText: helperText,
  helperMaxLines: helperMaxLines,
  hintText: hintText,
);
