import 'package:material_ui/material_ui.dart';

/// The app's themes (issue #49): the stock Material light and dark themes,
/// picked by the persisted theme choice. The light one is exactly what the
/// app rendered before the choice existed.
final ThemeData lightTheme = ThemeData.light();
final ThemeData darkTheme = ThemeData.dark();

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
