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
//   - `widget.onNewSession / onClose` and `widget.clock / exitApp / osLabel`
//     → bound by the view through [LiveSession.bind] (a test's
//     constructor-injection fake maps onto a provider override, the existing
//     ADR-0011 convention); `widget.onOpenSettings` and
//     `widget.onThemeModeChanged` → the app-level providers (issue #469):
//     `/settings` lands on the Settings tab through
//     [homeNavigationProvider.openSettings], `/themes` hands the re-theme to
//     [appActionsProvider].onThemeModeChanged;
//   - `mounted`           → [_alive] (the provider's disposed guard);
//   - `setState(...)`     → mutate the field(s), then [_notify] (a render
//     version bump the view watches, the Riverpod analog of the whole-panel
//     setState);
//   - the unbounded `_messages` list → the bounded [EventWindow] (behavior
//     change #3): the window itself and the live state the incremental event
//     updates keep over it (the id→index map, the tool→index map, the
//     compaction marker's index, the part-boundary buffers) live in
//     event_window.dart, which owns the reseed, so no stale index survives an
//     eviction.
// The class body is split across part files of this same library — one per
// seam, so no single file is near its former size:
//   - live_session_events.dart — the event handling (the SSE dispatch and
//     the incremental window updates: the streamed parts, the tool cards,
//     the compaction, the per-step stats);
//   - live_session_turn.dart — the turn machinery (the 200 ms tick, the 1 s
//     retry poll, the Active derivation) and the authoritative reads (the
//     turn install, the normalize, the older pages, the list refreshes);
//   - live_session_prompt.dart — the prompt bar (send, the paste, the mode
//     and variant toggles) and the pending-form replies.
// This file keeps the state, the lifecycle (build / dispose / the stream
// re-listen), the scroll, the flush timer, and the view-facing surface; the
// parts declare no fields of their own. The bounded window and its live maps
// live in event_window.dart (issue #712); the bounded list itself in
// sliding_window.dart; the `/` menu and its commands in command_menu.dart
// (issue #713).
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
import '../../../core/app/app_providers.dart';
import '../../../sessions/events_client.dart';
import '../../../sessions/events_decode.dart';
import '../../../sessions/model/command.dart';
import '../../../sessions/model/message.dart';
import '../../../sessions/model/opencode_event_types.dart';
import '../../../sessions/model/pending_prompt.dart';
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
import '../../../core/ui/clipboard_image.dart';
import '../../../core/ui/locale.dart';
import 'command_menu.dart';
import 'event_window.dart';
import 'message_plain_text.dart';
import 'process_ports.dart';
import 'prompt_menu.dart';
import 'slash_commands.dart';
import 'sliding_window.dart';

part 'live_session.g.dart';
part 'live_session_events.dart';
part 'live_session_turn.dart';
part 'live_session_prompt.dart';

/// The clock the live footer measures its turn duration from (issue #122):
/// bound by the view (a test injects a fixed clock to pin the tick).
typedef _Clock = DateTime Function();

/// The header speed chip's state (issues #415, #534): one `step.speed`
/// frame's facts. The phase drives the chip's text (`prefill` with null
/// speeds is the in-flight marker, `decode` is the tok/s figure, `idle`
/// clears the chip), the figures are tok/s, and `estimated` marks the live
/// chunk-count decode estimate as approximate (the exact end-of-step figure
/// renders plain; the prefill figure is always exact).
typedef SpeedState = ({
  String phase,
  double? prefill,
  double? decode,
  bool estimated,
});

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
  FutureOr<void> Function()? _onClose;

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
    FutureOr<void> Function()? onClose,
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
    if (onClose != null) _onClose = onClose;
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

  /// The locale for user-facing messages (English when settings are absent).
  AppLocalizations get _l10n =>
      AppLocalizations(_settings?.locale ?? AppLocale.english);

  /// The two app-level command ports (issue #469 — no bound callback):
  /// instance members here (not on the `LiveSessionCommands` extension, which
  /// cannot touch the protected `ref`) so the extension's command dispatch
  /// can call them.
  ///
  /// `/settings`: close the view, then land on the Settings tab through the
  /// app-level navigation provider.
  Future<void> openSettingsTab() async {
    await _onClose?.call();
    ref.read(homeNavigationProvider.notifier).openSettings();
  }

  /// `/themes`: re-theme the whole app live through the app-level actions;
  /// `null` is a no-op (the choice stays persisted).
  void themeModeChanged() {
    ref.read(appActionsProvider).onThemeModeChanged?.call();
  }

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

  /// The bounded history window plus the live state the incremental event
  /// updates keep over it (behavior change #3, issue #712): the window itself
  /// and its live maps (the id→index map, the tool→index map, the compaction
  /// marker's index), the part-boundary buffers, the compaction flag, and the
  /// context gauge. The module owns the reseed, so no stale index survives an
  /// eviction. The one port it takes is [onChanged]: this notifier's
  /// [_notify], so an incremental update re-renders the panel exactly where
  /// the former event-handling code called `_notify`.
  late final EventWindow _window = EventWindow(onChanged: _notify);

  List<SessionMessage> get messages => _window.messages;

  List<PermissionRequest> _pending = const [];
  List<PermissionRequest> get pending => _pending;

  /// The session's pending question forms (issue #50), the agent's
  /// `question` tool.
  List<QuestionForm> _questions = const [];
  List<QuestionForm> get questions => _questions;

  /// This session's undelivered prompts (issue #778): sent while the bridge
  /// was unreachable, persisted client-side, shown as pending until
  /// cancelled or replayed (#779). Only this session's entries — the store
  /// holds every session's, filtered on load.
  List<PendingPrompt> _pendingPrompts = const [];
  List<PendingPrompt> get pendingPrompts => _pendingPrompts;

  /// Uniqueness suffix for queued prompt ids (paired with the timestamp).
  int _pendingPromptSeq = 0;

  /// True while a pending-prompt replay (issue #779) is in flight: a second
  /// reconnection signal during a replay must not re-send the same queue.
  bool _replayingPendingPrompts = false;

  /// A durable-seq gap for this session was seen (the event stream's
  /// reconnect evidence): the next successful authoritative read
  /// ([_normalize]) is a proof the bridge answers again, so the pending
  /// queue replays after it. Stays set across failed reads until one
  /// succeeds.
  bool _replayPendingAfterGap = false;

  /// Loads this session's persisted pending prompts from the settings store.
  void _loadPendingPrompts() {
    _pendingPrompts = _settings?.pendingPromptsFor(id) ?? const [];
  }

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
  bool get compacting => _window.compacting;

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

  /// The tokens the last model call sent to the model (issue #122), moved by
  /// `session.step.ended` (the module owns the gauge).
  int? get contextUsed => _window.contextUsed;

  /// The session's live model throughput (issues #415, #534): a
  /// [ValueNotifier] the header's speed chip listens to, so a `step.speed`
  /// event re-renders the chip ALONE and not the whole panel. The phase
  /// drives the chip's text; `idle` (null/null) hides it.
  late final ValueNotifier<SpeedState> _speed = ValueNotifier(const (
    phase: 'idle',
    prefill: null,
    decode: null,
    estimated: false,
  ));
  ValueNotifier<SpeedState> get speed => _speed;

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
  StreamSubscription<void>? _reconnectedSub;

  /// A reconnect resync queued while a normalize or the initial load is in
  /// flight (issue #797): runs once when the in-flight work lands.
  bool _resyncQueued = false;

  /// The pending-delta flush in flight, or `null` between flushes. The
  /// buffers it applies live in the [EventWindow]; the timer and the scroll
  /// compensation stay with the view.
  Timer? _flush;

  static const Duration _flushPeriod = Duration(milliseconds: 48);

  /// True while a turn-boundary re-fetch (normalize) is in flight.
  bool _normalizing = false;

  /// The history generation (issue #124): bumped whenever an authoritative
  /// read replaces the history. An older page fetched under an older
  /// generation is stale and is dropped rather than blindly prepended.
  int _historyGeneration = 0;

  /// True while a lazy older-page load is in flight (issue #124).
  bool _loadingOlder = false;

  /// True while an in-view find navigation (issue #767) is moving the
  /// viewport: the scroll listener must not pull in an older page, so the
  /// find never expands the loaded window it searches.
  bool _findNavigating = false;

  void setFindNavigating(bool value) => _findNavigating = value;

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

  /// The `/` menu and its commands plus the `@` mention menu (issue #713):
  /// the module owns the merged command catalog, the `@` menu's skill / file
  /// rows and their per-token file search, the menu definitions, the
  /// committed mentions, and the picked row's dispatch. The notifier routes
  /// the prompt bar's menu surface to it ([menus], [onMenuOpened],
  /// [mentions], [commandBusy]) and feeds the dispatch the [CommandMenuPorts]
  /// bag ([_commandPorts]).
  late final CommandMenu _menu = CommandMenu(onChanged: _notify);
  List<SlashCommand> get commands => _menu.commands;
  List<PromptMenuDefinition> get menus => _menu.menus;
  List<PromptMention> get mentions => _menu.mentions;
  bool get commandBusy => _menu.commandBusy;

  /// A menu is open (issue #56): routes the open to the command menu, which
  /// fetches the project's custom commands and (on a fresh open) the
  /// session's skills.
  void onMenuOpened(bool fresh) {
    _menu.onMenuOpened(
      fresh: fresh,
      client: _client,
      sessionId: id,
      alive: () => _alive,
      rebuildMenus: _buildMenus,
    );
  }

  /// The `@` menu's rows for [token] (issue #58), through the command menu's
  /// per-token file search.
  Future<List<PromptMenuRow>> mentionRows(String token) =>
      _menu.mentionRows(token, client: _client, sessionId: id);

  /// The prompt bar's menus (issue #56), one per trigger, with the command
  /// menu's ports bound: the `@` menu's row provider ([mentionRows]) and the
  /// `/` row's dispatch ([runCommand]).
  void _buildMenus() {
    _menu.l10n = _l10n;
    _menu.buildMenus(rowsFor: mentionRows, run: runCommand);
  }

  /// The session facts and notifier ports the command dispatch reads and
  /// calls (the [CommandMenuPorts] bag the command menu's dispatch runs
  /// through — issue #713): the data-layer reads, the render bump and the
  /// disposal guard, the scroll the `/timeline` command drives, the turn
  /// operations the service commands' writes trigger, the title and theme
  /// ports, the view's ports, the navigation ports, and the process ports
  /// behind `/exit` and `/debug` (issue #285 — the view-injected ones, the
  /// real process calls as the defaults).
  CommandMenuPorts _commandPorts() => (
    client: _client!,
    sessionId: id,
    detail: () => _detail,
    messages: () => messages,
    notify: _notify,
    alive: () => _alive,
    scroll: _scroll,
    setStick: (atBottom) => _stick = atBottom,
    setAtBottom: (atBottom) => _atBottom = atBottom,
    normalize: _normalize,
    turnActive: () => turnActive,
    stopTurn: stopTurn,
    rename: setRouteTitle,
    themeMode: () => _settings?.themeMode,
    setThemeMode: (mode) => _settings?.themeMode = mode,
    applyTheme: themeModeChanged,
    snackBar: _snackBar,
    dialog: _dialog,
    pick: _pick,
    openSettings: openSettingsTab,
    closeView: () async => _onClose?.call(),
    newSession: _onNewSession,
    exitApp: () => (_exitApp ?? exitApp)(),
    osLabel: () => (_osLabel ?? osLabel)(),
  );

  /// Runs the row the user picked from the `/` menu (issue #46): the command
  /// menu's dispatch, through the ports bag.
  Future<void> runCommand(SlashCommand command, String argument) =>
      _menu.runCommand(command, argument, _commandPorts());

  /// The images committed to the prompt by Ctrl+V pastes (issue #72), in
  /// paste order.
  List<PromptPendingImage> _images = const [];
  List<PromptPendingImage> get images => _images;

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
    _loadPendingPrompts();
    _menu.l10n = _l10n;
    _buildMenus();
    _prompt.addListener(_onPromptCleared);
    _scroll.addListener(_onScroll);
    // The shared source may be re-bound (a reconnect re-seeds the app-level
    // provider): re-subscribe to the new source rather than listening to a
    // dead one (the former didUpdateWidget streamsChanged branch).
    // A re-bound bridge (the base moved, null -> a repository) is a
    // reconnection (issue #779): replay any queued prompts through the
    // existing send path. The initial bind does not fire this listener, so
    // opening a session never replays on its own.
    ref.listen(sessionsProvider, (previous, next) {
      if (previous == null && next != null) {
        unawaited(replayPendingPrompts());
      }
    });
    ref.listen(eventsSourceProvider, (previous, next) {
      if (previous != next) {
        _listenToStreams();
        // A new event source is the stream reconnecting (issue #779).
        if (next != null) unawaited(replayPendingPrompts());
      }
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
    _reconnectedSub?.cancel();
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
    _reconnectedSub?.cancel();
    _reconnectedSub = null;
    final source = _source;
    final stream = source?.events;
    if (stream != null) {
      _eventsSub = stream.listen(_onEvent);
    }
    final gaps = source?.gaps;
    if (gaps != null) {
      _gapsSub = gaps.listen(_onGap);
    }
    final reconnected = source?.reconnected;
    if (reconnected != null) {
      _reconnectedSub = reconnected.listen(_onReconnected);
    }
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
    if (!_findNavigating &&
        position.pixels >= position.maxScrollExtent - _olderLoadMargin) {
      _loadOlder();
    }
    // Behavior change #3: the reader is back at the newest end — evict the
    // loaded older pages down to the window bound (reversible through the
    // cursor; never done while the reader is scrolled up, i.e. not atBottom).
    if (atBottom) _window.evict();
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

  // ── The initial state ─────────────────────────────────────────────────────
  Future<void> _loadInitial() async {
    // Pending prompts (issue #778) show even when the bridge is unreachable
    // and the initial load below fails — they are client-side state.
    _loadPendingPrompts();
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    if (client == null) {
      if (!_alive || token != _sessionLoadToken) return;
      _loadError = _l10n.t(AppStringKey.cannotReachBridge);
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
      _window.dropStreamed();
      _detail = results.first as SessionDetail;
      _installTurn(results[1] as MessagePage);
      _pending = results[2] as List<PermissionRequest>;
      _questions = results[3] as List<QuestionForm>;
      _loading = false;
      _window.seedContextUsed();
      _reconcileTurnActive(results.first as SessionDetail);
      _notify();
      // The newest message is the list's anchor (offset 0), so the open lands
      // on it for free — no settle, no crawl.
      _stick = true;
      if (_resyncQueued) {
        _resyncQueued = false;
        unawaited(_normalize());
      }
    } on SessionsRepositoryError catch (e) {
      if (!_alive || token != _sessionLoadToken) return;
      _loadError = e.statusCode == 0
          ? _l10n.t(AppStringKey.cannotReachBridge)
          : _l10n.fmt(AppStringKey.couldNotLoadSessionStatus, {
              'status': e.statusCode,
            });
      _loading = false;
      _notify();
    } catch (_) {
      if (!_alive || token != _sessionLoadToken) return;
      _loadError = _l10n.t(AppStringKey.couldNotLoadSession);
      _loading = false;
      _notify();
    }
  }

  /// Resyncs the open session on foreground return (issue #795): the
  /// authoritative re-fetch ([_normalize]) the turn boundaries and durable
  /// gaps already run — detail, current turn, permissions and questions,
  /// reconciling the turn's active state and timers — without switching
  /// sessions or relaunching. The bridge does not replay missed events, so
  /// a turn that ended (or a permission / question that arrived) while
  /// backgrounded would otherwise stay stale until a later event lands.
  /// Marking the re-fetch as reconnect evidence also replays any queued
  /// prompts once it succeeds, exactly as a durable-seq gap does; the
  /// [_normalizing] guard and the [_alive] / token checks in [_normalize]
  /// keep a duplicate or disposed resync from writing state.
  void resyncOnForeground() {
    if (!_alive || _loading) return;
    _replayPendingAfterGap = true;
    unawaited(_normalize());
  }

  /// The row's copy button (issue #198).
  Future<void> copyMessage(int index) async {
    final list = messages;
    if (index < 0 || index >= list.length) return;
    final text = messagePlainText(list[index]);
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!_alive) return;
    _snackBar(_l10n.t(AppStringKey.copiedMessage));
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
      if (_alive) {
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotStopTurnDetail, {
            'detail': _describe(e),
          }),
        );
      }
      return false;
    } finally {
      if (_alive) {
        _stopBusy = false;
        _notify();
      }
    }
  }

  /// A bridge failure in one line, for a snackbar.
  String _describe(SessionsRepositoryError e) => e.statusCode == 0
      ? _l10n.t(AppStringKey.unreachable)
      : _l10n.fmt(AppStringKey.statusLabel, {'status': e.statusCode});

  // ── The view-facing render facts ──────────────────────────────────────────
  /// The turn facts a [TurnFacts] is derived from (issue #283): the view
  /// builds its row projections from these each build (a pure derivation — the
  /// view renders the projections and classifies nothing).
  TurnFacts turnFacts() => TurnFacts(
    messages: messages,
    turnActive: turnActive,
    liveMessageIds: _window.liveMessageIds,
    compacting: _window.compacting,
    compactionIndex: _window.compactionIndex,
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
