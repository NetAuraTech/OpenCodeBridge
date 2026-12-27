// In-view find (issue #767): search inside the currently open session's
// loaded window only. This is a PURE module: it takes the messages already
// loaded in the bounded window ([SlidingWindow] via the live notifier) and
// a query, and returns the matching message indices. It never fetches,
// never loads older pages, and never talks to the bridge — the window bound
// is the caller's (the panel's) responsibility, and a message outside the
// supplied list can never match.

import '../../model/message.dart';
import 'message_plain_text.dart';

/// The text a message is searched by: its rendered plain text (reasoning,
/// body, and tool cards — the same text the copy button puts on the
/// clipboard), plus a terminal error's message when the row carries one.
/// Matching is done against this, so a hit lands on a message the user can
/// actually read.
String findSearchableText(SessionMessage message) {
  final plain = messagePlainText(message);
  final error = message.error?.message;
  return error == null || error.isEmpty ? plain : '$plain\n$error';
}

/// The chronological indices of the [messages] whose searchable text
/// contains [query], case-insensitively, in order. Empty or blank queries
/// match nothing. Only the supplied (loaded-window) messages are searched:
/// no fetch is issued for anything outside them.
List<int> findMatchIndices(List<SessionMessage> messages, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return const [];
  return [
    for (var i = 0; i < messages.length; i++)
      if (findSearchableText(messages[i]).toLowerCase().contains(needle)) i,
  ];
}

/// The ordinal of the next match after [current] (wrapping around), stepping
/// by [step] (+1 for next, -1 for previous). `current` is an ordinal into
/// [matches], not a message index. Returns -1 when there is no match.
int stepFindOrdinal(List<int> matches, int current, int step) {
  if (matches.isEmpty) return -1;
  return (current + step) % matches.length;
}
