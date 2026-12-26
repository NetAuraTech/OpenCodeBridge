import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/sessions/presentation/cost_aggregates_panel.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';

class _FakeSessionsRepository extends SessionsRepository {
  _FakeSessionsRepository(this.details, {this.failing = const {}})
    : super(Uri.parse('http://bridge.test/'));

  final Map<String, SessionDetail> details;
  final Set<String> failing;
  final List<String> detailCalls = [];

  @override
  Future<SessionDetail> getDetail(String id) async {
    detailCalls.add(id);
    if (failing.contains(id)) {
      throw const SessionsRepositoryError(404, 'unknown session');
    }
    return details[id]!;
  }
}

Session _row(
  String id,
  String projectId,
  String projectName,
  DateTime created,
) => Session(
  id: id,
  title: id,
  project: SessionProject(id: projectId, name: projectName),
  created: created.millisecondsSinceEpoch,
  location: '/code',
  active: false,
);

SessionDetail _detail(
  String id,
  double cost,
  TokenUsage tokens,
  ModelRef model,
) => SessionDetail(
  id: id,
  title: id,
  location: '/code',
  cost: cost,
  tokens: tokens,
  model: model,
);

void main() {
  testWidgets('shows sums of served details by project, model, and day', (
    tester,
  ) async {
    final client = _FakeSessionsRepository({
      'ses_1': _detail(
        'ses_1',
        1.25,
        const TokenUsage(
          input: 10,
          output: 5,
          reasoning: 0,
          cacheRead: 2,
          cacheWrite: 0,
        ),
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      ),
      'ses_2': _detail(
        'ses_2',
        0.75,
        const TokenUsage(
          input: 4,
          output: 7,
          reasoning: 1,
          cacheRead: 0,
          cacheWrite: 3,
        ),
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      ),
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CostAggregatesPanel(
            client: client,
            rows: [
              _row('ses_1', 'p1', 'app', DateTime(2026, 12, 26, 9)),
              _row('ses_2', 'p1', 'app', DateTime(2026, 12, 26, 18)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('app · zhipu/glm-4.7 · 2026-12-26'), findsOneWidget);
    expect(find.text('\$2.0000'), findsOneWidget);
    expect(find.textContaining('Total \$2.0000'), findsOneWidget);
    expect(
      find.text(
        'Total \$2.0000 · 2 sessions · 14 in · 12 out · 1 reasoning · '
        '2 cache read · 3 cache write',
      ),
      findsOneWidget,
    );

    // Switching period re-buckets the same served details, without refetching.
    await tester.tap(find.byKey(const ValueKey('cost-period-month')));
    await tester.pumpAndSettle();
    expect(find.text('app · zhipu/glm-4.7 · 2026-12'), findsOneWidget);
    expect(client.detailCalls, ['ses_1', 'ses_2']);
  });

  testWidgets('excludes a session whose detail fails, with a note', (
    tester,
  ) async {
    final client = _FakeSessionsRepository(
      {
        'ses_1': _detail(
          'ses_1',
          1.0,
          const TokenUsage(
            input: 1,
            output: 0,
            reasoning: 0,
            cacheRead: 0,
            cacheWrite: 0,
          ),
          const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
        ),
      },
      failing: {'ses_2'},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CostAggregatesPanel(
            client: client,
            rows: [
              _row('ses_1', 'p1', 'app', DateTime(2026, 12, 26)),
              _row('ses_2', 'p1', 'app', DateTime(2026, 12, 26)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('\$1.0000'), findsOneWidget);
    expect(
      find.text('1 session cost could not be loaded and is excluded.'),
      findsOneWidget,
    );
  });

  testWidgets('shows an empty state with no loaded rows', (tester) async {
    final client = _FakeSessionsRepository(const {});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CostAggregatesPanel(client: client, rows: const []),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No sessions to aggregate.'), findsOneWidget);
    expect(client.detailCalls, isEmpty);
  });
}
