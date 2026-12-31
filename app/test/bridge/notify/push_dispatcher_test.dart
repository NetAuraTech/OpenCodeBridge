import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/events/event_hub.dart';
import 'package:opencodebridge/bridge/events/opencode_event_service.dart';
import 'package:opencodebridge/bridge/notify/fcm_sender.dart';
import 'package:opencodebridge/bridge/notify/notify_service.dart';
import 'package:opencodebridge/bridge/notify/push_dispatcher.dart';
import 'package:opencodebridge/notify/notify_kind.dart';

void main() {
  late _FakeSender sender;
  late NotifyService service;
  late PushDispatcher dispatcher;

  setUp(() {
    sender = _FakeSender();
    service = NotifyService(sender: sender);
    service.registerDevice('tok', NotifyKind.values.toSet());
    dispatcher = PushDispatcher(
      service,
      sessionLabel: (id) async => 'label-$id',
    );
  });

  tearDown(() async {
    await dispatcher.close();
  });

  String opencode(String type, {String? session = 'ses_1'}) => jsonEncode({
    'id': 'evt_1',
    'type': type,
    'data': <String, Object?>{},
    if (session != null)
      'durable': {'aggregateID': session, 'seq': 1, 'version': 1},
  });

  String docker(String type, String name, {int? exitCode}) => jsonEncode({
    'type': type,
    'data': {'name': name, 'exitCode': ?exitCode},
  });

  test('permission.asked pushes permissionAsked to the session link', () async {
    await dispatcher.write(opencode('permission.asked'));
    expect(sender.sent, hasLength(1));
    final sent = sender.sent.single;
    expect(sent.token, 'tok');
    expect(sent.title, 'Permission requested');
    expect(sent.body, 'label-ses_1');
    expect(sent.link, 'opencodebridge://session/ses_1');
  });

  test('permission.asked carries its session in data.sessionID (the real '
      'wire shape: no durable seq)', () async {
    await dispatcher.write(
      jsonEncode({
        'id': 'evt_2',
        'type': 'permission.asked',
        'data': {'sessionID': 'ses_live', 'action': 'shell'},
      }),
    );
    expect(sender.sent, hasLength(1));
    final sent = sender.sent.single;
    expect(sent.title, 'Permission requested');
    expect(sent.body, 'label-ses_live');
    expect(sent.link, 'opencodebridge://session/ses_live');
  });

  test('a session id that arrives only as the form-nested id is resolved by '
      'the envelope (issue #256, S2c)', () async {
    // The session id arrives ONLY as `data.form.sessionID`: no durable seq,
    // no top-level `data.sessionID`. The shared envelope's form-nested branch
    // must resolve it, so the dispatcher attributes the push to that session
    // — the decode did not drop the frame.
    await dispatcher.write(
      jsonEncode({
        'id': 'evt_3',
        'type': 'permission.asked',
        'data': {
          'form': {'sessionID': 'ses_form'},
        },
      }),
    );
    expect(sender.sent, hasLength(1));
    final sent = sender.sent.single;
    expect(sent.title, 'Permission requested');
    expect(sent.body, 'label-ses_form');
    expect(sent.link, 'opencodebridge://session/ses_form');
  });

  test('each execution outcome pushes turnEnded with its title', () async {
    await dispatcher.write(opencode('session.execution.succeeded'));
    await dispatcher.write(opencode('session.execution.failed'));
    await dispatcher.write(opencode('session.execution.interrupted'));
    expect(sender.sent.map((s) => s.title), [
      'Turn finished',
      'Turn failed',
      'Turn interrupted',
    ]);
    expect(
      sender.sent.every((s) => s.link == 'opencodebridge://session/ses_1'),
      isTrue,
    );
  });

  test('an opencode event with no session id anywhere is not a push', () async {
    await dispatcher.write(opencode('permission.asked', session: null));
    expect(sender.sent, isEmpty);
  });

  test(
    'a cancelled turn pushes "Turn stopped", not "Turn interrupted"',
    () async {
      // The bridge-native cancel event (no durable seq; the session id in
      // data, like the other bridge-native events).
      await dispatcher.write(
        jsonEncode({
          'id': 'evt_cancel',
          'type': 'session.turn.cancelled',
          'data': {'sessionID': 'ses_1', 'messageID': 'msg_1'},
        }),
      );
      expect(sender.sent, hasLength(1));
      final sent = sender.sent.single;
      expect(sent.title, 'Turn stopped');
      expect(sent.body, 'label-ses_1');
      expect(sent.link, 'opencodebridge://session/ses_1');
    },
  );

  test(
    'the cancel follow-on terminal is not re-announced as interrupted',
    () async {
      // The bridge reports the cancel as "Turn stopped". The service settles
      // the same turn with its own `session.execution.interrupted` — that
      // terminal must not add a second "Turn interrupted" push.
      await dispatcher.write(opencode('session.execution.started'));
      await dispatcher.write(
        jsonEncode({
          'id': 'evt_cancel',
          'type': 'session.turn.cancelled',
          'data': {'sessionID': 'ses_1', 'messageID': 'msg_1'},
        }),
      );
      await dispatcher.write(opencode('session.execution.interrupted'));
      expect(sender.sent.map((s) => s.title), ['Turn stopped']);
    },
  );

  test(
    'a user interrupt (no bridge cancel) still pushes "Turn interrupted"',
    () async {
      // No `session.turn.cancelled` precedes it: the terminal is a genuine
      // user interrupt, reported as before.
      await dispatcher.write(opencode('session.execution.started'));
      await dispatcher.write(opencode('session.execution.interrupted'));
      expect(sender.sent.map((s) => s.title), ['Turn interrupted']);
    },
  );

  test('a stale cancel marker is cleared by the next turn start', () async {
    // A cancel whose terminal was missed (a service restart in between) must
    // not suppress a later, genuine interrupt of the next turn.
    await dispatcher.write(
      jsonEncode({
        'id': 'evt_cancel',
        'type': 'session.turn.cancelled',
        'data': {'sessionID': 'ses_1', 'messageID': 'msg_1'},
      }),
    );
    await dispatcher.write(opencode('session.execution.started'));
    await dispatcher.write(opencode('session.execution.interrupted'));
    expect(sender.sent.map((s) => s.title), [
      'Turn stopped',
      'Turn interrupted',
    ]);
  });

  test('docker.container.stopped pushes the container link', () async {
    await dispatcher.write(
      jsonEncode({
        'type': 'docker.container.stopped',
        'data': {'name': 'postgres'},
      }),
    );
    expect(sender.sent, hasLength(1));
    final sent = sender.sent.single;
    expect(sent.title, 'Container stopped');
    expect(sent.body, 'postgres');
    expect(sent.link, 'opencodebridge://container/postgres');
  });

  test('docker.container.crashed pushes the exit code in the body', () async {
    await dispatcher.write(
      jsonEncode({
        'type': 'docker.container.crashed',
        'data': {'name': 'postgres', 'exitCode': 137},
      }),
    );
    final sent = sender.sent.single;
    expect(sent.title, 'Container crashed');
    expect(sent.body, 'postgres (exit 137)');
    expect(sent.link, 'opencodebridge://container/postgres');
  });

  test('a docker event without a container name is not a push', () async {
    await dispatcher.write(
      jsonEncode({
        'type': 'docker.container.stopped',
        'data': <String, Object?>{},
      }),
    );
    expect(sender.sent, isEmpty);
  });

  test('issue #580: a die for a daemon-auto-named one-shot container is not '
      'a push (the ephemeral filter)', () async {
    // The bridge's `docker run --rm` probes and spawns carry no --name:
    // the daemon names them itself (two lowercase words joined by an
    // underscore), their whole lifecycle (create → start → die →
    // destroy) fits within a second, and their exit is not something the
    // user can act on — the ~50-pushes-in-30-minutes spam of issue
    // #580. No create/start is observed through the dispatcher (the
    // repository emits only dies): the auto-named shape is the
    // ephemeral signature on its side of the hub.
    for (final name in ['sweet_gauss', 'recursing_black', 'wonderful_lewin']) {
      await dispatcher.write(docker('docker.container.stopped', name));
    }
    // A crashed one-shot is filtered the same way.
    await dispatcher.write(
      docker('docker.container.crashed', 'ephemeral_probe', exitCode: 1),
    );
    expect(sender.sent, isEmpty);
  });

  test(
    'issue #580: a named long-running container\'s stop still pushes',
    () async {
      // The names a human chose are not the auto-named shape: an orb's
      // `orb-<id>` and a compose stack's `<project>_<service>_<n>` keep
      // pushing (the plain-name case is the postgres test above).
      await dispatcher.write(docker('docker.container.stopped', 'orb-abc123'));
      await dispatcher.write(docker('docker.container.stopped', 'myapp_web_1'));
      expect(sender.sent.map((s) => s.title), [
        'Container stopped',
        'Container stopped',
      ]);
      expect(sender.sent.map((s) => s.body), ['orb-abc123', 'myapp_web_1']);
    },
  );

  test('issue #580: two dies of the same container within the throttle window '
      'coalesce into one push', () async {
    var clock = DateTime(2026, 12, 9, 10);
    final timed = PushDispatcher(service, now: () => clock);
    await timed.write(
      docker('docker.container.crashed', 'postgres', exitCode: 137),
    );
    // One minute later the same container dies again (a restart that
    // exits): inside the window — the second die adds no push.
    clock = clock.add(const Duration(minutes: 1));
    await timed.write(docker('docker.container.stopped', 'postgres'));
    expect(sender.sent, hasLength(1));
    expect(sender.sent.single.title, 'Container crashed');
    await timed.close();
  });

  test('issue #580: a die after the throttle window pushes again', () async {
    var clock = DateTime(2026, 12, 9, 10);
    final timed = PushDispatcher(service, now: () => clock);
    await timed.write(docker('docker.container.stopped', 'postgres'));
    // Still inside the 5-minute window: no second push.
    clock = clock.add(const Duration(minutes: 4, seconds: 59));
    await timed.write(docker('docker.container.stopped', 'postgres'));
    expect(sender.sent, hasLength(1));
    // Past the window (5m01s since the first push): the die pushes again.
    clock = clock.add(const Duration(seconds: 2));
    await timed.write(docker('docker.container.stopped', 'postgres'));
    expect(sender.sent, hasLength(2));
    await timed.close();
  });

  test('every other event on the stream is not a push', () async {
    await dispatcher.write(opencode('session.updated'));
    await dispatcher.write(jsonEncode({'type': 'message.part.updated'}));
    await dispatcher.write('not json at all');
    expect(sender.sent, isEmpty);
  });

  test('the archive events (issue #235) are not push events: archiving is a '
      'local housekeeping act, merged into the row, not announced', () async {
    await dispatcher.write(opencode('session.archived'));
    await dispatcher.write(opencode('session.unarchived'));
    expect(sender.sent, isEmpty);
  });

  test('the body falls back to the session id when the labeler '
      'is absent or fails', () async {
    final bareSender = _FakeSender();
    final bareService = NotifyService(sender: bareSender);
    bareService.registerDevice('tok', {NotifyKind.turnEnded});
    final bare = PushDispatcher(bareService);
    await bare.write(opencode('session.execution.succeeded'));
    expect(bareSender.sent.single.body, 'ses_1');

    final failingSender = _FakeSender();
    final failingService = NotifyService(sender: failingSender);
    failingService.registerDevice('tok', {NotifyKind.turnEnded});
    final failing = PushDispatcher(
      failingService,
      sessionLabel: (id) async => throw StateError('service down'),
    );
    await failing.write(opencode('session.execution.succeeded'));
    expect(failingSender.sent.single.body, 'ses_1');
  });

  test('attached to the hub, it receives the stream verbatim', () async {
    final upstream = _FakeUpstream();
    final hub = EventHub(service: upstream);
    hub.add(dispatcher);
    upstream.add(
      OpencodeEvent(
        raw: opencode('session.execution.succeeded'),
        type: 'session.execution.succeeded',
      ),
    );
    await _until(() => sender.sent.length == 1);
    expect(sender.sent.single.title, 'Turn finished');
    expect(sender.sent.single.link, 'opencodebridge://session/ses_1');
    await hub.close();
  });

  test('close() completes done', () async {
    await dispatcher.close();
    expect(dispatcher.done, completes);
  });
}

class _FakeSender extends FcmSender {
  final sent = <_Sent>[];

  @override
  Future<void> send({
    required String token,
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  }) async {
    sent.add(_Sent(token, title, body, link, highPriority));
  }
}

class _Sent {
  const _Sent(this.token, this.title, this.body, this.link, this.highPriority);

  final String token;
  final String title;
  final String body;
  final String link;
  final bool highPriority;
}

/// A scripted upstream event service: one broadcast controller.
class _FakeUpstream implements OpencodeEventService {
  final StreamController<OpencodeEvent> controller =
      StreamController<OpencodeEvent>.broadcast();

  void add(OpencodeEvent event) => controller.add(event);

  @override
  Stream<OpencodeEvent> get events => controller.stream;

  @override
  Future<void> close() async {}
}

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for the push');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
