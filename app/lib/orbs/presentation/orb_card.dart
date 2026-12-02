import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../sessions/model/session.dart';
import '../model/orb.dart';
import '../model/orb_state_machine.dart';
import '../orbs_providers.dart';

/// The grid layout of the Orbs tab's presentation (the card and the grid
/// agree on it): the cell size and the spacing.
const double gridPadding = 12;
const double cardWidth = 280;
const double cardHeight = 204;

/// The stage prefix of the entrypoint's log lines (spec §9.3): a line carrying
/// it changed the card's state word.
const String orbStagePrefix = '[orb] stage: ';

/// One workspace card (spec §9.1): the state dot + word, `project · branch`,
/// the session count, the PR badge when the PR is open, and the lifecycle
/// actions on the card itself. The card is the view of the orb — there is no
/// detail screen.
///
/// One piece of the Orbs tab's presentation (issue #466's decomposition): a
/// [ConsumerStatefulWidget] that reads its in-flight action flags, its session
/// count, and the highlight from the tab-scoped [orbsTabControllerProvider],
/// and drives the card's actions (the confirm dialogs, the controller's action
/// calls, and the snackbars) itself. The only thing it hands back to the tab
/// is [onNewSession] — opening the created session's structured view, which
/// needs the tab's sessions client and event stream.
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
    );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _cardTap(orb),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          key: ValueKey('orb-${orb.id}'),
          margin: const EdgeInsets.all(gridPadding / 2),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: state.highlight == orb.id
                ? Border.all(color: Colors.amber, width: 2)
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    key: ValueKey('orb-state-${orb.id}'),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: stateColor(orb.state),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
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
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${orb.project} · ${orb.branch}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Text(
                    stateWord(orb.state),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: stateColor(orb.state),
                    ),
                  ),
                  if (detail != null) ...[
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: scheme.outline),
                      ),
                    ),
                  ],
                  const Spacer(),
                  Text(
                    _sessionCount(state) == 1
                        ? '1 session'
                        : '${_sessionCount(state)} sessions',
                    style: TextStyle(fontSize: 12, color: scheme.outline),
                  ),
                ],
              ),
              const Spacer(),
              // The actions wrap: on a narrow card (one column) the buttons
              // flow to a second line instead of overflowing.
              Wrap(
                spacing: 4,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: _actions(orb, state)
                    .map((action) => _ActionButton(action: action, orb: orb))
                    .toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  int _sessionCount(OrbsTabState state) =>
      state.sessionCounts[widget.orb.id] ?? 0;

  /// The tap on a card (spec §9.1: the card is the view — no detail screen):
  /// the only effect is clearing the highlight when the card carries it.
  void _cardTap(OrbRecord orb) {
    final state = ref.read(orbsTabControllerProvider);
    if (state.highlight != orb.id) return;
    _controller.setHighlight(null);
  }

  /// The PR badge: open the PR in an external browser (the app cannot render
  /// GitHub).
  Future<void> _openPr(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      _snackBar('Could not open the pull request.');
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
            child: const Text('Cancel'),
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
      'Stop this orb?',
      '"${orb.name}" will be stopped: its sessions are moved to the host as '
          'plain sessions first, and the container is stopped last. The '
          'workspace and branch are untouched.',
      'Stop',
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
      'Start with fresh state?',
      '"${orb.name}" starts over with a fresh opencode state. Its workspace '
          'is kept — uncommitted work included — but its in-orb sessions are '
          'lost.',
      'Start',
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
      'Force delete this orb?',
      '"${orb.name}" carries work that the guard will not delete on its own — '
          'uncommitted changes, unpushed commits, or a workspace that cannot '
          'be verified. Force delete removes the container, the workspace and '
          'data volumes, and the state directory: everything in the orb is '
          'discarded. This cannot be undone.',
      'Force delete',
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
      'Clean up the orphan?',
      'This removes the orphaned volumes and state directory of "'
          '${orb.name}". The orb has no container; this cannot be undone.',
      'Clean up',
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
  List<_CardAction> _actions(OrbRecord orb, OrbsTabState state) {
    final stopping = state.stopping.contains(orb.id);
    final waking = state.waking.contains(orb.id);
    final creatingSession = state.creatingSession.contains(orb.id);
    final updating = state.updating.contains(orb.id);
    final deleting = state.deleting.contains(orb.id);
    final freshStating = state.freshStating.contains(orb.id);
    final update = _CardAction(
      label: updating ? 'Updating…' : 'Update',
      enabled: true,
      onPressed: () => _update(orb),
    );
    final forceDelete = _CardAction(
      label: deleting ? 'Deleting…' : 'Force delete',
      enabled: true,
      onPressed: () => _confirmForceDelete(orb),
    );
    final freshState = _CardAction(
      label: freshStating ? 'Starting…' : 'Fresh state',
      enabled: !freshStating,
      onPressed: () => _confirmFreshState(orb),
    );
    // A cleanup-pending orb (`cleanup_pending:<reason>`) is a stopped orb
    // under the badge (issue #101): the same actions, including the human's
    // force-delete — the documented exit for a leaked variant (§2.10.4).
    final s = OrbState.parse(orb.state);
    if (s.isStoppedLike) {
      return [
        _CardAction(
          label: waking ? 'Waking…' : 'Wake',
          enabled: true,
          onPressed: () => _wake(orb),
        ),
        update,
        forceDelete,
      ];
    }
    if (s.isRunning) {
      return [
        _CardAction(
          label: stopping ? 'Stopping…' : 'Stop',
          enabled: true,
          onPressed: () => _confirmStop(orb),
        ),
        _CardAction(
          label: creatingSession ? 'Creating…' : 'New session',
          enabled: true,
          onPressed: () => _newSession(orb),
        ),
        update,
        forceDelete,
      ];
    }
    if (s.isBrokenState) {
      return [forceDelete, freshState];
    }
    if (s.isBroken) {
      // broken:workspace and broken:shell (issue #149, §6.8): the
      // broken:shell orb's volumes and state dir are intact, so there is
      // nothing to freshen — force-delete is the exit for both, and the
      // human re-creates on a fixed image.
      return [forceDelete];
    }
    if (s.isOrphan) {
      return [
        _CardAction(
          label: 'Clean up',
          enabled: true,
          onPressed: () => _confirmCleanOrphan(orb),
        ),
      ];
    }
    return const []; // preparing and anything else: no actions
  }
}

/// One card action: the label, whether it is wired, and its handler.
class _CardAction {
  const _CardAction({
    required this.label,
    this.enabled = false,
    this.onPressed,
  });

  final String label;
  final bool enabled;
  final VoidCallback? onPressed;
}

/// The card's action button: a small text button.
class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.action, required this.orb});

  final _CardAction action;
  final OrbRecord orb;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      key: ValueKey('orb-action-${orb.id}-${action.label}'),
      style: TextButton.styleFrom(
        textStyle: const TextStyle(fontSize: 12),
        minimumSize: const Size(0, 28),
        padding: const EdgeInsets.symmetric(horizontal: 4),
      ),
      onPressed: action.enabled ? action.onPressed : null,
      child: Text(action.label),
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
String stateWord(String state) {
  switch (OrbState.parse(state).kind) {
    case OrbStateKind.running:
      return 'running';
    case OrbStateKind.stopped:
      return 'stopped';
    case OrbStateKind.preparing:
      return 'preparing';
    case OrbStateKind.cleanupPending:
      return 'cleanup pending';
    case OrbStateKind.brokenWorkspace:
    case OrbStateKind.brokenState:
    case OrbStateKind.brokenShell:
      return 'broken';
    case OrbStateKind.orphan:
      return 'orphaned';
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
}) {
  final s = OrbState.parse(state);
  final detail = s.detail;
  if (s.isPreparing && detail != null) {
    return 'stage: $detail';
  }
  switch (s.kind) {
    case OrbStateKind.brokenWorkspace:
      return 'workspace volume missing';
    case OrbStateKind.brokenState:
      return 'state directory missing';
    case OrbStateKind.brokenShell:
      // The boot's own reason, verbatim (issue #149): the card says what the
      // refusal says — an orb whose agent cannot run a command (spec §6.8).
      return bootReason ?? 'the agent cannot run a command';
    case OrbStateKind.orphan:
      return 'volumes without a container';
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
    return 'gh authentication failed: $ghAuthFailed';
  }
  if (pushFailing) return 'push to the remote is failing';
  return null;
}

/// The card's state dot (spec §9.4): amber preparing / cleanup pending, green
/// running, red broken (the shell-less orb included — it boots, but its agent
/// cannot execute, issue #149), grey stopped / orphan.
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

/// A centered, padded message — the Orbs tab's empty and "no bridge" states.
class CenteredMessage extends StatelessWidget {
  const CenteredMessage({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    key: const ValueKey('orbs-empty'),
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}

/// The Orbs tab's load-failure state: the message and a retry button.
class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('orbs-retry'),
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    ),
  );
}
