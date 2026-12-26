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
}
