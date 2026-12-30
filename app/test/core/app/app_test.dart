import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/app/bridge_launcher.dart';
import 'package:opencodebridge/core/net/bridge_base_providers.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/core/net/connection_monitor.dart';
import 'package:opencodebridge/core/net/net_providers.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app root (issue #512, ADR-0013): the bridge is an app-owned child
/// process started through the injectable [BridgeLauncher] seam. The server
/// tests here run against a fake launcher and a stand-in HTTP bridge (a real
/// loopback [HttpServer]) so the settings-sync handoff (#511 endpoints) is
/// observed on the wire, without spawning a real child.
void main() {
  group('OpenCodeBridgeApp', () {
    testWidgets(
      'desktop launch shows the mode choice; client Start opens the shell',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        await tester.pumpWidget(const OpenCodeBridgeApp());
        await tester.pump(); // settings load

        // The mode choice is shown at every desktop launch.
        expect(find.text('How do you want to run?'), findsOneWidget);

        // Choose client and start: no tunnel URL yet -> disconnected shell.
        await tester.tap(find.text('Client'));
        await tester.pump();
        await tester.tap(find.text('Start'));
        await tester.pump();

        expect(find.text('Sessions'), findsWidgets);
        expect(find.text('Docker'), findsWidgets);
        expect(find.text('Settings'), findsWidgets);

        // The mode is persisted for the next launch.
        expect((await SettingsRepository.load()).lastMode, AppMode.client);

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'a failed bridge start reports the error and stays on the mode choice',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // The launcher fails as it would when the bridge port is already held
        // by another instance (or the child binary is missing): the start
        // throws [BridgeLaunchFailed].
        final launcher = _FakeLauncher(
          failure: BridgeLaunchFailed('the bridge port is already held'),
        );

        await tester.pumpWidget(OpenCodeBridgeApp(launcher: launcher));
        await tester.pump(); // settings load

        // Server is the first-launch preselection; press Start directly.
        await tester.tap(find.text('Start'));
        await tester.pump();
        await tester.pump(); // the failed start lands

        // The mode screen is still up, with the error, no shell.
        expect(find.text('How do you want to run?'), findsOneWidget);
        expect(
          find.textContaining('Could not start the bridge'),
          findsOneWidget,
        );
        expect(launcher.startCalls, 1);

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('android launches straight into client mode', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});

      await tester.pumpWidget(const OpenCodeBridgeApp());
      await tester.pump(); // settings load

      expect(find.text('How do you want to run?'), findsNothing);
      expect(find.text('Sessions'), findsWidgets);

      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
      'windows launch shows the mode choice with server mode selectable '
      'and launching it (issue #544)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // The real networking dance (as the Linux server-launch test):
        // restore real HTTP for this test and bind a stand-in bridge, so
        // the Windows server launch can actually run.
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final standIn = await _bindStandIn(tester);
        try {
          final launcher = _FakeLauncher(healthUri: standIn.uri);
          final eventsSource = _RecordingEventsSource();

          await tester.pumpWidget(
            OpenCodeBridgeApp(
              launcher: launcher,
              overrides: [
                eventsSourceProvider.overrideWith(() => eventsSource),
              ],
            ),
          );
          await tester.pump(); // settings load

          // The mode choice is shown on Windows (issue #538: the desktop
          // gate covers Windows), with the phase-1 server gate REMOVED
          // (issue #544): server is selectable, no "not supported" text.
          expect(find.text('How do you want to run?'), findsOneWidget);
          expect(
            find.textContaining('not supported on this host'),
            findsNothing,
          );

          // Server is the first-launch preselection: Start launches the
          // bridge child (the Windows server path, contract-tested on the
          // Linux fakes end to end).
          await tester.tap(find.text('Start'));
          await tester.pump();
          await _deliverToStandIn(tester);

          expect(launcher.startCalls, 1);
          final container = tester
              .widget<UncontrolledProviderScope>(
                find.byType(UncontrolledProviderScope),
              )
              .container;
          expect(
            container.read(appModeProvider).mode,
            AppMode.server,
            reason: 'the Windows server launch seeded the mode entry',
          );

          // Quit: the launcher stops the child.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          expect(launcher.stopCalls, 1);

          // Let the startup handoffs' timers drain before the tree is
          // disposed: the AFK sync's probe and the connection monitor's
          // health probe schedule real-async work the fake zone must see
          // settle (the Linux server-launch test's quit ordering).
          await _deliverToStandIn(tester);
          await tester.runAsync(() async {
            sharedClientPool.forBase(standIn.uri).close(force: true);
            await standIn.close();
          });
        } finally {
          HttpOverrides.global = previousOverrides;
        }

        // The platform override must be off before the binding's
        // foundation-vars invariant check (the addTearDown would run after
        // it): the Linux server-launch test clears it inline for the same
        // reason.
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'server Start launches the child, seeds the mode, and stops it on quit',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // The real networking dance (the test binding stubs every HttpClient
        // suite-wide): restore real HTTP for this test, bind a stand-in bridge
        // on loopback, and point the fake launcher at it. The pooled clients
        // are created lazily per base on the first request, so the override
        // must be off before the app's first request.
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final standIn = await _bindStandIn(tester);
        try {
          final launcher = _FakeLauncher(healthUri: standIn.uri);
          final eventsSource = _RecordingEventsSource();

          await tester.pumpWidget(
            OpenCodeBridgeApp(
              launcher: launcher,
              overrides: [
                eventsSourceProvider.overrideWith(() => eventsSource),
              ],
            ),
          );
          await tester.pump(); // settings load

          // Server is the first-launch preselection; press Start.
          await tester.tap(find.text('Start'));
          await tester.pump(); // the fake launcher's start resolves
          // Deliver the startup AFK sync, the health probe, and the tabs'
          // first loads to the stand-in on the real event loop, then drain the
          // client continuations.
          await _deliverToStandIn(tester);

          // The startup AFK settings handoff rode the #511 HTTP endpoint.
          expect(standIn.recorded, contains('POST /api/afk/settings'));

          // The shell is up and the mode entry is seeded with the child URI.
          expect(find.text('Sessions'), findsWidgets);
          final container = tester
              .widget<UncontrolledProviderScope>(
                find.byType(UncontrolledProviderScope),
              )
              .container;
          final entry = container.read(appModeProvider);
          expect(entry.mode, AppMode.server);
          expect(entry.localBridgeUri, standIn.uri);

          // The shared event source was bound to the child (once, non-null).
          expect(eventsSource.bound, hasLength(1));
          expect(eventsSource.bound.single, isNotNull);

          // Quit: the tree unmounts, the root disposes, the launcher stops the
          // child with the ADR-0002 lifecycle.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          expect(launcher.stopCalls, 1);

          // Tear down the real I/O: close the stand-in and the pooled client
          // (the latter stops the keep-alive idle timer, a fake timer that
          // would otherwise stay pending at test end).
          await tester.runAsync(() async {
            sharedClientPool.forBase(standIn.uri).close(force: true);
            await standIn.close();
          });
        } finally {
          HttpOverrides.global = previousOverrides;
        }

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'the child dying mid-run flips the connection indicator to disconnected',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // No stand-in and no HttpOverrides tampering: the suite's stub answers
        // the startup AFK POST with a 400 (swallowed by the handoff). The fake
        // launcher's health URI is unreachable (port 1), and the connection
        // monitor is faked with a scriptable probe so the child-die flip is
        // driven without real I/O. The override value is not disposed by the
        // container (the provider's `ref.onDispose` only wraps the real
        // monitor), so the test owns the disposal — inline, at the end, before
        // the pending-timer invariant check.
        var alive = true;
        final monitor = ConnectionMonitor(
          interval: const Duration(milliseconds: 100),
          probe: (Uri uri) async => alive,
        );

        final launcher = _FakeLauncher(
          healthUri: Uri.parse('http://127.0.0.1:1/'),
        );
        final eventsSource = _RecordingEventsSource();

        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [
              connectionMonitorProvider.overrideWithValue(monitor),
              eventsSourceProvider.overrideWith(() => eventsSource),
            ],
          ),
        );
        await tester.pump(); // settings load

        // Server is the first-launch preselection; press Start.
        await tester.tap(find.text('Start'));
        await tester.pump(); // the start resolves, the monitor connects

        // The monitor's first probe (alive) reports connected.
        await tester.pump();
        expect(monitor.state, LinkState.connected);

        // The child dies: the next probe fails, the monitor reports the link
        // down.
        alive = false;
        await tester.pump(const Duration(milliseconds: 100)); // the tick fires
        await tester.pump(); // drain the probe continuation
        expect(monitor.state, LinkState.disconnected);

        // Cancel the monitor's polling timer (the test owns the override's
        // disposal; the container does not dispose it).
        monitor.dispose();

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'a died child shows the bridge-down error and the manual relaunch '
      'recovers the shell without an app restart (issue #513)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // Real HTTP against a real stand-in bridge (the child's counterpart):
        // the test binding's HttpClient stub cannot serve the SSE stream, so
        // the real loopback server stands in for the child process. The fake
        // launcher fakes the child process itself: it starts up (announcing
        // the stand-in's URI), then "dies" (the test closes the stand-in),
        // and a relaunch respawns it (a fresh stand-in on a fresh port, bound
        // before the tap — the tap's future runs inside a runAsync, so the
        // fake launcher must not nest one).
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final standIn = await _bindStandIn(tester);
        var relaunches = 0;
        // The fresh stand-in's URI, completed before the relaunch tap.
        final freshUri = Completer<Uri>();
        final launcher = _FakeLauncher(
          healthUri: standIn.uri,
          onRelaunch: () {
            relaunches++;
            return freshUri.future;
          },
        );
        // The events source records what the root binds: the relaunch must
        // re-seed it at the fresh child's base (the UI recovers without an
        // app restart).
        final eventsSource = _RecordingEventsSource();

        try {
          await tester.pumpWidget(
            OpenCodeBridgeApp(
              launcher: launcher,
              overrides: [
                eventsSourceProvider.overrideWith(() => eventsSource),
              ],
            ),
          );
          await tester.pump(); // settings load
          await tester.tap(find.text('Start'));
          await tester.pump();
          await _deliverToStandIn(tester);

          // The shell is up, connected to the child.
          expect(find.text('Sessions'), findsWidgets);
          expect(find.textContaining('bridge stopped answering'), findsNothing);

          // The child dies: the stand-in closes. The connection monitor's
          // probe fails on its next tick.
          await tester.runAsync(() async {
            sharedClientPool.forBase(standIn.uri).close(force: true);
            await standIn.close();
          });
          // One health-probe interval passes: the monitor reports the link
          // down, and the shell shows the visible bridge-down error.
          await tester.pump(const Duration(seconds: 6));
          await tester.pump();
          expect(
            find.textContaining('bridge stopped answering'),
            findsOneWidget,
          );
          // The indicator alone is not the only signal (AC #1).
          expect(find.text('Relaunch bridge'), findsOneWidget);

          // The manual relaunch (AC #2): a fresh child is spawned, the health
          // URI re-learned, the providers re-seeded — no app restart. The
          // fresh stand-in is bound first (the real event loop), its URI
          // resolved, then the tap runs the relaunch to completion.
          final fresh = await _bindStandIn(tester);
          freshUri.complete(fresh.uri);
          final relaunchDone = tester.tap(find.text('Relaunch bridge'));
          await tester.runAsync(() => relaunchDone);
          await tester.pump();
          await _deliverToStandIn(tester);

          expect(launcher.startCalls, 2, reason: 'the relaunch respawned');
          expect(relaunches, 1);
          expect(eventsSource.bound, hasLength(2));
          expect(eventsSource.bound.last, isNotNull);
          // The error is gone, the shell recovered.
          expect(find.textContaining('bridge stopped answering'), findsNothing);
          expect(find.text('Sessions'), findsWidgets);

          // The fake launcher emits no auto-respawn events: this test pins
          // the manual #513 surface/relaunch path. The bounded auto-respawn
          // (#834) is the launcher's event-driven path, covered by the
          // launcher tests and the auto-respawn app tests below.
          final startsBefore = launcher.startCalls;
          await tester.pump(const Duration(seconds: 30));
          expect(launcher.startCalls, startsBefore);

          // Tear down: quit stops the (relaunched) child.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          expect(launcher.stopCalls, 1);
          await tester.runAsync(() async {
            sharedClientPool.forBase(fresh.uri).close(force: true);
            await fresh.close();
          });
        } finally {
          HttpOverrides.global = previousOverrides;
        }

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'a crashed child auto-respawns visibly and recovers the shell without '
      'user action (issue #834)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        var alive = true;
        final monitor = ConnectionMonitor(
          interval: const Duration(milliseconds: 100),
          probe: (Uri uri) async => alive,
        );
        final initialUri = Uri.parse('http://127.0.0.1:1/');
        final freshUri = Uri.parse('http://127.0.0.1:2/');
        final launcher = _FakeLauncher(healthUri: initialUri);
        addTearDown(launcher.closeRespawnEvents);
        final eventsSource = _RecordingEventsSource();

        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [
              connectionMonitorProvider.overrideWithValue(monitor),
              eventsSourceProvider.overrideWith(() => eventsSource),
            ],
          ),
        );
        await tester.pump(); // settings load
        await tester.tap(find.text('Start'));
        await tester.pump();
        await tester.pump(); // the monitor's first probe (alive)
        expect(monitor.state, LinkState.connected);
        expect(launcher.startCalls, 1);

        // The child crashes on its own: the launcher declares attempt 1/3.
        launcher.emitRespawn(
          const BridgeRespawnEvent(
            kind: BridgeRespawnEventKind.attempting,
            attempt: 1,
            maxAttempts: 3,
          ),
        );
        await tester.pump();
        expect(find.textContaining('Restarting (attempt 1/3)'), findsOneWidget);
        expect(find.textContaining('bridge stopped answering'), findsNothing);

        // While the restart runs the health monitor may flip disconnected:
        // the terminal error surface stays suppressed during the attempt.
        alive = false;
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(monitor.state, LinkState.disconnected);
        expect(find.textContaining('bridge stopped answering'), findsNothing);
        expect(find.text('Relaunch bridge'), findsNothing);

        // The attempt succeeds: the launcher announces the fresh URI.
        alive = true;
        launcher.emitRespawn(
          BridgeRespawnEvent(
            kind: BridgeRespawnEventKind.restarted,
            attempt: 1,
            maxAttempts: 3,
            healthUri: freshUri,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(
          find.textContaining('Bridge restarted (attempt 1/3)'),
          findsOneWidget,
        );
        expect(find.textContaining('bridge stopped answering'), findsNothing);

        // The mode entry, providers, and monitor all re-seeded at the fresh
        // child's URI without calling launcher.start() again.
        expect(launcher.startCalls, 1);
        final container = tester
            .widget<UncontrolledProviderScope>(
              find.byType(UncontrolledProviderScope),
            )
            .container;
        expect(container.read(appModeProvider).localBridgeUri, freshUri);
        expect(eventsSource.bound, hasLength(2));
        expect(eventsSource.bound.last, isNotNull);
        expect(monitor.state, LinkState.connected);

        monitor.dispose();
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'auto-respawn exhaustion falls back to the manual bridge-down surface '
      'with diagnostics (issue #834)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        var alive = true;
        final monitor = ConnectionMonitor(
          interval: const Duration(milliseconds: 100),
          probe: (Uri uri) async => alive,
        );
        final launcher = _FakeLauncher(
          healthUri: Uri.parse('http://127.0.0.1:1/'),
          onRelaunch: () async => Uri.parse('http://127.0.0.1:1/'),
        );
        addTearDown(launcher.closeRespawnEvents);
        final eventsSource = _RecordingEventsSource();

        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [
              connectionMonitorProvider.overrideWithValue(monitor),
              eventsSourceProvider.overrideWith(() => eventsSource),
            ],
          ),
        );
        await tester.pump(); // settings load
        await tester.tap(find.text('Start'));
        await tester.pump();
        await tester.pump(); // the monitor's first probe (alive)

        launcher.emitRespawn(
          const BridgeRespawnEvent(
            kind: BridgeRespawnEventKind.attempting,
            attempt: 3,
            maxAttempts: 3,
          ),
        );
        await tester.pump();
        expect(find.textContaining('Restarting (attempt 3/3)'), findsOneWidget);

        alive = false;
        launcher.emitRespawn(
          BridgeRespawnEvent(
            kind: BridgeRespawnEventKind.exhausted,
            attempt: 3,
            maxAttempts: 3,
            error: BridgeLaunchFailed(
              'the bridge child exited (code 70) after 3 automatic restart '
              'attempts\n'
              'The bridge child said:\n'
              '  Unhandled exception: boom',
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('Bridge restarted'), findsNothing);
        expect(
          find.textContaining('could not be restarted after 3 attempts'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Unhandled exception: boom'),
          findsOneWidget,
        );
        expect(find.text('Relaunch bridge'), findsOneWidget);

        // The manual relaunch remains the terminal fallback and recovers
        // the shell; the launcher resets its attempt counter on start().
        alive = true;
        final relaunchDone = tester.tap(find.text('Relaunch bridge'));
        await relaunchDone;
        await tester.pump();
        await tester.pump();
        expect(launcher.startCalls, 2);
        expect(find.textContaining('could not be restarted'), findsNothing);
        expect(find.text('Sessions'), findsWidgets);
        await tester.pump(const Duration(milliseconds: 100));
        expect(monitor.state, LinkState.connected);

        monitor.dispose();
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'the AFK and service-account handoffs ride the #511 HTTP endpoints',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final standIn = await _bindStandIn(tester);
        try {
          final launcher = _FakeLauncher(healthUri: standIn.uri);
          final eventsSource = _RecordingEventsSource();

          await tester.pumpWidget(
            OpenCodeBridgeApp(
              launcher: launcher,
              overrides: [
                eventsSourceProvider.overrideWith(() => eventsSource),
              ],
            ),
          );
          await tester.pump(); // settings load

          // Server is the first-launch preselection; press Start.
          await tester.tap(find.text('Start'));
          await tester.pump(); // the start resolves
          // Let the startup AFK sync land on the stand-in.
          await _deliverToStandIn(tester);

          final container = tester
              .widget<UncontrolledProviderScope>(
                find.byType(UncontrolledProviderScope),
              )
              .container;
          final afkCount = standIn.recorded
              .where((r) => r == 'POST /api/afk/settings')
              .length;
          expect(afkCount, 1, reason: 'the startup AFK sync');

          // The Settings AFK change hands the fresh values to the child over
          // the settings-sync endpoint — a second POST.
          container.read(appActionsProvider).onAfkChanged?.call();
          await _deliverToStandIn(tester);
          expect(
            standIn.recorded.where((r) => r == 'POST /api/afk/settings').length,
            2,
            reason: 'the onAfkChanged handoff',
          );

          // The service-account save asks the child to reload its notify
          // configuration — the notify-reload endpoint.
          container.read(appActionsProvider).onServiceAccountCommitted?.call();
          await _deliverToStandIn(tester);
          expect(
            standIn.recorded,
            contains('POST /api/notify/reload'),
            reason: 'the onServiceAccountCommitted handoff',
          );

          await tester.runAsync(() async {
            sharedClientPool.forBase(standIn.uri).close(force: true);
            await standIn.close();
          });
        } finally {
          HttpOverrides.global = previousOverrides;
        }

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'the Settings Theme choice re-themes the app live and persists',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        await tester.pumpWidget(const OpenCodeBridgeApp());
        await tester.pump(); // settings load

        // Client mode, no tunnel URL yet -> the shell, in Light (the
        // first-launch default).
        await tester.tap(find.text('Client'));
        await tester.pump();
        await tester.tap(find.text('Start'));
        await tester.pump();

        expect(
          Theme.of(tester.element(find.text('Sessions'))).brightness,
          Brightness.light,
        );

        // Settings: the Theme section is first, with the three choices.
        await tester.tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('Settings'),
          ),
        );
        await tester.pump();
        expect(find.text('Light'), findsOneWidget);
        expect(find.text('Dark'), findsOneWidget);
        expect(find.text('System'), findsOneWidget);
        expect(find.text('Follow the OS'), findsOneWidget);

        // Pick Dark: the whole app re-themes live, no restart...
        await tester.tap(find.text('Dark'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          Theme.of(tester.element(find.text('Sessions'))).brightness,
          Brightness.dark,
        );
        // ...and the choice is persisted for the next launch.
        expect((await SettingsRepository.load()).themeMode, ThemeMode.dark);

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'a failed relaunch shows the failure and returns to the error state — '
      'no hang, no infinite retry (issue #513)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // No stand-in and no HttpOverrides tampering: the suite's stub
        // answers the startup AFK POST with a 400 (swallowed by the handoff).
        // The fake launcher's health URI is unreachable (port 1), the
        // connection monitor is faked with a scriptable probe so the
        // child-die flip is driven without real I/O, and the relaunch fails
        // (the port is held / the binary is missing — [BridgeLaunchFailed]).
        var alive = true;
        final monitor = ConnectionMonitor(
          interval: const Duration(milliseconds: 100),
          probe: (Uri uri) async => alive,
        );

        final launcher = _FakeLauncher(
          healthUri: Uri.parse('http://127.0.0.1:1/'),
          // The relaunch fails (no onRelaunch script: the fake's second
          // start throws [BridgeLaunchFailed]).
        );
        final eventsSource = _RecordingEventsSource();

        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [
              connectionMonitorProvider.overrideWithValue(monitor),
              eventsSourceProvider.overrideWith(() => eventsSource),
            ],
          ),
        );
        await tester.pump(); // settings load
        await tester.tap(find.text('Start'));
        await tester.pump();
        await tester.pump(); // the monitor's first probe (alive)

        // The child dies: the probe fails, the error surface shows.
        alive = false;
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(find.textContaining('bridge stopped answering'), findsOneWidget);

        // The relaunch fails: the failure is shown, and the error state is
        // back (the button offered again — no hang, no infinite retry).
        final relaunchDone = tester.tap(find.text('Relaunch bridge'));
        await relaunchDone;
        await tester.pump();
        expect(find.textContaining('could not be relaunched'), findsOneWidget);
        expect(find.text('Relaunch bridge'), findsOneWidget);
        // The launcher was asked to respawn exactly twice (start + the
        // failed relaunch): no retry loop behind the failure.
        expect(launcher.startCalls, 2);

        // The failure did not corrupt the mode: still server mode, the
        // session source still bound (the shell never tore down).
        final container = tester
            .widget<UncontrolledProviderScope>(
              find.byType(UncontrolledProviderScope),
            )
            .container;
        expect(container.read(appModeProvider).mode, AppMode.server);

        // Cancel the monitor's polling timer (the test owns the override's
        // disposal; the container does not dispose it) before the
        // pending-timer invariant check.
        monitor.dispose();

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'client mode never shows the bridge-down surface (issue #513)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // Client mode: no local bridge to relaunch. The monitor's probe
        // fails (no tunnel URL configured — the shell's "no bridge" state),
        // and the surface must stay absent: the error banner is a
        // server-mode-only signal.
        final monitor = ConnectionMonitor(
          interval: const Duration(milliseconds: 100),
          probe: (Uri uri) async => false,
        );
        final launcher = _FakeLauncher();

        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [connectionMonitorProvider.overrideWithValue(monitor)],
          ),
        );
        await tester.pump(); // settings load

        // Choose client and start: the shell is up, disconnected (no tunnel
        // URL), and the bridge-down surface never shows.
        await tester.tap(find.text('Client'));
        await tester.pump();
        await tester.tap(find.text('Start'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('Sessions'), findsWidgets);
        expect(find.textContaining('bridge stopped answering'), findsNothing);
        expect(find.text('Relaunch bridge'), findsNothing);
        // The launcher was never started: client mode starts no child.
        expect(launcher.startCalls, 0);

        // Even a stray respawn event is ignored in client mode (issue #834:
        // no local bridge, never an auto-respawn or its banner).
        launcher.emitRespawn(
          const BridgeRespawnEvent(
            kind: BridgeRespawnEventKind.attempting,
            attempt: 1,
            maxAttempts: 3,
          ),
        );
        await tester.pump();
        expect(find.textContaining('Restarting'), findsNothing);
        expect(launcher.startCalls, 0);

        // Cancel the monitor's polling timer (the test owns the override's
        // disposal; the container does not dispose it).
        monitor.dispose();

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'an app-exit request stops the bridge child before the exit response '
      '(issue #551)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});

        // The real GTK close path: the engine calls
        // [WidgetsBinding.handleRequestAppExit], which asks every observer
        // through [WidgetsBindingObserver.didRequestAppExit] and waits for the
        // answers before killing the process. The root must answer only once
        // the bridge child is stopped — otherwise the child is orphaned on
        // every window close (the relaunch then fails on the held port).
        //
        // No stand-in and no HttpOverrides tampering: the suite's stub answers
        // the startup AFK POST with a 400 (swallowed by the handoff). The fake
        // launcher's health URI is unreachable (port 1), and the connection
        // monitor is faked with a scriptable probe so the test drives the exit
        // without real I/O. The override value is not disposed by the
        // container (the provider's `ref.onDispose` only wraps the real
        // monitor), so the test owns the disposal — inline, at the end, before
        // the pending-timer invariant check.
        final monitor = ConnectionMonitor(
          interval: const Duration(milliseconds: 100),
          probe: (Uri uri) async => true,
        );
        final launcher = _FakeLauncher(
          healthUri: Uri.parse('http://127.0.0.1:1/'),
        );
        final eventsSource = _RecordingEventsSource();

        await tester.pumpWidget(
          OpenCodeBridgeApp(
            launcher: launcher,
            overrides: [
              connectionMonitorProvider.overrideWithValue(monitor),
              eventsSourceProvider.overrideWith(() => eventsSource),
            ],
          ),
        );
        await tester.pump(); // settings load
        await tester.tap(find.text('Start'));
        await tester.pump(); // the start resolves
        expect(launcher.startCalls, 1);

        // The engine's request to exit the application.
        final response = await WidgetsBinding.instance.handleRequestAppExit();

        // The exit proceeded (the root never cancels it) and the child was
        // stopped first.
        expect(response, AppExitResponse.exit);
        expect(launcher.stopCalls, 1);

        // Cancel the monitor's polling timer (the test owns the override's
        // disposal; the container does not dispose it) before the
        // pending-timer invariant check.
        monitor.dispose();

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('the System theme follows the OS brightness while running', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({
        SettingsRepository.keyThemeMode: 'system',
      });
      addTearDown(
        () => tester.platformDispatcher.clearPlatformBrightnessTestValue(),
      );

      await tester.pumpWidget(const OpenCodeBridgeApp());
      await tester.pump(); // settings load

      await tester.tap(find.text('Client'));
      await tester.pump();
      await tester.tap(find.text('Start'));
      await tester.pump();

      // System follows the OS: light while the OS is light...
      expect(
        Theme.of(tester.element(find.text('Sessions'))).brightness,
        Brightness.light,
      );

      // ...and an OS change re-themes the running app live. The first
      // frame picks up the new brightness (the theme change starts), the
      // next advances the re-theme animation to completion.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        Theme.of(tester.element(find.text('Sessions'))).brightness,
        Brightness.dark,
      );

      debugDefaultTargetPlatformOverride = null;
    });

    group('the first-launch Tailscale prompt (issue #670)', () {
      testWidgets(
        'client mode: not installed shows the install prompt on entering; '
        'skipping leaves the app usable and never re-prompts',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          // The real networking dance (the file's established pattern): a
          // real loopback stand-in bridge answers `GET /api/tunnel` with the
          // "not installed" report — the first-launch condition — and the
          // client mode's tunnel URL points at it, so the root seeds the
          // controller over a live repository and the wired prompt fires
          // end to end.
          final previousOverrides = HttpOverrides.current;
          HttpOverrides.global = null;
          final standIn = await _bindStandIn(
            tester,
            tunnelBody: '{"status":"not_installed"}',
          );
          try {
            SharedPreferences.setMockInitialValues({
              'host.tunnelUrl': standIn.uri.toString(),
            });
            final eventsSource = _RecordingEventsSource();

            await tester.pumpWidget(
              OpenCodeBridgeApp(
                overrides: [
                  eventsSourceProvider.overrideWith(() => eventsSource),
                ],
              ),
            );
            await tester.pump(); // settings load

            // Client is chosen and started: the tunnel URL is set, so the
            // repositories bind at the stand-in and the shell enters.
            await tester.tap(find.text('Client'));
            await tester.pump();
            await tester.tap(find.text('Start'));
            await tester.pump();
            await _deliverToStandIn(tester);

            // The wired first-launch prompt: the report says not installed,
            // so the install prompt shows on the root navigator.
            expect(find.text('Install Tailscale?'), findsOneWidget);
            expect(
              find.byKey(const ValueKey('tailscale-prompt-install')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('tailscale-prompt-skip')),
              findsOneWidget,
            );

            // Skipping leaves the app fully usable (local mode) and the
            // prompt never re-nags within the launch (the controller's
            // `answered` state). (No `pumpAndSettle`: the connection
            // monitor's 5s polling timer never settles — the file's
            // established pattern is `pump()` + explicit durations.)
            await tester.tap(
              find.byKey(const ValueKey('tailscale-prompt-skip')),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            expect(find.text('Install Tailscale?'), findsNothing);
            expect(find.text('Sessions'), findsWidgets);
            await tester.pump(); // no re-prompt on a later frame
            expect(find.text('Install Tailscale?'), findsNothing);
            // Tear down the real I/O (the file's pattern): quit the tree,
            // then close the stand-in and the pooled client (the keep-alive
            // idle timer would otherwise stay pending at test end).
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
            await tester.runAsync(() async {
              sharedClientPool.forBase(standIn.uri).close(force: true);
              await standIn.close();
            });
          } finally {
            HttpOverrides.global = previousOverrides;
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );

      testWidgets(
        'server mode: not installed shows the install prompt (#657\'s AC '
        'end to end)',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          // Server mode against the stand-in child: the report says not
          // installed, so the prompt shows after the bridge starts.
          final previousOverrides = HttpOverrides.current;
          HttpOverrides.global = null;
          final standIn = await _bindStandIn(
            tester,
            tunnelBody: '{"status":"not_installed"}',
          );
          try {
            SharedPreferences.setMockInitialValues({});
            final launcher = _FakeLauncher(healthUri: standIn.uri);
            final eventsSource = _RecordingEventsSource();

            await tester.pumpWidget(
              OpenCodeBridgeApp(
                launcher: launcher,
                overrides: [
                  eventsSourceProvider.overrideWith(() => eventsSource),
                ],
              ),
            );
            await tester.pump(); // settings load

            // Server is the first-launch preselection; press Start.
            await tester.tap(find.text('Start'));
            await tester.pump();
            await _deliverToStandIn(tester);

            expect(find.text('Install Tailscale?'), findsOneWidget);

            // Skipping leaves the app fully usable (no `pumpAndSettle`:
            // the monitor's polling timer never settles).
            await tester.tap(
              find.byKey(const ValueKey('tailscale-prompt-skip')),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            expect(find.text('Install Tailscale?'), findsNothing);
            expect(find.text('Sessions'), findsWidgets);
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
            await tester.runAsync(() async {
              sharedClientPool.forBase(standIn.uri).close(force: true);
              await standIn.close();
            });
          } finally {
            HttpOverrides.global = previousOverrides;
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );

      testWidgets(
        'a host with Tailscale installed does not prompt (the "not detected" '
        'condition)',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          // The report says the daemon is merely not running: the prompt is
          // conditioned on "not installed", so it never nags this user.
          final previousOverrides = HttpOverrides.current;
          HttpOverrides.global = null;
          final standIn = await _bindStandIn(
            tester,
            tunnelBody: '{"status":"installed_not_running"}',
          );
          try {
            SharedPreferences.setMockInitialValues({});
            final launcher = _FakeLauncher(healthUri: standIn.uri);
            final eventsSource = _RecordingEventsSource();

            await tester.pumpWidget(
              OpenCodeBridgeApp(
                launcher: launcher,
                overrides: [
                  eventsSourceProvider.overrideWith(() => eventsSource),
                ],
              ),
            );
            await tester.pump(); // settings load

            await tester.tap(find.text('Start'));
            await tester.pump();
            await _deliverToStandIn(tester);

            // No prompt; the shell is fully usable.
            expect(find.text('Install Tailscale?'), findsNothing);
            expect(find.text('Sessions'), findsWidgets);
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
            await tester.runAsync(() async {
              sharedClientPool.forBase(standIn.uri).close(force: true);
              await standIn.close();
            });
          } finally {
            HttpOverrides.global = previousOverrides;
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    });
  });
}

/// A [BridgeLauncher] fake: records the start/stop counts, returns a fixed
/// health URI (or throws the fixed failure). The tests inject it through
/// [OpenCodeBridgeApp.launcher].
///
/// [onRelaunch] (issue #513): called on every [start] after the first — the
/// respawn path a manual relaunch drives. Its answer replaces the announced
/// health URI (a fresh child on a fresh port); `null` makes the relaunch
/// fail with [BridgeLaunchFailed] (the failed-relaunch path).
class _FakeLauncher implements BridgeLauncher {
  _FakeLauncher({this.healthUri, this.failure, this.onRelaunch});

  /// The health URI [start] announces (when [failure] is null).
  final Uri? healthUri;

  /// Thrown by [start] when non-null (the launch-failure path).
  final Object? failure;

  /// The respawn script for the starts after the first (the manual relaunch,
  /// issue #513): `null` fails the relaunch, an answer re-aims the child.
  final Future<Uri> Function()? onRelaunch;

  /// How many times [start] was called.
  int startCalls = 0;

  /// How many times [stop] was called.
  int stopCalls = 0;

  final _respawnEvents = StreamController<BridgeRespawnEvent>.broadcast();

  @override
  Stream<BridgeRespawnEvent> get respawnEvents => _respawnEvents.stream;

  /// Emits a bounded auto-respawn event (issue #834) to the app root.
  void emitRespawn(BridgeRespawnEvent event) => _respawnEvents.add(event);

  Future<void> closeRespawnEvents() => _respawnEvents.close();

  @override
  Future<Uri> start() {
    startCalls++;
    if (startCalls > 1) {
      // A relaunch (issue #513): the respawn script answers, `null` fails it.
      final relaunch = onRelaunch;
      if (relaunch == null) {
        return Future.error(
          BridgeLaunchFailed('the bridge child could not be spawned'),
        );
      }
      return relaunch();
    }
    if (failure != null) return Future.error(failure!);
    return Future.value(healthUri ?? Uri.parse('http://127.0.0.1:1/'));
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}

/// An [EventsSource] fake that records what the root's re-entry would bind
/// without connecting: the real [EventsSource] would open the SSE stream,
/// which this test must not do (the stand-in is a plain request/response
/// server). The provider builds the real source (issue #708) and its
/// `onDispose` disconnects it; this fake never connects, so there is nothing
/// to tear down.
class _RecordingEventsSource extends EventsSource {
  /// Every source the root bound (in order), `null` included.
  final List<EventSource?> bound = [];

  @override
  EventSource? build() {
    final base = ref.watch(bridgeBaseProvider);
    if (base == null) {
      bound.add(null);
      return null;
    }
    final source = _NoopEventSource(base);
    bound.add(source);
    return source;
  }
}

/// A non-connecting [EventSource] over a base (the stand-in bridge would
/// keep a reconnect loop pending if the real SSE client ran against it).
class _NoopEventSource implements EventSource {
  _NoopEventSource(this.base);

  final Uri base;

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

/// A stand-in bridge: a real loopback [HttpServer] that records every request
/// (`METHOD /path`) and answers `200` with a well-formed body, so the app's
/// client repositories and the #511 handoff clients all get one. Bound inside
/// `runAsync` (the real zone) so its handler runs off the fake-async clock.
class _StandInBridge {
  _StandInBridge(this._server, this.uri, {this.tunnelBody = _kTunnelDefault});

  /// The default `GET /api/tunnel` answer: a bridge that does not run a
  /// tunnel (`not_configured`). It is **not** the empty array — `[]` decodes
  /// through `TunnelReport.fromJson`'s lenient map to `notInstalled` (the
  /// `fromWire` default), which would trip the wired first-launch prompt
  /// (issue #670) in every test that does not script the report.
  static const String _kTunnelDefault = '{"status":"not_configured"}';

  final HttpServer _server;

  /// The bridge's base URI (the fake launcher announces it as the child's).
  final Uri uri;

  /// The body `GET /api/tunnel` answers (issue #670: the first-launch
  /// tests script the "not installed" report through it).
  final String tunnelBody;

  /// Every request the app made, as `METHOD /path`, in arrival order.
  final List<String> recorded = [];

  Future<void> close() => _server.close(force: true);
}

/// Binds a [_StandInBridge] on an ephemeral loopback port. Runs inside
/// `runAsync` so the server (and its handler) live on the real event loop.
Future<_StandInBridge> _bindStandIn(
  WidgetTester tester, {
  String? tunnelBody,
}) async {
  final standIn = await tester.runAsync<_StandInBridge>(() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bound = _StandInBridge(
      server,
      Uri.parse('http://127.0.0.1:${server.port}/'),
      tunnelBody: tunnelBody ?? _StandInBridge._kTunnelDefault,
    );
    server.listen((req) async {
      bound.recorded.add('${req.method} ${req.uri.path}');
      await req.drain<void>();
      // The tunnel endpoint answers its scripted report (issue #670's
      // first-launch tests drive the "not installed" condition through it);
      // everything else answers an empty JSON array (the repositories'
      // well-formed default).
      final body = req.uri.path == '/api/tunnel' ? bound.tunnelBody : '[]';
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

/// Delivers the app's in-flight real-HTTP requests (issued in the fake zone)
/// to the stand-in and drains their continuations: the real event loop gets
/// several turns to complete each connection (a single `runAsync` turn is not
/// enough for the pooled client's connect + request + response cycle), then
/// the fake zone's continuations run.
Future<void> _deliverToStandIn(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  await tester.pump();
}
