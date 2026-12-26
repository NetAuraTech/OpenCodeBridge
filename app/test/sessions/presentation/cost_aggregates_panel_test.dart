import 'package:flutter/services.dart';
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

    // Once in the top-expensive list, once in the aggregate row.
    expect(find.text('\$1.0000'), findsNWidgets(2));
    expect(
      find.text('1 session cost could not be loaded and is excluded.'),
      findsOneWidget,
    );
  });

  testWidgets('lists the most expensive sessions, most expensive first', (
    tester,
  ) async {
    final client = _FakeSessionsRepository({
      'ses_cheap': _detail(
        'ses_cheap',
        0.5,
        const TokenUsage(
          input: 1,
          output: 0,
          reasoning: 0,
          cacheRead: 0,
          cacheWrite: 0,
        ),
        const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      ),
      'ses_expensive': _detail(
        'ses_expensive',
        3.25,
        const TokenUsage(
          input: 9,
          output: 2,
          reasoning: 0,
          cacheRead: 0,
          cacheWrite: 0,
        ),
        const ModelRef(id: 'sonnet', providerId: 'anthropic'),
      ),
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CostAggregatesPanel(
            client: client,
            rows: [
              _row('ses_cheap', 'p1', 'app', DateTime(2026, 12, 26, 9)),
              _row('ses_expensive', 'p2', 'infra', DateTime(2026, 12, 26, 12)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Top expensive sessions'), findsOneWidget);
    expect(
      find.text('1. ses_expensive · infra · anthropic/sonnet'),
      findsOneWidget,
    );
    expect(find.text('2. ses_cheap · app · zhipu/glm-4.7'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('cost-top-ses_expensive')),
      findsOneWidget,
    );
  });

  testWidgets(
    'exporting CSV contains the aggregate rows and leaves them unchanged',
    (tester) async {
      final exported = <String>[];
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
              onCsvExport: exported.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('cost-export-csv')));
      await tester.pumpAndSettle();

      expect(exported, hasLength(1));
      expect(
        exported.single,
        'project_id,project_name,model_provider_id,model_id,model_label,'
        'period,period_key,session_count,cost,input_tokens,output_tokens,'
        'reasoning_tokens,cache_read_tokens,cache_write_tokens\n'
        'p1,app,zhipu,glm-4.7,zhipu/glm-4.7,day,2026-12-26,2,2.0000,'
        '14,12,1,2,3\n',
      );
      // Export is a pure projection: the aggregates stay on screen and
      // no detail is refetched.
      expect(find.text('app · zhipu/glm-4.7 · 2026-12-26'), findsOneWidget);
      expect(find.textContaining('Total \$2.0000'), findsOneWidget);
      expect(client.detailCalls, ['ses_1', 'ses_2']);
    },
  );

  testWidgets('export defaults to copying the CSV to the clipboard', (
    tester,
  ) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final written = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            written.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final client = _FakeSessionsRepository({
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
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CostAggregatesPanel(
            client: client,
            rows: [_row('ses_1', 'p1', 'app', DateTime(2026, 12, 26))],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('cost-export-csv')));
    await tester.pumpAndSettle();

    expect(written, hasLength(1));
    expect(written.single, contains('p1,app,zhipu,glm-4.7'));
    expect(
      find.text('Cost aggregates CSV copied to clipboard.'),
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
