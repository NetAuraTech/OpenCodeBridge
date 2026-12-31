import 'dart:async';

import '../../notify/deep_link.dart';
import '../events/bridge_event.dart';
import '../../sessions/model/event_frame.dart';
import '../core/http/event_connection.dart';
import '../../sessions/model/opencode_event_types.dart';
import '../../sessions/model/cancel_dedup.dart';
import '../../notify/notify_kind.dart';
import 'notify_service.dart';

/// The bridge's push fan-out (issue #24), attached to the event hub as a
/// downstream [EventConnection] alongside the SSE connections: it maps the
/// push events onto [NotifyService.send].
///
/// Like an SSE connection it receives every payload the hub fans out
/// (verbatim `data:` strings) and stays attached for the hub's whole
/// lifetime; the per-kind toggle filtering happens in the [NotifyService],
/// so a device with every toggle off simply receives nothing.
///
/// The session identity is read from the shared event envelope's [BridgeEvent.
/// sessionId] (the one owner of the session-identity rule, issue #254): the
/// dispatcher decodes each frame with [parseEventFrame] and never re-derives
/// the session id by hand (issue #256, S2c).
class PushDispatcher implements EventConnection {
  PushDispatcher(this._service, {this.sessionLabel, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final NotifyService _service;

  /// Resolves a session id to its home-list title for the push body; the
  /// id itself is the fallback (a session the service no longer lists).
  final Future<String> Function(String sessionID)? sessionLabel;

  final Completer<void> _done = Completer<void>();

  /// The wall clock the container throttle window is measured against (the
  /// tests inject it; the dispatcher itself never advances it).
  final DateTime Function() _now;

  /// The container-push throttle window (issue #580): at most one push per
  /// container name per window — a container that dies twice in quick
  /// succession (a crash then a restart, or a rapid die/restart cycle) is
  /// announced once, not per exit. Five minutes keeps a restarted orb's
  /// later exit from stacking while a flapping container stays quiet.
  static const Duration _containerPushWindow = Duration(minutes: 5);

  /// The per-name container push throttle (issue #580): the last time this
  /// dispatcher sent a push for each container name. A die inside the
  /// window of a previous one for the same name is dropped. Only names
  /// that actually pushed land here — the ephemeral filter (see [_docker])
  /// drops the one-shot containers before they reach the map.
  final Map<String, DateTime> _lastContainerPush = {};

  /// The cancel's follow-on dedup (issues #164, #258): the service settles
  /// a cancelled turn with its own terminal `session.execution.interrupted`,
  /// and this classifier says when that terminal is the follow-on of a
  /// cancel the dispatcher already announced as "Turn stopped" (suppress
  /// it) rather than a genuine interrupt.
  final CancelDedup _dedup = CancelDedup();

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> write(String rawPayload) async {
    final event = parseEventFrame(rawPayload);
    if (event == null) return;
    switch (event.type) {
      case BridgeEventType.dockerContainerStopped:
      case BridgeEventType.dockerContainerCrashed:
        await _docker(event);
        break;
      case BridgeEventType.turnCancelled:
        await _reportCancel(event);
        break;
      case OpencodeEventType.sessionExecutionStarted:
        // A fresh turn: a stale cancel marker (a terminal missed across a
        // restart) must not suppress this turn's later outcomes.
        final id = event.sessionId;
        if (id != null) _dedup.started(id);
        break;
      case OpencodeEventType.permissionAsked:
      case OpencodeEventType.sessionExecutionSucceeded:
      case OpencodeEventType.sessionExecutionFailed:
      case OpencodeEventType.sessionExecutionInterrupted:
        await _opencode(event);
        break;
      default:
      // The stream also carries every other opencode event (text
      // deltas, usage, ...): not a push event.
    }
  }

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  /// The bridge-native `session.turn.cancelled` (issue #164): the cancel is
  /// announced as "Turn stopped" — not reusing "Turn failed" or "Turn
  /// interrupted". The session is remembered so its service-settled terminal
  /// (`session.execution.interrupted`) is not re-announced as an interrupt.
  Future<void> _reportCancel(BridgeEvent event) async {
    final sessionId = event.sessionId;
    if (sessionId == null) return;
    _dedup.cancelled(sessionId);
    await _service.send(
      NotifyKind.turnEnded,
      title: 'Turn stopped',
      body: await _label(sessionId),
      link: DeepLink.sessionUri(sessionId).toString(),
    );
  }

  Future<void> _opencode(BridgeEvent event) async {
    final sessionId = event.sessionId;
    if (sessionId == null) return;
    if (event.type == OpencodeEventType.sessionExecutionInterrupted &&
        _dedup.isCancelledFollowOn(sessionId)) {
      // The cancel already reported this turn's end as "Turn stopped": its
      // service terminal is the same stop, not a new outcome.
      return;
    }
    final title = switch (event.type) {
      OpencodeEventType.permissionAsked => 'Permission requested',
      OpencodeEventType.sessionExecutionSucceeded => 'Turn finished',
      OpencodeEventType.sessionExecutionFailed => 'Turn failed',
      _ => 'Turn interrupted',
    };
    final kind = event.type == OpencodeEventType.permissionAsked
        ? NotifyKind.permissionAsked
        : NotifyKind.turnEnded;
    await _service.send(
      kind,
      title: title,
      body: await _label(sessionId),
      link: DeepLink.sessionUri(sessionId).toString(),
    );
  }

  /// The docker container exit (clean or crash): issue #580 — short-lived
  /// containers (one-shot orb probes, throwaway spawns) were spamming the
  /// notification tray with ~50 "Container stopped" pushes in 30 minutes
  /// because every `die` event was pushed verbatim, with no filter and no
  /// dedup.
  ///
  /// Two rules, both on the push path only — the docker repository's
  /// emission and the hub's fan-out are untouched, so the Docker tab and
  /// the container detail screen still see every event:
  ///
  /// 1. **Ephemeral container filter**: the spam is the bridge's own
  ///    one-shot containers — the `docker run --rm` probes and spawns (the
  ///    orb deletion guard's git probe, the workspace export's tar, ...) —
  ///    which carry no `--name`, so the daemon names them itself: two
  ///    lowercase words joined by a single underscore (`sweet_gauss`,
  ///    `recursing_black`, ...), the whole lifecycle (create → start →
  ///    die → destroy) inside a second. A die for such an auto-named
  ///    container is an exit the user cannot act on: no push. A container
  ///    with a name a human chose — an orb's `orb-<id>`, a compose stack's
  ///    `<project>_<service>_<n>`, a plain `postgres` — is not this shape
  ///    and keeps pushing. The dispatcher cannot observe create/start (the
  ///    repository's event watch emits only `die` — `_handleEventLine`
  ///    filters `Action != 'die'`), so the daemon's naming shape is the
  ///    one-shot signature observable on the dispatcher's side of the hub.
  ///
  /// 2. **Per-name throttle**: at most one push per container name within
  ///    [_containerPushWindow] — a container that dies twice in quick
  ///    succession (a crash then a restart, or a rapid die/restart cycle)
  ///    is announced once, not per exit; a die after the window pushes
  ///    again.
  Future<void> _docker(BridgeEvent event) async {
    final name = event.data['name'];
    if (name is! String || name.isEmpty) return;
    // The ephemeral filter (issue #580, rule 1): the daemon's own naming
    // shape is the one-shot signature — no push for it, however it exited.
    if (_isEphemeralName(name)) return;
    // The per-name throttle (issue #580, rule 2): a die inside the window
    // of a previous push for the same name is dropped; a die after the
    // window pushes again.
    final now = _now();
    final lastPush = _lastContainerPush[name];
    if (lastPush != null && now.difference(lastPush) < _containerPushWindow) {
      return;
    }
    _lastContainerPush[name] = now;
    final link = DeepLink.containerUri(name).toString();
    if (event.type == BridgeEventType.dockerContainerStopped) {
      await _service.send(
        NotifyKind.dockerContainer,
        title: 'Container stopped',
        body: name,
        link: link,
      );
    } else {
      final exitCode = event.data['exitCode'];
      await _service.send(
        NotifyKind.dockerContainer,
        title: 'Container crashed',
        body: exitCode is int ? '$name (exit $exitCode)' : name,
        link: link,
      );
    }
  }

  /// The docker daemon's auto-generated container name (issue #580): two
  /// lowercase words joined by a single underscore — the name the daemon
  /// assigns to a `docker run` that carries no `--name` (the bridge's
  /// one-shot `--rm` probes and spawns). A name a human chose (an orb's
  /// `orb-<id>`, a compose stack's `<project>_<service>_<n>`, a plain
  /// `postgres`) is not this shape; a container a human named `word_word`
  /// would be indistinguishable from the daemon's — the known limit of the
  /// heuristic, accepted because the spam it suppresses is the daemon's
  /// own naming, not the human's.
  static final RegExp _autoGeneratedName = RegExp(r'^[a-z]+_[a-z]+$');

  /// Whether [name] is the daemon's auto-generated shape (issue #580): the
  /// ephemeral one-shot container, whose die is not pushed.
  static bool _isEphemeralName(String name) =>
      _autoGeneratedName.hasMatch(name);

  Future<String> _label(String sessionId) async {
    final labeler = sessionLabel;
    if (labeler == null) return sessionId;
    try {
      return await labeler(sessionId);
    } catch (_) {
      // The service is unreachable: the id is a fine body fallback.
      return sessionId;
    }
  }
}
