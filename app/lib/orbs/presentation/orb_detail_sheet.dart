import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../model/orb.dart';
import '../orbs_providers.dart';
import '../orbs_repository.dart';

/// The orb's session detail panel (issue #722): the per-orb session list the
/// bridge's `GET /api/orbs/{id}/sessions` serves — every session the orb ran,
/// each with its id, state word (`running` / `idle` / `settled` / `dead`),
/// turn count, and token usage (input / output / reasoning). One read both
/// this view and the agent tooling consume.
///
/// A [ConsumerStatefulWidget] reading the app-level [orbsProvider] (the same
/// repository the tab reads): the fetch is one `Future` per open, guarded by
/// the panel's own `mounted` — no tab-scoped state is involved (the panel is
/// a dialog over the grid, closed by the backdrop or the close button;
/// its data dies with it). The panel is the [Dialog]'s content — the caller
/// (the orb card's `_cardTap`) supplies the centered dialog route and the
/// size constraint; the widget itself is the rounded panel's body.
class OrbDetailSheet extends ConsumerStatefulWidget {
  const OrbDetailSheet({super.key, required this.orb});

  /// The orb whose sessions the panel lists.
  final OrbRecord orb;

  @override
  ConsumerState<OrbDetailSheet> createState() => _OrbDetailSheetState();
}

class _OrbDetailSheetState extends ConsumerState<OrbDetailSheet> {
  /// The sessions of [OrbDetailSheet.orb], `null` until the first successful
  /// fetch (the spinner); non-null on a failure (the error state).
  List<OrbSessionRow>? _sessions;
  Object? _error;

  @override
  void initState() {
    super.initState();
    // Deferred out of the widget lifecycle, like the tab's initial load: the
    // fetch writes to the state on completion, which Riverpod forbids during
    // initState.
    Future.microtask(_load);
  }

  Future<void> _load() async {
    final repository = ref.read(orbsProvider);
    if (repository == null) {
      setState(() => _error = const OrbsRepositoryError(0, 'no bridge'));
      return;
    }
    try {
      final rows = await repository.sessionsForOrb(widget.orb.id);
      if (!mounted) return;
      setState(() {
        _sessions = rows;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${widget.orb.name} — sessions',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('orb-detail-close'),
                icon: const Icon(Icons.close),
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Flexible(child: _body(scheme)),
        ],
      ),
    );
  }

  Widget _body(ColorScheme scheme) {
    final error = _error;
    if (error != null) {
      final status = error is OrbsRepositoryError ? error.statusCode : 0;
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 96),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'Could not load the sessions (status $status).',
              style: TextStyle(color: scheme.error),
            ),
          ),
        ),
      );
    }
    final rows = _sessions;
    if (rows == null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 96),
        child: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: CircularProgressIndicator(),
          ),
        ),
      );
    }
    if (rows.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: Text('No sessions on this orb.')),
      );
    }
    // A long session list scrolls inside the panel: the caller's height
    // constraint bounds the column, and the scroll keeps the list within it.
    return SingleChildScrollView(
      child: Column(
        key: const ValueKey('orb-session-rows'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in rows)
            _SessionRowTile(
              key: ValueKey('orb-session-${row.session}'),
              row: row,
            ),
        ],
      ),
    );
  }
}

/// One session row of the detail panel (issue #722): the id, the state word,
/// the turn count, and the three billed-token fields, each a small line of a
/// tile — the read is a monitor, not an interaction surface.
class _SessionRowTile extends StatelessWidget {
  const _SessionRowTile({super.key, required this.row});

  final OrbSessionRow row;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: _stateColor(),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  row.session,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                row.state,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _stateColor(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${row.turns} ${row.turns == 1 ? 'turn' : 'turns'} · '
            'tokens in ${row.tokens.input} · out ${row.tokens.output} · '
            'reasoning ${row.tokens.reasoning}',
            style: TextStyle(fontSize: 12, color: scheme.outline),
          ),
        ],
      ),
    );
  }

  /// The row's state color: green running, amber idle, grey settled, red
  /// dead — the same vocabulary the orb card's dot uses.
  Color _stateColor() => switch (row.state) {
    'running' => Colors.green,
    'idle' => Colors.orange,
    'settled' => Colors.grey,
    _ => Colors.red,
  };
}
