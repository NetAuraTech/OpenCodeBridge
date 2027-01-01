import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/net/connection_monitor.dart';
import 'package:opencodebridge/core/net/net_providers.dart';
import 'package:opencodebridge/notify/deep_link.dart';
import 'package:opencodebridge/notify/deep_link_target.dart';
import 'package:opencodebridge/notify/notification_service.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/core/app/home_shell.dart';
import 'package:opencodebridge/orbs/presentation/orbs_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app's deep-link wiring (issue #287), as a widget: the app feeds the
/// one-shot deep-link target from the service's tapped-link stream
/// (`deepLinks.listen(target.apply)`), cancelling the feed on dispose. Owned
/// by a widget (not the test body) because a test-body subscription to the
/// service's live broadcast stream trips the `flutter_test` harness at
/// teardown; the original stream-subscribing shell owned its subscription the
/// same way. [target] is the kept-alive provider's notifier (issue #469).
class _FeedWiring extends StatefulWidget {
  const _FeedWiring({
    required this.service,
    required this.target,
    required this.child,
  });

  final NotificationService service;
  final DeepLinkTarget target;
  final Widget child;

  @override
  State<_FeedWiring> createState() => _FeedWiringState();
}

class _FeedWiringState extends State<_FeedWiring> {
  StreamSubscription<DeepLink>? _feed;

  @override
  void initState() {
    super.initState();
    _feed = widget.service.deepLinks.listen(widget.target.apply);
  }

  @override
  void dispose() {
    _feed?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void main() {
  group('HomeShell', () {
    testWidgets('shows the 4-tab IA with Sessions default', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
      monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            connectionMonitorProvider.overrideWithValue(monitor),
            appModeProvider.overrideWithValue(
              AppModeEntry(mode: AppMode.client),
            ),
          ],
          child: const MaterialApp(home: HomeShell()),
        ),
      );
      await tester.pump();

      // The four tab labels.
      expect(find.text('Sessions'), findsWidgets);
      expect(find.text('Orbs'), findsWidgets);
      expect(find.text('Docker'), findsWidgets);
      expect(find.text('Settings'), findsWidgets);

      // The Orbs tab (issue #96) sits in the stack behind the Sessions
      // tab; the IndexedStack keeps the unselected tabs offstage, so the
      // finder looks past the Offstage.
      expect(find.byType(OrbsTab, skipOffstage: false), findsOneWidget);

      // The shell has no app bar (the "OpenCodeBridge" header was dropped):
      // the bridge status indicator moved to the footer, right of the
      // Settings item — inside the bar, vertically centred on it (the
      // 80 px bar's centre is y=560 on the 800x600 test surface, the dot's
      // centre 8 + 10 px from the right edge: the indicator is 12 px wide
      // with a 4 px side margin, positioned 8 px from the screen edge). The
      // bar itself is the mockup's pill bar (issue #919), keeping the same
      // 80 px geometry.
      expect(find.byType(AppBar), findsNothing);
      final dot = tester.getCenter(
        find.byKey(const Key('connection-indicator-dot')),
      );
      expect(dot.dy, closeTo(560, 1));
      expect(dot.dx, closeTo(782, 1));

      // The bar wears the selected tab (issue #919): Sessions is the
      // default selection.
      expect(
        tester.widget<HomeBottomBar>(find.byType(HomeBottomBar)).selectedIndex,
        0,
      );

      // The Sessions tab is the default body; without a tunnel URL it
      // points at Settings.
      expect(
        find.text('No bridge configured. Set the tunnel URL in Settings.'),
        findsOneWidget,
      );

      // Switch to the Docker tab; without a tunnel URL it points at
      // Settings like the Sessions tab does.
      await tester.tap(find.text('Docker').last);
      await tester.pump();
      expect(
        find.text('No bridge configured. Set the tunnel URL in Settings.'),
        findsOneWidget,
      );
      // The bar follows the tap (issue #919): Docker is the selection.
      expect(
        tester.widget<HomeBottomBar>(find.byType(HomeBottomBar)).selectedIndex,
        2,
      );

      // Switch to the Settings tab. The Theme section (issue #49) grew
      // the tab, so the Notifications section sits below the fold: scroll
      // to it.
      await tester.tap(find.text('Settings').last);
      await tester.pump();
      await tester.dragUntilVisible(
        find.text('Notifications'),
        find.byType(ListView),
        const Offset(0, -200),
      );
      expect(find.text('Notifications'), findsOneWidget);

      monitor.dispose();
    });

    testWidgets('renders the shell and main screens in French when the '
        'persisted locale is French (issue #784)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.locale = AppLocale.french;
      final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
      monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWithValue(settings),
            connectionMonitorProvider.overrideWithValue(monitor),
            appModeProvider.overrideWithValue(
              AppModeEntry(mode: AppMode.client),
            ),
          ],
          child: const MaterialApp(home: HomeShell()),
        ),
      );
      await tester.pump();

      expect(find.text('Paramètres'), findsWidgets);
      expect(find.text('Settings'), findsNothing);
      // The no-bridge main-screen message follows the locale too.
      expect(
        find.text(
          'Aucun pont configuré. Définissez l’URL du tunnel dans Paramètres.',
        ),
        findsOneWidget,
      );

      monitor.dispose();
    });

    testWidgets('remounts with the same notification service deep-link '
        'target without crashing', (tester) async {
      // The bug seen on a real device (the red screen after the Cloudflare
      // Access login): the shell's deep-link stream came from the
      // NotificationService, and a remounted shell (a rebuild that unmounts
      // and re-inflates the HomeShell) re-listened the same stream object in
      // `initState`. The stream had to be re-listenable, or the second
      // `listen` threw `Bad state: Stream has already been listened to.` and
      // the whole tree was replaced by the red error screen. (issue #287)
      // The one-shot now lives on a kept-alive provider the app holds across
      // remounts: the shell re-reads it on the mount and re-attaches — a
      // re-attach can never throw.
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
      monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));
      // A real service (no `start()`, so no FCM / no timers) whose tapped
      // links feed the provider, as the app wires it.
      final notifications = NotificationService(
        settings: settings,
        bridgeBase: Uri.parse('http://127.0.0.1:1/'),
      );
      final container = ProviderContainer(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          connectionMonitorProvider.overrideWithValue(monitor),
          appModeProvider.overrideWithValue(AppModeEntry(mode: AppMode.client)),
        ],
      );
      final target = container.read(deepLinkTargetProvider.notifier);

      Widget pumpShell() => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: _FeedWiring(
            service: notifications,
            target: target,
            child: const HomeShell(),
          ),
        ),
      );

      // First mount: the shell attaches to the provider.
      await tester.pumpWidget(pumpShell());
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Sessions'), findsWidgets);

      // Unmount, then remount the shell with the very same provider (the
      // service is still in hand). Without the stable owner this was the
      // red error screen.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(pumpShell());
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Sessions'), findsWidgets);

      await tester.pumpWidget(const SizedBox());
      monitor.dispose();
      container.dispose();
    });

    testWidgets('an external deep link opens the URL in the browser and '
        'clears the one-shot', (tester) async {
      // An external deep link carries a URL to open in the browser, not a
      // tab (the shape a PR push's link rode). The shell (the deep-link
      // target's tab-switching owner) hands the URL to the opener — the
      // kept-alive [externalOpenerProvider], overridden here with a
      // recording fake — and clears the one-shot so a later identical link
      // is a new event.
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
      monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));
      final opened = <Uri>[];
      final container = ProviderContainer(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          connectionMonitorProvider.overrideWithValue(monitor),
          appModeProvider.overrideWithValue(AppModeEntry(mode: AppMode.client)),
          externalOpenerProvider.overrideWith(
            (ref) =>
                (Uri url) async => opened.add(url),
          ),
        ],
      );
      final target = container.read(deepLinkTargetProvider.notifier);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: HomeShell()),
        ),
      );
      await tester.pump();

      // No target yet: nothing opened.
      expect(opened, isEmpty);

      // An external link (a GitHub URL).
      const pr = 'https://github.com/o/r/pull/41';
      target.apply(DeepLink.external(pr));
      await tester.pump();

      // The URL was handed to the external opener, and the one-shot is
      // cleared (so a later identical link is a new event).
      expect(opened, [Uri.parse(pr)]);
      expect(container.read(deepLinkTargetProvider), isNull);

      await tester.pumpWidget(const SizedBox());
      monitor.dispose();
      container.dispose();
    });

    testWidgets('an external deep link whose opener fails is ignored (no '
        'throw)', (tester) async {
      // The opener rejects (a browser that is not up): the external target
      // is still consumed (the one-shot is cleared either way), and the
      // failure is a no-op — the shell never throws.
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
      monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));
      final container = ProviderContainer(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          connectionMonitorProvider.overrideWithValue(monitor),
          appModeProvider.overrideWithValue(AppModeEntry(mode: AppMode.client)),
          externalOpenerProvider.overrideWith(
            (ref) =>
                (Uri url) async => throw StateError('no browser'),
          ),
        ],
      );
      final target = container.read(deepLinkTargetProvider.notifier);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: HomeShell()),
        ),
      );
      await tester.pump();

      target.apply(DeepLink.external('https://github.com/o/r/pull/41'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(container.read(deepLinkTargetProvider), isNull);

      await tester.pumpWidget(const SizedBox());
      monitor.dispose();
      container.dispose();
    });

    testWidgets('a deep link survives a shell remount with the same '
        'service', (tester) async {
      // The one-shot lives on a kept-alive provider the app holds across
      // remounts (issue #287): a link delivered through the service while
      // the shell is up must not be dropped when the shell is unmounted and
      // remounted with the same service — the remounted shell re-reads the
      // provider (landing on the right tab) and the provider still carries
      // the target for its tab to open on its next load.
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      final monitor = ConnectionMonitor(probe: (Uri uri) async => false);
      monitor.connect(() => Uri.parse('http://127.0.0.1:1/api/health'));
      final notifications = NotificationService(
        settings: settings,
        bridgeBase: Uri.parse('http://127.0.0.1:1/'),
      );
      final container = ProviderContainer(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          connectionMonitorProvider.overrideWithValue(monitor),
          appModeProvider.overrideWithValue(AppModeEntry(mode: AppMode.client)),
        ],
      );
      final target = container.read(deepLinkTargetProvider.notifier);

      Widget pumpShell() => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: _FeedWiring(
            service: notifications,
            target: target,
            child: const HomeShell(),
          ),
        ),
      );

      int selectedTab() => tester
          .widget<HomeBottomBar>(find.byType(HomeBottomBar))
          .selectedIndex;

      // The shell is up (the Sessions tab by default). A tapped
      // notification targeting a container is delivered through the service
      // (the feed applies it to the provider, the shell switches the tab).
      await tester.pumpWidget(pumpShell());
      await tester.pump();
      expect(selectedTab(), 0);
      notifications.openForTest(
        RemoteMessage(
          data: {'link': DeepLink.containerUri('probe').toString()},
        ),
      );
      await tester.pump();
      await tester.pump();

      // The shell switched to the Docker tab for the container target, and
      // the provider carries it.
      expect(selectedTab(), 2);
      expect(
        container.read(deepLinkTargetProvider),
        DeepLink.container('probe'),
      );

      // Unmount, then remount the shell with the same service (and the
      // provider the app holds with it): no dropped link, no red screen.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(pumpShell());
      await tester.pump();
      expect(tester.takeException(), isNull);

      // The remounted shell re-read the provider (its tab is back on Docker)
      // and the target is still on it for the tab to open.
      expect(selectedTab(), 2);
      expect(
        container.read(deepLinkTargetProvider),
        DeepLink.container('probe'),
      );

      await tester.pumpWidget(const SizedBox());
      monitor.dispose();
      container.dispose();
    });
  });
}
