import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// The app's button family (issue #926): the one button widget every
/// presentation surface renders through — the filled primary, the outlined
/// secondaries, the danger pair (outlined in the error color for the routine
/// destructive actions, plain text in it for the card's Force delete), and
/// the plain text button — so the family's weight (the rounded rectangle
/// shape, the label's padding, the compact minimum height) is carried once,
/// here, instead of re-declared at every call site.
///
/// The geometry mirrors the theme's button-family tokens exactly (the
/// [mockupButtonRadius] shape, the label padding, the compact height of the
/// theme's button styles), so the themed app reads unchanged — the widget
/// carries them explicitly because the widget tests pump a stock
/// [MaterialApp], where the theme's tokens would not apply and the M3
/// default 40px buttons would overflow the fixed card rows.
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
  /// the [outlined] secondary, [danger] (outlined in the error color),
  /// [dangerText] (plain text in the error color — the orb card's Force
  /// delete), and the plain [text] button.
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

  // The family's geometry — the theme's button-family tokens, carried on the
  // widget so the themed app and the stock-theme tests render it alike.
  static const RoundedRectangleBorder _shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(mockupButtonRadius)),
  );
  static const EdgeInsets _padding = EdgeInsets.symmetric(
    horizontal: 18,
    vertical: 8,
  );
  static const Size _minimumSize = Size(0, 32);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textStyle = compact ? const TextStyle(fontSize: 12) : null;
    final style = switch (variant) {
      ActionButtonVariant.filled => FilledButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: _padding,
        minimumSize: _minimumSize,
      ),
      ActionButtonVariant.outlined => OutlinedButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: _padding,
        minimumSize: _minimumSize,
      ),
      ActionButtonVariant.danger => OutlinedButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: _padding,
        minimumSize: _minimumSize,
        foregroundColor: scheme.error,
        side: BorderSide(color: scheme.error),
      ),
      ActionButtonVariant.dangerText => TextButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: _padding,
        minimumSize: _minimumSize,
        foregroundColor: scheme.error,
      ),
      ActionButtonVariant.text => TextButton.styleFrom(
        textStyle: textStyle,
        shape: _shape,
        padding: _padding,
        minimumSize: _minimumSize,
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
      ActionButtonVariant.outlined =>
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
      ActionButtonVariant.danger =>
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
      ActionButtonVariant.text =>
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
/// daemon stop, the profile and preset deletes), [dangerText] (plain text in
/// the error color — the orb card's Force delete, which reads as a risk and
/// not as a routine action), and the plain [text] button.
enum ActionButtonVariant { filled, outlined, danger, dangerText, text }
