import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../../settings/settings_providers.dart';
import '../../sessions/model/session.dart';
import '../model/orb.dart';
import '../model/orb_state_machine.dart';
import '../orbs_providers.dart';
import 'orb_detail_sheet.dart';

/// The grid layout of the Orbs tab's presentation (the card and the grid
/// agree on it): the cell size and the spacing — the spacing is the app's
/// gap unit ([mockupSpacing]), the one rhythm every gap carries.
const double gridPadding = mockupSpacing;
const double cardWidth = 280;

/// The card's inner padding (the app's padding unit at 1.5x, the same card
/// padding every card in the app carries): the grid works the cell's inner
/// width out of it when it sizes a cell from the card's content
/// ([orbCardHeight]).
const double cardPadding = 1.5 * mockupPadding;

/// The card's deterministic row heights (the #917 follow-up): the grid
/// sizes a card's cell to its content ([orbCardHeight]) instead of one
/// fixed height that left a void under a stopped orb's buttons. Each row
/// the card draws reports a fixed height here, each carrying slack over the
/// rendered line (font metrics differ per platform); the slack lands in the
/// actions row's Spacer, never as an overflow.
const double cardPaddingHeight = 2 * cardPadding;
// The card's fixed rows, with slack over the rendered line in either font
// environment (the test font's tap-target floor and the live font differ);
// the slack lands as breathing room below the danger line, never as a void
// between the buttons and the divider.
const double cardHeaderHeight = 28;
const double cardMetaLineHeight = 26; // the 4px gap + the 12px meta line
// The button family's line, forced: the compact padding and the 12px text
// render at different heights per environment, so the card forces the
// line's height — the model ([orbCardHeight]) then knows it exactly and the
// card stays compact in both.
const double cardActionLineHeight = 36;
const double cardActionLineGap = 4;
const double cardDangerHeight = 17 + 36; // the divider block + the button line

/// The stage prefix of the entrypoint's log lines (spec §9.3): a line carrying
/// it changed the card's state word.
const String orbStagePrefix = '[orb] stage: ';

/// One workspace card (spec §9.1, the mockup of issue #917): the name with
/// its **status pill** on the right (the state word on a rounded chip —
/// the background a low-opacity tint of the state color, the text the state
/// color; the state dot and the separate state-word row are replaced by this
/// single pill), the **session id** when a session is known (the mockup's
/// `ses_…` line under the name), the **image provenance merged with the
/// session count** (`orb-dev · 1 session` — one outline line, issue #875's
/// provenance and the count), the state detail line (the boot stage, the
/// missing part, the push/gh causes), the PR badge when the PR is open, and
/// the lifecycle actions in their hierarchy: the **filled primary** (New
/// session while running, Wake while stopped), the **outlined secondaries**
/// (Update, Stop, … — the mockup's reading order), and **Force delete** as
/// the danger action bottom-right.
/// The card is the view of the orb — there is no detail screen.
///
/// One piece of the Orbs tab's presentation (issue #466's decomposition): a
/// [ConsumerStatefulWidget] that reads its in-flight action flags, its session
/// count, its session ids, and the highlight from the tab-scoped
/// [orbsTabControllerProvider], and drives the card's actions (the confirm
/// dialogs, the controller's action calls, and the snackbars) itself. The only
/// thing it hands back to the tab is [onNewSession] — opening the created
/// session's structured view, which needs the tab's sessions client and event
/// stream. The redesign (#917) is presentational: the state gating, the
/// dialogs, and the snackbars are the ones the tickets before it pinned.
class OrbCard extends ConsumerStatefulWidget {
  const OrbCard({super.key, required this.orb, required this.onNewSession});

  final OrbRecord orb;

  /// Opens the session created by the card's New-session action in the
  /// structured view (the same view the Sessions tab opens).
  final void Function(Session session) onNewSession;

  @override
  ConsumerState<OrbCard> createState() => OrbCardState();
}

class OrbCardState extends ConsumerState<OrbCard> {
  AppLocalizations get _l10n => AppLocalizations(
    ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
  );

  OrbsTabController get _controller =>
      ref.read(orbsTabControllerProvider.notifier);

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(orbsTabControllerProvider);
    final orb = widget.orb;
    final scheme = Theme.of(context).colorScheme;
    final detail = stateDetail(
      orb.state,
      pushFailing: orb.pushFailing,
      ghAuthFailed: orb.ghAuthFailed,
      bootReason: orb.bootReason,
      l10n: _l10n,
    );
    final sessionId = state.sessionIds[orb.id];
    final actions = _actions(orb, state);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _cardTap(orb),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          key: ValueKey('orb-${orb.id}'),
          // The card sits flush in its grid cell: the grid's spacing carries
          // the gap between cards (the app's gap unit, [mockupSpacing]) — a
          // margin here would stack on the spacing and double the visible
          // gap (the #917 follow-up: one rhythm, every gap reading the same).
          padding: const EdgeInsets.all(cardPadding),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            // The bordered card (issue #917): the outline border at rest, the
            // amber border while highlighted (the session → orb navigation).
            border: state.highlight == orb.id
                ? Border.all(color: Colors.amber, width: 2)
                : Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Row 1 (issue #917): the name + the status pill — the PR badge
              // stays when a PR is open.
              Row(
                children: [
                  Expanded(
                    child: Text(
                      orb.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (orb.pr?.isOpen == true && orb.pr!.url.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    _PrBadge(orb: orb, onTap: () => _openPr(orb.pr!.url)),
                  ],
                  const SizedBox(width: 6),
                  _StatusPill(
                    key: ValueKey('orb-state-${orb.id}'),
                    state: orb.state,
                    l10n: _l10n,
                  ),
                ],
              ),
              // Row 2 (issue #917): the session id when a session is known —
              // mono where the app renders session ids (the detail panel's
              // idiom), outline like the card's other meta lines.
              if (sessionId != null) ...[
                const SizedBox(height: 4),
                Text(
                  sessionId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: scheme.outline,
                  ),
                ),
              ],
              // Row 3 (issue #917): the image provenance merged with the
              // session count — one outline line (issue #875's provenance,
              // the count the card always carried).
              const SizedBox(height: 4),
              Text(
                '${imageProvenance(orb, _l10n)}'
                ' · ${_l10n.sessionCount(_sessionCount(state))}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              // The state detail stays its own line: the pill replaced the
              // state WORD, never the detail (the boot stage while preparing,
              // the missing part when broken, the push/gh causes).
              if (detail != null) ...[
                const SizedBox(height: 4),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
              ],
              // The action hierarchy (issue #917): the filled primary and the
              // outlined secondaries sit right under the header (the card's
              // gap unit), the danger action stays pinned bottom-right on its
              // own line — [_ActionsRow]'s Spacer carries the leftover height
              // between them, so a short card no longer opens a big void
              // between its header and its buttons. The gating is untouched —
              // `_actions` decides, this only styles.
              if (actions.isNotEmpty) ...[
                const SizedBox(height: mockupSpacing),
                Expanded(
                  child: _ActionsRow(actions: actions, orb: orb),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  int _sessionCount(OrbsTabState state) =>
      state.sessionCounts[widget.orb.id] ?? 0;

  /// The session panel's max sizes: a rounded panel sized to the content, so
  /// a long session list scrolls inside instead of growing past the window.
  static const _panelMaxWidth = 480.0;
  static const _panelMaxHeight = 560.0;

  /// The tap on a card (spec §9.1): the session detail panel opens (issue
  /// #722 — the orb's sessions with their state, turn count, and token
  /// usage); a highlight on the card is cleared as before.
  ///
  /// The panel is a centered dialog, not a bottom sheet: on a desktop window
  /// the session list reads as a dialog at the middle of the screen (the
  /// rounded [Material] panel is sized to the content, capped at
  /// [_panelMaxWidth] × [_panelMaxHeight]; a long list scrolls inside it).
  void _cardTap(OrbRecord orb) {
    final state = ref.read(orbsTabControllerProvider);
    if (state.highlight == orb.id) _controller.setHighlight(null);
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => Dialog(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: _panelMaxWidth,
            maxHeight: _panelMaxHeight,
          ),
          child: OrbDetailSheet(orb: orb),
        ),
      ),
    );
  }

  /// The PR badge: open the PR in an external browser (the app cannot render
  /// GitHub).
  Future<void> _openPr(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      _snackBar(_l10n.t(AppStringKey.couldNotOpenPr));
    }
  }

  void _snackBar(String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _confirm(
    String title,
    String content,
    String confirmLabel,
    String confirmKey,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            key: ValueKey(confirmKey),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  /// Stop (issue #97, spec §2.5): the single trigger for every orb death
  /// path, unguarded and lossless — every session is exported to the host
  /// checkout (same session id) and deleted from the orb only after its
  /// import, the container stops last. The confirm asks about the action, not
  /// about a risk. The bridge blocks until the move and the stop are done;
  /// afterwards the list re-fetches (the card is stopped).
  Future<void> _confirmStop(OrbRecord orb) async {
    final confirmed = await _confirm(
      _l10n.t(AppStringKey.stopOrbTitle),
      _l10n.fmt(AppStringKey.stopOrbBody, {'name': orb.name}),
      _l10n.t(AppStringKey.stop),
      'orb-stop-confirm',
    );
    if (!confirmed || !context.mounted) return;
    final result = await _controller.stop(orb.id);
    if (result.message != null) _snackBar(result.message!);
  }

  /// Wake (issue #97, spec §2.4): re-runs the full start path — the `.env*`
  /// re-injection, the config/auth re-copy, `docker start`, the boot wait —
  /// and removes the stop marker on success. Lossless: no confirm; the button
  /// blocks ("Waking…") for the whole boot.
  Future<void> _wake(OrbRecord orb) async {
    final result = await _controller.wake(orb.id);
    if (result.message != null) _snackBar(result.message!);
  }

  /// The broken orb's start-with-fresh-state (issue #102, spec §9.4): a normal
  /// wake over a fresh opencode state db. The confirmation states the trade:
  /// the workspace (uncommitted work included) is kept, the in-orb sessions
  /// are lost.
  Future<void> _confirmFreshState(OrbRecord orb) async {
    final confirmed = await _confirm(
      _l10n.t(AppStringKey.freshStateTitle),
      _l10n.fmt(AppStringKey.freshStateBody, {'name': orb.name}),
      _l10n.t(AppStringKey.start),
      'orb-fresh-state-confirm',
    );
    if (!confirmed || !context.mounted) return;
    final result = await _controller.freshState(orb.id);
    if (result.message != null) _snackBar(result.message!);
  }

  /// New session on the orb (issue #97, spec §9.1/§9.5): the bridge creates
  /// the session in the orb's workspace (`/workspace`) on the running service;
  /// the new session's structured view opens directly (handed to the tab).
  Future<void> _newSession(OrbRecord orb) async {
    final result = await _controller.newSession(orb.id);
    final session = result.session;
    if (session != null) widget.onNewSession(session);
    final message = result.message;
    if (message != null) _snackBar(message);
  }

  /// The per-orb image update (issue #98, spec §2.8): the bridge recreates the
  /// container on the current image over the same volumes — the workspace is
  /// preserved, the stop marker untouched (a stopped orb is recreated, not
  /// started), a running orb comes back running. Lossless and never forced:
  /// no confirm; the button blocks ("Updating…") for the whole re-boot of a
  /// running orb.
  Future<void> _update(OrbRecord orb) async {
    final result = await _controller.update(orb.id);
    if (result.message != null) _snackBar(result.message!);
  }

  /// The force delete (issue #98, spec §2.7): the confirm asks about the
  /// discard (the guard's reasons are the bridge's — the dialog names what
  /// force removes), then the bridge's protected deletion with `force: true`
  /// removes the container, the workspace and data volumes, and the state dir.
  /// A refusal anyway (or a wire failure) is a snackbar with its detail.
  Future<void> _confirmForceDelete(OrbRecord orb) async {
    final confirmed = await _confirm(
      _l10n.t(AppStringKey.forceDeleteTitle),
      _l10n.fmt(AppStringKey.forceDeleteBody, {'name': orb.name}),
      _l10n.t(AppStringKey.forceDelete),
      'orb-force-delete-confirm',
    );
    if (!confirmed || !context.mounted) return;
    final result = await _controller.forceDelete(orb.id);
    if (result.message != null) _snackBar(result.message!);
  }

  /// The explicit orphan cleanup (spec §2.2 — never auto-deleted): confirm
  /// first, then the bridge removes the orphan's labeled volumes and state dir.
  Future<void> _confirmCleanOrphan(OrbRecord orb) async {
    final confirmed = await _confirm(
      _l10n.t(AppStringKey.cleanUpTitle),
      _l10n.fmt(AppStringKey.cleanUpBody, {'name': orb.name}),
      _l10n.t(AppStringKey.cleanup),
      'orb-clean-confirm',
    );
    if (!confirmed || !context.mounted) return;
    final result = await _controller.cleanOrphan(orb.id);
    if (result.message != null) _snackBar(result.message!);
  }

  /// The card's lifecycle actions (spec §9.5), gated by state: Stop and New
  /// session while running, Wake while stopped (issue #97); the per-orb Update
  /// on a running or stopped orb (issue #98, spec §2.8) and the Force delete
  /// on a running, stopped, or broken orb (issue #98, spec §2.7); the Fresh
  /// state on a `broken:state` orb (issue #102, spec §9.4 — with the stated
  /// confirmation). A cleanup-pending orb (issue #101, spec §2.10.2) is a
  /// stopped orb under the badge: it carries the stopped card's actions — the
  /// human's force-delete is the documented exit for a leaked variant
  /// (§2.10.4). A re-issued action in the same state is a safe no-op (the
  /// controller guards on the in-flight set).
  ///
  /// The gating is the tickets' — issue #917's redesign only adds each action's
  /// place in the hierarchy ([_ActionStyle]): the filled primary (New session
  /// while running, Wake while stopped), the outlined secondaries — Update
  /// before Stop, the mockup's reading order (the #917 follow-up) — and Force
  /// delete as the danger action.
  List<_CardAction> _actions(OrbRecord orb, OrbsTabState state) {
    return [
      for (final spec in _cardActionSpecs(orb, state, _l10n))
        _CardAction(
          label: spec.label,
          style: spec.style,
          enabled: spec.kind == _ActionKind.freshState
              ? !state.freshStating.contains(orb.id)
              : true,
          onPressed: _handlerFor(spec.kind, orb),
        ),
    ];
  }

  /// The handler behind an action kind — the wiring stays on the card: the
  /// specs the grid sizes cells from ([_cardActionSpecs]) carry no handler.
  VoidCallback _handlerFor(_ActionKind kind, OrbRecord orb) => switch (kind) {
    _ActionKind.wake => () => _wake(orb),
    _ActionKind.update => () => _update(orb),
    _ActionKind.forceDelete => () => _confirmForceDelete(orb),
    _ActionKind.freshState => () => _confirmFreshState(orb),
    _ActionKind.newSession => () => _newSession(orb),
    _ActionKind.stop => () => _confirmStop(orb),
    _ActionKind.clean => () => _confirmCleanOrphan(orb),
  };
}

/// Where an action sits in the card's hierarchy (issue #917): the **filled
/// primary** — the one action the state makes meaningful (New session while
/// running, Wake while stopped) — the **outlined secondaries** (Stop, Update,
/// Fresh state, Clean up), and the **danger** action (Force delete) alone at
/// the bottom right, in the error color.
enum _ActionStyle { filled, outlined, danger }

/// One card action: the label, its place in the hierarchy ([_ActionStyle]),
/// whether it is wired, and its handler.
class _CardAction {
  const _CardAction({
    required this.label,
    required this.style,
    this.enabled = false,
    this.onPressed,
  });

  final String label;
  final _ActionStyle style;
  final bool enabled;
  final VoidCallback? onPressed;
}

/// What an action does when pressed (the card's wiring): the specs carry the
/// kind, the card maps it to its methods ([OrbCardState._handlerFor]).
enum _ActionKind {
  wake,
  update,
  forceDelete,
  freshState,
  newSession,
  stop,
  clean,
}

/// One lifecycle action before its handler: the label, the hierarchy place
/// ([_ActionStyle]), and the kind. The specs exist so the grid can size a
/// card's cell from its content alone ([orbCardHeight]).
class _CardActionSpec {
  const _CardActionSpec(this.kind, this.label, this.style);

  final _ActionKind kind;
  final String label;
  final _ActionStyle style;
}

/// The card's lifecycle actions (spec §9.5), gated by state: Stop and New
/// session while running, Wake while stopped (issue #97); the per-orb Update
/// on a running or stopped orb (issue #98, spec §2.8) and the Force delete
/// on a running, stopped, or broken orb (issue #98, spec §2.7); the Fresh
/// state on a `broken:state` orb (issue #102, spec §9.4 — with the stated
/// confirmation). A cleanup-pending orb (issue #101, spec §2.10.2) is a
/// stopped orb under the badge: it carries the stopped card's actions — the
/// human's force-delete is the documented exit for a leaked variant
/// (§2.10.4). A re-issued action in the same state is a safe no-op (the
/// controller guards on the in-flight set).
List<_CardActionSpec> _cardActionSpecs(
  OrbRecord orb,
  OrbsTabState state,
  AppLocalizations l10n,
) {
  final s = OrbState.parse(orb.state);
  if (s.isStoppedLike) {
    return [
      _CardActionSpec(
        _ActionKind.wake,
        state.waking.contains(orb.id)
            ? l10n.t(AppStringKey.waking)
            : l10n.t(AppStringKey.wake),
        _ActionStyle.filled,
      ),
      _CardActionSpec(
        _ActionKind.update,
        state.updating.contains(orb.id)
            ? l10n.t(AppStringKey.updating)
            : l10n.t(AppStringKey.update),
        _ActionStyle.outlined,
      ),
      _CardActionSpec(
        _ActionKind.forceDelete,
        state.deleting.contains(orb.id)
            ? l10n.t(AppStringKey.deleting)
            : l10n.t(AppStringKey.forceDelete),
        _ActionStyle.danger,
      ),
    ];
  }
  if (s.isRunning) {
    // The mockup's reading order (the #917 follow-up): the filled primary
    // first (New session), then the outlined secondaries — Update before
    // Stop. `_ActionsRow` keeps the list's order within the styles.
    return [
      _CardActionSpec(
        _ActionKind.update,
        state.updating.contains(orb.id)
            ? l10n.t(AppStringKey.updating)
            : l10n.t(AppStringKey.update),
        _ActionStyle.outlined,
      ),
      _CardActionSpec(
        _ActionKind.newSession,
        state.creatingSession.contains(orb.id)
            ? l10n.t(AppStringKey.creating)
            : l10n.t(AppStringKey.newSession),
        _ActionStyle.filled,
      ),
      _CardActionSpec(
        _ActionKind.stop,
        state.stopping.contains(orb.id)
            ? l10n.t(AppStringKey.stopping)
            : l10n.t(AppStringKey.stop),
        _ActionStyle.outlined,
      ),
      _CardActionSpec(
        _ActionKind.forceDelete,
        state.deleting.contains(orb.id)
            ? l10n.t(AppStringKey.deleting)
            : l10n.t(AppStringKey.forceDelete),
        _ActionStyle.danger,
      ),
    ];
  }
  if (s.isBrokenState) {
    return [
      _CardActionSpec(
        _ActionKind.forceDelete,
        state.deleting.contains(orb.id)
            ? l10n.t(AppStringKey.deleting)
            : l10n.t(AppStringKey.forceDelete),
        _ActionStyle.danger,
      ),
      _CardActionSpec(
        _ActionKind.freshState,
        state.freshStating.contains(orb.id)
            ? l10n.t(AppStringKey.starting)
            : l10n.t(AppStringKey.freshState),
        _ActionStyle.outlined,
      ),
    ];
  }
  if (s.isBroken) {
    // broken:workspace and broken:shell (issue #149, §6.8): the
    // broken:shell orb's volumes and state dir are intact, so there is
    // nothing to freshen — force-delete is the exit for both, and the
    // human re-creates on a fixed image.
    return [
      _CardActionSpec(
        _ActionKind.forceDelete,
        state.deleting.contains(orb.id)
            ? l10n.t(AppStringKey.deleting)
            : l10n.t(AppStringKey.forceDelete),
        _ActionStyle.danger,
      ),
    ];
  }
  if (s.isOrphan) {
    return [
      _CardActionSpec(
        _ActionKind.clean,
        l10n.t(AppStringKey.cleanup),
        _ActionStyle.outlined,
      ),
    ];
  }
  return const []; // preparing and anything else: no actions
}

/// The card's content height at [innerWidth] (the grid cell's width minus
/// the card's padding): the grid sizes its cell to the tallest card it shows
/// — a grid of stopped orbs is as compact as their content (the #917
/// follow-up: the old fixed cell left a void under their buttons), and a
/// running orb's extra rows still fit. Deterministic by construction: the
/// card's rows are the fixed-height boxes above and the button lines are
/// chunked here with the same measurement [_ActionsRow] lays out.
double orbCardHeight(
  OrbRecord orb,
  OrbsTabState state,
  AppLocalizations l10n,
  double innerWidth,
) {
  var h = cardPaddingHeight + cardHeaderHeight;
  if (state.sessionIds[orb.id] != null) h += cardMetaLineHeight;
  h += cardMetaLineHeight; // the provenance · sessions line, always drawn
  if (stateDetail(
        orb.state,
        pushFailing: orb.pushFailing,
        ghAuthFailed: orb.ghAuthFailed,
        bootReason: orb.bootReason,
        l10n: l10n,
      ) !=
      null) {
    h += cardMetaLineHeight;
  }
  final specs = _cardActionSpecs(orb, state, l10n);
  if (specs.isNotEmpty) {
    h += mockupSpacing; // the gap under the header
    final primary = specs
        .where((spec) => spec.style != _ActionStyle.danger)
        .toList();
    final lines = _actionLines(primary, innerWidth).length;
    if (lines > 0) {
      h += lines * cardActionLineHeight + (lines - 1) * cardActionLineGap;
    }
    if (specs.any((spec) => spec.style == _ActionStyle.danger)) {
      h += cardDangerHeight;
    }
  }
  return h;
}

/// The primary actions chunked into button lines at [innerWidth]: each
/// button measures its label at the button family's text size plus its
/// horizontal padding, border, and slack — an overestimate only costs a
/// line, never an overflow. The app's locales are LTR; the model measures
/// LTR like the layout does.
List<List<_CardActionSpec>> _actionLines(
  List<_CardActionSpec> primary,
  double innerWidth,
) {
  return _chunkByWidth(primary, innerWidth, (spec) => _buttonWidth(spec.label));
}

/// [items] chunked into rows no wider than [width], by [widthOf].
List<List<T>> _chunkByWidth<T>(
  List<T> items,
  double width,
  double Function(T) widthOf,
) {
  final lines = <List<T>>[];
  var line = <T>[];
  var used = 0.0;
  for (final item in items) {
    final itemWidth = widthOf(item);
    final gap = line.isEmpty ? 0.0 : mockupSpacing;
    if (line.isNotEmpty && used + gap + itemWidth > width) {
      lines.add(line);
      line = [item];
      used = itemWidth;
    } else {
      line.add(item);
      used += gap + itemWidth;
    }
  }
  if (line.isNotEmpty) lines.add(line);
  return lines;
}

double _buttonWidth(String label) {
  final painter = TextPainter(
    text: TextSpan(text: label, style: cardButtonTextStyle),
    textDirection: TextDirection.ltr,
  )..layout();
  // 36px of horizontal padding, the outlined border, and slack for the
  // font's rounding: the buttons the row lays out measure the same.
  return painter.width + 40;
}

/// The button family's text (the #917 follow-up): 12px on every card button.
const TextStyle cardButtonTextStyle = TextStyle(fontSize: 12);

/// The card's action row (issue #917): the filled primary and the outlined
/// secondaries wrap on top (the filled first), the danger action sits on its
/// own line bottom-right. The danger sits alone below rather than beside the
/// Wrap: a Row's non-flex child gets no width bound, and the longest danger
/// label (FR `Suppression forcée`, 232px at the test font) would starve the
/// Wrap to a few pixels and wrap every glyph onto its own line. The gating
/// and the order are [OrbCardState._actions]' — this row only partitions the
/// actions by style and renders them.
class _ActionsRow extends StatelessWidget {
  const _ActionsRow({required this.actions, required this.orb});

  final List<_CardAction> actions;
  final OrbRecord orb;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primary = <_CardAction>[
      ...actions.where((a) => a.style == _ActionStyle.filled),
      ...actions.where((a) => a.style == _ActionStyle.outlined),
    ];
    final danger = actions
        .where((a) => a.style == _ActionStyle.danger)
        .toList();
    // The primary buttons are chunked into fixed-height lines at the
    // card's inner width (the constraints this row is given): the same
    // measurement the grid's height model uses ([orbCardHeight]), so the
    // laid-out lines and the sized cell agree by construction.
    return LayoutBuilder(
      builder: (context, constraints) {
        final lines = _chunkByWidth(
          primary,
          constraints.maxWidth,
          (action) => _buttonWidth(action.label),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < lines.length; i++) ...[
              if (i > 0) const SizedBox(height: cardActionLineGap),
              SizedBox(
                height: cardActionLineHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (var j = 0; j < lines[i].length; j++) ...[
                      if (j > 0) const SizedBox(width: mockupSpacing),
                      _ActionButton(action: lines[i][j], orb: orb),
                    ],
                  ],
                ),
              ),
            ],
            // The danger action follows the button lines (the #917 mockup's
            // reading order): the divider and the bottom-right line sit right
            // under the buttons. Any leftover cell height lands below this
            // line, reading as the card's breathing room — the card no longer
            // opens a void between its header and its buttons.
            // `_actions` carries at most one danger action (Force delete), so the
            // bottom-right line renders it alone — under the same divider the
            // Image presets section draws between its rows (the #917 follow-up,
            // the mockup). The divider breathes at the app's gap unit
            // ([mockupSpacing]), the one rhythm every gap in the app carries.
            if (danger.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: mockupSpacing),
                child: Divider(
                  height: 1,
                  thickness: 1,
                  color: scheme.outlineVariant,
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: SizedBox(
                  height: cardActionLineHeight,
                  child: _DangerButton(action: danger.first, orb: orb),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// The card's filled or outlined action (issue #917): a small button — the
/// label wraps inside the button rather than overflowing the card — the
/// primary filled, the secondaries outlined.
class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.action, required this.orb});

  final _CardAction action;
  final OrbRecord orb;

  @override
  Widget build(BuildContext context) {
    // The card's button family is explicit here (compact height, roomy label
    // margin — the #917 follow-up's mockup weight): the widget test pumps a
    // stock MaterialApp, where the theme's token would not apply and the
    // M3 default 40px buttons would overflow the fixed card height.
    const minimumSize = Size(0, 32);
    const padding = EdgeInsets.symmetric(horizontal: 18, vertical: 8);
    if (action.style == _ActionStyle.filled) {
      return FilledButton(
        key: ValueKey('orb-action-${orb.id}-${action.label}'),
        style: FilledButton.styleFrom(
          textStyle: cardButtonTextStyle,
          minimumSize: minimumSize,
          padding: padding,
        ),
        onPressed: action.enabled ? action.onPressed : null,
        child: Text(action.label),
      );
    }
    return OutlinedButton(
      key: ValueKey('orb-action-${orb.id}-${action.label}'),
      style: OutlinedButton.styleFrom(
        textStyle: cardButtonTextStyle,
        minimumSize: minimumSize,
        padding: padding,
      ),
      onPressed: action.enabled ? action.onPressed : null,
      child: Text(action.label),
    );
  }
}

/// The danger action (issue #917): Force delete — the one destructive
/// action, always the last button, bottom-right, in the error color (a plain
/// text button, so the danger reads as a risk and not as a routine action).
class _DangerButton extends StatelessWidget {
  const _DangerButton({required this.action, required this.orb});

  final _CardAction action;
  final OrbRecord orb;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      key: ValueKey('orb-action-${orb.id}-${action.label}'),
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.error,
        textStyle: cardButtonTextStyle,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      ),
      onPressed: action.enabled ? action.onPressed : null,
      child: Text(action.label),
    );
  }
}

/// The status pill (issue #917): the state word on a rounded chip — the
/// background a low-opacity tint of the state color, the text the state
/// color ([stateColor]). It replaces the state dot and the separate
/// state-word row; the state detail stays its own line below.
class _StatusPill extends StatelessWidget {
  const _StatusPill({super.key, required this.state, required this.l10n});

  final String state;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final color = stateColor(state);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        stateWord(state, l10n),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: color,
        ),
      ),
    );
  }
}

/// The PR badge (spec §9.1): rendered when the PR is open; tapping it opens
/// the PR in an external browser.
class _PrBadge extends StatelessWidget {
  const _PrBadge({required this.orb, required this.onTap});

  final OrbRecord orb;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    key: ValueKey('pr-${orb.id}'),
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.link, size: 12),
          SizedBox(width: 3),
          Text(
            'PR',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    ),
  );
}

/// The orb's state word on the card (spec §9.4): read from the state machine's
/// named kind, so a new orb state is a module change the switch is forced to
/// answer (issue #281, S11c).
String stateWord(
  String state, [
  AppLocalizations l10n = const AppLocalizations(AppLocale.english),
]) {
  switch (OrbState.parse(state).kind) {
    case OrbStateKind.running:
      return l10n.t(AppStringKey.orbStateRunning);
    case OrbStateKind.stopped:
      return l10n.t(AppStringKey.orbStateStopped);
    case OrbStateKind.preparing:
      return l10n.t(AppStringKey.orbStatePreparing);
    case OrbStateKind.cleanupPending:
      return l10n.t(AppStringKey.orbStateCleanupPending);
    case OrbStateKind.brokenWorkspace:
    case OrbStateKind.brokenState:
    case OrbStateKind.brokenShell:
      return l10n.t(AppStringKey.orbStateBroken);
    case OrbStateKind.orphan:
      return l10n.t(AppStringKey.orbStateOrphaned);
    case null:
      return state;
  }
}

/// The state's detail line: the current boot stage while preparing, the
/// missing part when broken, the reason when cleanup is pending, the broken
/// push when the branch is not reaching the remote (issue #120 — the orb
/// works, but the return channel is down; the louder state details win when
/// there is one).
String? stateDetail(
  String state, {
  bool pushFailing = false,
  String? ghAuthFailed,
  String? bootReason,
  AppLocalizations l10n = const AppLocalizations(AppLocale.english),
}) {
  final s = OrbState.parse(state);
  final detail = s.detail;
  if (s.isPreparing && detail != null) {
    return l10n.fmt(AppStringKey.stagePrefix, {'detail': detail});
  }
  switch (s.kind) {
    case OrbStateKind.brokenWorkspace:
      return l10n.t(AppStringKey.workspaceVolumeMissing);
    case OrbStateKind.brokenState:
      return l10n.t(AppStringKey.stateDirectoryMissing);
    case OrbStateKind.brokenShell:
      // The boot's own reason, verbatim (issue #149): the card says what the
      // refusal says — an orb whose agent cannot run a command (spec §6.8).
      return bootReason ?? l10n.t(AppStringKey.agentCannotRun);
    case OrbStateKind.orphan:
      return l10n.t(AppStringKey.volumesWithoutContainer);
    case OrbStateKind.preparing:
    case null:
    case OrbStateKind.running:
    case OrbStateKind.stopped:
    case OrbStateKind.cleanupPending:
      break;
  }
  if (s.kind == OrbStateKind.cleanupPending && detail != null) {
    return detail;
  }
  // The dead gh (issue #145) is the STRONGER signal: it also breaks the
  // push, so "push is failing" would be the symptom of this cause, not a
  // competing verdict. Say why first.
  if (ghAuthFailed != null && ghAuthFailed.isNotEmpty) {
    return l10n.fmt(AppStringKey.ghAuthFailed, {'detail': ghAuthFailed});
  }
  if (pushFailing) return l10n.t(AppStringKey.pushFailing);
  return null;
}

/// The recorded `ocb.image` tag's scheme (issue #852): `orb:<slug>-<hash>`,
/// `<hash>` the tag's first 12 hex characters — the shape the bridge writes
/// for a preset image's tag. The slug is the preset's immutable name.
final RegExp _presetTagPattern = RegExp(
  r'^orb:([a-z0-9][a-z0-9-]*)-[0-9a-f]{12}$',
);

/// The card's image-provenance segment (spec #846, issue #875): the preset
/// name resolved from the orb's recorded `ocb.image` tag — the tag's slug
/// IS the preset's immutable name, so the tag resolves to the name with no
/// preset-store lookup. No tag (a legacy orb on the retired all-in-one
/// image, GLOSSARY: Legacy image — its create named no image, so no label
/// was recorded) names it the localized `legacy image`; a tag that matches
/// no scheme shows verbatim — the recorded tag is data, and the card says
/// what was recorded.
///
/// The card merges this segment with the session count on one outline line
/// (issue #917: `orb-dev · 1 session`), so this function returns the
/// provenance half alone.
String imageProvenance(OrbRecord orb, AppLocalizations l10n) {
  final tag = orb.image;
  if (tag == null || tag.isEmpty) return l10n.t(AppStringKey.legacyImage);
  return _presetTagPattern.firstMatch(tag)?.group(1) ?? tag;
}

/// The state's color on the card (spec §9.4): the status pill's tint and
/// text (issue #917) — amber preparing / cleanup pending, green running, red
/// broken (the shell-less orb included — it boots, but its agent cannot
/// execute, issue #149), grey stopped / orphan.
Color stateColor(String state) {
  switch (OrbState.parse(state).kind) {
    case OrbStateKind.running:
      return Colors.green;
    case OrbStateKind.preparing:
    case OrbStateKind.cleanupPending:
      return Colors.orange;
    case OrbStateKind.brokenWorkspace:
    case OrbStateKind.brokenState:
    case OrbStateKind.brokenShell:
      return Colors.red;
    case OrbStateKind.stopped:
    case OrbStateKind.orphan:
    case null:
      return Colors.grey;
  }
}
