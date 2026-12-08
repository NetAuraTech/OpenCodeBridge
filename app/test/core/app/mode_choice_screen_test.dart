import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/app/mode_choice_screen.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppMode? groupValue(WidgetTester tester) => tester
    .widget<RadioGroup<AppMode>>(find.byType(RadioGroup<AppMode>))
    .groupValue;

void main() {
  group('ModeChoiceScreen', () {
    testWidgets('defaults to server when no mode was chosen before', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            appModeProvider.overrideWithValue(const AppModeEntry()),
          ],
          child: MaterialApp(home: ModeChoiceScreen(onSelected: (m) {})),
        ),
      );
      expect(groupValue(tester), AppMode.server);
    });

    testWidgets('preselects the persisted mode', (tester) async {
      SharedPreferences.setMockInitialValues(const {
        SettingsRepository.keyLastMode: 'client',
      });
      final settings = await SettingsRepository.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            appModeProvider.overrideWithValue(const AppModeEntry()),
          ],
          child: MaterialApp(home: ModeChoiceScreen(onSelected: (m) {})),
        ),
      );
      expect(groupValue(tester), AppMode.client);
    });

    testWidgets('Start persists the chosen mode and reports it', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      AppMode? reported;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            appModeProvider.overrideWithValue(const AppModeEntry()),
          ],
          child: MaterialApp(
            home: ModeChoiceScreen(onSelected: (m) => reported = m),
          ),
        ),
      );

      // Switch to client, then start.
      await tester.tap(find.text('Client'));
      await tester.pump();
      await tester.tap(find.text('Start'));
      await tester.pump();

      expect(reported, AppMode.client);
      expect(settings.lastMode, AppMode.client);
      expect((await SettingsRepository.load()).lastMode, AppMode.client);
    });

    testWidgets('shows the server start error and keeps the screen', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      AppMode? reported;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            // The mode entry's server error: the previous start failed, so
            // the screen is up and shows the reason.
            appModeProvider.overrideWithValue(
              const AppModeEntry(serverError: 'port 48201 is already in use'),
            ),
          ],
          child: MaterialApp(
            home: ModeChoiceScreen(onSelected: (m) => reported = m),
          ),
        ),
      );
      expect(find.text('port 48201 is already in use'), findsOneWidget);
      expect(reported, isNull);
    });

    testWidgets('server mode is always selectable: the phase-1 gate is removed '
        '(issue #544)', (tester) async {
      SharedPreferences.setMockInitialValues(const {
        SettingsRepository.keyLastMode: 'server',
      });
      final settings = await SettingsRepository.load();
      AppMode? reported;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            appModeProvider.overrideWithValue(const AppModeEntry()),
          ],
          child: MaterialApp(
            home: ModeChoiceScreen(onSelected: (m) => reported = m),
          ),
        ),
      );

      // No "not supported on this host" explanation anywhere: server mode
      // runs on every desktop host now (Linux and Windows).
      expect(find.textContaining('not supported on this host'), findsNothing);
      // The server radio is enabled (no gate: `enabled` defaults to true).
      final serverTile = find.ancestor(
        of: find.text('Server'),
        matching: find.byType(RadioListTile<AppMode>),
      );
      expect(
        tester.widget<RadioListTile<AppMode>>(serverTile).enabled ?? true,
        isTrue,
      );
      // The persisted server mode preselects server, and Start launches it.
      expect(groupValue(tester), AppMode.server);
      await tester.tap(find.text('Start'));
      await tester.pump();
      expect(reported, AppMode.server);
    });
  });
}
