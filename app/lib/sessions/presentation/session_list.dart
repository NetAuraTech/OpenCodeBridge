import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/ui/centered_message.dart';
import '../../core/ui/locale.dart';
import '../../orbs/model/orb.dart';
import '../../sessions/model/session.dart';
import '../sessions_providers.dart';
import 'home_list_state.dart';
import 'session_row.dart';

/// The Sessions tab's list pane (spec section 6, orbs section 9.2): the home
/// list's rows, grouped by project (collapsible), newest first, with the
/// global New project button, the Active / Archived surface filter, and the
/// per-group New session / AFK arm controls.
///
/// One piece of the Sessions tab's presentation (issue #467's
/// decomposition): a pure widget — it renders the tab's per-tab state
/// ([SessionsTabState]) and the home list module ([HomeListState]) exactly as
/// the tab did before the extraction, and hands the user's intents back
/// through its callbacks (the tab wires them to the tab's controller and its
/// own UI side-effects).
class SessionList extends StatelessWidget {
  const SessionList({
    super.key,
    required this.state,
    required this.list,
    required this.onNewProject,
    required this.onCreateInProject,
    required this.onToggleSurface,
    required this.onSearchChanged,
    required this.onStatusChanged,
    required this.onAfkArmState,
    required this.onAfkArmed,
    required this.onDelete,
    required this.onMoveToOrb,
    required this.onExportWorkspace,
    required this.onRefresh,
    this.onEnterMultiSelection,
    this.onEnterMultiSelectionWith,
    this.onToggleMultiSelection,
    this.onExitMultiSelection,
    this.onBatchPin,
    this.onBatchArchive,
    this.onBatchDelete,
    this.onSelect,
    this.onArchive,
    this.onUnarchive,
    this.onOrbChipTapped,
    this.onStop,
    this.onPin,
    this.onShowCosts,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// The tab's per-tab state: the busy flags the rows render from.
  final SessionsTabState state;

  /// The home list's merged state (issue #266): the rows, the surface, the
  /// selection, and the row dots.
  final HomeListState list;

  /// The global New project flow (issue #54): opens the filesystem browser.
  final VoidCallback onNewProject;

  /// A project group's New session action (spec §5, fill-in †): creates a
  /// session directly in the group's project, no picker.
  final ValueChanged<String> onCreateInProject;

  /// Flips the surface between **Active** and **Archived** (issue #235): a
  /// render filter over the same fetched rows — no bridge call, no re-fetch.
  final VoidCallback onToggleSurface;

  /// The search query (issue #766): a client-side filter over the loaded
  /// rows, matched against title, project, and model.
  final ValueChanged<String> onSearchChanged;

  /// The status filter (issue #766): narrows the surface rows by live status.
  final ValueChanged<HomeListStatusFilter> onStatusChanged;

  /// Resolves a project group's arm state (spec #407, T6): `null` when the
  /// group is not armable (no resolvable `origin`, or not in server mode),
  /// else the identity + armed flag.
  final Future<AfkArmState?> Function(String projectId) onAfkArmState;

  /// Flips a project group's arming (spec #407, T6): persists the set and
  /// hands the fresh settings to the in-process bridge.
  final Future<void> Function(String projectId, bool armed) onAfkArmed;

  /// Enters multi-selection mode (issue #789) with an empty pick.
  final VoidCallback? onEnterMultiSelection;

  /// Enters multi-selection mode picking [session] (a row long-press).
  final ValueChanged<Session>? onEnterMultiSelectionWith;

  /// Toggles [session] in the multi-selection pick.
  final ValueChanged<Session>? onToggleMultiSelection;

  /// Leaves multi-selection mode (Done), clearing the pick.
  final VoidCallback? onExitMultiSelection;

  /// Pins every picked session (issue #790); `null` hides the batch pin.
  final VoidCallback? onBatchPin;

  /// Archives every picked session (issue #790); `null` hides the batch
  /// archive. The caller warns first when a picked session is active.
  final VoidCallback? onBatchArchive;

  /// Deletes every picked session (issue #791); `null` hides the batch
  /// delete. The caller confirms first — nothing is deleted without it.
  final VoidCallback? onBatchDelete;

  /// Opens the session's structured view; `null` when the row has nothing
  /// to open (no client).
  final ValueChanged<Session>? onSelect;

  /// The row's Archive (issue #235, the Active surface); `null` when the
  /// row has no archive seam (no client).
  final ValueChanged<Session>? onArchive;

  /// The row's Unarchive (issue #235, the Archived surface); `null` when
  /// the row has no archive seam (no client).
  final ValueChanged<Session>? onUnarchive;

  /// The destructive delete (the row's menu item).
  final ValueChanged<Session> onDelete;

  /// The host → orb move (issue #97): the menu's "Move to orb…" item,
  /// offered to host sessions only.
  final ValueChanged<Session> onMoveToOrb;

  /// The `docker cp` export (issue #98, spec §3.4): the menu's "Export
  /// workspace…" item, offered to orb sessions only.
  final ValueChanged<Session> onExportWorkspace;

  /// The session → orb navigation (spec §9.2): called with the orb id when
  /// the chip is tapped, so the caller (the shell) can switch to the Orbs
  /// tab and highlight that orb's card. `null` leaves the chip inert.
  final ValueChanged<String>? onOrbChipTapped;

  /// The row's Stop (issue #165); `null` when the row has no cancel seam
  /// (no client).
  final ValueChanged<Session>? onStop;

  /// The row's pin / unpin (issue #238); `null` when the row has no order
  /// seam (no client).
  final ValueChanged<Session>? onPin;

  /// The pull-to-refresh's load.
  final Future<void> Function() onRefresh;

  /// Opens the cost-aggregates view (issue #780); `null` when there is no
  /// client to fetch session details from.
  final VoidCallback? onShowCosts;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final showingArchived = list.showingArchived;
    final rows = list.visibleRows;
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        key: const ValueKey('sessions-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 8),
        children: [
          if (!showingArchived)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: _NewSessionButton(
                      l10n: l10n,
                      busy: state.newSessionBusy,
                      onPressed: onNewProject,
                    ),
                  ),
                  if (onShowCosts != null) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      key: const ValueKey('sessions-costs'),
                      onPressed: onShowCosts,
                      icon: const Icon(Icons.attach_money, size: 18),
                      label: Text(l10n.t(AppStringKey.costs)),
                    ),
                  ],
                ],
              ),
            ),
          // The Active / Archived surfaces (issue #235): a render filter over
          // the same rows, so the toggle re-renders only (no fetch).
          _SurfaceFilter(
            l10n: l10n,
            showingArchived: showingArchived,
            onToggle: onToggleSurface,
            multiSelectionMode: list.multiSelectionMode,
            selectedCount: list.multiSelectedIds.length,
            onEnterMultiSelection: onEnterMultiSelection,
            onExitMultiSelection: onExitMultiSelection,
            onBatchPin: onBatchPin,
            onBatchArchive: onBatchArchive,
            onBatchDelete: onBatchDelete,
          ),
          _SearchField(
            l10n: l10n,
            initialQuery: list.searchQuery,
            onChanged: onSearchChanged,
          ),
          _StatusFilter(
            l10n: l10n,
            selected: list.statusFilter,
            onChanged: onStatusChanged,
          ),
          if (rows.isEmpty)
            CenteredMessage(
              text: list.isSearching
                  ? l10n.t(AppStringKey.noSearchMatches)
                  : showingArchived
                  ? l10n.t(AppStringKey.noArchivedSessions)
                  : l10n.t(AppStringKey.noSessionsYet),
            ),
          for (final group in _groupByProject(rows))
            ExpansionTile(
              key: ValueKey('project-${group.project.id}'),
              initiallyExpanded: true,
              title: Text(group.project.name),
              subtitle: Text(_groupSubtitle(group, l10n)),
              children: [
                if (!showingArchived)
                  _GroupNewSessionButton(
                    l10n: l10n,
                    projectId: group.project.id,
                    busy: state.newSessionBusy,
                    onPressed: () => onCreateInProject(group.project.id),
                  ),
                // The per-project AFK arm toggle (spec #407, T6): server mode
                // only, visible only when the group's checkout resolves a repo
                // identity (the widget resolves its armability asynchronously
                // and hides itself — rendering nothing — when it is not
                // armable). It sits with the group's New session button — the
                // natural home for a per-project action (and, like it, hidden
                // on the Archived surface).
                if (!showingArchived)
                  _AfkArmToggle(
                    l10n: l10n,
                    key: ValueKey('afk-arm-toggle-${group.project.id}'),
                    projectId: group.project.id,
                    armState: onAfkArmState,
                    onArmed: onAfkArmed,
                  ),
                for (final s in group.sessions)
                  SessionRow(
                    session: s,
                    deleting: state.deletingId == s.id,
                    archiving: state.archivingId == s.id,
                    moving: state.movingId == s.id,
                    exporting: state.exportingId == s.id,
                    dot: list.dotFor(s),
                    multiSelectionMode: list.multiSelectionMode,
                    multiSelected: list.isMultiSelected(s.id),
                    onLongPress: onEnterMultiSelectionWith == null
                        ? null
                        : () => onEnterMultiSelectionWith!(s),
                    onTap: list.multiSelectionMode
                        ? (onToggleMultiSelection == null
                              ? null
                              : () => onToggleMultiSelection!(s))
                        : onSelect == null
                        ? null
                        : () => onSelect!(s),
                    onDelete: onDelete,
                    onArchive: onArchive == null ? null : () => onArchive!(s),
                    onUnarchive: onUnarchive == null
                        ? null
                        : () => onUnarchive!(s),
                    onMoveToOrb: onMoveToOrb,
                    onExportWorkspace: onExportWorkspace,
                    orb: _orbOf(s.orb, state.orbRecords),
                    onOrbChipTapped: onOrbChipTapped,
                    onStop: onStop == null ? null : () => onStop!(s),
                    stopping: state.stoppingId == s.id,
                    onPin: onPin == null ? null : () => onPin!(s),
                    pinning: state.pinningId == s.id,
                    l10n: l10n,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// One project group: the project plus its sessions, newest first (the rows
/// arrive pre-sorted, so grouping preserves the order).
class _ProjectGroup {
  const _ProjectGroup(this.project, this.sessions);

  final SessionProject project;
  final List<Session> sessions;
}

List<_ProjectGroup> _groupByProject(List<Session> rows) {
  final byProject = <String, _ProjectGroup>{};
  for (final row in rows) {
    final group = byProject[row.project.id];
    if (group == null) {
      byProject[row.project.id] = _ProjectGroup(row.project, [row]);
    } else {
      byProject[row.project.id] = _ProjectGroup(group.project, [
        ...group.sessions,
        row,
      ]);
    }
  }
  return byProject.values.toList();
}

/// A project group's subtitle (issue #207): the session count, with the
/// active count appended ("N sessions (M active)") only while at least one
/// of the project's sessions is active; otherwise the bare count
/// ("1 session" / "N sessions").
String _groupSubtitle(_ProjectGroup group, AppLocalizations l10n) {
  final count = group.sessions.length;
  final active = group.sessions.where((s) => s.active).length;
  return active == 0
      ? l10n.sessionCount(count)
      : l10n.sessionCountActive(count, active);
}

/// The record of the orb a row belongs to, or `null` when the orb is
/// absent from the list (deleted in the meantime).
OrbRecord? _orbOf(String? orbId, List<OrbRecord>? records) {
  if (orbId == null || records == null) return null;
  for (final record in records) {
    if (record.id == orbId) return record;
  }
  return null;
}

/// The global New project action (issue #54): opens the filesystem browser
/// and creates a session at the directory you pick.
class _NewSessionButton extends StatelessWidget {
  const _NewSessionButton({
    required this.l10n,
    required this.busy,
    required this.onPressed,
  });

  final AppLocalizations l10n;

  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton.icon(
    key: const ValueKey('sessions-new'),
    onPressed: busy ? null : onPressed,
    icon: busy
        ? const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.add),
    label: Text(
      busy ? l10n.t(AppStringKey.creating) : l10n.t(AppStringKey.newProject),
    ),
  );
}

/// The home list's Active / Archived surfaces (issue #235): a two-option
/// toggle over the same fetched rows. **Active** (the default) shows the
/// rows that are not archived; **Archived** shows the ones that are. It is a
/// render filter, so a toggle re-renders the list — no fetch, no bridge
/// call. Transient like the drawer: the choice is not persisted.
class _SurfaceFilter extends StatelessWidget {
  const _SurfaceFilter({
    required this.l10n,
    required this.showingArchived,
    required this.onToggle,
    this.multiSelectionMode = false,
    this.selectedCount = 0,
    this.onEnterMultiSelection,
    this.onExitMultiSelection,
    this.onBatchPin,
    this.onBatchArchive,
    this.onBatchDelete,
  });

  final AppLocalizations l10n;

  /// True while the Archived surface is shown (the default is Active).
  final bool showingArchived;

  final VoidCallback onToggle;

  /// Multi-selection mode (issue #789): a Select button outside the mode,
  /// a Done button plus the pick count inside it — in this row (not a new
  /// one) so the list's layout height does not change between states.
  final bool multiSelectionMode;
  final int selectedCount;
  final VoidCallback? onEnterMultiSelection;
  final VoidCallback? onExitMultiSelection;

  /// Batch pin / archive (issue #790): shown in multi-selection mode when
  /// at least one row is picked.
  final VoidCallback? onBatchPin;
  final VoidCallback? onBatchArchive;
  final VoidCallback? onBatchDelete;

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('sessions-surface-filter'),
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Row(
      children: [
        if (multiSelectionMode) ...[
          // The pick count and Done take the chips' place while picking
          // (the 320-wide pane cannot hold both) — exit restores them.
          Text(
            l10n.fmt(AppStringKey.selectedCount, {'count': selectedCount}),
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(width: 4),
          InkWell(
            key: const ValueKey('sessions-done-selection'),
            onTap: onExitMultiSelection,
            child: const SizedBox(
              width: 32,
              height: 32,
              child: Icon(Icons.check, size: 20),
            ),
          ),
          if (selectedCount > 0 && onBatchPin != null) ...[
            const SizedBox(width: 4),
            InkWell(
              key: const ValueKey('sessions-batch-pin'),
              onTap: onBatchPin,
              child: SizedBox(
                width: 32,
                height: 32,
                child: Icon(
                  Icons.push_pin,
                  size: 20,
                  semanticLabel: l10n.t(AppStringKey.batchPin),
                ),
              ),
            ),
          ],
          if (selectedCount > 0 && onBatchArchive != null) ...[
            const SizedBox(width: 4),
            InkWell(
              key: const ValueKey('sessions-batch-archive'),
              onTap: onBatchArchive,
              child: SizedBox(
                width: 32,
                height: 32,
                child: Icon(
                  Icons.archive,
                  size: 20,
                  semanticLabel: l10n.t(AppStringKey.batchArchive),
                ),
              ),
            ),
          ],
          if (selectedCount > 0 && onBatchDelete != null) ...[
            const SizedBox(width: 4),
            InkWell(
              key: const ValueKey('sessions-batch-delete'),
              onTap: onBatchDelete,
              child: SizedBox(
                width: 32,
                height: 32,
                child: Icon(
                  Icons.delete_outline,
                  size: 20,
                  semanticLabel: l10n.t(AppStringKey.batchDelete),
                ),
              ),
            ),
          ],
        ] else ...[
          _SurfaceChip(
            key: const ValueKey('sessions-surface-active'),
            label: l10n.t(AppStringKey.active),
            selected: !showingArchived,
            onTap: showingArchived ? onToggle : null,
          ),
          const SizedBox(width: 8),
          _SurfaceChip(
            key: const ValueKey('sessions-surface-archived'),
            label: l10n.t(AppStringKey.archived),
            selected: showingArchived,
            onTap: showingArchived ? null : onToggle,
          ),
          if (onEnterMultiSelection != null) ...[
            const SizedBox(width: 8),
            InkWell(
              key: const ValueKey('sessions-select-mode'),
              onTap: onEnterMultiSelection,
              child: const SizedBox(
                width: 32,
                height: 32,
                child: Icon(Icons.checklist, size: 20),
              ),
            ),
          ],
        ],
      ],
    ),
  );
}

/// One option of the home list's surface filter (issue #235).
class _SurfaceChip extends StatelessWidget {
  const _SurfaceChip({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
  });

  final String label;

  final bool selected;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? scheme.primary : scheme.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? scheme.primary : scheme.outline),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: selected ? scheme.onPrimary : scheme.onSurface,
          ),
        ),
      ),
    );
  }
}

/// The home list's search field (issue #766): filters the already-loaded
/// rows by title, project, and model. Stateful so its controller survives
/// parent rebuilds (the parent re-renders on every keystroke via the tab's
/// `setState`, which would reset a stateless field's text and focus).
class _SearchField extends StatefulWidget {
  const _SearchField({
    required this.l10n,
    required this.initialQuery,
    required this.onChanged,
  });

  final AppLocalizations l10n;

  final String initialQuery;
  final ValueChanged<String> onChanged;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
  }

  @override
  void didUpdateWidget(covariant _SearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Keep the field in sync when the query changes externally; a keystroke's
    // own echo is a no-op (same text).
    if (_controller.text != widget.initialQuery) {
      _controller.text = widget.initialQuery;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: TextField(
      key: const ValueKey('sessions-search'),
      controller: _controller,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        hintText: widget.l10n.t(AppStringKey.searchSessions),
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _controller.text.isEmpty
            ? null
            : IconButton(
                key: const ValueKey('sessions-search-clear'),
                icon: const Icon(Icons.clear),
                tooltip: widget.l10n.t(AppStringKey.clearSearch),
                onPressed: () {
                  _controller.clear();
                  widget.onChanged('');
                },
              ),
        border: const OutlineInputBorder(),
      ),
    ),
  );
}

/// The home list's status filter (issue #766): narrows the surface rows by
/// live status — all, active, waiting, or idle. A render filter over the
/// loaded rows: no fetch, no bridge call.
class _StatusFilter extends StatelessWidget {
  const _StatusFilter({
    required this.l10n,
    required this.selected,
    required this.onChanged,
  });

  final AppLocalizations l10n;

  final HomeListStatusFilter selected;
  final ValueChanged<HomeListStatusFilter> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('sessions-status-filter'),
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final entry in <(HomeListStatusFilter, String, String)>[
          (
            HomeListStatusFilter.all,
            l10n.t(AppStringKey.all),
            'sessions-status-all',
          ),
          (
            HomeListStatusFilter.active,
            l10n.t(AppStringKey.active),
            'sessions-status-active',
          ),
          (
            HomeListStatusFilter.waiting,
            l10n.t(AppStringKey.waiting),
            'sessions-status-waiting',
          ),
          (
            HomeListStatusFilter.idle,
            l10n.t(AppStringKey.idle),
            'sessions-status-idle',
          ),
        ])
          _SurfaceChip(
            key: ValueKey(entry.$3),
            label: entry.$2,
            selected: selected == entry.$1,
            onTap: selected == entry.$1 ? null : () => onChanged(entry.$1),
          ),
      ],
    ),
  );
}

/// A project group's New session action (spec §5, fill-in †): creates a
/// session directly in the group's project, no picker.
class _GroupNewSessionButton extends StatelessWidget {
  const _GroupNewSessionButton({
    required this.l10n,
    required this.projectId,
    required this.busy,
    required this.onPressed,
  });

  final AppLocalizations l10n;
  final String projectId;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    key: ValueKey('session-new-$projectId'),
    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
    child: TextButton.icon(
      onPressed: busy ? null : onPressed,
      icon: busy
          ? const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.add, size: 18),
      label: Text(
        busy ? l10n.t(AppStringKey.creating) : l10n.t(AppStringKey.newSession),
      ),
    ),
  );
}

/// The per-project AFK arm toggle (spec #407, T6): the row-level control that
/// arms (or disarms) the AFK agent for the project's **repo identity**. Server
/// mode only, and visible **only** when the project's checkout resolves a repo
/// identity (T1's repo identity resolver non-null) — a project without a
/// resolvable `origin` renders nothing (not armable).
///
/// The armability check is asynchronous (the identity is resolved from the
/// checkout's `origin` remote), so the widget resolves it and hides itself when
/// the answer is `null`. Its checked state is the repo identity's membership in
/// the persisted `afk.armedRepos`; two project rows of the same repo identity
/// resolve the same identity and thus show the same state (arming is per repo
/// identity, not per project row). Toggling persists the set and hands the
/// fresh settings to the in-process bridge ([onArmed] — the existing
/// `onAfkChanged` path), which creates/reuses the repo's session on arm and
/// holds everything on disarm (T3).
class _AfkArmToggle extends StatefulWidget {
  const _AfkArmToggle({
    super.key,
    required this.projectId,
    required this.armState,
    required this.onArmed,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// The project group's id (the service's project id).
  final String projectId;

  /// Resolves the group's arm state: `null` when the group is not armable (no
  /// resolvable `origin`, or not in server mode), else the identity + armed
  /// flag.
  final Future<AfkArmState?> Function(String projectId) armState;

  /// Flips the group's arming to [armed]: persists the set and notifies the
  /// in-process bridge.
  final Future<void> Function(String projectId, bool armed) onArmed;

  final AppLocalizations l10n;

  @override
  State<_AfkArmToggle> createState() => _AfkArmToggleState();
}

class _AfkArmToggleState extends State<_AfkArmToggle> {
  /// The resolved arm state: `null` while resolving or when not armable (the
  /// toggle is hidden); an [AfkArmState] once the group's identity is known
  /// and armable.
  AfkArmState? _state;

  /// The resolution generation, so a superseded resolve (a re-resolve started
  /// before a newer one completed) never clobbers the newer result.
  int _resolve = 0;

  @override
  void initState() {
    super.initState();
    _reResolve();
  }

  @override
  void didUpdateWidget(covariant _AfkArmToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A fresh parent build re-asks for the state: the arming set may have
    // changed (a toggle on this or a sibling row), or the project list / the
    // identity may have resolved since the last build. The identity read is
    // cached per checkout, so the re-check is a set-membership read, not a new
    // git call.
    _reResolve();
  }

  Future<void> _reResolve() async {
    final generation = ++_resolve;
    final state = await widget.armState(widget.projectId);
    if (!mounted || generation != _resolve) return; // A newer resolve won.
    // Set only when the answer changed: didUpdateWidget re-asks on every
    // parent rebuild, and a no-op setState would rebuild the parent, which
    // would re-ask again — a loop. Comparing keeps the fixpoint.
    if (state == _state) return;
    setState(() => _state = state);
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    // Not armable (or still resolving): no toggle at all. The `Switch` is the
    // keyed, findable element — a project whose checkout resolves no identity
    // renders none (the "no toggle" tests find nothing).
    if (state == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Row(
        children: [
          const Icon(Icons.auto_mode, size: 18),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${widget.l10n.t(AppStringKey.afkAgent)} · ${state.identity}',
            ),
          ),
          Switch(
            key: ValueKey('afk-arm-${widget.projectId}'),
            value: state.armed,
            onChanged: (value) =>
                unawaited(widget.onArmed(widget.projectId, value)),
          ),
        ],
      ),
    );
  }
}
