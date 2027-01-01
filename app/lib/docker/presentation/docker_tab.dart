import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/events/bridge_event.dart';
import '../../core/ui/centered_message.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../../settings/settings_providers.dart';
import '../../sessions/events_client.dart';
import '../../sessions/sessions_providers.dart';
import '../../notify/deep_link_target.dart';
import '../docker_providers.dart';
import '../docker_repository.dart';
import '../model/container.dart';
import 'container_detail.dart';
import 'container_list.dart';
import 'compose_section.dart';

/// The Docker tab (issue #21): the host's container list, each card opening
/// the detail (state, the start/stop/restart actions, the live log stream
/// with a client-side keyword filter). The list and the detail refresh from
/// the bridge's native `docker.container.*` events (spec §8), so neither
/// polls.
///
/// The tab follows the mockup's redesign language (issue #918, the same
/// pattern as the Orbs tab's header, issue #917): the tab title atop the tab,
/// then the **Containers** section (the cards in the tab's responsive grid)
/// and the **Compose projects** section ([DockerComposeSection]).
///
/// Now the Docker domain's presentation, decomposed (issue #465) into the
/// container list ([container_list.dart]), the container detail
/// ([container_detail.dart]), the live log stream ([log_view.dart]), and the
/// compose section ([compose_section.dart]) — one domain, several pieces.
///
/// Riverpod (ADR-0011): the tab reads the bridge's docker repository from the
/// app-level kept-alive [dockerProvider] (replacing the hand-rolled `client`
/// threading), and its per-tab state (the fetched rows and compose projects,
/// each load's in-flight / last-error flags) from the tab-scoped
/// [dockerTabControllerProvider] (replacing the hand-rolled `_rows` /
/// `_composeProjects` / `_loading` / `_error` / … fields). The constructor-
/// injection fakes the tests used map one-to-one onto overrides of those
/// providers.
///
/// The event stream (spec §8) is the sessions domain's shared source (issue
/// #467): the app-level kept-alive [eventsSourceProvider] — one SSE connection
/// for the whole app — and the tab and its detail only subscribe; the
/// connection's lifetime is the provider's, never the tab's. The foreground
/// reconnection is the app root's (issue #41); the tab re-fetches its
/// views.
class DockerTab extends ConsumerStatefulWidget {
  const DockerTab({super.key});

  @override
  ConsumerState<DockerTab> createState() => DockerTabState();
}

class DockerTabState extends ConsumerState<DockerTab>
    with WidgetsBindingObserver {
  AppLocalizations get _l10n => AppLocalizations(
    ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
  );

  /// The shared event stream source (spec §8, issue #467): the app-level
  /// kept-alive [eventsSourceProvider] — the one SSE connection the whole app
  /// listens to — `null` when there is no bridge to listen on. The provider
  /// owns the connection's lifetime; the tab only subscribes.
  EventSource? get _events => ref.read(eventsSourceProvider);

  StreamSubscription<BridgeEvent>? _eventSub;

  /// Guards the deep-link open against double-scheduling across rebuilds
  /// (the open is deferred to a post-frame; the one-shot is consumed there).
  bool _pendingOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attachEvents(ref.read(eventsSourceProvider));
    final repo = ref.read(dockerProvider);
    if (repo != null) {
      // The initial load is deferred out of the widget lifecycle: the tab's
      // per-tab notifier's [load] / [loadCompose] write to its state, which
      // Riverpod forbids during initState / build. The controller's [build]
      // already reports the loads as in-flight (the spinners), so the microtask
      // — the first turn of the event loop, before the next frame — starts the
      // loads without a flash of the load-failure state. The two views load in
      // parallel (a compose failure never blocks the container list).
      scheduleMicrotask(() {
        if (!mounted) return;
        ref.read(dockerTabControllerProvider.notifier).refreshAll();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed ||
        ref.read(dockerProvider) == null) {
      return;
    }
    // Android suspends the app (issue #41): on returning to the foreground,
    // go out again, so container state that changed while backgrounded
    // shows up on return. The shared event stream's reconnection on resume
    // is the app root's (issue #41); the tab only re-fetches its views.
    ref.read(dockerTabControllerProvider.notifier).refreshAll();
  }

  /// Opens the provider's deep-link target when it is a container (issue
  /// #24): its detail. No-op when there is no container target or the list
  /// has not loaded yet — then the provider keeps holding the target (it is a
  /// stable owner, issue #287) and the next successful load opens it. The
  /// consume lands in [_openDeepLinkRow], the moment the detail is actually
  /// pushed.
  void _openDeepLink() {
    final target = ref.read(deepLinkTargetProvider);
    if (target == null) return;
    final rows = ref.read(dockerTabControllerProvider).rows;
    if (rows == null) return; // The load is in flight: it opens it.
    _openDeepLinkRow(target.id, rows);
  }

  void _openDeepLinkRow(String name, List<DockerContainer> rows) {
    ref.read(deepLinkTargetProvider.notifier).consume();
    final row = rows.where((container) => container.name == name).firstOrNull;
    if (row == null) return; // The container is gone (removed in the meantime).
    unawaited(_openDetail(row));
  }

  /// Opens the detail for [row]: state, the start/stop/restart actions, and
  /// the live log stream. When the detail closes, both views re-load — the
  /// actions could have changed a container the compose section also shows.
  Future<void> _openDetail(DockerContainer row) async {
    final repository = ref.read(dockerProvider);
    if (repository == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => DockerContainerDetailScreen(
          repository: repository,
          container: row,
          events: _events?.events,
          l10n: _l10n,
        ),
      ),
    );
    if (mounted) {
      await ref.read(dockerTabControllerProvider.notifier).refreshAll();
    }
  }

  /// Attaches (or detaches) the tab's own subscription to the shared event
  /// source (spec §8): one SSE connection serves every consumer. The
  /// connection's lifetime is the app-level [eventsSourceProvider]'s, not the
  /// tab's; this only (re)subscribes, which is legal mid-build.
  void _attachEvents(EventSource? source) {
    _eventSub?.cancel();
    _eventSub = source?.events.listen(_onEvent);
  }

  /// A docker container stopped (cleanly) or crashed (non-zero exit): both
  /// views re-fetch so the state and uptime columns stay up to date in the
  /// container list and in the compose section.
  void _onEvent(BridgeEvent event) {
    if (event.type != BridgeEventType.dockerContainerStopped &&
        event.type != BridgeEventType.dockerContainerCrashed) {
      return;
    }
    ref.read(dockerTabControllerProvider.notifier).refreshAll();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _eventSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The app root rebinds the providers when the bridge is (re)seeded
    // (issue #41): once a repository appears, re-fetch both views; when the
    // shared source (re)appears, (re)subscribe to it.
    ref.listen<DockerRepository?>(dockerProvider, (previous, next) {
      if (next != null) {
        ref.read(dockerTabControllerProvider.notifier).refreshAll();
      }
    });
    ref.listen<EventSource?>(eventsSourceProvider, (previous, next) {
      _attachEvents(next);
    });
    final repository = ref.watch(dockerProvider);
    final state = ref.watch(dockerTabControllerProvider);
    // The deep-link target is read from the provider (issue #287): it is
    // re-checked on every build (the target may arrive while the rows are
    // still loading, and the rows may land after it) — open it after the
    // frame so the [Navigator.push] below never happens mid-build. Guarded
    // so it is scheduled once.
    final target = ref.watch(deepLinkTargetProvider);
    if (target != null &&
        target.isContainer &&
        state.rows != null &&
        !_pendingOpen) {
      _pendingOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingOpen = false;
        if (mounted) _openDeepLink();
      });
    }
    if (repository == null) {
      return CenteredMessage(text: _l10n.t(AppStringKey.noBridgeConfigured));
    }
    if (state.loading && state.rows == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.rows == null) {
      return ErrorState(
        message: state.error ?? _l10n.t(AppStringKey.dockerCouldNotLoadList),
        onRetry: () => ref.read(dockerTabControllerProvider.notifier).load(),
        retryKey: const ValueKey('docker-retry'),
        l10n: _l10n,
      );
    }
    final rows = state.rows!;
    return RefreshIndicator(
      onRefresh: () =>
          ref.read(dockerTabControllerProvider.notifier).refreshAll(),
      // The card grids' column counts follow the surface width (issue #918,
      // the Orbs tab's responsive idiom): the container cards flow compact —
      // several per row on a wide surface (the mockup, the #918 follow-up) —
      // the compose section keeps the two-up cap below.
      child: LayoutBuilder(
        builder: (context, constraints) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(top: mockupSpacing),
          children: [
            // The tab header (issue #918, the #917 pattern): the tab title
            // atop the tab, so the Docker and Orbs tabs read consistently.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                _l10n.t(AppStringKey.docker),
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            _sectionTitle(_l10n.t(AppStringKey.dockerSectionContainers)),
            if (rows.isEmpty)
              CenteredMessage(text: _l10n.t(AppStringKey.dockerNoContainers))
            else
              dockerCardGrid(
                maxWidth: constraints.maxWidth,
                cardWidth: dockerCompactCardWidth,
                // The containers' ceiling (the #918 follow-up): four cards
                // per row at most on a wide surface — beyond that the
                // compact cards starve and the row reads as a ticker.
                maxColumns: 4,
                cards: [
                  for (final row in rows)
                    DockerContainerCard(
                      container: row,
                      onTap: () => _openDetail(row),
                      l10n: _l10n,
                    ),
                ],
              ),
            _sectionTitle(_l10n.t(AppStringKey.dockerSectionCompose)),
            DockerComposeSection(
              projects: state.composeProjects,
              loading: state.composeLoading,
              error: state.composeError,
              reload: () =>
                  ref.read(dockerTabControllerProvider.notifier).refreshAll(),
            ),
          ],
        ),
      ),
    );
  }

  /// One section title of the tab (issue #918): the section name above its
  /// cards, aligned with the card grid's edges — the app's gap unit
  /// ([mockupSpacing]) on every side, the one rhythm every gap carries.
  Widget _sectionTitle(String title) => Padding(
    padding: const EdgeInsets.all(mockupSpacing),
    child: Text(
      title,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    ),
  );
}
