// In-view find (issue #767): Ctrl+F in the structured view searches the
// loaded window only and navigates to the matching message.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/sessions/model/message.dart';

import '../../../support/structured_view_harness.dart';

void main() {
  group('in-view find', () {
    Future<void> pressControlF(WidgetTester tester) async {
      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump();
    }

    Future<void> settle(WidgetTester tester, [int times = 40]) async {
      for (var i = 0; i < times; i++) {
        await tester.pump();
      }
    }

    double chatPixels(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;

    testWidgets('Ctrl+F opens the find bar and typing navigates to the '
        'matching message', (tester) async {
      final client = FakeClient(
        details: const [detailIdle],
        messages: const [
          SessionMessage(role: 'user', text: 'needle in the older message'),
          SessionMessage(role: 'assistant', text: 'filler one'),
          SessionMessage(role: 'assistant', text: 'filler two'),
          SessionMessage(role: 'assistant', text: 'filler three'),
          SessionMessage(role: 'assistant', text: 'newest filler'),
          SessionMessage(id: 'i1', role: 'idle'),
        ],
      );
      await pump(tester, client: client);
      expect(find.byKey(const ValueKey('structured-find-input')), findsNothing);

      await pressControlF(tester);
      expect(
        find.byKey(const ValueKey('structured-find-input')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('structured-find-input')),
        'needle',
      );
      await settle(tester);

      expect(find.text('1 of 1'), findsOneWidget);
      expect(find.text('needle in the older message'), findsOneWidget);
      expect(chatPixels(tester), greaterThan(0));
    });

    testWidgets('next/previous move between matches in the loaded window', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        messages: const [
          SessionMessage(role: 'user', text: 'needle older match'),
          SessionMessage(role: 'assistant', text: 'filler'),
          SessionMessage(role: 'assistant', text: 'needle newer match'),
          SessionMessage(role: 'assistant', text: 'newest filler'),
          SessionMessage(id: 'i1', role: 'idle'),
        ],
      );
      await pump(tester, client: client);
      await pressControlF(tester);
      await tester.enterText(
        find.byKey(const ValueKey('structured-find-input')),
        'needle',
      );
      await settle(tester);
      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.text('needle older match'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('structured-find-next')));
      await settle(tester);
      expect(find.text('2 of 2'), findsOneWidget);
      expect(find.text('needle newer match'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('structured-find-previous')));
      await settle(tester);
      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.text('needle older match'), findsOneWidget);
    });

    testWidgets('a query with no match reports no matches and does not move', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        messages: const [
          SessionMessage(role: 'user', text: 'hello'),
          SessionMessage(role: 'assistant', text: 'hi there'),
          SessionMessage(id: 'i1', role: 'idle'),
        ],
      );
      await pump(tester, client: client);
      await pressControlF(tester);
      await tester.enterText(
        find.byKey(const ValueKey('structured-find-input')),
        'absent-needle',
      );
      await settle(tester);
      expect(find.text('No matches'), findsOneWidget);
      expect(chatPixels(tester), 0);
    });

    testWidgets('find does not load pages outside the loaded window', (
      tester,
    ) async {
      // 60 messages, newest-first pages of 50: the initial turn read loads
      // the newest 50 (indices 10..59, two idle markers inside) and stops.
      // The needle sits at index 0, in the page older than the loaded
      // window, so it must never match and no older page may be fetched.
      final history = <SessionMessage>[
        for (var i = 0; i < 60; i++)
          SessionMessage(
            id: 'm$i',
            role: i == 55 || i == 59
                ? 'idle'
                : (i.isEven ? 'user' : 'assistant'),
            text: i == 0 ? 'needle outside the window' : 'message $i',
          ),
      ];
      final client = WindowedClient(history);
      await pump(tester, client: client);
      expect(client.fetches.length, 1);

      await pressControlF(tester);
      await tester.enterText(
        find.byKey(const ValueKey('structured-find-input')),
        'needle',
      );
      await settle(tester);

      expect(find.text('No matches'), findsOneWidget);
      expect(find.text('needle outside the window'), findsNothing);
      expect(client.fetches.length, 1);
    });
  });
}
