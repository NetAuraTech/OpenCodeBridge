// The bridge-injected orb notification detection (issue #754), client-side.
//
// The bridge injects three kinds of notifications — the task completion
// ("Orb <name> done — work on branch …"), the question-asked ("Orb <name> is
// asking: …", issue #597/#613), and the orb's mid-task notify ("Orb <name>
// reports: …", issue #672) — into the calling host session as `role: user`
// messages, all three opening with the same convention `Orb <name> ` (the
// three builders in `app/lib/bridge/orb/orb_task_service.dart` own it). The
// `prompt` seam carries plain text only — no author metadata travels through
// the opencode API — so detection is on the leading prefix, here, and the
// structured view renders those rows as the orb's report (the `Orb <name>`
// label, the orb accent) instead of the human's own message.

import '../../model/message.dart';

// The builders' convention, precisely: the leading `Orb ` + the name token +
// a space, and nothing else — no lowercase variant, no `OrbX`, no bare `Orb`
// without a following name-and-space.
final _orbNotificationPrefix = RegExp(r'^Orb (\S+) ');

/// The orb's name when [message] is one of the bridge-injected orb
/// notifications — the leading `Orb <name> ` prefix on a `user` message (the
/// completion / question / notify builders' shared convention) — or `null`
/// for every other message.
///
/// An assistant (or compaction / idle) message never matches, whatever its
/// text: the injections ride the `prompt` seam as user-role messages, so
/// only `user` rows are candidates. A human message that happens to start
/// with `Orb <name> ` is an acceptable edge — the convention is owned by the
/// bridge's builders.
String? bridgeInjectedOrbName(SessionMessage message) {
  if (message.role != 'user') return null;
  final text = message.text;
  if (text == null) return null;
  return _orbNotificationPrefix.firstMatch(text)?.group(1);
}
