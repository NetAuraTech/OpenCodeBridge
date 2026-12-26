// The structured view's cost/usage header bar (the cost chip, the identity chips, the token line, the
// context chip, the outcome chip, and the live speed chip).
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _CostBar - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

import '../../model/session_detail.dart';
import 'live_session.dart';
import 'markdown.dart';

/// The live header: the session's cost in USD and its token usage (endpoint
/// 5, moved by `session.usage.updated`), plus the model's context window —
/// the context the session's last model call used (seeded from the
/// history's last assistant message, moved live by
/// `session.step.ended`) against the session's model limit, with the
/// percent used.
class CostBar extends StatelessWidget {
  const CostBar({
    super.key,
    required this.detail,
    required this.contextUsed,
    required this.speed,
    this.outcome,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final SessionDetail? detail;

  final int? contextUsed;

  /// The session's live model throughput (tok/s) (issues #415, #534): a
  /// [ValueNotifier] the panel owns and the speed chip listens to, so a
  /// `step.speed` event re-renders the chip alone — never the whole bar or
  /// the panel. The phase drives the chip's text; `idle` (null/null) hides
  /// it.
  final ValueNotifier<SpeedState> speed;

  /// The header outcome chip's verdict (issue #157): the newest closing
  /// `idle` marker's outcome (the authoritative per-turn verdict), falling
  /// back to the detail's — passed in by the panel so the chip never reads a
  /// stale session-level `detail.outcome` across a turn boundary. `null`
  /// hides the chip.
  final String? outcome;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final detail = this.detail;
    if (detail == null) return const SizedBox.shrink();
    final tokens = detail.tokens;
    final tokenText = _tokenText(tokens, l10n);
    final limit = detail.contextLimit;
    final used = contextUsed;
    final fraction = used != null && limit != null && limit > 0
        ? used / limit
        : null;
    // The outcome chip reads the panel's per-turn verdict (the newest closing
    // idle marker, issue #157), not the raw detail.outcome, which can lag the
    // last turn's verdict across a turn boundary.
    final chipOutcome = outcome ?? detail.outcome;
    return Container(
      key: const ValueKey('structured-cost'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      child: Column(
        children: [
          // A Wrap (issue #41): the chips take their natural width, so at
          // phone width the bar wraps to a second line instead of
          // overflowing; at desktop width it lays out on one line, as before.
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                l10n.fmt(AppStringKey.costLabel, {
                  'value': '\$${detail.cost.toStringAsFixed(4)}',
                }),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              ..._identityChips(context, detail),
              if (tokenText != null)
                Text(
                  tokenText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              if (used != null)
                _chip(
                  context,
                  const ValueKey('structured-context'),
                  limit == null
                      ? '${l10n.t(AppStringKey.contextLabel)} ${l10n.formatNumber(used)}'
                      : '${l10n.t(AppStringKey.contextLabel)} ${l10n.formatNumber(used)} / ${l10n.formatNumber(limit)} · ${_percent(used, limit)}',
                ),
              if (chipOutcome != null)
                _chip(
                  context,
                  const ValueKey('structured-outcome'),
                  chipOutcome,
                ),
              // The speed chip listens to the panel's [_speed] notifier
              // (issue #415) so a `step.speed` event re-renders ONLY this
              // chip, not the whole bar or panel (issue #534). The chip's
              // text is phase-driven and its color stays the TUI theme's.
              ValueListenableBuilder<SpeedState>(
                valueListenable: speed,
                builder: (context, value, _) {
                  final text = _speedText(value, l10n);
                  if (text == null) return const SizedBox.shrink();
                  final colors = TuiSpeedColors.resolve(
                    Theme.of(context).brightness,
                  );
                  // The prefill phase keeps the TUI info color (the in-flight
                  // marker included); the decode phase the success color — or
                  // the prefill color when the exact frame carries both
                  // figures (the chip draws one color per frame).
                  final color = value.phase == 'prefill'
                      ? colors.prefill
                      : colors.forPhase(value.prefill, value.decode);
                  return Container(
                    key: const ValueKey('structured-speed'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                    ),
                    child: Text(
                      text,
                      style: TextStyle(fontSize: 12, color: color),
                    ),
                  );
                },
              ),
            ],
          ),
          if (fraction != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: ClipRect(
                child: LinearProgressIndicator(
                  value: fraction.clamp(0.0, 1.0),
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The header's identity chips: the session's model
  /// (`providerID/modelID`), its variant (the reasoning effort) when set,
  /// and its mode (the agent, e.g. `build` or `plan`) — the session's
  /// `Session.Info` model/agent, or no chip when the service reports none
  /// yet.
  static List<Widget> _identityChips(
    BuildContext context,
    SessionDetail detail,
  ) {
    final model = detail.model;
    final chips = <Widget>[];
    if (model != null) {
      chips.add(
        _chip(
          context,
          const ValueKey('structured-model'),
          model.providerId.isEmpty
              ? model.id
              : '${model.providerId}/${model.id}',
        ),
      );
      if (model.variant != null) {
        chips.add(
          _chip(context, const ValueKey('structured-variant'), model.variant!),
        );
      }
    }
    if (detail.agent != null) {
      chips.add(
        _chip(context, const ValueKey('structured-mode'), detail.agent!),
      );
    }
    return chips;
  }

  /// One header chip (the rounded, elevated pill the context/outcome/speed
  /// chips use).
  static Widget _chip(BuildContext context, Key key, String text) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
      child: Text(text, style: const TextStyle(fontSize: 12)),
    );
  }

  /// The header's token counts, one field per non-zero value. Zeros are
  /// omitted: local providers (llama.cpp) report no reasoning and no
  /// cache-write tokens, and the trailing zeros would only add noise. `null`
  /// when every field is zero.
  static String? _tokenText(TokenUsage tokens, AppLocalizations l10n) {
    final parts = <String>[];
    if (tokens.input != 0)
      parts.add(
        '${l10n.formatNumber(tokens.input)} ${l10n.t(AppStringKey.tokenIn)}',
      );
    if (tokens.output != 0)
      parts.add(
        '${l10n.formatNumber(tokens.output)} ${l10n.t(AppStringKey.tokenOut)}',
      );
    if (tokens.reasoning != 0)
      parts.add(
        '${l10n.formatNumber(tokens.reasoning)} ${l10n.t(AppStringKey.tokenReasoning)}',
      );
    if (tokens.cacheRead != 0)
      parts.add(
        '${l10n.formatNumber(tokens.cacheRead)} ${l10n.t(AppStringKey.tokenCacheRead)}',
      );
    if (tokens.cacheWrite != 0)
      parts.add(
        '${l10n.formatNumber(tokens.cacheWrite)} ${l10n.t(AppStringKey.tokenCacheWrite)}',
      );
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// The header's speed chip text, or `null` while idle: phase-driven
  /// (issue #534). The `prefill` phase with no prefill figure yet is the
  /// in-flight marker (the feed opens the phase at the step start before any
  /// speed is measurable) — an ellipsis, not `0 tok/s`. The decode figure
  /// is the live chunk-count estimate while the step is in flight, so an
  /// `estimated` frame renders it approximate with a `~` prefix; the exact
  /// end-of-step figure renders plain (and sticks until the next phase change
  /// or idle — the stickiness lives in [_applyStepSpeed], not here). The exact
  /// end-of-step frame may carry both figures: they join with ` · `.
  static String? _speedText(SpeedState state, AppLocalizations l10n) {
    if (state.phase == 'idle') return null;
    final parts = <String>[];
    final prefill = state.prefill;
    if (prefill != null) {
      parts.add(
        l10n.fmt(AppStringKey.prefillSpeed, {
          'value': prefill.toStringAsFixed(0),
        }),
      );
    } else if (state.phase == 'prefill') {
      parts.add(l10n.t(AppStringKey.prefill));
    }
    final decode = state.decode;
    if (decode != null) {
      parts.add(
        state.estimated
            ? l10n.fmt(AppStringKey.decodeEstimated, {
                'value': decode.toStringAsFixed(1),
              })
            : l10n.fmt(AppStringKey.decode, {
                'value': decode.toStringAsFixed(1),
              }),
      );
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _percent(int used, int limit) {
    final pct = used / limit * 100;
    final text = pct < 10 ? pct.toStringAsFixed(1) : pct.toStringAsFixed(0);
    return '$text%';
  }
}
