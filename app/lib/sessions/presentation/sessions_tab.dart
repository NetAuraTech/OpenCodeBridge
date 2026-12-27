import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app/app_providers.dart';
import '../../core/ui/centered_message.dart';
import '../../core/ui/locale.dart';
import '../../fs/fs_providers.dart';
import '../../fs/fs_repository.dart';
import '../../settings/settings_providers.dart';
import '../../settings/settings_repository.dart';
import '../../notify/deep_link.dart';
import '../../notify/deep_link_target.dart';
import 'structured/structured_session_panel.dart';
import '../events_client.dart';
import '../model/session.dart';
import '../sessions_providers.dart';
import '../sessions_repository.dart';
import 'cost_aggregates_panel.dart';
import 'home_list_state.dart';
import 'move_to_orb_dialog.dart';
import 'new_project_dialog.dart';
import 'session_list.dart';

/// The responsive breakpoint (issue #133): at or above this many logical
/// pixels the sessions sidebar is a persistent, collapsible column (issues
/// #131/#132); below it the sidebar stops occupying layout space — the detail
/// pane fills the width and the sidebar opens as an overlay drawer from the
/// top bar (with a scrim behind it). Driven by the layout width, not device
/// metrics, so it behaves like a responsive website and is testable at any
/// surface size. 600 covers phone-sized screens (Android first, e.g. ~360
/// logical wide in portrait) while still fitting the two panes side by side
/// on a phone held in landscape (~600+).
const double kSessionsSidebarBreakpoint = 600;

/// The width the overlay drawer occupies on narrow screens (issue #133): the
/// same 320 the persistent sidebar column takes on wide screens.
const double kSessionsDrawerWidth = 320;

/// The narrow drawer's slide time (issue #133): the drawer's list is always
/// in the tree (parked off-screen when closed), so the open is a pure
/// position animation — this duration is the whole perceived cost of the
/// open. 200 ms, the repo's micro-motion pace (see the structured view's
/// in-flow animations).
const Duration kDrawerSlideDuration = Duration(milliseconds: 200);

/// The Sessions tab: the home list (spec section 5 endpoint 1, section 6,
/// orbs section 9.2).
///
/// Shows every session of the shared opencode service, grouped by project
/// (collapsible), newest first, with the active indicator and a per-session
/// archive (non-destructive, issue #235) and delete action. Archived rows
/// are hidden from the default **Active** surface and collected under the
/// **Archived** surface (a render filter over the same rows, no bridge
/// change). Tapping any row — archived or not — opens the structured view
/// (spec §6). The global New project button (issue #54) opens a filesystem
/// browser that
/// creates a session at the directory you pick; each project group carries a
/// New session button of its own that creates in that project directly. Both
/// create the session on the shared service and open its structured view.
///
/// The rows stay flat: orb sessions are plain rows wearing a **tappable orb
/// chip** (state dot + orb name) — tapping the chip reports the orb id
/// through [onOrbChipTapped] so the Orbs tab can highlight the card (the
/// session → orb navigation, spec §9.2). Host sessions (no orb) wear a muted
/// "host" label. No per-orb subgroups, no filter banner.
///
/// Riverpod (ADR-0011, issue #467): the tab reads the bridge's sessions
/// repository from the app-level kept-alive [sessionsProvider] (replacing the
/// hand-rolled `client` threading and the `apiBase` / `auth` / `settings`
/// constructor params), the filesystem from [fsProvider], the **one shared
/// SSE source** from [eventsSourceProvider] (replacing the tab-owned events
/// client and the `onEventSource` threading — the app root owns the
/// connection's lifetime, the foreground reconnection, and the desktop
/// sounds' subscription), and the app settings from [appSettingsProvider]. The tab's own data state (the load lifecycle, the
/// action markers, the side facts the rows read against) lives in the
/// tab-scoped [sessionsTabControllerProvider]; the list pane is the
/// [SessionList] widget, fed from the controller and wiring the intents back
/// to it and the tab's own UI side-effects. The constructor-injection fakes
/// the tests used map one-to-one onto overrides of those providers.
class SessionsTab extends ConsumerStatefulWidget {
  const SessionsTab({super.key, this.repoIdentity});

  /// Resolves a checkout directory's repo identity (spec #407, T1:
  /// `owner/repo` from the checkout's `origin` remote, `null` on any failure =
  /// not armable). Injectable so a test stands in for the git read; the
  /// production default is the built-in git reader.
  final Future<String?> Function(Directory directory)? repoIdentity;

  @override
  ConsumerState<SessionsTab> createState() => _SessionsTabState();
}

class _SessionsTabState extends ConsumerState<SessionsTab>
    with WidgetsBindingObserver {
  /// The tab's per-tab controller (ADR-0011, tab scope): the load lifecycle,
  /// the action markers, and the side facts the rows read against. The rows
  /// themselves live in its [HomeListState] module.
  SessionsTabController get _controller =>
      ref.read(sessionsTabControllerProvider.notifier);

  /// The tab's per-tab data state (the controller's provider value): the load
  /// lifecycle's flags, the last load error, the action markers, and the side
  /// facts the rows render from.
  SessionsTabState get _state => ref.read(sessionsTabControllerProvider);

  /// The bridge's sessions API (issue #467): the app-level kept-alive
  /// [sessionsProvider] — seeded by the app root at the current bridge base —
  /// `null` when there is no bridge to talk to.
  SessionsRepository? get _client => ref.read(sessionsProvider);

  /// The bridge's filesystem API (issue #54's "New project" picker), `null`
  /// when there is no bridge to browse.
  FsRepository? get _fs => ref.read(fsProvider);

  /// The app's settings (issue #49, #132, #407): the app-level kept-alive
  /// [appSettingsProvider], `null` until the root seeds it — in which case the
  /// features that read it (the sidebar-collapse persistence, the structured
  /// view's `/themes` command) are unavailable.
  SettingsRepository? get _settings => ref.read(appSettingsProvider);

  AppLocalizations get _l10n =>
      AppLocalizations(_settings?.locale ?? AppLocale.english);

  /// The tab's own subscription to [_events] (spec §8): the session-level
  /// events that change *which rows exist* — a spawned/created session, a
  /// title the agent assigns (`session.renamed`), a deletion — and the turn
  /// boundaries that move the active dot. The composite fan-out carries every
  /// service's events on this one stream (issue #95); the detail pane holds
  /// its own subscription for the turn's content.
  StreamSubscription<BridgeEvent>? _eventsSub;
  StreamSubscription<void>? _reconnectedSub;

  /// The sidebar's collapsed choice (issue #132): restored from the settings
  /// at the launch, persisted on every toggle. Collapsed, the list pane is
  /// gone entirely and the detail takes the full width; only the toggle stays
  /// visible, at the same screen spot in both states.
  bool _sidebarCollapsed = false;

  /// The overlay drawer's open choice (issue #133): transient, on narrow
  /// screens only. It is an overlay, not a layout choice, so it is never
  /// persisted (unlike [_sidebarCollapsed], which only applies to wide
  /// screens); it resets to closed whenever the narrow layout (re)builds.
  bool _drawerOpen = false;

  @override
  void initState() {
    super.initState();
    _sidebarCollapsed = _settings?.sessionsSidebarCollapsed ?? false;
    WidgetsBinding.instance.addObserver(this);
    _attachEvents(ref.read(eventsSourceProvider));
    _bindAfk();
    if (ref.read(sessionsProvider) != null) {
      // The initial load is deferred out of the widget lifecycle: the
      // controller's [load] writes to its provider state, which Riverpod
      // forbids during initState / build. The controller's [build] already
      // reports the load as in-flight (the spinner), so the microtask — the
      // first turn of the event loop, before the next frame — starts it
      // without a flash of the load-failure state.
      scheduleMicrotask(() {
        if (!mounted) return;
        unawaited(_controller.load());
      });
      // A target already on the model (a cold-start tap, issue #24, or a
      // remounted shell re-reading its stable owner, issue #287): the
      // in-flight load opens it when it lands (the tab's load-count
      // listener); when the list is already loaded (a remount) open it now,
      // deferred out of the build phase.
      _openDeepLink();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed || _client == null) return;
    // Android suspends the app (issue #41): on returning to the foreground,
    // go out again, so rows that changed while backgrounded (a session closed
    // on the host, a turn ended) show up on return. The shared event
    // stream's reconnection on resume is the app root's (issue #41); the tab
    // only re-fetches the list. The resync is quiet, coalesced and
    // authoritative (issue #796): it does not wait for an event after the
    // reconnect, keeps the rows on failure, and a stale in-flight load
    // cannot overwrite fresher rows.
    unawaited(_controller.resyncOnForeground());
  }

  /// Opens the provider's deep-link target when it is a session (issue
  /// #24): the detail pane (issue #131), whose banner shows the pending
  /// permission. No-op when there is no session target or the list has not
  /// loaded yet — then the provider keeps holding the target (it is a stable
  /// owner, issue #287) and the next successful load opens it (the tab's
  /// load-count listener calls back here). The consume lands in
  /// [_openDeepLinkRow], the moment the row is actually opened.
  void _openDeepLink() {
    final target = ref.read(deepLinkTargetProvider);
    // A container target is the Docker tab's to open (spec §2): this tab
    // neither opens it nor consumes it, whatever its own list's load state.
    if (target == null || !target.isSession) return;
    final rows = _controller.list.rows;
    if (rows == null) return; // The load is in flight: it opens it.
    _openDeepLinkRow(target.id, rows);
  }

  void _openDeepLinkRow(String id, List<Session> rows) {
    ref.read(deepLinkTargetProvider.notifier).consume();
    final row = rows.where((session) => session.id == id).firstOrNull;
    if (row == null) return; // The session is gone (deleted in the meantime).
    _selectSession(row);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _eventsSub?.cancel();
    _reconnectedSub?.cancel();
    super.dispose();
  }

  /// Attaches (or detaches) the tab's own subscription to the shared event
  /// source (spec §8): the same stream, shared with the app-level listeners
  /// (issue #246's desktop sounds) — one SSE connection serves every
  /// consumer, and the list follows the sessions, not just the open view.
  /// The connection's lifetime is the app-level [eventsSourceProvider]'s,
  /// not the tab's; this only (re)subscribes, which is legal mid-build.
  void _attachEvents(EventSource? source) {
    _eventsSub?.cancel();
    _eventsSub = source?.events.listen(_onBridgeEvent);
    _reconnectedSub?.cancel();
    _reconnectedSub = source?.reconnected.listen(_onReconnected);
  }

  /// A successful SSE reconnect (issue #797): refresh the list even when no
  /// further event arrives.
  void _onReconnected(void _) {
    if (!mounted || _client == null) return;
    unawaited(_controller.resyncOnReconnect());
  }

  /// Hands the git-identity resolver to the tab's controller (spec #407, T6).
  /// The app's mode (the arm toggle is server mode only) and the change
  /// callback (the in-process bridge re-hand) are the controller's to read
  /// from the app-level providers (issue #469): [appModeProvider] and
  /// [appActionsProvider]. Fields only — legal mid-build, so it runs in
  /// [initState] and on every build, and a re-armed shell (a new resolver)
  /// re-points without a rebuild race.
  void _bindAfk() {
    _controller.bindAfk(repoIdentity: widget.repoIdentity);
  }

  /// The list's own reaction to the unified event stream (spec §8): the
  /// event's merged state is the module's to compute (the per-event
  /// semantics live in [HomeListState.applyEvent], which also names its
  /// verdict), so this is the verdict's dispatch: reload the list (the
  /// module reloaded nothing — a missed create, an unknown session),
  /// re-derive the waiting fact (the lookups and their failure posture are
  /// the controller's), or simply rebuild from the merged state (the event
  /// patched a row in place — a title, an active dot, an archived fact, an
  /// order change, an unread mark). The stream carries every service's
  /// events (host and orbs alike, issue #95), and a session id is globally
  /// unique: no service needs naming.
  void _onBridgeEvent(BridgeEvent event) {
    if (!mounted) return;
    final list = _controller.list;
    if (list.rows == null) return; // The initial load is still in flight.
    final verdict = list.applyEvent(event);
    if (verdict == ListStateVerdict.reload) {
      // Coalesced and quiet: the rows stay on screen while the load runs.
      unawaited(_controller.refreshFromEvents());
    } else {
      if (_controller.foregroundRetryPending) {
        // A failed foreground resync retries on the next event, even one
        // merged in place (issue #796): the new row may only arrive with
        // the authoritative re-fetch.
        unawaited(_controller.resyncOnForeground());
      }
      if (verdict == ListStateVerdict.reDeriveWaiting) {
        final id = event.sessionId;
        if (id != null) {
          // The controller patches the row when it disagrees; only then does
          // the tab rebuild (the verdict's rebuild comes from the tab, not
          // from the controller).
          unawaited(
            _controller.setWaiting(id).then((patched) {
              if (patched && mounted) setState(() {});
            }),
          );
        }
      } else {
        // The event was merged in place: rebuild from the module's state.
        setState(() {});
      }
    }
  }

  /// Selects [session] in the detail pane (issue #131): swaps the pane in
  /// place, with no navigator push/pop. The list stays visible. On narrow
  /// screens a selection made from the overlay drawer also closes it, so the
  /// detail shows underneath (issue #133).
  void _selectSession(Session session) {
    if (!mounted) return;
    // The module clears the row's unread mark with the selection (issue
    // #207), from every entry point (row tap, narrow drawer, deep link).
    _controller.list.select(session);
    setState(() => _drawerOpen = false);
  }

  void _clearSelection() {
    if (!mounted) return;
    _controller.list.select(null);
    setState(() {});
  }

  // Multi-selection mode (issue #789): the pick lives in [HomeListState],
  // independent of the detail pane's [selected]; leaving it does not change
  // the single selection.

  void _enterMultiSelection() {
    if (!mounted) return;
    setState(() => _controller.list.enterMultiSelection());
  }

  void _enterMultiSelectionWith(Session session) {
    if (!mounted) return;
    setState(() => _controller.list.enterMultiSelectionWith(session.id));
  }

  void _toggleMultiSelection(Session session) {
    if (!mounted) return;
    setState(() => _controller.list.toggleMultiSelection(session.id));
  }

  void _exitMultiSelection() {
    if (!mounted) return;
    setState(() => _controller.list.exitMultiSelection());
  }

  /// Batch pin (issue #790): pins every picked session through the existing
  /// order endpoint, then leaves the mode on success.
  Future<void> _batchPin() async {
    final ids = _controller.list.multiSelectedIds;
    if (ids.isEmpty) return;
    final result = await _controller.batchPin(ids);
    if (!mounted) return;
    if (result.message != null) {
      _snackBar(result.message!);
      return;
    }
    setState(() => _controller.list.exitMultiSelection());
  }

  /// Batch archive (issue #790): warns first when a picked session is
  /// active (it keeps running while archived); cancelling archives nothing.
  /// On success the mode is left.
  Future<void> _batchArchive() async {
    final list = _controller.list;
    final ids = list.multiSelectedIds;
    if (ids.isEmpty) return;
    if (list.hasActiveMultiSelected) {
      final context = this.context;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_l10n.t(AppStringKey.batchArchiveActiveTitle)),
          content: Text(
            _l10n.fmt(AppStringKey.batchArchiveActiveBody, {
              'count': list.activeMultiSelectedCount,
              'total': ids.length,
            }),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_l10n.t(AppStringKey.cancel)),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_l10n.t(AppStringKey.archive)),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    final result = await _controller.batchArchive(ids, true);
    if (!mounted) return;
    if (result.message != null) {
      _snackBar(result.message!);
      return;
    }
    setState(() => _controller.list.exitMultiSelection());
  }

  /// Batch delete (issue #791): confirms first, always — no session is
  /// deleted without confirmation. Cancelling deletes nothing and keeps
  /// the selection. On success the mode is left.
  Future<void> _batchDelete() async {
    final ids = _controller.list.multiSelectedIds;
    if (ids.isEmpty) return;
    final context = this.context;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          _l10n.fmt(AppStringKey.batchDeleteTitle, {'count': ids.length}),
        ),
        content: Text(
          _l10n.fmt(AppStringKey.batchDeleteBody, {'count': ids.length}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_l10n.t(AppStringKey.delete)),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final result = await _controller.batchDelete(ids);
    if (!mounted) return;
    if (result.message != null) {
      _snackBar(result.message!);
      return;
    }
    setState(() => _controller.list.exitMultiSelection());
  }

  void _snackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    // The shell may have been re-armed (a mode change, a new resolver): the
    // bind is fields only, so re-running it on every build keeps the
    // controller pointed at the current context.
    _bindAfk();
    // The app root rebinds the providers when the bridge is (re)seeded
    // (issue #41): once a repository appears, fetch the list — deferred out
    // of the build, because the controller's load starts with a state write;
    // when the shared source (re)appears, (re)subscribe to it.
    ref.listen<SessionsRepository?>(sessionsProvider, (previous, next) {
      if (next != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_controller.load());
        });
      }
    });
    ref.listen<EventSource?>(eventsSourceProvider, (previous, next) {
      _attachEvents(next);
    });
    // A successful load (its count increment) opens the model's held
    // deep-link target (issue #24, #287). The open runs straight from the
    // load's own continuation (the load settles in a microtask, never
    // mid-build) — like the tab's original load-success open: a target that
    // arrived while the list was loading opens the moment the rows land,
    // before a later frame can hand the shared target to the other tab.
    ref.listen<SessionsTabState>(sessionsTabControllerProvider, (
      previous,
      next,
    ) {
      if (previous?.loadCount == next.loadCount) return;
      _openDeepLink();
    });
    // The deep-link target (issue #24): it arrives as a provider change
    // (issue #287) — open it after the frame so the open never happens
    // mid-build (a push mid-build corrupts the navigator's history, leaving
    // the view with no route back to the list). A container target is the
    // Docker tab's to open, not this tab's.
    ref.listen<DeepLink?>(deepLinkTargetProvider, (previous, next) {
      if (next == null || !next.isSession) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openDeepLink();
      });
    });
    final state = ref.watch(sessionsTabControllerProvider);
    final client = _client;
    if (client == null) {
      return CenteredMessage(
        text: AppLocalizations(
          ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
        ).t(AppStringKey.noBridgeConfigured),
      );
    }
    if (state.loading && _controller.list.rows == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_controller.list.rows == null) {
      final error =
          state.error ?? _l10n.t(AppStringKey.couldNotLoadSessionList);
      return ErrorState(
        message: error,
        onRetry: () => unawaited(_controller.load()),
        retryKey: const ValueKey('sessions-retry'),
        l10n: _l10n,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // Below the breakpoint the sidebar is an overlay drawer (issue #133);
        // at and above it the persistent, collapsible two-pane layout
        // (issues #131/#132) is unchanged.
        if (constraints.maxWidth < kSessionsSidebarBreakpoint) {
          return _buildNarrow(constraints.maxWidth);
        }
        return _buildWide();
      },
    );
  }

  /// The wide (≥ [kSessionsSidebarBreakpoint]) layout: the persistent,
  /// collapsible two-pane layout of issues #131/#132, unchanged by issue
  /// #133. The toggle rail, the list column (when expanded), and the detail
  /// fill the row.
  Widget _buildWide() {
    final list = _buildListPane();
    final detail = _buildDetailPane(showClose: false);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The toggle's own thin column (issue #132): the only thing that
        // survives the collapse, always at the same left edge, so the
        // affordance never moves between the two states.
        _SidebarToggleRail(
          collapsed: _sidebarCollapsed,
          onToggle: _toggleSidebar,
          l10n: _l10n,
        ),
        if (!_sidebarCollapsed) ...[
          SizedBox(
            key: const ValueKey('sessions-list-pane'),
            width: 320,
            child: list,
          ),
          const VerticalDivider(width: 1, thickness: 1),
        ],
        Expanded(
          child: KeyedSubtree(
            key: const ValueKey('sessions-detail-pane'),
            child: detail,
          ),
        ),
      ],
    );
  }

  /// The narrow (< [kSessionsSidebarBreakpoint]) layout (issue #133): the
  /// detail fills the whole width under a top bar, and the sidebar opens as
  /// an overlay drawer (a scrim behind it) from the top bar's toggle.
  ///
  /// The drawer's list is **always in the tree**: closed, it is parked
  /// off-screen to the left; open, it slides in. A drawer that is inserted
  /// only while open rebuilds the whole list (every group, every row) on the
  /// open frame — a perceptible lag on a real list (200+ rows). Keeping it
  /// built means the open is a position animation only, and the list's rows,
  /// group expansion, and scroll offset are simply preserved across
  /// open/close.
  Widget _buildNarrow(double width) {
    // A Stack that fills the space: the detail column underneath, the parked
    // drawer always in it, and — when open — the scrim positioned over the
    // detail (an overlay, so the drawer never takes layout space from it).
    final drawerWidth = min(kSessionsDrawerWidth, width);
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        // The detail fills the screen: the top bar (its toggle) over the
        // full-width detail pane.
        Column(
          mainAxisSize: MainAxisSize.max,
          children: [
            _NarrowTopBar(
              drawerOpen: _drawerOpen,
              onToggle: _toggleDrawer,
              l10n: _l10n,
            ),
            Expanded(
              child: KeyedSubtree(
                key: const ValueKey('sessions-detail-pane'),
                child: _buildDetailPane(showClose: true),
              ),
            ),
          ],
        ),
        if (_drawerOpen)
          // The scrim: a tap anywhere on it closes the drawer without
          // touching the selection (issue #133). It starts below the top bar
          // (like a Material drawer below its AppBar): the top bar stays on
          // top, so the toggle is always reachable (it closes the drawer
          // too), and the drawer never hides the control that dismisses it.
          Positioned(
            top: kToolbarHeight,
            bottom: 0,
            left: 0,
            right: 0,
            child: GestureDetector(
              key: const ValueKey('sessions-drawer-scrim'),
              behavior: HitTestBehavior.opaque,
              onTap: _closeDrawer,
              child: Container(color: Colors.black.withValues(alpha: 0.32)),
            ),
          ),
        // The drawer: the session list over the detail. Always built —
        // off-screen (left: -drawerWidth, clipped by the stack's edge) when
        // closed, slid to the left edge when open. The animation is a
        // position change only: the child subtree is untouched, so opening
        // costs one relayout of the moved node, never a rebuild of the list.
        AnimatedPositioned(
          key: const ValueKey('sessions-drawer'),
          top: kToolbarHeight,
          bottom: 0,
          left: _drawerOpen ? 0 : -drawerWidth,
          width: drawerWidth,
          duration: kDrawerSlideDuration,
          curve: Curves.easeOut,
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            child: _buildListPane(),
          ),
        ),
      ],
    );
  }

  /// Closes the overlay drawer (issue #133). The selection is untouched — a
  /// tap on the scrim (or the toggle) dismisses the overlay without changing
  /// which session the detail shows.
  void _closeDrawer() {
    if (!mounted || !_drawerOpen) return;
    setState(() => _drawerOpen = false);
  }

  /// The top bar's toggle (issue #133): opens the drawer when it is closed
  /// and closes it when it is open. Transient: never persisted, unlike the
  /// wide rail's [_toggleSidebar].
  void _toggleDrawer() {
    if (!mounted) return;
    setState(() => _drawerOpen = !_drawerOpen);
  }

  /// Flips the sidebar's collapsed state and persists the choice (issue
  /// #132), so the next launch restores it. The selection is untouched: the
  /// detail pane carries through the collapse untouched.
  void _toggleSidebar() {
    setState(() => _sidebarCollapsed = !_sidebarCollapsed);
    final settings = _settings;
    if (settings != null) settings.sessionsSidebarCollapsed = _sidebarCollapsed;
  }

  Widget _buildListPane() {
    final state = ref.watch(sessionsTabControllerProvider);
    final client = _client;
    return SessionList(
      l10n: _l10n,
      state: state,
      list: _controller.list,
      onNewProject: _newProject,
      onCreateInProject: _createInProject,
      onToggleSurface: _toggleArchivedSurface,
      onSearchChanged: _onSearchChanged,
      onStatusChanged: _onStatusChanged,
      onAfkArmState: _controller.afkArmState,
      onAfkArmed: _onAfkArmed,
      onEnterMultiSelection: _enterMultiSelection,
      onEnterMultiSelectionWith: _enterMultiSelectionWith,
      onToggleMultiSelection: _toggleMultiSelection,
      onExitMultiSelection: _exitMultiSelection,
      onBatchPin: client == null ? null : _batchPin,
      onBatchArchive: client == null ? null : _batchArchive,
      onBatchDelete: client == null ? null : _batchDelete,
      onSelect: client == null ? null : _selectSession,
      onDelete: _confirmDelete,
      onArchive: client == null
          ? null
          : (session) => _archiveSession(session, true),
      onUnarchive: client == null
          ? null
          : (session) => _archiveSession(session, false),
      onMoveToOrb: _moveToOrb,
      onExportWorkspace: _exportWorkspace,
      // The session → orb navigation (spec §9.2): the chip reports the orb
      // id to the app-level navigation provider, which switches to the Orbs
      // tab and highlights the card (issue #469 — no shell callback).
      onOrbChipTapped: (orbId) =>
          ref.read(homeNavigationProvider.notifier).orbChipTapped(orbId),
      onStop: client == null ? null : _stopTurn,
      onPin: client == null ? null : _setPin,
      onShowCosts: client == null ? null : _showCosts,
      onRefresh: _controller.load,
    );
  }

  Widget _buildDetailPane({required bool showClose}) {
    final session = _controller.list.selected;
    if (session == null || _client == null) {
      return CenteredMessage(
        key: const ValueKey('sessions-detail-empty'),
        text: _l10n.t(AppStringKey.selectSession),
      );
    }
    return StructuredSessionPanel(
      key: const ValueKey('sessions-detail-panel'),
      sessionId: session.id,
      // The home-list row's orb stamp (issue #761): an orb session's
      // user-role rows are the host's (the dispatch / steers / relayed
      // answers ride the prompt seam), so the panel attributes them to the
      // Host instead of the human. A host session (null stamp) is unchanged.
      onOrb: session.orb != null,
      title: session.title.isNotEmpty ? session.title : session.location,
      onNewSession: _newProject,
      onClose: _clearSelection,
      showCloseButton: showClose,
    );
  }

  /// The global new-project flow (issue #54): browse the host's filesystem
  /// one level at a time, then "Create here" — the dialog creates the session
  /// at the directory on screen (it shows the create's busy state itself),
  /// and this opens the new session's structured view.
  Future<void> _newProject() async {
    final client = _client;
    final fs = _fs;
    if (client == null || fs == null || _state.newSessionBusy) return;
    final session = await showDialog<Session>(
      context: context,
      builder: (context) => NewProjectDialog(
        fs: fs,
        onCreate: client.createInDirectory,
        l10n: _l10n,
      ),
    );
    if (session == null || !mounted) return; // The user cancelled.
    final result = await _controller.openNewSession(session);
    final created = result.session;
    if (!mounted || created == null) return;
    _selectSession(created);
  }

  /// Creates a session in the project [projectId] and opens its structured
  /// view (spec §5, fill-in †). The bridge creates the session on the shared
  /// service and records the launch; afterwards the app opens the session's
  /// structured view, in server and client mode alike.
  /// Each project group's New session button creates directly in that
  /// project, no browsing.
  Future<void> _createInProject(String projectId) async {
    final result = await _controller.createInProject(projectId);
    if (!mounted) return;
    final created = result.session;
    if (created != null) {
      _selectSession(created);
    } else if (result.message != null) {
      _snackBar(result.message!);
    }
  }

  Future<void> _confirmDelete(Session session) async {
    final context = this.context;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_l10n.t(AppStringKey.deleteSessionTitle)),
        content: Text(
          _l10n.fmt(AppStringKey.deleteSessionBody, {'title': session.title}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_l10n.t(AppStringKey.delete)),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    final result = await _controller.delete(session.id);
    if (!mounted) return;
    if (result.message != null) _snackBar(result.message!);
  }

  /// The host → orb move (issue #97, spec §2.6): one action, entirely
  /// through the bridge — the target orb is woken (or created, the full
  /// boot) before the move, and the bridge blocks for the whole move. The
  /// session id is preserved, so a re-run over an already-moved session is
  /// the idempotent success; the row shows progress meanwhile. On success
  /// the list re-fetches and the snackbar names the orb.
  Future<void> _moveToOrb(Session session) async {
    if (_client == null || _state.movingId != null) return;
    final name = await showDialog<String>(
      context: context,
      builder: (context) =>
          MoveToOrbDialog(sessionTitle: session.title, l10n: _l10n),
    );
    if (name == null || name.isEmpty || !mounted) return;
    final result = await _controller.moveToOrb(session.id, name);
    if (!mounted) return;
    if (result.message != null) _snackBar(result.message!);
  }

  /// The `docker cp` export (issue #98, spec §3.4): the bridge writes a
  /// lossless tar.gz of the orb's whole workspace (untracked files and `.git`
  /// included) next to the project's local clone and answers with its path —
  /// the snackbar names it. An orb session only; the row shows progress
  /// meanwhile.
  Future<void> _exportWorkspace(Session session) async {
    final result = await _controller.exportWorkspace(session.id, session.orb);
    if (!mounted) return;
    if (result.message != null) _snackBar(result.message!);
  }

  /// The row's Stop (issue #165): interrupts the session's running turn
  /// through the bridge's cancel, on the owning service (host or orb — the
  /// route decides). One request per turn (busy while in flight). On success
  /// the dot goes out on the bridge's `session.turn.cancelled` or the
  /// service's terminal event — neither needs the tab to act. On failure the
  /// reason is the snackbar message and the row keeps its active dot (the
  /// control is offered again to retry).
  Future<void> _stopTurn(Session session) async {
    final result = await _controller.stopTurn(session.id);
    if (!mounted) return;
    if (result.message != null) _snackBar(result.message!);
  }

  /// Flips the home list's surface (issue #235) between **Active** (the
  /// default) and **Archived** (the archived rows). A render filter over the
  /// same fetched rows — no bridge call, no re-fetch; the rows that the
  /// filter shows or hides are the same ones, carrying the same flag. The
  /// filter is the module's ([HomeListState.toggleSurface]).
  void _toggleArchivedSurface() {
    if (!mounted) return;
    setState(() => _controller.list.toggleSurface());
  }

  /// The search query (issue #766): a client-side filter over the loaded
  /// rows — no fetch, no bridge call.
  void _onSearchChanged(String query) {
    if (!mounted) return;
    setState(() => _controller.list.setSearchQuery(query));
  }

  /// The status filter (issue #766): narrows the surface rows by live status
  /// — no fetch, no bridge call.
  void _onStatusChanged(HomeListStatusFilter filter) {
    if (!mounted) return;
    setState(() => _controller.list.setStatusFilter(filter));
  }

  /// The row's Archive / Unarchive (issue #235): the non-destructive exit
  /// beside Delete. Archive hides the session from the Active surface — the
  /// session itself keeps running and stays fully usable per-id (the
  /// research's Q2), and it can be unarchived from the Archived surface.
  /// No destructive confirm (at most a note in the menu); the call does not
  /// re-fetch: the `session.archived` / `session.unarchived` event the route
  /// emits flips the row's flag in place and the surface filter moves it.
  Future<void> _archiveSession(Session session, bool archived) async {
    final result = await _controller.archive(session.id, archived);
    if (!mounted) return;
    if (result.message != null) _snackBar(result.message!);
  }

  /// The row's pin / unpin (issue #238): one action, entirely through the
  /// bridge's order route — pin writes the pin time (the current epoch
  /// millis; the pin time *is* the stored position, so the pinned block
  /// orders by pin time, newest-pinned last), unpin clears it (`null`). The
  /// row shows progress meanwhile, and on success the row moves into the
  /// pinned block (or back to its created-order place) in place — no
  /// refetch. A failed write (a `404`, a network error) is the snackbar
  /// message and leaves the list unchanged, so the control is offered again
  /// to retry.
  ///
  /// The position the row sorts by after a local pin is this device's pin
  /// time. The bridge's `session.order.changed` echo (carrying the same
  /// position) re-sorts to the identical place, so the local patch and the
  /// echo agree — no flap, no double move.
  Future<void> _setPin(Session session) async {
    final position = session.pinned
        ? null
        : DateTime.now().millisecondsSinceEpoch;
    final result = await _controller.setPin(session.id, position);
    if (!mounted) return;
    if (result.message != null) {
      _snackBar(result.message!);
    } else if (result.changed) {
      // The in-place patch moved the row: re-render from the module's state.
      setState(() {});
    }
  }

  /// Opens the cost-aggregates view (issue #780) over the loaded rows.
  Future<void> _showCosts() async {
    final client = _client;
    if (client == null) return;
    final rows = _controller.list.rows ?? const <Session>[];
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        key: const ValueKey('cost-aggregates-dialog'),
        child: SizedBox(
          width: 560,
          height: 520,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(_l10n.t(AppStringKey.sessionCosts))),
                    IconButton(
                      key: const ValueKey('cost-aggregates-close'),
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: CostAggregatesPanel(
                    l10n: _l10n,
                    client: client,
                    rows: rows,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Flips a project group's arming (spec #407, T6): the controller persists
  /// the set and hands the fresh settings to the in-process bridge; the tab
  /// re-renders afterwards (the persistence's flip is not state the
  /// controller owns).
  Future<void> _onAfkArmed(String projectId, bool armed) async {
    await _controller.toggleAfkArmed(projectId, armed);
    if (mounted) setState(() {});
  }
}

/// The sidebar's toggle button (issue #132), shared by the wide rail and the
/// narrow top bar (issue #133): the same affordance in both modes — the same
/// key, the same chevron icon, and the same tooltip — so the control reads
/// the same whether it collapses the persistent column (wide) or opens and
/// closes the overlay drawer (narrow).
class _SidebarToggle extends StatelessWidget {
  const _SidebarToggle({
    required this.collapsed,
    required this.onToggle,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// True when the sidebar is not shown (the icon points outward): the wide
  /// rail's collapsed state, or the narrow drawer's closed state.
  final bool collapsed;

  final VoidCallback onToggle;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('sessions-sidebar-toggle'),
    tooltip: collapsed
        ? l10n.t(AppStringKey.expandSidebar)
        : l10n.t(AppStringKey.collapseSidebar),
    icon: Icon(collapsed ? Icons.chevron_right : Icons.chevron_left),
    onPressed: onToggle,
  );
}

/// The sidebar toggle's rail (issue #132): a thin fixed-width column that is
/// present in both states, so the toggle sits at the same screen spot whether
/// the sidebar is open or closed. When the sidebar is collapsed it is the
/// only thing of the list pane that remains visible — no icons rail, no
/// status dots.
class _SidebarToggleRail extends StatelessWidget {
  const _SidebarToggleRail({
    required this.collapsed,
    required this.onToggle,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// The rail's width (and the toggle's): the detail pane starts right of it
  /// in both states, so collapsing never moves the toggle.
  static const double width = 48;

  /// True when the sidebar is collapsed (the icon points outward).
  final bool collapsed;

  final VoidCallback onToggle;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Align(
      alignment: Alignment.topCenter,
      child: _SidebarToggle(
        collapsed: collapsed,
        onToggle: onToggle,
        l10n: l10n,
      ),
    ),
  );
}

/// The narrow (phone-sized) top bar (issue #133): the drawer's toggle over
/// the full-width detail, so the session list is one tap away without taking
/// layout space. The toggle reuses the wide rail's affordance
/// ([_SidebarToggle]). When the drawer is open the bar's toggle shows the
/// "collapse" state and closes it, so it always stays reachable (the drawer
/// and its scrim sit below this bar, never over it).
class _NarrowTopBar extends StatelessWidget {
  const _NarrowTopBar({
    required this.drawerOpen,
    required this.onToggle,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// True while the overlay drawer is open (the toggle shows the "collapse"
  /// state and closes it).
  final bool drawerOpen;

  final VoidCallback onToggle;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    elevation: 4,
    child: SizedBox(
      height: kToolbarHeight,
      child: Row(
        children: [
          _SidebarToggle(
            collapsed: !drawerOpen,
            onToggle: onToggle,
            l10n: l10n,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l10n.t(AppStringKey.sessions),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
