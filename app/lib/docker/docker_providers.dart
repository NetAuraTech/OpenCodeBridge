import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'docker_repository.dart';
import 'model/compose_project.dart';
import 'model/container.dart';

part 'docker_providers.g.dart';

/// The app-level, kept-alive home of the bridge's docker data layer
/// (issue #21, ADR-0011): the plain [DockerRepository] (the container list,
/// the start/stop/restart actions, the compose projects, and the live log
/// stream) lives for the app's life, **seeded by the app root** once there is
/// a bridge to point at — the root's imperative boot builds the repository at
/// the current base URI and Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled docker threading** (ADR-0011): the Docker tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(dockerProvider)`. `null` until the root seeds it (no bridge, or
/// the tunnel URL cleared); the `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit) —
/// the [DockerRepository] holds no resources of its own, so there is no
/// teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `dockerProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class Docker extends _$Docker {
  DockerRepository? _bound;

  /// The repository, or `null` until the root seeds it.
  DockerRepository? get repository => _bound;

  @override
  DockerRepository? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds (or clears) the provider from the repository the app root built at
  /// the current base URI, or `null` on a re-entry (server mode, or the tunnel
  /// URL cleared). Replaces the previous binding, so a re-entry never leaves a
  /// consumer pointing at a stale base.
  void bind(DockerRepository? repository) {
    _bound = repository;
    state = repository;
  }
}

/// The Docker tab's per-tab state (ADR-0011, tab scope): the fetched container
/// rows and the compose projects — the data the list and the compose section
/// render — plus each load's in-flight / last-error flags. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's
/// state lives at the scope that owns it instead of on a `State` object that
/// the `IndexedStack`'s keep-alive behaviour would never dispose. The hand-
/// rolled `_rows` / `_composeProjects` / `_loading` / `_error` /
/// `_composeLoading` / `_composeError` fields are replaced by this provider.
///
/// The plain [DockerRepository] is read through the app-level [dockerProvider];
/// this notifier only owns the tab's data state and the loads that populate it
/// (the pull-to-refresh and the detail's re-fetch both drive [refreshAll]).
@Riverpod()
class DockerTabController extends _$DockerTabController {
  /// Set once the provider disposes, so an in-flight load never writes to a
  /// disposed provider (which would throw).
  bool _disposed = false;

  @override
  DockerTabState build() {
    // The repository (if any) is read once for the initial in-flight flags;
    // `ref.read` keeps this notifier from re-building when a re-entry re-seeds
    // the repository (the tab's own listener re-points and re-fetches instead).
    final hasRepository = ref.read(dockerProvider) != null;
    ref.onDispose(() => _disposed = true);
    // No bridge → the tab shows its "no bridge" state and never loads, so the
    // in-flight flags stay false. With a bridge → the tab's (deferred, see the
    // tab's [initState]) initial load is in flight, so show the spinners for
    // the gap rather than flashing the load-failure state.
    return DockerTabState(
      rows: null,
      error: null,
      loading: hasRepository,
      composeProjects: null,
      composeError: null,
      composeLoading: hasRepository,
    );
  }

  bool get _alive => !_disposed;

  void _update(DockerTabState Function(DockerTabState) update) {
    if (!_alive) return;
    state = update(state);
  }

  /// Loads the container list (issue #21). A failure degrades the list only,
  /// never the compose section.
  Future<void> load() async {
    final repository = ref.read(dockerProvider);
    if (repository == null) return;
    // The previous load's error is masked while loading (the tab shows its
    // spinner while a load is in flight), so the start update only flips the
    // in-flight flag.
    _update((s) => s.copyWith(loading: true));
    try {
      final rows = await repository.list();
      if (!_alive) return;
      _update((s) => s.copyWith(rows: rows, loading: false));
    } on DockerRepositoryError catch (e) {
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          error: e.statusCode == 0
              ? 'Cannot reach the bridge.'
              : 'The bridge could not list containers (status ${e.statusCode}).',
          loading: false,
        ),
      );
    } catch (_) {
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          error: 'Could not load the container list.',
          loading: false,
        ),
      );
    }
  }

  /// Loads the compose projects (issue #21 follow-on). Independent of the
  /// container load: a compose failure degrades only the compose section.
  Future<void> loadCompose() async {
    final repository = ref.read(dockerProvider);
    if (repository == null) return;
    // The previous compose error is masked while loading (the compose section
    // shows its loading note while a compose load is in flight).
    _update((s) => s.copyWith(composeLoading: true));
    try {
      final projects = await repository.compose();
      if (!_alive) return;
      _update(
        (s) => s.copyWith(composeProjects: projects, composeLoading: false),
      );
    } on DockerRepositoryError catch (e) {
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          composeError: e.statusCode == 0
              ? 'Cannot reach the bridge.'
              : 'The bridge could not list compose projects '
                    '(status ${e.statusCode}).',
          composeLoading: false,
        ),
      );
    } catch (_) {
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          composeError: 'Could not load the compose projects.',
          composeLoading: false,
        ),
      );
    }
  }

  /// Re-fetches both views of the containers — the list and the compose
  /// projects — so they can never disagree. Used by pull-to-refresh and after
  /// every operation that can change a container's state.
  Future<void> refreshAll() async {
    await load();
    await loadCompose();
  }
}

/// The Docker tab's per-tab data state (see [DockerTabController]): the fetched
/// container rows and the compose projects, each with its load's in-flight
/// flag and last error. Immutable, with [copyWith], so the notifier's updates
/// are plain `state = state.copyWith(...)` and the tab re-renders from
/// `ref.watch`.
class DockerTabState {
  const DockerTabState({
    required this.rows,
    required this.error,
    required this.loading,
    required this.composeProjects,
    required this.composeError,
    required this.composeLoading,
  });

  /// The fetched rows, `null` until the first successful load.
  final List<DockerContainer>? rows;

  /// The last container-list load failure, if any.
  final String? error;

  /// True while a container-list load is in flight.
  final bool loading;

  /// The fetched compose projects, `null` until the first successful compose
  /// load.
  final List<ComposeProject>? composeProjects;

  /// The last compose load failure, if any.
  final String? composeError;

  /// True while a compose load is in flight.
  final bool composeLoading;

  DockerTabState copyWith({
    List<DockerContainer>? rows,
    String? error,
    bool? loading,
    List<ComposeProject>? composeProjects,
    String? composeError,
    bool? composeLoading,
  }) => DockerTabState(
    rows: rows ?? this.rows,
    error: error ?? this.error,
    loading: loading ?? this.loading,
    composeProjects: composeProjects ?? this.composeProjects,
    composeError: composeError ?? this.composeError,
    composeLoading: composeLoading ?? this.composeLoading,
  );
}
