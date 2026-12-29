// The structured view's the in-flight provider retry line (issue #156, in-flow since issue #206): an
// amber line attached to the assistant row that carries the retry, verbatim the
// TUI's copy, expanding to the full body on tap.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _RetryNotice - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

import '../../model/message.dart';

/// The in-flight provider retry line (issue #156, in-flow since issue #206):
/// an amber line attached to the assistant row that carries the `retry`,
/// carrying the TUI's verbatim copy — `Retry due · attempt N · {error
/// message}` — while that row is being retried. It is not a dialog, snackbar,
/// or header chip, and no longer a card pinned above the live band: it is a
/// row in the message flow, so it scrolls with the history. The provider's
/// (unbounded) JSON body is shown truncated with an expand affordance; tapping
/// the line expands it to the full body. It is not part of the turn's record:
/// the moment the row's `retry` clears (the request proceeds) the line is gone,
/// leaving no trace in the rendered history. Rendered from the durable row
/// alone (the live poll keeps the in-flight row in sync while the turn runs),
/// so a turn launched by another client shows it as soon as the history is
/// read.
class RetryNotice extends StatefulWidget {
  const RetryNotice({
    super.key,
    required this.retry,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final AppLocalizations l10n;

  /// The in-flight provider retry (the message's `retry`), `N` and the body
  /// read from it.
  final MessageRetry retry;

  @override
  State<RetryNotice> createState() => RetryNoticeState();
}

class RetryNoticeState extends State<RetryNotice> {
  /// The body's collapsed length: long enough to read the error's shape (the
  /// TUI's own `{…}` abbreviates the 429 body the same way), short enough that
  /// the first line never becomes a wall. A body past it is shown truncated
  /// (with the expand affordance); one at or under it is shown whole.
  static const int _collapsedBodyLength = 80;

  /// Whether the body is expanded to its full string (toggled by tapping the
  /// row). It persists while the row stays mounted — so as the attempt climbs
  /// in place the user keeps the body open they just opened — and resets only
  /// when the row unmounts (the retry cleared) and a later retry re-mounts it.
  bool _expanded = false;

  /// The truncatable body of the line: the provider's raw body (the
  /// `retry.error.response.body`) when the error carried one; otherwise the
  /// error message itself when it is long enough to truncate. Some provider
  /// failures (e.g. `provider.invalid-output`) carry no separate
  /// `response.body` and append their long JSON detail to `message` instead,
  /// so the message is the body to truncate and expand (issue #805).
  String? get _body {
    final body = widget.retry.error.body?.toString();
    if (body != null) return body;
    final message = widget.retry.error.message;
    return message.length > _collapsedBodyLength ? message : null;
  }

  /// True when the body is long enough that the collapsed form truncates it
  /// (and so the row offers the expand affordance).
  bool get _expandable {
    final body = _body;
    return body != null && body.length > _collapsedBodyLength;
  }

  /// The body as shown: the full string when expanded (or when it fits), the
  /// truncated form with a `…` when collapsed.
  String get _bodyShown {
    final body = _body ?? '';
    if (_expanded || body.length <= _collapsedBodyLength) return body;
    return '${body.substring(0, _collapsedBodyLength)}…';
  }

  /// The verbatim line (the TUI's copy, issue #156): `Retry due · attempt N ·
  /// {error message}`. The message already ends with the provider body, so the
  /// body is the part that may be truncated; the head stays verbatim. When the
  /// error carries no body and the message is short, the head is the whole
  /// message; a long body-less message is itself the truncatable body.
  String get _line {
    final error = widget.retry.error;
    final body = _body;
    final head = body != null && error.message.endsWith(body)
        ? error.message.substring(0, error.message.length - body.length)
        : error.message;
    return '${widget.l10n.fmt(AppStringKey.retryDue, {'attempt': widget.l10n.formatNumber(widget.retry.attempt)})} · $head$_bodyShown';
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.brightnessOf(context);
    final amber = brightness == Brightness.dark
        ? const Color(0xFFF5A742)
        : const Color(0xFF8A5A00);
    return Container(
      key: const ValueKey('message-retry'),
      margin: const EdgeInsets.only(left: 4, top: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFB0851F).withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: amber.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        // Tapping expands/collapses the body; a non-truncating body leaves the
        // row inert (there is nothing to expand).
        onTap: _expandable
            ? () => setState(() => _expanded = !_expanded)
            : null,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber, size: 16, color: amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _line,
                  maxLines: _expanded ? null : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: amber,
                  ),
                ),
              ),
              if (_expandable)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 1),
                  child: Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: amber,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
