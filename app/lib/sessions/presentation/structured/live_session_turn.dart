// The turn machinery and the authoritative reads of the session (issue
// #468): a part of the `live_session.dart` library — the `LiveSession`
// notifier of the structured view. The private extension below carries the
// turn's heartbeat and every AUTHORITATIVE read of the service's state: the
// bounded turn read and its install into the window, the turn's Active
// derivation (issue #284) and its two timers (the 200 ms turn tick, issue
// #122, and the 1 s retry-state poll, issue #156), the turn-boundary
// normalize (the re-fetch after a turn boundary or a durable gap), the lazy
// older-page load, and the permission / question list refreshes.
//
// Every history replacement here is an authoritative read and reseeds
// through `_reseedAll` (the compaction marker and the part-boundary buffers
// re-anchored with it — the spec for both flavors is the window-reseed block
// in live_session.dart), in contrast with the incremental event updates in
// live_session_events.dart, which reseed through `_reseedMaps` only.
//
// No state is declared here: every field is declared in the `LiveSession`
// class (the same library, through this part).

part of 'live_session.dart';

/// The turn's heartbeat (the 200 ms tick, the 1 s retry poll, the Active
/// derivation) and the session's AUTHORITATIVE reads (the turn install, the
/// normalize, the older pages, the list refreshes). Every history
/// replacement here reseeds through `_reseedAll` (the spec: the window-
/// reseed block in live_session.dart). No state is declared here — every
/// field lives in the [LiveSession] class (the same library).
extension _LiveSessionTurn on LiveSession {
  /// The bounded read of the session's current Turn (issue #124).
  Future<MessagePage> _loadTurn([String? sessionId]) => loadCurrentTurn(
    fetchPage: (cursor) {
      final client = _client;
      if (client == null) {
        return Future.value(const MessagePage(messages: [], nextCursor: null));
      }
      return client.getMessagesPage(
        sessionId ?? id,
        limit: LiveSession._turnPageLimit,
        cursor: cursor,
      );
    },
  );

  /// Installs an authoritative turn read into the window (issue #124): the
  /// bounded load and the normalize both replace the history with it and
  /// rearm the lazy older-page cursor from it. Bumps the history generation so
  /// an older page still in flight is recognized as stale. The window reseeds
  /// the live maps (the positional invariants) as part of the install.
  void _installTurn(MessagePage turn) {
    _historyGeneration++;
    _window.applyTurn(
      turn: turn.messages,
      turnNextCursor: turn.nextCursor,
      reseed: _reseedAll,
    );
  }

  /// Re-derives the turn's Active decision from a freshly-read state.
  void _reconcileTurnActive(SessionDetail detail) =>
      _applyTurnFacts(settleActive(_turnFacts, detail, messages));

  /// Installs the derived Active decision (issue #284): arms the timers and
  /// the live flag from the flags the pure rule produced.
  void _applyTurnFacts(TurnActiveFlags flags) {
    final changed = _turnFacts.active != flags.active;
    _turnFacts = flags;
    if (flags.tick) {
      _startTurnTick();
    } else {
      _stopTurnTick();
    }
    if (flags.poll) {
      _startRetryPoll();
    } else {
      _stopRetryPoll();
    }
    if (changed) _notify();
  }

  void _startTurnTick() {
    if (_turnTick != null) return;
    _turnTick = Timer.periodic(LiveSession._turnTickPeriod, (_) {
      if (_alive && this.turnActive) _notify();
    });
  }

  void _stopTurnTick() {
    _turnTick?.cancel();
    _turnTick = null;
  }

  void _startRetryPoll() {
    if (_retryPoll != null) return;
    _retryPoll = Timer.periodic(LiveSession._retryPollPeriod, (_) {
      if (_alive && this.turnActive) _pollRetry();
    });
  }

  void _stopRetryPoll() {
    _retryPoll?.cancel();
    _retryPoll = null;
  }

  /// One retry-state poll (issue #156): re-reads the turn's messages and syncs
  /// each in-flight message's `retry` / `error` to the service's value.
  Future<void> _pollRetry() async {
    final token = _sessionLoadToken;
    try {
      final page = await _loadTurn();
      if (!_alive || token != _sessionLoadToken) return;
      if (_syncLiveRetryState(page.messages)) _notify();
    } on SessionsRepositoryError {
      // Transient (e.g. the service restarted): the next poll retries.
    } catch (_) {
      // Same: a failed poll never breaks the view.
    }
  }

  /// Syncs the live-only fields (`retry`, `error`) of the in-flight messages
  /// to [fresh]. Returns `true` when any in-flight message changed.
  bool _syncLiveRetryState(List<SessionMessage> fresh) {
    var changed = false;
    for (var i = 0; i < fresh.length; i++) {
      final message = fresh[i];
      final id = message.id;
      if (id == null) continue;
      final index = _liveMessages[id];
      if (index == null || index >= messages.length) continue;
      final current = messages[index];
      if (current.retry == message.retry && current.error == message.error) {
        continue;
      }
      _setMessageAt(
        index,
        current.replaceLiveFields(retry: message.retry, error: message.error),
      );
      changed = true;
    }
    return changed;
  }

  /// The turn boundary just ended (or started): re-fetch the service's state.
  Future<void> _normalize() async {
    if (_normalizing) return;
    _normalizing = true;
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) {
      _normalizing = false;
      return;
    }
    try {
      final results = await Future.wait<Object?>([
        client.getDetail(sessionId),
        _loadTurn(sessionId),
        client.getPermissions(sessionId),
        client.getQuestions(sessionId),
      ]);
      if (!_alive || token != _sessionLoadToken) return;
      _flush?.cancel();
      _flush = null;
      _pendingDeltas.clear();
      _pendingReasoning.clear();
      _detail = results.first as SessionDetail;
      _installTurn(results[1] as MessagePage);
      _pending = results[2] as List<PermissionRequest>;
      _questions = results[3] as List<QuestionForm>;
      _compacting = false;
      _seedContextUsed();
      _reconcileTurnActive(results.first as SessionDetail);
      _notify();
      // A following reader sits on the anchor (offset 0), which is the new
      // newest message — nothing to re-settle.
    } on SessionsRepositoryError {
      // Transient (e.g. the service restarted): the next boundary re-fetches.
    } catch (_) {
      // Same: a normalize failure never breaks the view.
    } finally {
      if (token == _sessionLoadToken) _normalizing = false;
    }
  }

  /// The lazy load (issue #124): fetches the next older page and prepends it.
  Future<void> _loadOlder() async {
    final cursor = _window.oldestCursor;
    if (cursor == null || _loadingOlder) return;
    _loadingOlder = true;
    final generation = _historyGeneration;
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) {
      _loadingOlder = false;
      return;
    }
    try {
      final page = await client.getMessagesPage(
        sessionId,
        limit: LiveSession._turnPageLimit,
        cursor: cursor,
      );
      if (!_alive || token != _sessionLoadToken) return;
      // A normalize replaced the history while this page was in flight: its
      // cursor belongs to the old read — dropping the page keeps the history
      // and the cursor coherent (issue #124).
      if (generation != _historyGeneration) return;
      // A prepended page is an authoritative read: the window re-seeds the
      // maps AND re-derives the compaction marker and part-boundary buffers
      // (the loaded older pages may carry a fresh turn's content).
      _window.prependPage(
        page: Page(page.messages, page.nextCursor),
        reseed: _reseedAll,
      );
      _notify();
    } on SessionsRepositoryError {
      // Keep the history on screen; the next scroll retry.
    } catch (_) {
      // Same: a failed load never breaks the view.
    } finally {
      if (token == _sessionLoadToken) _loadingOlder = false;
    }
  }

  /// Re-fetches the pending permission requests (endpoint 8).
  Future<void> _refreshPermissions() async {
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) return;
    try {
      final pending = await client.getPermissions(sessionId);
      if (!_alive || token != _sessionLoadToken) return;
      _pending = pending;
      _notify();
    } on SessionsRepositoryError {
      // Keep the last pending list on screen.
    }
  }

  /// Re-fetches the pending question forms (issue #50).
  Future<void> _refreshQuestions() async {
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) return;
    try {
      final questions = await client.getQuestions(sessionId);
      if (!_alive || token != _sessionLoadToken) return;
      _questions = questions;
      _notify();
    } on SessionsRepositoryError {
      // Keep the last pending list on screen.
    }
  }
}
