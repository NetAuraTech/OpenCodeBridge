// The settle verdict decision table (issue #715, spec #698 candidate 12):
// the six paths tested as a table — pure function tests over scripted
// [SettleFacts], the `orb_state_machine_test` precedent. The watcher's
// `_check` is the table's thin driver (its reads and its settle's effects);
// this file pins the decision itself: the precedence, the verdicts, the
// summaries, and the window bookkeeping (which window a verdict starts or
// clears) — every path, every hold, every degradation.
//
// No fake service, no watcher, no clock: the facts are scripted directly
// and the decision is asserted. The windows' *elapsed* facts are the
// driver's stamp arithmetic handed in; the table's side of the bargain —
// which stamps it starts/clears — is asserted on every row.

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/orb/orb_settle_table.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

/// The table under test (stateless — one const instance for the whole file).
const _table = OrbSettleTable();

/// The scripted windows every case runs over (the production defaults'
/// shapes; the elapsed facts are per-case).
const _idleWindow = Duration(seconds: 15);
const _missingWindow = Duration(seconds: 60);
const _stalledWindow = Duration(minutes: 10);

/// One scripted fact set: every member overridable, the defaults the
/// "in flight, nothing read yet" shape (an up container, a 200 detail with
/// no outcome, an idle quiet session, no windows open).
SettleFacts facts({
  String? containerState,
  bool cleanStop = false,
  OpencodeServiceError? detailReadError,
  bool missingReadConclusive = false,
  SessionDetail? detail,
  List<SessionMessage> history = const [],
  bool pendingPermissionsRead = false,
  int pendingPermissions = 0,
  bool resumed = false,
  int? turnStartedAt,
  Duration? idleElapsed,
  Duration? missingElapsed,
  Duration? stalledElapsed,
}) => SettleFacts(
  orbName: 'worker',
  containerState: containerState,
  cleanStop: cleanStop,
  detailReadError: detailReadError,
  missingReadConclusive: missingReadConclusive,
  detail: detail,
  history: history,
  pendingPermissionsRead: pendingPermissionsRead,
  pendingPermissions: pendingPermissions,
  resumed: resumed,
  turnStartedAt: turnStartedAt,
  idleElapsed: idleElapsed,
  missingElapsed: missingElapsed,
  stalledElapsed: stalledElapsed,
  idleWindow: _idleWindow,
  missingWindow: _missingWindow,
  stalledWindow: _stalledWindow,
);

/// A session detail as the service's folded read answers it.
SessionDetail detail({String? outcome, bool active = false}) => SessionDetail(
  id: 'ses_task',
  title: 'task',
  location: '/workspace',
  cost: 0,
  tokens: const TokenUsage(
    input: 0,
    output: 0,
    reasoning: 0,
    cacheRead: 0,
    cacheWrite: 0,
  ),
  outcome: outcome,
  active: active,
);

/// An assistant message mid-step: no `completed` timestamp (the step is
/// streaming, or waiting out a scheduled retry).
const _midStep = SessionMessage(id: 'a1', role: 'assistant', text: 'Let me…');

/// An assistant message whose step completed.
const _doneStep = SessionMessage(
  id: 'a1',
  role: 'assistant',
  text: 'All done.',
  completed: 100,
);

void main() {
  group('the six paths, as a table (issue #715)', () {
    // The six paths of the review's decision table, one row each: the
    // facts that take, the verdict the table answers, the settle it
    // produces.
    test('dead container → died (conclusive, stamped, no window)', () {
      final d = _table.decide(
        facts(
          containerState: 'exited',
          detail: detail(outcome: 'succeeded'),
        ),
      );
      expect(d.verdict, SettlePath.deadContainer);
      expect(d.settle!.status, 'died');
      expect(d.settle!.summary, contains('the orb worker died'));
      expect(d.settle!.summary, contains('container exited'));
      expect(d.settle!.summary, contains('nothing else will settle it'));
      // The death is conclusive at once: no window is touched, and the
      // record's last-known stamp is the driver's to apply.
      expect(d.stampDied, isTrue);
      expect(d.clearIdle, isFalse);
      expect(d.clearMissing, isFalse);
      expect(d.clearStalled, isFalse);
    });

    test('a dead (killed) container also settles died', () {
      final d = _table.decide(facts(containerState: 'dead'));
      expect(d.verdict, SettlePath.deadContainer);
      expect(d.settle!.status, 'died');
      expect(d.settle!.summary, contains('container dead'));
      expect(d.stampDied, isTrue);
    });

    test('session 404 past the missing window → failed', () {
      final d = _table.decide(
        facts(
          detailReadError: const OpencodeServiceError(404, 'no such session'),
          missingReadConclusive: true,
          missingElapsed: _missingWindow,
        ),
      );
      expect(d.verdict, SettlePath.missingSession);
      expect(d.settle!.status, 'failed');
      expect(
        d.settle!.summary,
        'the orb session no longer exists — its result was lost with it',
      );
    });

    test('persisted error → failed carrying the REAL error', () {
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [
            SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
            SessionMessage(
              id: 'a1',
              role: 'assistant',
              text: 'Let me look…',
              error: StructuredError(
                type: 'aborted',
                message: 'Step interrupted',
              ),
            ),
          ],
        ),
      );
      expect(d.verdict, SettlePath.persistedError);
      expect(d.settle!.status, 'failed');
      expect(d.settle!.summary, contains('aborted'));
      expect(d.settle!.summary, contains('Step interrupted'));
      expect(d.settle!.summary, isNot(contains('succeeded')));
      // The turn died: both running windows close with it.
      expect(d.clearIdle, isTrue);
      expect(d.clearStalled, isTrue);
      expect(d.clearMissing, isTrue);
    });

    test('stalled incomplete step past the stalled window → stalled', () {
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [
            SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
            _midStep,
          ],
          stalledElapsed: _stalledWindow,
        ),
      );
      expect(d.verdict, SettlePath.stalledStep);
      expect(d.settle!.status, 'stalled');
      expect(d.settle!.summary, contains('orphaned'));
      expect(d.settle!.summary, contains('incomplete'));
      expect(d.settle!.summary, contains(kReDispatchRecovery));
      expect(d.settle!.summary, contains('${_stalledWindow.inSeconds}s'));
    });

    test(
      'idle without an outcome past the idle window → ended_prematurely',
      () {
        final d = _table.decide(
          facts(
            detail: detail(),
            history: const [
              SessionMessage(id: 'u1', role: 'user', text: 'do the thing'),
              _doneStep,
            ],
            pendingPermissionsRead: true,
            idleElapsed: _idleWindow,
          ),
        );
        expect(d.verdict, SettlePath.endedPrematurely);
        expect(d.settle!.status, 'ended_prematurely');
        expect(d.settle!.status, isNot('succeeded'));
        expect(d.settle!.summary, contains('without reporting an outcome'));
        expect(d.settle!.summary, contains(kReDispatchRecovery));
      },
    );

    test(
      'outcome present → the outcome\'s status, push-gated by the driver',
      () {
        final d = _table.decide(
          facts(
            detail: detail(outcome: 'succeeded'),
            history: const [_doneStep],
          ),
        );
        expect(d.verdict, SettlePath.outcome);
        expect(d.settle!.status, 'succeeded');
        // The summary is the agent's final message — the driver's evidence
        // read after the table answers, so the table hands it null.
        expect(d.settle!.summary, isNull);
        expect(d.clearIdle, isTrue);
        expect(d.clearMissing, isTrue);
      },
    );

    test('a failed outcome settles failed through the same path', () {
      final d = _table.decide(facts(detail: detail(outcome: 'failed')));
      expect(d.verdict, SettlePath.outcome);
      expect(d.settle!.status, 'failed');
      expect(d.settle!.summary, isNull);
    });
  });

  // Issue #944: the turn-started gate on the outcome path — a resumed
  // record's session keeps reporting the PREVIOUS turn's outcome until its
  // own turn starts and overwrites it, and the outcome path is window-less:
  // it would settle the fresh record on the stale fact on the watcher's very
  // first pass (the stale re-delivery #944 reports). The gate: a resumed
  // record settles on an outcome only once its own turn has been observed
  // started — and the gate blocks ONLY this path.
  group('the resumed-record gate (issue #944)', () {
    test('a resumed record with a stale outcome and no turn started never '
        'settles', () {
      final d = _table.decide(
        facts(detail: detail(outcome: 'succeeded'), resumed: true),
      );
      // The window-less outcome path is blocked: no verdict, no settle —
      // the stale outcome is not the resumed turn's.
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      // The read answered: the missing window closes; nothing else is
      // touched (no window is running for a freshly minted record).
      expect(d.clearMissing, isTrue);
      expect(d.clearIdle, isFalse);
      expect(d.clearStalled, isFalse);
      expect(d.startIdle, isFalse);
      expect(d.startStalled, isFalse);
    });

    test('a resumed record with its own turn started settles on the '
        'outcome', () {
      // The gate is open (the driver stamped the first observed active):
      // the outcome that settles it is the resumed turn's own.
      final d = _table.decide(
        facts(
          detail: detail(outcome: 'failed'),
          resumed: true,
          turnStartedAt: 1000,
        ),
      );
      expect(d.verdict, SettlePath.outcome);
      expect(d.settle!.status, 'failed');
      expect(d.settle!.summary, isNull);
      expect(d.clearIdle, isTrue);
      expect(d.clearMissing, isTrue);
    });

    test('a fresh (non-resumed) record settles on the outcome unchanged', () {
      // The gate is the resumed record's only: a fresh dispatch lands on a
      // fresh session with no prior outcome — its outcome path is untouched.
      final d = _table.decide(facts(detail: detail(outcome: 'succeeded')));
      expect(d.verdict, SettlePath.outcome);
      expect(d.settle!.status, 'succeeded');
      expect(d.clearIdle, isTrue);
      expect(d.clearMissing, isTrue);
    });

    test('a resumed record is still settled by the non-outcome paths', () {
      // The gate blocks ONLY the outcome path: the honest premature end
      // reads facts the resumed turn's own run owns — it still settles.
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [_doneStep],
          pendingPermissionsRead: true,
          idleElapsed: _idleWindow,
          resumed: true,
        ),
      );
      expect(d.verdict, SettlePath.endedPrematurely);
      expect(d.settle!.status, 'ended_prematurely');
    });
  });

  group('the holds: what never settles (issue #673)', () {
    test('an active session is never settled, whatever the windows say', () {
      final d = _table.decide(
        facts(
          detail: detail(active: true),
          idleElapsed: _idleWindow * 10,
          stalledElapsed: _stalledWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      // The active read clears the running windows (between steps).
      expect(d.clearIdle, isTrue);
      expect(d.clearStalled, isTrue);
      expect(d.clearMissing, isTrue);
      // And starts none.
      expect(d.startIdle, isFalse);
      expect(d.startStalled, isFalse);
    });

    test('a mid-step turn holds the idle window back (scenario 1)', () {
      // The active list dropped the session mid-generation, but the
      // history's own word holds the task back: the incomplete step is
      // mid-step, whatever the windows say. The idle window never starts.
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [_midStep],
          idleElapsed: _idleWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.startIdle, isFalse);
      // The step keeps the stalled valve running (the driver's stamp).
      expect(d.startStalled, isTrue);
    });

    test('a step waiting out a scheduled provider retry is not an orphan', () {
      // Issue #155's `retry`, next attempt still in the future: the service
      // is actively working the step — the valve neither counts nor fires,
      // and clears (a genuinely dead stream has no retry pending).
      final d = _table.decide(
        facts(
          detail: detail(),
          history: [
            SessionMessage(
              id: 'a1',
              role: 'assistant',
              text: 'Let me look…',
              retry: MessageRetry(
                attempt: 1,
                at: DateTime.now()
                    .add(const Duration(seconds: 30))
                    .millisecondsSinceEpoch,
                error: const StructuredError(
                  type: 'provider.rate-limit',
                  message: 'Rate limit exceeded',
                  status: 429,
                ),
              ),
            ),
          ],
          stalledElapsed: _stalledWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.clearStalled, isTrue);
      expect(d.startStalled, isFalse);
    });

    test('a merely slow step (within the stalled window) is never stalled', () {
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [_midStep],
          stalledElapsed: const Duration(seconds: 30),
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.startStalled, isTrue);
    });

    test('the missing window not elapsed holds the 404 settle', () {
      final d = _table.decide(
        facts(
          detailReadError: const OpencodeServiceError(404, 'gone'),
          missingReadConclusive: true,
          missingElapsed: const Duration(seconds: 30),
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      // The conclusive 404 keeps the window running.
      expect(d.startMissing, isTrue);
    });

    test('an inconclusive 404 (unroutable orb) never settles (issue #211)', () {
      // The orb is still booting: the 404 is the composite's host fallback,
      // not proof the session is gone. The window restarts.
      final d = _table.decide(
        facts(
          detailReadError: const OpencodeServiceError(404, 'gone'),
          missingReadConclusive: false,
          missingElapsed: _missingWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.clearMissing, isTrue);
      expect(d.startMissing, isFalse);
    });

    test('a transient read failure counts for nothing', () {
      // A transport failure (status 0) is not a missing session: no window
      // counts, the missing window is untouched (it was never this read's),
      // and the idle/stalled windows clear (the next pass retries).
      final d = _table.decide(
        facts(
          detailReadError: const OpencodeServiceError(0, 'SocketException'),
          missingElapsed: _missingWindow * 10,
          idleElapsed: _idleWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.clearIdle, isTrue);
      expect(d.clearStalled, isTrue);
      expect(d.clearMissing, isFalse);
    });

    test('the idle window not elapsed holds the premature-end settle', () {
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [_doneStep],
          pendingPermissionsRead: true,
          idleElapsed: const Duration(seconds: 5),
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      // The quiet turn keeps the window running.
      expect(d.startIdle, isTrue);
    });

    test('a parked permission holds the idle settle (issue #169)', () {
      // The human answering later resumes the turn: settling now would
      // announce a completion that never happened. The idle window
      // restarts once the question is answered.
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [_doneStep],
          pendingPermissionsRead: true,
          pendingPermissions: 1,
          idleElapsed: _idleWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.clearIdle, isTrue);
    });

    test('permissions unknown holds the settle, window kept (issue #169)', () {
      // The read failed: the next pass retries the settle — never settle
      // on an unreadable permission read, and the idle window keeps
      // running (the original returned without clearing it).
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [_doneStep],
          pendingPermissionsRead: false,
          idleElapsed: _idleWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.clearIdle, isFalse);
      expect(d.clearStalled, isTrue);
    });

    test(
      'an unreadable history falls through to the windows, never mid-step',
      () {
        // The history read failed → empty: "cannot conclude", never
        // "mid-step" — the idle path decides (the windows pace themselves).
        final d = _table.decide(
          facts(
            detail: detail(),
            history: const [],
            pendingPermissionsRead: true,
            idleElapsed: _idleWindow * 10,
          ),
        );
        expect(d.verdict, SettlePath.endedPrematurely);
        expect(d.settle!.status, 'ended_prematurely');
      },
    );
  });

  group('the degradations: a degraded read is never a death (#496)', () {
    test('a clean stop (the marker) is not a death', () {
      // The work moved to the host: the task keeps running — the table
      // passes the marked orb to the session paths.
      final d = _table.decide(
        facts(
          containerState: 'exited',
          cleanStop: true,
          detailReadError: const OpencodeServiceError(404, 'gone'),
          missingReadConclusive: true,
          missingElapsed: _missingWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.missingSession);
      expect(d.settle!.status, 'failed');
      expect(d.stampDied, isFalse);
    });

    test('a degraded container read (docker down) is not a death', () {
      // `null` (cannot conclude) never claims the orb is dead: the session
      // paths decide.
      final d = _table.decide(
        facts(containerState: null, detail: detail(outcome: 'succeeded')),
      );
      expect(d.verdict, SettlePath.outcome);
      expect(d.stampDied, isFalse);
    });

    test('an up container never settles by the death gate', () {
      final d = _table.decide(
        facts(
          containerState: 'running',
          detail: detail(outcome: 'succeeded'),
        ),
      );
      expect(d.verdict, SettlePath.outcome);
      expect(d.stampDied, isFalse);
    });
  });

  group('the precedence: first path wins (the watcher\'s original order)', () {
    test('the dead container wins over every session path', () {
      // A gone container's session can never report an outcome: the death
      // gate fires before the 404 window and before the outcome, whatever
      // the session reads would have said.
      final d = _table.decide(
        facts(
          containerState: 'exited',
          detailReadError: const OpencodeServiceError(404, 'gone'),
          missingReadConclusive: true,
          missingElapsed: _missingWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.deadContainer);
      expect(d.settle!.status, 'died');
    });

    test('the dead container wins over a persisted error', () {
      final d = _table.decide(
        facts(
          containerState: 'dead',
          detail: detail(),
          history: const [
            SessionMessage(
              id: 'a1',
              role: 'assistant',
              error: StructuredError(type: 'aborted', message: 'x'),
            ),
          ],
        ),
      );
      expect(d.verdict, SettlePath.deadContainer);
    });

    test('the 404 wins over the history paths (the read failed)', () {
      // The detail read's failure short-circuits the history: a gone
      // session has no history to read, and the missing window is the
      // 404's own.
      final d = _table.decide(
        facts(
          detailReadError: const OpencodeServiceError(404, 'gone'),
          missingReadConclusive: true,
          missingElapsed: _missingWindow * 10,
          history: const [_midStep],
          stalledElapsed: _stalledWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.missingSession);
    });

    test('the persisted error wins over the stalled valve', () {
      // The error row and an incomplete step on the same history: the
      // error speaks first (the turn died — the valve is moot).
      final d = _table.decide(
        facts(
          detail: detail(),
          history: const [
            SessionMessage(
              id: 'a1',
              role: 'assistant',
              text: 'Let me look…',
              error: StructuredError(type: 'aborted', message: 'Step x'),
            ),
          ],
          stalledElapsed: _stalledWindow * 10,
        ),
      );
      expect(d.verdict, SettlePath.persistedError);
      expect(d.settle!.status, 'failed');
    });

    test('the outcome wins over the idle window', () {
      // The turn reported an outcome: the idle window is moot — the
      // outcome's own status settles (push-gated by the driver).
      final d = _table.decide(
        facts(
          detail: detail(outcome: 'succeeded'),
          idleElapsed: _idleWindow * 10,
          pendingPermissionsRead: true,
        ),
      );
      expect(d.verdict, SettlePath.outcome);
      expect(d.settle!.status, 'succeeded');
    });
  });

  group('the window bookkeeping: every path declares its stamps', () {
    test('the successful-read paths all close the missing window', () {
      // The original cleared `_missingSince` on every successful detail
      // read: every path below the 404 branch declares it.
      for (final d in [
        _table.decide(facts(detail: detail(outcome: 'succeeded'))),
        _table.decide(facts(detail: detail(active: true))),
        _table.decide(facts(detail: detail(), history: const [_midStep])),
        _table.decide(
          facts(
            detail: detail(),
            history: const [_doneStep],
            idleElapsed: null,
          ),
        ),
      ]) {
        expect(d.clearMissing, isTrue);
      }
    });

    test('the no-path answers start nothing they do not own', () {
      // A plain "nothing resolved yet" pass: no verdict, no settle, no
      // stamps — the driver's next pass retries.
      final d = _table.decide(facts());
      expect(d.verdict, SettlePath.none);
      expect(d.settle, isNull);
      expect(d.stampDied, isFalse);
      expect(d.startIdle, isFalse);
      expect(d.startMissing, isFalse);
      expect(d.startStalled, isFalse);
    });
  });
}
