/// The orb domain's session→orb ownership resolver (spec #732 candidate 1,
/// ticket #733): the resolution rule the orb routes read — which orb a
/// session lives on — as one module with one method: the transient stamp
/// first, the durable task-records registry fallback second.
///
/// **Why this seam.** The session→orb resolution was hand-written in the two
/// orb routes (message, answer-question): each scanned the home list for the
/// session's orb stamp. The message route had grown the #726 durable-registry
/// fallback — a degraded docker-list window drops the orb's home-list rows
/// while the container is alive (the registry-purge symptom), and the
/// resolution fell back to the task records' durable `session → orb` pair —
/// but the answer-question copy had not, so a pending form answered inside
/// the degraded-list window 404ed where messaging succeeded: the bug class
/// the duplication kept alive. The rule now has one home, and the fallback
/// is the resolver's second branch, not a per-route add-on.
///
/// **The two branches, in order.** The transient stamp rides the home list
/// (the composite stamps the orb's session rows while the live-upstream pass
/// sees the orb); a degraded window drops them. The task records are the
/// bridge's only durable state for the spawn surface — the `session → orb`
/// pair the dispatch recorded ([OrbTaskService.orbOfSession]) — so a running
/// orb's session resolves even when the live list is blind. A session neither
/// branch knows (a host session, an unknown id) resolves to `null`: the
/// routes keep their 404 "unknown session" answer.
///
/// The seams are the ones the routes already hold — the sessions domain's
/// contract ([SessionsRepositoryContract]) and the task service — so the
/// module is injectable and tested through the orb HTTP endpoint seam (no new
/// seam: the resolver sits inside the orb domain, spec #732).
library;

import '../sessions/sessions_repository_contract.dart';
import 'orb_task_service.dart';

/// The orb domain's session-ownership resolver (ticket #733): resolves the
/// orb a session lives on for the orb routes (message, answer-question) that
/// need the session→orb fact (the spawn-tree scoping, issue #100).
class OrbSessionResolver {
  const OrbSessionResolver({required this._sessions, required this._tasks});

  final SessionsRepositoryContract _sessions;
  final OrbTaskService _tasks;

  /// The orb id [session] lives on, or `null` when neither branch knows it
  /// (a host session, an unknown id, a session whose orb has stopped and left
  /// no durable record).
  ///
  /// The **transient stamp** is read first — the home list's row carries the
  /// orb id while the composite's live-upstream pass sees the orb. The
  /// **durable registry** answers when the stamp comes up empty: the task
  /// records' `session → orb` pair the dispatch recorded (issue #726's
  /// registry-purge fallback — the degraded-list window must not refuse a
  /// running orb's session). A failed home-list read propagates: the routes
  /// map the service error themselves, the resolver never swallows it.
  Future<String?> orbOf(String session) async {
    // Branch 1 — the transient stamp: the home list's orb stamp.
    String? orbId;
    for (final row in await _sessions.list()) {
      if (row.id == session) {
        orbId = row.orb;
        break;
      }
    }
    // Branch 2 — the durable registry: the task records' session → orb pair.
    return orbId ?? _tasks.orbOfSession(session);
  }
}
