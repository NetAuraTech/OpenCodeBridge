import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/theme.dart';

void main() {
  group('the app themes (issue #49)', () {
    test('the light theme keeps the stock Material light scheme', () {
      // The documented invariant: the app never repaints the scheme —
      // only the mockup button family (#917 follow-up) rides on top of
      // the stock theme.
      expect(lightTheme.colorScheme, equals(ThemeData.light().colorScheme));
    });

    test('the dark theme keeps the stock Material dark scheme', () {
      expect(darkTheme.colorScheme, equals(ThemeData.dark().colorScheme));
    });

    test('the mockup button family rides on every button kind', () {
      // The #917 follow-up: the rounded-rectangle shape and the compact
      // label padding on every button kind, in both themes.
      for (final theme in [lightTheme, darkTheme]) {
        for (final style in [
          theme.filledButtonTheme.style,
          theme.outlinedButtonTheme.style,
          theme.textButtonTheme.style,
        ]) {
          expect(
            style?.padding?.resolve(const <WidgetState>{}),
            const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          );
          final shape = style?.shape?.resolve(const <WidgetState>{});
          expect(shape, isA<RoundedRectangleBorder>());
          expect(
            (shape as RoundedRectangleBorder).borderRadius,
            BorderRadius.circular(mockupButtonRadius),
          );
        }
      }
    });

    testWidgets('appMaterialApp hands its mode through to the MaterialApp', (
      tester,
    ) async {
      await tester.pumpWidget(
        appMaterialApp(ThemeMode.light, const SizedBox()),
      );
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);
      expect(app.theme, equals(lightTheme));
      expect(app.darkTheme, equals(darkTheme));
    });
  });
}
