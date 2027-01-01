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
/// per-group New session control.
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
  /// session directly in the group's project, no picker. Issue #919 moved
  /// its trigger into the group's header — the compact "+" icon button.
  final ValueChanged<String> onCreateInProject;

  /// Flips the surface between **Active** and **Archived** (issue #235): a
  /// render filter over the same fetched rows — no bridge call, no re-fetch.
  final VoidCallback onToggleSurface;

  /// The search query (issue #766): a client-side filter over the loaded
  /// rows, matched against title, project, and model.
  final ValueChanged<String> onSearchChanged;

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
          if (rows.isEmpty)
            CenteredMessage(
              text: list.isSearching
                  ? l10n.t(AppStringKey.noSearchMatches)
                  : showingArchived
                  ? l10n.t(AppStringKey.noArchivedSessions)
                  : l10n.t(AppStringKey.noSessionsYet),
            ),
          for (final group in _groupByProject(rows))
            _ProjectGroupTile(
              key: ValueKey('project-${group.project.id}'),
              project: group.project,
              subtitle: _groupSubtitle(group, l10n),
              showingArchived: showingArchived,
              busy: state.newSessionBusy,
              l10n: l10n,
              onCreateInProject: onCreateInProject,
              children: [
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
/// rows by title, project, and model. Slimmed by issue #803 — a dense,
/// compact field so the search sits quietly under the surface filter.
/// Stateful so its controller survives parent rebuilds (the parent
/// re-renders on every keystroke via the tab's `setState`, which would
/// reset a stateless field's text and focus).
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
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: widget.l10n.t(AppStringKey.searchSessions),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        prefixIcon: const Icon(Icons.search, size: 18),
        suffixIcon: _controller.text.isEmpty
            ? null
            : IconButton(
                key: const ValueKey('sessions-search-clear'),
                icon: const Icon(Icons.clear, size: 18),
                tooltip: widget.l10n.t(AppStringKey.clearSearch),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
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

/// One project group's collapsible tile (issue #919's mockup): the header
/// row carries the group's New session action itself — a compact **"+"**
/// icon button right of the title, before the chevron — so creating in the
/// project is one tap from the group's own header, no expansion needed (the
/// action it runs is the same the in-list button ran: [SessionList.onCreateInProject],
/// no picker). The header stays tap-to-toggle (the whole row), and the "+"
/// absorbs its own taps; the Archived surface hides it (its rows are
/// archived — creating there is not the surface's job). A create in flight
/// anywhere in the list disables it and shows the spinner, like the global
/// button's busy gate.
class _ProjectGroupTile extends StatefulWidget {
  const _ProjectGroupTile({
    super.key,
    required this.project,
    required this.subtitle,
    required this.showingArchived,
    required this.busy,
    required this.l10n,
    required this.onCreateInProject,
    required this.children,
  });

  final SessionProject project;
  final String subtitle;

  /// The Archived surface is shown: the group's "+" is hidden with the
  /// surface's rows.
  final bool showingArchived;

  /// A create is in flight: the "+" is disabled and shows the spinner.
  final bool busy;

  final AppLocalizations l10n;

  /// The group's New session action: creates a session directly in
  /// [project]'s directory, no picker (spec §5, fill-in †).
  final ValueChanged<String> onCreateInProject;

  /// The group's session rows.
  final List<Widget> children;

  @override
  State<_ProjectGroupTile> createState() => _ProjectGroupTileState();
}

class _ProjectGroupTileState extends State<_ProjectGroupTile> {
  /// The header's open state (the chevron's icon follows it); the tile
  /// starts open, like the flat list it replaces. The tile owns the
  /// animation ([ExpansionTile] does); this only mirrors its verdict for
  /// the static chevron the custom trailing draws.
  bool _expanded = true;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    initiallyExpanded: true,
    title: Text(widget.project.name),
    subtitle: Text(widget.subtitle),
    onExpansionChanged: (expanded) => setState(() => _expanded = expanded),
    // The group's own controls, right of the title: the "+" (the New
    // session action) then the chevron. The IconButton absorbs its own
    // taps — the header's tap-to-toggle stays on the rest of the row.
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!widget.showingArchived)
          IconButton(
            key: ValueKey('session-new-${widget.project.id}'),
            tooltip: widget.l10n.t(AppStringKey.newSession),
            visualDensity: VisualDensity.compact,
            onPressed: widget.busy
                ? null
                : () => widget.onCreateInProject(widget.project.id),
            icon: widget.busy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add, size: 18),
          ),
        Icon(_expanded ? Icons.expand_less : Icons.expand_more),
      ],
    ),
    children: widget.children,
  );
}
