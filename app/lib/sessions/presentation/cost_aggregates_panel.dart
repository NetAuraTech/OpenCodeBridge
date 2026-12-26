// The cost-aggregate view (issue #780): sums of the cost and token values
// the bridge already serves per session (`SessionsRepository.getDetail`),
// grouped by project, model, and period through [aggregateCosts]. The
// details are fetched once, when the panel opens, over the loaded [rows];
// switching period only re-buckets those served values, never refetches
// and never recomputes provider billing.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/ui/centered_message.dart';
import '../model/cost_aggregate.dart';
import '../model/session.dart';
import '../model/session_detail.dart';
import '../sessions_repository.dart';

class CostAggregatesPanel extends StatefulWidget {
  const CostAggregatesPanel({
    super.key,
    required this.client,
    required this.rows,
  });

  /// The bridge sessions repository: the source of every served cost and
  /// token value shown here.
  final SessionsRepository client;

  /// The loaded home-list rows to aggregate.
  final List<Session> rows;

  @override
  State<CostAggregatesPanel> createState() => _CostAggregatesPanelState();
}

class _CostAggregatesPanelState extends State<CostAggregatesPanel> {
  CostPeriod _period = CostPeriod.day;
  bool _loading = false;
  List<CostAggregateInput> _entries = const [];
  int _skipped = 0;

  @override
  void initState() {
    super.initState();
    if (widget.rows.isNotEmpty) unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final details = await Future.wait<SessionDetail?>([
      for (final row in widget.rows) _detailFor(row.id),
    ]);
    if (!mounted) return;
    final entries = <CostAggregateInput>[];
    var skipped = 0;
    for (var i = 0; i < widget.rows.length; i++) {
      final detail = details[i];
      if (detail == null) {
        skipped++;
      } else {
        entries.add(CostAggregateInput(row: widget.rows[i], detail: detail));
      }
    }
    setState(() {
      _loading = false;
      _entries = entries;
      _skipped = skipped;
    });
  }

  Future<SessionDetail?> _detailFor(String id) async {
    try {
      return await widget.client.getDetail(id);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.rows.isEmpty) {
      return const CenteredMessage(text: 'No sessions to aggregate.');
    }
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Loading cost aggregates…'),
          ],
        ),
      );
    }
    if (_entries.isEmpty) {
      return const CenteredMessage(text: 'Could not load session costs.');
    }
    final aggregates = aggregateCosts(_entries, _period);
    final totalCost = aggregates.fold<double>(0, (sum, a) => sum + a.cost);
    final totalSessions = aggregates.fold<int>(
      0,
      (sum, a) => sum + a.sessionCount,
    );
    final totalTokens = aggregates.fold<TokenUsage>(
      const TokenUsage(
        input: 0,
        output: 0,
        reasoning: 0,
        cacheRead: 0,
        cacheWrite: 0,
      ),
      (sum, a) => TokenUsage(
        input: sum.input + a.tokens.input,
        output: sum.output + a.tokens.output,
        reasoning: sum.reasoning + a.tokens.reasoning,
        cacheRead: sum.cacheRead + a.tokens.cacheRead,
        cacheWrite: sum.cacheWrite + a.tokens.cacheWrite,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          key: const ValueKey('cost-aggregates-total'),
          'Total \$${totalCost.toStringAsFixed(4)} · '
          '$totalSessions ${totalSessions == 1 ? 'session' : 'sessions'} · '
          '${totalTokens.input} in · ${totalTokens.output} out · '
          '${totalTokens.reasoning} reasoning · '
          '${totalTokens.cacheRead} cache read · '
          '${totalTokens.cacheWrite} cache write',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final period in CostPeriod.values)
              TextButton(
                key: ValueKey('cost-period-${period.name}'),
                onPressed: _period == period
                    ? null
                    : () => setState(() => _period = period),
                child: Text(
                  period.name[0].toUpperCase() + period.name.substring(1),
                ),
              ),
          ],
        ),
        if (_skipped > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              key: const ValueKey('cost-aggregates-skipped'),
              '$_skipped session cost${_skipped == 1 ? '' : 's'} could not '
              'be loaded and ${_skipped == 1 ? 'is' : 'are'} excluded.',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
          ),
        Expanded(
          child: ListView(
            children: [
              for (final aggregate in aggregates)
                ListTile(
                  key: ValueKey(
                    'cost-row-${aggregate.projectId}-${aggregate.modelLabel}'
                    '-${aggregate.periodKey}',
                  ),
                  title: Text(
                    '${aggregate.projectName} · ${aggregate.modelLabel} · '
                    '${aggregate.periodKey}',
                  ),
                  subtitle: Text(
                    '${aggregate.sessionCount} '
                    '${aggregate.sessionCount == 1 ? 'session' : 'sessions'} · '
                    '${aggregate.tokens.input} in · '
                    '${aggregate.tokens.output} out · '
                    '${aggregate.tokens.reasoning} reasoning · '
                    '${aggregate.tokens.cacheRead} cache read · '
                    '${aggregate.tokens.cacheWrite} cache write',
                  ),
                  trailing: Text('\$${aggregate.cost.toStringAsFixed(4)}'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
