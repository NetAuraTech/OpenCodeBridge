// The session's live event handling (issue #468): a part of the
// `live_session.dart` library — the `LiveSession` notifier of the structured
// view, the per-view autoDispose provider of the v1.0.0 Riverpod adoption,
// ADR-0011 / #447. The private extension below carries the SSE dispatch (§8)
// and routes each event's DECODED facts to the [EventWindow] (issue #712):
// the window owns the incremental mutations (the streamed parts, the tool
// cards, the compaction, the per-step stats) and the coalesced flush's
// buffers; this part decodes the payloads, guards the session and the
// disposal, and drives the flush timer and the scroll compensation.
//
// The window's reseed (the incremental vs the authoritative flavor — the
// former `_reseedMaps` / `_reseedAll`) lives in event_window.dart as a
// [WindowReseed]; this part never re-indexes the live maps itself.
//
// No state is declared here: every field is declared in the `LiveSession`
// class (the same library, through this part).

part of 'live_session.dart';

/// The session's live event handling (§8): the SSE dispatch and the routing
// of each event's decoded facts to the [EventWindow]. No state is declared
// here — every field lives in the [LiveSession] class (the same library).
extension _LiveSessionEvents on LiveSession {
  /// Routes the live events of this session (§8).
  void _onEvent(BridgeEvent event) {
    if (!_alive) return;
    if (!_forSession(event)) return;
    switch (event.type) {
      case OpencodeEventType.sessionExecutionStarted:
        _applyTurnFacts(const (
          active: true,
          tick: true,
          poll: true,
          live: true,
        ));
        _normalize();
        break;
      case OpencodeEventType.sessionExecutionSucceeded:
      case OpencodeEventType.sessionExecutionFailed:
      case OpencodeEventType.sessionExecutionInterrupted:
      case BridgeEventType.turnCancelled:
        _applyTurnFacts(const (
          active: false,
          tick: false,
          poll: false,
          live: false,
        ));
        _normalize();
        break;
      case OpencodeEventType.sessionUsageUpdated:
        _applyUsage(event.data);
        break;
      case OpencodeEventType.sessionStepStarted:
        _applyStepStarted(event.data);
        break;
      case OpencodeEventType.sessionStepStreamed:
        _applyStepStreamed(event);
        break;
      case OpencodeEventType.sessionStepEnded:
        _applyStepEnded(event);
        break;
      case BridgeEventType.stepSpeed:
        _applyStepSpeed(event.data);
        break;
      case OpencodeEventType.sessionCompactionDelta:
        _applyCompactionDelta(event.data);
        break;
      case OpencodeEventType.sessionCompactionEnded:
        _applyCompactionEnded(event.data);
        break;
      case OpencodeEventType.sessionTextStarted:
        _applyPartStarted(event.data, reasoning: false);
        break;
      case OpencodeEventType.sessionReasoningStarted:
        _applyPartStarted(event.data, reasoning: true);
        break;
      case OpencodeEventType.sessionTextDelta:
        _applyPartDelta(event.data, reasoning: false);
        break;
      case OpencodeEventType.sessionReasoningDelta:
        _applyPartDelta(event.data, reasoning: true);
        break;
      case OpencodeEventType.sessionToolInputStarted:
        _applyToolInputStarted(event.data);
        break;
      case OpencodeEventType.sessionToolInputEnded:
        _applyToolInputEnded(event.data);
        break;
      case OpencodeEventType.sessionToolCalled:
        _applyToolCalled(event.data);
        break;
      case OpencodeEventType.sessionToolSuccess:
        _applyToolSuccess(event.data);
        break;
      case OpencodeEventType.sessionToolFailed:
        _applyToolFailed(event.data);
        break;
      case OpencodeEventType.permissionAsked:
      case OpencodeEventType.permissionReplied:
        _refreshPermissions();
        break;
      case OpencodeEventType.formCreated:
      case OpencodeEventType.formReplied:
      case OpencodeEventType.formCancelled:
        _refreshQuestions();
        break;
    }
  }

  /// True when [event] belongs to this session.
  bool _forSession(BridgeEvent event) => event.sessionId == id;

  /// A `step.speed` payload moves the header's prefill/decode throughput
  /// (issues #415, #534): the chip alone listens to [_speed], so this never
  /// rebuilds the panel. The frame is session-scoped — it is applied only
  /// after the [_forSession] guard, so a session only ever applies frames
  /// addressed to it (the old global-feed leak, issue #534) — and carries
  /// the phase explicitly.
  ///
  /// Exact beats estimate (issue #534): within a phase, a late estimate frame
  /// never flickers the chip back to the estimate. The guard is defensive —
  /// the production feed emits estimates only while the step is in flight, and
  /// its end-of-step exact figure is followed by the idle clear that hides the
  /// chip (spec #532 D4), so the exact figure is stated on the stream, not
  /// held on the chip. The widget test pins the rule in isolation (an exact
  /// frame, then a late estimate).
  void _applyStepSpeed(Map<String, Object?> data) {
    if (!_alive) return;
    final phase = data['phase'] is String ? data['phase'] as String : 'idle';
    final prefill = (data['prefill'] as num?)?.toDouble();
    final decode = (data['decode'] as num?)?.toDouble();
    final estimated = data['estimated'] is bool
        ? data['estimated'] as bool
        : false;
    final current = _speed.value;
    if (estimated && !current.estimated && current.phase == phase) return;
    final next = (
      phase: phase,
      prefill: prefill,
      decode: decode,
      estimated: estimated,
    );
    if (next == current) return;
    _speed.value = next;
  }

  /// A durable-seq gap for this session: re-fetch the service's state. A
  /// gap is what the stream reports when events were missed across a
  /// reconnect (issue #779), so the successful re-fetch replays any queued
  /// prompts (see [_normalize]).
  void _onGap(SessionGap gap) {
    if (gap.aggregateID == id) {
      _replayPendingAfterGap = true;
      _normalize();
    }
  }

  /// A successful SSE reconnect (issue #797), distinct from a durable-seq
  /// gap: resync authoritatively even if no further event arrives. If a
  /// normalize or the initial load is in flight, queue the resync instead of
  /// duplicating work; the in-flight work's completion runs it once.
  void _onReconnected(void _) {
    if (!_alive) return;
    _replayPendingAfterGap = true;
    if (_loading || _normalizing) {
      _resyncQueued = true;
      return;
    }
    unawaited(_normalize());
  }

  /// The in-flight assistant message id from a `session.*` payload.
  String? _messageId(Map<String, Object?> data) =>
      data['assistantMessageID'] is String
      ? data['assistantMessageID'] as String
      : null;

  /// A part starts: from the next delta on, the streamed content is a new part.
  void _applyPartStarted(Map<String, Object?> data, {required bool reasoning}) {
    final id = _messageId(data);
    if (id == null || !_alive) return;
    _window.applyPartStarted(id, reasoning: reasoning);
  }

  /// A streamed token: buffered with the part-boundary newline, applied at the
  /// next coalesced flush.
  void _applyPartDelta(Map<String, Object?> data, {required bool reasoning}) {
    final id = _messageId(data);
    final delta = data['delta'] is String ? data['delta'] as String : null;
    if (id == null || delta == null || !_alive) return;
    _window.bufferPartDelta(id, delta, reasoning: reasoning);
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flush != null) return;
    _flush = Timer(LiveSession._flushPeriod, _flushPending);
  }

  /// Applies every buffered token to its in-flight message in one rebuild.
  void _flushPending() {
    _flush = null;
    if (!_window.hasPendingDeltas) return;
    if (!_alive) {
      _window.dropStreamed();
      return;
    }
    final oldScroll = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    final oldMax = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    _window.applyPendingDeltas();
    _notify();
    _compensateGrow(oldScroll, oldMax);
    // Behavior change #3: growth at the newest end while the reader is at the
    // newest end evicts the loaded older pages down to the window bound.
    if (_atBottom) _window.evict();
  }

  /// A streamed token of the compaction summary.
  void _applyCompactionDelta(Map<String, Object?> data) {
    final text = data['text'] is String ? data['text'] as String : null;
    if (text == null || !_alive) return;
    _window.bufferCompactionDelta(text);
    _scheduleFlush();
  }

  /// The compaction finished: the payload carries the full summary.
  void _applyCompactionEnded(Map<String, Object?> data) {
    final text = data['text'] is String ? data['text'] as String : null;
    if (!_alive) return;
    _window.applyCompactionEnded(text);
  }

  /// A tool card appears (created at `session.tool.input.started`).
  void _applyToolInputStarted(Map<String, Object?> data) {
    final ref = _toolRef(data);
    final name = data['name'] is String ? data['name'] as String : '';
    if (ref == null || !_alive) return;
    _window.applyToolInputStarted(ref, name);
  }

  /// The tool's final input.
  void _applyToolInputEnded(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null) return;
    final text = data['text'];
    if (text is! String) return;
    Object? input;
    try {
      input = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (!_alive) return;
    _window.applyToolInput(ref, input);
  }

  /// The tool call's input object (from `session.tool.called`).
  void _applyToolCalled(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null || !_alive) return;
    final input = data['input'];
    _window.applyToolCalled(ref, input: input);
  }

  /// The tool finished.
  void _applyToolSuccess(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null || !_alive) return;
    final state = toolStateFacts(data);
    _window.applyToolSuccess(ref, patch: state.patch, answers: state.answers);
  }

  /// The tool failed.
  void _applyToolFailed(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null || !_alive) return;
    final error = data['error'] is String ? data['error'] as String : null;
    _window.applyToolFailed(ref, error);
  }

  /// The session's cumulative usage (the live cost bar), from the payload.
  void _applyUsage(Map<String, Object?> data) {
    final detail = _detail;
    if (detail == null) return;
    final cost = (data['cost'] as num?)?.toDouble() ?? detail.cost;
    final tokens = eventTokens(data) ?? detail.tokens;
    if (!_alive) return;
    _detail = detail.withUsage(cost: cost, tokens: tokens);
    _notify();
  }

  /// The step began (issue #122).
  void _applyStepStarted(Map<String, Object?> data) {
    final id = _messageId(data);
    if (id == null || !_alive) return;
    final started = (data['started'] as num?)?.toInt();
    if (started == null) return;
    _window.applyStepStarted(id, started);
  }

  /// The step's first streamed token (issue #122).
  void _applyStepStreamed(BridgeEvent event) {
    final id = _messageId(event.data);
    if (id == null || !_alive) return;
    _window.applyStepStreamed(id, event.created);
  }

  /// The step finished (issue #122).
  void _applyStepEnded(BridgeEvent event) {
    final id = _messageId(event.data);
    if (id == null || !_alive) return;
    final facts = stepFacts(event.data);
    _window.applyStepEnded(
      id,
      event.created,
      outputTokens: facts.outputTokens,
      reasoningTokens: facts.reasoningTokens,
      contextTokens: facts.contextTokens,
    );
  }

  /// The in-flight tool part of a `session.tool.*` payload.
  ToolRef? _toolRef(Map<String, Object?> data) {
    final messageId = _messageId(data);
    final toolId = data['id'] is String ? data['id'] as String : null;
    if (messageId == null || toolId == null) return null;
    return (messageId: messageId, toolId: toolId);
  }
}
