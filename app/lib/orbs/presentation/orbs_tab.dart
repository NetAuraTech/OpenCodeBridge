import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/events/bridge_event.dart';
import '../../core/app/app_providers.dart';
import '../../core/ui/centered_message.dart';
import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../../sessions/events_client.dart';
import '../../sessions/sessions_providers.dart';
import '../../sessions/sessions_repository.dart';
import '../../sessions/presentation/structured/structured_session_screen.dart';
import '../../sessions/model/session.dart';
import '../orb_creation.dart';
import '../orbs_providers.dart';
import '../orbs_repository.dart';
import 'image_presets_section.dart';
import 'invitation_section.dart';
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
/// threading and the `apiBase` / `auth` constructor params), and its
/// per-tab state (the fetched cards, the per-orb session counts, the load
/// flags, the per-action in-flight sets, and the highlight) from the tab-scoped
/// [orbsTabControllerProvider] (replacing the hand-rolled `_orbs` /
/// `_sessionCounts` / `_loading` / `_error` / … fields and the `_stoppingIds`
/// / `_wakingIds` / … in-flight sets). The in-flight create-orb wizard is the
/// tab-scoped autoDispose [orbCreationProvider] (the bottom sheet renders it
/// through `ref.watch`; the tab keeps it alive with a no-op listen, so closing
/// the sheet mid-boot keeps the creation alive). The constructor-injection
/// fakes the tests used map one-to-one onto overrides of those providers.
///
/// The **Image presets** section (spec #846, issue #865) sits between the
/// rebuild row and the card grid: it lists the stored presets — each row the
/// preset's name and its composition summary — over the tab-scoped
/// autoDispose [orbPresetsProvider], the same bridge API the agent's
/// `orb_presets` tool lists from. The tab keeps that provider alive with a
/// no-op listen and kicks its load off on mount, on the re-entry re-bind, and
/// on refresh (the section widget only renders it).
///
/// The **invitation section** (spec #846, issue #872) sits **atop the tab** —
/// above the rebuild row — listing the projects without an image default:
/// the persistent migration invitation (no dismiss, no snooze; its presence
/// follows the data, so it re-appears whenever a project lacks a default).
/// It reads the tab-scoped autoDispose [orbInvitationProvider], which the tab
/// keeps alive with a no-op listen and kicks off on mount, on the re-entry
/// re-bind, and on refresh (the section widget only renders it, and owns its
/// padding — hidden means zero footprint).
///
/// The event stream (spec §8) is the sessions domain's shared source (issue
/// #467): the app-level kept-alive [eventsSourceProvider] — one SSE connection
/// for the whole app — and the tab only subscribes; the connection's lifetime
/// is the provider's, never the tab's. The foreground reconnection is
/// the app root's (issue #41); the tab re-fetches its list. The sessions API
/// (the per-card session count, the wizard's project picker, the opened
/// structured view) is the app-level kept-alive [sessionsProvider] (a real
/// [SessionsRepository] at the repository's base as a fallback); tests
/// override it.
///
/// The one-shot highlight (the session → orb navigation, spec §9.2) is the
/// app-level autoDispose [homeNavigationProvider]'s `orbHighlight` (issue
/// #469): it arrives when the user taps an orb chip in the Sessions tab, and
/// the tab consumes it (clearing it through
/// [HomeNavigation.highlightConsumed]) once the card is highlighted, so a
/// later identical tap is a new event; tapping the highlighted card clears
/// it again (the tab-scoped controller's highlight).
class OrbsTab extends ConsumerStatefulWidget {
  const OrbsTab({super.key});

  @override
  ConsumerState<OrbsTab> createState() => OrbsTabState();
}

class OrbsTabState extends ConsumerState<OrbsTab> with WidgetsBindingObserver {
  /// The sessions API (the per-card session count, the wizard's project picker,
  /// the opened structured view), `null` when there is no bridge to count
  /// against.
  SessionsRepository? _sessions;

  StreamSubscription<BridgeEvent>? _eventsSub;

  OrbsTabController get _controller =>
      ref.read(orbsTabControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final repo = ref.read(orbsProvider);
    _bindSessions(repo);
    _attachEvents(ref.read(eventsSourceProvider));
    if (repo != null) {
      // The initial load (and the initial highlight, when the tab is mounted
      // with one) is deferred out of the widget lifecycle: the tab's per-tab
      // notifier's [OrbsTabController.load] writes to its state, which Riverpod
      // forbids during initState / build. The controller's [build] already
      // reports the load as in-flight (the spinner), so the microtask — the
      // first turn of the event loop, before the next frame — starts the load
      // without a flash of the load-failure state. The mount-path highlight
      // (one already on the app-level navigation provider when the tab is
      // built) is applied here, not consumed: the tab-scoped highlight is the
      // tab's own to clear, and the app-level one-shot stays until the build's
      // listener sees the change (a same-value mount is not a change, so no
      // double-apply).
      final highlight = ref.read(homeNavigationProvider).orbHighlight;
      scheduleMicrotask(() {
        if (!mounted) return;
        if (highlight != null) _controller.setHighlight(highlight);
        _controller.load();
        // The Image presets section's first fetch (issue #865), deferred
        // out of the widget lifecycle like the card load: the tab keeps the
        // provider alive (the no-op listen in [build]), so the load lands
        // on it before the section's first frame.
        ref.read(orbPresetsProvider.notifier).load();
        // The invitation section's first fetch (issue #872), deferred out
        // of the widget lifecycle the same way: the tab keeps the provider
        // alive (the no-op listen in [build]).
        ref.read(orbInvitationProvider.notifier).load();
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
    // re-fetch: a boot may have finished, a PR may have opened. The shared
    // event stream's reconnection on resume is the app root's (issue #41);
    // the tab only re-fetches its list.
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _eventsSub?.cancel();
    super.dispose();
  }

  /// Binds (or clears) the sessions API the tab counts against (issue #96):
  /// the per-card session count, the wizard's project picker, and the opened
  /// structured view read through it. The app-level kept-alive
  /// [sessionsProvider] is the source (the root seeds it at the same base as
  /// the orbs repository); the fallback builds a real [SessionsRepository]
  /// at the orbs repository's base for an injection that binds the orbs side
  /// only.
  void _bindSessions(OrbsRepository? repo) {
    _sessions =
        ref.read(sessionsProvider) ??
        (repo == null ? null : SessionsRepository(repo.base));
    _controller.bindSessions(_sessions);
  }

  /// Attaches (or detaches) the tab's own subscription to the shared event
  /// source (spec §8): one SSE connection serves every consumer. The
  /// connection's lifetime is the app-level [eventsSourceProvider]'s, not the
  /// tab's; this only (re)subscribes, which is legal mid-build.
  void _attachEvents(EventSource? source) {
    _eventsSub?.cancel();
    _eventsSub = source?.events.listen(_onBridgeEvent);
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
  /// creation is owned at the tab scope (the [orbCreationProvider] the tab
  /// keeps alive), so closing the sheet mid-boot lets the creation run to
  /// completion.
  void _openWizard() {
    _controller.beginCreation();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => NewOrbSheet(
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
          // The row carries the orb stamp (the session lives on this card's
          // orb): the structured view attributes its user-role rows to the
          // host (issue #761).
          onOrb: true,
          title: session.title.isNotEmpty ? session.title : session.location,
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
    // The app root rebinds the providers when the bridge is (re)seeded
    // (issue #41): on a re-entry, re-bind the sessions client and re-fetch;
    // when the shared source (re)appears, (re)subscribe to it.
    ref.listen<OrbsRepository?>(orbsProvider, (previous, next) {
      _bindSessions(next);
      if (next != null) {
        unawaited(_controller.load());
        // The re-entry's fresh base re-points the presets read too (issue
        // #865): the section re-fetches over the re-bound repository.
        unawaited(ref.read(orbPresetsProvider.notifier).load());
        // The re-entry's fresh base re-points the invitation read too
        // (issue #872).
        unawaited(ref.read(orbInvitationProvider.notifier).load());
      }
    });
    ref.listen<EventSource?>(eventsSourceProvider, (previous, next) {
      _attachEvents(next);
    });
    // The one-shot orb highlight (the session → orb navigation, spec §9.2):
    // a new highlight on the app-level navigation provider is a chip tap.
    // The listener runs during the build phase, so the highlight is applied
    // after the frame's microtask (before the next paint, so the card is
    // bordered on the following frame), and the consumption is reported after
    // the frame (the provider's state is cleared then, never mid-build).
    ref.listen<HomeNavigationState>(homeNavigationProvider, (previous, next) {
      final highlight = next.orbHighlight;
      if (highlight == null || highlight == previous?.orbHighlight) return;
      scheduleMicrotask(() {
        if (mounted) _controller.setHighlight(highlight);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(homeNavigationProvider.notifier).highlightConsumed();
        }
      });
    });
    // The tab keeps the in-flight creation alive (tab scope, issue #96): a
    // no-op listen — the tab re-renders on nothing, but the provider outlives
    // the sheet, so closing it mid-boot lets the create run to completion.
    // The sheet is the provider's only watcher.
    ref.listen<OrbCreationState>(orbCreationProvider, (previous, next) {});
    // The tab keeps the presets state alive (tab scope, issue #865): a
    // no-op listen — the section below is the provider's watcher, and the
    // tab only keeps it alive across its own mount/re-entry/refresh kicks
    // (the orbCreationProvider pattern above).
    ref.listen<OrbPresetsState>(orbPresetsProvider, (previous, next) {});
    // The tab keeps the invitation state alive (tab scope, issue #872): a
    // no-op listen — the section atop the tab is the provider's watcher,
    // and the tab only keeps it alive across its own kicks.
    ref.listen<OrbInvitationState>(orbInvitationProvider, (previous, next) {});
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final repository = ref.watch(orbsProvider);
    final state = ref.watch(orbsTabControllerProvider);
    if (repository == null) {
      return CenteredMessage(text: l10n.t(AppStringKey.noBridgeConfigured));
    }
    if (state.loading && state.orbs == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final orbs = state.orbs;
    if (orbs == null) {
      return ErrorState(
        message: state.error ?? l10n.t(AppStringKey.couldNotLoadOrbList),
        onRetry: () => _controller.load(),
        retryKey: const ValueKey('orbs-retry'),
        l10n: l10n,
      );
    }
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        key: const ValueKey('orbs-fab'),
        onPressed: _openWizard,
        tooltip: l10n.t(AppStringKey.newOrb),
        child: const Icon(Icons.add),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await _controller.load();
          // The Image presets section re-fetches with the grid (issue
          // #865): the tier is host-global, so a refresh reads it again.
          await ref.read(orbPresetsProvider.notifier).load();
          // The invitation section re-reads with the grid (issue #872): a
          // project's image default may have been configured elsewhere,
          // and the invitation's presence follows the data.
          await ref.read(orbInvitationProvider.notifier).load();
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final crossAxisCount =
                (constraints.maxWidth - gridPadding * 3) ~/ cardWidth;
            return CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                // The invitation section (spec #846, issue #872): the
                // projects without an image default — the persistent
                // migration invitation, atop the tab. It owns its padding
                // (hidden means zero footprint above the rebuild row).
                const SliverToBoxAdapter(child: InvitationSection()),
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
                              ? Text(l10n.t(AppStringKey.rebuilding))
                              : Text(l10n.t(AppStringKey.rebuildImage)),
                        ),
                        const Spacer(),
                        Text(
                          l10n.t(AppStringKey.sharedBaseImage),
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // The Image presets section (spec #846, issue #865): the
                // stored presets with their composition summary, over the
                // same bridge API the agent tool lists from. It sits above
                // the grid and renders whatever the orb list holds (the
                // tier is host-global, not per-project).
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: ImagePresetsSection(),
                  ),
                ),
                if (orbs.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: CenteredMessage(
                      text: l10n.t(AppStringKey.noOrbsYet),
                    ),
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
