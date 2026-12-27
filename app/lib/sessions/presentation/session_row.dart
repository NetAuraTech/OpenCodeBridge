import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';

import '../../orbs/model/orb.dart';
import '../../orbs/model/orb_state_machine.dart';
import '../../sessions/model/session.dart';
import 'home_list_state.dart';

/// One row of the home list (spec section 6, orbs section 9.2): the session's
/// title (its location until the agent sets a title), the status dot, the orb
/// chip (or the muted "host" label), the Stop / pin controls, and the row's
/// menu (archive, move to orb, export workspace, delete).
///
/// One piece of the Sessions tab's presentation (issue #467's
/// decomposition): a pure row widget — the tab wires the callbacks and reads
/// the row's facts (the busy flags, the dot) from the tab's per-tab state.
class SessionRow extends StatelessWidget {
  const SessionRow({
    super.key,
    required this.session,
    required this.deleting,
    required this.archiving,
    required this.moving,
    required this.exporting,
    required this.onDelete,
    required this.orb,
    required this.dot,
    this.onTap,
    this.onArchive,
    this.onUnarchive,
    this.onMoveToOrb,
    this.onExportWorkspace,
    this.onOrbChipTapped,
    this.onStop,
    this.stopping = false,
    this.onPin,
    this.pinning = false,
    this.multiSelectionMode = false,
    this.multiSelected = false,
    this.onLongPress,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final Session session;

  /// The row's status dot (issue #209), as the module derives it
  /// ([HomeListState.dotFor]): one spot with mutually exclusive states,
  /// orange (waiting) > green (active) > violet (unread); [RowDot.none]
  /// shows no dot. The precedence is the module's — the widget only maps the
  /// kind to its colour and key.
  final RowDot dot;

  /// The orb the session lives on (spec §9.2): the chip's name and state
  /// dot. `null` when the orb is absent from the list (deleted in the
  /// meantime) — the chip then falls back to the raw orb id. `session.orb`
  /// being `null` means a host session (the muted "host" label).
  final OrbRecord? orb;

  /// Opens the session's structured view; `null` when the row has nothing
  /// to open.
  final VoidCallback? onTap;

  final bool deleting;

  /// True while the row's archive/unarchive (issue #235) is in flight: the
  /// menu is gone for the call (one request at a time, like Delete's). The
  /// row's flag itself flips on the `session.archived` /
  /// `session.unarchived` event the route emits.
  final bool archiving;

  /// True while the row's host→orb move (issue #97) is in flight: the row
  /// shows progress, and the menu is gone for the whole blocking move.
  final bool moving;

  /// True while the row's workspace export (issue #98, spec §3.4) is in
  /// flight: the row shows progress, and the menu is gone for the blocking
  /// export.
  final bool exporting;

  final ValueChanged<Session> onDelete;

  /// The row's Archive (issue #235, the Active surface): the non-destructive
  /// exit — no destructive confirm. `null` when the row has no archive seam
  /// (no client).
  final VoidCallback? onArchive;

  /// The row's Unarchive (issue #235, the Archived surface): brings the
  /// session back to the Active surface. `null` when the row has no archive
  /// seam (no client).
  final VoidCallback? onUnarchive;

  /// The host → orb move (issue #97): the menu's "Move to orb…" item,
  /// offered to host sessions only (`session.orb == null`).
  final ValueChanged<Session>? onMoveToOrb;

  /// The `docker cp` export (issue #98, spec §3.4): the menu's "Export
  /// workspace…" item, offered to orb sessions only (`session.orb != null`).
  final ValueChanged<Session>? onExportWorkspace;

  /// The session → orb navigation (spec §9.2): called with the orb id when
  /// the chip is tapped.
  final ValueChanged<String>? onOrbChipTapped;

  /// The row's Stop (issue #165): stops the session's running turn through
  /// the bridge's cancel. Offered (to the right of the active dot) only while
  /// the session's Turn is Active (`session.active`), so an idle row shows no
  /// Stop. `null` when the row has no cancel seam (no client).
  final VoidCallback? onStop;

  /// True while the row's Stop is in flight: the control shows a busy
  /// spinner and ignores further presses (one request per turn).
  final bool stopping;

  /// The row's pin / unpin (issue #238): toggles the session's place in the
  /// home list's pinned block through the bridge's order route. Offered on
  /// every row (host and orb alike — the pin keys on the session id, which a
  /// host↔orb move preserves). `null` when the row has no order seam (no
  /// client).
  final VoidCallback? onPin;

  /// True while the row's pin / unpin write is in flight: the control shows a
  /// busy spinner and ignores further presses (one request per tap).
  final bool pinning;

  /// Multi-selection mode (issue #789): rows show a selection indicator and
  /// hide the Stop / pin / menu controls; a long-press enters the mode with
  /// this row picked ([onLongPress]).
  final bool multiSelectionMode;

  /// Whether this row is picked in multi-selection mode.
  final bool multiSelected;

  /// Enters multi-selection mode picking this row (long-press).
  final VoidCallback? onLongPress;

  final AppLocalizations l10n;

  /// The status dot's color for its current state (issue #209): orange while
  /// waiting, green while active, violet while unread.
  Color get _dotColor => switch (dot) {
    RowDot.waiting => Colors.orange,
    RowDot.active => Colors.green,
    RowDot.unread => Colors.deepPurple,
    RowDot.none => Colors.transparent,
  };

  /// The chip (an orb session) or the muted "host" label (a host session).
  Widget _orbIdentity(BuildContext context) {
    final orbId = session.orb;
    final scheme = Theme.of(context).colorScheme;
    if (orbId == null) {
      return Text(
        l10n.t(AppStringKey.host),
        key: ValueKey('host-${session.id}'),
        style: TextStyle(fontSize: 12, color: scheme.outline),
      );
    }
    final record = orb;
    return InkWell(
      onTap: () => onOrbChipTapped?.call(orbId),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        key: ValueKey('orb-chip-$orbId'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: scheme.outlineVariant,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: orbDotColor(record?.state ?? ''),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            // Bounded (issue #364): the name ellipsizes inside the pill
            // instead of taking its full intrinsic width and overflowing
            // the chip's inner row. A short name still hugs its content
            // (the row stays MainAxisSize.min).
            Flexible(
              child: Text(
                record?.name ?? orbId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          key: ValueKey('session-${session.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              if (multiSelectionMode) ...[
                Icon(
                  key: ValueKey('multi-select-${session.id}'),
                  multiSelected ? Icons.check_circle : Icons.circle_outlined,
                  size: 20,
                  color: multiSelected
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        // The row's status dot (before the title), one spot
                        // with three mutually exclusive states, in precedence
                        // order (issue #209): orange while the session is
                        // waiting on a permission or question (the row's
                        // `waiting` fact — it beats the green active dot, so a
                        // session still marked active during the block reads
                        // orange), green while its turn is active (the
                        // `active` fact), or violet while its turn ended
                        // unviewed (the module's unread mark, issue #207).
                        // The precedence is the module's (dotFor); an
                        // inactive, non-waiting, non-unread row shows none.
                        if (dot != RowDot.none) ...[
                          Container(
                            key: ValueKey('${dot.name}-${session.id}'),
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: _dotColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Text(
                            // A just-created session has no title yet (the
                            // agent sets it on its first turn): the row
                            // reads its directory until `session.renamed`.
                            session.title.isNotEmpty
                                ? session.title
                                : session.location,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        // Flexible, not Expanded (issue #364): the chip takes
                        // only as much of the subtitle row as it needs, and a
                        // long name/id ellipsizes inside the pill instead of
                        // taking the row's full width and squeezing the
                        // location to 0 (Expanded would eat all the leftover
                        // width).
                        Flexible(child: _orbIdentity(context)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            session.location,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.outline,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // The row's Stop (issue #165): offered only while the Turn is
              // Active (the green dot is on) and there is a cancel seam. One
              // tap interrupts the turn on the owning service; the dot goes
              // out on the bridge's `session.turn.cancelled` (in place, no
              // refetch) or the service's terminal `session.execution.interrupted`.
              // Busy (spinner, ignores presses) while the cancel is in flight.
              if (session.active && onStop != null && !multiSelectionMode) ...[
                IconButton(
                  key: ValueKey('stop-${session.id}'),
                  tooltip: l10n.t(AppStringKey.stopTurn),
                  icon: stopping
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.stop, size: 18),
                  onPressed: stopping ? null : onStop,
                ),
                const SizedBox(width: 4),
              ],
              // The row's pin / unpin (issue #238): a filled pin while the row
              // is in the pinned block, an outlined one while it is not — the
              // state is carried by the icon (filled vs. outline), not by a
              // separate badge. Offered on every row with a client (host and
              // orb alike — the pin keys on the session id, which a host↔orb
              // move preserves); gone while the row shows a progress spinner
              // (delete, archive, move, export); busy (spinner, ignores
              // presses) while the order write is in flight.
              if (onPin != null &&
                  !deleting &&
                  !moving &&
                  !exporting &&
                  !multiSelectionMode) ...[
                IconButton(
                  key: ValueKey('pin-${session.id}'),
                  tooltip: session.pinned
                      ? l10n.t(AppStringKey.unpinSession)
                      : l10n.t(AppStringKey.pinSession),
                  icon: pinning
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          session.pinned
                              ? Icons.push_pin
                              : Icons.push_pin_outlined,
                          size: 18,
                        ),
                  onPressed: pinning ? null : onPin,
                ),
                const SizedBox(width: 4),
              ],
              multiSelectionMode
                  ? const SizedBox.shrink()
                  : deleting || archiving || moving || exporting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : PopupMenuButton<String>(
                      key: ValueKey('menu-${session.id}'),
                      tooltip: l10n.t(AppStringKey.moreActions),
                      onSelected: (action) {
                        switch (action) {
                          case 'delete':
                            onDelete(session);
                          case 'archive':
                            onArchive?.call();
                          case 'unarchive':
                            onUnarchive?.call();
                          case 'move-to-orb':
                            onMoveToOrb?.call(session);
                          case 'export-workspace':
                            onExportWorkspace?.call(session);
                        }
                      },
                      itemBuilder: (context) => [
                        // The archive's two faces (issue #235): **Archive**
                        // on the Active surface (the row is not archived
                        // yet), **Unarchive** on the Archived surface (it is).
                        // Non-destructive — no confirm dialog; the menu
                        // carries the note instead. The row moves between
                        // surfaces on the event the route emits.
                        if (session.archived)
                          PopupMenuItem(
                            value: 'unarchive',
                            child: Text(l10n.t(AppStringKey.unarchive)),
                          )
                        else
                          PopupMenuItem(
                            value: 'archive',
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(l10n.t(AppStringKey.archive)),
                                Text(l10n.t(AppStringKey.archiveHint)),
                              ],
                            ),
                          ),
                        // Orb sessions only (issue #98, spec §3.4): the
                        // `docker cp` export of the orb's workspace.
                        if (session.orb != null)
                          PopupMenuItem(
                            value: 'export-workspace',
                            child: Text(l10n.t(AppStringKey.exportWorkspace)),
                          ),
                        // Host sessions only (issue #97): an orb session
                        // already lives on its orb.
                        if (session.orb == null)
                          PopupMenuItem(
                            value: 'move-to-orb',
                            child: Text(l10n.t(AppStringKey.moveToOrb)),
                          ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(l10n.t(AppStringKey.deleteSession)),
                        ),
                      ],
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The chip's state dot (spec §9.2): green running, amber preparing, red
/// broken, grey otherwise (stopped, orphaned, unknown) — read from the state
/// machine's named kind (issue #281, S11c).
Color orbDotColor(String state) {
  switch (OrbState.parse(state).kind) {
    case OrbStateKind.running:
      return Colors.green;
    case OrbStateKind.preparing:
      return Colors.orange;
    case OrbStateKind.brokenWorkspace:
    case OrbStateKind.brokenState:
    case OrbStateKind.brokenShell:
      return Colors.red;
    case OrbStateKind.stopped:
    case OrbStateKind.cleanupPending:
    case OrbStateKind.orphan:
    case null:
      return Colors.grey;
  }
}
