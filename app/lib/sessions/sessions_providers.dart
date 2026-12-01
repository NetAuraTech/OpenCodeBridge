import 'dart:async';
import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../afk/model/repo_identity.dart';
import '../../core/app/app_mode.dart';
import '../../orbs/model/orb.dart';
import '../../orbs/model/project.dart';
import '../../orbs/orbs_providers.dart';
import '../../orbs/orbs_repository.dart';
import '../../settings/settings_providers.dart';
import 'events_client.dart';
import 'model/session.dart';
import 'presentation/home_list_state.dart';
import 'sessions_repository.dart';

part 'sessions_providers.g.dart';

/// The app-level, kept-alive home of the bridge's sessions data layer
/// (issue #467, ADR-0011): the plain [SessionsRepository] (the home list, the
/// per-session detail, the create/move/delete/archive/pin actions) lives for
/// the app's life, **seeded by the app root** once there is a bridge to point
/// at — the root's imperative boot builds the repository at the current base
/// URI and Access header provider, and hands it in here.
///
/// **Replaces the hand-rolled sessions threading** (ADR-0011): the Sessions
/// tab's repository is no longer a field passed down the shell's callback
/// chain; it is the provider's state, and the tab's presentation reads it
/// through `ref.watch(sessionsProvider)`. `null` until the root seeds it (no
/// bridge, or the tunnel URL cleared); the `ref.onDispose` drops the reference
/// when the kept-alive provider goes away (the container tearing down at app
/// exit) — the [SessionsRepository] holds no resources of its own, so there is
/// no teardown to perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `sessionsProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class Sessions extends _$Sessions {
  SessionsRepository? _bound;

  /// The repository, or `null` until the root seeds it.
  SessionsRepository? get repository => _bound;

  @override
  SessionsRepository? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds (or clears) the provider from the repository the app root built at
  /// the current base URI, or `null` on a re-entry (server mode, or the tunnel
  /// URL cleared). Replaces the previous binding, so a re-entry never leaves a
  /// consumer pointing at a stale base.
  void bind(SessionsRepository? repository) {
    _bound = repository;
    state = repository;
  }
}

/// The app-level, kept-alive home of the bridge's **one shared SSE event
/// source** (issue #467, ADR-0011): the single [EventsClient] (spec §8,
/// endpoint 14) lives for the app's life, **seeded by the app root** once
/// there is a bridge to point at, and every consumer — the Sessions tab, the
/// home list, the Docker and Orbs tabs, and the desktop session sounds —
/// listens to *this* stream: one SSE connection serves the whole app, never a
/// per-tab connection.
///
/// The provider owns the connection's lifetime: [bind] connects the source it
/// is handed ([EventSource.connect] is idempotent) and disconnects the
/// previous one on a re-entry (a new base), so a re-entry never leaves a
/// consumer pointed at a stale connection; the `ref.onDispose` disconnects the
/// bound source when the container tears down at app exit.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `eventsSourceProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class EventsSource extends _$EventsSource {
  EventSource? _bound;

  /// The source, or `null` until the root seeds it.
  EventSource? get source => _bound;

  @override
  EventSource? build() {
    // Structural disposal: disconnect the bound source when the kept-alive
    // provider goes away (the container tears down at app exit).
    ref.onDispose(() {
      unawaited(_bound?.disconnect());
      _bound = null;
    });
    return null;
  }

  /// Seeds (or clears) the provider from the source the app root built at the
  /// current base URI, or `null` on a re-entry (server mode, or the tunnel URL
  /// cleared). Connects the new source and disconnects the previous one, so a
  /// re-entry never leaves a consumer pointed at a stale connection; a
  /// re-bind of the identical instance is a no-op.
  void bind(EventSource? source) {
    if (_bound == source) return;
    final previous = _bound;
    _bound = source;
    state = source;
    if (previous != null) unawaited(previous.disconnect());
    if (source != null) unawaited(source.connect());
  }
}

/// A project group's resolved arm state (spec #407, T6): the repo identity the
/// group's checkout resolves to, and whether that identity is armed. [identity]
/// doubles as the armability fact (non-null = armable) and the toggle's label.
/// Two groups of the same repo identity resolve the same identity and thus
/// share one answer.
class AfkArmState {
  const AfkArmState({required this.identity, required this.armed});

  final String identity;

  final bool armed;

  @override
  bool operator ==(Object other) =>
      other is AfkArmState &&
      other.identity == identity &&
      other.armed == armed;

  @override
  int get hashCode => Object.hash(identity, armed);
}

/// The outcome of a Sessions tab row action (issue #467): the user-facing
/// snackbar message, and — for the create flows only — the created session the
/// tab opens in the structured view. `changed` marks an action that patched
/// the home list's merged state in place (the pin write — the tab re-renders
/// from it). `null` for both and `changed` false means the action was a no-op
/// (a re-issue guarded out) and nothing is shown.
class SessionActionResult {
  const SessionActionResult({this.message, this.session, this.changed = false});

  /// The snackbar text to show, or `null` for a no-op / a success with no
  /// message (the create flows open the view instead).
  final String? message;

  /// The created session to open in the structured view (create flows only).
  final Session? session;

  /// True when the action patched the home list's merged state in place (the
  /// pin write): the tab re-renders from it (no refetch).
  final bool changed;
}

/// The Sessions tab's per-tab state (ADR-0011, tab scope): the list's load
/// lifecycle (the rows themselves live in the tab's [HomeListState] module,
/// not here), each load's / action's in-flight flags and last error, and the
/// decorative side-facts the rows read against (the orb records for the chips,
/// the AFK project list). It is **tab-scoped** (auto-disposed when the tab's
/// provider scope goes away), so the tab's state lives at the scope that owns
/// it instead of on a `State` object that the `IndexedStack`'s keep-alive
/// behaviour would never dispose.
///
/// The bridge's sessions repository is read through the app-level
/// [sessionsProvider]; this notifier owns the tab's data state and the
/// loads/actions that populate and mutate it. The app root binds the app-level
/// AFK context (mode, change callback, git-identity reader) once through
/// [bindAfk]; the tab's presentation reads everything else through
/// `ref.watch(sessionsTabControllerProvider)` and the controller's [list].
@Riverpod()
class SessionsTabController extends _$SessionsTabController {
  /// The home list's merged state (issue #266): the fetched rows, the pin
  /// positions, the unread marks, the surface, and the selected row. The
  /// controller owns the module (a module instance, so it lives with the
  /// controller, not with a widget); the tab's presentation reads it through
  /// [list].
  final HomeListState _list = HomeListState();

  /// The home list module: the tab's presentation reads the rows, the surface,
  /// the selection, and the row dots through it.
  HomeListState get list => _list;

  /// The resolved repo identity per canonical directory (spec #407, T1):
  /// `null` marks a checkout that resolves no `origin` identity (not armable).
  /// Keyed by canonical so two checkouts of the same repo share one resolution,
  /// and a given directory is git-read once (the read shells out, so it is
  /// cached for the controller's lifetime rather than re-run on every list
  /// refresh).
  final Map<String, String?> _afkIdentitiesByDir = {};

  /// The app's mode (spec #407, T6): the per-project AFK arm toggle is **server
  /// mode only** — the bridge (and the AFK system it runs) is local to this
  /// machine; in client mode there is nothing to arm here. Bound by the tab
  /// ([bindAfk]); `null` leaves the toggle absent (the safe default).
  AppMode? _mode;

  /// Hands the AFK settings to the in-process bridge on every arming change
  /// (spec #407, T6; the existing `onAfkChanged` path, server mode). Bound by
  /// the tab ([bindAfk]); `null` makes the toggle's handoff a no-op.
  void Function()? _onAfkChanged;

  /// Resolves a checkout directory's repo identity (spec #407, T1):
  /// `owner/repo` from the checkout's `origin` remote, `null` on any failure =
  /// not armable. Bound by the tab ([bindAfk]); `null` uses the default git
  /// reader.
  Future<String?> Function(Directory)? _repoIdentity;

  /// Set once the provider disposes, so an in-flight load or action never
  /// writes to a disposed provider (which would throw).
  bool _disposed = false;

  @override
  SessionsTabState build() {
    ref.onDispose(() {
      _disposed = true;
    });
    // No bridge → the tab shows its "no bridge" state and never loads, so the
    // load flag stays false. With a bridge → the tab's (deferred, see the
    // tab's [initState]) initial load is in flight, so show the spinner for
    // the gap rather than flashing the load-failure state.
    return SessionsTabState(
      error: null,
      loading: ref.read(sessionsProvider) != null,
      loadCount: 0,
      deletingId: null,
      movingId: null,
      exportingId: null,
      stoppingId: null,
      pinningId: null,
      archivingId: null,
      newSessionBusy: false,
      orbRecords: null,
      afkProjects: const [],
    );
  }

  bool get _alive => !_disposed;

  void _update(SessionsTabState Function(SessionsTabState) update) {
    if (!_alive) return;
    state = update(state);
  }

  /// Binds the app-level AFK context the arm toggle reads (spec #407, T6):
  /// the app's mode (server mode only), the change callback (the existing
  /// `onAfkChanged` path), and the git-identity resolver (the production
  /// default when absent). Fields only — legal mid-build, so the tab calls it
  /// from its [initState] and on every build, and a re-armed shell (a mode
  /// change, a new resolver) re-points without a rebuild race.
  void bindAfk({
    AppMode? mode,
    void Function()? onAfkChanged,
    Future<String?> Function(Directory)? repoIdentity,
  }) {
    _mode = mode;
    _onAfkChanged = onAfkChanged;
    _repoIdentity = repoIdentity;
  }

  /// Loads the rows (spec section 5, endpoint 1). [quiet]: an event-driven
  /// refresh keeps the current rows on screen (the spinner stays the first
  /// load's); a failure leaves them too. A successful load (quiet or not)
  /// bumps [SessionsTabState.loadCount] — the tab's deep-link listener opens
  /// the model's held target (issue #24, #287) on every increment.
  Future<void> load({bool quiet = false}) async {
    final client = ref.read(sessionsProvider);
    if (client == null) return;
    // The start update always clears the last error (even a quiet refresh),
    // and flips the spinner only when the rows are not on screen yet.
    _update(
      (s) =>
          s.copyWith(loading: quiet ? s.loading : true, error: _clearSentinel),
    );
    try {
      final rows = await client.list();
      if (!_alive) return;
      // The read is authoritative and pre-sorted (pinned-first): the stale
      // in-place positions (the exact pin times we learned from echoes) are
      // no longer needed — a fresh list starts the in-place reorder fresh
      // (issue #238). The module reconciles its selection and unread marks
      // against the rows inside [HomeListState.applyRead].
      _list.applyRead(rows);
      _update((s) => s.copyWith(loading: false, loadCount: s.loadCount + 1));
      unawaited(_loadRowSideFacts());
    } on SessionsRepositoryError catch (e) {
      if (!_alive) return;
      if (quiet) return; // Keep the rows on screen: the next event retries.
      _update(
        (s) => s.copyWith(
          error: e.statusCode == 0
              ? 'Cannot reach the bridge.'
              : 'The bridge could not list sessions (status ${e.statusCode}).',
          loading: false,
        ),
      );
    } catch (_) {
      if (!_alive) return;
      if (quiet) return;
      _update(
        (s) => s.copyWith(
          error: 'Could not load the session list.',
          loading: false,
        ),
      );
    }
  }

  /// Reloads the list after a session event, coalescing bursts (issue #268):
  /// the *decision* of the coalescing lives in the module — [requestReload]
  /// answers whether this caller starts the loop or is queued behind an
  /// in-flight one, [drainReload] after each landed load answers whether a
  /// queued wave should run as one more load, and [endReload] clears both when
  /// the loop ends. A burst (a spawn's create, rename and first turn arrive
  /// together) collapses to one load while one is in flight, then one extra
  /// load for the queued wave.
  Future<void> refreshFromEvents() async {
    if (!_list.requestReload()) return; // Queued behind an in-flight reload.
    try {
      do {
        await load(quiet: true);
      } while (_alive && _list.drainReload());
    } finally {
      _list.endReload();
    }
  }

  /// Re-derives the row [id]'s waiting fact in place (issue #209) from the
  /// service's pending states — the same pending-permission and
  /// pending-question endpoints the structured view consumes — and hands the
  /// result to the module, which patches the row when it disagrees. The
  /// question lookup runs only when the permission lookup answered empty (a
  /// waiting session already has its answer), like the backend's own
  /// derivation (issue #208). A known row whose lookup fails keeps its dot
  /// (the last word) rather than flapping off; the row is removed on its own
  /// delete event, so a stale dot never outlives the session.
  ///
  /// Answers whether the row was patched: the tab re-renders only then (the
  /// verdict's rebuild comes from the tab, not from here).
  Future<bool> setWaiting(String id) async {
    if (!_alive) return false;
    final client = ref.read(sessionsProvider);
    // The row must be known now (a missed create reloads instead, the caller's
    // branch): issuing the lookups for a row the list does not hold is waste.
    if (client == null || !_list.hasRow(id)) return false;
    try {
      final permissions = await client.getPermissions(id);
      final waiting =
          permissions.isNotEmpty || (await client.getQuestions(id)).isNotEmpty;
      if (!_alive) return false;
      // Re-read the current row: it may have changed while the lookups were in
      // flight (another event patched it, or the row was dropped). Guard
      // against the live value so a burst of events settles on the latest.
      final current = _list.rows?.where((s) => s.id == id).firstOrNull;
      if (current == null || current.waiting == waiting) return false;
      _list.patchRow(id, waiting: waiting);
      return true;
    } on SessionsRepositoryError {
      // Keep the last word on screen (the structured view does too).
      return false;
    }
  }

  /// The global new-project flow's call half (issue #54): the dialog already
  /// created the session at the picked directory (its own busy state was its
  /// own); this re-fetches the list so the new row is on screen, then hands
  /// the session back for the tab to open in the structured view.
  Future<SessionActionResult> openNewSession(Session session) async {
    if (!_alive || state.newSessionBusy) return const SessionActionResult();
    _update((s) => s.copyWith(newSessionBusy: true));
    try {
      await load();
    } finally {
      _update((s) => s.copyWith(newSessionBusy: false));
    }
    if (!_alive) return const SessionActionResult();
    return SessionActionResult(session: session);
  }

  /// Creates a session in the project [projectId] (spec §5, fill-in †): the
  /// bridge creates it on the shared service and records the launch;
  /// afterwards the app re-fetches the list and opens the session's structured
  /// view, in server and client mode alike. Each project group's New session
  /// button creates directly in that project, no browsing.
  Future<SessionActionResult> createInProject(String projectId) async {
    if (!_alive) return const SessionActionResult();
    final client = ref.read(sessionsProvider);
    if (client == null || state.newSessionBusy) {
      return const SessionActionResult();
    }
    _update((s) => s.copyWith(newSessionBusy: true));
    try {
      final session = await client.create(projectId);
      if (!_alive) return const SessionActionResult();
      await load();
      return SessionActionResult(session: session);
    } on SessionsRepositoryError catch (e) {
      return SessionActionResult(
        message:
            'Could not create the session '
            '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
    } catch (_) {
      return const SessionActionResult(
        message: 'Could not create the session.',
      );
    } finally {
      _update((s) => s.copyWith(newSessionBusy: false));
    }
  }

  /// The destructive delete (the row's menu item): the bridge's delete, then a
  /// re-fetch so the list reflects the merged state after deletion. A failure
  /// is its snackbar message (no refetch — the rows are unchanged).
  Future<SessionActionResult> delete(String id) async {
    if (!_alive) return const SessionActionResult();
    final client = ref.read(sessionsProvider);
    if (client == null) return const SessionActionResult();
    _update((s) => s.copyWith(deletingId: id));
    try {
      await client.delete(id);
      if (!_alive) return const SessionActionResult();
      // Re-fetch so the list reflects the merged state after deletion.
      await load();
      return const SessionActionResult();
    } on SessionsRepositoryError catch (e) {
      return SessionActionResult(
        message:
            'Could not delete the session '
            '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
    } catch (_) {
      return const SessionActionResult(
        message: 'Could not delete the session.',
      );
    } finally {
      _update((s) => s.copyWith(deletingId: _clearSentinel));
    }
  }

  /// The host → orb move (issue #97, spec §2.6): one action, entirely through
  /// the bridge — the target orb is woken (or created, the full boot) before
  /// the move, and the bridge blocks for the whole move. The session id is
  /// preserved, so a re-run over an already-moved session is the idempotent
  /// success; the row shows progress meanwhile. On success the list
  /// re-fetches and the result names the orb.
  Future<SessionActionResult> moveToOrb(String id, String name) async {
    if (!_alive) return const SessionActionResult();
    final client = ref.read(sessionsProvider);
    if (client == null) return const SessionActionResult();
    _update((s) => s.copyWith(movingId: id));
    try {
      await client.moveToOrb(id, name);
      if (!_alive) return const SessionActionResult();
      unawaited(load());
      return SessionActionResult(message: 'Session moved to the orb "$name".');
    } on SessionsRepositoryError catch (e) {
      return SessionActionResult(
        message: 'Could not move the session: ${e.message}',
      );
    } catch (_) {
      return const SessionActionResult(message: 'Could not move the session.');
    } finally {
      _update((s) => s.copyWith(movingId: _clearSentinel));
    }
  }

  /// The `docker cp` export (issue #98, spec §3.4): the bridge writes a
  /// lossless tar.gz of the orb's whole workspace (untracked files and `.git`
  /// included) next to the project's local clone and answers with its path —
  /// the snackbar names it. An orb session only; the row shows progress
  /// meanwhile.
  Future<SessionActionResult> exportWorkspace(String id, String? orbId) async {
    if (!_alive) return const SessionActionResult();
    final orbs = ref.read(orbsProvider);
    if (orbs == null || orbId == null || state.exportingId != null) {
      return const SessionActionResult();
    }
    _update((s) => s.copyWith(exportingId: id));
    try {
      final path = await orbs.export(orbId);
      if (!_alive) return const SessionActionResult();
      return SessionActionResult(message: 'Workspace exported to $path.');
    } on OrbCreateError catch (e) {
      return SessionActionResult(
        message: 'Could not export the workspace: ${e.details ?? e.code}',
      );
    } on OrbsRepositoryError catch (e) {
      return SessionActionResult(
        message: 'Could not export the workspace: ${e.message}',
      );
    } catch (_) {
      return const SessionActionResult(
        message: 'Could not export the workspace.',
      );
    } finally {
      _update((s) => s.copyWith(exportingId: _clearSentinel));
    }
  }

  /// The row's Stop (issue #165): interrupts the session's running turn
  /// through the bridge's cancel, on the owning service (host or orb — the
  /// route decides). One request per turn (guarded while in flight). On
  /// success the dot goes out on the bridge's `session.turn.cancelled` or the
  /// service's terminal event — neither needs the tab to act. On failure the
  /// reason is returned as the snackbar message and the row keeps its active
  /// dot (the control is offered again to retry).
  Future<SessionActionResult> stopTurn(String id) async {
    if (!_alive) return const SessionActionResult();
    final client = ref.read(sessionsProvider);
    if (client == null || state.stoppingId != null) {
      return const SessionActionResult();
    }
    _update((s) => s.copyWith(stoppingId: id));
    try {
      await client.cancel(id);
      return const SessionActionResult();
    } on SessionsRepositoryError catch (e) {
      return SessionActionResult(
        message:
            'Could not stop the turn '
            '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
    } catch (_) {
      return const SessionActionResult(message: 'Could not stop the turn.');
    } finally {
      _update((s) => s.copyWith(stoppingId: _clearSentinel));
    }
  }

  /// The row's Archive / Unarchive (issue #235): the non-destructive exit
  /// beside Delete. Archive hides the session from the Active surface — the
  /// session itself keeps running and stays fully usable per-id (the
  /// research's Q2), and it can be unarchived from the Archived surface. The
  /// call does not re-fetch: the `session.archived` / `session.unarchived`
  /// event the route emits flips the row's flag in place and the surface
  /// filter moves it. A failure is its snackbar message.
  Future<SessionActionResult> archive(String id, bool archived) async {
    if (!_alive) return const SessionActionResult();
    final client = ref.read(sessionsProvider);
    if (client == null || state.archivingId != null) {
      return const SessionActionResult();
    }
    _update((s) => s.copyWith(archivingId: id));
    try {
      await client.archive(id, archived);
      return const SessionActionResult();
    } on SessionsRepositoryError catch (e) {
      return SessionActionResult(
        message:
            'Could not ${archived ? 'archive' : 'unarchive'} the session '
            '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
    } catch (_) {
      return SessionActionResult(
        message: 'Could not ${archived ? 'archive' : 'unarchive'} the session.',
      );
    } finally {
      _update((s) => s.copyWith(archivingId: _clearSentinel));
    }
  }

  /// The row's pin / unpin (issue #238): one action, entirely through the
  /// bridge's order route — pin writes the pin time ([position], the current
  /// epoch millis; the pin time *is* the stored position, so the pinned block
  /// orders by pin time, newest-pinned last), unpin clears it (`null`). The
  /// row shows progress meanwhile, and on success the row moves into the
  /// pinned block (or back to its created-order place) in place — no refetch.
  /// A failed write (a `404`, a network error) is returned as the snackbar
  /// message and leaves the list unchanged, so the control is offered again to
  /// retry.
  ///
  /// The position the row sorts by after a local pin is this device's pin
  /// time. The bridge's `session.order.changed` echo (carrying the same
  /// position) re-sorts to the identical place, so the local patch and the
  /// echo agree — no flap, no double move. The [SessionActionResult.changed]
  /// flag is the module's in-place patch result: the tab re-renders only when
  /// it moved.
  Future<SessionActionResult> setPin(String id, int? position) async {
    if (!_alive) return const SessionActionResult();
    final client = ref.read(sessionsProvider);
    if (client == null || state.pinningId != null) {
      return const SessionActionResult();
    }
    final pinning = position != null;
    _update((s) => s.copyWith(pinningId: id));
    try {
      await client.setOrder(id, position);
      if (!_alive) return const SessionActionResult();
      // Success: patch the cached row in place and re-sort (no refetch) —
      // the module's merge point for both pin paths (this write's outcome and
      // the bridge's echo of it).
      final changed = _list.setOrder(id, position);
      return SessionActionResult(changed: changed);
    } on SessionsRepositoryError catch (e) {
      return SessionActionResult(
        message:
            'Could not ${pinning ? 'pin' : 'unpin'} the session '
            '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
    } catch (_) {
      return SessionActionResult(
        message: 'Could not ${pinning ? 'pin' : 'unpin'} the session.',
      );
    } finally {
      _update((s) => s.copyWith(pinningId: _clearSentinel));
    }
  }

  /// A project group's arm state (spec #407, T6): its resolved repo identity
  /// plus whether that identity is in the persisted `afk.armedRepos`. `null`
  /// when the group is not armable (no resolvable `origin`, or not in server
  /// mode) — the row then shows no toggle at all.
  Future<AfkArmState?> afkArmState(String projectId) async {
    // Server mode only: the bridge (and the AFK system it runs) is local to
    // this machine; in client mode there is nothing here to arm.
    if (_mode != AppMode.server) return null;
    final settings = ref.read(appSettingsProvider);
    if (settings == null) return null;
    final identity = await _afkIdentityOfProject(projectId);
    if (identity == null) return null; // Not armable.
    return AfkArmState(
      identity: identity,
      armed: settings.afkArmedRepos.contains(identity),
    );
  }

  /// Flips a project group's arming (spec #407, T6): adds or removes the
  /// group's resolved repo identity from the persisted `afk.armedRepos`, then
  /// hands the fresh settings to the in-process bridge (the bound
  /// [onAfkChanged] path). The bridge creates/reuses the repo's session on arm
  /// and holds everything on disarm (T3) — the UI only persists the set and
  /// re-hands the settings. No-op when the group is not armable; the tab's
  /// wrapper re-renders after the call (the persistence's flip is not state
  /// the controller owns).
  Future<void> toggleAfkArmed(String projectId, bool armed) async {
    final settings = ref.read(appSettingsProvider);
    if (settings == null) return;
    final identity = await _afkIdentityOfProject(projectId);
    if (identity == null) return; // Not armable.
    final next = <String>{...settings.afkArmedRepos};
    if (armed) {
      next.add(identity);
    } else {
      next.remove(identity);
    }
    // Persist (a fresh install / disarm lands on the empty set, which the
    // store stores as the absent key).
    settings.afkArmedRepos = next;
    _onAfkChanged?.call();
  }

  /// The reads that follow a successful list load (spec §9.2's orb chips and
  /// spec #407, T6's AFK project list): both are decorative side-facts the
  /// rows read against, fetched in parallel after the rows are on screen.
  Future<void> _loadRowSideFacts() async {
    await Future.wait([_loadOrbs(), _loadAfkProjects()]);
  }

  /// The orb list for the rows' chips (spec §9.2): the orb names and state
  /// dots, fetched without the PR enrichment (that is the Orbs tab's badge).
  /// Decorative — a failure leaves the chips on the raw orb id.
  Future<void> _loadOrbs() async {
    final client = ref.read(orbsProvider);
    if (client == null) return;
    try {
      final orbs = await client.list();
      if (!_alive) return;
      _update((s) => s.copyWith(orbRecords: orbs));
    } catch (_) {
      // The chips degrade to the raw orb id.
    }
  }

  /// The project list (spec #407, T6): the rows' canonical directories the
  /// per-project AFK arm toggle resolves repo identities against. Decorative —
  /// a failure (or no sessions client) leaves the list empty, so no toggle
  /// shows (the safe default). Fetched once per list load.
  Future<void> _loadAfkProjects() async {
    final client = ref.read(sessionsProvider);
    if (client == null) return;
    try {
      final projects = await client.projects();
      if (!_alive) return;
      _update((s) => s.copyWith(afkProjects: projects));
    } catch (_) {
      // No project list: the arm toggle stays absent (not armable).
    }
  }

  /// The checkout directory a project group's rows live in (spec #407, T6):
  /// the group's [SessionProject.id] is the service's project id (the same id
  /// space [Project.id] carries), so the group's canonical directory is its
  /// matching project-list row's [Project.canonical]. `null` when the group
  /// has no matching row (the project list has not loaded, or the project is
  /// not one the service lists) — then the group is not armable (no toggle).
  String? _canonicalOfProject(String projectId) {
    for (final project in state.afkProjects) {
      if (project.id == projectId) return project.canonical;
    }
    return null;
  }

  /// The repo identity a project group's checkout resolves to (spec #407,
  /// T1): the resolver's answer for the canonical directory, `null` when the
  /// checkout has no resolvable `origin` (not armable) or has not been
  /// resolved yet. Cached per canonical directory, and resolved **lazily** —
  /// the git read is spawned on demand (when a group needs its toggle state)
  /// rather than up front, so the tab never blocks a list load on a `git`
  /// call. The resolver is the bound [repoIdentity] (production: the default
  /// git reader).
  Future<String?> _afkIdentityOfProject(String projectId) async {
    final canonical = _canonicalOfProject(projectId);
    if (canonical == null || canonical.isEmpty) return null;
    final cached = _afkIdentitiesByDir[canonical];
    if (cached != null || _afkIdentitiesByDir.containsKey(canonical)) {
      return cached; // Resolved before (possibly to `null`: not armable).
    }
    final resolver = _repoIdentity ?? repoIdentityOf;
    String? identity;
    try {
      identity = await resolver(Directory(canonical));
    } catch (_) {
      identity = null; // A failed read degrades to not armable.
    }
    _afkIdentitiesByDir[canonical] = identity;
    return identity;
  }
}

/// The Sessions tab's per-tab data state (see [SessionsTabController]): the
/// list's load lifecycle (the rows live in the controller's [HomeListState]
/// module), each load's / action's in-flight flags and last error, and the
/// decorative side-facts the rows render from (the orb records for the chips,
/// the AFK project list). Immutable, with [copyWith], so the notifier's
/// updates are plain `state = state.copyWith(...)` and the tab re-renders
/// from `ref.watch`.
class SessionsTabState {
  const SessionsTabState({
    required this.error,
    required this.loading,
    required this.loadCount,
    required this.deletingId,
    required this.movingId,
    required this.exportingId,
    required this.stoppingId,
    required this.pinningId,
    required this.archivingId,
    required this.newSessionBusy,
    required this.orbRecords,
    required this.afkProjects,
  });

  /// The last load failure, if any.
  final String? error;

  /// True while a load is in flight (the spinner, while the rows are not on
  /// screen yet).
  final bool loading;

  /// How many loads have succeeded: the tab's deep-link listener opens the
  /// model's held target (issue #24, #287) on every increment.
  final int loadCount;

  /// The id whose delete is in flight (its row shows progress).
  final String? deletingId;

  /// True while a session create (the new-session flow) is in flight.
  final bool newSessionBusy;

  /// The id whose host→orb move (issue #97) is in flight: its row shows
  /// progress over the whole blocking move (a target-orb boot included).
  final String? movingId;

  /// The id whose workspace export (issue #98, spec §3.4) is in flight: its
  /// row shows progress over the blocking `docker cp` export.
  final String? exportingId;

  /// The id whose row Stop (issue #165) is in flight: its Stop control shows
  /// a busy spinner and ignores further presses. Cleared when the cancel
  /// lands (success or failure) — a failure leaves the dot on, so the control
  /// is offered again to retry.
  final String? stoppingId;

  /// The id whose pin / unpin (issue #238) is in flight: its pin control shows
  /// a busy spinner and ignores further presses. Cleared when the order write
  /// lands (success or failure) — a failure leaves the row's pin state as it
  /// was, so the control is offered again to retry.
  final String? pinningId;

  /// The id whose archive/unarchive (issue #235) is in flight: its row's menu
  /// is gone for the call.
  final String? archivingId;

  /// The orb list (without PR enrichment) the chip names and state dots come
  /// from; `null` until it has loaded. A row whose orb is absent (deleted in
  /// the meantime) falls back to the raw orb id.
  final List<OrbRecord>? orbRecords;

  /// The project list (id + display name + canonical directory) the per-
  /// project AFK arm toggle resolves identities against (spec #407, T6);
  /// empty until it has loaded.
  final List<Project> afkProjects;

  SessionsTabState copyWith({
    Object? error,
    bool? loading,
    int? loadCount,
    Object? deletingId,
    Object? movingId,
    Object? exportingId,
    Object? stoppingId,
    Object? pinningId,
    Object? archivingId,
    bool? newSessionBusy,
    Object? orbRecords,
    List<Project>? afkProjects,
  }) => SessionsTabState(
    // An absent field is left as it was; an explicit [_clearSentinel] clears
    // the field to `null` (the last error at a load's start, the action
    // markers in each action's `finally`).
    error: error == _clearSentinel ? null : (error as String?) ?? this.error,
    loading: loading ?? this.loading,
    loadCount: loadCount ?? this.loadCount,
    deletingId: deletingId == _clearSentinel
        ? null
        : (deletingId as String?) ?? this.deletingId,
    movingId: movingId == _clearSentinel
        ? null
        : (movingId as String?) ?? this.movingId,
    exportingId: exportingId == _clearSentinel
        ? null
        : (exportingId as String?) ?? this.exportingId,
    stoppingId: stoppingId == _clearSentinel
        ? null
        : (stoppingId as String?) ?? this.stoppingId,
    pinningId: pinningId == _clearSentinel
        ? null
        : (pinningId as String?) ?? this.pinningId,
    archivingId: archivingId == _clearSentinel
        ? null
        : (archivingId as String?) ?? this.archivingId,
    newSessionBusy: newSessionBusy ?? this.newSessionBusy,
    orbRecords: orbRecords == _clearSentinel
        ? null
        : (orbRecords as List<OrbRecord>?) ?? this.orbRecords,
    afkProjects: afkProjects ?? this.afkProjects,
  );
}

/// The [copyWith] sentinel marking an explicit clear of a nullable field to
/// `null` (the last error at a load's start, the action markers in each
/// action's `finally`), distinct from "leave it unchanged".
const Object _clearSentinel = Object();
