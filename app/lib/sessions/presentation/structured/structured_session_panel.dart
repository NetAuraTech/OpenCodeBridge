// The structured view of one session (issue #468, the client track's P12b
// decomposition of the old `ui/structured_view.dart` into the sessions
// domain's presentation) — the THIN HOST of the decomposition.
//
// The open session's live state (the bounded history window, the live maps,
// the pending lists, the turn tick and retry poll, the event handling) lives
// in the per-session autoDispose notifier `liveSessionProvider(sessionId)`
// (`live_session.dart`); the render pieces live in the extracted siblings
// (cost bar, message list and its rows, the pending panels, the prompt bar,
// the pick dialog). This host is only the seam that binds the context-bound
// ports the notifier has no `BuildContext` for — the pick dialog, the
// snackbar, the modal info dialog, the clipboard image reader — plus the
// layout: the AppBar, the cost bar, the (lazy, reversed) message list with
// its SelectionArea, the pending panels, and the prompt bar.
//
// The panel is embeddable (issue #130): it renders its own header and
// surface and assumes nothing about owning the screen — it can sit in a
// full-screen route (through [StructuredSessionScreen]) or inside an
// arbitrary parent widget (a right-hand pane of a `Row`). Its lifecycle is
// bound to the provider's disposal scope (the window rides it: when the last
// consumer leaves, the notifier is torn down — timers, subscriptions, the
// prompt controller, the speed notifier), and a session switch is a family
// recreation (a fresh notifier, the old one auto-disposes). The navigation
// commands that used to close the view call [onClose] instead of assuming a
// navigator pop.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/ui/centered_message.dart';
import '../../../core/ui/clipboard_image.dart';
import '../../../core/ui/locale.dart';
import '../../../settings/settings_providers.dart';
import '../../model/row_projection.dart';
import '../../model/turn_stats.dart';
import 'cost_bar.dart';
import 'find_bar.dart';
import 'in_view_find.dart';
import 'live_session.dart';
import 'message_row.dart';
import 'pending_prompt_panel.dart';
import 'permission_banner.dart';
import 'pick_dialog.dart';
import 'prompt_bar.dart';
import 'question_panel.dart';
import 'structured_session_screen.dart';

/// The clipboard-image contract the view's `imageReader` port and the
/// structured-view tests consume (issue #72) lives in its own module (issue
/// #285). Re-exported from the host (the old `ui/structured_view.dart`'s
/// re-export, kept with the view moved).
export '../../../core/ui/clipboard_image.dart'
    show ClipboardImage, ClipboardImageRead, ClipboardImageReader;

/// The structured view of one session (spec §6: *External* → structured
/// view): the message history with the tools in flight, the live cost bar,
/// and the prompt input enabled at any time (spec §5, endpoint 7: a mid-turn
/// prompt is queued by the service with `delivery: steer`).
///
/// The panel is embeddable (issue #130): it renders its own header and
/// surface and assumes nothing about owning the screen — it can sit in a
/// full-screen route (through [StructuredSessionScreen]) or inside an
/// arbitrary parent widget (a right-hand pane of a `Row`). Its lifecycle —
/// the event subscription, the scroll, the pending permission banner — is
/// bound to the per-session notifier's disposal scope, and the navigation
/// commands that used to close the view call [onClose] instead of assuming a
/// navigator pop.
///
/// The view is event-driven (spec §8): while a turn runs,
/// `session.text.delta` / `session.reasoning.delta` grow the in-flight
/// message token by token, `session.tool.*` update its tool cards,
/// `session.usage.updated` moves the cost bar from the payload, and
/// `session.step.ended` records the context the model call used. The turn
/// boundary (`session.execution.*`) re-fetches the service's authoritative
/// state. The events arrive on the app's shared event source (one SSE
/// connection serves the whole app, issue #467) and are filtered to this
/// session by the notifier.
class StructuredSessionPanel extends ConsumerStatefulWidget {
  const StructuredSessionPanel({
    super.key,
    required this.sessionId,
    this.onOrb = false,
    required this.title,
    this.onNewSession,
    this.onClose,
    this.showCloseButton = false,
    this.imageReader,
    this.clock,
    this.exitApp,
    this.osLabel,
  });

  /// The session to view (the bridge's `/api/sessions/{id}` family).
  final String sessionId;

  /// True when the viewed session lives on an orb (issue #761): the
  /// structured view attributes the user-role rows to the host (`Host`)
  /// instead of the human (`You`) — the orb_spawn dispatch, the
  /// orb_message steers, and the relayed question answers all ride the
  /// prompt seam into an orb session as plain user text, and no human-
  /// typing path exists inside one. The openers that know the home-list
  /// row's orb stamp pass it here; the default `false` (a host session)
  /// keeps the "You" label.
  final bool onOrb;

  /// The session's title, shown in the app bar.
  final String title;

  /// The `/` menu's navigation commands (`/new`, `/sessions`, `/open`,
  /// `/settings`, `/clear`): the screen closes and the app runs the flow.
  /// `null` leaves the command in the menu but a no-op (the menu still opens).
  final FutureOr<void> Function()? onNewSession;

  /// Closes this view (issue #130): what the navigation commands (`/new`,
  /// `/sessions`, `/open`, `/clear`, `/settings`) do before running the
  /// flow behind them. The full-screen route wires it to the navigator
  /// pop; an embedded pane wires it to whatever dismisses the pane, or
  /// `null` when closing is not a thing the panel can do (the flow then
  /// runs with the view kept in place).
  final FutureOr<void> Function()? onClose;

  /// Shows an explicit close/back control in the header when [onClose] is
  /// wired (issue #131): used by a narrow two-pane layout that toggles
  /// between the list and the detail in place (no navigator push/pop).
  /// `false` leaves the route's auto-implied back button to do the work on
  /// a pushed screen.
  final bool showCloseButton;

  /// Reads the clipboard's image on Ctrl+V in the prompt bar (issue #72),
  /// or `null` for the default desktop-Linux reader (`xclip` / `wl-paste`).
  /// Injectable so the view's tests can fake the read.
  final ClipboardImageReader? imageReader;

  /// The wall-clock for the live turn's ticking duration (issue #122);
  /// injectable so the view's tests can drive the tick deterministically.
  /// Defaults to the real clock (the notifier's bound default).
  final DateTime Function()? clock;

  /// The `/exit` local command's effect (issue #285): the notifier calls
  /// this instead of `exit(0)` directly. `null` for the real hard exit
  /// (the domain's `process_ports.exitApp`); injectable so a test can record
  /// the call without killing the process.
  final void Function()? exitApp;

  /// The OS label the `/debug` local command shows (issue #285): the
  /// notifier reads this instead of `Platform.operatingSystem` directly.
  /// `null` for the real platform's label (`process_ports.osLabel`);
  /// injectable so a test can pin a value.
  final String Function()? osLabel;

  @override
  ConsumerState<StructuredSessionPanel> createState() =>
      _StructuredSessionPanelState();
}

class _StructuredSessionPanelState extends ConsumerState<StructuredSessionPanel>
    with WidgetsBindingObserver {
  /// The message list's `SelectionArea` focus node (issue #197).
  ///
  /// The `SelectionArea` is built as a `SelectableRegion`, whose `Focus` node
  /// would otherwise join the default Tab-traversal cycle. That stole focus
  /// away from the prompt field on Tab (the mode/variant toggles, the menu
  /// close) once a turn's messages were on screen. `skipTraversal: true` keeps
  /// the region focusable for selection (a long-press or programmatic
  /// `requestFocus` still reaches it) while leaving it out of the Tab cycle,
  /// so the prompt bar's key handling keeps the keys it always had.
  final FocusNode _selectionFocus = FocusNode(skipTraversal: true);

  // ── In-view find (issue #767): searches the loaded window only ───────────
  final TextEditingController _findController = TextEditingController();
  final FocusNode _findFocus = FocusNode(debugLabel: 'structured-find');
  // The Ctrl+F ancestor Focus's node: skipTraversal keeps Tab's focus
  // navigation (and the prompt bar's Tab handling) untouched.
  final FocusNode _findPanelFocus = FocusNode(
    skipTraversal: true,
    debugLabel: 'structured-find-panel',
  );
  bool _findOpen = false;
  int _findOrdinal = -1;
  int _findNavGeneration = 0;

  /// Stable per-row keys so a find navigation can `ensureVisible` a row
  /// once the lazy list has built it.
  final Map<int, GlobalKey> _rowKeys = {};

  GlobalKey _rowKeyFor(int index) => _rowKeys.putIfAbsent(index, GlobalKey.new);

  LiveSession get _session =>
      ref.read(liveSessionProvider(widget.sessionId).notifier);

  List<int> _findMatches() =>
      findMatchIndices(_session.messages, _findController.text);

  void _openFind() {
    if (_findOpen) return;
    setState(() {
      _findOpen = true;
      _findOrdinal = -1;
    });
    _findController.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocus.requestFocus();
    });
  }

  void _closeFind() {
    _findNavGeneration++;
    _session.setFindNavigating(false);
    setState(() {
      _findOpen = false;
      _findOrdinal = -1;
    });
    _findController.clear();
  }

  void _onFindQueryChanged(String _) {
    final matches = _findMatches();
    setState(() => _findOrdinal = matches.isEmpty ? -1 : 0);
    if (matches.isNotEmpty) _navigateToFindOrdinal(0);
  }

  void _stepFind(int step) {
    final matches = _findMatches();
    if (matches.isEmpty) return;
    final next = stepFindOrdinal(matches, _findOrdinal, step);
    if (next < 0) return;
    setState(() => _findOrdinal = next);
    _navigateToFindOrdinal(next);
  }

  void _navigateToFindOrdinal(int ordinal) {
    final matches = _findMatches();
    if (ordinal < 0 || ordinal >= matches.length) return;
    final generation = ++_findNavGeneration;
    _session.setFindNavigating(true);
    // Re-anchor at the newest end first, then step upward one viewport at
    // a time until the target row is built (the lazy list only builds what
    // is on screen), so navigation never depends on an unbuilt row.
    final scroll = _session.scroll;
    if (scroll.hasClients) scroll.position.jumpTo(0.0);
    _navigateStep(generation, matches[ordinal]);
  }

  void _navigateStep(int generation, int messageIndex) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || generation != _findNavGeneration) return;
      final context = _rowKeys[messageIndex]?.currentContext;
      if (context != null) {
        await Scrollable.ensureVisible(context, alignment: 0.5);
        if (mounted && generation == _findNavGeneration) {
          _session.setFindNavigating(false);
        }
        return;
      }
      final scroll = _session.scroll;
      if (!scroll.hasClients) {
        _navigateStep(generation, messageIndex);
        return;
      }
      final position = scroll.position;
      if (position.pixels >= position.maxScrollExtent) {
        // The whole window is built and the target is still absent: give
        // up rather than spin.
        _session.setFindNavigating(false);
        return;
      }
      position.jumpTo(
        (position.pixels + position.viewportDimension).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
      _navigateStep(generation, messageIndex);
    });
  }

  KeyEventResult _onFindKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyF &&
        HardwareKeyboard.instance.isControlPressed) {
      if (!_findOpen) _openFind();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) return;
    // Returning to the foreground (issue #795): the open session resyncs
    // through the notifier — the panel has the BuildContext / lifecycle,
    // the notifier owns the re-fetch. The tab-level re-fetch on resume
    // (SessionsTab) only refreshes the list; the shared SSE stream's
    // reconnection is the app root's.
    _session.resyncOnForeground();
  }

  @override
  void deactivate() {
    super.deactivate();
    // The panel is leaving the tree (the session's detail pane is dropped,
    // the whole tab is torn down). Release the message list's selection
    // focus now, while the element is still active, instead of letting
    // `FocusNode.dispose` fire the unfocus from `detach` later, deep in the
    // unmount sweep: the change is marked only and lands in a microtask
    // after the frame, when the focus scope's dependent bookkeeping is
    // already consistent (issue #429 — the
    // `InheritedElement.notifyClients` "descendant" assert, the
    // focus/notification overlap). A no-op when the region holds no focus
    // and no request is pending.
    _selectionFocus.unfocus(
      disposition: UnfocusDisposition.previouslyFocusedChild,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _selectionFocus.dispose();
    _findController.dispose();
    _findFocus.dispose();
    _findPanelFocus.dispose();
    super.dispose();
  }

  /// The modal info dialog (the notifier's `_dialog` port, distinct from the
  /// snackbar): the local `/help`, `/debug`, the service's `/btw` and the
  /// payload commands render here — a title and a scrollable, selectable
  /// body; [mono] uses a monospace body (a payload).
  void _dialog(String title, String text, bool mono) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: mono
                  ? const TextStyle(fontFamily: 'monospace', fontSize: 12)
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant StructuredSessionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The route's title (the old State's didUpdateWidget title sync, ported):
    // on a session switch the fresh notifier (the family recreation) binds
    // the title in build (bindInitialTitle); a same-session route-title
    // change is followed only while the notifier's title still equals the
    // old route title — a `/rename` (which changes the notifier's title)
    // stops the follow, so a later route-title change does not undo the
    // rename. (The stream re-listen the old State did here is the
    // notifier's own ref.listen on the shared source.)
    if (widget.sessionId != oldWidget.sessionId) return;
    if (widget.title != oldWidget.title) {
      final session = ref.read(liveSessionProvider(widget.sessionId).notifier);
      if (session.title == oldWidget.title) {
        session.setRouteTitle(widget.title);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Watch the notifier's render version (its `state`) so the host rebuilds
    // on every live update, and read the notifier itself for the ports and
    // the render facts (the family's provider exposes the notifier through
    // `.notifier`; `watch` returns the int render version).
    ref.watch(liveSessionProvider(widget.sessionId));
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final session = ref.read(liveSessionProvider(widget.sessionId).notifier);
    // Bind the view's context-bound ports onto this session's notifier on
    // every build (idempotent field sets; no render bump), so a re-armed
    // shell (a new clock, a new exit port) re-points without a rebuild
    // race. A test's constructor-injection fakes map one-to-one onto the
    // bound values (the app-level provider overrides for the data layer).
    session.bind(
      clock: widget.clock,
      exitApp: widget.exitApp,
      osLabel: widget.osLabel,
      onNewSession: widget.onNewSession,
      onClose: widget.onClose,
      // The PickDialog site (the `pick` port's showDialog): the dialog route
      // mounts under the hoisted ProviderScope (issue #590), but its `hint`
      // closure is ref-free (the command layer passes pure data accessors),
      // so the hoist is a no-op for the dialog itself — the build-time `ref`
      // reads in the panel above are the ones the hoist fixes.
      pick:
          <T extends Object>(
            String title,
            List<T> items,
            String Function(T item) label,
            String? Function(T item)? hint,
          ) {
            if (!mounted) return null;
            return showDialog<T>(
              context: context,
              builder: (dialogContext) => PickDialog<T>(
                title: title,
                items: items,
                label: label,
                hint: hint,
              ),
            );
          },
      snackBar: (message) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      },
      dialog: _dialog,
      imageReader: widget.imageReader,
    );
    // The route's title, one-time (a fresh notifier per session, the family
    // recreation): bind it into the notifier on the first build. The
    // same-session route-title follow lives in [didUpdateWidget] (the old
    // State's title sync, ported).
    if (session.title == '') {
      session.bindInitialTitle(widget.title);
    }
    // The row projections, computed once per build (issue #283): the role
    // classification, the in-flow lines, the per-Turn footer (issue
    // #121/#124) and its live flag, the in-flight flags, and the copy-key
    // eligibility of every row — a pure derivation of the history and the
    // turn facts, so the render is identical with or without an event
    // stream (the no-events reopen and the live+normalize render agree
    // after the boundary). The item builder below renders the projections
    // and classifies nothing.
    final projections = computeRowProjections(session.turnFacts());
    final messages = session.messages;
    // The header outcome chip's verdict (issue #157): the newest closing
    // idle marker's outcome — the authoritative per-turn verdict — so a
    // failed turn shows `failed` instead of the previous turn's stale
    // `succeeded` from the session-level detail. The notifier's normalize
    // re-fetches the history at every turn boundary, so this tracks live.
    final chipOutcome = latestTurnOutcome(
      messages,
      detailOutcome: session.detail?.outcome,
    );
    // In-view find (issue #767): computed over the loaded window only.
    final findMatches = _findOpen
        ? findMatchIndices(messages, _findController.text)
        : const <int>[];
    final findCountLabel = findMatches.isEmpty
        ? (_findController.text.trim().isEmpty
              ? l10n.findCount(0, 0)
              : l10n.t(AppStringKey.noMatches))
        : l10n.findCount(
            (_findOrdinal < 0 || _findOrdinal >= findMatches.length
                    ? 0
                    : _findOrdinal) +
                1,
            findMatches.length,
          );
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.surface,
      child: Focus(
        focusNode: _findPanelFocus,
        onKeyEvent: _onFindKeyEvent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppBar(
              // The header is a fixed band: nothing ever scrolls *under*
              // it, and the chat list below must not drive its background
              // (issue #938). The M3 AppBar tracks a `scrolledUnder`
              // state: the Scaffold wraps its body in a
              // `ScrollNotificationObserver`, the app bar listens to it,
              // and the reversed chat list is a depth-0 descendant
              // scrollable — every scroll of the history (and every live
              // re-anchor, jump-to-end or window eviction) flips the
              // state. The state reads the list's metrics (`extentAfter >
              // 0` on the reversed axis), so the band's background rode on
              // the history's length and the scroll position: in dark mode
              // it toggled between `colorScheme.surface` (near-black) and
              // `colorScheme.surfaceContainer` (gray) — the toggle issue
              // #938 reports. Pin the background and the elevations (the
              // state would otherwise raise the elevation to 3): the band
              // renders the panel's surface in every state, in both
              // themes.
              backgroundColor: colorScheme.surface,
              elevation: 0,
              scrolledUnderElevation: 0,
              title: Text(
                session.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              leading: widget.showCloseButton && widget.onClose != null
                  ? IconButton(
                      icon: const Icon(Icons.arrow_back),
                      tooltip: l10n.t(AppStringKey.back),
                      onPressed: widget.onClose,
                    )
                  : null,
              automaticallyImplyLeading: !widget.showCloseButton,
            ),
            if (_findOpen)
              FindBar(
                l10n: l10n,
                controller: _findController,
                focusNode: _findFocus,
                countLabel: findCountLabel,
                onChanged: _onFindQueryChanged,
                onNext: () => _stepFind(1),
                onPrevious: () => _stepFind(-1),
                onClose: _closeFind,
              ),
            Expanded(
              child: session.loading
                  ? const Center(child: CircularProgressIndicator())
                  : session.loadError != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          session.loadError!,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        CostBar(
                          l10n: l10n,
                          detail: session.detail,
                          contextUsed: session.contextUsed,
                          speed: session.speed,
                          outcome: chipOutcome,
                        ),
                        Expanded(
                          // The chat list and the prompt bar share the height
                          // left by the cost bar: with the keyboard up on
                          // a phone, the open command menu shrinks rather
                          // than the prompt being pushed off screen. The
                          // prompt bar is capped at this height so its
                          // command menu can flex to fit (a non-flex column
                          // child otherwise gets unbounded height and its
                          // inner Flexible would never shrink).
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              // The pending panels (the question forms and the
                              // permission requests) sit in the chat region's
                              // layout flow, between the list and the prompt bar
                              // (issue #205): they occupy their own space, the
                              // list shrinks from the bottom to make room, and no
                              // space is left behind when none is pending. Their
                              // combined height is capped at ~half the region
                              // (the height the LayoutBuilder measures here) so a
                              // tall form still leaves the prompt bar and a
                              // healthy slice of the list visible; the panel
                              // content scrolls internally beyond the cap.
                              final panelCap = constraints.maxHeight / 2;
                              final panelsPending =
                                  session.questions.isNotEmpty ||
                                  session.pending.isNotEmpty;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: Stack(
                                      children: [
                                        Positioned.fill(
                                          // Lazy, reversed chat list: the newest message is
                                          // the anchor (offset 0, the bottom of the screen),
                                          // so the open lands on the newest for free — no
                                          // settle, no crawl. Only the visible messages
                                          // build and lay out; the earlier ones are pulled
                                          // in as the user scrolls up through the history.
                                          // The history itself is the notifier's bounded
                                          // sliding window (behavior change #3): the newest
                                          // N parsed messages plus what the reader is
                                          // actively reading, evicted only from the oldest
                                          // end and only while the reader is at the newest
                                          // end, reversibly through the cursor.
                                          //
                                          // Wrapped in a SelectionArea (issue #197): every
                                          // message's text — the markdown bodies, the tool
                                          // card's input/output, the compaction summary — is
                                          // rendered as selectable text in one region that
                                          // spans the whole list, so a single selection can
                                          // run from a user message through an assistant
                                          // answer and the tool card in the middle. The copy
                                          // carries the rendered plain text (no markdown
                                          // markup). The floating controls below (jump-to-end,
                                          // the question panel, the permission banner) sit
                                          // outside the area and keep their own gestures.
                                          child: SelectionArea(
                                            focusNode: _selectionFocus,
                                            child: ListView.builder(
                                              controller: session.scroll,
                                              reverse: true,
                                              padding:
                                                  const EdgeInsets.fromLTRB(
                                                    16,
                                                    8,
                                                    16,
                                                    8,
                                                  ),
                                              itemCount: messages.isEmpty
                                                  ? 1
                                                  : messages.length,
                                              itemBuilder: (context, index) {
                                                if (messages.isEmpty) {
                                                  return CenteredMessage(
                                                    text: l10n.t(
                                                      AppStringKey
                                                          .noMessagesYet,
                                                    ),
                                                  );
                                                }
                                                // The list is reversed (newest at the anchor), so
                                                // map the list index back to the
                                                // chronological history index. The
                                                // row's projection (issue #283) was
                                                // computed once for the build: this
                                                // builder renders it — it holds no
                                                // role classification of its own.
                                                final i =
                                                    messages.length - 1 - index;
                                                final projection =
                                                    projections[i];
                                                return MessageRow(
                                                  l10n: l10n,
                                                  key: _rowKeyFor(i),
                                                  projection: projection,
                                                  onOrb: widget.onOrb,
                                                  onCopy: () =>
                                                      session.copyMessage(i),
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                        // The user scrolled up (or the initial settle hasn't
                                        // reached the end yet): float the jump-to-end button
                                        // over the list, above the pending panels.
                                        if (!session.atBottom)
                                          Positioned(
                                            right: 12,
                                            bottom: 12,
                                            child: FloatingActionButton.small(
                                              key: const ValueKey(
                                                'structured-jump-to-end',
                                              ),
                                              tooltip: l10n.t(
                                                AppStringKey.goToEnd,
                                              ),
                                              onPressed: session.jumpToEnd,
                                              child: const Icon(
                                                Icons.vertical_align_bottom,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  // The pending question forms (issue #50) and
                                  // permission requests (issue #62), in the chat
                                  // region's layout flow (issue #205): they occupy
                                  // their own space between the list and the
                                  // prompt bar — the list shrinks from the bottom
                                  // to make room, and no space is left behind when
                                  // none is pending. They stack with each other
                                  // (not over one another), and their combined
                                  // height is capped at ~half the region so a tall
                                  // form still leaves the prompt bar and a healthy
                                  // slice of the list visible (the panel content
                                  // scrolls internally beyond the cap).
                                  if (panelsPending)
                                    ConstrainedBox(
                                      key: const ValueKey(
                                        'structured-pending-panels',
                                      ),
                                      constraints: BoxConstraints(
                                        maxHeight: panelCap,
                                      ),
                                      child: SingleChildScrollView(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            if (session.questions.isNotEmpty)
                                              QuestionPanel(
                                                l10n: l10n,
                                                pending: session.questions,
                                                onSubmit: (form, answers) =>
                                                    session.submitAnswers(
                                                      form,
                                                      answers,
                                                    ),
                                                onDismiss: (form) => session
                                                    .dismissQuestion(form),
                                                busyId: session.answerBusyId,
                                              ),
                                            if (session.pending.isNotEmpty)
                                              PermissionBanner(
                                                l10n: l10n,
                                                pending: session.pending,
                                                onReply: (request, reply) =>
                                                    session.reply(
                                                      request,
                                                      reply,
                                                    ),
                                                replyBusyId:
                                                    session.replyBusyId,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  // The pending (undelivered) prompts (issue
                                  // #778): persisted client-side, shown per
                                  // session above the prompt bar, cancellable
                                  // before replay.
                                  if (session.pendingPrompts.isNotEmpty)
                                    PendingPromptPanel(
                                      l10n: l10n,
                                      pending: session.pendingPrompts,
                                      onCancel: session.cancelPendingPrompt,
                                    ),
                                  // The prompt bar is capped so its command menu can
                                  // flex to fit (a non-flex column child otherwise
                                  // gets unbounded height and its inner Flexible
                                  // would never shrink). With the pending panels in
                                  // flow (issue #205) it is capped at the space left
                                  // after the panels' cap, so the panels + prompt bar
                                  // never exceed the region (the list absorbs the
                                  // rest); with nothing pending it is capped at the
                                  // full region, exactly as before.
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: panelsPending
                                          ? constraints.maxHeight - panelCap
                                          : constraints.maxHeight,
                                    ),
                                    child: PromptBar(
                                      l10n: l10n,
                                      controller: session.prompt,
                                      onSend: () => session.sendPrompt(),
                                      menus: session.menus,
                                      mentions: [
                                        for (final mention in session.mentions)
                                          mention.text,
                                        for (final image in session.images)
                                          '[Image ${image.label}]',
                                      ],
                                      onMenuOpened: session.onMenuOpened,
                                      onToggleMode: () => session.toggleMode(),
                                      onCycleVariant: () =>
                                          session.cycleVariant(),
                                      onPasteFromClipboard: () =>
                                          session.pasteFromClipboard(),
                                      turnActive: session.turnActive,
                                      onStopTurn: session.stopTurn,
                                      stopBusy: session.stopBusy,
                                      canCancel: session.canCancel,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
