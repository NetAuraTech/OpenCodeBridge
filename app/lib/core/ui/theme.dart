import 'package:material_ui/material_ui.dart';

/// The app's themes (issue #49): the stock Material light and dark themes,
/// picked by the persisted theme choice, with the #917/#918 mockup
/// follow-up's design tokens: the buttons read as rounded rectangles (the
/// mockup's button family) instead of the M3 default stadium (capsule)
/// shape, and every input in the app reads as the mockup's outlined,
/// page-colored rounded box — in both themes.
final ThemeData lightTheme = _withMockupButtonFamily(ThemeData.light());
final ThemeData darkTheme = _withMockupButtonFamily(ThemeData.dark());

/// The mockup's button family token (the #917 follow-up): the rounded
/// rectangle shape and the label's padding live here, on every button kind,
/// so the filled primary, the outlined secondaries and the plain danger text
/// share one weight — the widget styles carry only what varies (the text
/// style), and the label keeps a comfortable margin inside every button.
const double mockupButtonRadius = 8;

/// The mockup's button family geometry (the #917 follow-up): the label's
/// padding and the compact minimum height every button kind carries. The
/// one source the button family widget (`ActionButton`) reads too — the
/// theme styles and the widget family share the token, so neither can
/// silently diverge when one is edited.
const EdgeInsets mockupButtonPadding = EdgeInsets.symmetric(
  horizontal: 18,
  vertical: 8,
);
const Size mockupButtonMinimumSize = Size(0, 32);

/// The app's **gap unit** (the #917 follow-up): the one spacing value between
/// distinct elements — rows, sections, zones, a divider's breathing room —
/// in every tab, so the whole app breathes at a single rhythm (the same 8 the
/// button family's gaps carry). Use it for every gap between separate elements;
/// the tight couplings *inside* one row (a state dot to its label, an icon to
/// its text) keep their own small value — they are one unit, not a gap.
const double mockupSpacing = 8;

/// The app's **padding unit** (the #917 follow-up): the one padding value
/// around and inside the app's surfaces — a card's inner padding, a panel's
/// padding, the page's edge padding — derived by calculation wherever a
/// surface needs more or less of it: `0.5 * mockupPadding` (4, a tight
/// inset), `1.5 * mockupPadding` (12, a card's inner padding), `2 *
/// mockupPadding` (16, the page's edge). It stands beside [mockupSpacing]
/// as the app's second scaling knob: a future accessibility option that
/// scales the app moves these two variables — every gap and every surface
/// padding follows. The tight couplings inside one unit (a control's
/// internals, a label's own margin) stay as they are.
const double mockupPadding = 8;

/// The button family token on [base]: the [mockupButtonRadius] shape, the
/// label padding and the compact minimum height — never a hardcoded color,
/// so both themes keep reading the stock scheme.
ThemeData _withMockupButtonFamily(ThemeData base) {
  final shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(mockupButtonRadius),
  );
  // The input family token (the #917 follow-up, app-wide): every field
  // reads as the settings page's inputs — an outlined rounded box at the
  // button radius in the hairline outline color, filled with the app's
  // background color (a well of the page, not the card's surface), compact
  // like the mockup's fields.
  final fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(mockupButtonRadius),
    borderSide: BorderSide(color: base.colorScheme.outlineVariant),
  );
  return base.copyWith(
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: shape,
        padding: mockupButtonPadding,
        minimumSize: mockupButtonMinimumSize,
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: base.colorScheme.surface,
      isDense: true,
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: fieldBorder,
    ),
  );
}

/// The app's [MaterialApp] (issue #49): the theme follows the persisted
/// choice; a changed choice rebuilds here and re-themes the whole app
/// live (no restart).
MaterialApp appMaterialApp(ThemeMode mode, Widget home) => MaterialApp(
  title: 'OpenCodeBridge',
  theme: lightTheme,
  darkTheme: darkTheme,
  themeMode: mode,
  home: home,
);
