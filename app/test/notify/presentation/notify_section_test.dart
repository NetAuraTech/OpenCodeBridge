/// The Settings tab's notifications section's tests (issue #710, spec
/// #698): the section moved out of the settings widget file into the notify
/// domain's presentation (`lib/notify/presentation/notify_section.dart`), and
/// its widget tests follow it here — the same seams the settings-tab tests
/// drove (the `appSettingsProvider` override with the persisted settings, the
/// `appActionsProvider` bag for the push re-registration and the setup
/// commits), through the `SettingsTab`'s rendering of the section.
///
/// The section's behavior is pinned exactly as before the move: the per-event
/// push toggles (persist, re-register), the AFK run's own push toggle
/// (spec #376, T5), the desktop session-sound toggle (issue #246), and the
/// push setup steps — the Firebase project (client) and the service account
/// (server, the `serviceAccountPath` seam). A change to the notify concern now
/// touches one domain's test file, not the settings tab's.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/notify/model/firebase_service_account.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/notify/quiet_hours.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<SettingsRepository> pumpSettings(
    WidgetTester tester, {
    AppMode mode = AppMode.client,
    Uri? localBridgeUri,
    String? tunnelUrl,
    VoidCallback? onNotifyToggled,
    VoidCallback? onPushProjectCommitted,
    VoidCallback? onServiceAccountCommitted,
    String? serviceAccountPath,
  }) async {
    final settings = await SettingsRepository.load();
    if (tunnelUrl != null) settings.tunnelUrl = tunnelUrl;
    // The section reads its domain inputs from the app-level kept-alive
    // providers (ADR-0011) rather than receiving them as constructor args:
    // the constructor-injection fakes map one-to-one onto these overrides.
    // The mode entry picks the setup step's client/server branch; the
    // service-account file path is the section's own seam (the settings tab
    // forwards it — issue #710).
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          appModeProvider.overrideWithValue(
            AppModeEntry(mode: mode, localBridgeUri: localBridgeUri),
          ),
          appActionsProvider.overrideWithValue(
            AppActionsBag(
              onNotifyToggled: onNotifyToggled,
              onPushProjectCommitted: onPushProjectCommitted,
              onServiceAccountCommitted: onServiceAccountCommitted,
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SettingsTab(serviceAccountPath: serviceAccountPath),
          ),
        ),
      ),
    );
    await tester.pump();
    // The Notifications section lives on its own Settings tab (issue #804);
    // ensure it is horizontally visible in the scrollable tab strip first
    // (phone-width tests).
    final tab = find.byKey(const ValueKey('settings-tab-notifications'));
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
    return settings;
  }

  /// The Notifications section sits mid-list: drag until [target] is built
  /// and visible, re-centred so every scroll-then-interact call lands
  /// comfortably (the settings-tab test's pattern).
  Future<void> scrollSettings(WidgetTester tester, Finder target) async {
    await tester.dragUntilVisible(
      target,
      find.byType(ListView),
      const Offset(0, -200),
    );
    // Element is a BuildContext: re-center [target] in the scrollable.
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pumpAndSettle();
  }

  group('NotifySection', () {
    testWidgets('the push toggles persist and re-register the device', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var toggles = 0;
      final settings = await pumpSettings(
        tester,
        onNotifyToggled: () => toggles++,
      );

      // Tap each switch by its key (not by position — the Notifications
      // section's switch set grew with the AFK run's own push toggle,
      // spec #376, T5, so positional indexing is no longer stable).
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('notify-permission-asked')),
      );
      final permission = find.byKey(const ValueKey('notify-permission-asked'));
      for (var i = 0; i < 10; i++) {
        final center = tester.getCenter(permission, warnIfMissed: false);
        if (center.dy > 80 && center.dy < 520) break;
        await tester.drag(find.byType(ListView), const Offset(0, -200));
        await tester.pump();
      }
      await tester.tap(permission);
      await tester.pump();
      expect(settings.notifyPermissionAsked, isTrue);
      expect(settings.notifyTurnEnded, isFalse);

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('notify-turn-ended')),
      );
      final turnEnded = find.byKey(const ValueKey('notify-turn-ended'));
      for (var i = 0; i < 10; i++) {
        final center = tester.getCenter(turnEnded, warnIfMissed: false);
        if (center.dy > 80 && center.dy < 520) break;
        await tester.drag(find.byType(ListView), const Offset(0, -200));
        await tester.pump();
      }
      await tester.tap(turnEnded);
      await tester.pump();
      expect(settings.notifyTurnEnded, isTrue);
    });

    testWidgets('a toggle change re-registers (onNotifyToggled)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var toggles = 0;
      final settings = await pumpSettings(
        tester,
        onNotifyToggled: () => toggles++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('notify-turn-ended')),
      );
      await tester.tap(find.byKey(const ValueKey('notify-turn-ended')));
      await tester.pump();

      expect(settings.notifyTurnEnded, isTrue);
      expect(toggles, 1);
    });

    testWidgets(
      'the AFK run push toggle defaults off, persists, and re-registers '
      '(spec #376, T5), independent of the arming toggle',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        var toggles = 0;
        final settings = await pumpSettings(
          tester,
          onNotifyToggled: () => toggles++,
        );
        expect(settings.notifyAfkRun, isFalse); // Off by default.

        // The AFK run's switch sits with the push toggles (above the sound
        // one). The generic scroll helper stops as soon as the tile is *any*
        // amount in view, which leaves its centre (the tap target) below the
        // viewport: drag a few more steps until the centre is comfortably on
        // screen (the sound-events test's pattern).
        await scrollSettings(
          tester,
          find.byKey(const ValueKey('notify-afk-run')),
        );
        final switchFinder = find.byKey(const ValueKey('notify-afk-run'));
        for (var i = 0; i < 10; i++) {
          final center = tester.getCenter(switchFinder, warnIfMissed: false);
          if (center.dy > 80 && center.dy < 520) break;
          await tester.drag(find.byType(ListView), const Offset(0, -200));
          await tester.pump();
        }
        await tester.tap(switchFinder);
        await tester.pump();
        expect(settings.notifyAfkRun, isTrue);
        expect(toggles, 1); // Re-registers the device's push.
        expect(
          (await SettingsRepository.load()).notifyAfkRun,
          isTrue,
        ); // Persisted.

        // Armed-but-silenced is legitimate: the AFK arming (the per-repo
        // set) is a separate setting; toggling the push does not touch it.
        expect(settings.afkArmedRepos, isEmpty);
      },
    );

    testWidgets('the desktop sound toggle (issue #246) defaults on and '
        'persists off', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(tester, mode: AppMode.client);

      // The sound switch sits with the push toggles, below them. The generic
      // scroll helper stops as soon as the tile is *any* amount in view,
      // which leaves its centre (the tap target) below the viewport: drag a
      // few more steps until the centre is comfortably on screen.
      await scrollSettings(tester, find.byKey(const ValueKey('sound-events')));
      final switchFinder = find.byKey(const ValueKey('sound-events'));
      for (var i = 0; i < 10; i++) {
        final center = tester.getCenter(switchFinder, warnIfMissed: false);
        if (center.dy > 80 && center.dy < 520) break;
        await tester.drag(find.byType(ListView), const Offset(0, -200));
        await tester.pump();
      }
      final tile = tester
          .widgetList<SwitchListTile>(
            find.byKey(const ValueKey('sound-events')),
          )
          .single;
      expect(tile.value, isTrue); // On by default.
      expect(settings.soundEvents, isTrue);

      await tester.tap(find.byKey(const ValueKey('sound-events')));
      await tester.pump();
      expect(settings.soundEvents, isFalse);
      expect(
        (await SettingsRepository.load()).soundEvents,
        isFalse,
      ); // Persisted across launches.

      await tester.tap(find.byKey(const ValueKey('sound-events')));
      await tester.pump();
      expect(settings.soundEvents, isTrue);
    });
  });

  group('NotifySection quiet hours (issue #783)', () {
    testWidgets('the quiet-hours switch persists and re-registers', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var toggles = 0;
      final settings = await pumpSettings(
        tester,
        onNotifyToggled: () => toggles++,
      );
      expect(settings.quietHours.enabled, isFalse);

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('quiet-hours-enabled')),
      );
      await tester.tap(find.byKey(const ValueKey('quiet-hours-enabled')));
      await tester.pump();
      expect(settings.quietHours.enabled, isTrue);
      expect(toggles, 1);
      expect((await SettingsRepository.load()).quietHours.enabled, isTrue);
    });

    testWidgets('editing the start time and timezone persists and '
        're-registers', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var toggles = 0;
      final settings = await pumpSettings(
        tester,
        onNotifyToggled: () => toggles++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('quiet-hours-start')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('quiet-hours-start')),
        '23:30',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(settings.quietHours.startMinutes, 23 * 60 + 30);
      expect(toggles, 1);

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('quiet-hours-timezone')),
      );
      await tester.tap(find.byKey(const ValueKey('quiet-hours-timezone')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Europe/Paris').last);
      await tester.pump();
      expect(settings.quietHours.timezone, 'Europe/Paris');
      expect(toggles, 2);
    });

    testWidgets('an invalid start time is ignored', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var toggles = 0;
      final settings = await pumpSettings(
        tester,
        onNotifyToggled: () => toggles++,
      );
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('quiet-hours-start')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('quiet-hours-start')),
        '25:00',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(
        settings.quietHours.startMinutes,
        QuietHours.defaultQuietHours.startMinutes,
      );
      expect(toggles, 0);
    });
  });

  group('NotifySection push (issue #24)', () {
    const String kGoodProjectJson = '''
        {
          "project_info": {
            "project_number": "123456789012",
            "project_id": "opencodebridge-test",
            "storage_bucket": "opencodebridge-test.appspot.com"
          },
          "client": [
            {
              "client_info": {
                "mobilesdk_app_id": "1:123456789012:android:abcdef123456",
                "android_client_info": {
                  "package_name": "com.example.opencodebridge"
                }
              },
              "oauth_client": [
                {
                  "client_id": "123456789012-xyz.apps.googleusercontent.com",
                  "client_type": 3
                }
              ],
              "api_key": [
                {
                  "current_key": "AIzaSyA-test-key"
                }
              ]
            }
          ]
        }
        ''';

    testWidgets('an invalid paste shows the problem and saves nothing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var commits = 0;
      final settings = await pumpSettings(
        tester,
        onPushProjectCommitted: () => commits++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('push-project-field')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('push-project-field')),
        'not a json',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('push-project-save')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('push-project-save')));
      await tester.pump();

      expect(
        find.text('That is not a valid google-services.json.'),
        findsOneWidget,
      );
      expect(settings.firebaseProjectJson, '');
      expect(commits, 0);
    });

    testWidgets('the push setup helper text wraps on a phone screen', (
      tester,
    ) async {
      // A phone (1080x2340 @ 3.0): the helper line is wider than the field,
      // so it must wrap on several lines rather than be truncated with an
      // ellipsis (the SDK's default for a helperText wider than the field).
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester);

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('push-project-save')),
      );
      await tester.pump();

      const helper =
          'Paste the JSON from the Firebase Console (Android app); '
          'it configures push on this device only.';
      final oneLine = tester
          .getSize(find.text('Firebase project: not configured.'))
          .height;
      expect(tester.getSize(find.text(helper)).height, greaterThan(oneLine));
    });

    testWidgets('a valid paste saves the project and commits', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var commits = 0;
      final settings = await pumpSettings(
        tester,
        onPushProjectCommitted: () => commits++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('push-project-field')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('push-project-field')),
        kGoodProjectJson,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('push-project-save')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('push-project-save')));
      await tester.pump();

      expect(settings.firebaseProjectJson, kGoodProjectJson.trim());
      expect(commits, 1);
      expect(
        find.text('Firebase project: opencodebridge-test.'),
        findsOneWidget,
      );
    });

    testWidgets('a saved project shows its project id on load', (tester) async {
      SharedPreferences.setMockInitialValues({
        'notify.firebaseProject': kGoodProjectJson,
      });
      await pumpSettings(tester);

      await scrollSettings(
        tester,
        find.text('Firebase project: opencodebridge-test.'),
      );
      expect(
        find.text('Firebase project: opencodebridge-test.'),
        findsOneWidget,
      );
    });
  });

  group('NotifySection service account (issue #24, server mode)', () {
    const String kAccountJson = '''
        {
          "type": "service_account",
          "project_id": "opencodebridge-test",
          "private_key": "-----BEGIN PRIVATE KEY-----\\nabc\\n-----END PRIVATE KEY-----\\n",
          "client_email": "svc@opencodebridge-test.iam.gserviceaccount.com",
          "client_id": "123"
        }
        ''';

    late Directory home;
    late String accountPath;

    setUp(() async {
      // The section reads and writes the app-owned file; point it at a temp
      // file (the section's `serviceAccountPath` seam) instead of the real
      // `~/.config/opencodebridge/firebase/service-account.json`.
      home = await Directory.systemTemp.createTemp('opencodebridge-sa-ui');
      accountPath = '${home.path}/service-account.json';
    });

    tearDown(() async {
      await home.delete(recursive: true);
    });

    testWidgets('an unconfigured host shows not configured', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.server,
        serviceAccountPath: accountPath,
      );

      await scrollSettings(
        tester,
        find.text('Service account: not configured.'),
      );
      expect(find.text('Service account: not configured.'), findsOneWidget);
    });

    testWidgets('a valid paste installs the file and commits', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var commits = 0;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        onServiceAccountCommitted: () => commits++,
        serviceAccountPath: accountPath,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('service-account-field')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('service-account-field')),
        kAccountJson,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('service-account-save')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('service-account-save')));
      await tester.pump();

      final file = File(accountPath);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), '${kAccountJson.trim()}\n');
      expect(commits, 1);
      expect(
        find.text(
          'Service account: svc@opencodebridge-test.iam.gserviceaccount.com.',
        ),
        findsOneWidget,
      );
      // The field clears after a save (the key stays in the file).
      expect(
        (tester.widget(
          find.byKey(const ValueKey('service-account-field')),
        ) as TextField).controller?.text,
        '',
      );
    });

    testWidgets('an invalid paste shows the problem and saves nothing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var commits = 0;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        onServiceAccountCommitted: () => commits++,
        serviceAccountPath: accountPath,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('service-account-field')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('service-account-field')),
        'not a json',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('service-account-save')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('service-account-save')));
      await tester.pump();

      expect(
        find.text('That is not a valid service account JSON.'),
        findsOneWidget,
      );
      expect(File(accountPath).existsSync(), isFalse);
      expect(commits, 0);
    });

    testWidgets('an installed account shows its email on load', (tester) async {
      SharedPreferences.setMockInitialValues({});
      FirebaseServiceAccount.install(kAccountJson, path: accountPath);
      await pumpSettings(
        tester,
        mode: AppMode.server,
        serviceAccountPath: accountPath,
      );

      await scrollSettings(
        tester,
        find.text(
          'Service account: svc@opencodebridge-test.iam.gserviceaccount.com.',
        ),
      );
      expect(
        find.text(
          'Service account: svc@opencodebridge-test.iam.gserviceaccount.com.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('client mode shows no service account section', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester, mode: AppMode.client);

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('push-project-field')),
      );
      expect(find.byKey(const ValueKey('service-account-field')), findsNothing);
      // The client side keeps the google-services.json field.
      expect(find.byKey(const ValueKey('push-project-field')), findsOneWidget);
    });
  });
}
