import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// The app's button family (issue #926): the one button widget every
/// presentation surface renders through — the filled primary, the outlined
/// secondaries, and the danger pair (outlined in the error color for the
/// routine destructive actions, plain text in it for the card's Force
/// delete) — so the family's weight (the rounded rectangle shape, the
/// label's padding, the compact minimum height) is carried once, here,
/// instead of re-declared at every call site.
///
/// The geometry reads the theme's button-family tokens ([mockupButtonRadius],
/// [mockupButtonPadding], [mockupButtonMinimumSize]) — the one source of
/// truth, so the widget family and the theme styles cannot silently diverge —
/// and carries them on the widget rather than resolving them through
/// [Theme.of], because the widget tests pump a stock [MaterialApp], where
/// the theme's tokens would not apply and the M3 default 40px buttons would
/// overflow the fixed card rows.
///
/// [compact] carries the compact label size (12px) the dense surfaces use
/// (the orb card's actions, the docker rows, the compose buttons, the
/// presets panel); the rest keep the theme's default label size. [icon]
/// renders the `.icon` variant (the leading-icon buttons — the rebuild
/// control, the New preset action); [child] carries the label or the busy
/// spinner (the spinner sizes vary per surface, so the caller builds it).
///
/// [buttonKey] lands on the rendered button, never on [ActionButton] itself:
/// the finders keep finding the button widget they always found (the tests
/// read its type and its `onPressed` through the key).
class ActionButton extends StatelessWidget {
  // The key lands on the rendered button, not on this widget (see the class
  // doc): exposing it as the widget's own `key` would put it on this widget's
  // element, where the finders would match the wrapper instead of the button.
  // ignore: use_key_in_widget_constructors
  const ActionButton({
    required this.variant,
    required this.child,
    this.icon,
    this.onPressed,
    this.compact = false,
    this.buttonKey,
  });

  /// Where the button sits in the family's hierarchy: the [filled] primary,
  /// the [outlined] secondary, [danger] (outlined in the error color), and
  /// [dangerText] (plain text in the error color — the orb card's Force
  /// delete).
  final ActionButtonVariant variant;

  /// The button's content: the label [Text], or the busy spinner.
  final Widget child;

  /// The leading icon, when the button carries one (the `.icon` variant).
  final Widget? icon;

  final VoidCallback? onPressed;

  /// The compact label size (12px) the dense surfaces carry.
  final bool compact;

  /// The rendered button's key (see the class doc — it never lands on
  /// [ActionButton] itself).
  final Key? buttonKey;

  // The family's shape — the theme's [mockupButtonRadius] token; the padding
  // and the minimum height read the theme's [mockupButtonPadding] /
  // [mockupButtonMinimumSize] tokens straight in the styles below.
  static const RoundedRectangleBorder _shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(mockupButtonRadius)),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textStyle = compact ? const TextStyle(fontSize: 12) : null;
    final style = switch (variant) {
      ActionButtonVariant.filled => FilledButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
      ),
      ActionButtonVariant.outlined => OutlinedButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
      ),
      ActionButtonVariant.danger => OutlinedButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
        foregroundColor: scheme.error,
        side: BorderSide(color: scheme.error),
      ),
      ActionButtonVariant.dangerText => TextButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
        foregroundColor: scheme.error,
      ),
    };
    final leading = icon;
    return switch (variant) {
      ActionButtonVariant.filled =>
        leading == null
            ? FilledButton(
                key: buttonKey,
                onPressed: onPressed,
                style: style,
                child: child,
              )
            : FilledButton.icon(
                key: buttonKey,
                onPressed: onPressed,
                icon: leading,
                label: child,
                style: style,
              ),
      // The outlined secondary and the outlined danger render the same
      // button kind — their difference is the style above (the error color
      // and the side).
      ActionButtonVariant.outlined || ActionButtonVariant.danger =>
        leading == null
            ? OutlinedButton(
                key: buttonKey,
                onPressed: onPressed,
                style: style,
                child: child,
              )
            : OutlinedButton.icon(
                key: buttonKey,
                onPressed: onPressed,
                icon: leading,
                label: child,
                style: style,
              ),
      ActionButtonVariant.dangerText =>
        leading == null
            ? TextButton(
                key: buttonKey,
                onPressed: onPressed,
                style: style,
                child: child,
              )
            : TextButton.icon(
                key: buttonKey,
                onPressed: onPressed,
                icon: leading,
                label: child,
                style: style,
              ),
    };
  }
}

/// Where an action button sits in the family's hierarchy (issue #926): the
/// [filled] primary (the one action the state makes meaningful), the
/// [outlined] secondaries, [danger] (outlined in the error color — the
/// destructive routine actions: the container detail's stop, the tunnel
/// daemon stop, the profile and preset deletes), and [dangerText] (plain text
/// in the error color — the orb card's Force delete, which reads as a risk
/// and not as a routine action).
enum ActionButtonVariant { filled, outlined, danger, dangerText }
