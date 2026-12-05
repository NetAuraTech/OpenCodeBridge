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
///   seconds later and must not anchor); subsequent deltas feed the live
///   estimate, emitted guarded (≥3 chunks, >200 ms window) and throttled
///   (~400 ms; phase changes are never throttled). The estimate converts the
///   deltas' **text length** to tokens at [_charsPerToken] — a delta event
///   carries a text chunk, not one token (opencode batches ~4–9 tokens per
///   event; counting events read 5–9× low, issue #552).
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
///   (spec #532 D3: a session that is not running shows no chip). A step that
///   **does** state a figure holds it for [_figureHold] before the idle
///   clear: `execution.succeeded` lands 0–5 ms after `step.ended`, so an
///   immediate clear made the figures unrenderable (issue #552 — the client
///   paints the last frame of the burst, the idle one). The hold is cancelled
///   by the session's next `step.started` (the marker replaces the figures),
///   by `session.deleted`, and by [close]; terminal `session.execution.*`
///   events deliberately do **not** cut it short.
/// - A terminal `session.execution.*` clears the session's speed state (an
///   idle frame if a step was still in flight).
class StepSpeedFeed implements EventConnection {
  StepSpeedFeed({
    required void Function(String rawPayload) emit,
    Duration? figureHold,
  }) : _figureHold = figureHold ?? _defaultFigureHold {
    _emit = emit;
  }

  /// How often the live decode estimate is re-emitted (phase changes, the
  /// end-of-step figures, and resets are never throttled).
  static const int _minEmitGapMs = 400;

  /// The live estimate's guards: at least this many chunks over a window of
  /// more than this many ms, to avoid a wild first figure.
  static const int _minEstimateChunks = 3;
  static const int _minEstimateWindowMs = 200;

  /// The live estimate's chars-per-token ratio (issue #552): a delta event's
  /// `data.delta` is a **text chunk** — opencode batches several tokens into
  /// one event (5–9 measured on the task-0 captures; counting events read
  /// that low). Calibrated on the captured text steps (2.3–4.4 chars/token,
  /// prose steps 3.6–4.1): 4.0 lands the estimate within −8% to +10% of the
  /// exact end-of-step figure on the text-dominated captures. Tool-call
  /// steps read lower — their tool-input tokens are never delta-streamed —
  /// but the estimate is emitted during the text phase, where chars
  /// accumulate at the server's generation rate, so it stays in the right
  /// order of magnitude (−15% on the captured tool step).
  static const double _charsPerToken = 4.0;

  /// How long the exact end-of-step figures stay on the chip before the idle
  /// clear (issue #552). Live traffic measures 0.2–6 s between `step.ended`
  /// and the next `step.started` (the tool-call gaps): 5 s covers most, and
  /// the next step's marker cancels the rest. Amends spec #532 D4's immediate
  /// clear — without a visible window the figures never render.
  static const Duration _defaultFigureHold = Duration(seconds: 5);

  final Duration _figureHold;

  /// The pending figure holds (per session): the wall-clock timer that clears
  /// the chip [_figureHold] after the exact figures went out.
  final Map<String, Timer> _holdTimers = {};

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
        // The session's next step supersedes any held figure: cancel its
        // pending idle clear (it would otherwise wipe the new marker) and
        // open the step.
        _holdTimers.remove(session.sessionID)?.cancel();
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
        _onDelta(session, event.created, event.data['delta']);
      case OpencodeEventType.sessionStepEnded:
        _onStepEnded(session, event);
      case OpencodeEventType.sessionExecutionSucceeded:
      case OpencodeEventType.sessionExecutionFailed:
      case OpencodeEventType.sessionExecutionInterrupted:
        // The turn ended: clear the session's speed state. A step still in
        // flight reports the idle clear; a settled step's figures hold for
        // the display window (issue #552 — these events land 0–5 ms after
        // `step.ended` and must not cut the hold short), so nothing is
        // emitted here.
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
        // map would otherwise grow with every session the bridge ever sees)
        // and any figure hold it still has pending.
        _holdTimers.remove(sessionID)?.cancel();
        _sessions.remove(sessionID);
        break;
      default:
        // `session.step.streamed` (a mid-stream message-state transition,
        // tokens null — verified: it must not anchor timing) and every other
        // event: ignored.
        break;
    }
  }

  /// One delta of the session's in-flight step: count the chunk and its text
  /// length, anchor the window on the first delta, and emit the live estimate
  /// when its guards (≥3 chunks, >200 ms window) and throttle (~400 ms; phase
  /// changes are never throttled) pass. The estimate converts the accumulated
  /// delta **characters** to tokens at [_charsPerToken] — the events themselves
  /// batch several tokens each (issue #552), so counting them read 5–9× low.
  void _onDelta(_Session session, int created, Object? deltaText) {
    final step = session.step;
    if (step == null) return;
    step.chunks++;
    if (deltaText is String) step.chars += deltaText.length;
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
      decode: (step.chars / _charsPerToken) * 1000 / window,
      estimated: true,
      created: created,
    );
  }

  /// The step ended: emit the exact figures once (the frozen prefill formula
  /// and the `(output + reasoning) / (ended − first delta)` decode), then hold
  /// them for [_figureHold] before the idle clear (issue #552 — an immediate
  /// clear raced `execution.succeeded`, 0–5 ms behind, and the figures never
  /// rendered). A degenerate step (no delta, zero generated tokens, windows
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
    // The figures hold for [_figureHold], then the idle clear goes out
    // (spec #532 D4 as amended by issue #552 — "at step.ended the chip
    // clears" made the figures unrenderable: `execution.succeeded` lands
    // 0–5 ms behind `step.ended`, and the client paints the burst's last
    // frame). The next `step.started`, `session.deleted`, and [close]
    // cancel the hold; terminal `execution.*` events do not.
    _holdTimers.remove(session.sessionID)?.cancel();
    _holdTimers[session.sessionID] = Timer(_figureHold, () {
      _holdTimers.remove(session.sessionID);
      // The wall clock: the hold is a display window, not an event-timeline
      // gap (the two share the ms-epoch scale, so the throttle clock stays
      // coherent).
      _emitFrame(
        session,
        phase: 'idle',
        prefill: null,
        decode: null,
        estimated: false,
        created: DateTime.now().millisecondsSinceEpoch,
      );
    });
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
    for (final timer in _holdTimers.values) {
      timer.cancel();
    }
    _holdTimers.clear();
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
/// `created`), and the chunk/character counts for the live estimate.
class _Step {
  _Step({this.messageID, this.windowStart});

  final String? messageID;
  final int? windowStart;
  int? firstDelta;
  int chunks = 0;

  /// The deltas' accumulated text length (the estimate's token source —
  /// issue #552: a delta event batches several tokens, its text does not).
  int chars = 0;
}
