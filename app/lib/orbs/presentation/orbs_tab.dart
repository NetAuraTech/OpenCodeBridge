import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/events/bridge_event.dart';
import '../../core/app/app_providers.dart';
import '../../core/ui/centered_message.dart';
import '../../core/ui/components/action_button.dart';
import '../../core/ui/components/app_card.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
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

/// The two-zone layout's threshold (issue #917): at or above this window
/// width the tab renders the orb cards and the Image presets panel side by
/// side (cards left ~2/3, panel right ~1/3); below it the two stack.
const double twoZoneMinWidth = 720;

/// The gap between the two zones (issue #917) — the app's gap unit
/// ([mockupSpacing]), the one rhythm every gap in the app carries.
const double zoneGap = mockupSpacing;

/// The card grid's column ceiling (the #917 follow-up, the mockup's
/// density): the orb cards read about two per row on a wide surface — the
/// grid never exceeds two columns, whatever the window is wide; the card
/// width still decides one-vs-two on a narrow surface (mobile untouched).
const int maxGridColumns = 2;

/// The page's horizontal padding (issue #917): the header, the zones and
/// the invitation all sit inside it — twice the app's padding unit
/// ([mockupPadding]), the edge every surface's padding derives from.
const double pagePadding = 2 * mockupPadding;

/// The height of the empty card zone (issue #917): the "no orbs yet"
/// message stands in a zone the size of the empty grid.
const double emptyZoneHeight = 160;

/// The Orbs tab (spec section 9, issue #96; the mockup layout of issue
/// #917): a header row — the tab's title and the global rebuild control —
/// over a grid of **workspace cards** (the card is the view of the orb,
/// there is no detail screen), with the image defaults section below. At
/// or above [twoZoneMinWidth] the cards and the Image presets panel stand
/// side by side (cards left ~2/3, panel right ~1/3); below it the two
/// stack.
///
/// Now the Orbs domain's presentation, decomposed (issue #466) into the orb
/// card ([orb_card.dart] — the status pill, the session id, the provenance ·
/// sessions line, the PR badge, and the lifecycle actions on the card
/// itself), the Image presets panel ([image_presets_section.dart]) and the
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
/// The **Image presets** section (spec #846, issue #865) is the right zone
/// of the two-zone layout (issue #917; below the grid when the window is
/// narrow): it lists the stored presets — each row the preset's name and its
/// composition summary — over the tab-scoped autoDispose [orbPresetsProvider],
/// the same bridge API the agent's `orb_presets` tool lists from. The tab
/// keeps that provider alive with a no-op listen and kicks its load off on
/// mount, on the re-entry re-bind, and on refresh (the section widget only
/// renders it).
///
/// The **project image defaults** section (spec #846, issues #872, #917
/// and #931) sits **below the grid**, listing every project with its image
/// default: the invitation mini-cards for the projects without one (the
/// #917 idiom — the #872 persistence contract holds for that state) and
/// the configured cards with their Change action (#931), which re-opens the
/// preset wizard over the project to change its default. The standing
/// surface while projects exist (no dismiss, no snooze). It reads the
/// tab-scoped autoDispose [orbInvitationProvider], which the tab keeps
/// alive with a no-op listen and kicks off on mount, on the re-entry
/// re-bind, and on refresh (the section widget only renders it, and owns
/// its padding — hidden means zero footprint).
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

  /// The tab's localization (the same locale [build] reads), for the action
  /// methods below — the cleanup dialog and its snackbars build outside the
  /// build's scope.
  AppLocalizations get _l10n => AppLocalizations(
    ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
  );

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

  /// The global image rebuild (spec §5.3, issues #92/#879 — the sweep
  /// rebuilds every preset's expected image): the rebuilt images' tags
  /// land in a snackbar.
  Future<void> _rebuildImage() async {
    final message = await _controller.rebuildImage();
    if (message != null) _snackBar(message);
  }

  /// The orphan-image cleanup (issue #934): the scan lists the orphaned
  /// `orb:*` images with their sizes, the confirmation dialog shows exactly
  /// what will go (count, total size, the tag list), and the confirmed tags
  /// are deleted — the daemon's real refusal (an image in use) surfaces in
  /// the snackbar, never swallowed. A failed scan, an empty set, and a
  /// cancelled dialog each end in their own snackbar or nothing.
  Future<void> _cleanupOrphanImages() async {
    final result = await _controller.scanOrphanImages();
    // `null` is the guarded no-op (a scan or cleanup already in flight).
    if (result == null) return;
    if (result.message != null) {
      _snackBar(result.message!);
      return;
    }
    final orphans = result.orphans;
    if (orphans.isEmpty) {
      _snackBar(_l10n.t(AppStringKey.noOrphanImages));
      return;
    }
    final totalBytes = orphans.fold<int>(0, (sum, o) => sum + o.sizeBytes);
    // The scan awaited above; the dialog needs a live context.
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_l10n.t(AppStringKey.orphanImageCleanupTitle)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _l10n.fmt(AppStringKey.orphanImageCleanupBody, {
                'count': _l10n.formatNumber(orphans.length),
                'size': _l10n.formatBytes(totalBytes),
              }),
            ),
            const SizedBox(height: mockupSpacing),
            // The tags about to go, monospaced; a long list is scroll-
            // constrained so the dialog never grows past the window.
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final orphan in orphans)
                      Text(
                        orphan.tag,
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            key: const ValueKey('orbs-orphan-cleanup-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_l10n.t(AppStringKey.cleanup)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final message = await _controller.cleanupOrphanImages([
      for (final orphan in orphans) orphan.tag,
    ]);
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
    // no-op listen — the section below the grid is the provider's watcher,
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
          // The image defaults section re-reads with the grid (issue
          // #872, #931): a project's image default may have been
          // configured elsewhere, and the rows follow the data.
          await ref.read(orbInvitationProvider.notifier).load();
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth;
            final twoZones = maxWidth >= twoZoneMinWidth;
            // The card zone's width: two thirds of the content width (the
            // page padding and the zone gap come off first); the presets
            // panel takes the third that is left (issue #917).
            final cardZoneWidth =
                ((maxWidth - 2 * pagePadding - zoneGap) * 2) / 3;
            // The grid's column count: the wide layout sizes it against
            // the card zone's width, the stacked one against the whole
            // window (the formula the grid always used) — never fewer than
            // one column, never more than the mockup's two-per-row ceiling
            // (the #917 follow-up), and never more columns than cards (an
            // empty column is dead space).
            final fitted = twoZones
                ? _gridColumns(cardZoneWidth)
                : (maxWidth - gridPadding * 3) ~/ cardWidth;
            final rawColumns = fitted > maxGridColumns
                ? maxGridColumns
                : fitted;
            final columns = rawColumns < 1
                ? 1
                : orbs.isEmpty
                ? rawColumns
                : rawColumns > orbs.length
                ? orbs.length
                : rawColumns;
            // The grid's cell extent (the #917 follow-up): the tallest card
            // shown's content height at the cell's inner width — a grid of
            // stopped orbs is as compact as its content (the old fixed cell
            // left a void under their buttons), and a running orb's extra
            // rows still fit. The zone's height is the rows it holds: the
            // whole tab scrolls, the zone never scrolls inside itself.
            final zoneWidth = twoZones
                ? cardZoneWidth
                : maxWidth - 2 * gridPadding;
            final cellInnerWidth =
                (zoneWidth - (columns - 1) * gridPadding) / columns -
                2 * appCardPadding;
            final cardExtent = orbs.isEmpty
                ? 0.0
                : orbs
                      .map(
                        (orb) =>
                            orbCardHeight(orb, state, l10n, cellInnerWidth),
                      )
                      .reduce((a, b) => a > b ? a : b);
            final rows = orbs.isEmpty
                ? 0
                : (orbs.length + columns - 1) ~/ columns;
            final gridHeight = orbs.isEmpty
                ? 0.0
                : rows * cardExtent + (rows - 1) * gridPadding;
            return CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                // The header row (issue #917): the tab's title and the two
                // global image controls — the rebuild sweep (issues #92,
                // #879 — its snackbar names the rebuilt tags) and the
                // orphan-image cleanup (issue #934 — its confirmation
                // dialog lists the orphaned `orb:*` images before the
                // confirmed set is deleted). A Wrap, not a Row: at a narrow
                // width the controls fold onto their own lines instead of
                // overflowing (the FR labels alone measure ~750px at the
                // test font), and the space-between keeps the one-line look
                // at the widths the desktop actually runs. The "shared base
                // image" label beside it is retired (issue #879) — it named
                // the retired all-in-one image, and no replacement copy
                // takes its place.
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      pagePadding,
                      pagePadding,
                      pagePadding,
                      mockupSpacing,
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: mockupSpacing,
                      runSpacing: mockupSpacing,
                      children: [
                        Text(
                          l10n.t(AppStringKey.orbs),
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        // The cleanup keeps the compact style (issue #917's
                        // narrow-window note applies to it too): the longest
                        // label (FR `Nettoyer les images orphelines`) folds
                        // the header onto two lines rather than overflows.
                        ActionButton(
                          buttonKey: const ValueKey('orbs-cleanup'),
                          variant: ActionButtonVariant.outlined,
                          icon: state.cleanupBusy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.cleaning_services, size: 16),
                          compact: true,
                          onPressed: state.cleanupBusy
                              ? null
                              : _cleanupOrphanImages,
                          child: Text(
                            state.cleanupBusy
                                ? l10n.t(AppStringKey.cleaningOrphanImages)
                                : l10n.t(AppStringKey.cleanOrphanImages),
                          ),
                        ),
                        ActionButton(
                          buttonKey: const ValueKey('orbs-rebuild'),
                          variant: ActionButtonVariant.outlined,
                          icon: state.rebuildBusy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.system_update_alt, size: 16),
                          compact: true,
                          onPressed: state.rebuildBusy ? null : _rebuildImage,
                          child: Text(
                            state.rebuildBusy
                                ? l10n.t(AppStringKey.rebuilding)
                                : l10n.t(AppStringKey.rebuildImage),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (twoZones)
                  // The two-zone layout (issue #917): the orb cards left
                  // (~2/3 of the content width), the Image presets panel
                  // right (~1/3). The card zone is sized to its cards; the
                  // panel takes its natural height — the taller of the two
                  // stands, and the whole tab scrolls.
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: pagePadding,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: cardZoneWidth,
                            height: orbs.isEmpty ? emptyZoneHeight : gridHeight,
                            child: orbs.isEmpty
                                ? CenteredMessage(
                                    text: l10n.t(AppStringKey.noOrbsYet),
                                  )
                                : GridView.count(
                                    padding: EdgeInsets.zero,
                                    crossAxisCount: columns,
                                    crossAxisSpacing: gridPadding,
                                    mainAxisSpacing: gridPadding,
                                    mainAxisExtent: cardExtent,
                                    children: [
                                      for (final orb in orbs)
                                        OrbCard(
                                          orb: orb,
                                          onNewSession: _openSession,
                                        ),
                                    ],
                                  ),
                          ),
                          const SizedBox(width: zoneGap),
                          Expanded(child: ImagePresetsSection()),
                        ],
                      ),
                    ),
                  )
                else ...[
                  // The stacked layout (narrow, issue #917): the card grid
                  // — the idiom the grid always used — then the Image
                  // presets panel below it.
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
                          crossAxisCount: columns,
                          crossAxisSpacing: gridPadding,
                          mainAxisSpacing: gridPadding,
                          mainAxisExtent: cardExtent,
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
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        pagePadding,
                        mockupSpacing,
                        pagePadding,
                        0,
                      ),
                      child: ImagePresetsSection(),
                    ),
                  ),
                ],
                // The project image defaults section (spec #846, issues
                // #872 and #931) below the grid (issue #917): every
                // project with its image default, configured or still an
                // invitation. It owns its padding (hidden means zero
                // footprint below the zones).
                const SliverToBoxAdapter(child: InvitationSection()),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The card grid's column count for a zone [width] (issue #917): whole
/// cards per row, never fewer than one — the card width and the grid's
/// cross spacing decide.
int _gridColumns(double width) {
  final columns = (width + gridPadding) ~/ (cardWidth + gridPadding);
  return columns < 1 ? 1 : columns;
}
