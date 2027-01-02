import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../core/net/bridge_base_providers.dart';
import '../core/ui/locale.dart';
import '../settings/settings_providers.dart';
import '../sessions/sessions_providers.dart';
import '../sessions/sessions_repository.dart';
import '../sessions/model/session.dart';
import 'model/orb.dart';
import 'model/orb_preset.dart';
import 'model/project.dart';
import 'orb_creation.dart';
import 'orbs_repository.dart';

part 'orbs_providers.g.dart';

/// The app-level, kept-alive home of the bridge's orbs data layer (issue #93,
/// #96, ADR-0011): the plain [OrbsRepository] (the orb list, the creation, the
/// stop/wake/fresh-state lifecycle, the per-orb update, the force delete, the
/// orphan cleanup, and the image rebuild) lives for the app's life, **built
/// here from the shared base** (issue #708): [build] watches
/// [bridgeBaseProvider] and constructs the repository at the current base —
/// the domain provider is the only place that knows how the repository is
/// built and how long it lives (ADR-0011), and the root writes the single base
/// value per (re-)entry instead of seeding a repository here.
///
/// **Replaces the hand-rolled orbs threading** (ADR-0011): the Orbs tab's
/// repository is no longer a field passed down the shell's callback chain; it
/// is the provider's state, and the tab's presentation reads it through
/// `ref.watch(orbsProvider)`. `null` while no base is bound (no bridge, or
/// the tunnel URL cleared); a re-entry's new base rebuilds the repository at
/// the fresh base, so a consumer never points at a stale base. The
/// [OrbsRepository] holds no resources of its own, so there is no teardown to
/// perform.
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `orbsProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class Orbs extends _$Orbs {
  @override
  OrbsRepository? build() {
    final base = ref.watch(bridgeBaseProvider);
    if (base == null) return null;
    return OrbsRepository(base);
  }
}

/// The Orbs tab's Image presets section state (spec #846, issues #865 and
/// #866): the fetched presets — the section renders each row's name, its
/// composition summary and its references from them — the load flag, the
/// last error, and the eager-build status per preset (issue #935: the
/// loader while a build is in flight, the failure badge when its last
/// eager build failed — read once on load, polled **only while a build is
/// in flight**, the event-driven read the create/edit kicks). **Tab-scoped**
/// (auto-disposed) like the tab's other
/// state: the tab keeps it alive with a no-op listen (the
/// [orbCreationProvider] pattern) and kicks the load off on its mount, its
/// re-entry re-bind, and its refresh; the section widget renders it through
/// `ref.watch`. The plain [OrbsRepository] is read through the app-level
/// [orbsProvider] — the same bridge API the agent's `orb_presets` tool
/// writes from (the UI and the tool are clients of one boundary). **The
/// CRUD (#866)**: the section's create/edit/delete flows run through this
/// notifier's mutations — the tier reloads on success, and the named
/// refusals (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
/// `preset_not_found`) surface as their snackbar message; the wizard
/// (#868–#871) builds on the same state.
@Riverpod()
class OrbPresets extends _$OrbPresets {
  /// Set once the provider disposes, so an in-flight load never writes to a
  /// disposed provider (which would throw) — the [OrbsTabController] pattern.
  bool _disposed = false;

  /// True while a preset mutation (create/edit/delete, issue #866) is in
  /// flight — a re-issue is a safe no-op.
  bool _mutating = false;

  /// True while the build-status poll runs (issue #935): the poll is
  /// event-driven — kicked by the create/edit that started a build, stopped
  /// when the status surface answers none in flight. A re-issue while it
  /// runs is a safe no-op (the running poll keeps watching; a newer build
  /// in flight is caught by its next read).
  bool _pollingBuilds = false;

  /// The build-status poll's pace (issue #935): the poll runs **only while
  /// a build is in flight** (the create/edit's kick window — never a
  /// standing poll, the repo's anti-polling culture); builds take minutes,
  /// so the slow pace costs nothing and the settle is felt within one tick.
  static const Duration _buildPollInterval = Duration(seconds: 2);

  @override
  OrbPresetsState build() {
    ref.onDispose(() => _disposed = true);
    return const OrbPresetsState(presets: null, loading: false, error: null);
  }

  /// The cold fetch of the preset tier (issue #865): the stored presets by
  /// name. A re-issue while a load is in flight is guarded out (a refresh
  /// mid-load is wasted work). No bridge → nothing to fetch (the tab shows
  /// its "no bridge" state). The error is the section's own: status 0 is the
  /// unreachable bridge, anything else the load failure.
  ///
  /// The eager-build status rides the load (issue #935) — **one** read, not
  /// a poll: a build kicked before this tab opened (the create/edit that
  /// kicked it, or the agent tool's) and a failure that settled while it
  /// was away show their loader/badge on the first render. The status read
  /// is decoration: its failure never fails the load (the presets stand
  /// without the indicators).
  Future<void> load() async {
    final repository = ref.read(orbsProvider);
    if (_disposed || repository == null || state.loading) return;
    state = state.copyWith(loading: true);
    try {
      final presets = await repository.listPresets();
      final builds = await _buildStatus(repository);
      if (_disposed) return;
      state = OrbPresetsState(
        presets: presets,
        loading: false,
        error: null,
        builds: builds,
      );
    } on OrbsRepositoryError catch (e) {
      if (_disposed) return;
      state = state.copyWith(
        loading: false,
        error: e.statusCode == 0
            ? _l10n.t(AppStringKey.cannotReachBridge)
            : _l10n.t(AppStringKey.couldNotLoadImagePresets),
      );
    } catch (_) {
      if (_disposed) return;
      state = state.copyWith(
        loading: false,
        error: _l10n.t(AppStringKey.couldNotLoadImagePresets),
      );
    }
  }

  /// The preset create (spec #846, issue #866): the bridge stores the
  /// descriptor and answers 201 with its row; the tier reloads and the
  /// snackbar names the preset. A taken name or an invalid descriptor is
  /// the snackbar with its named cause.
  Future<OrbPresetActionResult> createPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) {
    return _mutate(
      (repository) async {
        final record = await repository.createPreset(
          name: name,
          toolchains: toolchains,
          services: services,
          packages: packages,
          sources: sources,
        );
        return record.name;
      },
      AppStringKey.presetCreated,
      AppStringKey.couldNotCreatePreset,
      watchBuilds: true,
    );
  }

  /// The preset edit (spec #846, issue #866): the full replacement under
  /// the immutable name — the tier reloads and the snackbar names it. A
  /// vanished preset (the 404 `preset_not_found`) or a descriptor refusal
  /// is the snackbar with its named cause.
  Future<OrbPresetActionResult> editPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) {
    return _mutate(
      (repository) async {
        final record = await repository.editPreset(
          name: name,
          toolchains: toolchains,
          services: services,
          packages: packages,
          sources: sources,
        );
        return record.name;
      },
      AppStringKey.presetEdited,
      AppStringKey.couldNotEditPreset,
      watchBuilds: true,
    );
  }

  /// The preset delete (spec #846, issue #866): the delete succeeds while
  /// the preset is referenced (the answer carries `usedBy` — the projects
  /// whose image default names it; the references stay stored). The tier
  /// reloads and the snackbar names the deleted preset.
  Future<OrbPresetActionResult> deletePreset(String name) {
    return _mutate(
      (repository) async {
        await repository.deletePreset(name);
        return name;
      },
      AppStringKey.presetDeleted,
      AppStringKey.couldNotDeletePreset,
    );
  }

  /// The shared mutation path (issue #866): [run] against the repository,
  /// the tier reloads on success, and the snackbar is [success] with the
  /// affected preset's name. The failures map to [couldNot] with their
  /// named cause — a preset refusal's `details ?? code`, the wire message
  /// otherwise (status 0 is the unreachable bridge). A re-issue while a
  /// mutation is in flight is a safe no-op (`null` message).
  ///
  /// [watchBuilds] (issue #935 — the create/edit mutations only): the
  /// mutation kicks the preset's eager background build, so the
  /// build-status poll starts with it and watches the build until it
  /// settles (the event-driven read — the delete kicks no build, so it
  /// never starts the poll).
  Future<OrbPresetActionResult> _mutate(
    Future<String> Function(OrbsRepository) run,
    AppStringKey success,
    AppStringKey couldNot, {
    bool watchBuilds = false,
  }) async {
    final repository = ref.read(orbsProvider);
    if (_disposed || repository == null || _mutating) {
      return const OrbPresetActionResult();
    }
    _mutating = true;
    try {
      final name = await run(repository);
      _mutating = false;
      if (_disposed) return const OrbPresetActionResult();
      unawaited(load());
      if (watchBuilds) unawaited(_pollBuildStatus());
      return OrbPresetActionResult(message: _l10n.fmt(success, {'name': name}));
    } on OrbPresetError catch (e) {
      _mutating = false;
      return OrbPresetActionResult(
        message: _l10n.fmt(couldNot, {'detail': e.details ?? e.code}),
      );
    } on OrbsRepositoryError catch (e) {
      _mutating = false;
      return OrbPresetActionResult(
        message: _l10n.fmt(couldNot, {
          'detail': e.statusCode == 0
              ? _l10n.t(AppStringKey.cannotReachBridge)
              : e.message,
        }),
      );
    } catch (e) {
      _mutating = false;
      return OrbPresetActionResult(
        message: _l10n.fmt(couldNot, {'detail': '$e'}),
      );
    }
  }

  /// The one build-status read (issue #935): the preset name → its build
  /// state. Decoration — a failure never breaks the caller (the section
  /// renders the presets without the indicators), like the orb cards'
  /// session counts. The load rides it once; the poll re-issues it per tick.
  Future<Map<String, OrbPresetBuildStatus>> _buildStatus(
    OrbsRepository repository,
  ) async {
    try {
      final rows = await repository.presetBuildStatus();
      return {for (final row in rows) row.preset: row};
    } catch (_) {
      return const {};
    }
  }

  /// The event-driven build-status poll (issue #935): runs **only while a
  /// build is in flight** — kicked by the create/edit that started one (the
  /// mutation's [OrbImageBuilder.kickPresetBuild] on the bridge side),
  /// stopped when the status surface answers none in flight (the settle —
  /// the last read carries the failure row when the build failed, so the
  /// badge renders). The repo's anti-polling culture: never a standing poll
  /// for the list refresh — the poll exists only to watch the builds a
  /// mutation kicked. A re-issue while a poll runs is a safe no-op: the
  /// running poll keeps watching, and a newer build in flight is caught by
  /// its next read (the loop's condition re-evaluates per tick).
  Future<void> _pollBuildStatus() async {
    if (_disposed || _pollingBuilds) return;
    _pollingBuilds = true;
    try {
      while (!_disposed) {
        final repository = ref.read(orbsProvider);
        if (repository == null) return;
        final builds = await _buildStatus(repository);
        if (_disposed) return;
        state = state.copyWith(builds: builds);
        if (!builds.values.any((build) => build.isBuilding)) return;
        await Future<void>.delayed(_buildPollInterval);
      }
    } finally {
      _pollingBuilds = false;
    }
  }

  AppLocalizations get _l10n => AppLocalizations(
    ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
  );
}

/// The Image presets section's state (see [OrbPresets]): the fetched
/// presets, the load flag, the last error, and the eager-build status per
/// preset (issue #935 — the section renders the loader / the failure badge
/// from it). Immutable — the notifier's
/// updates are plain `state = …` and the section re-renders from `ref.watch`.
class OrbPresetsState {
  const OrbPresetsState({
    required this.presets,
    required this.loading,
    required this.error,
    this.builds = const {},
  });

  /// The fetched presets, `null` until the first successful load.
  final List<OrbPresetRecord>? presets;

  /// True while a load is in flight.
  final bool loading;

  /// The last load failure, if any.
  final String? error;

  /// The eager-build status per preset (issue #935): the preset name → its
  /// build state — the loader while a build is in flight, the failure badge
  /// when its last eager build failed. Empty until the first status read;
  /// a preset absent from the map renders no indicator.
  final Map<String, OrbPresetBuildStatus> builds;

  OrbPresetsState copyWith({
    List<OrbPresetRecord>? presets,
    bool? loading,
    String? error,
    Map<String, OrbPresetBuildStatus>? builds,
  }) => OrbPresetsState(
    presets: presets ?? this.presets,
    loading: loading ?? this.loading,
    error: error ?? this.error,
    builds: builds ?? this.builds,
  );
}

/// The outcome of an image preset CRUD action (spec #846, issue #866): the
/// user-facing snackbar message — the success names the preset, a refusal
/// its named cause. `null` means the action was a no-op (a re-issue
/// guarded out) and nothing is shown.
class OrbPresetActionResult {
  const OrbPresetActionResult({this.message});

  /// The snackbar text to show, or `null` for a no-op.
  final String? message;
}

/// The Orbs tab's **project image defaults** state (spec #846, issues #872
/// and #931): **every project** together with its image default — the
/// section is the single per-project image-defaults surface (issue #931
/// shifted its identity from the invitations to the project image defaults):
/// a project without a default keeps its invitation mini-card (the #917
/// idiom; the #872 persistence contract holds for that state — the
/// invitation stands until a default is set, never dismissable), a project
/// with a default renders its current default plus a Change action that
/// re-opens the preset wizard. **Standing while projects exist**: no
/// dismiss button, no snooze, no "seen" flag anywhere — the section no
/// longer disappears once every project is configured; it hides only while
/// the first load is in flight, on a failed read, or when there are no
/// projects at all. The fold hides the rows, never the section.
/// **Tab-scoped** (auto-disposed) like the tab's other state: the tab keeps
/// it alive with a no-op listen and kicks the load off on its mount, its
/// re-entry re-bind, and its refresh; the section widget renders it through
/// `ref.watch`. The create-orb gate (#874) reads the same state: the picked
/// project's row carries no preset — the hint names the routing.
///
/// The read: the projects the sessions API lists (the same source the
/// create wizard's picker reads), then one image-default fetch per project —
/// the #855 store's client-side read answers the stored preset name or
/// `null`, and the absence **is** the invitation state. The project lists
/// are small checkouts, so the per-project reads are the faithful reading
/// of "a project without a default is one whose default preset name is
/// null/unset". Every row is served with its preset (issue #931): the
/// configured card renders the current default, and the change rides the
/// existing bind path (the wizard's confirm, #871).
@Riverpod()
class OrbInvitation extends _$OrbInvitation {
  /// Set once the provider disposes, so an in-flight load never writes to a
  /// disposed provider (which would throw) — the [OrbPresets] pattern.
  bool _disposed = false;

  @override
  OrbInvitationState build() {
    ref.onDispose(() => _disposed = true);
    return const OrbInvitationState(
      rows: null,
      loading: false,
      error: null,
      collapsed: false,
    );
  }

  /// The cold fetch of the project image defaults (issues #872, #931): the
  /// projects, then one image-default read per project — every row is
  /// served with its preset, and the rows whose default is `null` are the
  /// invitation state (issue #872's contract: the invitation stands until a
  /// default is set). A re-issue while a load is in flight is guarded out (a
  /// refresh mid-load is wasted work). No bridge → nothing to fetch (the tab
  /// shows its "no bridge" state). The fold state survives every reload:
  /// folding is the human's, the data never unfolds it.
  Future<void> load() async {
    final repository = ref.read(orbsProvider);
    if (_disposed || repository == null || state.loading) return;
    // The sessions API the tab counts against (the same fallback the tab
    // builds: the app-level provider, or a real repository at the
    // repository's base for an injection that binds the orbs side only).
    final sessions =
        ref.read(sessionsProvider) ?? SessionsRepository(repository.base);
    state = state.copyWith(loading: true);
    try {
      final projects = await sessions.projects();
      final rows = await Future.wait([
        for (final project in projects)
          repository
              .imageDefault(project.id)
              .then((preset) => (project: project, preset: preset)),
      ]);
      if (_disposed) return;
      state = OrbInvitationState(
        rows: rows,
        loading: false,
        error: null,
        collapsed: state.collapsed,
      );
    } on SessionsRepositoryError {
      // The project list could not be read: the invitation has nothing to
      // name, so the section stays hidden — the picker owns that read's
      // failure surface (the wizard's sheet says it; the message must not
      // be rendered twice).
      if (_disposed) return;
      state = state.copyWith(loading: false);
    } on OrbsRepositoryError catch (e) {
      _fail(
        e.statusCode == 0
            ? _l10n.t(AppStringKey.cannotReachBridge)
            : _l10n.t(AppStringKey.couldNotLoadImageDefaults),
      );
    } catch (_) {
      _fail(_l10n.t(AppStringKey.couldNotLoadImageDefaults));
    }
  }

  /// The fold toggle: folding hides the rows, never the section — the
  /// invitation is persistent, the fold is not a dismissal (issue #872).
  void toggleCollapsed() {
    if (_disposed) return;
    state = state.copyWith(collapsed: !state.collapsed);
  }

  /// The load failure: the error is the section's own, the rows stay
  /// whatever they were (the error only renders before the first
  /// successful load — the [OrbPresets] pattern).
  void _fail(String error) {
    if (_disposed) return;
    state = state.copyWith(loading: false, error: error);
  }

  AppLocalizations get _l10n => AppLocalizations(
    ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
  );
}

/// One project together with its image default (issue #931): the pair the
/// project image defaults section renders per project — the project and its
/// stored default preset name. `null` is the project **without** a default
/// (the invitation state, issue #872): its card keeps the invitation
/// mini-card idiom (issue #917). A name is the project's **current**
/// default: the configured card renders it plus a Change action that
/// re-opens the preset wizard over the project.
typedef OrbProjectDefault = ({Project project, String? preset});

/// The project image defaults section's state (see [OrbInvitation]): every
/// fetched project together with its image default, the load flag, the last
/// error, and the fold state. Immutable — the notifier's updates are plain
/// `state = …` and the section re-renders from `ref.watch`.
class OrbInvitationState {
  const OrbInvitationState({
    required this.rows,
    required this.loading,
    required this.error,
    required this.collapsed,
  });

  /// Every project with its image default, `null` until the first
  /// successful load (issue #931): the section renders one card per row —
  /// the row whose preset is `null` keeps the invitation mini-card (the
  /// #917 idiom, the #872 contract: the invitation stands until a default
  /// is set), the row that carries a preset name renders the current
  /// default and the Change action.
  final List<OrbProjectDefault>? rows;

  /// True while a load is in flight.
  final bool loading;

  /// The last load failure, if any.
  final String? error;

  /// True while the section is folded (the fold hides the rows, never the
  /// section — it is not a dismissal, issue #872).
  final bool collapsed;

  OrbInvitationState copyWith({
    List<OrbProjectDefault>? rows,
    bool? loading,
    String? error,
    bool? collapsed,
  }) => OrbInvitationState(
    rows: rows ?? this.rows,
    loading: loading ?? this.loading,
    error: error ?? this.error,
    collapsed: collapsed ?? this.collapsed,
  );
}

/// The outcome of an orb card action (issue #96, #97, #98, #102): the
/// user-facing snackbar message, and — for the New-session action only — the
/// created session the tab opens in the structured view. `null` for both
/// means the action was a no-op (a re-issue guarded out) and nothing is shown.
class OrbActionResult {
  const OrbActionResult({this.message, this.session});

  /// The snackbar text to show, or `null` for a no-op / a success with no
  /// message (New session opens the view instead).
  final String? message;

  /// The created session to open in the structured view (New session only).
  final Session? session;
}

/// The orphan-image scan outcome for the cleanup confirmation (issue #934):
/// the orphan set with its sizes — the confirmation dialog lists the tags and
/// their total size before anything is deleted — and, on a failed read, the
/// user-facing [message] the tab shows in a snackbar. An empty [orphans] with
/// no [message] is the clean case: nothing is orphaned and no dialog opens.
class OrbOrphanScanResult {
  const OrbOrphanScanResult({this.orphans = const [], this.message});

  /// The orphaned `orb:*` images (tag + size), the dialog's list. Empty when
  /// nothing is orphaned (or the read failed — then [message] carries why).
  final List<OrbOrphanImage> orphans;

  /// The snackbar text when the scan itself failed (the read's error detail),
  /// `null` on a successful scan.
  final String? message;
}

/// The Orbs tab's per-tab state (ADR-0011, tab scope): the fetched orb cards,
/// the per-orb session counts and the latest session ids — the data the grid
/// renders — plus each load's / action's in-flight flags and last error. It is **tab-scoped**
/// (auto-disposed when the tab's provider scope goes away), so the tab's state
/// lives at the scope that owns it instead of on a `State` object that the
/// `IndexedStack`'s keep-alive behaviour would never dispose. The hand-rolled
/// `_orbs` / `_sessionCounts` / `_loading` / `_error` / `_loadInFlight` /
/// `_rebuildBusy` and the per-action in-flight sets (`_stoppingIds`,
/// `_wakingIds`, `_creatingSessionIds`, `_updatingIds`, `_deletingIds`,
/// `_freshStatingIds`) are replaced by this state.
///
/// The plain [OrbsRepository] is read through the app-level [orbsProvider];
/// this notifier owns the tab's data state and the loads/actions that
/// populate and mutate it. The in-flight **creation** lives on the tab-scoped
/// autoDispose [orbCreationProvider] (the sheet renders it through
/// `ref.watch`, so the staged boot log re-renders the sheet alone, not the
/// grid behind it); this controller keeps only its bookkeeping — the
/// creation's epoch (a new wizard supersedes an in-flight one) and the
/// known-id set at POST time — so closing the sheet mid-boot lets the create
/// run to completion and reload the grid.
@Riverpod()
class OrbsTabController extends _$OrbsTabController {
  /// The sessions API (the per-card session count, the wizard's project
  /// picker, the opened structured view), bound by the tab; `null` when there
  /// is no bridge to count against.
  SessionsRepository? _sessions;

  /// The in-flight create's epoch (issue #96, #97): bumped on every wizard
  /// opened and captured at POST time, so a create completing after a newer
  /// wizard superseded it is stale and is guarded out. `0` when no wizard is
  /// tracked. The state itself lives on the tab-scoped [orbCreationProvider]
  /// (the sheet renders it, the tab keeps it alive); this counter only tracks
  /// the POST's lifetime, which is the part that must outlive the sheet.
  int _creationEpoch = 0;

  /// The orb ids the list knew when the create POST went out (issue #96): an
  /// `orb.boot` event for an id outside this set is the orb being created (its
  /// id is minted by the bridge, unknowable up front).
  Set<String> _knownAtPost = const {};

  /// Set once the provider disposes, so an in-flight load or action never
  /// writes to a disposed provider (which would throw).
  bool _disposed = false;

  @override
  OrbsTabState build() {
    // The repository (if any) is read once for the initial in-flight flag;
    // `ref.read` keeps this notifier from re-building when a re-entry re-seeds
    // the repository (the tab's own listener re-points and re-fetches instead).
    final hasRepository = ref.read(orbsProvider) != null;
    // No structural disposal of the creation: it is its own provider
    // ([orbCreationProvider]) with its own `ref.onDispose`, and the tab's
    // keep-alive listen drops its last listener when the tab unmounts.
    ref.onDispose(() => _disposed = true);
    // No bridge → the tab shows its "no bridge" state and never loads, so the
    // in-flight flags stay false. With a bridge → the tab's (deferred, see the
    // tab's [initState]) initial load is in flight, so show the spinner for the
    // gap rather than flashing the load-failure state.
    return OrbsTabState(
      orbs: null,
      sessionCounts: const {},
      sessionIds: const {},
      error: null,
      loading: hasRepository,
      loadInFlight: false,
      rebuildBusy: false,
      cleanupBusy: false,
      stopping: const {},
      waking: const {},
      creatingSession: const {},
      updating: const {},
      deleting: const {},
      freshStating: const {},
      highlight: null,
    );
  }

  bool get _alive => !_disposed;

  AppLocalizations get _l10n => AppLocalizations(
    ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
  );

  void _update(OrbsTabState Function(OrbsTabState) update) {
    if (!_alive) return;
    state = update(state);
  }

  /// Binds (or clears) the sessions API the tab built at the repository's base
  /// (issue #96): the per-card session count and the wizard's project picker
  /// read through it. The repository itself is read from [orbsProvider]; only
  /// the sibling sessions client is bound here, so a re-entry that moves the
  /// base re-points it too.
  void bindSessions(SessionsRepository? sessions) {
    _sessions = sessions;
  }

  /// The cold fetch of the cards (spec §2.2): the orb list with the PR
  /// enrichment, plus the per-orb session count and the latest session id
  /// from the shared list. Both are decoration — a sessions failure must not
  /// blank the cards. A second concurrent cold fetch is wasted work (a
  /// stage-change event may arrive mid-load), so it is guarded out.
  Future<void> load() async {
    final repository = ref.read(orbsProvider);
    if (!_alive || repository == null || state.loadInFlight) return;
    // The previous load's error is masked while loading (the tab shows its
    // spinner while a load is in flight), so the start update only flips the
    // in-flight flags. The error is only ever shown while `orbs` is `null`
    // (before the first successful load), where it starts `null` — so there is
    // no stale error to clear (the same the Docker tab's load does).
    _update((s) => s.copyWith(loading: true, loadInFlight: true));
    try {
      final orbs = await repository.list(includePr: true);
      Map<String, int> counts = const {};
      Map<String, String> sessionIds = const {};
      final sessions = _sessions;
      if (sessions != null) {
        try {
          final rows = await sessions.list();
          final byOrb = <String, int>{};
          // The card's session-id line (issue #917) names the orb's latest
          // session: the newest `created` wins, a tie keeps the list's order.
          final latest = <String, Session>{};
          for (final row in rows) {
            final orb = row.orb;
            if (orb != null) {
              byOrb[orb] = (byOrb[orb] ?? 0) + 1;
              final previous = latest[orb];
              if (previous == null || row.created >= previous.created) {
                latest[orb] = row;
              }
            }
          }
          counts = byOrb;
          sessionIds = {
            for (final entry in latest.entries) entry.key: entry.value.id,
          };
        } catch (_) {
          // The count is decoration; the cards stand without it.
        }
      }
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          orbs: orbs,
          sessionCounts: counts,
          sessionIds: sessionIds,
          loading: false,
          loadInFlight: false,
        ),
      );
    } on OrbsRepositoryError catch (e) {
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          error: e.statusCode == 0
              ? _l10n.t(AppStringKey.cannotReachBridge)
              : _l10n.fmt(AppStringKey.couldNotListOrbs, {
                  'status': e.statusCode,
                }),
          loading: false,
          loadInFlight: false,
        ),
      );
    } catch (_) {
      if (!_alive) return;
      _update(
        (s) => s.copyWith(
          error: _l10n.t(AppStringKey.couldNotLoadOrbList),
          loading: false,
          loadInFlight: false,
        ),
      );
    }
  }

  /// Stop (issue #97, spec §2.5): the single trigger for every orb death
  /// path, unguarded and lossless. The bridge blocks until the session move
  /// and the stop are done (the card keeps its "stopping" state open over the
  /// wait); afterwards the list re-fetches (the card is stopped). A re-issue
  /// while stopping is a safe no-op (the guard returns `null`).
  Future<OrbActionResult> stop(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.stopping.contains(id)) {
      return const OrbActionResult();
    }
    _update((s) => s.copyWith(stopping: <String>{...s.stopping, id}));
    try {
      await repository.stop(id);
      _update((s) => s.copyWith(stopping: s.stopping.difference({id})));
      unawaited(load());
      return OrbActionResult(message: _l10n.t(AppStringKey.orbStopped));
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(stopping: s.stopping.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotStopOrbDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update((s) => s.copyWith(stopping: s.stopping.difference({id})));
      return OrbActionResult(message: _l10n.t(AppStringKey.couldNotStopOrb));
    }
  }

  /// Wake (issue #97, spec §2.4): re-runs the full start path on the same
  /// container/volumes/state and removes the stop marker on success. Lossless:
  /// the bridge blocks for the whole boot (the card keeps "Waking…"). A
  /// re-issue while waking is a safe no-op.
  Future<OrbActionResult> wake(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.waking.contains(id)) {
      return const OrbActionResult();
    }
    _update((s) => s.copyWith(waking: <String>{...s.waking, id}));
    try {
      await repository.wake(id);
      _update((s) => s.copyWith(waking: s.waking.difference({id})));
      unawaited(load());
      return OrbActionResult(message: _l10n.t(AppStringKey.orbWoken));
    } on OrbCreateError catch (e) {
      _update((s) => s.copyWith(waking: s.waking.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotWakeOrbDetail, {
          'detail': e.details ?? e.code,
        }),
      );
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(waking: s.waking.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotWakeOrbDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update((s) => s.copyWith(waking: s.waking.difference({id})));
      return OrbActionResult(message: _l10n.t(AppStringKey.couldNotWakeOrb));
    }
  }

  /// The broken orb's start-with-fresh-state (issue #102, spec §9.4): a normal
  /// wake over a fresh opencode state db — the workspace is kept, the in-orb
  /// sessions are lost. The bridge blocks for the boot (the card keeps
  /// "Starting…"). A re-issue is a safe no-op.
  Future<OrbActionResult> freshState(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.freshStating.contains(id)) {
      return const OrbActionResult();
    }
    _update((s) => s.copyWith(freshStating: <String>{...s.freshStating, id}));
    try {
      await repository.startWithFreshState(id);
      _update((s) => s.copyWith(freshStating: s.freshStating.difference({id})));
      unawaited(load());
      return OrbActionResult(message: _l10n.t(AppStringKey.orbStartedFresh));
    } on OrbCreateError catch (e) {
      _update((s) => s.copyWith(freshStating: s.freshStating.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotFreshStateDetail, {
          'detail': e.details ?? e.code,
        }),
      );
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(freshStating: s.freshStating.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotFreshStateDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update((s) => s.copyWith(freshStating: s.freshStating.difference({id})));
      return OrbActionResult(message: _l10n.t(AppStringKey.couldNotFreshState));
    }
  }

  /// New session on the orb (issue #97, spec §9.1/§9.5): the bridge creates
  /// the session in the orb's workspace on the running service. On success the
  /// list re-loads and the created session is returned for the tab to open in
  /// the structured view; a failure returns its snackbar message. A re-issue
  /// is a safe no-op.
  Future<OrbActionResult> newSession(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.creatingSession.contains(id)) {
      return const OrbActionResult();
    }
    _update(
      (s) => s.copyWith(creatingSession: <String>{...s.creatingSession, id}),
    );
    try {
      final session = await repository.createSessionOnOrb(id);
      _update(
        (s) => s.copyWith(creatingSession: s.creatingSession.difference({id})),
      );
      unawaited(load());
      if (!_alive) return const OrbActionResult();
      return OrbActionResult(session: session);
    } on OrbCreateError catch (e) {
      _update(
        (s) => s.copyWith(creatingSession: s.creatingSession.difference({id})),
      );
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotCreateOrbSessionDetail, {
          'detail': e.details ?? e.code,
        }),
      );
    } on OrbsRepositoryError catch (e) {
      _update(
        (s) => s.copyWith(creatingSession: s.creatingSession.difference({id})),
      );
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotCreateOrbSessionDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update(
        (s) => s.copyWith(creatingSession: s.creatingSession.difference({id})),
      );
      return OrbActionResult(
        message: _l10n.t(AppStringKey.couldNotCreateOrbSession),
      );
    }
  }

  /// The per-orb image update (issue #98, spec §2.8): the bridge recreates the
  /// container on the current image over the same volumes — lossless and never
  /// forced (the card keeps "Updating…"); a running orb comes back running. A
  /// re-issue is a safe no-op.
  Future<OrbActionResult> update(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.updating.contains(id)) {
      return const OrbActionResult();
    }
    _update((s) => s.copyWith(updating: <String>{...s.updating, id}));
    try {
      await repository.update(id);
      _update((s) => s.copyWith(updating: s.updating.difference({id})));
      unawaited(load());
      return OrbActionResult(message: _l10n.t(AppStringKey.orbUpdated));
    } on OrbCreateError catch (e) {
      _update((s) => s.copyWith(updating: s.updating.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotUpdateOrbDetail, {
          'detail': e.details ?? e.code,
        }),
      );
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(updating: s.updating.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotUpdateOrbDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update((s) => s.copyWith(updating: s.updating.difference({id})));
      return OrbActionResult(message: _l10n.t(AppStringKey.couldNotUpdateOrb));
    }
  }

  /// The force delete (issue #98, spec §2.7): the bridge's protected deletion
  /// with `force: true` — the human override of the guard. Removes the
  /// container, the workspace and data volumes, and the state dir. A refusal
  /// anyway (or a wire failure) is its snackbar message. A re-issue is a safe
  /// no-op.
  Future<OrbActionResult> forceDelete(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.deleting.contains(id)) {
      return const OrbActionResult();
    }
    _update((s) => s.copyWith(deleting: <String>{...s.deleting, id}));
    try {
      await repository.delete(id, force: true);
      _update((s) => s.copyWith(deleting: s.deleting.difference({id})));
      unawaited(load());
      return OrbActionResult(message: _l10n.t(AppStringKey.orbDeleted));
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(deleting: s.deleting.difference({id})));
      return OrbActionResult(
        message: _l10n.fmt(AppStringKey.couldNotDeleteOrbDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update((s) => s.copyWith(deleting: s.deleting.difference({id})));
      return OrbActionResult(message: _l10n.t(AppStringKey.couldNotDeleteOrb));
    }
  }

  /// The explicit orphan cleanup (spec §2.2 — never auto-deleted): the bridge
  /// removes the orphan's labeled volumes and state dir. A re-issue is a safe
  /// no-op.
  Future<OrbActionResult> cleanOrphan(String id) async {
    final repository = ref.read(orbsProvider);
    if (repository == null) return const OrbActionResult();
    try {
      await repository.deleteOrphan(id);
      if (_alive) unawaited(load());
      return OrbActionResult(message: _l10n.t(AppStringKey.orphanCleanedUp));
    } catch (_) {
      return OrbActionResult(
        message: _l10n.t(AppStringKey.couldNotCleanUpOrphan),
      );
    }
  }

  /// The global image rebuild (spec §5.3, issues #92/#879): the sweep
  /// rebuilds every preset's expected image; the rebuilt images' tags land
  /// in a snackbar. Guarded against a re-issue while the sweep is in
  /// flight.
  Future<String?> rebuildImage() async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.rebuildBusy) return null;
    _update((s) => s.copyWith(rebuildBusy: true));
    try {
      final tags = await repository.rebuildImage();
      _update((s) => s.copyWith(rebuildBusy: false));
      if (!_alive) return null;
      return tags.isEmpty
          ? _l10n.t(AppStringKey.imageRebuildFinished)
          : _l10n.fmt(AppStringKey.imageRebuilt, {'tag': tags.join(', ')});
    } catch (_) {
      _update((s) => s.copyWith(rebuildBusy: false));
      if (!_alive) return null;
      return _l10n.t(AppStringKey.couldNotRebuildImage);
    }
  }

  /// The orphan-image scan for the cleanup confirmation (issue #934): the
  /// orphan set with its sizes — the confirmation dialog lists them before
  /// anything is deleted. A failed read answers its [message] (the tab
  /// shows it in a snackbar); an empty set answers no orphans and no
  /// message (the tab says nothing is orphaned and opens no dialog).
  /// `null` is the no-op — a re-issue guarded out while a scan or cleanup
  /// is in flight, or a disposed provider.
  Future<OrbOrphanScanResult?> scanOrphanImages() async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.cleanupBusy) return null;
    _update((s) => s.copyWith(cleanupBusy: true));
    try {
      final orphans = await repository.orphanImages();
      _update((s) => s.copyWith(cleanupBusy: false));
      if (!_alive) return null;
      return OrbOrphanScanResult(orphans: orphans);
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(cleanupBusy: false));
      if (!_alive) return null;
      return OrbOrphanScanResult(
        message: _l10n.fmt(AppStringKey.couldNotListOrphanImagesDetail, {
          'detail': e.message,
        }),
      );
    } catch (_) {
      _update((s) => s.copyWith(cleanupBusy: false));
      if (!_alive) return null;
      return OrbOrphanScanResult(
        message: _l10n.t(AppStringKey.couldNotListOrphanImages),
      );
    }
  }

  /// The confirmed orphan-image cleanup (issue #934): the confirmed tags
  /// go to the bridge, which re-validates each against the current orphan
  /// set and deletes exactly what is still orphaned. The snackbar names
  /// the deleted tags; the first daemon refusal surfaces its detail —
  /// docker's real reason (an image in use), never swallowed. Guarded
  /// against a re-issue while the scan or cleanup is in flight.
  Future<String?> cleanupOrphanImages(List<String> tags) async {
    final repository = ref.read(orbsProvider);
    if (repository == null || state.cleanupBusy) return null;
    _update((s) => s.copyWith(cleanupBusy: true));
    try {
      final deleted = await repository.cleanupOrphanImages(tags);
      _update((s) => s.copyWith(cleanupBusy: false));
      if (!_alive) return null;
      return deleted.isEmpty
          ? _l10n.t(AppStringKey.orphanCleanupNothing)
          : _l10n.fmt(AppStringKey.orphanImagesDeleted, {
              'tags': deleted.join(', '),
            });
    } on OrbsRepositoryError catch (e) {
      _update((s) => s.copyWith(cleanupBusy: false));
      if (!_alive) return null;
      return _l10n.fmt(AppStringKey.couldNotCleanOrphanImagesDetail, {
        'detail': e.message,
      });
    } catch (_) {
      _update((s) => s.copyWith(cleanupBusy: false));
      if (!_alive) return null;
      return _l10n.t(AppStringKey.couldNotCleanOrphanImages);
    }
  }

  /// Opens the create-orb wizard (issue #96, spec §9.3): a fresh
  /// [OrbCreationState] on the tab-scoped [orbCreationProvider] (the bottom
  /// sheet renders it through `ref.watch`) and a new epoch, so a create
  /// completing after this wizard superseded it is guarded out. Closing the
  /// sheet mid-boot keeps the create alive: the POST is tracked here, and the
  /// tab keeps the provider alive.
  void beginCreation() {
    _creationEpoch++;
    _knownAtPost = const {};
    ref.read(orbCreationProvider.notifier).reset();
  }

  /// The wizard's submit: the create POST is fired and tracked here (not in
  /// the sheet) so closing the sheet mid-boot keeps the creation alive. The
  /// bridge mints the orb id, so the set of known ids is captured now, at POST
  /// time — the first `orb.boot` event for an unknown id is the new orb.
  void startCreation(String projectId, String name) {
    final repository = ref.read(orbsProvider);
    if (repository == null || _creationEpoch == 0) return;
    final rows = state.orbs;
    _knownAtPost = rows == null
        ? const <String>{}
        : <String>{for (final row in rows) row.id};
    unawaited(_create(repository, _creationEpoch, projectId, name));
  }

  Future<void> _create(
    OrbsRepository repository,
    int epoch,
    String projectId,
    String name,
  ) async {
    final creation = ref.read(orbCreationProvider.notifier);
    try {
      final record = await repository.create(projectId, name);
      if (!_alive || epoch != _creationEpoch) return;
      creation.ready(record);
      _clearCreation();
      unawaited(load());
    } on OrbCreateError catch (error) {
      if (!_alive || epoch != _creationEpoch) return;
      creation.failed(createError: error);
      _clearCreation();
      unawaited(load());
    } catch (error) {
      if (!_alive || epoch != _creationEpoch) return;
      creation.failed(message: '$error');
      _clearCreation();
      unawaited(load());
    }
  }

  void _clearCreation() {
    _creationEpoch = 0;
    _knownAtPost = const {};
  }

  /// An `orb.boot` line off the stream (issue #96, spec §8): when a wizard is
  /// tracked and the line's orb id is not one the list knew at POST time, the
  /// line is the new orb's staged boot log and feeds the wizard's sheet.
  void appendBootLog(String id, String line) {
    if (_creationEpoch == 0 || _knownAtPost.contains(id)) return;
    ref.read(orbCreationProvider.notifier).appendLog(line);
  }

  /// The one-shot highlight (the session → orb navigation, spec §9.2): the orb
  /// id whose card to highlight. `null` clears it (a tap on the highlighted
  /// card, or a new target replacing it).
  void setHighlight(String? highlight) {
    if (state.highlight == highlight) return;
    _update((s) => s.copyWith(highlight: highlight));
  }
}

/// The Orbs tab's per-tab data state (see [OrbsTabController]): the fetched
/// orb cards, the per-orb session counts and the latest session ids, each
/// load's in-flight flag and
/// last error, and the per-action in-flight sets (the cards render their
/// busy labels from them). Immutable, with [copyWith], so the notifier's
/// updates are plain `state = state.copyWith(...)` and the tab re-renders from
/// `ref.watch`.
class OrbsTabState {
  const OrbsTabState({
    required this.orbs,
    required this.sessionCounts,
    required this.sessionIds,
    required this.error,
    required this.loading,
    required this.loadInFlight,
    required this.rebuildBusy,
    required this.cleanupBusy,
    required this.stopping,
    required this.waking,
    required this.creatingSession,
    required this.updating,
    required this.deleting,
    required this.freshStating,
    required this.highlight,
  });

  /// The fetched cards, `null` until the first successful load.
  final List<OrbRecord>? orbs;

  /// The session counts per orb id (from the shared list, cold path).
  final Map<String, int> sessionCounts;

  /// The latest session id per orb id (from the same read, cold path): the
  /// card's session-id line (issue #917) renders it while a session is known.
  /// Empty when the count is — the sessions read failed, or the orb has none.
  final Map<String, String> sessionIds;

  /// The last load failure, if any.
  final String? error;

  /// True while a load is in flight (the spinner).
  final bool loading;

  /// True while a load is actually running (a stage-change event may arrive
  /// mid-load; a second concurrent cold fetch is wasted work).
  final bool loadInFlight;

  /// True while the image rebuild is in flight.
  final bool rebuildBusy;

  /// True while the orphan-image scan or cleanup is in flight (issue #934):
  /// the cleanup button shows its busy label and a re-issue is a no-op.
  final bool cleanupBusy;

  /// The orb ids whose Stop is in flight (issue #97).
  final Set<String> stopping;

  /// The orb ids whose Wake is in flight (issue #97).
  final Set<String> waking;

  /// The orb ids whose New session create is in flight (issue #97).
  final Set<String> creatingSession;

  /// The orb ids whose per-orb update is in flight (issue #98).
  final Set<String> updating;

  /// The orb ids whose force delete is in flight (issue #98).
  final Set<String> deleting;

  /// The orb ids whose fresh-state start is in flight (issue #102).
  final Set<String> freshStating;

  /// The orb id to highlight (the session → orb navigation, spec §9.2).
  final String? highlight;

  OrbsTabState copyWith({
    List<OrbRecord>? orbs,
    Map<String, int>? sessionCounts,
    Map<String, String>? sessionIds,
    String? error,
    bool? loading,
    bool? loadInFlight,
    bool? rebuildBusy,
    bool? cleanupBusy,
    Set<String>? stopping,
    Set<String>? waking,
    Set<String>? creatingSession,
    Set<String>? updating,
    Set<String>? deleting,
    Set<String>? freshStating,
    // `highlight` uses a sentinel so a tap (or a replaced target) can clear it
    // to `null`; `??` would keep the previous id.
    Object? highlight = _clearSentinel,
  }) => OrbsTabState(
    orbs: orbs ?? this.orbs,
    sessionCounts: sessionCounts ?? this.sessionCounts,
    sessionIds: sessionIds ?? this.sessionIds,
    error: error ?? this.error,
    loading: loading ?? this.loading,
    loadInFlight: loadInFlight ?? this.loadInFlight,
    rebuildBusy: rebuildBusy ?? this.rebuildBusy,
    cleanupBusy: cleanupBusy ?? this.cleanupBusy,
    stopping: stopping ?? this.stopping,
    waking: waking ?? this.waking,
    creatingSession: creatingSession ?? this.creatingSession,
    updating: updating ?? this.updating,
    deleting: deleting ?? this.deleting,
    freshStating: freshStating ?? this.freshStating,
    highlight: highlight == _clearSentinel
        ? this.highlight
        : highlight as String?,
  );
}

/// The [copyWith] sentinel marking an explicit clear of a nullable field to
/// `null` (the highlight, on a tap), distinct from "leave it unchanged".
const Object _clearSentinel = Object();
