// Cost aggregates (issue #780): sums of the cost and token values the
// bridge already serves per session — `GET /api/sessions/{id}` detail —
// grouped by project, model, and period. No provider billing is
// recomputed here: every figure is a sum of served [SessionDetail]
// values, keyed only by the loaded [Session] row's project and created
// time (and the detail's, then the row's, model).

import 'session.dart';
import 'session_detail.dart';

/// The period granularity of a cost aggregate (issue #780).
enum CostPeriod { day, week, month }

/// One served session's contribution to an aggregate: the loaded home-list
/// [row] (project and created time) and the bridge-served [detail] (cost,
/// tokens, model).
class CostAggregateInput {
  const CostAggregateInput({required this.row, required this.detail});

  final Session row;
  final SessionDetail detail;
}

/// One aggregate row: the served cost and token sums for one
/// (project, model, period) group.
class CostAggregate {
  const CostAggregate({
    required this.projectId,
    required this.projectName,
    required this.modelId,
    required this.modelProviderId,
    required this.periodKey,
    required this.sessionCount,
    required this.cost,
    required this.tokens,
  });

  final String projectId;
  final String projectName;

  /// The model's id (empty when neither the detail nor the row carries one).
  final String modelId;

  /// The model's provider id (empty when neither carries one).
  final String modelProviderId;

  /// The period bucket: `yyyy-MM-dd` for a day, the Monday's `yyyy-MM-dd`
  /// for a week, `yyyy-MM` for a month (local calendar).
  final String periodKey;

  final int sessionCount;

  /// The sum of the group's served session costs.
  final double cost;

  /// The per-field sum of the group's served token usages.
  final TokenUsage tokens;

  /// `providerID/modelID`, or `unknown` when no model is served.
  String get modelLabel => modelId.isEmpty
      ? 'unknown'
      : modelProviderId.isEmpty
      ? modelId
      : '$modelProviderId/$modelId';

  @override
  bool operator ==(Object other) =>
      other is CostAggregate &&
      other.projectId == projectId &&
      other.projectName == projectName &&
      other.modelId == modelId &&
      other.modelProviderId == modelProviderId &&
      other.periodKey == periodKey &&
      other.sessionCount == sessionCount &&
      other.cost == cost &&
      other.tokens == tokens;

  @override
  int get hashCode => Object.hash(
    projectId,
    projectName,
    modelId,
    modelProviderId,
    periodKey,
    sessionCount,
    cost,
    tokens,
  );

  @override
  String toString() =>
      'CostAggregate(project: $projectName, model: $modelLabel, '
      'period: $periodKey, sessions: $sessionCount, cost: $cost, '
      'tokens: $tokens)';
}

/// Groups [inputs] by project, model, and [period], summing only the
/// served cost and token values. The model comes from the detail when
/// present, then from the row, then groups as unknown. Sorted by period
/// descending, then cost descending, then project and model name.
List<CostAggregate> aggregateCosts(
  List<CostAggregateInput> inputs,
  CostPeriod period,
) {
  final byKey = <String, CostAggregate>{};
  for (final input in inputs) {
    final model = input.detail.model ?? input.row.model;
    final key = [
      input.row.project.id,
      model?.providerId ?? '',
      model?.id ?? '',
      periodKeyFor(input.row.created, period),
    ].join('\u0000');
    final previous = byKey[key];
    byKey[key] = CostAggregate(
      projectId: input.row.project.id,
      projectName: input.row.project.name,
      modelId: model?.id ?? '',
      modelProviderId: model?.providerId ?? '',
      periodKey: periodKeyFor(input.row.created, period),
      sessionCount: (previous?.sessionCount ?? 0) + 1,
      cost: (previous?.cost ?? 0) + input.detail.cost,
      tokens: _sumTokens(previous?.tokens, input.detail.tokens),
    );
  }
  final aggregates = byKey.values.toList();
  aggregates.sort((a, b) {
    final byPeriod = b.periodKey.compareTo(a.periodKey);
    if (byPeriod != 0) return byPeriod;
    final byCost = b.cost.compareTo(a.cost);
    if (byCost != 0) return byCost;
    final byProject = a.projectName.compareTo(b.projectName);
    if (byProject != 0) return byProject;
    return a.modelLabel.compareTo(b.modelLabel);
  });
  return aggregates;
}

TokenUsage _sumTokens(TokenUsage? previous, TokenUsage next) => TokenUsage(
  input: (previous?.input ?? 0) + next.input,
  output: (previous?.output ?? 0) + next.output,
  reasoning: (previous?.reasoning ?? 0) + next.reasoning,
  cacheRead: (previous?.cacheRead ?? 0) + next.cacheRead,
  cacheWrite: (previous?.cacheWrite ?? 0) + next.cacheWrite,
);

/// The period bucket key for an epoch-millis [created] at [period], in the
/// local calendar: a day's date, a week's Monday date, a month's `yyyy-MM`.
String periodKeyFor(int created, CostPeriod period) {
  final date = DateTime.fromMillisecondsSinceEpoch(created);
  switch (period) {
    case CostPeriod.day:
      return _dateKey(date);
    case CostPeriod.week:
      return _dateKey(date.subtract(Duration(days: date.weekday - 1)));
    case CostPeriod.month:
      return '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}';
  }
}

String _dateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';
