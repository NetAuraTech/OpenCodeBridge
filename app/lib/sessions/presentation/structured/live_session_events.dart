// The session's live event handling (issue #468): a part of the
// `live_session.dart` library — the `LiveSession` notifier of the structured
// view, the per-view autoDispose provider of the v1.0.0 Riverpod adoption,
// ADR-0011 / #447. The private extension below carries the SSE dispatch (§8)
// and the INCREMENTAL window updates it drives — the in-flight message parts
// (the streamed text / reasoning tokens, the part-boundary newlines, the
// coalesced flush), the in-flight tool-card updates and the in-place replace
// path, the compaction streaming, the per-step stats, and the usage re-read.
//
// Every window change here is incremental: it reseeds through `_reseedMaps`
// (the id→index and tool→index maps only). The compaction marker is
// re-derived, and the part-boundary buffers are cleared, only on an
// authoritative read — `_reseedAll`. The spec for both flavors is the
// window-reseed block in live_session.dart; the authoritative reads (the
// turn install, the normalize, the older pages) live in
// live_session_turn.dart.
//
// No state is declared here: every field is declared in the `LiveSession`
// class (the same library, through this part).

part of 'live_session.dart';

/// The session's live event handling (§8): the SSE dispatch and the
/// INCREMENTAL window updates it drives. Every window change here reseeds
/// through `_reseedMaps` — the compaction marker and the part-boundary
/// buffers are left alone (the spec: the window-reseed block in
/// live_session.dart). No state is declared here — every field lives in the
/// [LiveSession] class (the same library).
extension _LiveSessionEvents on LiveSession {
  /// Routes the live events of this session (§8).
  void _onEvent(BridgeEvent event) {
    if (!_alive) return;
    // Bridge-native, not per-session: the local llama.cpp server's throughput.
    // The per-session replacement is `step.speed` (issue #534), applied under
    // the `_forSession` guard below; the old path stays until T3 (#535)
    // removes it.
    if (event.type == BridgeEventType.llamaSpeed) {
      _applySpeed(event.data);
      return;
    }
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
  /// addressed to it (the old `llama.speed` leak, issue #534) — and carries
  /// the phase explicitly.
  ///
  /// Exact beats estimate (issue #534): the exact end-of-step figure sticks
  /// until the next phase change or idle, so a late estimate frame within the
  /// same phase does not flicker the chip back to the estimate.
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

  /// A `llama.speed` payload moves the header's prefill/decode throughput
  /// (issue #415): the chip alone listens to [_speed], so this never rebuilds
  /// the panel. A no-op read leaves the notifier untouched.
  ///
  /// The legacy feed's payload carries no phase: derive it the way the chip
  /// used to (a decode figure wins; otherwise the prefill phase — whose zero
  /// or null prefill is the in-flight marker, which the phase-driven chip
  /// takes as a null speed; nothing at all is the idle clear). Dead code once
  /// T3 (#535) removes the old path; kept until then (issue #534).
  void _applySpeed(Map<String, Object?> data) {
    if (!_alive) return;
    final prefill = (data['prefill'] as num?)?.toDouble();
    final decode = (data['decode'] as num?)?.toDouble();
    final phase = decode != null && decode > 0
        ? 'decode'
        : prefill != null
        ? 'prefill'
        : 'idle';
    // The legacy feed signals the in-flight prefill marker with a zero
    // prefill; the phase-driven chip renders the marker with a null speed.
    final markerPrefill = prefill != null && prefill > 0 ? prefill : null;
    final current = _speed.value;
    if (phase == current.phase &&
        markerPrefill == current.prefill &&
        decode == current.decode) {
      return;
    }
    _speed.value = (
      phase: phase,
      prefill: markerPrefill,
      decode: decode,
      estimated: false,
    );
  }

  /// A durable-seq gap for this session: re-fetch the service's state.
  void _onGap(SessionGap gap) {
    if (gap.aggregateID == id) _normalize();
  }

  /// The in-flight assistant message id from a `session.*` payload.
  String? _messageId(Map<String, Object?> data) =>
      data['assistantMessageID'] is String
      ? data['assistantMessageID'] as String
      : null;

  /// The in-flight message at [id], appended to the history as an empty
  /// assistant message on first sight.
  int _ensureLiveMessage(String id) {
    final index = _liveMessages[id];
    if (index != null) return index;
    _messagesAppend(SessionMessage(id: id, role: 'assistant'));
    final created = messages.length - 1;
    _liveMessages[id] = created;
    return created;
  }

  /// Appends [message] to the window (the newest end). The window reseeds the
  /// live maps so the new index is tracked.
  void _messagesAppend(SessionMessage message) {
    // Appends ride the turn group (the newest end): the window's turn grows.
    _window.append(message, reseed: _reseedMaps);
  }

  /// Fills in the in-flight step [id]'s turn-stats fields (issue #122).
  void _setLiveStepStats(
    String id, {
    int? created,
    int? streamed,
    int? completed,
    int? outputTokens,
    int? reasoningTokens,
  }) {
    final index = _ensureLiveMessage(id);
    final message = messages[index];
    _setMessageAt(
      index,
      message.replaceLiveFields(
        created: created,
        streamed: streamed,
        completed: completed,
        outputTokens: outputTokens,
        reasoningTokens: reasoningTokens,
      ),
    );
  }

  /// A part starts: from the next delta on, the streamed content is a new part.
  void _applyPartStarted(Map<String, Object?> data, {required bool reasoning}) {
    final id = _messageId(data);
    if (id == null || !_alive) return;
    _ensureLiveMessage(id);
    final message = messages[_liveMessages[id]!];
    final stored = reasoning ? message.reasoning : message.text;
    final pending = (reasoning ? _pendingReasoning : _pendingDeltas)[id];
    (reasoning ? _needsSepReasoning : _needsSep)[id] =
        (stored != null && stored.isNotEmpty) ||
        (pending != null && pending.isNotEmpty);
    _notify();
  }

  /// Replaces the message at [index] (copy-on-write: the list may be
  /// unmodifiable, e.g. seeded from a `const` history in tests).
  void _setMessageAt(int index, SessionMessage message) {
    _window.replaceAt(index, message, reseed: _reseedMaps);
  }

  /// A streamed token: buffered with the part-boundary newline, applied at the
  /// next coalesced flush.
  void _applyPartDelta(Map<String, Object?> data, {required bool reasoning}) {
    final id = _messageId(data);
    final delta = data['delta'] is String ? data['delta'] as String : null;
    if (id == null || delta == null || !_alive) return;
    _ensureLiveMessage(id);
    final pending = (reasoning ? _pendingReasoning : _pendingDeltas)[id] ??=
        StringBuffer();
    if ((reasoning ? _needsSepReasoning : _needsSep).remove(id) == true) {
      pending.write('\n');
    }
    pending.write(delta);
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flush != null) return;
    _flush = Timer(LiveSession._flushPeriod, _flushPending);
  }

  /// Applies every buffered token to its in-flight message in one rebuild.
  void _flushPending() {
    _flush = null;
    if (_pendingDeltas.isEmpty && _pendingReasoning.isEmpty) return;
    if (!_alive) {
      _pendingDeltas.clear();
      _pendingReasoning.clear();
      return;
    }
    final oldScroll = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    final oldMax = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    for (final entry in _pendingDeltas.entries) {
      final index = _liveMessages[entry.key];
      if (index == null) continue;
      final message = messages[index];
      _setMessageAt(
        index,
        message.replaceLiveFields(
          text: (message.text ?? '') + entry.value.toString(),
        ),
      );
    }
    for (final entry in _pendingReasoning.entries) {
      final index = _liveMessages[entry.key];
      if (index == null) continue;
      final message = messages[index];
      _setMessageAt(
        index,
        message.replaceLiveFields(
          reasoning: (message.reasoning ?? '') + entry.value.toString(),
        ),
      );
    }
    _pendingDeltas.clear();
    _pendingReasoning.clear();
    _notify();
    _compensateGrow(oldScroll, oldMax);
    // Behavior change #3: growth at the newest end while the reader is at the
    // newest end evicts the loaded older pages down to the window bound.
    if (_atBottom) _evictWindow();
  }

  /// Evicts the window from the oldest end (behavior change #3): only while the
  /// reader is at the newest end (the caller guards that), dropping whole
  /// loaded pages and restoring the cursor reversibly. The window reseeds the
  /// live maps so no stale index survives.
  void _evictWindow() {
    if (!_window.canEvict) return;
    _window.evict(reseed: _reseedMaps);
    // The eviction re-seeds the maps; notify so the (shrunk) list re-renders.
    if (_alive) _notify();
  }

  /// The session's compaction marker: the history's last compaction item, or a
  /// fresh marker appended on first sight.
  int _ensureCompactionMessage() {
    final index = _compactionIndex;
    if (index != null &&
        index < messages.length &&
        messages[index].role == 'compaction') {
      return index;
    }
    _messagesAppend(const SessionMessage(id: 'compaction', role: 'compaction'));
    _compactionIndex = messages.length - 1;
    return _compactionIndex!;
  }

  /// A streamed token of the compaction summary.
  void _applyCompactionDelta(Map<String, Object?> data) {
    final text = data['text'] is String ? data['text'] as String : null;
    if (text == null || !_alive) return;
    _compacting = true;
    _ensureCompactionMessage();
    (_pendingDeltas['compaction'] ??= StringBuffer()).write(text);
    _scheduleFlush();
  }

  /// The compaction finished: the payload carries the full summary.
  void _applyCompactionEnded(Map<String, Object?> data) {
    final text = data['text'] is String ? data['text'] as String : null;
    if (!_alive) return;
    _pendingDeltas.remove('compaction');
    _compacting = false;
    if (text != null) {
      final index = _ensureCompactionMessage();
      final message = messages[index];
      _setMessageAt(index, message.replaceLiveFields(text: text));
    }
    _notify();
  }

  /// A tool card appears (created at `session.tool.input.started`).
  void _applyToolInputStarted(Map<String, Object?> data) {
    final ref = _toolRef(data);
    final name = data['name'] is String ? data['name'] as String : '';
    if (ref == null || !_alive) return;
    _ensureToolCard(ref, name);
    _notify();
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
    _updateToolCard(ref, (tool) => _rebuildTool(tool, input: input));
    _notify();
  }

  /// The tool call's input object (from `session.tool.called`).
  void _applyToolCalled(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null || !_alive) return;
    final input = data['input'];
    _ensureToolCard(ref, '');
    if (input != null) {
      _updateToolCard(ref, (tool) => _rebuildTool(tool, input: input));
    }
    _notify();
  }

  /// The tool finished.
  void _applyToolSuccess(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null || !_alive) return;
    final state = toolStateFacts(data);
    _updateToolCard(
      ref,
      (tool) => _rebuildTool(
        tool,
        status: 'completed',
        patch:
            state.patch ??
            (tool.name == 'write' ? ToolCall.writePatch(tool.input) : null),
        answers: state.answers,
      ),
    );
    _notify();
  }

  /// The tool failed.
  void _applyToolFailed(Map<String, Object?> data) {
    final ref = _toolRef(data);
    if (ref == null || !_alive) return;
    final error = data['error'] is String ? data['error'] as String : null;
    _updateToolCard(
      ref,
      (tool) => _rebuildTool(tool, status: 'error', error: error),
    );
    _notify();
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
    _setLiveStepStats(id, created: started);
    _notify();
  }

  /// The step's first streamed token (issue #122).
  void _applyStepStreamed(BridgeEvent event) {
    final id = _messageId(event.data);
    if (id == null || !_alive) return;
    _setLiveStepStats(id, streamed: event.created);
    _notify();
  }

  /// The step finished (issue #122).
  void _applyStepEnded(BridgeEvent event) {
    final id = _messageId(event.data);
    if (id == null || !_alive) return;
    final facts = stepFacts(event.data);
    _setLiveStepStats(
      id,
      completed: event.created,
      outputTokens: facts.outputTokens,
      reasoningTokens: facts.reasoningTokens,
    );
    final context = facts.contextTokens;
    if (context != null) _contextUsed = context;
    _notify();
  }

  /// Seeds the context gauge from the history.
  void _seedContextUsed() {
    if (_contextUsed != null) return;
    final list = messages;
    for (var i = list.length - 1; i >= 0; i--) {
      final used = list[i].contextTokens;
      if (used != null) {
        _contextUsed = used;
        return;
      }
    }
  }

  /// The in-flight tool part of a `session.tool.*` payload.
  ToolRef? _toolRef(Map<String, Object?> data) {
    final messageId = _messageId(data);
    final toolId = data['id'] is String ? data['id'] as String : null;
    if (messageId == null || toolId == null) return null;
    return (messageId: messageId, toolId: toolId);
  }

  /// Appends a new in-flight tool card (created at `tool.input.started`).
  void _ensureToolCard(ToolRef ref, String name) {
    if (_liveTools.containsKey(ref)) return;
    final index = _ensureLiveMessage(ref.messageId);
    final message = messages[index];
    final tools = List<ToolCall>.of(message.tools)
      ..add(ToolCall(id: ref.toolId, name: name, status: 'running'));
    _setMessageAt(index, message.replaceLiveFields(tools: tools));
    _liveTools[ref] = tools.length - 1;
  }

  /// Applies [update] to the in-flight tool card [ref].
  void _updateToolCard(ToolRef ref, ToolCall Function(ToolCall tool) update) {
    final index = _liveMessages[ref.messageId];
    final toolIndex = _liveTools[ref];
    if (index == null || toolIndex == null) return;
    final message = messages[index];
    if (toolIndex >= message.tools.length) return;
    final tools = List<ToolCall>.of(message.tools);
    tools[toolIndex] = update(tools[toolIndex]);
    _setMessageAt(index, message.replaceLiveFields(tools: tools));
  }

  /// A [ToolCall] copy with the named fields replaced.
  ToolCall _rebuildTool(
    ToolCall tool, {
    String? name,
    String? status,
    Object? input,
    String? error,
    String? patch,
    List<List<String>>? answers,
  }) => ToolCall(
    id: tool.id,
    name: name ?? tool.name,
    status: status ?? tool.status,
    input: input ?? tool.input,
    error: error ?? tool.error,
    patch: patch ?? tool.patch,
    answers: answers ?? tool.answers,
  );
}
