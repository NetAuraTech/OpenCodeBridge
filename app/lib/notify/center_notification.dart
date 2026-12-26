import '../core/ui/locale.dart';
import '../bridge/events/bridge_event.dart';
import '../sessions/model/event_frame.dart';
import '../sessions/model/opencode_event_types.dart';
import 'deep_link.dart';
import 'notify_kind.dart';

/// One entry of the client-side notification center (issue #782): a recent
/// permission, turn, Docker, or AFK event off the unified bridge event
/// stream, with the existing deep link that opens it.
///
/// The center is fed by the same stream the push dispatcher reads, but it
/// records in-app regardless of the per-event push toggles (spec #765):
/// quiet hours suppress pushes, never the center.
class CenterNotification {
  const CenterNotification({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.created,
    this.deepLink,
  });

  /// The event's identity: its stream `id` when present, else a deterministic
  /// `type@created:target` fallback. The provider deduplicates on it, so a
  /// reconnect replaying the same event does not duplicate the entry.
  final String id;

  /// The push kind this event belongs to (permission, turn, Docker, AFK).
  final NotifyKind kind;

  final String title;
  final String body;

  /// The event's `created` epoch milliseconds.
  final int created;

  /// Where tapping the entry lands (a session, a container, or an external
  /// URL), or `null` when the event carries no resolvable target — an AFK
  /// failure, whose session the bridge resolves push-side only.
  final DeepLink? deepLink;

  bool get hasLink => deepLink != null;

  @override
  bool operator ==(Object other) =>
      other is CenterNotification &&
      other.id == id &&
      other.kind == kind &&
      other.title == title &&
      other.body == body &&
      other.created == created &&
      other.deepLink == deepLink;

  @override
  int get hashCode => Object.hash(id, kind, title, body, created, deepLink);

  @override
  String toString() =>
      'CenterNotification($kind: $title, id: $id, link: $deepLink)';
}

/// Maps one stream event to a center entry, or `null` when the event is not a
/// notification (text deltas, usage, turn starts, …) or carries no usable
/// target (a session event with no session id, a Docker event with no name,
/// an AFK PR event with no PR URL).
CenterNotification? centerNotificationFromEvent(
  BridgeEvent event, [
  AppLocalizations l10n = const AppLocalizations(AppLocale.english),
]) {
  switch (event.type) {
    case OpencodeEventType.permissionAsked:
      final sessionId = event.sessionId;
      if (sessionId == null) return null;
      return CenterNotification(
        id: _identity(event, sessionId),
        kind: NotifyKind.permissionAsked,
        title: l10n.t(AppStringKey.centerPermissionRequested),
        body: sessionId,
        created: event.created,
        deepLink: DeepLink.session(sessionId),
      );
    case OpencodeEventType.sessionExecutionSucceeded:
    case OpencodeEventType.sessionExecutionFailed:
    case OpencodeEventType.sessionExecutionInterrupted:
    case BridgeEventType.turnCancelled:
      final sessionId = event.sessionId;
      if (sessionId == null) return null;
      final title = switch (event.type) {
        OpencodeEventType.sessionExecutionSucceeded => l10n.t(
          AppStringKey.centerTurnFinished,
        ),
        OpencodeEventType.sessionExecutionFailed => l10n.t(
          AppStringKey.centerTurnFailed,
        ),
        BridgeEventType.turnCancelled => l10n.t(AppStringKey.centerTurnStopped),
        _ => l10n.t(AppStringKey.centerTurnInterrupted),
      };
      return CenterNotification(
        id: _identity(event, sessionId),
        kind: NotifyKind.turnEnded,
        title: title,
        body: sessionId,
        created: event.created,
        deepLink: DeepLink.session(sessionId),
      );
    case BridgeEventType.dockerContainerStopped:
    case BridgeEventType.dockerContainerCrashed:
      final name = event.data['name'];
      if (name is! String || name.isEmpty) return null;
      final crashed = event.type == BridgeEventType.dockerContainerCrashed;
      final exitCode = event.data['exitCode'];
      return CenterNotification(
        id: _identity(event, name),
        kind: NotifyKind.dockerContainer,
        title: crashed
            ? l10n.t(AppStringKey.centerContainerCrashed)
            : l10n.t(AppStringKey.centerContainerStopped),
        body: crashed && exitCode is int
            ? l10n.fmt(AppStringKey.centerContainerExit, {
                'name': name,
                'exitCode': exitCode,
              })
            : name,
        created: event.created,
        deepLink: DeepLink.container(name),
      );
    case BridgeEventType.afkPrOpen:
      final prUrl = event.data['prUrl'];
      if (prUrl is! String || prUrl.isEmpty) return null;
      final issue = _afkIssue(event);
      return CenterNotification(
        id: _identity(event, prUrl),
        kind: NotifyKind.afkRun,
        title: l10n.t(AppStringKey.centerAfkPrOpened),
        body: issue ?? '',
        created: event.created,
        deepLink: DeepLink.external(prUrl),
      );
    case BridgeEventType.afkFailed:
      final issue = _afkIssue(event);
      final sessionId = event.sessionId;
      return CenterNotification(
        id: _identity(event, _afkTarget(event)),
        kind: NotifyKind.afkRun,
        title: l10n.t(AppStringKey.centerAfkFailed),
        body: issue == null
            ? _afkReason(event)
            : l10n.fmt(AppStringKey.centerAfkNeedsTriage, {'issue': issue}),
        created: event.created,
        deepLink: sessionId == null ? null : DeepLink.session(sessionId),
      );
    case BridgeEventType.afkReadyAdmitted:
      final issue = _afkIssue(event);
      if (issue == null) return null;
      return CenterNotification(
        id: _identity(event, _afkTarget(event)),
        kind: NotifyKind.afkRun,
        title: l10n.t(AppStringKey.centerAfkIssueAdmitted),
        body: issue,
        created: event.created,
      );
    default:
      return null;
  }
}

/// The event's identity: its stream `id` when present, else a deterministic
/// `type@created:target` fallback so the same replayed frame deduplicates.
String _identity(BridgeEvent event, String target) =>
    event.id.isNotEmpty ? event.id : '${event.type}@${event.created}:$target';

/// `"<title> · #<n>"` when the event names an issue, else `null`.
String? _afkIssue(BridgeEvent event) {
  final title = event.data['title'];
  final number = event.data['issueNumber'];
  if (title is! String || title.isEmpty || number is! int) return null;
  return '$title · #$number';
}

String _afkReason(BridgeEvent event) {
  final reason = event.data['reason'];
  if (reason is String && reason.isNotEmpty) return reason;
  final repo = event.data['repo'];
  return repo is String && repo.isNotEmpty ? repo : '';
}

String _afkTarget(BridgeEvent event) {
  final repo = event.data['repo'];
  final number = event.data['issueNumber'];
  if (repo is String && number is int) return '$repo#$number';
  return _afkReason(event);
}
