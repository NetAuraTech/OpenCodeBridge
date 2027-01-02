// The settle verdict decision table (issue #715, spec #698 candidate 12):
// the orb task's settle decision — **is this task done, and with which
// status** — extracted from the watcher's `_check` into its own module of
// the orb domain.
//
// **Why the domain owns it.** The six-path decision (the review's table:
//
// - dead container → `died`;
// - session 404 past the missing window → `failed`;
// - persisted turn error → `failed`;
// - stalled incomplete step → `stalled`;
// - idle without an outcome past the idle window → `ended_prematurely`;
// - outcome present → the outcome's status, push-gated — and for a resumed
//   record, gated on its own turn having been observed started (issue #944))
//
// used to live inline in `OrbTaskService._check` — a long method whose three
// windows (missing / stalled / idle) shared the reads around the decision,
// and which could only be exercised through the whole watcher over fake
// services. The watcher (`_check`) is now a thin driver of the table: it
// resolves the facts the table asks for and applies the verdict it answers
// with; the decision itself — the precedence, the window arithmetic, the
// window bookkeeping, the summaries — lives here, and is testable as a
// table (pure function tests over scripted facts, the
// `orb_state_machine_test` precedent).
//
// **What stays outside.** The reads the table's facts are built from are the
// driver's: the container state, the session detail, the history, the
// pending permissions, the live-upstream verdict — resolved through the
// service's existing seams (`OrbTaskContract`, `SessionsRepositoryContract`,
// `OrbUpstreamSource`) and handed to the table as `SettleFacts`; the table
// resolves nothing itself. The settle's own effects (the push gate #352,
// the record's terminal fields, the persistence, the delivery)
// are the driver's too: the table answers a verdict, applying it is one
// call in the service.
//
// **The window bookkeeping.** The three windows (missing / stalled / idle)
// are the driver's clock state — when each was first seen for the task. The
// table does not own the clock, but it owns **which window a verdict
// touches**: the elapsed wall times arrive as facts, and the decision
// answers which windows to start (`startMissing` / `startStalled` /
// `startIdle`) and which to clear (`clearMissing` / `clearStalled` /
// `clearIdle`) — the driver applies them (start = create the stamp if
// absent; clear = remove it). The windows stop sharing the reads: each
// path's read facts and window effects are decided here, in one place.
//
// No new seam: every fact is a fact the watcher already read through those
// seams; the module sits over them, nothing under them.

import '../../sessions/model/message.dart';
import '../../sessions/model/session_detail.dart';
import '../../sessions/model/turn_active.dart';
import '../core/opencode/opencode_service.dart';

/// The recovery path the premature-end and stalled summaries name (issue
/// #352's re-dispatch recovery, shared by every settle that names a positive
/// path): the caller re-dispatches the very same task (the idempotent retry
/// returns it if still running) so the push is re-verified and re-pushed.
const String kReDispatchRecovery =
    're-dispatch the same task to re-verify and re-push.';

/// The settle verdict decision table's one fact in: everything the watcher's
/// next check of one task has resolved about it, ready for the table to
/// decide. Every member is a fact the driver read (or computed) **before**
/// asking the table.
class SettleFacts {
  const SettleFacts({
    required this.orbName,
    this.containerState,
    this.cleanStop = false,
    this.detailReadError,
    this.missingReadConclusive = false,
    this.detail,
    this.history = const [],
    this.pendingPermissionsRead = false,
    this.pendingPermissions = 0,
    this.resumed = false,
    this.turnStartedAt,
    required this.idleElapsed,
    required this.missingElapsed,
    required this.stalledElapsed,
    required this.idleWindow,
    required this.missingWindow,
    required this.stalledWindow,
  });

  /// The task's orb's user-facing name (the `died` summary addresses it).
  final String orbName;

  /// The orb container's **raw** status as the death gate read it (the raw
  /// `docker inspect State.Status`, issue #496 — not the composed orb state,
  /// which collapses `exited`/`dead` to `stopped`): `exited`/`dead` is a gone
  /// container, anything else is up, and `null` is a degraded read (docker
  /// down, a torn read, an orphan) — "cannot conclude", never "dead".
  final String? containerState;

  /// Whether the orb carries the clean-stop marker: `true` for a deliberate,
  /// session-moved stop — never a death (the work moved to the host, and the
  /// task keeps running).
  final bool cleanStop;

  /// The session detail read's service failure, or `null` when the read
  /// answered. The table reads its status code for the missing-session
  /// (404) path.
  final OpencodeServiceError? detailReadError;

  /// Whether the missing-session 404 is conclusive (issue #211/#276/#277):
  /// the driver asks the live-upstream module for the per-orb verdict and
  /// reads its `missingReadConclusive` derivation off it. `false` when the
  /// 404 is the host fallback (the orb is unroutable, or the list cannot be
  /// read) — the window restarts, the task never settles on it.
  final bool missingReadConclusive;

  /// The session detail as the service read it (folded with its live Active
  /// fact), or `null` when the read failed (then [detailReadError] carries
  /// the failure).
  final SessionDetail? detail;

  /// The session's history (newest page, oldest-first as the reads serve it)
  /// — the in-flight-step check's source. An unreadable history reads as
  /// empty: "cannot conclude", never "mid-step" — the table then falls
  /// through to the windows, which pace themselves on wall time.
  final List<SessionMessage> history;

  /// Whether the pending-permissions read answered: `false` when it failed
  /// (permissions unknown — the idle settle waits for the next pass, it
  /// never settles a turn a human might still answer).
  final bool pendingPermissionsRead;

  /// How many pending permission requests the session carries (spec §5
  /// endpoint 8), as the service answered: a session parked on a question is
  /// not done. The count is the whole fact the decision reads.
  final int pendingPermissions;

  /// Whether the record is a message-driven resume (issue #944): an
  /// `orb_message` on a settled task (or on an idle session with no record)
  /// mints a fresh record beside whatever came before, but the **session**
  /// is not fresh — its detail keeps reporting the previous turn's outcome
  /// until the new turn starts and overwrites it. A resumed record's outcome
  /// path is gated on [turnStartedAt] (the turn-started gate), so the
  /// previous turn's stale outcome never settles it. `false` for a fresh
  /// dispatch — a fresh session carries no prior outcome.
  final bool resumed;

  /// Epoch millis of the resumed record's first observed turn start (issue
  /// #944's gate): stamped by the driver on the first pass that observes the
  /// session active, or `null` while the gate is closed. The outcome path
  /// settles a resumed record only once the gate is open — the outcome that
  /// settles it is then the resumed turn's own.
  final int? turnStartedAt;

  /// Wall time the idle window has been running for the task (the driver's
  /// stamp arithmetic; `null` when the window is not open).
  final Duration? idleElapsed;

  /// Wall time the missing window has been running for the task (or `null`).
  final Duration? missingElapsed;

  /// Wall time the stalled window has been running for the task (or `null`).
  final Duration? stalledElapsed;

  /// The idle window (the task service's `settleIdleWindow`).
  final Duration idleWindow;

  /// The missing window (the task service's `settleMissingWindow`).
  final Duration missingWindow;

  /// The stalled window (the task service's `settleStalledWindow`).
  final Duration stalledWindow;
}

/// The path the settle facts took through the table — the six paths of the
/// review's decision table, plus the one "no path applies" answer.
enum SettlePath {
  /// The orb's container is gone (`exited`/`dead`, no clean-stop marker):
  /// the in-orb session and any uncommitted, unpushed work are gone, and no
  /// turn outcome can ever arrive. Conclusive at once — no window
  /// (issue #496). Settles `died`.
  deadContainer,

  /// The session is gone (a 404 the live-upstream verdict calls conclusive)
  /// and the missing window has elapsed: no turn outcome can ever arrive
  /// (issues #169/#211). Settles `failed`.
  missingSession,

  /// The newest row of the current turn carries a terminal error (the
  /// exhausted retry's error, or an abort, persisted on the message row):
  /// the turn died — settle `failed` carrying the REAL error, never a fake
  /// `succeeded` + reasoning fragment (issue #673, scenario 2).
  persistedError,

  /// The newest non-compaction row is an incomplete assistant step that has
  /// stayed incomplete past the stalled window with no error persisted: the
  /// stream is orphaned (issue #673, scenario 3). Settles `stalled`.
  stalledStep,

  /// The session is idle and outcome-less with a complete step (or an
  /// unreadable history) and the idle window has elapsed, with no pending
  /// permission: the turn ended without an outcome being recorded — the
  /// honest `ended_prematurely` shape, never `succeeded` (issues #169/#673,
  /// scenario 4).
  endedPrematurely,

  /// The session reports a turn outcome: the task settles on it (the push
  /// gate #352 then decides `succeeded` vs `push_unverified` — the driver's
  /// step, not the table's). A resumed record (issue #944) settles on it
  /// only once its own turn has been observed started ([SettleFacts.
  /// turnStartedAt]) — the outcome the previous turn left visible never
  /// settles it.
  outcome,

  /// No path applies: the turn is in flight, a window has not elapsed, or a
  /// read is inconclusive — the task stays `running`, the windows pace
  /// themselves.
  none,
}

/// One settle the table answered: the status the record takes and the
/// summary the record carries.
class OrbSettle {
  const OrbSettle(this.status, this.summary);

  /// The settle status the record takes (`died`, `failed`, `stalled`,
  /// `ended_prematurely` — or the outcome's own status word).
  final String status;

  /// The settle's summary. The outcome-present path's summary is the
  /// agent's final message, which the driver reads **after** the table
  /// answers (its own evidence read) — the table hands that verdict a
  /// `null` summary and the driver fills it in.
  final String? summary;
}

/// The outcome of the table's one pass: the verdict, the settle it produces,
/// and the window-stamp effects the driver applies afterwards (the table
/// decides **which** window a verdict touches; the clock is the driver's).
class SettleDecision {
  const SettleDecision({
    required this.verdict,
    this.settle,
    this.stampDied = false,
    this.startMissing = false,
    this.startStalled = false,
    this.startIdle = false,
    this.clearMissing = false,
    this.clearStalled = false,
    this.clearIdle = false,
  });

  /// The path the facts took through the table ([SettlePath]) — always one
  /// ([SettlePath.none] when no path applies).
  final SettlePath verdict;

  /// The settle this verdict produces, or `null` when no path applies
  /// ([SettlePath.none]) — the task stays `running`.
  final OrbSettle? settle;

  /// Stamp the task's last-known container state (the `died` settle's
  /// record stamp — issue #496: only a `died` settle stamps it, from the
  /// raw status the death gate read).
  final bool stampDied;

  /// Start the missing window (the driver creates its stamp if absent —
  /// a conclusive 404 keeps the window running).
  final bool startMissing;

  /// Start the stalled window (the driver creates its stamp if absent —
  /// an incomplete step with no retry pending keeps the valve running).
  final bool startStalled;

  /// Start the idle window (the driver creates its stamp if absent — a
  /// quiet, outcome-less turn keeps the window running).
  final bool startIdle;

  /// Clear the missing window (the session is readable again, the 404 is
  /// inconclusive, or the settle landed).
  final bool clearMissing;

  /// Clear the stalled window (the step completed, the session is active,
  /// the turn died with a persisted error, a retry is scheduled, the idle
  /// window elapsed, or the detail read failed transiently).
  final bool clearStalled;

  /// Clear the idle window (the session is active, the outcome is present,
  /// the turn died, a permission is parked — the window restarts once it is
  /// answered — or the settle landed).
  final bool clearIdle;
}

/// The settle verdict decision table (issue #715): the six paths as one
/// pure decision over the resolved facts. The watcher is a thin driver —
/// this is the whole decision.
///
/// The precedence is the watcher's original one, path by path:
///
/// 1. **dead container** (issue #496) — first and conclusive: a gone
///    container's session can never report an outcome, and the 404 it would
///    produce is the host fallback the missing window never counts. A clean
///    stop (the marker set) is not a death — the work moved to the host. A
///    container that is up, or whose state cannot be read, passes to the
///    session paths, which then decide as they did before the gate existed.
/// 2. **session 404** (issues #169/#211) — the missing window: conclusive
///    only when the live-upstream verdict says the 404 is the truth (the orb
///    is routable, or the orb is gone); inconclusive otherwise (the window
///    restarts once the orb is routable again). A transient read failure is
///    "cannot conclude" — the next pass retries.
/// 3. **persisted error** (issue #673, scenario 2) — the turn died with the
///    service's own error persisted on the row: settle `failed` carrying the
///    real cause.
/// 4. **stalled step** (issue #673, scenario 3) — the incomplete step past
///    the stalled window: the orphaned stream. A step waiting out a
///    **scheduled** provider retry (issue #155's `retry`, next attempt still
///    in the future) does not count toward the valve — the service is
///    actively working the step, not orphaned.
/// 5. **idle without an outcome** (issues #169/#673, scenario 4) — the idle
///    window, with the pending-permissions gate (a session parked on a
///    question is not done) and the mid-step hold (the history's own word
///    holds the task back whatever the active list says).
/// 6. **outcome present** — the turn's own verdict; the push gate (#352) is
///    the driver's step after this table answers. A resumed record's outcome
///    path is gated on its own turn having been observed started (issue
///    #944) — the previous turn's stale outcome never settles it, while
///    every other path still settles a resumed record.
class OrbSettleTable {
  const OrbSettleTable();

  /// One pass of the table over one task's resolved facts: the verdict, the
  /// settle it produces, and the window-stamp effects the driver applies
  /// afterwards. The driver applies the settle and the stamp effects;
  /// nothing else here touches state.
  SettleDecision decide(SettleFacts facts) {
    // Path 1 — the dead container (issue #496): conclusive at once, with no
    // window. A gone container is a death unless the stop marked it clean
    // (the work then moved to the host, not lost); a degraded read (docker
    // down, an orphan) must never claim the orb is dead.
    final state = facts.containerState;
    if ((state == 'exited' || state == 'dead') && !facts.cleanStop) {
      return SettleDecision(
        verdict: SettlePath.deadContainer,
        settle: OrbSettle(
          'died',
          'the orb ${facts.orbName} died (container $state) before '
              'the task settled — its session and any uncommitted, unpushed '
              'work are lost. Re-dispatch the same task to redeliver it, or '
              'report the lost work; nothing else will settle it.',
        ),
        stampDied: true,
      );
    }

    // Path 2 — the missing session (issues #169/#211): the detail read's
    // failure decides. A failed read clears the idle and stalled windows
    // whatever follows (the next pass retries); the missing window is the
    // 404's own.
    final error = facts.detailReadError;
    if (error != null) {
      if (error.statusCode == 404 && facts.missingReadConclusive) {
        // A conclusive 404: the missing window runs. Elapsed ⇒ settle;
        // otherwise the window keeps running (the driver's stamp).
        final elapsed = facts.missingElapsed;
        if (elapsed != null && elapsed >= facts.missingWindow) {
          return const SettleDecision(
            verdict: SettlePath.missingSession,
            settle: OrbSettle(
              'failed',
              'the orb session no longer exists — its result was lost with '
                  'it',
            ),
          );
        }
        return const SettleDecision(
          verdict: SettlePath.none,
          startMissing: true,
          clearIdle: true,
          clearStalled: true,
        );
      }
      if (error.statusCode == 404) {
        // The 404 is the host fallback (the orb is unroutable, or the list
        // cannot be read — issue #211): not proof the session is gone. The
        // window restarts once the orb is routable again.
        return const SettleDecision(
          verdict: SettlePath.none,
          clearMissing: true,
          clearIdle: true,
          clearStalled: true,
        );
      }
      // A transient failure (a transport error, a 5xx): no window counts,
      // and the missing window is untouched (it was never this read's).
      return const SettleDecision(
        verdict: SettlePath.none,
        clearIdle: true,
        clearStalled: true,
      );
    }

    final detail = facts.detail;
    if (detail == null) {
      // The detail read answered neither a detail nor a failure: nothing to
      // decide on — the next pass retries.
      return const SettleDecision(verdict: SettlePath.none);
    }
    // The session is readable again: the missing window closes (every path
    // below clears it — the original cleared it on every successful read).
    const clearMissing = true;

    // Path 6 — the outcome present: the turn's own verdict. The push gate
    // (#352) is the driver's step after this answers; the summary is the
    // agent's final message, read by the driver after the table answers.
    final outcome = detail.outcome;
    if (outcome != null) {
      // Issue #944's turn-started gate: a resumed record's session keeps
      // reporting the PREVIOUS turn's outcome until its own turn starts and
      // overwrites it — and this path is window-less, so it would settle the
      // fresh record on the stale fact on the watcher's very first pass (the
      // stale re-delivery #944 reports, and the real end left with no
      // delivery of its own). The gate: a resumed record settles on an
      // outcome only once its own turn has been observed started (the driver
      // stamps [SettleFacts.turnStartedAt] on the first active read). The
      // gate blocks ONLY this path — every other path still settles a
      // resumed record: they read facts the resumed turn's own run owns (a
      // died container, a gone session, a persisted error, an orphaned step,
      // an honest premature end).
      if (facts.resumed && facts.turnStartedAt == null) {
        return SettleDecision(
          verdict: SettlePath.none,
          clearMissing: clearMissing,
        );
      }
      return SettleDecision(
        verdict: SettlePath.outcome,
        settle: OrbSettle(outcome, null),
        clearIdle: true,
        clearMissing: clearMissing,
      );
    }

    // The session reports no outcome. An active session is merely between
    // steps — never settled, whatever the windows say (the active-list
    // read is the service's authoritative word).
    if (detail.active) {
      return const SettleDecision(
        verdict: SettlePath.none,
        clearIdle: true,
        clearStalled: true,
        clearMissing: clearMissing,
      );
    }

    // The in-flight-step check (issue #673): the history's own word holds
    // the task back — an incomplete assistant row is a mid-step turn,
    // whatever the active list says. Read before any window starts, so the
    // idle window never counts a mid-step turn.
    final turnError = persistedTurnError(facts.history);
    if (turnError != null) {
      // Path 3 — the persisted error (scenario 2): the turn died with the
      // service's error persisted on the row. Settle `failed` carrying the
      // REAL error — never the fake `succeeded` + reasoning fragment the
      // idle window used to produce.
      return SettleDecision(
        verdict: SettlePath.persistedError,
        settle: OrbSettle('failed', _errorSummary(turnError)),
        clearIdle: true,
        clearStalled: true,
        clearMissing: clearMissing,
      );
    }
    if (stepActiveAt(facts.history)) {
      // Path 4 — the stalled step (scenario 3): the incomplete step stays
      // incomplete past the stalled window with no error persisted — the
      // stream is orphaned. A step waiting out a **scheduled** provider
      // retry (issue #155's `retry`, with the next attempt still in the
      // future) does not count toward the valve — and clears it: the
      // service is actively working the step, not orphaned, so the valve
      // fires only on a stream that is genuinely dead (incomplete, no
      // error, no retry pending).
      final row = newestHistoryRow(facts.history)!;
      final retryPending =
          row.retry != null &&
          row.retry!.at > DateTime.now().millisecondsSinceEpoch;
      if (retryPending) {
        return const SettleDecision(
          verdict: SettlePath.none,
          clearStalled: true,
          clearMissing: clearMissing,
        );
      }
      final elapsed = facts.stalledElapsed;
      if (elapsed != null && elapsed >= facts.stalledWindow) {
        return SettleDecision(
          verdict: SettlePath.stalledStep,
          settle: OrbSettle(
            'stalled',
            'the orb session\'s latest assistant step has been incomplete '
                'for over ${facts.stalledWindow.inSeconds}s with no error '
                'persisted — the stream is orphaned: the work stopped '
                'mid-step and no outcome ever arrived. '
                '$kReDispatchRecovery',
          ),
          clearMissing: clearMissing,
        );
      }
      // Mid-step, within the valve's window: the step keeps the valve
      // running (the driver's stamp).
      return const SettleDecision(
        verdict: SettlePath.none,
        startStalled: true,
        clearMissing: clearMissing,
      );
    }

    // Path 5 — idle, outcome-less, and the step complete (the #169 path):
    // the turn ended without an outcome being recorded. That is NOT a
    // success (issue #673, scenario 4): the agent stopped without
    // finishing, and the status must tell the truth — the honest
    // `ended_prematurely` shape, not `succeeded` + a reasoning fragment.
    // The stalled window closes (the step completed) on every pass of this
    // branch — the original cleared it before the idle window was read.
    final elapsed = facts.idleElapsed;
    if (elapsed != null && elapsed >= facts.idleWindow) {
      // A session parked on a permission question is not done: the human
      // answering later resumes the turn, and settling now would announce a
      // completion that never happened. The idle window restarts once the
      // question is answered.
      if (facts.pendingPermissions > 0) {
        return const SettleDecision(
          verdict: SettlePath.none,
          clearIdle: true,
          clearStalled: true,
          clearMissing: clearMissing,
        );
      }
      // Permissions unknown (the read failed): the next pass retries the
      // settle — never settle on an unreadable permission read. The idle
      // window keeps running (the original returned without clearing it).
      if (!facts.pendingPermissionsRead) {
        return const SettleDecision(
          verdict: SettlePath.none,
          clearStalled: true,
          clearMissing: clearMissing,
        );
      }
      return SettleDecision(
        verdict: SettlePath.endedPrematurely,
        settle: const OrbSettle(
          'ended_prematurely',
          'the orb session ended its turn without reporting an outcome — '
              'the agent stopped before finishing the work (no failure was '
              'persisted either). To recover, $kReDispatchRecovery',
        ),
        clearStalled: true,
        clearMissing: clearMissing,
      );
    }
    // The idle window has not elapsed (or is not open yet): the quiet turn
    // keeps the window running (the driver's stamp).
    return const SettleDecision(
      verdict: SettlePath.none,
      startIdle: true,
      clearStalled: true,
      clearMissing: clearMissing,
    );
  }

  /// The `failed`-family settle summary carrying a persisted turn error's
  /// REAL cause (issue #673, scenario 2): the error's type and message, the
  /// HTTP status when it carried one, and the row it rode — the evidence a
  /// re-dispatch or a report-and-wait decision needs, instead of the fake
  /// `succeeded` + reasoning fragment the idle window used to produce.
  static String _errorSummary(SessionMessage error) {
    final cause = error.error!;
    final buffer = StringBuffer()
      ..write('the orb session\'s turn died with a persisted error — ')
      ..write('${cause.type}: ${cause.message}');
    if (cause.status != null) buffer.write(' (HTTP ${cause.status})');
    buffer.write('. The work stopped mid-turn and no outcome was reported.');
    return buffer.toString();
  }
}
