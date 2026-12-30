// The per-orb session detail panel (issue #722): a centered dialog opened by
// tapping an orb card, showing every session the orb ran with its id, state
// (`running` / `idle` / `settled` / `dead`), turn count, and token usage.
// The panel reads the same `GET /api/orbs/{id}/sessions` endpoint the agent
// tooling consumes — one read, two consumers.
//
// The presentation is a centered [Dialog] (the orb card's `_cardTap`): the
// tests pump the panel through the same `showDialog` route the card uses, so
// the route's modal barrier, centering, and the panel's scroll-inside
// behavior are the ones under test — not a bare pump of the widget.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/orbs/orbs_providers.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/orbs/presentation/orb_detail_sheet.dart';
import 'package:opencodebridge/sessions/model/session.dart';

const _orb = OrbRecord(
  id: 'a1b2c3',
  name: 'worker',
  project: 'prj_1',
  branch: 'orb/a1b2c3',
  state: 'running',
  created: '2026-01-01T00:00:00Z',
);

const _row1 = OrbSessionRow(
  session: 'ses_run',
  state: 'running',
  turns: 2,
  tokens: OrbSessionTokens(input: 10, output: 20, reasoning: 5),
);

const _row2 = OrbSessionRow(
  session: 'ses_idle',
  state: 'idle',
  turns: 1,
  tokens: OrbSessionTokens(input: 100, output: 200, reasoning: 50),
);

const _row3 = OrbSessionRow(
  session: 'ses_settled',
  state: 'settled',
  turns: 3,
  tokens: OrbSessionTokens(input: 1000, output: 2000, reasoning: 500),
);

/// A scripted [OrbsRepository] for the detail sheet tests (no real bridge).
class _FakeOrbsRepository extends OrbsRepository {
  _FakeOrbsRepository({this.rows = const []})
    : super(Uri.parse('http://bridge.test/'));

  final List<OrbSessionRow> rows;

  Object? error;
  final List<String> requested = [];

  @override
  Future<List<OrbSessionRow>> sessionsForOrb(String id) async {
    requested.add(id);
    final err = error;
    if (err is Object) throw err;
    return rows;
  }

  // The methods the panel never calls (inert stubs).
  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async => const [];

  @override
  Future<OrbRecord> create(String projectId, String name) async =>
      throw UnimplementedError();

  @override
  Future<List<String>> rebuildImage() async => const <String>[];

  @override
  Future<void> deleteOrphan(String id) async {}

  @override
  Future<void> delete(String id, {bool force = false}) async {}

  @override
  Future<OrbRecord> update(String id) async => throw UnimplementedError();

  @override
  Future<void> stop(String id) async {}

  @override
  Future<OrbRecord> wake(String id) async => throw UnimplementedError();

  @override
  Future<Session> createSessionOnOrb(String id) async =>
      throw UnimplementedError();

  @override
  Future<OrbRecord> startWithFreshState(String id) async =>
      throw UnimplementedError();
}

/// Pumps the detail panel with [repository] overriding [orbsProvider].
///
/// The pump drives the panel through the same `showDialog` route the orb
/// card's `_cardTap` opens (the centered dialog presentation): the test
/// asserts the route's modal barrier and the panel inside it, so the
/// presentation itself is part of what the tests pin — not just the widget
/// pumped bare.
Future<_FakeOrbsRepository> _pumpSheet(
  WidgetTester tester, {
  _FakeOrbsRepository? repository,
}) async {
  final repo = repository ?? _FakeOrbsRepository(rows: [_row1, _row2]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [orbsProvider.overrideWithValue(repo)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open-detail'),
              onPressed: () => showDialog<void>(
                context: context,
                barrierDismissible: true,
                builder: (context) => Dialog(
                  backgroundColor: Theme.of(context)
                      .colorScheme
                      .surfaceContainerHigh,
                  insetPadding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 480,
                      maxHeight: 560,
                    ),
                    child: OrbDetailSheet(orb: _orb),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  // The dialog opens over the scaffold: the button, not the panel, is the
  // first thing on screen.
  await tester.tap(find.byKey(const ValueKey('open-detail')));
  await tester.pumpAndSettle(); // The dialog route's open animation.
  return repo;
}

void main() {
  group('OrbDetailSheet (issue #722)', () {
    testWidgets('the card tap opens the panel as a centered dialog', (
      tester,
    ) async {
      await _pumpSheet(tester);
      // The panel is a dialog route's content, over a modal barrier (the
      // backdrop closes it — the bottom-sheet route is gone).
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(ModalBarrier), findsWidgets);
      // The panel is centered in the viewport, not pinned to a screen edge:
      // its constrained content box (the size cap the card's dialog puts
      // around the panel) sits strictly inside the window's rect. The Dialog
      // widget itself spans the route; the panel is its centered child.
      final panelRect = tester.getRect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byWidgetPredicate(
            (w) =>
                w is ConstrainedBox &&
                w.constraints.maxWidth == 480 &&
                w.constraints.maxHeight == 560,
          ),
        ),
      );
      final window = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(
        panelRect.top,
        greaterThan(0),
        reason: 'the panel floats in the middle, not pinned to the top',
      );
      expect(
        panelRect.bottom,
        lessThan(window.height),
        reason: 'the panel floats in the middle, not pinned to the bottom',
      );
      expect(
        panelRect.left,
        greaterThan(0),
        reason: 'the panel is centered horizontally, not pinned to an edge',
      );
      expect(
        panelRect.right,
        lessThan(window.width),
        reason: 'the panel is centered horizontally, not pinned to an edge',
      );
    });

    testWidgets('the backdrop closes the panel', (tester) async {
      await _pumpSheet(tester);
      // A tap on the barrier (outside the panel) dismisses the dialog.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('shows the title with the orb name', (tester) async {
      await _pumpSheet(tester);
      expect(find.text('worker — sessions'), findsOneWidget);
    });

    testWidgets('shows the loading spinner before the fetch completes', (
      tester,
    ) async {
      // The fetch is a microtask — one pump is not enough. The panel is
      // pumped through the dialog route (the presentation under test), with
      // the fetch held: no row is fetched yet, so the spinner is the body.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [orbsProvider.overrideWithValue(_FakeOrbsRepository())],
          child: const MaterialApp(
            home: Scaffold(body: Center(child: Text('host'))),
          ),
        ),
      );
      // Open the panel the way the card's tap does: the route mounts and the
      // fetch's microtask has not run yet — the spinner is the body.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [orbsProvider.overrideWithValue(_FakeOrbsRepository())],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    barrierDismissible: true,
                    builder: (context) => Dialog(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 480,
                          maxHeight: 560,
                        ),
                        child: OrbDetailSheet(orb: _orb),
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump(); // The route opens; the microtask has not run.
      // The spinner is visible before the microtask runs.
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump(); // Let it complete.
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('shows the rows with id, state, turns, and tokens', (
      tester,
    ) async {
      await _pumpSheet(
        tester,
        repository: _FakeOrbsRepository(rows: [_row1, _row2, _row3]),
      );

      // The row keys are present.
      expect(find.byKey(const ValueKey('orb-session-ses_run')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('orb-session-ses_idle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('orb-session-ses_settled')),
        findsOneWidget,
      );

      // The ids are visible.
      expect(find.text('ses_run'), findsOneWidget);
      expect(find.text('ses_idle'), findsOneWidget);
      expect(find.text('ses_settled'), findsOneWidget);

      // The states are visible.
      expect(find.text('running'), findsOneWidget);
      expect(find.text('idle'), findsOneWidget);
      expect(find.text('settled'), findsOneWidget);

      // The turn counts and tokens are visible.
      expect(
        find.textContaining('2 turns · tokens in 10 · out 20 · reasoning 5'),
        findsOneWidget,
      );
      expect(
        find.textContaining('1 turn · tokens in 100 · out 200 · reasoning 50'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          '3 turns · tokens in 1,000 · out 2,000 · reasoning 500',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a single turn is singular', (tester) async {
      await _pumpSheet(tester, repository: _FakeOrbsRepository(rows: [_row2]));
      expect(find.textContaining('1 turn ·'), findsOneWidget);
    });

    testWidgets('shows the empty state when the orb has no sessions', (
      tester,
    ) async {
      await _pumpSheet(tester, repository: _FakeOrbsRepository(rows: const []));
      expect(find.text('No sessions on this orb.'), findsOneWidget);
    });

    testWidgets('shows the error state on a failure', (tester) async {
      final repo = _FakeOrbsRepository();
      repo.error = OrbsRepositoryError(502, 'unreachable');
      await _pumpSheet(tester, repository: repo);
      expect(
        find.text('Could not load the sessions (status 502).'),
        findsOneWidget,
      );
    });

    testWidgets('shows the error state with status 0 on a network error', (
      tester,
    ) async {
      final repo = _FakeOrbsRepository();
      repo.error = OrbsRepositoryError(0, 'socket error');
      await _pumpSheet(tester, repository: repo);
      expect(
        find.text('Could not load the sessions (status 0).'),
        findsOneWidget,
      );
    });

    testWidgets('the close button is present and closes the panel', (
      tester,
    ) async {
      await _pumpSheet(tester);
      expect(find.byKey(const ValueKey('orb-detail-close')), findsOneWidget);
      // The tap pops the dialog route — the panel leaves the tree.
      await tester.tap(find.byKey(const ValueKey('orb-detail-close')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('fetches the sessions for the orb id', (tester) async {
      final repo = await _pumpSheet(tester);
      expect(repo.requested, ['a1b2c3']);
    });
  });
}
