import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/notify/model/firebase_service_account.dart';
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

  /// The daemon-control value the start/stop calls answer with (issue
  /// #656); defaults to [reportValue] when `null`.
  TunnelReport? daemonReportValue;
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
  status: TunnelStatus.connected,
  magicDnsName: 'test-host.tailnet-test.ts.net.',
  tailnetIp: '100.100.100.100',
);

/// The connected report with the serve edge fronted (ADR-0014, #655):
/// the report the Settings' status section renders the remote-access URL
/// from (issue #656).
const TunnelReport _kServeUpReport = TunnelReport(
  status: TunnelStatus.connected,
  magicDnsName: 'test-host.tailnet-test.ts.net.',
  tailnetIp: '100.100.100.100',
  serve: TunnelServeState.active,
  serveUrl: 'https://test-host.tailnet-test.ts.net',
);

/// The connected report with the serve config denied on this host
/// (ADR-0014, #655): the report carries the one-time-fix guidance.
const TunnelReport _kServeDeniedReport = TunnelReport(
  status: TunnelStatus.connected,
  magicDnsName: 'test-host.tailnet-test.ts.net.',
  tailnetIp: '100.100.100.100',
  serve: TunnelServeState.denied,
  serveGuidance: 'sudo tailscale set --operator=\$USER',
);

const TunnelReport _kDownReport = TunnelReport(
  status: TunnelStatus.installedNotRunning,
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
    String? tunnelUrl,
    VoidCallback? onNotifyToggled,
    VoidCallback? onPushProjectCommitted,
    VoidCallback? onServiceAccountCommitted,
    String? serviceAccountPath,
    VoidCallback? onAfkChanged,
    VoidCallback? onTailscaleReconfigure,
  }) async {
    final settings = await SettingsRepository.load();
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
              onTailscaleReconfigure: onTailscaleReconfigure,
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
    testWidgets('a connected tunnel shows the status and the MagicDNS name', (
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
      // The connected node's MagicDNS name (the serve-URL raw material).
      expect(find.text('test-host.tailnet-test.ts.net.'), findsOneWidget);
      expect(find.textContaining('connected to the tailnet'), findsOneWidget);
      // An up tunnel needs no recheck or daemon start; it carries the
      // daemon stop (issue #656) and — server mode — the re-configure
      // control.
      expect(find.text('Check now'), findsNothing);
      expect(find.text('Start Tailscale'), findsNothing);
      expect(find.byKey(const ValueKey('tunnel-daemon-stop')), findsOneWidget);
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
    });

    testWidgets('a not-connected tunnel shows the lifecycle state', (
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
      expect(
        find.text('Tailscale installed, daemon not running'),
        findsOneWidget,
      );
      expect(find.textContaining('start the Tailscale daemon'), findsOneWidget);
      expect(find.text('Check now'), findsOneWidget);
      // The daemon lifecycle controls (issue #656): start (the daemon is
      // not running), no stop; no re-configure in the lifecycle row — it
      // sits below.
      expect(find.byKey(const ValueKey('tunnel-daemon-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('tunnel-daemon-stop')), findsNothing);
    });

    testWidgets('the daemon start asks the bridge and shows the new report', (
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
      tunnel.daemonReportValue = _kUpReport;
      await tester.tap(find.byKey(const ValueKey('tunnel-daemon-start')));
      await tester.pump();

      expect(tunnel.actions, ['daemon-start']);
      expect(find.text('Tunnel up'), findsOneWidget);
      expect(find.text('Check now'), findsNothing);
    });

    testWidgets('the daemon stop confirms first, then stops only the '
        'daemon (issue #656)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      await tester.tap(find.byKey(const ValueKey('tunnel-daemon-stop')));
      await tester.pump();

      // The confirmation states the stop semantics: only the daemon stops,
      // the bridge and the app keep running, the tailnet goes down with
      // the daemon, and stopping may need elevation.
      expect(
        find.textContaining('stops only the Tailscale daemon'),
        findsOneWidget,
      );
      expect(
        find.textContaining('bridge and the app keep running'),
        findsOneWidget,
      );
      expect(find.textContaining('tailnet goes down'), findsOneWidget);
      expect(find.textContaining('elevation'), findsOneWidget);

      // Confirming drives the daemon stop and adopts the fresh report.
      tunnel.daemonReportValue = _kDownReport;
      await tester.tap(
        find.byKey(const ValueKey('tunnel-daemon-stop-confirm')),
      );
      await tester.pump();

      expect(tunnel.actions, ['daemon-stop']);
      expect(
        find.text('Tailscale installed, daemon not running'),
        findsOneWidget,
      );
    });

    testWidgets('cancelling the daemon-stop confirmation stops nothing', (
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
      await tester.tap(find.byKey(const ValueKey('tunnel-daemon-stop')));
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pump();

      expect(tunnel.actions, isEmpty);
      expect(find.text('Tunnel up'), findsOneWidget);
    });

    testWidgets('the serve state renders the remote-access URL when active '
        '(issue #655/#656)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kServeUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.client,
        tunnelClient: tunnel,
        tunnelUrl: 'https://test-host.tailnet-test.ts.net/',
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(
        find.text(
          'Remote access: https://test-host.tailnet-test.ts.net '
          '(serve active)',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('tunnel-serve-url')), findsOneWidget);
    });

    testWidgets('a denied serve state renders the one-time-fix guidance '
        '(issue #655/#656)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kServeDeniedReport;
      await pumpSettings(
        tester,
        mode: AppMode.client,
        tunnelClient: tunnel,
        tunnelUrl: 'https://test-host.tailnet-test.ts.net/',
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(find.text('sudo tailscale set --operator=\$USER'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tunnel-serve-guidance')),
        findsOneWidget,
      );
    });

    testWidgets('a connected tunnel without serve says remote access is '
        'not fronted yet (issue #656)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.client,
        tunnelClient: tunnel,
        tunnelUrl: 'https://test-host.tailnet-test.ts.net/',
      );

      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(find.textContaining('not fronted yet'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tunnel-serve-inactive')),
        findsOneWidget,
      );
    });

    testWidgets('a connected tunnel needs no setup (issue #656)', (
      tester,
    ) async {
      // The "Set up the tunnel" wizard entry is gone from the tunnel
      // section: the re-configure control replaces it (it opens the
      // wizard until #657 binds its own flow).
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      expect(find.byKey(const ValueKey('tunnel-setup')), findsNothing);
      expect(find.text('Set up the tunnel'), findsNothing);
      expect(find.text('Re-configure'), findsOneWidget);
    });

    testWidgets('a bridge without a tunnel says so', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportValue = const TunnelReport(status: TunnelStatus.notConfigured);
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
  });

  group('SettingsTab re-configure (issue #656)', () {
    testWidgets('the hook fires when bound (#657\'s flow)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var reconfigures = 0;
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
        onTailscaleReconfigure: () => reconfigures++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
      await tester.pump();

      expect(reconfigures, 1);
      // The bound hook replaces the wizard: no dialog opens.
      expect(find.byKey(const ValueKey('setup-tunnel-name')), findsNothing);
    });

    testWidgets('unbound, the control opens the interim wizard', (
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

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
      await tester.pump();

      // The interim wizard (issue #34) — #657 replaces its driving, #659
      // removes it.
      expect(find.byKey(const ValueKey('setup-tunnel-name')), findsOneWidget);
    });

    testWidgets('client mode has no re-configure control', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: tunnel);

      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsNothing);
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

      // The Cloudflare Access "Connect" section is gone: on a tailnet it
      // can never succeed.
      expect(find.text('Access login'), findsNothing);
      expect(find.text('Connect'), findsNothing);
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

      // The wizard entry moved into the re-configure control (issue #656):
      // until #657 binds its own flow, Re-configure opens the interim
      // wizard.
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
      expect(find.text('Set up the tunnel'), findsNothing);
    });

    testWidgets('client mode does not offer the assisted setup', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'host.tunnelUrl': 'https://bridge.example.com/',
        'client.tailscaleExplainerDismissed': true,
      });
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: tunnel);

      // The not-connected lifecycle state, with the daemon start control
      // (issue #656); no re-configure (the flow runs on the host).
      expect(
        find.text('Tailscale installed, daemon not running'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('tunnel-daemon-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsNothing);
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

      // The re-configure control stays available (it re-runs the whole
      // flow, not just the missing setup).
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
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
          find.byKey(const ValueKey('tunnel-reconfigure')),
        );
        await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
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
          find.byKey(const ValueKey('tunnel-reconfigure')),
        );
        await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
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
          find.byKey(const ValueKey('tunnel-reconfigure')),
        );
        await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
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
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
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
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      await tester.tap(find.byKey(const ValueKey('tunnel-reconfigure')));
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
