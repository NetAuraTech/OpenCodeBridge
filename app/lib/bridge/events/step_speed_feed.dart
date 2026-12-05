import 'dart:async';

import 'bridge_event.dart';
import 'event_hub.dart';
import '../../sessions/model/event_frame.dart';
import '../../sessions/model/opencode_event_types.dart';

/// The bridge's per-session step speed feed (issue #533, spec #532).
///
/// The session's model speed — prefill and decode tok/s — is derived from the
/// opencode event stream the [EventHub] already ingests, and re-emitted as
/// session-scoped [BridgeEventType.stepSpeed] events: the app's header shows
/// the live throughput per session, without a second upstream subscription to
/// the opencode service (ADR-0001's one-subscription rule — the feed is a
/// downstream [EventConnection] on the hub, like the [TurnTracker], and
/// consumes the hub's re-emitted frames; its own `step.speed` emits fan back
/// to it and are ignored, so there is no feedback loop).
///
/// The per-step state machine (the anchors verified against the live stack —
/// `docs/research/step-speed-anchor.md`, issue #533 Task 0):
///
/// - `session.step.started` opens the step: the logical window start is
///   `data.started` (per step — `execution.started` fires once per turn and
///   is structurally wrong for steps 2+), and the prefill phase marker goes
///   out with null speeds (the input token count is unknown until the step
///   ends; the client renders the in-flight `prefill…` marker that way).
/// - The step's **first** `session.text.delta`/`session.reasoning.delta`
///   anchors the decode window (verified: `step.streamed` arrives up to
///   seconds later and must not anchor); subsequent deltas count chunks for
///   the live estimate, emitted guarded (≥3 chunks, >200 ms window) and
///   throttled (~400 ms; phase changes are never throttled).
/// - `session.step.ended` closes the step with the exact figures: prefill =
///   `tokens.input` over the `data.started` → first-delta window (the frozen
///   formula — `tokens.input` already excludes `cache.read`, never subtract;
///   the 1024-token guard nulls the figure below it, where the unobservable
///   server-internal gap dominates), decode = `(output + reasoning)` over the
///   first-delta → end window. The prefill figure is a one-directional
///   underestimate of the server's compute rate (−11% to −18% at 13.6k fresh
///   tokens, task 0): the window carries server-internal scheduling latency
///   and first-delta buffering that no client-observable anchor can exclude —
///   prefill start is simply not in the event stream. Degenerate steps (no
///   delta, zero generated tokens, windows ≤ 0) emit no figure — only the
///   idle clear that closes the marker the step's start opened, so the client
///   never keeps the in-flight marker for a step that ended without a figure
///   (spec #532 D3: a session that is not running shows no chip). After the
///   exact figure the phase goes back to `idle` with nulls.
/// - A terminal `session.execution.*` clears the session's speed state (an
///   idle frame if a step was still in flight).
class StepSpeedFeed implements EventConnection {
  StepSpeedFeed({required void Function(String rawPayload) emit}) {
    _emit = emit;
  }

  /// How often the live decode estimate is re-emitted (phase changes, the
  /// end-of-step figures, and resets are never throttled).
  static const int _minEmitGapMs = 400;

  /// The live estimate's guards: at least this many chunks over a window of
  /// more than this many ms, to avoid a wild first figure.
  static const int _minEstimateChunks = 3;
  static const int _minEstimateWindowMs = 200;

  /// The prefill figure's guard: below this many fresh input tokens the
  /// unobservable server-internal gap (0.003–1.006 s measured) equals or
  /// exceeds the true prefill, so the figure is gap-dominated noise — the
  /// client renders the in-flight marker with a null speed instead
  /// (issue #533 Task 0, frozen).
  static const int _minPrefillTokens = 1024;

  late final void Function(String) _emit;
  final Completer<void> _done = Completer<void>();
  final Map<String, _Session> _sessions = {};

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> write(String rawPayload) async {
    final event = parseEventFrame(rawPayload);
    if (event == null) return;
    // The hub fans the feed's own `step.speed` emits back to it (it is
    // attached as a connection): its own frames never re-enter the state
    // machine (no feedback loop).
    if (event.type == BridgeEventType.stepSpeed) return;
    final sessionID = event.sessionId;
    if (sessionID == null) return;
    final session = _sessions.putIfAbsent(sessionID, () => _Session(sessionID));
    switch (event.type) {
      case OpencodeEventType.sessionStepStarted:
        final messageID = event.data['assistantMessageID'];
        session.lastMessageID = messageID is String && messageID.isNotEmpty
            ? messageID
            : null;
        session.step = _Step(
          messageID: session.lastMessageID,
          windowStart: (event.data['started'] as num?)?.toInt(),
        );
        _emitFrame(
          session,
          phase: 'prefill',
          prefill: null,
          decode: null,
          estimated: false,
          created: event.created,
        );
      case OpencodeEventType.sessionTextDelta:
      case OpencodeEventType.sessionReasoningDelta:
        _onDelta(session, event.created);
      case OpencodeEventType.sessionStepEnded:
        _onStepEnded(session, event);
      case OpencodeEventType.sessionExecutionSucceeded:
      case OpencodeEventType.sessionExecutionFailed:
      case OpencodeEventType.sessionExecutionInterrupted:
        // The turn ended: clear the session's speed state. A step still in
        // flight reports the idle clear; a settled step already went out
        // (its exact figure followed by the idle frame, or — degenerate — the
        // idle clear that closed its marker), so nothing is emitted.
        if (session.step != null) {
          session.step = null;
          _emitFrame(
            session,
            phase: 'idle',
            prefill: null,
            decode: null,
            estimated: false,
            created: event.created,
          );
        }
      case OpencodeEventType.sessionDeleted:
        // The session is gone from the service: drop its speed state (the
        // map would otherwise grow with every session the bridge ever sees).
        _sessions.remove(sessionID);
        break;
      default:
        // `session.step.streamed` (a mid-stream message-state transition,
        // tokens null — verified: it must not anchor timing) and every other
        // event: ignored.
        break;
    }
  }

  /// One delta of the session's in-flight step: count the chunk, anchor the
  /// window on the first delta, and emit the live estimate when its guards
  /// (≥3 chunks, >200 ms window) and throttle (~400 ms; phase changes are
  /// never throttled) pass.
  void _onDelta(_Session session, int created) {
    final step = session.step;
    if (step == null) return;
    step.chunks++;
    step.firstDelta ??= created;
    final window = created - step.firstDelta!;
    if (step.chunks < _minEstimateChunks || window <= _minEstimateWindowMs) {
      return;
    }
    if (session.lastPhase == 'decode' &&
        session.lastEmitCreated != null &&
        created - session.lastEmitCreated! < _minEmitGapMs) {
      return;
    }
    _emitFrame(
      session,
      phase: 'decode',
      prefill: null,
      decode: step.chunks * 1000 / window,
      estimated: true,
      created: created,
    );
  }

  /// The step ended: emit the exact figures once (the frozen prefill formula
  /// and the `(output + reasoning) / (ended − first delta)` decode), then the
  /// idle clear. A degenerate step (no delta, zero generated tokens, windows
  /// ≤ 0, the 1024-token prefill guard) emits no figure — only the idle clear
  /// that closes the marker the step's start opened, so the client never keeps
  /// the in-flight marker for a step that ended without a figure (spec #532
  /// D3: a session that is not running shows no chip).
  void _onStepEnded(_Session session, BridgeEvent event) {
    final step = session.step;
    if (step == null) return;
    session.step = null;
    final tokens = event.data['tokens'];
    final tokensMap = tokens is Map<String, Object?> ? tokens : const {};
    final input = (tokensMap['input'] as num?)?.toInt() ?? 0;
    final generated =
        ((tokensMap['output'] as num?)?.toInt() ?? 0) +
        ((tokensMap['reasoning'] as num?)?.toInt() ?? 0);
    final first = step.firstDelta;
    final windowStart = step.windowStart;
    // Prefill (frozen, issue #533 Task 0): fresh tokens over the logical
    // step start → first-delta window. `tokens.input` already excludes
    // `cache.read` — never subtract; the 1024-token guard nulls the
    // gap-dominated small-step figure.
    double? prefill;
    if (input >= _minPrefillTokens &&
        windowStart != null &&
        first != null &&
        first - windowStart > 0) {
      prefill = input * 1000 / (first - windowStart);
    }
    // Decode (exact): the generated tokens over the first-delta → end window.
    double? decode;
    if (first != null && generated > 0 && event.created - first > 0) {
      decode = generated * 1000 / (event.created - first);
    }
    if (prefill == null && decode == null) {
      // Degenerate step: no figure to state. Close the phase the step's start
      // opened (the in-flight marker) with the idle clear, so the chip hides
      // instead of keeping a phantom marker for a step that ended without a
      // figure (spec #532 D3).
      _emitFrame(
        session,
        phase: 'idle',
        prefill: null,
        decode: null,
        estimated: false,
        created: event.created,
      );
      return;
    }
    _emitFrame(
      session,
      phase: decode != null ? 'decode' : 'prefill',
      prefill: prefill,
      decode: decode,
      estimated: false,
      created: event.created,
    );
    // The phase goes back to idle with nulls: the chip clears at step end
    // (spec #532 D4 — "at step.ended the chip clears, exactly like today's
    // busy: false"). The exact figure still rides the stream (it replaces the
    // last estimate there), but the idle frame right behind it is what the
    // client renders last — the figure is stated, not held.
    _emitFrame(
      session,
      phase: 'idle',
      prefill: null,
      decode: null,
      estimated: false,
      created: event.created,
    );
  }

  void _emitFrame(
    _Session session, {
    required String phase,
    required double? prefill,
    required double? decode,
    required bool estimated,
    required int created,
  }) {
    session.lastPhase = phase;
    session.lastEmitCreated = created;
    _emit(
      bridgeEvent(
        type: BridgeEventType.stepSpeed,
        data: {
          'sessionID': session.sessionID,
          'phase': phase,
          'prefill': prefill,
          'decode': decode,
          'estimated': estimated,
          'messageID': session.step?.messageID ?? session.lastMessageID,
        },
        created: created,
      ),
    );
  }

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }
}

/// One session's speed state: the in-flight step (if any) and the throttle
/// state of the last emit (the ~400 ms cap is per session — the emits are
/// session-scoped).
class _Session {
  _Session(this.sessionID);

  final String sessionID;
  _Step? step;

  /// The `created` of the last emitted frame (the throttle's clock — the
  /// event timeline, not the wall clock).
  int? lastEmitCreated;

  /// The phase of the last emit, so a phase change is never throttled.
  String? lastPhase;

  /// The last step's message id, so the idle clear after a terminal still
  /// names the message the figures belonged to.
  String? lastMessageID;
}

/// The in-flight model step: the prefill window's logical start
/// (`step.started.data.started`), the decode anchor (the first delta's
/// `created`), and the chunk count for the live estimate.
class _Step {
  _Step({this.messageID, this.windowStart});

  final String? messageID;
  final int? windowStart;
  int? firstDelta;
  int chunks = 0;
}
