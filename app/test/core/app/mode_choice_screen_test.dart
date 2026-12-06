import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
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
      // The default predicate answers from the host platform; the test host
      // is not Linux, so pin the Linux host the "server default" describes.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            appModeProvider.overrideWithValue(const AppModeEntry()),
          ],
          child: MaterialApp(
            home: ModeChoiceScreen(
              onSelected: (m) {},
              serverModeSupported: () => true,
            ),
          ),
        ),
      );
      expect(groupValue(tester), AppMode.server);
      debugDefaultTargetPlatformOverride = null;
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
          child: MaterialApp(
            home: ModeChoiceScreen(
              onSelected: (m) {},
              serverModeSupported: () => true,
            ),
          ),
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
            home: ModeChoiceScreen(
              onSelected: (m) => reported = m,
              serverModeSupported: () => true,
            ),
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
            home: ModeChoiceScreen(
              onSelected: (m) => reported = m,
              serverModeSupported: () => true,
            ),
          ),
        ),
      );
      expect(find.text('port 48201 is already in use'), findsOneWidget);
      expect(reported, isNull);
    });

    testWidgets(
      'with the server mode unsupported it disables and explains server '
      '(issue #538)',
      (tester) async {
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
              home: ModeChoiceScreen(
                onSelected: (m) => reported = m,
                serverModeSupported: () => false,
              ),
            ),
          ),
        );

        // The visible explanation is on the screen (phase-1 gate: the user
        // is never left with a silently broken server).
        expect(
          find.textContaining('not supported on this host'),
          findsOneWidget,
        );

        // The server radio is disabled: tapping it does not select it.
        final serverTile = find.ancestor(
          of: find.text('Server'),
          matching: find.byType(RadioListTile<AppMode>),
        );
        expect(
          tester.widget<RadioListTile<AppMode>>(serverTile).enabled,
          isFalse,
        );
        await tester.tap(serverTile, warnIfMissed: false);
        await tester.pump();

        // A persisted server mode falls back to client on an unsupported
        // host: the preselection shows client (the only runnable mode), and
        // Start launches it, not a broken server.
        expect(groupValue(tester), AppMode.client);
        await tester.tap(find.text('Start'));
        await tester.pump();
        expect(reported, AppMode.client);
      },
    );

    testWidgets(
      'with the server mode supported it stays selectable (issue #538)',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {
          SettingsRepository.keyLastMode: 'server',
        });
        final settings = await SettingsRepository.load();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appSettingsProvider.overrideWithValue(settings),
              appModeProvider.overrideWithValue(const AppModeEntry()),
            ],
            child: MaterialApp(
              home: ModeChoiceScreen(
                onSelected: (m) {},
                serverModeSupported: () => true,
              ),
            ),
          ),
        );
        expect(find.textContaining('not supported on this host'), findsNothing);
        final serverTile = find.ancestor(
          of: find.text('Server'),
          matching: find.byType(RadioListTile<AppMode>),
        );
        expect(
          tester.widget<RadioListTile<AppMode>>(serverTile).enabled,
          isTrue,
        );
        expect(groupValue(tester), AppMode.server);
      },
    );
  });
}
