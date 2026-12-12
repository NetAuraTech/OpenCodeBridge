import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/access/access_service.dart';
import 'package:opencodebridge/access/model/token.dart';
import 'package:opencodebridge/access/access_providers.dart';
import 'package:opencodebridge/notify/model/firebase_service_account.dart';
import 'package:opencodebridge/access/access_token_store.dart';
import 'package:opencodebridge/core/app/app_info.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/tunnel/tunnel_providers.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A scripted [TunnelRepository] for the tab tests.
class FakeTunnelClient extends TunnelRepository {
  FakeTunnelClient() : super(Uri.parse('http://bridge.test/'));

  TunnelReport? reportValue;
  Object? reportError;
  final List<String> actions = [];

  /// The last assisted-setup arguments, recorded by [setup].
  String? setupTunnel;
  String? setupHostname;
  String? setupCredentials;

  @override
  Future<TunnelReport> report() async {
    final error = reportError;
    if (error is Object) throw error;
    return reportValue!;
  }

  @override
  Future<TunnelReport> check() async {
    actions.add('check');
    final error = reportError;
    if (error is Object) throw error;
    return reportValue!;
  }

  @override
  Future<TunnelReport> start() async {
    actions.add('start');
    final error = reportError;
    if (error is Object) throw error;
    return reportValue!;
  }

  @override
  Future<void> login() async {
    actions.add('login');
    final error = reportError;
    if (error is Object) throw error;
  }

  @override
  Future<TunnelReport> setup(
    String tunnel,
    String hostname, [
    String? credentials,
  ]) async {
    actions.add('setup');
    setupTunnel = tunnel;
    setupHostname = hostname;
    setupCredentials = credentials;
    final error = reportError;
    if (error is Object) throw error;
    return reportValue!;
  }
}

const TunnelReport _kUpReport = TunnelReport(
  status: TunnelStatus.up,
  running: true,
  registeredConnections: 2,
  metricsPort: 20241,
  hostname: 'bridge.example.com',
);

const TunnelReport _kDownReport = TunnelReport(
  status: TunnelStatus.down,
  running: false,
  registeredConnections: 0,
  missing: ['config', 'dns_route'],
  missingDetails: [
    'the app-owned config is missing: write ~/.config/opencodebridge/cloudflared.yml',
    'the DNS route for bridge.example.com is not in place',
  ],
);

/// The [FocusNode] of the field carrying [key]: the node a focus loss must
/// release before the field can commit on blur.
///
/// [key] is a [Key], not a [ValueKey]: `ValueKey.==` compares
/// `runtimeType`, so a raw `ValueKey` (i.e. `ValueKey<dynamic>`) never
/// matches the field's const `ValueKey<String>`, and `find.byKey` would
/// come up empty.
FocusNode focusNodeOf(WidgetTester tester, Key key) => tester
    .widget<EditableText>(
      find.descendant(of: find.byKey(key), matching: find.byType(EditableText)),
    )
    .focusNode;

void main() {
  Future<SettingsRepository> pumpSettings(
    WidgetTester tester, {
    AppMode mode = AppMode.client,
    Uri? localBridgeUri,
    FakeTunnelClient? tunnelClient,
    AccessService? access,
    String? tunnelUrl,
    VoidCallback? onNotifyToggled,
    VoidCallback? onPushProjectCommitted,
    VoidCallback? onServiceAccountCommitted,
    String? serviceAccountPath,
    VoidCallback? onAfkChanged,
  }) async {
    final settings = await SettingsRepository.load();
    if (tunnelUrl != null) settings.tunnelUrl = tunnelUrl;
    // The tab now reads its domain inputs from the app-level kept-alive
    // providers (ADR-0011) rather than receiving them as constructor args:
    // the constructor-injection fakes map one-to-one onto these overrides.
    // The access and tunnel overrides are `null` when nothing is injected,
    // matching the providers' own defaults (no session / no bridge: the tab
    // shows the "set a tunnel URL" hint and "No bridge configured."
    // respectively).
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          accessSessionProvider.overrideWithValue(access),
          tunnelProvider.overrideWithValue(tunnelClient),
          // The mode entry (the mode, the local bridge URI) and the root's
          // imperative actions are the app-level kept-alive providers the tab
          // reads in its build (issue #469): the constructor-injection fakes
          // map one-to-one onto these overrides; `null` callbacks are no-ops,
          // as the bag's null tolerance matches the old null params.
          appModeProvider.overrideWithValue(
            AppModeEntry(mode: mode, localBridgeUri: localBridgeUri),
          ),
          appActionsProvider.overrideWithValue(
            AppActionsBag(
              onNotifyToggled: onNotifyToggled,
              onPushProjectCommitted: onPushProjectCommitted,
              onServiceAccountCommitted: onServiceAccountCommitted,
              onAfkChanged: onAfkChanged,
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
    testWidgets('client mode: shows and persists the tunnel url', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(tester, mode: AppMode.client);

      final field = find.byKey(const ValueKey('tunnel-url-field'));
      expect(field, findsOneWidget);

      await tester.enterText(field, 'https://bridge.example.com');
      expect(settings.tunnelUrl, 'https://bridge.example.com');
      expect(
        (await SettingsRepository.load()).tunnelUrl,
        'https://bridge.example.com',
      );
    });

    testWidgets('server mode: shows the local bridge, no url field', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final uri = Uri.parse('http://127.0.0.1:48201/');
      await pumpSettings(tester, mode: AppMode.server, localBridgeUri: uri);

      expect(find.byKey(const ValueKey('tunnel-url-field')), findsNothing);
      expect(find.textContaining('http://127.0.0.1:48201/'), findsOneWidget);
    });

    testWidgets('notification toggles persist', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await pumpSettings(tester, mode: AppMode.client);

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
  });

  group('SettingsTab push (issue #24)', () {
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

  group('SettingsTab service account (issue #24, server mode)', () {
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
      // file (the tab's `serviceAccountPath` seam) instead of the real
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

  group('SettingsTab tunnel section', () {
    testWidgets('a tunnel up shows the status, the host, and the edge count', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(find.byKey(const ValueKey('tunnel-status')), findsOneWidget);
      expect(find.text('Tunnel up'), findsOneWidget);
      expect(find.text('bridge.example.com'), findsOneWidget);
      expect(find.textContaining('2 edge connections'), findsOneWidget);
      // An up tunnel needs no actions.
      expect(find.text('Check now'), findsNothing);
      expect(find.text('Start tunnel'), findsNothing);
    });

    testWidgets('a tunnel down lists the missing steps and the actions', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(find.text('Tunnel down'), findsOneWidget);
      expect(
        find.textContaining(
          'the app-owned config is missing: write '
          '~/.config/opencodebridge/cloudflared.yml',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'the DNS route for bridge.example.com is not in place',
        ),
        findsOneWidget,
      );
      expect(find.text('Check now'), findsOneWidget);
      expect(find.text('Start tunnel'), findsOneWidget);
    });

    testWidgets('the manual start asks the bridge and shows the new report', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      tunnel.reportValue = _kUpReport;
      await tester.tap(find.byKey(const ValueKey('tunnel-start')));
      await tester.pump();

      expect(tunnel.actions, ['start']);
      expect(find.text('Tunnel up'), findsOneWidget);
      expect(find.text('Check now'), findsNothing);
    });

    testWidgets('a bridge without a tunnel says so', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportValue = const TunnelReport(
          status: TunnelStatus.notConfigured,
          running: false,
          registeredConnections: 0,
        );
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(
        tester,
        find.text('This host does not run a tunnel.'),
      );
      expect(find.text('This host does not run a tunnel.'), findsOneWidget);
    });

    testWidgets('an unreachable bridge offers a retry', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportError = const TunnelRepositoryError(0, 'refused');
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(tester, find.text('Cannot reach the bridge.'));
      expect(find.text('Cannot reach the bridge.'), findsOneWidget);

      tunnel.reportError = null;
      tunnel.reportValue = _kUpReport;
      await tester.tap(find.byKey(const ValueKey('tunnel-retry')));
      await tester.pump();
      expect(find.text('Tunnel up'), findsOneWidget);
    });

    testWidgets('client mode without a tunnel url has no tunnel section', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      // No tunnel URL: the app seeds no tunnel repository (the provider is
      // the gate in the ADR-0011 world), so the section is pointed nowhere.
      // The (absent) repository must not be called.
      final tunnel = FakeTunnelClient();
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: null);

      expect(find.text('No bridge configured.'), findsOneWidget);
      expect(tunnel.actions, isEmpty);
    });

    testWidgets('the login finishing re-fetches the tunnel status', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportError = const TunnelRepositoryError(401, 'unauthorized');
      final store = await AccessTokenStore.load();
      final access = AccessService(
        tunnelBase: () => Uri.parse('https://tunnel.test/'),
        store: store,
      );
      await pumpSettings(
        tester,
        mode: AppMode.client,
        tunnelClient: tunnel,
        tunnelUrl: 'https://tunnel.test/',
        access: access,
      );

      // Before the token exists, the status is a 401 with a retry.
      expect(find.byKey(const ValueKey('tunnel-retry')), findsOneWidget);

      // The browser bounce brought the app to the foreground before the
      // token exchange finished; the login completes now: the status
      // re-fetches with the token.
      tunnel.reportError = null;
      tunnel.reportValue = _kUpReport;
      store.save(
        'tunnel.test',
        AccessLoginRecord(
          clientId: 'c1',
          accessToken: 'tok',
          refreshToken: 'rtok',
          accessTokenExpiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
      );
      await access.restore();
      await tester.pump();

      expect(find.text('Tunnel up'), findsOneWidget);
    });
  });

  group('SettingsTab assisted setup (issue #34)', () {
    const String kSetupCredentialsJson =
        '{"TunnelID":"11111111-2222-3333-4444-555555555555","APIKey":"secret"}';

    testWidgets('server mode with a down tunnel offers the assisted setup', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-setup')));
      expect(find.byKey(const ValueKey('tunnel-setup')), findsOneWidget);
      expect(find.text('Set up the tunnel'), findsOneWidget);
    });

    testWidgets('client mode does not offer the assisted setup', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'host.tunnelUrl': 'https://bridge.example.com/',
      });
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: tunnel);

      expect(find.text('Tunnel down'), findsOneWidget);
      expect(find.byKey(const ValueKey('tunnel-setup')), findsNothing);
      expect(find.text('Set up the tunnel'), findsNothing);
    });

    testWidgets('an up tunnel needs no setup', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      expect(find.byKey(const ValueKey('tunnel-setup')), findsNothing);
    });

    testWidgets(
      'the wizard collects the three inputs and shows the manual steps',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
        await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          tunnelClient: tunnel,
        );
        await scrollSettings(
          tester,
          find.byKey(const ValueKey('tunnel-setup')),
        );
        await tester.tap(find.byKey(const ValueKey('tunnel-setup')));
        await tester.pump();

        expect(find.byKey(const ValueKey('setup-tunnel-name')), findsOneWidget);
        expect(find.byKey(const ValueKey('setup-hostname')), findsOneWidget);
        expect(find.byKey(const ValueKey('setup-credentials')), findsOneWidget);
        expect(find.byKey(const ValueKey('setup-submit')), findsOneWidget);
        expect(find.byKey(const ValueKey('setup-cancel')), findsOneWidget);

        // A valid hostname plus credentials reveals the manual steps.
        await tester.enterText(
          find.byKey(const ValueKey('setup-hostname')),
          'bridge.example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('setup-credentials')),
          '{"TunnelID":"11111111-2222-3333-4444-555555555555",'
          '"APIKey":"secret","OwnerEmail":"user@example.com"}',
        );
        await tester.pump();

        expect(
          find.textContaining(
            'bridge.example.com → 11111111-2222-3333-4444-555555555555.cfargotunnel.com',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('Self-hosted app for https://bridge.example.com'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'without credentials the login offer shows and drives the login',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
        await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          tunnelClient: tunnel,
        );
        await scrollSettings(
          tester,
          find.byKey(const ValueKey('tunnel-setup')),
        );
        await tester.tap(find.byKey(const ValueKey('tunnel-setup')));
        await tester.pump();

        // No credentials pasted: the app-driven login offer shows.
        expect(find.byKey(const ValueKey('setup-login')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('setup-login')));
        await tester.pump();

        expect(tunnel.actions, contains('login'));
        expect(find.textContaining('Logged in to Cloudflare'), findsOneWidget);

        // Pasting credentials hides the login offer.
        await tester.enterText(
          find.byKey(const ValueKey('setup-credentials')),
          kSetupCredentialsJson,
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('setup-login')), findsNothing);
      },
    );

    testWidgets(
      'an invalid tunnel name shows the app-side error and does not submit',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
        await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          tunnelClient: tunnel,
        );
        await scrollSettings(
          tester,
          find.byKey(const ValueKey('tunnel-setup')),
        );
        await tester.tap(find.byKey(const ValueKey('tunnel-setup')));
        await tester.pump();

        await tester.enterText(
          find.byKey(const ValueKey('setup-tunnel-name')),
          'has space',
        );
        await tester.enterText(
          find.byKey(const ValueKey('setup-hostname')),
          'bridge.example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('setup-credentials')),
          kSetupCredentialsJson,
        );
        await tester.ensureVisible(find.byKey(const ValueKey('setup-submit')));
        await tester.tap(find.byKey(const ValueKey('setup-submit')));
        await tester.pump();

        expect(
          find.textContaining('the tunnel name is invalid'),
          findsOneWidget,
        );
        expect(tunnel.actions, isNot(contains('setup')));
      },
    );

    testWidgets('a valid setup submits and the tab adopts the fresh report', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-setup')));
      await tester.tap(find.byKey(const ValueKey('tunnel-setup')));
      await tester.pump();

      tunnel.reportValue = _kUpReport;
      await tester.enterText(
        find.byKey(const ValueKey('setup-tunnel-name')),
        'my-tunnel',
      );
      await tester.enterText(
        find.byKey(const ValueKey('setup-hostname')),
        'bridge.example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('setup-credentials')),
        kSetupCredentialsJson,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('setup-submit')));
      await tester.tap(find.byKey(const ValueKey('setup-submit')));
      await tester.pumpAndSettle();

      expect(tunnel.actions, ['setup']);
      expect(tunnel.setupTunnel, 'my-tunnel');
      expect(tunnel.setupHostname, 'bridge.example.com');
      expect(tunnel.setupCredentials, kSetupCredentialsJson);
      // The dialog is gone; the tab shows the fresh report.
      expect(find.byKey(const ValueKey('setup-submit')), findsNothing);
      // The dialog left the list scrolled to the tunnel section's former
      // bottom; the fresh "up" report is shorter, so drag back to the top and
      // scroll down to the status again.
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(ListView), const Offset(0, 800));
        await tester.pump();
      }
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(find.text('Tunnel up'), findsOneWidget);
    });

    testWidgets('a bridge 400 shows the bridge details', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-setup')));
      await tester.tap(find.byKey(const ValueKey('tunnel-setup')));
      await tester.pump();

      tunnel.reportError = const TunnelRepositoryError(
        400,
        '{"error":"invalid_body","details":"the credentials carry no API key or token"}',
      );
      await tester.enterText(
        find.byKey(const ValueKey('setup-tunnel-name')),
        'my-tunnel',
      );
      await tester.enterText(
        find.byKey(const ValueKey('setup-hostname')),
        'bridge.example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('setup-credentials')),
        kSetupCredentialsJson,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('setup-submit')));
      await tester.tap(find.byKey(const ValueKey('setup-submit')));
      await tester.pump();

      expect(
        find.text('the credentials carry no API key or token'),
        findsOneWidget,
      );
      // The dialog stays open for a retry.
      expect(find.byKey(const ValueKey('setup-submit')), findsOneWidget);
    });
  });

  group('SettingsTab AFK agent section (spec #376, T1)', () {
    testWidgets(
      'server mode shows the section with the cap and the model, and no '
      'global arming toggle (arming is per project, a later ticket)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        );

        await scrollSettings(
          tester,
          find.byKey(const ValueKey('afk-parallel-orbs')),
        );
        expect(find.byKey(const ValueKey('afk-parallel-orbs')), findsOneWidget);
        expect(find.byKey(const ValueKey('afk-model')), findsOneWidget);
        // The global arming toggle is gone (arming is per repo identity).
        expect(find.byKey(const ValueKey('afk-enabled')), findsNothing);
      },
    );

    testWidgets('client mode shows no AFK section', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester, mode: AppMode.client);

      expect(find.byKey(const ValueKey('afk-enabled')), findsNothing);
      expect(find.byKey(const ValueKey('afk-parallel-orbs')), findsNothing);
      expect(find.byKey(const ValueKey('afk-model')), findsNothing);
    });

    testWidgets('the cap commits a valid value and notifies the bridge', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('afk-parallel-orbs')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('afk-parallel-orbs')),
        '7',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(settings.afkParallelOrbs, 7);
      expect(changes, 1);
      expect((await SettingsRepository.load()).afkParallelOrbs, 7);
    });

    testWidgets('the cap rejects an out-of-bounds value and saves nothing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('afk-parallel-orbs')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('afk-parallel-orbs')),
        '11',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      // Out of the 1–10 bounds: a problem is shown, nothing is saved.
      expect(find.textContaining('between 1 and 10'), findsOneWidget);
      expect(settings.afkParallelOrbs, 5);
      expect(changes, 0);
    });

    testWidgets('the model commits a valid value and notifies the bridge', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
      await tester.enterText(
        find.byKey(const ValueKey('afk-model')),
        'zhipu/glm-4.7',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(settings.afkModel, 'zhipu/glm-4.7');
      expect(changes, 1);
      expect((await SettingsRepository.load()).afkModel, 'zhipu/glm-4.7');
    });

    testWidgets('the model rejects a malformed value and saves nothing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
      await tester.enterText(
        find.byKey(const ValueKey('afk-model')),
        'no-slash-here',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(find.textContaining('"provider/model"'), findsOneWidget);
      expect(settings.afkModel, '');
      expect(changes, 0);
    });

    testWidgets(
      'the model commits on focus loss (no keypress) and notifies the bridge',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        var changes = 0;
        final settings = await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          onAfkChanged: () => changes++,
        );

        await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
        await tester.enterText(
          find.byKey(const ValueKey('afk-model')),
          'zhipu/glm-4.7',
        );
        final modelFocus = focusNodeOf(tester, const ValueKey('afk-model'));
        expect(modelFocus.hasPrimaryFocus, isTrue);

        // No Enter, no done action: the user moves on to the cap field, and
        // the focus loss is what must commit the typed model (issue #419).
        await tester.tap(find.byKey(const ValueKey('afk-parallel-orbs')));
        await tester.pump();
        expect(modelFocus.hasPrimaryFocus, isFalse);

        expect(settings.afkModel, 'zhipu/glm-4.7');
        expect(changes, 1);
        expect((await SettingsRepository.load()).afkModel, 'zhipu/glm-4.7');
      },
    );

    testWidgets('clearing the model and losing focus removes the pinned key', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {
        'afk.model': 'zhipu/glm-4.7',
      });
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );
      expect(settings.afkModel, 'zhipu/glm-4.7');

      await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
      await tester.enterText(find.byKey(const ValueKey('afk-model')), '');
      await tester.tap(find.byKey(const ValueKey('afk-parallel-orbs')));
      await tester.pump();

      expect(settings.afkModel, '');
      expect(changes, 1);
      expect((await SettingsRepository.load()).afkModel, '');
    });

    testWidgets(
      'the cap commits on focus loss (no keypress) and notifies the bridge',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        var changes = 0;
        final settings = await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          onAfkChanged: () => changes++,
        );

        await scrollSettings(
          tester,
          find.byKey(const ValueKey('afk-parallel-orbs')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('afk-parallel-orbs')),
          '7',
        );
        final capFocus = focusNodeOf(
          tester,
          const ValueKey('afk-parallel-orbs'),
        );
        expect(capFocus.hasPrimaryFocus, isTrue);

        // The user moves on to the model field: the focus loss must commit
        // the typed cap, with no keypress in between (issue #419).
        await tester.tap(find.byKey(const ValueKey('afk-model')));
        await tester.pump();
        expect(capFocus.hasPrimaryFocus, isFalse);

        expect(settings.afkParallelOrbs, 7);
        expect(changes, 1);
        expect((await SettingsRepository.load()).afkParallelOrbs, 7);
      },
    );
  });
}
