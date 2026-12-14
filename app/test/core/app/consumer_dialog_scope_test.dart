import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app.dart';
import 'package:opencodebridge/core/app/bridge_launcher.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Consumer-dialog scope regression (issue #590), pumped through the
/// **production tree shape**: the app's [UncontrolledProviderScope] must sit
/// above the [MaterialApp]. It used to sit *inside the home route* — below the
/// root Navigator the dialog and bottom-sheet routes mount on — so a
/// Consumer dialog (`TunnelSetupWizardDialog`, `NewOrbSheet`) was mounted
/// above the scope and its first `ref.read` threw
/// `Bad state: No ProviderScope found`: every wizard button died silently
/// (the live trace: `tunnel_setup_wizard.dart:80` → `_login`, 2026-12-10).
///
/// The per-widget tests (settings_tab_test et al.) pump `ProviderScope >
/// MaterialApp > section` — the dialog ends up *under* their scope there, so
/// the production ordering was never reproduced. These tests drive the real
/// `OpenCodeBridgeApp` (fake launcher + stand-in bridge, the app_test
/// pattern) and open the dialogs through the real UI path.
void main() {
  group('the Consumer dialog routes under the production scope (issue #590)', () {
    testWidgets(
      'the setup wizard reads tunnelProvider from the root tree: the login '
      'tap reaches the bridge',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // Real HTTP against the stand-in bridge (the app_test server pattern):
        // the wizard's login is a real POST the stand-in records.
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

          // Settings tab → the tunnel section (the report landed: the section
          // renders its buttons, server mode).
          await tester.tap(
            find.descendant(
              of: find.byType(NavigationBar),
              matching: find.text('Settings'),
            ),
          );
          await tester.pump();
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

          // The tap that died with `Bad state: No ProviderScope found`: the
          // repository the wizard reads through tunnelProvider.
          await tester.tap(find.byKey(const ValueKey('setup-login')));
          await _deliverToStandIn(tester); // the login POST lands

          expect(
            standIn.recorded,
            contains('POST /api/tunnel/login'),
            reason:
                'the wizard login reached the bridge (no No ProviderScope '
                'crash — issue #590)',
          );
          expect(
            find.textContaining('Logged in to Cloudflare'),
            findsOneWidget,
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

        // Orbs tab → the New-orb FAB: the sheet's build reads
        // orbCreationProvider (the same crash shape as the wizard).
        await tester.tap(
          find.descendant(
            of: find.byType(NavigationBar),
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

/// An [EventsSource] override that records nothing and connects nowhere (the
/// app_test `_RecordingEventsSource` pattern): the real SSE client against the
/// plain stand-in would keep a reconnect loop pending.
class _NoopEventsSource extends EventsSource {
  @override
  void bind(EventSource? source) {
    state = source;
  }
}

/// The [BridgeLauncher] fake (the app_test pattern): announces the stand-in's
/// URI as the child's health URI.
class _FakeLauncher implements BridgeLauncher {
  _FakeLauncher({this.healthUri});

  final Uri? healthUri;

  int startCalls = 0;
  int stopCalls = 0;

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
      // GET /api/tunnel answers a real down-status report (the shape the
      // bridge's endpoint writes: status/running/connections/port/hostname/
      // missing/details — the app-side TunnelRepository parses it). The test
      // must not ride TunnelReport.fromJson's defaults (a malformed payload
      // falls through to `down`): the wizard's setup section renders on a
      // REAL down report (issue #590's regression test).
      final isTunnelReport =
          req.method == 'GET' && req.uri.path == '/api/tunnel';
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          isTunnelReport
              ? '{"status":"down","running":false,"connections":0,'
                    '"port":null,"hostname":null,"missing":[],'
                    '"details":[]}'
              : '[]',
        );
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
