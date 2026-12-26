// The structured view's the turn-failure block (issue #157, repositioned in-flow by issue #206): the
// terminal error of the turn that failed, read straight from the durable state
// (the TUI's terminal line verbatim, the provider error type and body, the
// attempt count when carried).
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _TurnFailureBlock - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

import '../../model/turn_stats.dart';

/// The turn-failure block (issue #157, repositioned in-flow by issue #206):
/// the terminal error of the Turn that failed — read as a FAILED turn, not a
/// quiet stop. It is distinct from a tool error (which sits inside its tool
/// card) and from a normal completion (which carries no such block): it rides
/// on the row that carries the terminal `error` — the error-carrying assistant
/// row in the exhausted-retry case (probe Q3), or the closing `idle` marker in
/// the non-retryable case, where no assistant row exists (an idle-only error
/// means no assistant content was ever produced).
///
/// It shows, straight from the durable state (so it renders identically with
/// or without an event stream, issue #157):
/// - the TUI's terminal line — the error's `message`, verbatim (the probe's
///   Q4: the TUI renders the terminal failure from `error.message` verbatim;
///   this block does not invent its wording);
/// - the provider error's `type`, and its raw `response.body` when present —
///   truncated by default, expanding to the full string on tap (the long,
///   unbounded provider JSON, like the in-flight retry line);
/// - how many attempts ran, only when the durable state carries the count —
///   it never invents a maximum.
///
/// An interrupted Turn is NOT a failure and carries no block (its marker's
/// verdict is `interrupted`, not `failed`); it instead carries the neutral
/// [_TurnStoppedLine].
class TurnFailureBlock extends StatefulWidget {
  const TurnFailureBlock({
    super.key,
    required this.failure,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final AppLocalizations l10n;

  /// The turn's resolved terminal failure (its error and, when carried, its
  /// attempt count).
  final TurnFailure failure;

  @override
  State<TurnFailureBlock> createState() => TurnFailureBlockState();
}

class TurnFailureBlockState extends State<TurnFailureBlock> {
  /// Whether the provider's raw `response.body` is expanded (it is truncated
  /// by default so a long body never blows out the bubble).
  bool _bodyExpanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final error = widget.failure.error;
    // The TUI's terminal line, verbatim (the error's message). When the
    // durable state carried a `failed` verdict but no error, there is no
    // provider copy: the block marks the turn failed and shows no invented
    // wording.
    final mainText = error?.message;
    final body = error?.body;
    final bodyText = body is String ? body : (body == null ? null : '$body');
    final attempts = widget.failure.attempts;
    return Container(
      key: const ValueKey('turn-failure'),
      margin: const EdgeInsets.only(left: 4, top: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        color: scheme.error.withValues(alpha: 0.06),
        border: Border.all(color: scheme.error.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error, size: 16, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  mainText ?? widget.l10n.t(AppStringKey.turnFailed),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.error,
                  ),
                ),
              ),
            ],
          ),
          if (error != null && error.type.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 24),
              child: Text(
                error.type,
                key: const ValueKey('turn-failure-type'),
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: scheme.outline,
                ),
              ),
            ),
          if (attempts != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 24),
              child: Text(
                widget.l10n.attempts(attempts),
                key: const ValueKey('turn-failure-attempts'),
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
            ),
          if (bodyText != null)
            GestureDetector(
              key: const ValueKey('turn-failure-body'),
              onTap: () => setState(() => _bodyExpanded = !_bodyExpanded),
              child: Padding(
                padding: const EdgeInsets.only(top: 4, left: 24),
                child: Text(
                  bodyText,
                  maxLines: _bodyExpanded ? null : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: scheme.outline,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
