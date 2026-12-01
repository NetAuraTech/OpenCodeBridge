import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../access/access_providers.dart';
import '../../access/access_service.dart';
import '../../bridge/events/bridge_event.dart';
import '../../sessions/events_client.dart';
import '../../ui/deep_link_target.dart';
import '../docker_providers.dart';
import '../docker_repository.dart';
import '../model/container.dart';
import 'container_detail.dart';
import 'container_list.dart';
import 'compose_section.dart';

/// The Docker tab (issue #21): the host's container list, each row opening
/// the detail (state, the start/stop/restart actions, the live log stream
/// with a client-side keyword filter). The list and the detail refresh from
/// the bridge's native `docker.container.*` events (spec §8), so neither
/// polls.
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
class DockerTab extends ConsumerStatefulWidget {
  const DockerTab({super.key, this.events, this.deepLinks});

  /// The source of the bridge's unified event stream (spec §8) the tab and
  /// its detail listen to. Defaults to a real [EventsClient] at the
  /// repository's base (owned and disconnected by the tab); tests inject a
  /// scripted source.
  final EventSource? events;

  /// The one-shot deep-link target (issues #24, #287): the model a tapped
  /// notification's link landed on — the container to open in its detail
  /// when the target is one; `null` when this device has no push
  /// registration (or the target is a session, the Sessions tab's). The tab
  /// reads it from the model (not from a widget parameter) and clears it
  /// through [DeepLinkTarget.consume] when it opens it, so a later identical
  /// link is a new event.
  final DeepLinkTarget? deepLinks;

  @override
  ConsumerState<DockerTab> createState() => DockerTabState();
}

class DockerTabState extends ConsumerState<DockerTab>
    with WidgetsBindingObserver {
  /// The event stream source (spec §8) the tab listens to, `null` when there
  /// is no bridge to listen on.
  EventSource? _events;

  /// True when [_events] is this tab's own [EventsClient] (to disconnect in
  /// [dispose]); a provided [EventSource] is owned by the caller.
  bool _ownsEvents = false;

  StreamSubscription<BridgeEvent>? _eventSub;

  /// The repository base the tab last pointed its event stream at; a re-entry
  /// that moves the base re-points the stream and re-fetches.
  Uri? _base;

  /// The Access session this tab's listener is attached to (issue #41);
  /// `null` in server mode or until the app seeds one.
  AccessService? _accessListener;

  /// Guards the deep-link open against double-scheduling across rebuilds
  /// (the open is deferred to a post-frame; the one-shot is consumed there).
  bool _pendingOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final access = ref.read(accessSessionProvider);
    if (access != null) {
      access.addListener(_onAccessState);
      _accessListener = access;
    }
    final repo = ref.read(dockerProvider);
    if (repo != null) {
      _base = repo.base;
      _setupEvents(repo);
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
    // shows up on return.
    _reloadWithToken();
  }

  void _onAccessState(AccessLoginState state) {
    if (state != AccessLoginState.loggedIn) return;
    // The login finished (issue #41): the browser bounce brought the app to
    // the foreground before the token exchange finished, so the foreground
    // re-fetch saw a `401`; now the token is in hand.
    _reloadWithToken();
  }

  /// Re-connects the event stream with the current Access token and
  /// re-fetches both views.
  void _reloadWithToken() {
    final events = _events;
    if (events != null) unawaited(events.reconnect());
    ref.read(dockerTabControllerProvider.notifier).refreshAll();
  }

  /// Opens the model's deep-link target when it is a container (issue #24):
  /// its detail. No-op when there is no container target or the list has not
  /// loaded yet — then the model keeps holding the target (it is a stable
  /// owner, issue #287) and the next successful load opens it. The consume
  /// lands in [_openDeepLinkRow], the moment the detail is actually pushed.
  void _openDeepLink() {
    final target = widget.deepLinks?.target;
    if (target == null) return;
    final rows = ref.read(dockerTabControllerProvider).rows;
    if (rows == null) return; // The load is in flight: it opens it.
    _openDeepLinkRow(target.id, rows);
  }

  void _openDeepLinkRow(String name, List<DockerContainer> rows) {
    widget.deepLinks?.consume();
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
        ),
      ),
    );
    if (mounted) {
      await ref.read(dockerTabControllerProvider.notifier).refreshAll();
    }
  }

  /// Sets up the event source (spec §8): the provided one, or a real
  /// [EventsClient] at [repo]'s base (with its Access header) owned (and
  /// disconnected) by the tab.
  void _setupEvents(DockerRepository repo) {
    _teardownEvents();
    final provided = widget.events;
    if (provided != null) {
      _events = provided;
    } else {
      _events = EventsClient(repo.base, auth: repo.auth);
      _ownsEvents = true;
    }
    unawaited(_events!.connect());
    _eventSub = _events!.events.listen(_onEvent);
  }

  /// Stops the event source, disconnecting it only when the tab owns it.
  void _teardownEvents() {
    final source = _events;
    _events = null;
    _eventSub?.cancel();
    _eventSub = null;
    if (source == null) return;
    if (_ownsEvents) {
      _ownsEvents = false;
      unawaited(source.disconnect());
    }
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
    _accessListener?.removeListener(_onAccessState);
    _teardownEvents();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Re-attach the access listener if the app re-seeds the session (a new
    // tunnel URL, issue #41); the provider's value is the live session.
    final access = ref.watch(accessSessionProvider);
    if (_accessListener != access) {
      _accessListener?.removeListener(_onAccessState);
      access?.addListener(_onAccessState);
      _accessListener = access;
    }
    // A re-entry moves the repository's base (a new tunnel URL / a new server
    // bridge): re-point the event stream and re-fetch both views. Deferred to
    // a post-frame (the re-point and re-fetch are not pure).
    ref.listen<DockerRepository?>(dockerProvider, (previous, next) {
      final base = next?.base;
      if (_base != base) {
        _base = base;
        if (next != null) {
          _setupEvents(next);
          ref.read(dockerTabControllerProvider.notifier).refreshAll();
        } else {
          _teardownEvents();
        }
      }
    });
    final repository = ref.watch(dockerProvider);
    final state = ref.watch(dockerTabControllerProvider);
    // The deep-link target is read from the model (issue #287): it arrives
    // as a model change, which lands here as a widget update during the build
    // phase — open it after the frame so the [Navigator.push] below never
    // happens mid-build. Guarded so it is scheduled once.
    final target = widget.deepLinks?.target;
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
      return const CenteredMessage(
        text: 'No bridge configured. Set the tunnel URL in Settings.',
      );
    }
    if (state.loading && state.rows == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.rows == null) {
      return ErrorState(
        message: state.error ?? 'Could not load the container list.',
        onRetry: () => ref.read(dockerTabControllerProvider.notifier).load(),
      );
    }
    final rows = state.rows!;
    return RefreshIndicator(
      onRefresh: () =>
          ref.read(dockerTabControllerProvider.notifier).refreshAll(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 8),
        children: [
          if (rows.isEmpty) const CenteredMessage(text: 'No containers.'),
          for (final row in rows)
            DockerContainerRow(container: row, onTap: () => _openDetail(row)),
          const SizedBox(height: 12),
          DockerComposeSection(
            projects: state.composeProjects,
            loading: state.composeLoading,
            error: state.composeError,
            reload: () =>
                ref.read(dockerTabControllerProvider.notifier).refreshAll(),
          ),
        ],
      ),
    );
  }
}
