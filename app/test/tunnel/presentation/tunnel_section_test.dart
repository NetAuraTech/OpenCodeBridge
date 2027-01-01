/// The Settings tab's tunnel section's tests (issue #709, spec #698): the
/// section moved out of the settings widget file into the tunnel domain's
/// presentation (`lib/tunnel/presentation/tunnel_section.dart`), and its
/// widget tests follow it here — the same seams the settings-tab tests drove
/// (the `tunnelProvider` override with the scripted-repository fake, the
/// `appActionsProvider` bag for the re-configure hook), through the
/// `SettingsTab`'s rendering of the section.
///
/// The section's behavior is pinned exactly as before the move: the
/// lifecycle states, the serve states, the daemon controls with their
/// confirmation, the retry path, and the re-configure control (the bound
/// hook and the fallback flow). A change to the tunnel concern now touches
/// one domain's test file, not the settings tab's.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';
import 'package:opencodebridge/tunnel/tunnel_providers.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A scripted [TunnelRepository] for the section tests.
class FakeTunnelClient extends TunnelRepository {
  FakeTunnelClient() : super(Uri.parse('http://bridge.test/'));

  TunnelReport? reportValue;
  Object? reportError;

  /// How many times [report] was fetched (initial load, explicit refresh,
  /// post-action re-fetch) — pins the no-polling refresh contract (#777).
  int reportCalls = 0;

  /// The daemon-control value the start/stop calls answer with (issue
  /// #656); defaults to [reportValue] when `null`.
  TunnelReport? daemonReportValue;
  final List<String> actions = [];

  @override
  Future<TunnelReport> report() async {
    reportCalls++;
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

/// The connected report carrying the serving bridge version (#776).
const TunnelReport _kVersionedUpReport = TunnelReport(
  status: TunnelStatus.connected,
  magicDnsName: 'test-host.tailnet-test.ts.net.',
  tailnetIp: '100.100.100.100',
  bridgeVersion: '1.2.3',
);

void main() {
  Future<void> pumpSettings(
    WidgetTester tester, {
    AppMode mode = AppMode.client,
    Uri? localBridgeUri,
    FakeTunnelClient? tunnelClient,
    String? tunnelUrl,
    VoidCallback? onTailscaleReconfigure,
  }) async {
    final settings = await SettingsRepository.load();
    if (tunnelUrl != null) settings.tunnelUrl = tunnelUrl;
    // The section reads its domain inputs from the app-level kept-alive
    // providers (ADR-0011): the constructor-injection fakes map one-to-one
    // onto these overrides. The tunnel override is `null` when nothing is
    // injected, matching the provider's own default (no bridge: the section
    // shows "No bridge configured.").
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          tunnelProvider.overrideWithValue(tunnelClient),
          appModeProvider.overrideWithValue(
            AppModeEntry(mode: mode, localBridgeUri: localBridgeUri),
          ),
          appActionsProvider.overrideWithValue(
            AppActionsBag(onTailscaleReconfigure: onTailscaleReconfigure),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsTab())),
      ),
    );
    await tester.pump();
    // The Tunnel section lives on the Connection Settings tab (issue #804).
    final tab = find.byKey(const ValueKey('settings-tab-connection'));
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }

  /// The Tunnel section sits mid-list: drag until [target] is built and
  /// visible, re-centred so every scroll-then-interact call lands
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

  group('TunnelSection', () {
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
      expect(
        find.text('Tunnel up · connected to the tailnet (100.100.100.100)'),
        findsOneWidget,
      );
      // The connected node's MagicDNS name (the serve-URL raw material)
      // rides the MagicDNS diagnostic line now (the status is one line).
      expect(
        find.textContaining('test-host.tailnet-test.ts.net.'),
        findsOneWidget,
      );
      expect(find.textContaining('connected to the tailnet'), findsOneWidget);
      // An up tunnel carries the explicit refresh (#777: available in
      // every state), no daemon start, the daemon stop (issue #656) and
      // the re-configure control (issue #670: both modes).
      expect(find.text('Check now'), findsOneWidget);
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
        find.text(
          'Tailscale installed, daemon not running · '
          'start the Tailscale daemon to enable remote access',
        ),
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
      expect(
        find.text('Tunnel up · connected to the tailnet (100.100.100.100)'),
        findsOneWidget,
      );
      // The explicit refresh stays available after the action (#777).
      expect(find.text('Check now'), findsOneWidget);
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
        find.text(
          'Tailscale installed, daemon not running · '
          'start the Tailscale daemon to enable remote access',
        ),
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
      expect(
        find.text('Tunnel up · connected to the tailnet (100.100.100.100)'),
        findsOneWidget,
      );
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
      // section: the re-configure control replaces it (it opens the #657
      // setup flow).
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );

      // The Language section (issue #784) pushed Tunnel below the fold.
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      expect(find.byKey(const ValueKey('tunnel-setup')), findsNothing);
      expect(find.text('Set up the tunnel'), findsNothing);
      expect(find.text('Re-configure'), findsOneWidget);
    });

    testWidgets('diagnostics show MagicDNS, IP, serve state and bridge '
        'version (#776)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kVersionedUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(find.byKey(const ValueKey('tunnel-magic-dns')), findsOneWidget);
      expect(
        find.text('MagicDNS: test-host.tailnet-test.ts.net.'),
        findsOneWidget,
      );
      expect(find.text('Tailnet IP: 100.100.100.100'), findsOneWidget);
      expect(find.byKey(const ValueKey('tunnel-serve-state')), findsOneWidget);
      expect(find.text('Serve: inactive'), findsOneWidget);
      expect(find.text('Bridge version: 1.2.3'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tunnel-bridge-version')),
        findsOneWidget,
      );
    });

    testWidgets('diagnostics for a not-connected state show unavailable '
        'identity fields and the bridge version (#776)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportValue = const TunnelReport(
          status: TunnelStatus.runningNotConnected,
          bridgeVersion: '1.2.3',
        );
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(
        find.text(
          'Tailscale running, not connected · '
          'sign in to the tailnet to enable remote access',
        ),
        findsOneWidget,
      );
      expect(find.text('MagicDNS: —'), findsOneWidget);
      expect(find.text('Tailnet IP: —'), findsOneWidget);
      expect(find.text('Serve: inactive'), findsOneWidget);
      expect(find.text('Bridge version: 1.2.3'), findsOneWidget);
    });

    testWidgets('a failing probe renders the bounded diagnostic guidance '
        '(#777)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportValue = TunnelReport(
          status: TunnelStatus.notInstalled,
          diagnosticCategory: TunnelDiagnosticCategory.cliMissing,
          diagnosticGuidance: TunnelDiagnosticCategory.cliMissing.guidance,
        );
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(
        find.byKey(const ValueKey('tunnel-diagnostic-guidance')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Tailscale CLI not found. Install Tailscale, '
          'then check again.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('Check now is available when connected and re-fetches '
        '(#777)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(tunnel.reportCalls, 1);
      // The state moved while the section was shown: the explicit refresh
      // adopts the fresh report.
      tunnel.reportValue = _kDownReport;
      await tester.tap(find.byKey(const ValueKey('tunnel-check')));
      await tester.pump();
      expect(tunnel.reportCalls, 2);
      expect(
        find.text(
          'Tailscale installed, daemon not running · '
          'start the Tailscale daemon to enable remote access',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the report does not poll: only the initial load fetches '
        '(#777)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()..reportValue = _kUpReport;
      await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        tunnelClient: tunnel,
      );
      await scrollSettings(tester, find.byKey(const ValueKey('tunnel-status')));
      expect(tunnel.reportCalls, 1);
      // Time passing alone must not re-fetch.
      await tester.pump(const Duration(seconds: 5));
      expect(tunnel.reportCalls, 1);
    });

    testWidgets('not_configured shows the bridge version when present '
        '(#776)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tunnel = FakeTunnelClient()
        ..reportValue = const TunnelReport(
          status: TunnelStatus.notConfigured,
          bridgeVersion: '1.2.3',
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
      expect(find.text('Bridge version: 1.2.3'), findsOneWidget);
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
      expect(
        find.text('Tunnel up · connected to the tailnet (100.100.100.100)'),
        findsOneWidget,
      );
    });

    testWidgets('client mode without a tunnel url has no tunnel section', (
      tester,
    ) async {
      // The explainer is dismissed: this test is about the tunnel section,
      // and the (issue #678) taller explainer card would push the section
      // out of the lazily-built ListView's viewport.
      SharedPreferences.setMockInitialValues(const {
        'client.tailscaleExplainerDismissed': true,
      });
      // No tunnel URL: the app seeds no tunnel repository (the provider is
      // the gate in the ADR-0011 world), so the section is pointed nowhere.
      // The (absent) repository must not be called.
      final tunnel = FakeTunnelClient();
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: null);

      // The Language section (issue #784) pushed Tunnel below the fold.
      await scrollSettings(tester, find.text('No bridge configured.'));
      expect(find.text('No bridge configured.'), findsOneWidget);
      expect(tunnel.actions, isEmpty);
    });
  });

  group('TunnelSection re-configure (issue #656)', () {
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
      // The bound hook replaces the local flow: no dialog opens.
      expect(
        find.byKey(const ValueKey('tailscale-progress-title')),
        findsNothing,
      );
    });

    testWidgets('unbound, the control opens the #657 setup flow', (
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

      // The #657 flow's dialog — the wizard entry (#34) is gone. The
      // re-triggered path runs the flow straight
      // away (no first-launch prompt): the default spawner cannot run
      // `tailscale` in the fake zone, so the login leg fails and the
      // failure shape answers (the Retry) — settle it to drain the
      // fake-zone spawn timer.
      expect(
        find.byKey(const ValueKey('tailscale-progress-title')),
        findsOneWidget,
      );
      expect(find.text('Install Tailscale?'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.textContaining('sign-in did not complete'), findsOneWidget);
    });

    testWidgets('a non-completed re-configure re-fetches the report '
        '(#777)', (tester) async {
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
      await tester.pumpAndSettle();
      // The unbound flow fails (no `tailscale` in the fake zone), so the
      // section re-fetches instead of adopting a flow report.
      expect(tunnel.reportCalls, greaterThan(1));
    });

    testWidgets('client mode has the re-configure control too (issue #670)', (
      tester,
    ) async {
      // The explainer is dismissed: this test is about the re-configure
      // control, and the (issue #678) taller explainer card would push the
      // tunnel section out of the lazily-built ListView's viewport.
      SharedPreferences.setMockInitialValues(const {
        'client.tailscaleExplainerDismissed': true,
      });
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: tunnel);

      // The re-configure control is mode-agnostic (issue #670): the flow
      // drives the bridge's endpoints through the seeded repository, so a
      // client device can re-run it too (the host's tailnet changed, the
      // serve config broke). The Language section (issue #784) pushed it
      // below the fold.
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
    });
  });

  group('TunnelSection Tailscale setup (ADR-0014, #657)', () {
    testWidgets('server mode with a down tunnel offers the setup flow', (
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

      // The setup flow is the re-configure control's (issue #656): it opens
      // #657's TailscaleSetupDialog — the "Set up the tunnel" wizard entry
      // is gone (the ADR-0003 retirement).
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
      expect(find.text('Set up the tunnel'), findsNothing);
    });

    testWidgets('client mode offers the setup flow too (issue #670)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {
        'host.tunnelUrl': 'https://bridge.example.com/',
        'client.tailscaleExplainerDismissed': true,
      });
      final tunnel = FakeTunnelClient()..reportValue = _kDownReport;
      await pumpSettings(tester, mode: AppMode.client, tunnelClient: tunnel);

      // The bridge profiles form (issue #774) sits above the Tunnel
      // section: scroll it into view before asserting on it.
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );

      // The not-connected lifecycle state, with the daemon start control
      // (issue #656) AND the re-configure control (issue #670: the flow is
      // mode-agnostic — it drives the bridge's endpoints through the seeded
      // repository).
      expect(
        find.text(
          'Tailscale installed, daemon not running · '
          'start the Tailscale daemon to enable remote access',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('tunnel-daemon-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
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
      // flow, not just the missing setup). The Language section (issue
      // #784) pushed it below the fold.
      await scrollSettings(
        tester,
        find.byKey(const ValueKey('tunnel-reconfigure')),
      );
      expect(find.byKey(const ValueKey('tunnel-reconfigure')), findsOneWidget);
    });

    testWidgets(
      'the re-triggered flow runs straight into the configuration (no '
      'cloudflared-driving step, no prompt)',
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

        // The re-triggered path: no first-launch prompt (the user already
        // asked from Settings) — the progress shape shows, and the flow
        // drives the tailscale legs through the host seam. In the widget
        // test the default spawner cannot run `tailscale`, so the login leg
        // fails and the flow answers the failure with the explanation (the
        // Retry shape) — the installed-not-running state, no reinstall.
        expect(find.text('Install Tailscale?'), findsNothing);
        expect(
          find.byKey(const ValueKey('tailscale-progress-title')),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('sign-in did not complete'), findsOneWidget);
      },
    );

    testWidgets(
      'the flow has no Cloudflare dashboard step and no cloudflared-driving '
      'step (the wizard is gone from the flow)',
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
        await tester.pumpAndSettle();

        // No wizard inputs, no dashboard deep links, no Cloudflare
        // vocabulary anywhere in the flow's shape (the ADR-0003 retirement).
        expect(find.byKey(const ValueKey('setup-tunnel-name')), findsNothing);
        expect(find.byKey(const ValueKey('setup-hostname')), findsNothing);
        expect(find.byKey(const ValueKey('setup-credentials')), findsNothing);
        expect(find.textContaining('Cloudflare'), findsNothing);
        expect(find.textContaining('cfargotunnel'), findsNothing);
      },
    );
  });
}
