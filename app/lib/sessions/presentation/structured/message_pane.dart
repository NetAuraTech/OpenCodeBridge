// The structured view's one message of the history (endpoint 6): the reasoning (thinking) text, then
// the text, then the assistant's tool cards.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _MessagePane - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

import '../../model/message.dart';
import 'markdown.dart';
import 'orb_notification.dart';
import 'tool_card.dart';

/// One message of the history (endpoint 6): the reasoning (thinking) text,
/// then the text, then the assistant's tool calls (in flight or finished).
class MessagePane extends StatelessWidget {
  const MessagePane({
    super.key,
    required this.message,
    required this.inFlight,
    this.onOrb = false,
    this.copyKey,
    this.onCopy,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final SessionMessage message;

  /// True while the session's turn is streaming into this message: the
  /// label shows it.
  final bool inFlight;

  /// True when the viewed session lives on an orb (issue #761): its
  /// user-role rows are the host's, not the human's — the panel answers it
  /// from the home-list row's orb stamp, the only signal the view carries
  /// for "this session lives on a running orb". `false` for a host session
  /// (the default), which renders its user rows "You".
  final bool onOrb;

  /// The row's copy button (issue #198), when the row carries content and
  /// its index is known: a stable key (from the row's index in the history,
  /// which never reorders) and the handler that puts the row's plain text
  /// on the clipboard. Both `null` for a row without content (no button).
  final String? copyKey;

  final Future<void> Function()? onCopy;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isUser = message.role == 'user';
    // The bridge-injected orb notifications (issue #754): the user-role
    // messages whose text opens with the builders' `Orb <name> ` convention
    // are the orb's report, not the human's — the label names the orb and
    // the row carries the orb accent (tertiary) instead of the human's
    // primary. Ordinary user messages and assistant messages are unchanged.
    final orbName = isUser ? bridgeInjectedOrbName(message) : null;
    final isOrb = orbName != null;
    // The host attribution inside an orb session (issue #761, the mirror of
    // #754): in an orb session the user-role rows are the host's — the
    // orb_spawn dispatch, the orb_message steers, the relayed question
    // answers all ride the prompt seam as plain user text (no author
    // metadata travels), and the app's composer targets the host, so no
    // human-typing path exists inside an orb session — every user row of
    // one is the host's instruction. The label is `Host` with the host
    // accent (secondary — the primary belongs to the human's "You", the
    // tertiary to the orb's report, the outline to the assistant). The two
    // rules never meet: #754's prefix rule fires on host sessions' rows,
    // this one on orb sessions' user rows — an orb session's row that
    // happens to carry the `Orb <name> ` prefix keeps its orb label.
    final isHost = onOrb && isUser && !isOrb;
    final label = isOrb
        ? l10n.fmt(AppStringKey.orbLabel, {'name': orbName})
        : isUser
        ? (onOrb ? l10n.t(AppStringKey.hostLabel) : l10n.t(AppStringKey.you))
        : inFlight
        ? l10n.t(AppStringKey.assistantWorking)
        : l10n.t(AppStringKey.assistant);
    final accent = isOrb
        ? scheme.tertiary
        : isHost
        ? scheme.secondary
        : isUser
        ? scheme.primary
        : scheme.outline;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ),
              if (copyKey != null)
                IconButton(
                  // The explicit `<String>` matters: the field is `String?`,
                  // and an inferred `ValueKey<String?>` would not match the
                  // `ValueKey<String>` the row's copy key is searched by.
                  key: ValueKey<String>(copyKey!),
                  icon: const Icon(
                    Icons.copy_outlined,
                    size: 14,
                    color: Color(0xFF8F8F8F),
                  ),
                  tooltip: l10n.t(AppStringKey.copyMessage),
                  splashRadius: 12,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: onCopy,
                ),
            ],
          ),
          if (message.reasoning != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 16),
              child: Markdown(
                data: message.reasoning!,
                base: TextStyle(color: scheme.outline),
                dim: true,
              ),
            ),
          if (message.text != null)
            isUser
                ? Container(
                    margin: const EdgeInsets.only(top: 2),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.08),
                      border: Border(left: BorderSide(color: accent, width: 3)),
                    ),
                    child: Markdown(data: message.text!),
                  )
                : Padding(
                    // More room below the dimmed thinking text, so the
                    // response reads as the model's answer and not a
                    // continuation of the thinking.
                    padding: EdgeInsets.only(
                      top: message.reasoning != null ? 12 : 2,
                    ),
                    child: Markdown(data: message.text!),
                  ),
          for (final tool in message.tools) ToolCard(tool: tool),
        ],
      ),
    );
  }
}
