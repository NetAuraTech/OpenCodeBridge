// The session view's header background must not toggle between tones in dark
// mode (issue #938): the header band — the panel's `AppBar` — rendered
// `colorScheme.surface` at rest and `colorScheme.surfaceContainer` whenever
// the Material 3 `scrolledUnder` state flipped: the near-black ↔ gray toggle
// the maintainer reported on the desktop build.
//
// The mechanism this test pins (the diagnostic): the panel's `AppBar` sits in
// the `Scaffold`'s body, and the `Scaffold` wraps its body in a
// `ScrollNotificationObserver`; the app bar listens to it, and the chat list
// below the header is a depth-0 descendant scrollable — so every scroll of
// the history (and every live re-anchor, jump-to-end or find navigation)
// drives the app bar's `scrolledUnder` state, flipping the band's background
// (`surface` ↔ `surfaceContainer`) and elevation. Nothing ever scrolls *under*
// the header — it is a fixed band above the list — so the panel pins the
// band's background and elevations explicitly (issue #938's fix): this test
// renders the screen in dark mode, reads the header's rendered background
// across the panel's states (loading / loaded / active / idle / error), scroll
// cycles and repeated rebuilds, and pins that it never leaves the theme's
// surface. The light-mode leg pins the constraint: the light theme's stable
// appearance is unchanged.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/theme.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_screen.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';

import '../support/structured_view_harness.dart';

/// The header band's rendered background color: the `Material` the panel's
/// `AppBar` builds around its toolbar. The app bar resolves its background
/// (the `scrolledUnder` state, the elevations, the theme) into this widget's
/// `color`, so it is the seam that shows what the band paints.
Color headerBackground(WidgetTester tester) => tester
    .widget<Material>(
      find.descendant(of: find.byType(AppBar), matching: find.byType(Material)),
    )
    .color!;

/// The chat list's scroll offset in pixels (the harness reads the command
/// menu's the same way).
double chatScrollPixels(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    )
    .position
    .pixels;

/// The jump-to-end control's key (the panel's own back-to-anchor control,
/// floated while the list is away from the newest end).
const ValueKey<String> jumpToEndKey = ValueKey('structured-jump-to-end');

/// A client whose initial reads are held by [gate] (the panel's loading
/// state): the reads complete when the test releases the gate.
class _GatedClient extends FakeClient {
  _GatedClient({required List<SessionMessage> history})
    : super(details: const [detailIdle], messages: history);

  final Completer<void> gate = Completer<void>();

  @override
  Future<SessionDetail> getDetail(String id) async {
    await gate.future;
    return super.getDetail(id);
  }

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async {
    await gate.future;
    return super.getMessagesPage(id, limit: limit, cursor: cursor);
  }
}

/// A client whose detail read always fails (the panel's error state): the
/// initial load lands on `loadError`.
class _FailingClient extends FakeClient {
  _FailingClient() : super(details: const [detailIdle]);

  @override
  Future<SessionDetail> getDetail(String id) async =>
      throw StateError('bridge down');
}

/// A long in-flight history (no closing idle marker): the newest turn is
/// Active from the initial read, and the list is long enough to scroll.
List<SessionMessage> activeHistory() => [
  for (var i = 0; i < 40; i++)
    SessionMessage(
      role: i.isEven ? 'user' : 'assistant',
      text: i < 20
          ? 'message $i'
          : 'message $i ${List.filled(12, 'lorem ipsum dolor sit amet').join(' ')}',
    ),
];

/// Pumps [StructuredSessionScreen] under the app's themes in [themeMode]
/// (dark by default — the issue #938 concern), settled (the two extra frames
/// let the client's initial reads land), mirroring the harness's `pump` and
/// the theme test's `_pump`.
Future<StreamController<BridgeEvent>> pumpPanel(
  WidgetTester tester, {
  required FakeClient client,
  ThemeMode themeMode = ThemeMode.dark,
}) async {
  final events = StreamController<BridgeEvent>.broadcast();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionsProvider.overrideWithValue(client),
        eventsSourceProvider.overrideWithValue(FakeEventsSource(events.stream)),
      ],
      child: MaterialApp(
        theme: lightTheme,
        darkTheme: darkTheme,
        themeMode: themeMode,
        home: StructuredSessionScreen(
          sessionId: 'ses_1',
          title: 'external session',
          clock: () => DateTime.fromMillisecondsSinceEpoch(0),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return events;
}

void main() {
  group('StructuredSessionPanel header background (issue #938)', () {
    testWidgets(
      'the header background stays the dark surface across the states, '
      'scroll cycles and rebuilds',
      (tester) async {
        final observed = <(String, Color)>[];
        void record(String stage) =>
            observed.add((stage, headerBackground(tester)));

        // 1. Loading: the gated initial reads hold the panel open on the
        // spinner; the header band is already rendered.
        final client = _GatedClient(history: longHistory);
        final events = await pumpPanel(tester, client: client);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        record('loading');

        // 2. Loaded (idle): the gated reads land, the turn is closed.
        client.gate.complete();
        await tester.pump();
        await tester.pump();
        record('loaded');

        // 3. Scroll cycles: the issue #938 driver. The Scaffold's
        // ScrollNotificationObserver carries every scroll update of the chat
        // list to the header's app bar (a depth-0 descendant scrollable),
        // flipping its `scrolledUnder` state.
        await tester.drag(find.byType(ListView), const Offset(0, 1200));
        await tester.pumpAndSettle();
        expect(chatScrollPixels(tester), greaterThan(0));
        expect(find.byKey(jumpToEndKey), findsOneWidget);
        record('scrolled-into-history');

        // Back to the anchor through the panel's own control.
        await tester.tap(find.byKey(jumpToEndKey));
        await tester.pumpAndSettle();
        expect(chatScrollPixels(tester), 0);
        record('back-at-anchor');

        // 4. Rebuild stress: every live emission rebuilds the panel through
        // the provider's render version.
        for (var i = 0; i < 12; i++) {
          events.add(
            event(
              'session.usage.updated',
              aggregateID: 'ses_1',
              data: {'cost': i + 1.0},
            ),
          );
          await tester.pump();
          record('usage-event-$i');
        }
        await events.close();

        // The band never left the dark surface in any state.
        expect(observed.map((entry) => entry.$2).toSet(), {
          darkTheme.colorScheme.surface,
        }, reason: 'the header background toggled: $observed');
      },
    );

    testWidgets(
      'the header background stays the dark surface across a live turn',
      (tester) async {
        // The in-flight history (no closing idle marker): the turn is Active
        // from the initial read. Explicit pumps drive the scroll cycle — the
        // active turn's tick timer makes pumpAndSettle spin.
        final events = await pumpPanel(
          tester,
          client: FakeClient(
            details: const [detailIdle],
            messages: activeHistory(),
          ),
        );
        final observed = <(String, Color)>[];
        void record(String stage) =>
            observed.add((stage, headerBackground(tester)));
        record('active-loaded');

        // A live emission rebuilds the panel mid-turn.
        events.add(
          event(
            'session.usage.updated',
            aggregateID: 'ses_1',
            data: {'cost': 2.0},
          ),
        );
        await tester.pump();
        record('usage-event');

        // A scroll cycle mid-turn: the same driver as the idle case.
        await tester.drag(find.byType(ListView), const Offset(0, 800));
        await tester.pump(const Duration(milliseconds: 300));
        expect(chatScrollPixels(tester), greaterThan(0));
        record('scrolled-mid-turn');

        await tester.tap(find.byKey(jumpToEndKey));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
        record('back-at-anchor');
        await events.close();

        expect(observed.map((entry) => entry.$2).toSet(), {
          darkTheme.colorScheme.surface,
        }, reason: 'the header background toggled: $observed');
      },
    );

    testWidgets(
      'the header background stays the dark surface in the error state',
      (tester) async {
        final events = await pumpPanel(tester, client: _FailingClient());
        expect(find.text('Could not load the session.'), findsOneWidget);
        expect(headerBackground(tester), darkTheme.colorScheme.surface);
        await events.close();
      },
    );

    testWidgets(
      'the header background stays the light surface in light mode (the '
      'light theme is unchanged)',
      (tester) async {
        final events = await pumpPanel(
          tester,
          client: FakeClient(
            details: const [detailIdle],
            messages: longHistory,
          ),
          themeMode: ThemeMode.light,
        );
        expect(headerBackground(tester), lightTheme.colorScheme.surface);
        await tester.drag(find.byType(ListView), const Offset(0, 1200));
        await tester.pumpAndSettle();
        expect(chatScrollPixels(tester), greaterThan(0));
        expect(headerBackground(tester), lightTheme.colorScheme.surface);
        await events.close();
      },
    );
  });
}
