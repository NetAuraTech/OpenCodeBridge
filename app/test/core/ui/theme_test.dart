import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/theme.dart';

void main() {
  group('the app themes (issue #49)', () {
    test('the light theme is the stock Material light theme', () {
      // The documented invariant: the light theme is exactly what the app
      // rendered before the theme choice existed.
      expect(lightTheme, equals(ThemeData.light()));
    });

    test('the dark theme is the stock Material dark theme', () {
      expect(darkTheme, equals(ThemeData.dark()));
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
