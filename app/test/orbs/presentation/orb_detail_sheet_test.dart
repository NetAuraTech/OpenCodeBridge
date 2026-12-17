// The per-orb session detail sheet (issue #722): a bottom sheet opened by
// tapping an orb card, showing every session the orb ran with its id, state
// (`running` / `idle` / `settled` / `dead`), turn count, and token usage.
// The sheet reads the same `GET /api/orbs/{id}/sessions` endpoint the agent
// tooling consumes — one read, two consumers.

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

  // The methods the sheet never calls (inert stubs).
  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async => const [];

  @override
  Future<OrbRecord> create(String projectId, String name) async =>
      throw UnimplementedError();

  @override
  Future<String> rebuildImage() async => '';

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

/// Pumps the detail sheet with [repository] overriding [orbsProvider].
Future<_FakeOrbsRepository> _pumpSheet(
  WidgetTester tester, {
  _FakeOrbsRepository? repository,
}) async {
  final repo = repository ?? _FakeOrbsRepository(rows: [_row1, _row2]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [orbsProvider.overrideWithValue(repo)],
      child: MaterialApp(
        home: Scaffold(body: OrbDetailSheet(orb: _orb)),
      ),
    ),
  );
  await tester.pump(); // Let the microtask's Future complete.
  return repo;
}

void main() {
  group('OrbDetailSheet (issue #722)', () {
    testWidgets('shows the title with the orb name', (tester) async {
      await _pumpSheet(tester);
      expect(find.text('worker — sessions'), findsOneWidget);
    });

    testWidgets('shows the loading spinner before the fetch completes', (
      tester,
    ) async {
      // The fetch is a microtask — one pump is not enough.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [orbsProvider.overrideWithValue(_FakeOrbsRepository())],
          child: const MaterialApp(
            home: Scaffold(body: OrbDetailSheet(orb: _orb)),
          ),
        ),
      );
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
          '3 turns · tokens in 1000 · out 2000 · reasoning 500',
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

    testWidgets('the close button is present and clickable', (tester) async {
      await _pumpSheet(tester);
      expect(find.byKey(const ValueKey('orb-detail-close')), findsOneWidget);
      // Tap does not throw (the pop is a no-op when the sheet is not in a
      // route — the test pumps the widget directly, not through showModalBottomSheet).
      await tester.tap(find.byKey(const ValueKey('orb-detail-close')));
      await tester.pump();
    });

    testWidgets('fetches the sessions for the orb id', (tester) async {
      final repo = await _pumpSheet(tester);
      expect(repo.requested, ['a1b2c3']);
    });
  });
}
