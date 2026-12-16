import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/centered_message.dart';

void main() {
  group('CenteredMessage', () {
    testWidgets('renders the text centered and padded', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: CenteredMessage(text: 'No orbs yet.')),
        ),
      );

      expect(find.text('No orbs yet.'), findsOneWidget);
      final centered = find.ancestor(
        of: find.text('No orbs yet.'),
        matching: find.byType(Center),
      );
      expect(centered, findsOneWidget);
      final padding = find.ancestor(
        of: find.text('No orbs yet.'),
        matching: find.byType(Padding),
      );
      expect(tester.widget<Padding>(padding).padding, const EdgeInsets.all(24));
    });

    testWidgets('takes the site key the caller names', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CenteredMessage(
              key: ValueKey('sessions-detail-empty'),
              text: 'Select a session to view its details.',
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('sessions-detail-empty')),
        findsOneWidget,
      );
    });
  });

  group('ErrorState', () {
    Future<void> pumpError(WidgetTester tester, {Key? retryKey}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ErrorState(
                message: 'Could not load the orb list.',
                retryKey: retryKey,
                onRetry: () {},
              ),
            ),
          ),
        );

    testWidgets('renders the message and a Retry button', (tester) async {
      await pumpError(tester);

      expect(find.text('Could not load the orb list.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('the retry button calls back when tapped', (tester) async {
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ErrorState(
              message: 'Could not load the container list.',
              onRetry: () => retries++,
            ),
          ),
        ),
      );

      await tester.tap(find.text('Retry'));
      expect(retries, 1);
    });

    testWidgets('the retry button carries the site key the caller names', (
      tester,
    ) async {
      await pumpError(tester, retryKey: const ValueKey('docker-retry'));

      expect(find.byKey(const ValueKey('docker-retry')), findsOneWidget);
    });
  });
}
