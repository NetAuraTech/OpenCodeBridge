import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/afk/presentation/afk_section.dart';
import 'package:opencodebridge/core/app/app_info.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/notify/presentation/notify_section.dart';
import 'package:opencodebridge/tunnel/presentation/tunnel_section.dart';
import 'package:opencodebridge/tunnel/tunnel_providers.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';
import 'package:opencodebridge/core/net/connection_monitor.dart';
import 'package:opencodebridge/settings/model/bridge_profile.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A scripted [TunnelRepository] for the tab tests.
class FakeTunnelClient extends TunnelRepository {
  FakeTunnelClient() : super(Uri.parse('http://bridge.test/'));

  TunnelReport? reportValue;
  Object? reportError;

  /// The daemon-control value the start/stop calls answer with (issue
  /// #656); defaults to [reportValue] when `null`.
  TunnelReport? daemonReportValue;
  final List<String> actions = [];

  @override
  Future<TunnelReport> report() async {
    final error = reportError;
    if (error is Object) throw error;
    return reportValue!;
  }

  @override
  Future<TunnelReport> daemonStart() async {
    actions.add('daemon-start');
    final error = reportError;
    if (error is Object) throw error;
    return daemonReportValue ?? reportValue!;
  }

  @override
  Future<TunnelReport> daemonStop() async {
    actions.add('daemon-stop');
    final error = reportError;
    if (error is Object) throw error;
    return daemonReportValue ?? reportValue!;
  }
}

void main() {
  /// Switches the Settings tab's inner [TabBar] to the tab carrying [key].
  Future<void> openSettingsTab(WidgetTester tester, String key) async {
    final tab = find.byKey(ValueKey<String>(key));
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }

  Future<SettingsRepository> pumpSettings(
    WidgetTester tester, {
    AppMode mode = AppMode.client,
    Uri? localBridgeUri,
    FakeTunnelClient? tunnelClient,
    String? tunnelUrl,
    VoidCallback? onNotifyToggled,
    VoidCallback? onPushProjectCommitted,
    VoidCallback? onServiceAccountCommitted,
    String? serviceAccountPath,
    VoidCallback? onTailscaleReconfigure,
    HealthProbe? healthProbe,
    void Function(BridgeProfile)? onBridgeProfileSwitched,
    AppLocale? locale,
    VoidCallback? onLocaleChanged,
    VoidCallback? onRelaunchApp,
    String? settingsTab,
    bool tallViewport = false,
  }) async {
    if (tallViewport) {
      // A tall viewport keeps the whole Host connection section (the
      // bridge profiles form, issue #774) on screen without scrolling
      // while a TextField holds focus.
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
    }
    final settings = await SettingsRepository.load();
    if (locale != null) settings.locale = locale;
    if (tunnelUrl != null) settings.tunnelUrl = tunnelUrl;
    // The tab now reads its domain inputs from the app-level kept-alive
    // providers (ADR-0011) rather than receiving them as constructor args:
    // the constructor-injection fakes map one-to-one onto these overrides.
    // The tunnel override is `null` when nothing is injected, matching the
    // provider's own default (no bridge: the tab shows "No bridge
    // configured.").
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          tunnelProvider.overrideWithValue(tunnelClient),
          // The mode entry (the mode, the local bridge URI) and the root's
          // imperative actions are the app-level kept-alive providers the tab
          // and its sections read in their builds (issue #469): the
          // constructor-injection fakes map one-to-one onto these overrides;
          // `null` callbacks are no-ops, as the bag's null tolerance matches
          // the old null params.
          appModeProvider.overrideWithValue(
            AppModeEntry(mode: mode, localBridgeUri: localBridgeUri),
          ),
          appActionsProvider.overrideWithValue(
            AppActionsBag(
              onNotifyToggled: onNotifyToggled,
              onPushProjectCommitted: onPushProjectCommitted,
              onServiceAccountCommitted: onServiceAccountCommitted,
              onTailscaleReconfigure: onTailscaleReconfigure,
              bridgeProfileHealthProbe: healthProbe,
              onBridgeProfileSwitched: onBridgeProfileSwitched,
              onLocaleChanged: onLocaleChanged,
              onRelaunchApp: onRelaunchApp,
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
    if (settingsTab != null) {
      await openSettingsTab(tester, settingsTab);
    }
    return settings;
  }

  /// The Theme section (issue #49) grew the tab: drag the list until
  /// [target] is built and visible.
  ///
  /// [dragUntilVisible] settles with [target] pinned to the viewport's
  /// leading edge (its final `Scrollable.ensureVisible` uses the default
  /// `alignment: 0.0`). The tab's height shifts with the AFK section — the
  /// global arming toggle left it in spec #407, the per-repo arming arrives
  /// per-project later — so a following tap on [target] or a sibling in its
  /// row can end up below the fold and miss the hit-test. Re-center [target]
  /// (`alignment: 0.5`) and settle so every scroll-then-interact call lands
  /// comfortably.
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

  group('SettingsTab', () {
    testWidgets('client mode: creates a named bridge profile and persists '
        'it (issue #774)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
      );

      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Home',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://home.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();

      expect(find.text('Home'), findsOneWidget);
      expect(find.text('https://home.ts.net'), findsOneWidget);
      final reloaded = await SettingsRepository.load();
      expect(reloaded.bridgeProfiles.single.name, 'Home');
      expect(reloaded.bridgeProfiles.single.url, 'https://home.ts.net');
      // Creating alone does not mark the profile last-used.
      expect(reloaded.lastUsedBridgeProfile, isNull);
      expect(settings.lastUsedBridgeProfile, isNull);
    });

    testWidgets('client mode: the last-used profile is remembered '
        '(issue #774)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
      );

      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Home',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://home.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-mark-last-used:Home')),
      );
      await tester.pump();

      expect(find.text('Last used'), findsOneWidget);
      final reloaded = await SettingsRepository.load();
      expect(reloaded.lastUsedBridgeProfile?.name, 'Home');
      expect(reloaded.tunnelUrl, 'https://home.ts.net');
      expect(settings.lastUsedBridgeProfile?.name, 'Home');
    });

    testWidgets('switching to a profile whose test fails does not switch '
        '(issue #775)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final switched = <BridgeProfile>[];
      final probed = <Uri>[];
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
        healthProbe: (uri) async {
          probed.add(uri);
          return false;
        },
        onBridgeProfileSwitched: switched.add,
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Home',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://home.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Work',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://work.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-mark-last-used:Home')),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-switch:Work')),
      );
      await tester.pumpAndSettle();

      expect(probed, [Uri.parse('https://work.ts.net/api/health')]);
      expect(switched, isEmpty);
      expect(settings.lastUsedBridgeProfile?.name, 'Home');
      expect(settings.tunnelUrl, 'https://home.ts.net');
    });

    testWidgets('switching to a reachable profile rebinds to its base '
        '(issue #775)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final switched = <BridgeProfile>[];
      final probed = <Uri>[];
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
        healthProbe: (uri) async {
          probed.add(uri);
          return true;
        },
        onBridgeProfileSwitched: switched.add,
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Home',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://home.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Work',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://work.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-mark-last-used:Home')),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-switch:Work')),
      );
      await tester.pumpAndSettle();

      expect(probed, [Uri.parse('https://work.ts.net/api/health')]);
      expect(switched, [
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      ]);
      expect(settings.lastUsedBridgeProfile?.name, 'Work');
      expect(settings.tunnelUrl, 'https://work.ts.net');
    });

    testWidgets('client mode: renames a profile and persists it '
        '(issue #774)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
      );

      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Home',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://home.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-rename:Home')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-rename-field')),
        'House',
      );
      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-rename-save')),
      );
      await tester.pumpAndSettle();

      expect(find.text('House'), findsOneWidget);
      expect(find.text('Home'), findsNothing);
      final reloaded = await SettingsRepository.load();
      expect(reloaded.bridgeProfiles.single.name, 'House');
      expect(reloaded.bridgeProfiles.single.url, 'https://home.ts.net');
    });

    testWidgets('client mode: deletes a profile after confirmation and '
        'persists it (issue #774)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
      );

      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-name-field')),
        'Home',
      );
      await tester.enterText(
        find.byKey(const ValueKey('bridge-profile-url-field')),
        'https://home.ts.net',
      );
      await tester.tap(find.byKey(const ValueKey('bridge-profile-add')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-mark-last-used:Home')),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-delete:Home')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('bridge-profile-delete-confirm')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Home'), findsNothing);
      final reloaded = await SettingsRepository.load();
      expect(reloaded.bridgeProfiles, isEmpty);
      expect(reloaded.lastUsedBridgeProfile, isNull);
    });

    testWidgets('the Tailnet URL helper text wraps (issue #678, bug 3)', (
      tester,
    ) async {
      // The decoration pins helperMaxLines: without it the SDK truncates a
      // helperText wider than the field with an ellipsis (one line, cropped
      // on a phone) — the push-setup prior art (issue #656) fixed exactly
      // this for the Firebase field.
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-connection',
        tallViewport: true,
      );

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('bridge-profile-url-field')),
      );
      expect(field.decoration?.helperMaxLines, 4);
      expect(field.decoration?.helperText, isNotNull);
    });

    testWidgets('server mode: shows the local bridge, no url field', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final uri = Uri.parse('http://127.0.0.1:48201/');
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: uri,
        settingsTab: 'settings-tab-connection',
      );

      expect(find.byKey(const ValueKey('tunnel-url-field')), findsNothing);
      // Bridge profiles are client-mode only (issue #774): server mode
      // stays loopback-only and shows no profile management.
      expect(find.byKey(const ValueKey('bridge-profile-add')), findsNothing);
      expect(find.textContaining('http://127.0.0.1:48201/'), findsOneWidget);
    });

    testWidgets('notification toggles persist', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-notifications',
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

    testWidgets('the desktop sound toggle (issue #246) defaults on and '
        'persists off', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        settingsTab: 'settings-tab-notifications',
      );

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

    testWidgets('the language choice persists, re-applies live and prompts '
        'to relaunch (issue #784, #804)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var applied = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.client,
        onLocaleChanged: () => applied++,
      );
      expect(find.text('Language'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('Français'), findsOneWidget);

      await scrollSettings(tester, find.text('Français'));
      await tester.tap(find.text('Français'));
      await tester.pumpAndSettle();

      expect(applied, 1);
      expect(settings.locale, AppLocale.french);
      expect((await SettingsRepository.load()).locale, AppLocale.french);
      // The prompt is shown in the locale the UI was already displaying.
      expect(
        find.byKey(const ValueKey('language-switch-dialog')),
        findsOneWidget,
      );
      expect(find.text('Relaunch the app'), findsOneWidget);
      expect(find.text('Continue with the partial language'), findsOneWidget);

      // Continuing dismisses the prompt without relaunching.
      await tester.tap(find.byKey(const ValueKey('language-switch-continue')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('language-switch-dialog')),
        findsNothing,
      );
    });

    testWidgets('the language-switch prompt can relaunch the app '
        '(issue #804)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var relaunched = 0;
      await pumpSettings(
        tester,
        mode: AppMode.client,
        onRelaunchApp: () => relaunched++,
      );

      await scrollSettings(tester, find.text('Français'));
      await tester.tap(find.text('Français'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('language-switch-relaunch')));
      await tester.pumpAndSettle();

      expect(relaunched, 1);
      expect(
        find.byKey(const ValueKey('language-switch-dialog')),
        findsNothing,
      );
    });

    testWidgets('renders in French when the persisted locale is French '
        '(issue #784)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.client,
        locale: AppLocale.french,
      );

      expect(find.text('Langue'), findsOneWidget);
      expect(find.text('Thème'), findsOneWidget);
      expect(find.text('Clair'), findsOneWidget);
      expect(find.text('Sombre'), findsOneWidget);
      await scrollSettings(tester, find.text('À propos'));
      expect(find.text('À propos'), findsOneWidget);
      await openSettingsTab(tester, 'settings-tab-connection');
      await scrollSettings(tester, find.text('Connexion à l’hôte'));
      expect(find.text('Connexion à l’hôte'), findsOneWidget);
    });

    testWidgets('shows the app version', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester, mode: AppMode.client);

      // About sits below the fold (the push setup grew the tab): scroll to it.
      // The label is the stamped release version (kAppVersion — the build's
      // --dart-define, the const default here); the About line names it
      // explicitly so a drift from the pubspec (enforced by
      // check_app_version.dart in CI and app_info_test.dart in the suite)
      // shows up here as a wrong label, not a self-referential match.
      await tester.dragUntilVisible(
        find.text('OpenCodeBridge v$kAppVersion'),
        find.byType(ListView),
        const Offset(0, -200),
      );
      expect(find.text('OpenCodeBridge v$kAppVersion'), findsOneWidget);
    });

    testWidgets('renders the tunnel section owned by the tunnel domain '
        '(issue #709) on the Connection tab', (tester) async {
      // The tunnel section is the tunnel domain's presentation
      // (lib/tunnel/presentation/tunnel_section.dart): the settings tab
      // renders the owning domain's widget under the 'Tunnel' label. Its
      // behavior is pinned by the tunnel domain's own tests
      // (test/tunnel/presentation/tunnel_section_test.dart) — this test
      // pins the render seam only.
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.server,
        settingsTab: 'settings-tab-connection',
      );

      await scrollSettings(tester, find.text('Tunnel'));
      expect(find.text('Tunnel'), findsOneWidget);
      expect(find.byType(TunnelSection), findsOneWidget);
      // No tunnel URL: no tunnel repository is seeded (the provider is the
      // gate), so the section shows its no-bridge state — the tab renders
      // the moved section, and the section answers for itself.
      expect(find.text('No bridge configured.'), findsOneWidget);
    });

    testWidgets('renders the afk section owned by the afk domain '
        '(issue #711) on the AFK tab', (tester) async {
      // The AFK agent section is the afk domain's presentation
      // (lib/afk/presentation/afk_section.dart): the settings tab renders
      // the owning domain's widget under the 'AFK agent' label (server mode
      // only — the tab's render seam). Its behavior is pinned by the afk
      // domain's own tests (test/afk/presentation/afk_section_test.dart) —
      // this test pins the render seam only.
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.server,
        settingsTab: 'settings-tab-afk',
      );

      await scrollSettings(tester, find.text('AFK agent'));
      expect(find.text('AFK agent'), findsOneWidget);
      expect(find.byType(AfkSection), findsOneWidget);
      // The section answers for itself: the moved cap and model fields
      // render from the app-level settings provider the test seeded.
      expect(find.byKey(const ValueKey('afk-parallel-orbs')), findsOneWidget);
      expect(find.byKey(const ValueKey('afk-model')), findsOneWidget);
    });

    testWidgets('renders the notify section owned by the notify domain '
        '(issue #710) on the Notifications tab', (tester) async {
      // The notifications section is the notify domain's presentation
      // (lib/notify/presentation/notify_section.dart): the settings tab
      // renders the owning domain's widget under the 'Notifications' label.
      // Its behavior is pinned by the notify domain's own tests
      // (test/notify/presentation/notify_section_test.dart) — this test
      // pins the render seam only.
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.server,
        settingsTab: 'settings-tab-notifications',
      );

      // The tab strip label and the page's section label share the word;
      // target the page's own label.
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.text('Notifications'),
        ),
        findsOneWidget,
      );
      expect(find.byType(NotifySection), findsOneWidget);
      // The section answers for itself: the moved push toggles render from
      // the app-level settings provider the test seeded.
      expect(find.byKey(const ValueKey('notify-turn-ended')), findsOneWidget);
    });

    testWidgets('client mode shows three tabs (no AFK tab)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester, mode: AppMode.client);

      expect(find.byKey(const ValueKey('settings-tabs-3')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-tab-general')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-tab-connection')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-tab-notifications')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-tab-afk')), findsNothing);
    });

    testWidgets('server mode shows four tabs including AFK', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester, mode: AppMode.server);

      expect(find.byKey(const ValueKey('settings-tabs-4')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-tab-general')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-tab-connection')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-tab-afk')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-tab-notifications')),
        findsOneWidget,
      );
    });
  });

  group('SettingsTab first-launch explainer (issue #656)', () {
    testWidgets('client mode shows it until dismissed, then persists', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(tester, mode: AppMode.client);

      expect(
        find.text('Tailscale is required for remote access'),
        findsOneWidget,
      );
      expect(find.textContaining('cannot install it on the host'), findsOne);

      // Issue #678 (bug 2): the explainer names BOTH sides — the host
      // computer and this device — so the mobile user knows Tailscale must
      // be installed and signed in on the phone too, not only on the host.
      expect(find.textContaining('on that computer'), findsOne);
      expect(find.textContaining('on this device'), findsOne);

      await tester.tap(
        find.byKey(const ValueKey('tailscale-explainer-dismiss')),
      );
      await tester.pump();

      expect(
        find.text('Tailscale is required for remote access'),
        findsNothing,
      );
      expect(settings.tailscaleExplainerDismissed, isTrue);
      expect(
        (await SettingsRepository.load()).tailscaleExplainerDismissed,
        isTrue,
      );
    });

    testWidgets('a dismissed explainer stays dismissed across launches', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {
        'client.tailscaleExplainerDismissed': true,
      });
      await pumpSettings(tester, mode: AppMode.client);

      expect(
        find.text('Tailscale is required for remote access'),
        findsNothing,
      );
    });

    testWidgets('server mode never shows it', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
      );

      expect(
        find.text('Tailscale is required for remote access'),
        findsNothing,
      );
    });

    testWidgets('the client-mode Settings carry no Access login section '
        '(issue #656)', (tester) async {
      SharedPreferences.setMockInitialValues({
        'client.tailscaleExplainerDismissed': true,
      });
      await pumpSettings(
        tester,
        mode: AppMode.client,
        tunnelUrl: 'https://test-host.tailnet-test.ts.net/',
      );

      // The "Connect" login section is gone: on a tailnet it can never
      // succeed.
      expect(find.text('Access login'), findsNothing);
      expect(find.text('Connect'), findsNothing);
    });
  });
}
