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

    testWidgets('appMaterialApp picks the theme from the mode', (tester) async {
      await tester.pumpWidget(appMaterialApp(ThemeMode.dark, const SizedBox()));
      expect(
        Theme.of(tester.element(find.byType(SizedBox))).brightness,
        Brightness.dark,
      );
      await tester.pumpWidget(
        appMaterialApp(ThemeMode.light, const SizedBox()),
      );
      expect(
        Theme.of(tester.element(find.byType(SizedBox))).brightness,
        Brightness.light,
      );
    });
  });
}
