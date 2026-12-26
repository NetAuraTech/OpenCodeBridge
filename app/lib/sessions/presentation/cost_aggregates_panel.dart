// The cost-aggregate view (issue #780): sums of the cost and token values
// the bridge already serves per session (`SessionsRepository.getDetail`),
// grouped by project, model, and period through [aggregateCosts]. The
// details are fetched once, when the panel opens, over the loaded [rows];
// switching period only re-buckets those served values, never refetches
// and never recomputes provider billing.
//
// Issue #781 adds the most expensive sessions (ranked through
// [topExpensiveSessions] over the same loaded details) and a CSV export
// of the aggregate rows ([costAggregatesCsv]); exporting is a pure
// projection and never changes the aggregates on screen.

import 'dart:async';

import 'package:flutter/services.dart';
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
    this.onCsvExport,
  });

  /// The bridge sessions repository: the source of every served cost and
  /// token value shown here.
  final SessionsRepository client;

  /// The loaded home-list rows to aggregate.
  final List<Session> rows;

  /// Sink for the CSV export (issue #781): receives the exported
  /// [costAggregatesCsv] string. When null, the export copies the CSV
  /// to the clipboard instead. Tests inject a capture here.
  final void Function(String csv)? onCsvExport;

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

  /// Exports the current aggregates as CSV (issue #781). Pure
  /// projection over [aggregates]: the on-screen aggregates are
  /// unchanged and nothing is refetched.
  void _exportCsv(List<CostAggregate> aggregates) {
    final csv = costAggregatesCsv(aggregates, _period);
    final exporter = widget.onCsvExport;
    if (exporter != null) {
      exporter(csv);
      return;
    }
    unawaited(Clipboard.setData(ClipboardData(text: csv)));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Cost aggregates CSV copied to clipboard.')),
    );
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
    final top = topExpensiveSessions(_entries);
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
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('cost-export-csv'),
            onPressed: () => _exportCsv(aggregates),
            child: const Text('Export CSV'),
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Top expensive sessions',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        for (var i = 0; i < top.length; i++)
          ListTile(
            key: ValueKey('cost-top-${top[i].sessionId}'),
            dense: true,
            title: Text(
              '${i + 1}. ${top[i].title} · ${top[i].projectName} · '
              '${top[i].modelLabel}',
            ),
            subtitle: Text(
              '${periodKeyFor(top[i].created, CostPeriod.day)} · '
              '${top[i].tokens.input} in · ${top[i].tokens.output} out · '
              '${top[i].tokens.reasoning} reasoning · '
              '${top[i].tokens.cacheRead} cache read · '
              '${top[i].tokens.cacheWrite} cache write',
            ),
            trailing: Text('\$${top[i].cost.toStringAsFixed(4)}'),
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
