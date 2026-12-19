// The per-orb session row composition (issue #734, spec #732 candidate 2):
// the rows of ONE orb's session list — the per-orb session list (issue #722,
// `GET /api/orbs/{id}/sessions`) — composed here, behind one narrow entry
// point, so the orb domain's HTTP surface (`http/orb_http.dart`) is a pure
// adapter (parse → call → encode) and the row composition has one home (ADR-0010:
// domain logic in the domain). No new seam: the composition reads through the
// seams the route already holds — the composite session service and the task
// service.
//
// The composition is over the facts the bridge already has (issue #722's
// "composes data that already exists"): the composite session service's
// orb-stamped list (the orb's own sessions, stamped by the aggregate), the
// per-session detail read folded with the service's active set (the state
// word), the session history (the turn count — the `idle` markers, one per
// closed turn, plus the open turn), and — for the orb's **task records** —
// the sessions the spawn surface dispatched onto it that the orb's service
// no longer lists: those read as `dead` (a gone container, a session moved
// to the host on stop, a fresh-state restart). The task service is optional:
// a bridge without it serves the live sessions only.
//
// The row shape's knowledge lives here too — the row-union's discrimination
// rule (state-empty): [OrbSessionRow] is the shared row of the bridge's two
// orb-session reads, and the wire discriminator is an empty `state` — a row
// whose `state` is `''` answers the discovery read's shape (issue #726: the
// orb it lives on, its active / waiting facts), a row carrying a state word
// answers this read's shape (state / turns / tokens). This module owns the
// per-orb side of that rule: every row it composes carries a health word
// (never `''`), so every composed row is a per-orb row on the wire.

import 'dart:io';

import '../../orbs/model/orb.dart';
import '../core/opencode/opencode_service.dart';
import '../../sessions/model/message.dart';
import '../../sessions/model/session_detail.dart';
import 'orb_task.dart';
import 'orb_task_service.dart';

/// The per-orb session rows of [orb] (issue #722, composition issue #734):
/// every session the orb ran — the live ones the composite's service still
/// lists, unioned with the orb's task records — each composed as one
/// [OrbSessionRow] carrying the session id, its state word (`running` /
/// `idle` / `settled` / `dead`), turn count, and token usage (input /
/// output / reasoning). The order is the union's: the live list first (the
/// orb-stamped list's order), then the task records' sessions the live list
/// does not carry; de-duplicated (a session both live and dispatched is one
/// row).
///
/// The task service ([tasks]) is optional (the re-arm, issue #211): a bridge
/// without it composes the live sessions only.
///
/// Degradation postures (the composite's, per session — documented per
/// helper below): a failed active read degrades the state words to the
/// detail's outcome; a failed per-session detail read degrades that row to
/// its list facts; a failed history read counts zero turns ("cannot
/// conclude", never a guessed number). A failed list read propagates as the
/// service error the route maps.
Future<List<OrbSessionRow>> composeOrbSessionRows({
  required String orb,
  required OpencodeService service,
  OrbTaskService? tasks,
}) async {
  // The orb's live sessions: the composite's orb-stamped list, filtered
  // to this orb. A host session never carries the stamp, so it is not a
  // candidate; a degraded orb contributes no rows for this pass (the
  // composite's posture) and its task-record sessions read as dead below.
  final all = await service.listSessions();
  final live = [
    for (final session in all)
      if (session.orb == orb && !session.archived) session.id,
  ];
  // The task records' sessions (the spawn surface's dispatch record):
  // every session the bridge ever dispatched onto this orb, live or not —
  // the ones the orb's service no longer lists are the `dead` rows (the
  // incident this read exists for: which sessions ran on this orb).
  final taskSessions = <String>[
    for (final task in tasks?.tasks ?? <OrbTask>[])
      if (task.orb == orb && task.session.isNotEmpty) task.session,
  ];
  // De-duplicated (live first): a session both live and dispatched is one
  // row; a task record of a session the service no longer lists is the
  // `dead` row below.
  final seen = <String>{};
  final candidates = <String>[
    for (final candidate in [...live, ...taskSessions])
      if (seen.add(candidate)) candidate,
  ];
  // The state word's active fact, read once for the whole list (the
  // composite merges the host and every orb's active ids; a degraded orb
  // contributes none — the same pass the home-list rows read).
  final active = await _activeIdsOf(service);
  return [
    for (final candidate in candidates)
      await _rowOf(service, candidate, active),
  ];
}

/// The service's active-session set, degrading to empty on a failed read
/// (the composite's own posture for a degraded orb: it contributes no ids
/// for this pass — the state word then falls back to the detail's outcome,
/// never to a wrong "running").
Future<Set<String>> _activeIdsOf(OpencodeService service) async {
  try {
    return await service.activeSessionIds();
  } on OpencodeServiceError {
    return const <String>{};
  }
}

/// One row of the per-orb session list (issue #722): [id]'s state, turn
/// count, and token usage, read through the composite (the per-session
/// reads route by the session id). The state word: `dead` on a 404 (the
/// service no longer has the session); `running` while the service lists
/// it active; `settled` when its detail carries an outcome; `idle`
/// otherwise. A detail read that fails for any other reason degrades the
/// row to its list facts (the active membership decides `running` vs
/// `idle`, the usage and turns read as zero) — the degraded-orb posture,
/// per session, never the whole read.
///
/// The row always carries its state word — the per-orb side of the union's
/// discrimination rule (this module's row-shape knowledge): `''` is the
/// discovery read's state, never a composed per-orb row's.
Future<OrbSessionRow> _rowOf(
  OpencodeService service,
  String id,
  Set<String> active,
) async {
  SessionDetail? detail;
  var dead = false;
  try {
    detail = await service.getDetail(id);
  } on OpencodeServiceError catch (e) {
    if (e.statusCode == HttpStatus.notFound) {
      dead = true;
    }
    // Any other failure: the row degrades to its list facts below.
  }
  if (dead) {
    return OrbSessionRow(
      session: id,
      state: 'dead',
      turns: 0,
      tokens: const OrbSessionTokens(input: 0, output: 0, reasoning: 0),
    );
  }
  final state = active.contains(id)
      ? 'running'
      : (detail?.outcome != null ? 'settled' : 'idle');
  final turns = await _turnCountOf(service, id);
  final tokens = detail?.tokens;
  return OrbSessionRow(
    session: id,
    state: state,
    turns: turns,
    tokens: OrbSessionTokens(
      input: tokens?.input ?? 0,
      output: tokens?.output ?? 0,
      reasoning: tokens?.reasoning ?? 0,
    ),
  );
}

/// The turn count of session [id] (issue #722): the `idle` markers its
/// history holds (each closes a turn — the marker the turn's end writes),
/// plus one while the history ends on an open turn (a prompt after the
/// newest marker: the turn the session is running now, or one queued behind
/// it). A history that cannot be read counts zero — "cannot conclude",
/// never a guessed number.
Future<int> _turnCountOf(OpencodeService service, String id) async {
  final List<SessionMessage> history;
  try {
    history = await service.getMessages(id);
  } on OpencodeServiceError {
    return 0;
  }
  var closed = 0;
  var open = false;
  for (final message in history) {
    if (message.role == 'idle') {
      closed++;
      open = false;
    } else if (message.role == 'user' || message.role == 'synthetic') {
      open = true;
    }
  }
  return closed + (open ? 1 : 0);
}
