import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app.dart';
import 'package:opencodebridge/core/app/bridge_launcher.dart';
import 'package:opencodebridge/core/app/home_shell.dart';
import 'package:opencodebridge/core/net/bridge_base_providers.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Consumer-dialog scope regression (issue #590), pumped through the
/// **production tree shape**: the app's [UncontrolledProviderScope] must sit
/// above the [MaterialApp]. It used to sit *inside the home route* — below the
/// root Navigator the dialog and bottom-sheet routes mount on — so a
/// Consumer dialog (`TailscaleSetupDialog`, `NewOrbSheet`) was mounted
/// above the scope and its first `ref.read` threw
/// `Bad state: No ProviderScope found`: every dialog button died silently
/// (the live trace: `tunnel_setup_wizard.dart:80` → `_login`, 2026-12-10 —
/// the wizard since retired into `tailscale_setup.dart`, ticket #657; the
/// dialog it answers is the same shape the regression pinned).
///
/// The per-widget tests (settings_tab_test et al.) pump `ProviderScope >
/// MaterialApp > section` — the dialog ends up *under* their scope there, so
/// the production ordering was never reproduced. These tests drive the real
/// `OpenCodeBridgeApp` (fake launcher + stand-in bridge, the app_test
/// pattern) and open the dialogs through the real UI path.
void main() {
  group('the Consumer dialog routes under the production scope (issue #590)', () {
    testWidgets(
      'the Tailscale setup dialog reads tunnelProvider from the root tree: '
      'the re-triggered tap reaches the bridge',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // Real HTTP against the stand-in bridge (the app_test server pattern):
        // the dialog's report GET and the flow's serve POST are real requests
        // the stand-in records.
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final standIn = await _bindStandIn(tester);
        try {
          final launcher = _FakeLauncher(healthUri: standIn.uri);
          await tester.pumpWidget(
            OpenCodeBridgeApp(
              launcher: launcher,
              overrides: [
                eventsSourceProvider.overrideWith(() => _NoopEventsSource()),
              ],
            ),
          );
          await tester.pump(); // settings load
          await tester.tap(find.text('Start')); // server (preselected)
          await tester.pump();
          await _deliverToStandIn(tester); // the seed + tunnel-report GETs
          await _dismissFirstLaunchPrompt(tester);

          // Settings tab → the tunnel section (the report landed: the section
          // renders its buttons, server mode).
          await tester.tap(
            find.descendant(
              of: find.byType(HomeBottomBar),
              matching: find.text('Settings'),
            ),
          );
          await tester.pump();
          await _deliverToStandIn(tester);

          // The Tunnel section lives on the Connection Settings tab (issue
          // #804). No pumpAndSettle anywhere in this harness (see below), so
          // drive the tab-switch animation with explicit pumps.
          final connectionTab = find.byKey(
            const ValueKey('settings-tab-connection'),
          );
          await tester.ensureVisible(connectionTab);
          await tester.tap(connectionTab);
          // The first pump starts the tab-switch ticker at elapsed 0; the
          // next four cover the 300 ms transition with margin.
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          await _deliverToStandIn(tester);

          // No pumpAndSettle anywhere in this harness: the connection
          // monitor's polling timer and the tunnel section's loading spinner
          // never settle on the fake clock (the app_test server pattern pumps
          // explicitly and delivers the real HTTP through runAsync).
          // The re-configure control (issue #656) opens the interim wizard
          // until #657 binds its own flow.
          final setup = find.byKey(const ValueKey('tunnel-reconfigure'));
          await tester.dragUntilVisible(
            setup,
            find.byType(ListView),
            const Offset(0, -200),
          );
          await tester.pump();
          await tester.tap(setup);
          for (var i = 0; i < 4; i++) {
            await tester.pump(const Duration(milliseconds: 100)); // dialog fade
          }

          // The re-triggered path runs the flow straight away (no prompt —
          // the user already asked from Settings): the Consumer dialog built
          // under the production scope — the #590 crash point (its first
          // `ref.read` resolved, its first frame painted). The stand-in
          // answers the section's load with `not_installed` (the button
          // renders) and the dialog's flow with a FINISHED report
          // (connected + serve active): the flow takes the finished-state
          // shortcut and the dialog shows the done shape — the fake zone's
          // process seam is never reached, so no spawn timer is left pending
          // at teardown.
          await _deliverToStandIn(tester); // the dialog's own report GET
          expect(
            find.text('Remote access is live'),
            findsOneWidget,
            reason:
                'the Consumer dialog completed its flow under the production '
                'scope (no No ProviderScope crash — issue #590)',
          );
          expect(
            find.text('https://test-host.tailnet-test.ts.net'),
            findsOneWidget,
          );
          // The dialog's flow leg reached the bridge: the re-triggered
          // path's report GET is recorded (the tap wired the dialog to the
          // provider's repository — the read itself never threw).
          expect(
            standIn.recorded.where((r) => r == 'GET /api/tunnel').length,
            greaterThanOrEqualTo(2),
            reason:
                'the dialog\'s flow read tunnelProvider and issued its own '
                'report GET (no No ProviderScope crash — issue #590)',
          );

          await _tearDownApp(tester, standIn);
        } finally {
          HttpOverrides.global = previousOverrides;
        }

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('the create-orb bottom sheet builds under the root tree', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});

      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final standIn = await _bindStandIn(tester);
      try {
        final launcher = _FakeLauncher(healthUri: standIn.uri);
        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [
              eventsSourceProvider.overrideWith(() => _NoopEventsSource()),
            ],
          ),
        );
        await tester.pump(); // settings load
        await tester.tap(find.text('Start')); // server (preselected)
        await tester.pump();
        await _deliverToStandIn(tester); // the seed + orb-list GETs
        await _dismissFirstLaunchPrompt(tester);

        // Orbs tab → the New-orb FAB: the sheet's build reads
        // orbCreationProvider (the same crash shape as the wizard).
        await tester.tap(
          find.descendant(
            of: find.byType(HomeBottomBar),
            matching: find.text('Orbs'),
          ),
        );
        await tester.pump();
        await _deliverToStandIn(tester);

        await tester.tap(find.byKey(const ValueKey('orbs-fab')));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100)); // sheet rise
        } // the sheet opened and BUILT (its ref reads resolved or threw)

        expect(
          find.text('New orb'),
          findsOneWidget,
          reason:
              'the sheet built under the production scope (its '
              'orbCreationProvider reads resolved — issue #590)',
        );

        await _tearDownApp(tester, standIn);
      } finally {
        HttpOverrides.global = previousOverrides;
      }

      debugDefaultTargetPlatformOverride = null;
    });
  });
}

/// Dismisses the desktop first-launch Tailscale prompt if the stand-in's
/// not-installed first report raised it (issue #670, #804): the Settings
/// tabs load the tunnel section only when their tab is opened, so the prompt
/// no longer races the section's own report GET.
Future<void> _dismissFirstLaunchPrompt(WidgetTester tester) async {
  if (find.text('Later').evaluate().isEmpty) return;
  await tester.tap(find.text('Later'));
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Unmounts the app tree (the container's disposal cancels the monitor's
/// timer) and tears the real I/O down in the real zone (the app_test
/// server-launch ordering).
Future<void> _tearDownApp(WidgetTester tester, _StandInBridge standIn) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(() async {
    sharedClientPool.forBase(standIn.uri).close(force: true);
    await standIn.close();
  });
}

/// A non-connecting [EventSource] override (the app_test `_RecordingEventsSource`
/// pattern): the real SSE client against the plain stand-in would keep a
/// reconnect loop pending. The fake overrides the whole notifier (issue #708:
/// the provider builds the source itself from the shared base), answering
/// inert streams for every base it is asked for.
class _NoopEventsSource extends EventsSource {
  @override
  EventSource? build() => _NoopEventSource(ref.watch(bridgeBaseProvider));
}

/// The inert [EventSource] over a base (the real SSE client would keep a
/// reconnect loop pending against the plain stand-in).
class _NoopEventSource implements EventSource {
  _NoopEventSource(this.base);

  final Uri? base;

  @override
  Stream<BridgeEvent> get events => const Stream<BridgeEvent>.empty();

  @override
  Stream<SessionGap> get gaps => const Stream<SessionGap>.empty();

  @override
  Stream<void> get reconnected => const Stream.empty();

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> reconnect() async {}
}

/// The [BridgeLauncher] fake (the app_test pattern): announces the stand-in's
/// URI as the child's health URI.
class _FakeLauncher implements BridgeLauncher {
  _FakeLauncher({this.healthUri});

  final Uri? healthUri;

  int startCalls = 0;
  int stopCalls = 0;

  @override
  Stream<BridgeRespawnEvent> get respawnEvents => const Stream.empty();

  @override
  Future<Uri> start() async {
    startCalls++;
    return healthUri ?? Uri.parse('http://127.0.0.1:1/');
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}

/// A stand-in bridge: a real loopback [HttpServer] recording every request
/// (`METHOD /path`), answering `GET /api/tunnel` with a real (down-status)
/// tunnel report and everything else `200 []` (the app_test `_StandInBridge`
/// pattern — every repository and endpoint gets a well-formed answer).
class _StandInBridge {
  _StandInBridge(this._server, this.uri);

  final HttpServer _server;
  final Uri uri;
  final List<String> recorded = [];

  /// How many `GET /api/tunnel` reports have been served so far: the section
  /// loads the report (the first), the setup dialog's flow reads its own
  /// (the second and on).
  int tunnelReportsServed = 0;

  Future<void> close() => _server.close(force: true);
}

Future<_StandInBridge> _bindStandIn(WidgetTester tester) async {
  final standIn = await tester.runAsync<_StandInBridge>(() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bound = _StandInBridge(
      server,
      Uri.parse('http://127.0.0.1:${server.port}/'),
    );
    server.listen((req) async {
      bound.recorded.add('${req.method} ${req.uri.path}');
      await req.drain<void>();
      // GET /api/tunnel answers a real tunnel report (the shape the bridge's
      // endpoint writes: status/magic_dns_name/tailnet_ip/serve/serve_url —
      // the app-side TunnelReport parses it). The test must not ride
      // TunnelReport.fromJson's defaults (a malformed payload falls through
      // to `not_installed`): the setup section renders on a REAL down report
      // (the first GET — the section's load), and the dialog's flow reads a
      // FINISHED report on its own GETs (connected + serve active — the
      // flow's finished-state shortcut, so the fake zone's process seam is
      // never reached; issue #590's regression test).
      final isTunnelReport =
          req.method == 'GET' && req.uri.path == '/api/tunnel';
      var body = '[]';
      if (isTunnelReport) {
        body = ++bound.tunnelReportsServed == 1
            ? '{"status":"not_installed"}'
            : '{"status":"connected","magic_dns_name":'
                  '"test-host.tailnet-test.ts.net",'
                  '"tailnet_ip":"100.100.100.100",'
                  '"serve":"active",'
                  '"serve_url":"https://test-host.tailnet-test.ts.net"}';
      }
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(body);
      await req.response.close();
    });
    return bound;
  });
  return standIn!;
}

/// Delivers the app's in-flight real-HTTP requests to the stand-in and drains
/// their continuations (the app_test `_deliverToStandIn` pattern).
Future<void> _deliverToStandIn(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  await tester.pump();
}
