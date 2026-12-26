import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/cost_aggregate.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

Session _row({
  required String id,
  required String projectId,
  required String projectName,
  required DateTime created,
  ModelRef? model,
}) => Session(
  id: id,
  title: id,
  project: SessionProject(id: projectId, name: projectName),
  created: created.millisecondsSinceEpoch,
  location: '/code',
  active: false,
  model: model,
);

SessionDetail _detail({
  required String id,
  required double cost,
  required TokenUsage tokens,
  ModelRef? model,
}) => SessionDetail(
  id: id,
  title: id,
  location: '/code',
  cost: cost,
  tokens: tokens,
  model: model,
);

TokenUsage _tokens({
  int input = 0,
  int output = 0,
  int reasoning = 0,
  int cacheRead = 0,
  int cacheWrite = 0,
}) => TokenUsage(
  input: input,
  output: output,
  reasoning: reasoning,
  cacheRead: cacheRead,
  cacheWrite: cacheWrite,
);

void main() {
  group('aggregateCosts', () {
    test('sums served cost and tokens by project, model, and day', () {
      final aggregates = aggregateCosts([
        CostAggregateInput(
          row: _row(
            id: 'ses_1',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26, 9),
          ),
          detail: _detail(
            id: 'ses_1',
            cost: 1.25,
            tokens: _tokens(input: 10, output: 5, cacheRead: 2),
            model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
          ),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_2',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26, 18),
          ),
          detail: _detail(
            id: 'ses_2',
            cost: 0.75,
            tokens: _tokens(input: 4, output: 7, reasoning: 1, cacheWrite: 3),
            model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
          ),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_3',
            projectId: 'p2',
            projectName: 'infra',
            created: DateTime(2026, 12, 26, 12),
          ),
          detail: _detail(
            id: 'ses_3',
            cost: 2.0,
            tokens: _tokens(input: 1, output: 1),
            model: const ModelRef(id: 'sonnet', providerId: 'anthropic'),
          ),
        ),
      ], CostPeriod.day);

      expect(aggregates, hasLength(2));
      final app = aggregates.singleWhere((a) => a.projectId == 'p1');
      expect(app.periodKey, '2026-12-26');
      expect(app.modelLabel, 'zhipu/glm-4.7');
      expect(app.sessionCount, 2);
      expect(app.cost, 2.0);
      expect(
        app.tokens,
        _tokens(
          input: 14,
          output: 12,
          reasoning: 1,
          cacheRead: 2,
          cacheWrite: 3,
        ),
      );
      final infra = aggregates.singleWhere((a) => a.projectId == 'p2');
      expect(infra.cost, 2.0);
      expect(infra.sessionCount, 1);
    });

    test('separates days and buckets a week by its Monday', () {
      final inputs = [
        CostAggregateInput(
          row: _row(
            id: 'ses_1',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26), // Saturday
          ),
          detail: _detail(id: 'ses_1', cost: 1.0, tokens: _tokens(input: 1)),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_2',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 28), // Monday
          ),
          detail: _detail(id: 'ses_2', cost: 2.0, tokens: _tokens(input: 2)),
        ),
      ];

      expect(
        aggregateCosts(inputs, CostPeriod.day).map((a) => a.periodKey).toList(),
        ['2026-12-28', '2026-12-26'],
      );
      final weeks = aggregateCosts(inputs, CostPeriod.week);
      expect(weeks.map((a) => a.periodKey).toList(), [
        '2026-12-28',
        '2026-12-21',
      ]);
      expect(weeks.first.cost, 2.0);
      expect(weeks.last.cost, 1.0);
    });

    test('buckets by calendar month', () {
      final inputs = [
        CostAggregateInput(
          row: _row(
            id: 'ses_1',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 1),
          ),
          detail: _detail(id: 'ses_1', cost: 1.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_2',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 31),
          ),
          detail: _detail(id: 'ses_2', cost: 3.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_3',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2027, 1, 1),
          ),
          detail: _detail(id: 'ses_3', cost: 4.0, tokens: _tokens()),
        ),
      ];

      final months = aggregateCosts(inputs, CostPeriod.month);
      expect(months.map((a) => a.periodKey).toList(), ['2027-01', '2026-12']);
      expect(months.last.sessionCount, 2);
      expect(months.last.cost, 4.0);
    });

    test('uses the detail model, then the row model, then unknown', () {
      final aggregates = aggregateCosts([
        CostAggregateInput(
          row: _row(
            id: 'ses_1',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26),
            model: const ModelRef(id: 'row-model', providerId: 'row'),
          ),
          detail: _detail(
            id: 'ses_1',
            cost: 1.0,
            tokens: _tokens(),
            model: const ModelRef(id: 'detail-model', providerId: 'detail'),
          ),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_2',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26),
            model: const ModelRef(id: 'row-model', providerId: 'row'),
          ),
          detail: _detail(id: 'ses_2', cost: 1.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_3',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26),
          ),
          detail: _detail(id: 'ses_3', cost: 1.0, tokens: _tokens()),
        ),
      ], CostPeriod.day);

      expect(aggregates.map((a) => a.modelLabel).toSet(), {
        'detail/detail-model',
        'row/row-model',
        'unknown',
      });
    });

    test('empty input yields no aggregates', () {
      expect(aggregateCosts(const [], CostPeriod.day), isEmpty);
    });
  });

  group('topExpensiveSessions', () {
    test('ranks sessions by served cost, descending', () {
      final ranked = topExpensiveSessions([
        CostAggregateInput(
          row: _row(
            id: 'ses_cheap',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26, 9),
          ),
          detail: _detail(
            id: 'ses_cheap',
            cost: 0.5,
            tokens: _tokens(input: 1),
          ),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_expensive',
            projectId: 'p2',
            projectName: 'infra',
            created: DateTime(2026, 12, 26, 12),
          ),
          detail: _detail(
            id: 'ses_expensive',
            cost: 3.25,
            tokens: _tokens(input: 9, output: 2),
            model: const ModelRef(id: 'sonnet', providerId: 'anthropic'),
          ),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_mid',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26, 18),
          ),
          detail: _detail(id: 'ses_mid', cost: 1.0, tokens: _tokens(input: 3)),
        ),
      ]);

      expect(ranked.map((entry) => entry.sessionId).toList(), [
        'ses_expensive',
        'ses_mid',
        'ses_cheap',
      ]);
      expect(ranked.first.cost, 3.25);
      expect(ranked.first.projectName, 'infra');
      expect(ranked.first.modelLabel, 'anthropic/sonnet');
      expect(ranked.first.tokens, _tokens(input: 9, output: 2));
      expect(ranked.last.cost, 0.5);
    });

    test('breaks cost ties by newer created, then session id', () {
      final ranked = topExpensiveSessions([
        CostAggregateInput(
          row: _row(
            id: 'ses_b',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26, 9),
          ),
          detail: _detail(id: 'ses_b', cost: 1.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_a',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26, 9),
          ),
          detail: _detail(id: 'ses_a', cost: 1.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_newer',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 27, 9),
          ),
          detail: _detail(id: 'ses_newer', cost: 1.0, tokens: _tokens()),
        ),
      ]);

      expect(ranked.map((entry) => entry.sessionId).toList(), [
        'ses_newer',
        'ses_a',
        'ses_b',
      ]);
    });

    test('honours the limit and does not mutate the input', () {
      final inputs = [
        CostAggregateInput(
          row: _row(
            id: 'ses_1',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26),
          ),
          detail: _detail(id: 'ses_1', cost: 1.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_2',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26),
          ),
          detail: _detail(id: 'ses_2', cost: 2.0, tokens: _tokens()),
        ),
        CostAggregateInput(
          row: _row(
            id: 'ses_3',
            projectId: 'p1',
            projectName: 'app',
            created: DateTime(2026, 12, 26),
          ),
          detail: _detail(id: 'ses_3', cost: 3.0, tokens: _tokens()),
        ),
      ];
      final before = inputs.toList();

      final ranked = topExpensiveSessions(inputs, limit: 2);

      expect(ranked.map((entry) => entry.sessionId).toList(), [
        'ses_3',
        'ses_2',
      ]);
      expect(inputs, before);
      expect(topExpensiveSessions(inputs, limit: 0), isEmpty);
      expect(topExpensiveSessions(const [], limit: 5), isEmpty);
    });
  });

  group('costAggregatesCsv', () {
    CostAggregate aggregate({
      required String projectId,
      required String projectName,
      required String modelId,
      required String modelProviderId,
      required String periodKey,
      required int sessionCount,
      required double cost,
      required TokenUsage tokens,
    }) => CostAggregate(
      projectId: projectId,
      projectName: projectName,
      modelId: modelId,
      modelProviderId: modelProviderId,
      periodKey: periodKey,
      sessionCount: sessionCount,
      cost: cost,
      tokens: tokens,
    );

    test('contains the header and one row per aggregate', () {
      final csv = costAggregatesCsv([
        aggregate(
          projectId: 'p1',
          projectName: 'app',
          modelId: 'glm-4.7',
          modelProviderId: 'zhipu',
          periodKey: '2026-12-26',
          sessionCount: 2,
          cost: 2.0,
          tokens: _tokens(
            input: 14,
            output: 12,
            reasoning: 1,
            cacheRead: 2,
            cacheWrite: 3,
          ),
        ),
        aggregate(
          projectId: 'p2',
          projectName: 'infra',
          modelId: 'sonnet',
          modelProviderId: 'anthropic',
          periodKey: '2026-12-26',
          sessionCount: 1,
          cost: 2.0,
          tokens: _tokens(input: 1, output: 1),
        ),
      ], CostPeriod.day);

      expect(
        csv,
        'project_id,project_name,model_provider_id,model_id,model_label,'
        'period,period_key,session_count,cost,input_tokens,output_tokens,'
        'reasoning_tokens,cache_read_tokens,cache_write_tokens\n'
        'p1,app,zhipu,glm-4.7,zhipu/glm-4.7,day,2026-12-26,2,2.0000,'
        '14,12,1,2,3\n'
        'p2,infra,anthropic,sonnet,anthropic/sonnet,day,2026-12-26,1,'
        '2.0000,1,1,0,0,0\n',
      );
    });

    test('quotes fields containing commas, quotes, or newlines', () {
      final csv = costAggregatesCsv([
        aggregate(
          projectId: 'p,1',
          projectName: 'app, "quoted"\nnext',
          modelId: 'm',
          modelProviderId: '',
          periodKey: '2026-12',
          sessionCount: 1,
          cost: 1.5,
          tokens: _tokens(),
        ),
      ], CostPeriod.month);

      expect(
        csv,
        'project_id,project_name,model_provider_id,model_id,model_label,'
        'period,period_key,session_count,cost,input_tokens,output_tokens,'
        'reasoning_tokens,cache_read_tokens,cache_write_tokens\n'
        '"p,1","app, ""quoted""\nnext",,m,m,month,2026-12,1,1.5000,'
        '0,0,0,0,0\n',
      );
    });

    test('empty aggregates yield the header only', () {
      expect(
        costAggregatesCsv(const [], CostPeriod.week),
        'project_id,project_name,model_provider_id,model_id,model_label,'
        'period,period_key,session_count,cost,input_tokens,output_tokens,'
        'reasoning_tokens,cache_read_tokens,cache_write_tokens\n',
      );
    });

    test('does not change the aggregates it exports', () {
      final aggregates = [
        aggregate(
          projectId: 'p1',
          projectName: 'app',
          modelId: 'glm-4.7',
          modelProviderId: 'zhipu',
          periodKey: '2026-12-26',
          sessionCount: 2,
          cost: 2.0,
          tokens: _tokens(input: 14),
        ),
      ];
      final before = aggregates.toList();

      final first = costAggregatesCsv(aggregates, CostPeriod.day);
      final second = costAggregatesCsv(aggregates, CostPeriod.day);

      expect(first, second);
      expect(aggregates, before);
    });
  });
}
