// The structured view's event window (issue #712, spec #698 candidate 10):
// the bounded history window plus the live state the incremental event
// updates keep over it. Extracted from the `LiveSession` notifier's part
// files — which shared every private field, so the split bought no depth —
// into its own module with a small interface and its own test surface.
//
// The module owns everything the event stream mutates on the window: the
// [SlidingWindow] itself, the live maps the positional invariants live in
// (the assistant-message id → index map, the in-flight tool → tool-index
// map, the compaction marker's index), the part-boundary buffers (the
// streamed tokens' coalesced flush and the part-boundary newlines), the
// compaction in-flight flag, and the context gauge. The reseed — the
// contract the former part files documented in comments and handed to
// [SlidingWindow] as a callback — is a [WindowReseed] type here: an
// INCREMENTAL change re-indexes the maps only; an AUTHORITATIVE read
// re-indexes them, re-derives the compaction marker, and clears the
// transient part-boundary buffers.
//
// The module is pure window state: it knows nothing about the view, the
// provider, the turn timers, the scroll, or the event subscription. The
// live-state notifier (issue #468) owns an [EventWindow], routes the
// session's events to its apply methods (decoding the payloads and guarding
// the session and the disposal first), and reads [messages] /
// [liveMessageIds] / [compactionIndex] for the render facts. The render bump
// is the one port it takes ([onChanged]): the notifier's `_notify`, so an
// incremental update re-renders the panel exactly where the former code
// called `_notify`.
//
// The bounded-list contract (the eviction, the cursor chain, the bound) is
// [SlidingWindow]'s, untouched (sliding_window.dart and its own tests); this
// module builds the event-window contract on top of it. The pure
// turn-window derivations (row_projection.dart, turn_stats.dart,
// turn_active.dart) still consume the window's `messages` and never know
// this exists.

import 'package:opencodebridge/sessions/model/message.dart';

import 'sliding_window.dart';

/// How a window change reseeds the live maps — the two flavors the former
/// part files documented in comments (`_reseedMaps` vs `_reseedAll`) and
/// handed to [SlidingWindow] as a callback. The flavor is the change's, and
/// the [EventWindow] applies it: the caller never picks it.
enum WindowReseed {
  /// An INCREMENTAL change (an append, an in-place replace, an eviction of
  /// the oldest pages): re-index the id→index and tool→index maps only. The
  /// compaction marker is the newest end's state (never re-derived off a
  /// fresh read here) and the part-boundary buffers are per-message
  /// transient, so neither is touched.
  incremental,

  /// An AUTHORITATIVE read (a turn install, a prepended older page):
  /// re-index the id→index and tool→index maps, re-derive the compaction
  /// marker from the list, and clear the transient part-boundary buffers (a
  /// fresh read re-anchors both).
  authoritative,
}

/// The structured view's event window (issue #712): the bounded history
/// window plus the live state the incremental event updates keep over it.
///
/// Pure window state — it owns the [SlidingWindow], the live maps, the
/// part-boundary buffers, the compaction flag, and the context gauge, and it
/// applies the event stream's incremental updates to them. It knows nothing
/// about the view, the provider, the timers, or the scroll. The one port it
/// takes is [onChanged] (the notifier's render bump), invoked at exactly the
/// points the former event-handling code called `_notify`.
///
/// Every mutation reseeds through the [WindowReseed] flavor the change
/// implies: [append] / [replaceAt] / [evict] are incremental (the maps only);
/// [installTurn] / [prependPage] are authoritative (the maps, the compaction
/// marker, and the part-boundary buffers). The caller drives the flush
/// coalescing (the 48 ms timer and the scroll compensation are the view's):
/// [bufferPartDelta] / [bufferCompactionDelta] accumulate the tokens, and
/// [applyPendingDeltas] applies the burst in one pass when the flush fires.
class EventWindow {
  /// [onChanged] is the render bump the notifier watches: it is invoked at
  /// every point an incremental update re-renders the panel (the former
  /// `_notify` call sites), so the module and the view stay in lockstep
  /// without the module knowing the view exists. [limit] is the bounded
  /// window's bound (the [SlidingWindow]'s, defaulting to
  /// [structuredHistoryWindowLimit]; a test pins a smaller one).
  EventWindow({required void Function() onChanged, int? limit})
    // ignore: prefer_initializing_formals
    : _onChanged = onChanged,
      _window = SlidingWindow(limit: limit ?? structuredHistoryWindowLimit);

  final void Function() _onChanged;

  /// The bounded history window (behavior change #3): the newest N parsed
  /// messages plus what the reader is actively reading; the older tail is
  /// evicted reversibly through the cursor. The window owns the memory bound.
  final SlidingWindow _window;

  /// Assistant message id -> its index in the window's messages (re-derived
  /// after every list change, see [_reseed]).
  Map<String, int> _liveMessages = {};

  /// The index of the compaction marker in the window's messages (re-derived
  /// by an authoritative reseed).
  int? _compactionIndex;

  /// In-flight tool part -> its index in its message's tool list (re-derived
  /// by [_reseed]).
  Map<ToolRef, int> _liveTools = {};

  /// In-flight message id -> whether the next streamed text part must be
  /// joined with the part-boundary newline.
  final Map<String, bool> _needsSep = {};

  /// The same, for streamed reasoning parts.
  final Map<String, bool> _needsSepReasoning = {};

  /// Streamed text deltas waiting for the next coalesced flush, by message
  /// id.
  final Map<String, StringBuffer> _pendingDeltas = {};

  /// The same, for streamed reasoning deltas.
  final Map<String, StringBuffer> _pendingReasoning = {};

  /// True while the session's context compaction streams (from the first
  /// `session.compaction.delta` to its `session.compaction.ended`, or until
  /// an authoritative read re-anchors the history).
  bool _compacting = false;

  /// The tokens the last model call sent to the model (issue #122): seeded
  /// from the history, moved live by `session.step.ended`.
  int? _contextUsed;

  // ── The reads (the render facts and the flush driver's) ────────────────────

  /// The windowed history, oldest first (the derivations and the list read
  /// it).
  List<SessionMessage> get messages => _window.messages;

  /// The ids of the messages the live turn is streaming into (the row
  /// projections' live-message key set): the live map's keys.
  Set<String> get liveMessageIds => _liveMessages.keys.toSet();

  /// The index of the compaction marker in [messages], or `null` while there
  /// is none.
  int? get compactionIndex => _compactionIndex;

  /// True while the session's context compaction streams.
  bool get compacting => _compacting;

  /// The tokens the last model call sent to the model, or `null` until one is
  /// seeded or streamed.
  int? get contextUsed => _contextUsed;

  /// True when the whole history is loaded (no older page remains).
  bool get oldestLoaded => _window.oldestLoaded;

  /// The cursor to the next older page (the lazy-load continuation), or
  /// `null` at the oldest page.
  String? get oldestCursor => _window.oldestCursor;

  /// Whether there is a loaded (evictable) page at the oldest end.
  bool get canEvict => _window.canEvict;

  /// Whether any streamed token is buffered for the next coalesced flush.
  bool get hasPendingDeltas =>
      _pendingDeltas.isNotEmpty || _pendingReasoning.isNotEmpty;

  // ── The reseed: the positional invariants a change breaks ──────────────────

  /// Re-indexes the live maps against the (possibly repositioned) window, in
  /// the [WindowReseed] flavor the change implies. This is the one place a
  /// head shift (an eviction, a prepend, an install) is reconciled, so no
  /// stale index survives it.
  void _reseed(WindowReseed flavor) {
    final idx = reindexHistory(_window.messages);
    _liveMessages = idx.liveMessages;
    _liveTools = idx.liveTools;
    if (flavor == WindowReseed.authoritative) {
      _compactionIndex = idx.compactionIndex;
      _needsSep.clear();
      _needsSepReasoning.clear();
    }
  }

  // ── The authoritative reads (the turn install, the older pages) ────────────

  /// Installs an authoritative turn read (the initial load or a turn-boundary
  /// normalize): the window becomes the turn's pages and the loaded-page chain
  /// resets. A fresh authoritative read re-anchors the compaction marker and
  /// the part-boundary buffers, and ends any compaction that was streaming
  /// (the re-read is the service's authoritative word).
  void installTurn({
    required List<SessionMessage> turn,
    required String? turnNextCursor,
  }) {
    _window.applyTurn(
      turn: turn,
      turnNextCursor: turnNextCursor,
      reseed: () => _reseed(WindowReseed.authoritative),
    );
    _compacting = false;
  }

  /// Prepends one loaded older page (the lazy load): the page goes in front
  /// and [oldestCursor] advances to it. An authoritative read: the maps, the
  /// compaction marker, and the part-boundary buffers re-anchor with it.
  void prependPage({required Page page}) {
    _window.prependPage(
      page: page,
      reseed: () => _reseed(WindowReseed.authoritative),
    );
  }

  /// Drops the streamed leftovers (the coalesced-flush buffers) an
  /// authoritative read replaces: the caller cancels its flush timer first,
  /// then drops the buffers so a fresh read re-anchors both.
  void dropStreamed() {
    _pendingDeltas.clear();
    _pendingReasoning.clear();
  }

  // ── The incremental mutations (the maps only) ──────────────────────────────

  /// Appends [message] to the window (the newest end): the streamed in-flight
  /// message, the locally-appended prompt, and the live compaction marker all
  /// land here. The window reseeds the live maps so the new index is tracked.
  void append(SessionMessage message) {
    _window.append(message, reseed: () => _reseed(WindowReseed.incremental));
  }

  /// Replaces the message at the global [index] of [messages] in place
  /// (copy-on-write: the underlying page is replaced by a copy, so a
  /// const/immutable seed stays legal). An in-place replace shifts no other
  /// position; the window reseeds the live maps.
  void replaceAt(int index, SessionMessage message) {
    _window.replaceAt(
      index,
      message,
      reseed: () => _reseed(WindowReseed.incremental),
    );
  }

  /// Evicts the window from the oldest end (behavior change #3): drops whole
  /// loaded pages down to the bound, restoring the cursor reversibly. Does
  /// nothing when there is no loaded page to drop (the turn group is kept
  /// whole); reseed + notify only when something actually dropped.
  void evict() {
    if (!_window.canEvict) return;
    _window.evict(reseed: () => _reseed(WindowReseed.incremental));
    _onChanged();
  }

  /// The in-flight assistant message at [id], appended to the history as an
  /// empty assistant message on first sight; returns its index.
  int _ensureLiveMessage(String id) {
    final index = _liveMessages[id];
    if (index != null) return index;
    append(SessionMessage(id: id, role: 'assistant'));
    final created = _window.messages.length - 1;
    _liveMessages[id] = created;
    return created;
  }

  /// Syncs the live-only fields (`retry`, `error`) of the in-flight messages
  /// to [fresh] (the retry poll's read, issue #156). Returns `true` when any
  /// in-flight message changed.
  bool syncLiveRetryState(List<SessionMessage> fresh) {
    var changed = false;
    for (var i = 0; i < fresh.length; i++) {
      final message = fresh[i];
      final id = message.id;
      if (id == null) continue;
      final index = _liveMessages[id];
      if (index == null || index >= _window.messages.length) continue;
      final current = _window.messages[index];
      if (current.retry == message.retry && current.error == message.error) {
        continue;
      }
      replaceAt(
        index,
        current.replaceLiveFields(retry: message.retry, error: message.error),
      );
      changed = true;
    }
    return changed;
  }

  // ── The coalesced flush (the buffers; the caller drives the timer) ─────────

  /// Applies every buffered token to its in-flight message in one pass (the
  /// coalesced flush): the burst lands as one set of in-place replaces, then
  /// the buffers clear. The caller notifies, compensates the scroll, and
  /// evicts after this returns.
  void applyPendingDeltas() {
    for (final entry in _pendingDeltas.entries) {
      final index = _liveMessages[entry.key];
      if (index == null) continue;
      final message = _window.messages[index];
      replaceAt(
        index,
        message.replaceLiveFields(
          text: (message.text ?? '') + entry.value.toString(),
        ),
      );
    }
    for (final entry in _pendingReasoning.entries) {
      final index = _liveMessages[entry.key];
      if (index == null) continue;
      final message = _window.messages[index];
      replaceAt(
        index,
        message.replaceLiveFields(
          reasoning: (message.reasoning ?? '') + entry.value.toString(),
        ),
      );
    }
    _pendingDeltas.clear();
    _pendingReasoning.clear();
  }

  // ── The incremental event updates (the window mutations) ───────────────────
  //
  // Each method applies one event's decoded facts to the window. The caller
  // (the notifier's event dispatch) has already decoded the payload, matched
  // the session, and guarded the disposal — these assume valid, live facts.
  // The methods that re-render call [_onChanged]; the coalesced ones (the
  // delta buffers) do not (the flush notifies when it applies the burst).

  /// A part starts: from the next delta on, the streamed content is a new
  /// part, so the part-boundary newline is armed when the part has prior
  /// content or a buffered delta.
  void applyPartStarted(String id, {required bool reasoning}) {
    _ensureLiveMessage(id);
    final message = _window.messages[_liveMessages[id]!];
    final stored = reasoning ? message.reasoning : message.text;
    final pending = (reasoning ? _pendingReasoning : _pendingDeltas)[id];
    (reasoning ? _needsSepReasoning : _needsSep)[id] =
        (stored != null && stored.isNotEmpty) ||
        (pending != null && pending.isNotEmpty);
    _onChanged();
  }

  /// A streamed token: buffered with the part-boundary newline, applied at the
  /// next coalesced flush (the caller schedules the flush). No render bump
  /// here — the flush notifies when it applies the burst.
  void bufferPartDelta(String id, String delta, {required bool reasoning}) {
    _ensureLiveMessage(id);
    final pending = (reasoning ? _pendingReasoning : _pendingDeltas)[id] ??=
        StringBuffer();
    if ((reasoning ? _needsSepReasoning : _needsSep).remove(id) == true) {
      pending.write('\n');
    }
    pending.write(delta);
  }

  /// A streamed token of the compaction summary: arms the compaction flag,
  /// ensures the marker, and buffers the token (the caller schedules the
  /// flush). No render bump here.
  void bufferCompactionDelta(String text) {
    _compacting = true;
    _ensureCompactionMessage();
    (_pendingDeltas['compaction'] ??= StringBuffer()).write(text);
  }

  /// The compaction finished: the payload carries the full summary, which
  /// settles the marker (the buffered compaction deltas are dropped).
  void applyCompactionEnded(String? text) {
    _pendingDeltas.remove('compaction');
    _compacting = false;
    if (text != null) {
      final index = _ensureCompactionMessage();
      final message = _window.messages[index];
      replaceAt(index, message.replaceLiveFields(text: text));
    }
    _onChanged();
  }

  /// The session's compaction marker: the history's last compaction item, or
  /// a fresh marker appended on first sight.
  int _ensureCompactionMessage() {
    final index = _compactionIndex;
    if (index != null &&
        index < _window.messages.length &&
        _window.messages[index].role == 'compaction') {
      return index;
    }
    append(const SessionMessage(id: 'compaction', role: 'compaction'));
    _compactionIndex = _window.messages.length - 1;
    return _compactionIndex!;
  }

  /// A tool card appears (created at `session.tool.input.started`).
  void applyToolInputStarted(ToolRef ref, String name) {
    _ensureToolCard(ref, name);
    _onChanged();
  }

  /// The tool's final input (decoded from the `session.tool.input.ended`
  /// payload).
  void applyToolInput(ToolRef ref, Object? input) {
    _updateToolCard(ref, (tool) => _rebuildTool(tool, input: input));
    _onChanged();
  }

  /// The tool call's input object (from `session.tool.called`): the card is
  /// ensured (created empty if new) and the input recorded when present.
  void applyToolCalled(ToolRef ref, {Object? input}) {
    _ensureToolCard(ref, '');
    if (input != null) {
      _updateToolCard(ref, (tool) => _rebuildTool(tool, input: input));
    }
    _onChanged();
  }

  /// The tool finished (from `session.tool.success`): the card settles on the
  /// state the event carries (the patch, the answers), with the write tool's
  /// synthesized diff as the patch fallback.
  void applyToolSuccess(
    ToolRef ref, {
    required String? patch,
    required List<List<String>>? answers,
  }) {
    _updateToolCard(
      ref,
      (tool) => _rebuildTool(
        tool,
        status: 'completed',
        patch:
            patch ??
            (tool.name == 'write' ? ToolCall.writePatch(tool.input) : null),
        answers: answers,
      ),
    );
    _onChanged();
  }

  /// The tool failed (from `session.tool.failed`).
  void applyToolFailed(ToolRef ref, String? error) {
    _updateToolCard(
      ref,
      (tool) => _rebuildTool(tool, status: 'error', error: error),
    );
    _onChanged();
  }

  /// Appends a new in-flight tool card (created at `tool.input.started`).
  void _ensureToolCard(ToolRef ref, String name) {
    if (_liveTools.containsKey(ref)) return;
    final index = _ensureLiveMessage(ref.messageId);
    final message = _window.messages[index];
    final tools = List<ToolCall>.of(message.tools)
      ..add(ToolCall(id: ref.toolId, name: name, status: 'running'));
    replaceAt(index, message.replaceLiveFields(tools: tools));
    _liveTools[ref] = tools.length - 1;
  }

  /// Applies [update] to the in-flight tool card [ref].
  void _updateToolCard(ToolRef ref, ToolCall Function(ToolCall tool) update) {
    final index = _liveMessages[ref.messageId];
    final toolIndex = _liveTools[ref];
    if (index == null || toolIndex == null) return;
    final message = _window.messages[index];
    if (toolIndex >= message.tools.length) return;
    final tools = List<ToolCall>.of(message.tools);
    tools[toolIndex] = update(tools[toolIndex]);
    replaceAt(index, message.replaceLiveFields(tools: tools));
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

  /// The step began (issue #122): records its `created` timestamp.
  void applyStepStarted(String id, int started) {
    _setLiveStepStats(id, created: started);
    _onChanged();
  }

  /// The step's first streamed token (issue #122): records its `streamed`
  /// timestamp (the event's `created`).
  void applyStepStreamed(String id, int streamed) {
    _setLiveStepStats(id, streamed: streamed);
    _onChanged();
  }

  /// The step finished (issue #122): records its `completed` timestamp and
  /// billed tokens, and moves the context gauge to the call's total input when
  /// the payload carries one.
  void applyStepEnded(
    String id,
    int completed, {
    int? outputTokens,
    int? reasoningTokens,
    int? contextTokens,
  }) {
    _setLiveStepStats(
      id,
      completed: completed,
      outputTokens: outputTokens,
      reasoningTokens: reasoningTokens,
    );
    if (contextTokens != null) _contextUsed = contextTokens;
    _onChanged();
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
    final message = _window.messages[index];
    replaceAt(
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

  /// Seeds the context gauge from the history: the newest message that
  /// carries a context, when none has been seeded or streamed yet.
  void seedContextUsed() {
    if (_contextUsed != null) return;
    final list = _window.messages;
    for (var i = list.length - 1; i >= 0; i--) {
      final used = list[i].contextTokens;
      if (used != null) {
        _contextUsed = used;
        return;
      }
    }
  }
}
