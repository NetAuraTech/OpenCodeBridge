// The shared injection module method (ticket #735, spec #732 candidate 3):
// the orb domain owns the running-task-by-session lookup plus the
// best-effort caller prompt in **one** method — the three delivery paths
// (the completion notification, the question-asked notification, the orb's
// mid-task notify) all deliver through it, and the verbatim duplicated
// lookup loops they carried are gone: a delivery change lands in one place.
//
// This module owns the lookup and the prompt; it needs no task-service state
// beyond the two seams the task service wires it from: the live task list
// (read through the closure — the list is `final` and mutated in place, so
// the closure sees every mutation) and the caller prompt (the sessions
// service's `prompt` — the same seam the three paths injected into before).
// The message **shape** stays with the delivery path: the builder receives
// the resolved task (all three messages embed the orb's name), and the
// module answers one question — which task owes this notification, and did
// the injection land.
//
// No new seam: nothing here is a port the composition root wires differently
// than the three paths did; ADR-0011 (Riverpod client-only) untouched — this
// is bridge-side plain Dart.

import 'orb_task.dart';

/// The injection verdict's outcome (ticket #735): the three delivery paths
/// resolve to exactly these three facts.
enum OrbInjectionOutcome {
  /// The prompt landed in the calling session.
  delivered,

  /// No notification is owed: no running task matches the session (an
  /// unknown session, a manual session never dispatched via `orb_spawn`, or
  /// a settled task), or the task carries no caller (a no-caller settled
  /// task is not owed).
  notOwed,

  /// The task and its caller resolved, but the prompt threw (a dead caller
  /// session): the notification is dropped best-effort — never rethrown.
  injectionFailed,
}

/// The injection verdict (ticket #735): the outcome plus the resolved task.
///
/// [task] is `null` exactly when the outcome is [OrbInjectionOutcome.notOwed]
/// — so a delivery path that needs the task after the injection (the
/// question path's push names the orb) reads it off the verdict instead of
/// re-running the lookup.
typedef OrbInjectionVerdict = ({OrbInjectionOutcome outcome, OrbTask? task});

/// The shared injection module method (ticket #735, spec #732 candidate 3):
/// the running-task-by-session lookup plus the best-effort caller prompt,
/// owned in one place — the three delivery paths call [inject] and the
/// duplicated lookup loops are gone.
class OrbInjection {
  /// The two seams the task service wires (ticket #735): the live task list
  /// and the caller prompt — see the field docs for what each reads at call
  /// time.
  OrbInjection(this._tasks, this._prompt);

  /// The live task list, read through the closure: the task service's list
  /// is `final` and mutated in place, so the closure sees every mutation.
  final List<OrbTask> Function() _tasks;

  /// The caller prompt seam: the sessions service's `prompt` — the same seam
  /// the three delivery paths injected into before this module existed.
  final Future<void> Function(String session, String text) _prompt;

  /// Deliver [message] to the task's calling session — the one method the
  /// three delivery paths call (ticket #735).
  ///
  /// The target is [task] when the caller already holds it (the completion
  /// path: its task just settled, and the running-by-session lookup — which
  /// matches only `!isDone` tasks — would miss it), or the **running** task
  /// matching [session] when the caller has only the session (the
  /// question-asked and notify paths; the orb has at most one running task —
  /// the busy-orb refusal, issue #351 — so the match is unique). Exactly one
  /// of the two is given.
  ///
  /// The verdict: [OrbInjectionOutcome.notOwed] when nothing matches or the
  /// task carries no caller; otherwise the prompt is best-effort —
  /// [OrbInjectionOutcome.delivered] when it lands,
  /// [OrbInjectionOutcome.injectionFailed] when it throws (a dead caller
  /// session): the notification is dropped, never rethrown. [message] builds
  /// the text from the resolved task.
  Future<OrbInjectionVerdict> inject({
    OrbTask? task,
    String? session,
    required String Function(OrbTask task) message,
  }) async {
    assert(
      task != null || session != null,
      'inject takes the task to deliver to, or the session to look it up by',
    );
    final target = task ?? _runningFor(session);
    if (target == null) {
      return (outcome: OrbInjectionOutcome.notOwed, task: null);
    }
    final caller = target.callerSession;
    if (caller == null || caller.isEmpty) {
      return (outcome: OrbInjectionOutcome.notOwed, task: null);
    }
    try {
      await _prompt(caller, message(target));
      return (outcome: OrbInjectionOutcome.delivered, task: target);
    } catch (_) {
      return (outcome: OrbInjectionOutcome.injectionFailed, task: target);
    }
  }

  /// The running task matching [session]: the orb has at most one running
  /// task (the busy-orb refusal, issue #351), so the match is unique — the
  /// first hit wins, exactly as the duplicated loops it replaces did.
  OrbTask? _runningFor(String? session) {
    for (final t in _tasks()) {
      if (t.session == session && !t.isDone) return t;
    }
    return null;
  }
}
