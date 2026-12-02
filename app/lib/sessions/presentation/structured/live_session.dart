// The open session's live state (issue #468, the per-view autoDispose provider
// of the v1.0.0 Riverpod adoption, ADR-0011 / #447): the structured view's
// live state — the bounded history window, the in-flight live maps, the
// pending permission / question lists, the per-turn in-flight flags, the 200 ms
// turn tick, the 1 s retry poll, the pending-delta flush, and the event
// handling off the shared SSE source — lives here, auto-disposed when the view
// goes away. The window rides the provider's disposal scope: when the last
// consumer of `liveSessionProvider(sessionId)` leaves, the provider is torn
// down (timers cancelled, subscriptions cancelled, the prompt controller and
// the speed notifier disposed), so a long session no longer leaks its parsed
// history (issue #444's leak, fixed by behavior change #3 — see
// sliding_window.dart).
//
// This is a faithful port of the former `_StructuredSessionPanelState`
// (the State object of `ui/structured_view.dart`, 5,698 lines). What changed
// is only the wiring, not the behavior (apart from the accepted bounded-window
// re-fetch):
//   - `widget.sessionId`  → the family argument (`sessionId`, the generated
//     argument getter);
//   - `widget.client`     → `ref.read(sessionsProvider)`;
//   - `widget.events/gaps`→ the shared `eventsSourceProvider`'s source (one SSE
//     connection for the whole app, issue #467);
//   - `widget.settings`   → `ref.read(appSettingsProvider)`;
//   - `widget.onNewSession / onOpenSettings / onClose / onThemeModeChanged`
//     and `widget.clock / exitApp / osLabel` → bound by the view through
//     [LiveSession.bind] (a test's constructor-injection fake maps onto a
//     provider override, the existing ADR-0011 convention);
//   - `mounted`           → [_alive] (the provider's disposed guard);
//   - `setState(...)`     → mutate the field(s), then [_notify] (a render
//     version bump the view watches, the Riverpod analog of the whole-panel
//     setState);
//   - the unbounded `_messages` list → the bounded [SlidingWindow] (behavior
//     change #3); the id→index map, the tool→index map, and the compaction
//     marker's index are re-derived after every list change (the window's
//     reseed), so no stale index survives an eviction.
//
// The pure turn-window derivations (row_projection.dart, turn_stats.dart,
// turn_active.dart) consume the window's `messages` and never know the window
// exists.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Page;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../bridge/events/bridge_event.dart';
import '../../../core/app/app_info.dart';
import '../../../sessions/events_client.dart';
import '../../../sessions/events_decode.dart';
import '../../../sessions/model/command.dart';
import '../../../sessions/model/message.dart';
import '../../../sessions/model/opencode_event_types.dart';
import '../../../sessions/model/permission.dart';
import '../../../sessions/model/question.dart';
import '../../../sessions/model/row_projection.dart';
import '../../../sessions/model/session_detail.dart';
import '../../../sessions/model/turn_active.dart';
import '../../../sessions/model/turn_stats.dart';
import '../../../sessions/sessions_providers.dart';
import '../../../sessions/sessions_repository.dart';
import '../../../settings/settings_providers.dart';
import '../../../settings/settings_repository.dart';
import '../../../ui/clipboard_image.dart';
import 'message_plain_text.dart';
import 'process_ports.dart';
import 'prompt_menu.dart';
import 'slash_commands.dart';
import 'sliding_window.dart';

part 'live_session.g.dart';

/// The clock the live footer measures its turn duration from (issue #122):
/// bound by the view (a test injects a fixed clock to pin the tick).
typedef _Clock = DateTime Function();

@Riverpod()
class LiveSession extends _$LiveSession {
  // ── The session's identity (the family argument) ─────────────────────────
  // `sessionId` is the argument the family was called with (the generated
  // `_$LiveSession` exposes it as a getter named after the [build] parameter).
  String get id => sessionId;

  // ── Bound by the view (LiveSession.bind) ─────────────────────────────────
  _Clock _clock = DateTime.now;
  void Function()? _exitApp;
  String Function()? _osLabel;
  FutureOr<void> Function()? _onNewSession;
  FutureOr<void> Function()? _onOpenSettings;
  FutureOr<void> Function()? _onClose;
  VoidCallback? _onThemeModeChanged;

  // The view-bound, context-bound ports (the notifier has no BuildContext, so
  // the pieces that need one are bound here as closures that already capture
  // the view's context — the one seam where this context-free notifier reaches
  // the widget tree). These are PER-NOTIFIER instance state (one open session
  // per notifier, per the family id), never module-global: a second open
  // session's build re-binds its own notifier, and a test binds fakes per
  // session without leaking across sessions.
  Future<T?>? Function<T extends Object>(
    String title,
    List<T> items,
    String Function(T item) label,
    String? Function(T item)? hint,
  )?
  _pickPort;
  void Function(String message)? _snackBarPort;
  void Function(String title, String text, bool mono)? _dialogPort;
  ClipboardImageReader? _imageReader;

  /// Binds the view's injected ports onto this session's notifier. Called by
  /// the view on every build (idempotent field sets; no render bump), so a
  /// re-armed shell (a new clock, a new exit port) re-points without a rebuild
  /// race. A test's constructor-injection fake maps one-to-one onto these.
  void bind({
    DateTime Function()? clock,
    void Function()? exitApp,
    String Function()? osLabel,
    FutureOr<void> Function()? onNewSession,
    FutureOr<void> Function()? onOpenSettings,
    FutureOr<void> Function()? onClose,
    VoidCallback? onThemeModeChanged,
    Future<T?>? Function<T extends Object>(
      String title,
      List<T> items,
      String Function(T item) label,
      String? Function(T item)? hint,
    )?
    pick,
    void Function(String message)? snackBar,
    void Function(String title, String text, bool mono)? dialog,
    ClipboardImageReader? imageReader,
  }) {
    if (clock != null) _clock = clock;
    if (exitApp != null) _exitApp = exitApp;
    if (osLabel != null) _osLabel = osLabel;
    if (onNewSession != null) _onNewSession = onNewSession;
    if (onOpenSettings != null) _onOpenSettings = onOpenSettings;
    if (onClose != null) _onClose = onClose;
    if (onThemeModeChanged != null) _onThemeModeChanged = onThemeModeChanged;
    if (pick != null) _pickPort = pick;
    if (snackBar != null) _snackBarPort = snackBar;
    if (dialog != null) _dialogPort = dialog;
    if (imageReader != null) _imageReader = imageReader;
  }

  // ── The render version (the Riverpod analog of the whole-panel setState) ──
  bool _disposed = false;
  bool get _alive => !_disposed;

  void _notify() {
    if (_alive) state = state + 1;
  }

  // ── The data layer (read through the app-level providers) ────────────────
  SessionsRepository? get _client => ref.read(sessionsProvider);
  EventSource? get _source => ref.read(eventsSourceProvider);
  SettingsRepository? get _settings => ref.read(appSettingsProvider);

  // ── The live state (the former State fields) ─────────────────────────────
  SessionDetail? _detail;

  /// The loaded session detail (endpoint 5), or `null` until the initial
  /// load lands: the header's cost bar reads it directly (its cost, tokens,
  /// context limit, model, agent, and outcome).
  SessionDetail? get detail => _detail;

  /// The cancel capability (issue #165, ticket #2): the loaded detail's
  /// `canCancel`, true until a detail says the routed service lacks the
  /// interrupt route.
  bool get canCancel => _detail?.canCancel ?? true;

  /// The bounded history window (behavior change #3): the newest N parsed
  /// messages plus what the reader is actively reading; the older tail evicted
  /// reversibly through the cursor. The derivations and the list read
  /// [messages]; the window owns the memory bound.
  late final SlidingWindow _window = SlidingWindow();

  List<SessionMessage> get messages => _window.messages;

  List<PermissionRequest> _pending = const [];
  List<PermissionRequest> get pending => _pending;

  /// The session's pending question forms (issue #50), the agent's
  /// `question` tool.
  List<QuestionForm> _questions = const [];
  List<QuestionForm> get questions => _questions;

  /// The question form whose answer (or dismissal) is in flight.
  String? _answerBusyId;
  String? get answerBusyId => _answerBusyId;

  /// True until the initial load (endpoints 5, 6, 8) settles.
  bool _loading = true;
  bool get loading => _loading;

  /// The initial load failure, if any.
  String? _loadError;
  String? get loadError => _loadError;

  /// True while a prompt send (endpoint 7) is in flight.
  bool _promptBusy = false;
  bool get promptBusy => _promptBusy;

  /// True while the session's context compaction streams.
  bool _compacting = false;
  bool get compacting => _compacting;

  /// The permission request whose reply (endpoint 9) is in flight.
  String? _replyBusyId;
  String? get replyBusyId => _replyBusyId;

  /// The turn's Active decision as a pure derivation (issue #284).
  TurnActiveFlags _turnFacts = const (
    active: false,
    tick: false,
    poll: false,
    live: false,
  );

  /// True while the session's turn is running.
  bool get turnActive => _turnFacts.active;

  /// True while the Stop (cancel) POST is in flight (issue #160).
  bool _stopBusy = false;
  bool get stopBusy => _stopBusy;

  /// The live turn's ticking clock (issue #122).
  Timer? _turnTick;

  static const Duration _turnTickPeriod = Duration(milliseconds: 200);

  /// The live turn's retry-state poll (issue #156).
  Timer? _retryPoll;

  static const Duration _retryPollPeriod = Duration(seconds: 1);

  /// The tokens the last model call sent to the model (issue #122).
  int? _contextUsed;
  int? get contextUsed => _contextUsed;

  /// The local llama.cpp server's live prefill/decode throughput (issue #415):
  /// a [ValueNotifier] the header's speed chip listens to, so a `llama.speed`
  /// event re-renders the chip ALONE and not the whole panel.
  late final ValueNotifier<({double? prefill, double? decode})> _speed =
      ValueNotifier(const (prefill: null, decode: null));
  ValueNotifier<({double? prefill, double? decode})> get speed => _speed;

  /// Assistant message id -> its index in the window's messages (re-derived
  /// after every list change, see [_reseed]).
  Map<String, int> _liveMessages = {};

  /// The index of the compaction marker in the window's messages (re-derived
  /// by [_reseed]).
  int? _compactionIndex;

  /// In-flight tool part -> its index in its message's tool list (re-derived
  /// by [_reseed]).
  Map<ToolRef, int> _liveTools = {};

  /// In-flight message id -> whether the next streamed text part must be
  /// joined with the part-boundary newline.
  final Map<String, bool> _needsSep = {};

  /// The same, for streamed reasoning parts.
  final Map<String, bool> _needsSepReasoning = {};

  /// Follow the streaming content to the bottom, until the user scrolls up.
  bool _stick = true;

  /// Whether the viewport sits at the bottom of the history (within the stick
  /// threshold): shows the jump-to-end button while the user has scrolled up.
  bool _atBottom = true;
  bool get atBottom => _atBottom;

  /// The message list's scroll controller (the reversed chat list's anchor is
  /// offset 0, the newest message). Owned by the notifier because the live
  /// logic reads and compensates it (the pending-delta flush's grow
  /// compensation, the jump-to-end); the view binds its [ListView] to it.
  late final ScrollController _scroll = ScrollController();
  ScrollController get scroll => _scroll;

  StreamSubscription<BridgeEvent>? _eventsSub;
  StreamSubscription<SessionGap>? _gapsSub;

  /// Streamed text deltas waiting for the next coalesced flush, by message id.
  final Map<String, StringBuffer> _pendingDeltas = {};

  /// The same, for streamed reasoning deltas.
  final Map<String, StringBuffer> _pendingReasoning = {};

  /// The pending-delta flush in flight, or `null` between flushes.
  Timer? _flush;

  static const Duration _flushPeriod = Duration(milliseconds: 48);

  /// True while a turn-boundary re-fetch (normalize) is in flight.
  bool _normalizing = false;

  /// The history generation (issue #124): bumped whenever an authoritative
  /// read replaces the history. An older page fetched under an older
  /// generation is stale and is dropped rather than blindly prepended.
  int _historyGeneration = 0;

  /// Bumped on each session switch (issue #131): async loads started for a
  /// previous session bail out when their token no longer matches. In the
  /// family model a session switch recreates the notifier (a fresh token), so
  /// this is a constant here — kept for the bail-out guards that read it.
  final int _sessionLoadToken = 0;

  /// The small page size the bounded turn read and the lazy older loads use
  /// (issue #124).
  static const int _turnPageLimit = 50;

  /// How far up from the oldest loaded message (in px) the lazy load kicks in.
  static const double _olderLoadMargin = 300;

  final TextEditingController _prompt = TextEditingController();
  TextEditingController get prompt => _prompt;

  /// The `/` menu's rows (issue #46): the static catalog until the project's
  /// custom commands land (fetched when the menu first opens).
  List<SlashCommand> _commands = SlashCommands.catalog;
  List<SlashCommand> get commands => _commands;

  /// The prompt bar's menus (issue #56), one per trigger; rebuilt when the
  /// project's custom commands or the session's skills land.
  late List<PromptMenuDefinition> _menus;
  List<PromptMenuDefinition> get menus => _menus;

  /// The project's custom commands have been requested already.
  bool _commandsFetched = false;

  /// The `@` menu's skill rows (issue #58): the session's skills, fetched
  /// when a menu first opens.
  List<SkillOption> _skills = const [];

  bool _skillsLoaded = false;
  bool _skillsLoading = false;

  /// The `@` menu's file search results, by the token they were searched for.
  String? _filesToken;
  List<String>? _files;
  Future<List<String>>? _filesQuery;

  /// The mentions committed to the prompt (issue #58), in pick order.
  List<PromptMention> _mentions = const [];
  List<PromptMention> get mentions => _mentions;

  /// The images committed to the prompt by Ctrl+V pastes (issue #72), in
  /// paste order.
  List<PromptPendingImage> _images = const [];
  List<PromptPendingImage> get images => _images;

  /// True while a `/` command runs (the prompt bar is disabled).
  bool _commandBusy = false;
  bool get commandBusy => _commandBusy;

  // ── The session title (the view shows it in the header) ───────────────────
  String _title = '';
  bool _titleBound = false;
  String get title => _title;

  /// Sets the initial title from the view's route (one-time, no render bump —
  /// the view renders the first frame immediately after). A session switch
  /// recreates the notifier (a fresh [_titleBound]), so it runs again.
  void bindInitialTitle(String title) {
    if (!_titleBound) {
      _title = title;
      _titleBound = true;
    }
  }

  /// Sets the title to [title] and re-renders: the `/rename` local command and
  /// the view's route-title change (a same-session rename) both land here.
  void setRouteTitle(String title) {
    _title = title;
    _titleBound = true;
    _notify();
  }

  // ── Lifecycle ──────────────────────────────────────────────────────────────
  @override
  int build(String sessionId) {
    ref.onDispose(_dispose);
    _menus = _buildMenus();
    _prompt.addListener(_onPromptCleared);
    _scroll.addListener(_onScroll);
    // The shared source may be re-bound (a reconnect re-seeds the app-level
    // provider): re-subscribe to the new source rather than listening to a
    // dead one (the former didUpdateWidget streamsChanged branch).
    ref.listen(eventsSourceProvider, (previous, next) {
      if (previous != next) _listenToStreams();
    });
    _listenToStreams();
    // The initial load is a side effect, not build work: its synchronous
    // prefix (the `client == null` branch) calls `_notify`, which reads the
    // provider's own `state` — illegal during `build`. Defer it to a
    // microtask so it runs after `build` has returned its initial value
    // (the codebase's idiom for post-build side effects, cf. the tab
    // controllers).
    scheduleMicrotask(() => unawaited(_loadInitial()));
    return 0;
  }

  void _dispose() {
    _disposed = true;
    _eventsSub?.cancel();
    _gapsSub?.cancel();
    _flush?.cancel();
    _turnTick?.cancel();
    _retryPoll?.cancel();
    _prompt.removeListener(_onPromptCleared);
    _prompt.dispose();
    _scroll.dispose();
    _speed.dispose();
  }

  void _listenToStreams() {
    _eventsSub?.cancel();
    _eventsSub = null;
    _gapsSub?.cancel();
    _gapsSub = null;
    final source = _source;
    final stream = source?.events;
    if (stream != null) {
      _eventsSub = stream.listen(_onEvent);
    }
    final gaps = source?.gaps;
    if (gaps != null) {
      _gapsSub = gaps.listen(_onGap);
    }
  }

  // ── The window reseed: the positional invariants eviction breaks ──────────
  // The window hands back a reseed callback after every mutation; the flavor
  // is the caller's, and it is the faithful port of the former view's
  // `_seedLiveMessages`, which ran only on an authoritative read:
  //   - an AUTHORITATIVE read (a turn install, the initial load, or a
  //     prepended older page) re-indexes the id→index and tool→index maps,
  //     re-derives the compaction marker from the list, and clears the
  //     transient part-boundary buffers (a fresh read re-anchors both);
  //   - an INCREMENTAL change (an append, an in-place replace, an eviction of
  //     the oldest pages) re-indexes the maps only — the compaction marker is
  //     the newest end's state (never re-derived off a fresh read here) and
  //     the part-boundary buffers are per-message transient, so neither is
  //     touched. Evicting the oldest shifts every position, so the maps must
  //     be re-derived or a stale index would point at the wrong message (the
  //     in-flight tool-card update and the retry poll would corrupt it).
  void _reseedMaps() {
    final idx = reindexHistory(_window.messages);
    _liveMessages = idx.liveMessages;
    _liveTools = idx.liveTools;
  }

  void _reseedAll() {
    final idx = reindexHistory(_window.messages);
    _liveMessages = idx.liveMessages;
    _liveTools = idx.liveTools;
    _compactionIndex = idx.compactionIndex;
    _needsSep.clear();
    _needsSepReasoning.clear();
  }

  // ── Scroll ────────────────────────────────────────────────────────────────
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    // The newest message is the list's anchor (offset 0): "at the end" is the
    // viewport sitting at the anchor (within the stick threshold).
    final atBottom = position.pixels <= 8;
    _stick = atBottom;
    final changed = atBottom != _atBottom;
    _atBottom = atBottom;
    if (changed) _notify();
    // The reader has scrolled up toward the oldest loaded message: pull in the
    // next older page so the earlier Turns fill in (issue #124).
    if (position.pixels >= position.maxScrollExtent - _olderLoadMargin) {
      _loadOlder();
    }
    // Behavior change #3: the reader is back at the newest end — evict the
    // loaded older pages down to the window bound (reversible through the
    // cursor; never done while the reader is scrolled up, i.e. not atBottom).
    if (atBottom) _evictWindow();
  }

  /// After content grows at the newest end (the list's anchor at offset 0),
  /// keeps a scrolled-up reader's view stable: the growth shifts every other
  /// message up by the grown amount, so the reader's scroll follows by the
  /// same. A following reader needs nothing — the anchor is pinned at offset 0.
  void _compensateGrow(double oldScroll, double oldMax) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_alive || !_scroll.hasClients) return;
      if (_stick) return; // the reader returned to the anchor meanwhile.
      final position = _scroll.position;
      final delta = position.maxScrollExtent - oldMax;
      if (delta > 0) position.jumpTo(oldScroll + delta);
    });
  }

  /// The jump-to-end button: animates back to the anchor (the newest message)
  /// and re-engages the bottom-follow.
  void jumpToEnd() {
    if (!_scroll.hasClients) return;
    _stick = true;
    _scroll.position.animateTo(
      0.0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  // ── The initial state + authoritative reads ───────────────────────────────
  Future<void> _loadInitial() async {
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) {
      if (!_alive || token != _sessionLoadToken) return;
      _loadError = 'Cannot reach the bridge.';
      _loading = false;
      _notify();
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
      // The fetched history is authoritative: drop the streamed leftovers.
      _flush?.cancel();
      _flush = null;
      _pendingDeltas.clear();
      _pendingReasoning.clear();
      _detail = results.first as SessionDetail;
      _installTurn(results[1] as MessagePage);
      _pending = results[2] as List<PermissionRequest>;
      _questions = results[3] as List<QuestionForm>;
      _loading = false;
      _compacting = false;
      _seedContextUsed();
      _reconcileTurnActive(results.first as SessionDetail);
      _notify();
      // The newest message is the list's anchor (offset 0), so the open lands
      // on it for free — no settle, no crawl.
      _stick = true;
    } on SessionsRepositoryError catch (e) {
      if (!_alive || token != _sessionLoadToken) return;
      _loadError = e.statusCode == 0
          ? 'Cannot reach the bridge.'
          : 'The bridge could not load the session '
                '(status ${e.statusCode}).';
      _loading = false;
      _notify();
    } catch (_) {
      if (!_alive || token != _sessionLoadToken) return;
      _loadError = 'Could not load the session.';
      _loading = false;
      _notify();
    }
  }

  /// The bounded read of the session's current Turn (issue #124).
  Future<MessagePage> _loadTurn([String? sessionId]) => loadCurrentTurn(
    fetchPage: (cursor) {
      final client = _client;
      if (client == null) {
        return Future.value(const MessagePage(messages: [], nextCursor: null));
      }
      return client.getMessagesPage(
        sessionId ?? id,
        limit: _turnPageLimit,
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
    _turnTick = Timer.periodic(_turnTickPeriod, (_) {
      if (_alive && turnActive) _notify();
    });
  }

  void _stopTurnTick() {
    _turnTick?.cancel();
    _turnTick = null;
  }

  void _startRetryPoll() {
    if (_retryPoll != null) return;
    _retryPoll = Timer.periodic(_retryPollPeriod, (_) {
      if (_alive && turnActive) _pollRetry();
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

  /// Routes the live events of this session (§8).
  void _onEvent(BridgeEvent event) {
    if (!_alive) return;
    // Bridge-native, not per-session: the local llama.cpp server's throughput.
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

  /// A `llama.speed` payload moves the header's prefill/decode throughput
  /// (issue #415): the chip alone listens to [_speed], so this never rebuilds
  /// the panel. A no-op read leaves the notifier untouched.
  void _applySpeed(Map<String, Object?> data) {
    if (!_alive) return;
    final prefill = (data['prefill'] as num?)?.toDouble();
    final decode = (data['decode'] as num?)?.toDouble();
    final current = _speed.value;
    if (prefill == current.prefill && decode == current.decode) return;
    _speed.value = (prefill: prefill, decode: decode);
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
    _flush = Timer(_flushPeriod, _flushPending);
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
  bool _loadingOlder = false;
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
        limit: _turnPageLimit,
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

  /// Sends the prompt (endpoint 7), enabled at any time.
  Future<void> sendPrompt() async {
    final raw = _prompt.text;
    final text = raw.trim();
    if (text.isEmpty || _promptBusy) return;
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) return;
    final (files, skills) = _attachments(raw);
    _promptBusy = true;
    _notify();
    try {
      await client.prompt(sessionId, text, files: files, skills: skills);
      if (!_alive || token != _sessionLoadToken) return;
      _prompt.clear();
      final alreadyPresent =
          messages.isNotEmpty &&
          messages.last.role == 'user' &&
          messages.last.text == text;
      if (alreadyPresent) return;
      final oldScroll = _scroll.hasClients ? _scroll.position.pixels : 0.0;
      final oldMax = _scroll.hasClients
          ? _scroll.position.maxScrollExtent
          : 0.0;
      final now = DateTime.now().millisecondsSinceEpoch;
      _messagesAppend(SessionMessage(role: 'user', text: text, created: now));
      _notify();
      _compensateGrow(oldScroll, oldMax);
      if (_atBottom) _evictWindow();
    } on SessionsRepositoryError catch (e) {
      if (_alive && token == _sessionLoadToken) {
        _snackBar(
          'Could not send the message '
          '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
        );
      }
    } catch (_) {
      if (_alive && token == _sessionLoadToken) {
        _snackBar('Could not send the message.');
      }
    } finally {
      if (_alive && token == _sessionLoadToken) {
        _promptBusy = false;
        _notify();
      }
    }
  }

  /// The prompt's committed attachments, in text order.
  (List<Map<String, Object?>>?, List<Map<String, Object?>>?) _attachments(
    String text,
  ) {
    final images = [..._images]
      ..sort(
        (a, b) =>
            b.label.toString().length.compareTo(a.label.toString().length),
      );
    final mentions = [..._mentions]
      ..sort((a, b) => b.text.length.compareTo(a.text.length));
    final files = <Map<String, Object?>>[];
    final skills = <Map<String, Object?>>[];
    var index = 0;
    while (index < text.length) {
      PromptPendingImage? image;
      for (final pending in images) {
        final token = '[Image ${pending.label}]';
        if (text.startsWith(token, index)) {
          image = pending;
          break;
        }
      }
      if (image != null) {
        files.add({
          'uri': 'data:${image.mime};base64,${base64Encode(image.bytes)}',
          'name': 'clipboard',
        });
        index += '[Image ${image.label}]'.length;
        continue;
      }
      PromptMention? found;
      for (final mention in mentions) {
        if (text.startsWith(mention.text, index)) {
          found = mention;
          break;
        }
      }
      if (found == null) {
        index++;
        continue;
      }
      if (found.isSkill) {
        skills.add({'id': found.target});
      } else {
        final location = _detail?.location ?? '';
        files.add({'uri': Uri.file('$location/${found.target}').toString()});
      }
      index += found.text.length;
    }
    return (files.isEmpty ? null : files, skills.isEmpty ? null : skills);
  }

  /// The prompt was cleared (Esc, a `/` command, a send): its committed
  /// mentions and pending images are gone with it.
  void _onPromptCleared() {
    if (_prompt.text.isEmpty && (_mentions.isNotEmpty || _images.isNotEmpty)) {
      _mentions = const [];
      _images = const [];
      _notify();
    }
  }

  /// Ctrl+V in the prompt bar (issue #72): the clipboard's image wins.
  Future<void> pasteFromClipboard() async {
    ClipboardImageRead read;
    try {
      read = await (_imageReader ?? readClipboardImage)();
    } catch (_) {
      read = const ClipboardImageRead();
    }
    final image = read.image;
    if (image == null) {
      await _pasteClipboardText();
      final message = read.failureMessage;
      if (message != null && _alive) _snackBar(message);
      return;
    }
    if (image.bytes.length > kMaxClipboardImageBytes) {
      if (_alive) _snackBar('The clipboard image is over the 20 MiB limit.');
      return;
    }
    if (!_alive) return;
    int? label;
    for (final pending in _images) {
      if (_sameBytes(pending.bytes, image.bytes)) {
        label = pending.label;
        break;
      }
    }
    if (label == null) {
      var next = 1;
      for (final pending in _images) {
        if (pending.label + 1 > next) next = pending.label + 1;
      }
      label = next;
      final pending = PromptPendingImage(
        label: label,
        bytes: image.bytes,
        mime: image.mime,
      );
      _images = [..._images, pending];
    }
    _insertImageToken(label);
    _notify();
  }

  /// The no-image half of a Ctrl+V paste (issue #72).
  Future<void> _pasteClipboardText() async {
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      text = null;
    }
    if (text == null || text.isEmpty || !_alive) return;
    final value = _prompt.value;
    final selection = value.selection;
    _prompt.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, text),
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  /// Inserts a committed image's token at the caret, followed by a space.
  void _insertImageToken(int label) {
    final token = '[Image $label] ';
    final value = _prompt.value;
    final offset = value.selection.end;
    final text = value.text;
    _prompt.value = TextEditingValue(
      text: text.replaceRange(offset, offset, token),
      selection: TextSelection.collapsed(offset: offset + token.length),
    );
  }

  /// Whether two image byte lists are identical (issue #72).
  bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Tab in the prompt (the menu closed): toggles the session's mode.
  Future<void> toggleMode() async {
    if (_promptBusy || _commandBusy) return;
    final client = _client;
    if (client == null) return;
    final next = _detail?.agent == 'plan' ? 'build' : 'plan';
    try {
      await client.setAgent(id, next);
      if (!_alive) return;
      _snackBar('Mode: $next.');
      _normalize();
    } on SessionsRepositoryError catch (e) {
      if (_alive) _snackBar('Could not switch the mode (${_describe(e)}).');
    } catch (_) {
      if (_alive) _snackBar('Could not switch the mode.');
    }
  }

  /// Ctrl+T in the prompt (the menu closed): cycles the current model's
  /// variants (the reasoning effort).
  Future<void> cycleVariant() async {
    if (_promptBusy || _commandBusy) return;
    final client = _client;
    if (client == null) return;
    final id = this.id;
    try {
      final current = await client.currentModel(id);
      ModelOption? model;
      if (current != null) {
        for (final m in await client.listModels(id)) {
          if (m.id == current.id && m.providerId == current.providerId) {
            model = m;
            break;
          }
        }
      }
      if (model == null) {
        if (!_alive) return;
        _snackBar('No model set for the session.');
        return;
      }
      final named = [
        for (final v in model.variants)
          if (v != 'default') v,
      ];
      if (named.isEmpty) {
        if (!_alive) return;
        _snackBar('No variants available.');
        return;
      }
      final variant = _nextVariant(current?.variant, named);
      await client.setModel(
        id,
        ModelRef(id: model.id, providerId: model.providerId, variant: variant),
      );
      if (!_alive) return;
      _snackBar(
        variant == null ? 'Variant set to none.' : 'Variant set to $variant.',
      );
      _normalize();
    } on SessionsRepositoryError catch (e) {
      if (_alive) _snackBar('Could not cycle the variant (${_describe(e)}).');
    } catch (_) {
      if (_alive) _snackBar('Could not cycle the variant.');
    }
  }

  /// The TUI's `cycleModelVariant` on the named variants.
  static String? _nextVariant(String? current, List<String> named) {
    if (named.isEmpty) return null;
    final value = current == 'default' ? null : current;
    if (value == null) return named.first;
    final index = named.indexOf(value);
    if (index == -1 || index == named.length - 1) return null;
    return named[index + 1];
  }

  /// Applies the decision to a pending request (endpoint 9) and re-fetches.
  Future<void> reply(PermissionRequest request, PermissionReply reply) async {
    if (_replyBusyId != null) return;
    final client = _client;
    if (client == null) return;
    _replyBusyId = request.id;
    _notify();
    try {
      await client.replyPermission(id, request.id, reply);
      await _refreshPermissions();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          'Could not reply to the permission request '
          '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
        );
      }
    } catch (_) {
      if (_alive) _snackBar('Could not reply to the permission request.');
    } finally {
      if (_alive) {
        _replyBusyId = null;
        _notify();
      }
    }
  }

  /// Submits the answers to a pending question form (issue #50).
  Future<void> submitAnswers(
    QuestionForm form,
    List<List<String>> answers,
  ) async {
    if (_answerBusyId != null) return;
    final client = _client;
    if (client == null) return;
    _answerBusyId = form.id;
    _notify();
    try {
      await client.answerQuestion(id, form.id, answers);
      await _refreshQuestions();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          'Could not submit the answer '
          '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
        );
      }
    } catch (_) {
      if (_alive) _snackBar('Could not submit the answer.');
    } finally {
      if (_alive) {
        _answerBusyId = null;
        _notify();
      }
    }
  }

  /// Dismisses a pending question form (issue #50).
  Future<void> dismissQuestion(QuestionForm form) async {
    if (_answerBusyId != null) return;
    final client = _client;
    if (client == null) return;
    _answerBusyId = form.id;
    _notify();
    try {
      await client.dismissQuestion(id, form.id);
      await _refreshQuestions();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          'Could not dismiss the question '
          '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
        );
      }
    } catch (_) {
      if (_alive) _snackBar('Could not dismiss the question.');
    } finally {
      if (_alive) {
        _answerBusyId = null;
        _notify();
      }
    }
  }

  /// The prompt bar's menus (issue #56), one per trigger.
  List<PromptMenuDefinition> _buildMenus() {
    return [
      PromptMenuDefinition(
        trigger: '/',
        anchoring: MenuAnchoring.anchored,
        emptyLabel: 'No matching command',
        rows: (token) => [
          for (final command in _commands)
            if (command.matches(token)) _commandRow(command),
        ],
      ),
      PromptMenuDefinition(
        trigger: '@',
        anchoring: MenuAnchoring.inline,
        emptyLabel: 'No matching mention',
        rows: (token) => _mentionRows(token),
      ),
    ];
  }

  /// The `@` menu's rows (issue #58).
  Future<List<PromptMenuRow>> _mentionRows(String token) async {
    if (_filesToken != token) {
      _filesToken = token;
      _files = null;
      _filesQuery = _searchFiles(token);
    }
    final files =
        await (_filesQuery ?? Future.value(_files ?? const <String>[]));
    final rows = <PromptMenuRow>[
      for (final skill in _skills)
        if (_skillMatches(skill, token))
          PromptMenuRow(
            name: 'skill:${skill.id}',
            label: '@${skill.id}',
            subtitle: skill.description.isEmpty ? null : skill.description,
            insertion: '@${skill.id}',
            onActivate: (_) => _mentionPicked(isSkill: true, target: skill.id),
          ),
    ];
    for (final path in files) {
      rows.add(
        PromptMenuRow(
          name: 'file:$path',
          label: '@$path',
          insertion: '@$path',
          onActivate: (_) => _mentionPicked(isSkill: false, target: path),
        ),
      );
    }
    return rows;
  }

  /// The service's file search for [token] (one per token, issue #58).
  Future<List<String>> _searchFiles(String token) async {
    final client = _client;
    if (client == null) return const [];
    try {
      final found = await client.findFiles(id, token);
      if (_filesToken == token) _files = found;
      return found;
    } catch (_) {
      if (_filesToken == token) _files = const [];
      return const [];
    }
  }

  /// The skill rows filter client-side on the typed token.
  static bool _skillMatches(SkillOption skill, String token) {
    if (token.isEmpty) return true;
    final needle = token.toLowerCase();
    return skill.id.toLowerCase().contains(needle) ||
        skill.name.toLowerCase().contains(needle);
  }

  /// A mention row was picked (issue #58).
  void _mentionPicked({required bool isSkill, required String target}) {
    _mentions = [
      ..._mentions,
      PromptMention(text: '@$target', isSkill: isSkill, target: target),
    ];
    _notify();
  }

  /// One `/` menu row (issue #56).
  PromptMenuRow _commandRow(SlashCommand command) => PromptMenuRow(
    name: command.name,
    label: '/${command.name}',
    subtitle: command.subtitle == command.name ? null : command.subtitle,
    hint: command.takesArg && command.argHint != null ? command.argHint : null,
    badge: command.family == CommandFamily.custom ? 'custom' : null,
    takesArg: command.takesArg,
    onActivate: (argument) => _runCommand(command, argument),
  );

  /// A menu is open (issue #56): fetch the project's custom commands and, for
  /// the `@` menu, the session's skills.
  void onMenuOpened(bool fresh) {
    final client = _client;
    if (client == null) return;
    if (!_commandsFetched) {
      _commandsFetched = true;
      client
          .listCommands(id)
          .then((commands) {
            if (_alive) {
              _commands = SlashCommands.withCustom(commands);
              _menus = _buildMenus();
              _notify();
            }
          })
          .catchError((Object _) {});
    }
    if (fresh && !_skillsLoaded && !_skillsLoading) {
      _skillsLoading = true;
      final token = _sessionLoadToken;
      client
          .listSkills(id)
          .then((skills) {
            if (token == _sessionLoadToken) _skillsLoading = false;
            if (!_alive || token != _sessionLoadToken) return;
            _skills = skills;
            _skillsLoaded = true;
            _menus = _buildMenus();
            _notify();
          })
          .catchError((Object _) {
            if (token == _sessionLoadToken) _skillsLoading = false;
          });
    }
  }

  /// Runs the row the user picked from the `/` menu (issue #46).
  Future<void> _runCommand(SlashCommand command, String argument) async {
    if (_commandBusy) return;
    _commandBusy = true;
    _notify();
    try {
      await _dispatchCommand(command, argument);
    } finally {
      if (_alive) {
        _commandBusy = false;
        _notify();
      }
    }
  }

  Future<void> _dispatchCommand(SlashCommand command, String argument) async {
    switch (command.family) {
      case CommandFamily.custom:
        await _runCustom(command, argument);
      case CommandFamily.service:
        await _runService(command.name, argument);
      case CommandFamily.local:
        await _runLocal(command.name);
    }
  }

  /// A project custom command (issue #46).
  Future<void> _runCustom(SlashCommand command, String argument) async {
    final client = _client;
    if (client == null) return;
    try {
      await client.runCommand(id, command.name, argument);
      if (_alive) _snackBar('Sent /${command.name} to the session.');
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar('Could not run /${command.name} (${_describe(e)}).');
      }
    } catch (_) {
      if (_alive) _snackBar('Could not run /${command.name}.');
    }
  }

  /// A service command (issue #46): the bridge's command endpoints.
  Future<void> _runService(String name, String argument) async {
    final id = this.id;
    final client = _client;
    if (client == null) return;
    try {
      switch (name) {
        case 'models':
          final models = await client.listModels(id);
          final picked = await _pick(
            'Switch model',
            models,
            (m) => m.name,
            (m) => m.providerId,
          );
          if (picked == null) return;
          await client.setModel(
            id,
            ModelRef(id: picked.id, providerId: picked.providerId),
          );
          if (!_alive) return;
          _snackBar('Model set to ${picked.name}.');
          _normalize();
          return;
        case 'agents':
          final agents = await client.listAgents(id);
          final picked = await _pick(
            'Switch agent',
            agents,
            (a) => a.name,
            (a) => a.description,
          );
          if (picked == null) return;
          await client.setAgent(id, picked.id);
          if (!_alive) return;
          _snackBar('Agent set to ${picked.name}.');
          return;
        case 'variants':
          final current = await client.currentModel(id);
          ModelOption? model;
          if (current != null) {
            for (final m in await client.listModels(id)) {
              if (m.id == current.id && m.providerId == current.providerId) {
                model = m;
                break;
              }
            }
          }
          if (model == null || model.variants.isEmpty) {
            if (!_alive) return;
            _snackBar('No variants available.');
            return;
          }
          final variants = model.variants;
          final variant = await _pick<String>(
            'Switch variant',
            variants,
            (v) => current?.variant == v ? '$v (current)' : v,
            null,
          );
          if (variant == null) return;
          await client.setModel(
            id,
            ModelRef(
              id: model.id,
              providerId: model.providerId,
              variant: variant,
            ),
          );
          if (!_alive) return;
          _snackBar('Variant set to $variant.');
          _normalize();
          return;
        case 'compact':
          await client.compact(id);
          _normalize();
          return;
        case 'undo':
          await client.undo(id);
          _normalize();
          return;
        case 'redo':
          await client.redo(id);
          _normalize();
          return;
        case 'fork':
          final forked = await client.fork(id);
          if (!_alive) return;
          _snackBar('Forked the session as $forked.');
          return;
        case 'rename':
          await client.rename(id, argument);
          if (!_alive) return;
          setRouteTitle(argument);
          _snackBar('Renamed the session.');
          return;
        case 'cd':
          await client.move(id, argument);
          if (!_alive) return;
          _snackBar('Working directory: $argument.');
          _normalize();
          return;
        case 'skills':
          final skills = await client.listSkills(id);
          final picked = await _pick(
            'Activate a skill',
            skills,
            (s) => s.name,
            (s) => s.description,
          );
          if (picked == null) return;
          await client.activateSkill(id, picked.id);
          if (!_alive) return;
          _snackBar('Skill activated: ${picked.name}.');
          return;
        case 'btw':
          final answer = await client.btw(id, argument);
          if (!_alive) return;
          _dialog('Side answer', answer);
          return;
        case 'export':
          await _payloadDialog('Export', () => client.exportSession(id));
          return;
        case 'diff':
          await _payloadDialog('Diff', () => client.diff(id));
          return;
        case 'stats':
          await _payloadDialog('Usage statistics', () => client.stats(id));
          return;
        case 'worktrees':
          await _payloadDialog('Worktrees', () => client.worktrees(id));
          return;
        case 'stop':
          await _runStop();
          return;
        case 'sessions':
        case 'new':
        case 'open':
          await _goNewSession();
          return;
        case 'usage':
          await _payloadDialog('Usage', client.usage);
          return;
        case 'mcps':
          await _payloadDialog('MCP servers', client.mcps);
          return;
        case 'connect':
          await _connectFlow();
          return;
        case 'status':
          await _payloadDialog('Status', client.status);
          return;
        case 'pair':
          await _payloadDialog('Pairing code', client.pair);
          return;
        case 'reload':
          await client.reload();
          if (!_alive) return;
          _snackBar('Reloaded the configuration.');
          return;
        case 'plugins':
          await _payloadDialog('Plugins', client.plugins);
          return;
      }
    } on SessionsRepositoryError catch (e) {
      if (_alive) _snackBar('Could not run /$name (${_describe(e)}).');
    } catch (_) {
      if (_alive) _snackBar('Could not run /$name.');
    }
  }

  /// The menu's navigation commands (`/new`, `/sessions`, `/open`, and the
  /// local `/clear`).
  Future<void> _goNewSession() async {
    final onNewSession = _onNewSession;
    if (onNewSession == null) {
      if (!_alive) return;
      _snackBar('Not available from this screen.');
      return;
    }
    await _onClose?.call();
    await onNewSession();
  }

  /// `/connect` (issue #46).
  Future<void> _connectFlow() async {
    final client = _client;
    if (client == null) return;
    final payload = await client.integrations();
    final decoded = jsonDecode(payload);
    final items = decoded is List<Object?> ? decoded : const <Object?>[];
    final options = <(String, String, String, String)>[];
    for (final item in items) {
      if (item is! Map<String, Object?>) continue;
      final integrationId = item['id'] is String ? item['id'] as String : '';
      final integrationName = item['name'] is String
          ? item['name'] as String
          : integrationId;
      final methods = item['methods'];
      for (final method
          in methods is List<Object?> ? methods : const <Object?>[]) {
        if (method is! Map<String, Object?> || method['type'] != 'oauth') {
          continue;
        }
        final methodId = method['id'] is String ? method['id'] as String : '';
        if (methodId.isEmpty) continue;
        options.add((
          integrationId,
          integrationName,
          methodId,
          method['label'] is String
              ? method['label'] as String
              : integrationName,
        ));
      }
    }
    if (options.isEmpty) {
      if (!_alive) return;
      _snackBar('No connectable integration.');
      return;
    }
    final picked = await _pick(
      'Connect an integration',
      options,
      (o) => o.$2,
      (o) => o.$4,
    );
    if (picked == null) return;
    final result = await client.connectIntegration(picked.$1, picked.$3);
    if (!_alive) return;
    _dialog('Connect', result);
  }

  /// The menu's local commands (issue #46).
  Future<void> _runLocal(String name) async {
    switch (name) {
      case 'clear':
        await _goNewSession();
        return;
      case 'timeline':
        if (!_scroll.hasClients) return;
        _stick = false;
        _atBottom = false;
        _notify();
        _scroll.position.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        return;
      case 'copy':
        String? text;
        final list = messages;
        for (var i = list.length - 1; i >= 0; i--) {
          final message = list[i];
          if (message.role == 'assistant' &&
              (message.text ?? '').trim().isNotEmpty) {
            text = message.text;
            break;
          }
        }
        if (text == null) {
          if (!_alive) return;
          _snackBar('No assistant message to copy.');
          return;
        }
        await Clipboard.setData(ClipboardData(text: text));
        if (!_alive) return;
        _snackBar('Copied the last assistant message.');
        return;
      case 'help':
        if (!_alive) return;
        final lines = [
          for (final command in _commands)
            '/${command.name}'
                '${command.aliases.isEmpty ? '' : ' (also ${command.aliases.join(', ')})'}'
                ' — ${command.subtitle}',
        ];
        _dialog('Commands', lines.join('\n'));
        return;
      case 'settings':
        final onOpenSettings = _onOpenSettings;
        if (onOpenSettings == null) {
          if (!_alive) return;
          _snackBar('Settings is not available from this screen.');
          return;
        }
        await _onClose?.call();
        await onOpenSettings();
        return;
      case 'themes':
        final settings = _settings;
        final onThemeModeChanged = _onThemeModeChanged;
        if (settings == null || onThemeModeChanged == null) {
          if (!_alive) return;
          _snackBar('Theme is not available from this screen.');
          return;
        }
        final picked = await _pick<ThemeMode>(
          'Switch theme',
          ThemeMode.values,
          (mode) => _themeLabel(mode, settings.themeMode),
          null,
        );
        if (picked == null) return;
        settings.themeMode = picked;
        onThemeModeChanged();
        if (!_alive) return;
        _snackBar('Theme set to ${_themeLabel(picked, null)}.');
        return;
      case 'debug':
        String service = 'unreachable';
        final client = _client;
        if (client != null) {
          try {
            final payload = await client.status();
            try {
              final decoded = jsonDecode(payload);
              service =
                  decoded is Map<String, Object?> || decoded is List<Object?>
                  ? const JsonEncoder.withIndent('  ').convert(decoded)
                  : payload;
            } catch (_) {
              service = payload;
            }
          } on SessionsRepositoryError {
            service = 'unreachable';
          } catch (_) {
            service = 'unavailable';
          }
        }
        if (!_alive) return;
        _dialog(
          'Debug',
          'App: OpenCode Bridge $kAppVersion\n'
              'OS: ${(_osLabel ?? osLabel)()}\n\n'
              'Service:\n$service',
        );
        return;
      case 'exit':
        (_exitApp ?? exitApp)();
    }
  }

  /// A bridge failure in one line, for a snackbar.
  String _describe(SessionsRepositoryError e) =>
      e.statusCode == 0 ? 'unreachable' : 'status ${e.statusCode}';

  /// The label of a theme choice (issue #49).
  String _themeLabel(ThemeMode mode, ThemeMode? current) =>
      (switch (mode) {
        ThemeMode.light => 'Light',
        ThemeMode.dark => 'Dark',
        ThemeMode.system => 'System',
      }) +
      (mode == current ? ' (current)' : '');

  /// The menu's "info" commands: fetch the service's payload, show it.
  Future<void> _payloadDialog(
    String title,
    Future<String> Function() load,
  ) async {
    String payload;
    try {
      payload = await load();
    } on SessionsRepositoryError catch (e) {
      if (!_alive) return;
      _snackBar('Could not load (${_describe(e)}).');
      return;
    } catch (_) {
      if (!_alive) return;
      _snackBar('Could not load.');
      return;
    }
    if (!_alive) return;
    String text = payload;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, Object?> || decoded is List<Object?>) {
        text = const JsonEncoder.withIndent('  ').convert(decoded);
      }
    } catch (_) {
      // A non-JSON payload is shown raw.
    }
    _dialog(title, text, mono: true);
  }

  /// The row's copy button (issue #198).
  Future<void> copyMessage(int index) async {
    final list = messages;
    if (index < 0 || index >= list.length) return;
    final text = messagePlainText(list[index]);
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!_alive) return;
    _snackBar('Copied the message.');
  }

  /// Stop the running turn (issues #160/#163).
  Future<bool> stopTurn() async {
    if (_stopBusy) return false;
    final client = _client;
    if (client == null) return false;
    final sessionId = id;
    _stopBusy = true;
    _notify();
    try {
      await client.cancel(sessionId);
      return true;
    } on SessionsRepositoryError catch (e) {
      if (_alive) _snackBar('Could not stop the turn (${_describe(e)}).');
      return false;
    } finally {
      if (_alive) {
        _stopBusy = false;
        _notify();
      }
    }
  }

  /// The `/stop` command (issue #163).
  Future<void> _runStop() async {
    if (!turnActive) {
      if (!_alive) return;
      _snackBar('Nothing is running.');
      return;
    }
    final stopped = await stopTurn();
    if (!_alive) return;
    if (stopped) _snackBar('Stop requested.');
  }

  // ── The view-facing render facts ──────────────────────────────────────────
  /// The turn facts a [TurnFacts] is derived from (issue #283): the view
  /// builds its row projections from these each build (a pure derivation — the
  /// view renders the projections and classifies nothing).
  TurnFacts turnFacts() => TurnFacts(
    messages: messages,
    turnActive: turnActive,
    liveMessageIds: _liveMessages.keys.toSet(),
    compacting: _compacting,
    compactionIndex: _compactionIndex,
    oldestLoaded: _window.oldestLoaded,
    now: turnActive ? _clock().millisecondsSinceEpoch : null,
  );

  // ── The view-bound ports (the context-bound operations) ───────────────────
  // The notifier has no BuildContext, so the operations that need one — the
  // picker dialog, the snackbar, the modal info dialog, and the clipboard
  // image reader — are bound by the view as closures that already capture the
  // view's context ([_pickPort] / [_snackBarPort] / [_dialogPort] /
  // [_imageReader]). These are the one seam where this context-free notifier
  // reaches the widget tree; they carry only the small, narrow operations the
  // view provides, so the notifier stays deep (the live-state logic) and the
  // view stays a thin, context-bound host.

  /// The snackbar, shown through the view's ScaffoldMessenger.
  void _snackBar(String message) {
    final f = _snackBarPort;
    if (f != null) f(message);
  }

  /// A modal info dialog (the local `/help`, `/debug`, the service's `/btw`
  /// and the payload commands): the view renders an `AlertDialog` with a
  /// scrollable, selectable body; [mono] uses a monospace body (a payload).
  void _dialog(String title, String text, {bool mono = false}) {
    final f = _dialogPort;
    if (f != null) f(title, text, mono);
  }

  /// The picker dialog (models, agents, variants, skills, connect): the view
  /// renders a list and resolves the picked item, or `null` when the user
  /// cancels (or there is nothing to pick).
  Future<T?> _pick<T extends Object>(
    String title,
    List<T> items,
    String Function(T item) label,
    String? Function(T item)? hint,
  ) async {
    if (!_alive || items.isEmpty) return null;
    final f = _pickPort;
    if (f == null) return null;
    return f(title, items, label, hint);
  }
}
