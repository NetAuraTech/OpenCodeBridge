import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../access/access_providers.dart';
import '../../access/access_service.dart';
import '../../bridge/events/bridge_event.dart';
import '../../sessions/events_client.dart';
import '../../sessions/sessions_repository.dart';
import '../../sessions/model/session.dart';
import '../../ui/structured_view.dart';
import '../orbs_providers.dart';
import '../orbs_repository.dart';
import 'new_orb_sheet.dart';
import 'orb_card.dart';

/// The Orbs tab (spec section 9, issue #96): a grid of **workspace cards** —
/// the card is the view of the orb, there is no detail screen.
///
/// Now the Orbs domain's presentation, decomposed (issue #466) into the orb
/// card ([orb_card.dart] — the state dot/word, `project · branch`, the session
/// count, the PR badge, and the lifecycle actions on the card itself) and the
/// create-orb wizard's sheet ([new_orb_sheet.dart]).
///
/// Riverpod (ADR-0011): the tab reads the bridge's orbs repository from the
/// app-level kept-alive [orbsProvider] (replacing the hand-rolled `client`
/// threading and the `apiBase` / `auth` / `access` constructor params), and its
/// per-tab state (the fetched cards, the per-orb session counts, the load
/// flags, the per-action in-flight sets, the in-flight creation, and the
/// highlight) from the tab-scoped [orbsTabControllerProvider] (replacing the
/// hand-rolled `_orbs` / `_sessionCounts` / `_loading` / `_error` / … fields
/// and the `_stoppingIds` / `_wakingIds` / … in-flight sets). The
/// constructor-injection fakes the tests used map one-to-one onto overrides of
/// those providers.
///
/// The shared sessions/SSE wiring is the sessions domain's (its single SSE
/// connection lands in #467/#468): the `sessions` and `events` parameters stay
/// here, defaulted to real clients at the repository's base, so the per-card
/// session count, the wizard's project picker, and the opened structured view
/// keep working unchanged.
class OrbsTab extends ConsumerStatefulWidget {
  const OrbsTab({
    super.key,
    this.sessions,
    this.events,
    this.highlight,
    this.onHighlightConsumed,
  });

  /// The sessions API (the per-card session count, the wizard's project
  /// picker, the opened structured view). Defaults to a real [SessionsRepository]
  /// at the repository's base; tests inject a fake.
  final SessionsRepository? sessions;

  /// The source of the bridge's unified event stream (spec §8) the tab listens
  /// to (the `orb.boot` stage lines). Defaults to a real [EventsClient] at the
  /// repository's base (owned and disconnected by the tab); tests inject a
  /// scripted source.
  final EventSource? events;

  /// The one-shot highlight (the session → orb navigation, spec §9.2): the orb
  /// id whose card to highlight, arriving when the user taps an orb chip in the
  /// Sessions tab. Consumed through [onHighlightConsumed] (which the caller
  /// uses to clear the target, so a later identical tap is a new event);
  /// tapping the highlighted card clears it again.
  final String? highlight;
  final VoidCallback? onHighlightConsumed;

  @override
  ConsumerState<OrbsTab> createState() => OrbsTabState();
}

class OrbsTabState extends ConsumerState<OrbsTab> with WidgetsBindingObserver {
  /// The sessions API (the per-card session count, the wizard's project picker,
  /// the opened structured view), `null` when there is no bridge to count
  /// against.
  SessionsRepository? _sessions;

  /// The event stream source (spec §8), `null` when there is no bridge to
  /// listen on.
  EventSource? _events;

  /// True when [_events] is this tab's own [EventsClient] (to disconnect in
  /// [dispose]); a provided [EventSource] is owned by the caller.
  bool _ownsEvents = false;

  /// The repository base the tab last pointed its event stream at; a re-entry
  /// that moves the base re-points the stream and re-fetches.
  Uri? _base;

  /// The Access session this tab's listener is attached to (issue #41);
  /// `null` in server mode or until the app seeds one.
  AccessService? _accessListener;

  StreamSubscription<BridgeEvent>? _eventsSub;

  OrbsTabController get _controller =>
      ref.read(orbsTabControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _accessListener?.removeListener(_onAccessState);
    _attachAccess(ref.read(accessSessionProvider));
    final repo = ref.read(orbsProvider);
    _bindSessions(repo);
    if (repo != null) {
      _base = repo.base;
      _setupEvents(repo);
      // The initial load (and the initial highlight, when the tab is mounted
      // with one) is deferred out of the widget lifecycle: the tab's per-tab
      // notifier's [OrbsTabController.load] writes to its state, which Riverpod
      // forbids during initState / build. The controller's [build] already
      // reports the load as in-flight (the spinner), so the microtask — the
      // first turn of the event loop, before the next frame — starts the load
      // without a flash of the load-failure state.
      final highlight = widget.highlight;
      scheduleMicrotask(() {
        if (!mounted) return;
        if (highlight != null) _controller.setHighlight(highlight);
        _controller.load();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed || ref.read(orbsProvider) == null) {
      return;
    }
    // On returning to the foreground (Android suspends the app, issue #41),
    // re-fetch: a boot may have finished, a PR may have opened.
    _reloadWithToken();
  }

  void _onAccessState(AccessLoginState state) {
    if (state != AccessLoginState.loggedIn) return;
    // The login finished (issue #41): now the token is in hand.
    _reloadWithToken();
  }

  /// Re-connects the event stream with the current Access token and re-fetches
  /// the list.
  void _reloadWithToken() {
    final events = _events;
    if (events != null) unawaited(events.reconnect());
    unawaited(_controller.load());
  }

  @override
  void didUpdateWidget(covariant OrbsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final highlight = widget.highlight;
    if (highlight != null && highlight != oldWidget.highlight) {
      // The target arrives as a widget update, which runs during the build
      // phase: the provider's state cannot be mutated mid-build, so the
      // highlight is applied after the frame's microtask (before the next
      // paint, so the card is bordered on the following frame), and the
      // consumption is reported after the frame so the shell's setState never
      // happens mid-build.
      scheduleMicrotask(() {
        if (mounted) _controller.setHighlight(highlight);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onHighlightConsumed?.call();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _accessListener?.removeListener(_onAccessState);
    _eventsSub?.cancel();
    _teardownEvents();
    super.dispose();
  }

  /// Attaches (or detaches) the Access session listener (issue #41): the
  /// login finishing re-fetches with the fresh token.
  void _attachAccess(AccessService? access) {
    _accessListener?.removeListener(_onAccessState);
    access?.addListener(_onAccessState);
    _accessListener = access;
  }

  /// Binds (or clears) the sessions API the tab built at the repository's base
  /// (issue #96): the per-card session count, the wizard's project picker, and
  /// the opened structured view read through it. The repository itself comes
  /// from [orbsProvider]; only the sibling sessions client is bound here.
  void _bindSessions(OrbsRepository? repo) {
    _sessions =
        widget.sessions ??
        (repo == null ? null : SessionsRepository(repo.base, auth: repo.auth));
    _controller.bindSessions(_sessions);
  }

  /// Sets up the event source (spec §8): the provided one, or a real
  /// [EventsClient] at the repository's base (with its Access header) owned (and
  /// disconnected) by the tab.
  void _setupEvents(OrbsRepository repo) {
    _teardownEvents();
    final provided = widget.events;
    if (provided != null) {
      _events = provided;
    } else {
      _events = EventsClient(repo.base, auth: repo.auth);
      _ownsEvents = true;
    }
    unawaited(_events!.connect());
    _eventsSub = _events!.events.listen(_onBridgeEvent);
  }

  /// Stops the event source, disconnecting it only when the tab owns it.
  void _teardownEvents() {
    final source = _events;
    if (source == null) return;
    _events = null;
    _eventsSub?.cancel();
    _eventsSub = null;
    if (_ownsEvents) {
      _ownsEvents = false;
      unawaited(source.disconnect());
    }
  }

  /// An `orb.boot` event (data: `{id, line}`) off the stream: the staged boot
  /// log of the orb being created feeds the wizard's sheet, and a
  /// `[orb] stage: <word>` line means the card's state word changed — the cold
  /// list is re-fetched (a handful of fetches per boot, never a poll).
  void _onBridgeEvent(BridgeEvent event) {
    if (event.type != BridgeEventType.orbBoot) return;
    final id = event.data['id'];
    final line = event.data['line'];
    if (id is! String || id.isEmpty) return;
    if (line is! String) return;
    _controller.appendBootLog(id, line);
    if (line.contains(orbStagePrefix)) {
      unawaited(_controller.load());
    }
  }

  /// The FAB: open the create-orb wizard (spec §9.3) as a bottom sheet. The
  /// creation is owned at the tab scope (the [orbsTabControllerProvider]), so
  /// closing the sheet mid-boot lets the creation run to completion.
  void _openWizard() {
    final creation = _controller.beginCreation();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => NewOrbSheet(
        creation: creation,
        sessions: _sessions,
        onStart: (projectId, name) =>
            _controller.startCreation(projectId, name),
      ),
    );
  }

  /// The global image rebuild (spec §5.3): the tag lands in a snackbar.
  Future<void> _rebuildImage() async {
    final message = await _controller.rebuildImage();
    if (message != null) _snackBar(message);
  }

  /// Opens [session] in the structured view (the same view the Sessions tab
  /// opens); when the view closes, the list re-loads.
  Future<void> _openSession(Session session) async {
    final sessions = _sessions;
    if (sessions == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => StructuredSessionScreen(
          sessionId: session.id,
          title: session.title.isNotEmpty ? session.title : session.location,
          client: sessions,
          events: _events?.events,
          gaps: _events?.gaps,
        ),
      ),
    );
    if (mounted) unawaited(_controller.load());
  }

  void _snackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    // Re-attach the access listener if the app re-seeds the session (a new
    // tunnel URL, issue #41); the provider's value is the live session.
    final access = ref.watch(accessSessionProvider);
    if (_accessListener != access) _attachAccess(access);
    // A re-entry moves the repository's base (a new tunnel URL / a new server
    // bridge): re-point the event stream, re-bind the sessions client, and
    // re-fetch. Deferred to a post-frame (the re-point and re-fetch are not
    // pure).
    ref.listen<OrbsRepository?>(orbsProvider, (previous, next) {
      final base = next?.base;
      if (_base != base) {
        _base = base;
        _bindSessions(next);
        if (next != null) {
          _setupEvents(next);
          unawaited(_controller.load());
        } else {
          _teardownEvents();
        }
      }
    });
    final repository = ref.watch(orbsProvider);
    final state = ref.watch(orbsTabControllerProvider);
    if (repository == null) {
      return const CenteredMessage(
        text: 'No bridge configured. Set the tunnel URL in Settings.',
      );
    }
    if (state.loading && state.orbs == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final orbs = state.orbs;
    if (orbs == null) {
      return ErrorState(
        message: state.error ?? 'Could not load the orb list.',
        onRetry: () => _controller.load(),
      );
    }
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        key: const ValueKey('orbs-fab'),
        onPressed: _openWizard,
        tooltip: 'New orb',
        child: const Icon(Icons.add),
      ),
      body: RefreshIndicator(
        onRefresh: () => _controller.load(),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final crossAxisCount =
                (constraints.maxWidth - gridPadding * 3) ~/ cardWidth;
            return CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        TextButton.icon(
                          key: const ValueKey('orbs-rebuild'),
                          onPressed: state.rebuildBusy ? null : _rebuildImage,
                          icon: state.rebuildBusy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.system_update_alt, size: 18),
                          label: state.rebuildBusy
                              ? const Text('Rebuilding…')
                              : const Text('Rebuild image'),
                        ),
                        const Spacer(),
                        Text(
                          'Shared base image',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (orbs.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: CenteredMessage(text: 'No orbs yet.'),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: gridPadding,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount < 1 ? 1 : crossAxisCount,
                        crossAxisSpacing: gridPadding,
                        mainAxisSpacing: gridPadding,
                        mainAxisExtent: cardHeight,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => OrbCard(
                          orb: orbs[index],
                          onNewSession: _openSession,
                        ),
                        childCount: orbs.length,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
