import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/notify/fcm_sender.dart';
import 'package:opencodebridge/bridge/notify/notify_service.dart';
import 'package:opencodebridge/notify/notify_kind.dart';
import 'package:opencodebridge/notify/quiet_hours.dart';

void main() {
  late _FakeSender sender;
  late NotifyService service;

  setUp(() {
    sender = _FakeSender();
    service = NotifyService(sender: sender);
  });

  test('registerDevice records the token and its enabled kinds', () {
    service.registerDevice('tok_a', {NotifyKind.turnEnded});
    expect(service.deviceCount, 1);
    expect(service.enabledKinds('tok_a'), {NotifyKind.turnEnded});
    expect(service.enabledKinds('tok_b'), isNull);
  });

  test('a re-registration replaces the kinds (the latest call wins)', () {
    service.registerDevice('tok_a', {NotifyKind.turnEnded});
    service.registerDevice('tok_a', {});
    expect(service.deviceCount, 1);
    expect(service.enabledKinds('tok_a'), isEmpty);
  });

  test('send reaches only the devices that have the kind enabled', () async {
    service.registerDevice('tok_a', {NotifyKind.turnEnded});
    service.registerDevice('tok_b', {
      NotifyKind.permissionAsked,
      NotifyKind.turnEnded,
    });
    service.registerDevice('tok_c', {});

    final sent = await service.send(
      NotifyKind.turnEnded,
      title: 'Turn finished',
      body: 'one',
      link: 'opencodebridge://session/ses_1',
    );
    expect(sent, 2);
    expect(sender.sent.map((s) => s.token), ['tok_a', 'tok_b']);
    expect(
      sender.sent.every(
        (s) =>
            s.title == 'Turn finished' &&
            s.body == 'one' &&
            s.link == 'opencodebridge://session/ses_1',
      ),
      isTrue,
    );
  });

  test('a delivery failure on one device does not stop the rest', () async {
    service.registerDevice('tok_a', {NotifyKind.turnEnded});
    service.registerDevice('tok_b', {NotifyKind.turnEnded});
    service.registerDevice('tok_c', {NotifyKind.turnEnded});
    sender.failTokens.add('tok_b');

    final sent = await service.send(
      NotifyKind.turnEnded,
      title: 'Turn finished',
      body: 'one',
      link: 'opencodebridge://session/ses_1',
    );
    // The middle device's failed plan does not stop the rest: the other two
    // land, and only the landings are counted (issue #261, acceptance #2).
    expect(sent, 2);
    expect(sender.sent.map((s) => s.token), ['tok_a', 'tok_c']);
  });

  test('a failed device is not re-attempted within the call (fire-and-forget)', () async {
    service.registerDevice('tok_a', {NotifyKind.turnEnded});
    service.registerDevice('tok_b', {NotifyKind.turnEnded});
    sender.failTokens.add('tok_a');

    final sent = await service.send(
      NotifyKind.turnEnded,
      title: 'Turn finished',
      body: 'one',
      link: 'opencodebridge://session/ses_1',
    );

    // Each eligible device's push is one non-durable single-primary plan,
    // attempted once (issue #261, acceptance #1): the policy — not the service
    // — decides the retry, and a non-durable primary is not retried. tok_a's
    // send was attempted exactly once (it failed and dropped off the books);
    // tok_b's exactly once (it landed).
    expect(sent, 1);
    expect(sender.attempts['tok_a'], 1);
    expect(sender.attempts['tok_b'], 1);
    expect(sender.sent.map((s) => s.token), ['tok_b']);
  });

  test(
    'a later send re-delivers to the same device (a fresh plan per event)',
    () async {
      service.registerDevice('tok_a', {NotifyKind.turnEnded});
      service.registerDevice('tok_b', {NotifyKind.turnEnded});
      sender.failTokens.add('tok_a');

      // First event: tok_a fails (attempted once, not retried), tok_b lands.
      var sent = await service.send(
        NotifyKind.turnEnded,
        title: 'Turn finished',
        body: 'one',
        link: 'opencodebridge://session/ses_1',
      );
      expect(sent, 1);
      expect(sender.attempts['tok_a'], 1);
      expect(sender.attempts['tok_b'], 1);

      // tok_a recovers between events, and a later send re-delivers to it:
      // nothing is owed across events (the **owed** decision is per delivery,
      // not per event), so a fresh plan is built for every eligible device on
      // the next event — tok_a is not remembered as failed and quietly skipped.
      sender.failTokens.remove('tok_a');
      sent = await service.send(
        NotifyKind.turnEnded,
        title: 'Turn finished',
        body: 'two',
        link: 'opencodebridge://session/ses_1',
      );
      // Both devices land on the second event: the previously-failed tok_a is
      // re-delivered (it now lands) and tok_b is delivered again.
      expect(sent, 2);
      // Each device's plan is fresh per event: tok_a was attempted in both
      // events (the second attempt lands), tok_b in both.
      expect(sender.attempts['tok_a'], 2);
      expect(sender.attempts['tok_b'], 2);
      expect(sender.sent.map((s) => s.token), ['tok_b', 'tok_a', 'tok_b']);
    },
  );

  test('a kind no one has enabled sends nothing', () async {
    service.registerDevice('tok_a', {NotifyKind.turnEnded});
    final sent = await service.send(
      NotifyKind.dockerContainer,
      title: 'Container stopped',
      body: 'postgres',
      link: 'opencodebridge://container/postgres',
    );
    expect(sent, 0);
    expect(sender.sent, isEmpty);
  });

  group('quiet hours (issue #783)', () {
    QuietHours quiet({bool enabled = true, String timezone = 'UTC'}) =>
        QuietHours(
          enabled: enabled,
          startMinutes: QuietHours.parseTimeOfDay('22:00')!,
          endMinutes: QuietHours.parseTimeOfDay('07:00')!,
          timezone: timezone,
        );

    test('quiet hours suppress every kind, including highPriority', () async {
      var now = DateTime.utc(2026, 1, 15, 23);
      final quietService = NotifyService(sender: sender, now: () => now);
      quietService.registerDevice(
        'tok_a',
        NotifyKind.values.toSet(),
        quietHours: quiet(),
      );

      // highPriority (the AFK "look now" pushes) is suppressed too.
      final sent = await quietService.send(
        NotifyKind.afkRun,
        title: 'AFK run : PR ouverte',
        body: 'issue',
        link: 'https://github.com/x/y/pull/1',
        highPriority: true,
      );
      expect(sent, 0);
      expect(sender.sent, isEmpty);
      expect(sender.attempts, isEmpty); // No plan was attempted.

      // Outside the interval the same device receives again.
      now = DateTime.utc(2026, 1, 15, 12);
      final sent2 = await quietService.send(
        NotifyKind.turnEnded,
        title: 'Turn finished',
        body: 'one',
        link: 'opencodebridge://session/ses_1',
      );
      expect(sent2, 1);
      expect(sender.sent.map((s) => s.token), ['tok_a']);
    });

    test('per-device schedules do not affect other devices', () async {
      var now = DateTime.utc(2026, 1, 15, 23);
      final quietService = NotifyService(sender: sender, now: () => now);
      quietService.registerDevice('quiet', {
        NotifyKind.turnEnded,
      }, quietHours: quiet());
      quietService.registerDevice('loud', {NotifyKind.turnEnded});
      quietService.registerDevice('disabled', {
        NotifyKind.turnEnded,
      }, quietHours: quiet(enabled: false));

      final sent = await quietService.send(
        NotifyKind.turnEnded,
        title: 'Turn finished',
        body: 'one',
        link: 'opencodebridge://session/ses_1',
      );
      expect(sent, 2);
      expect(sender.sent.map((s) => s.token), ['loud', 'disabled']);
    });

    test('a suppressed event is not replayed later (no backlog)', () async {
      var now = DateTime.utc(2026, 1, 15, 23);
      final quietService = NotifyService(sender: sender, now: () => now);
      quietService.registerDevice('tok_a', {
        NotifyKind.turnEnded,
      }, quietHours: quiet());

      await quietService.send(
        NotifyKind.turnEnded,
        title: 'Turn finished',
        body: 'suppressed',
        link: 'opencodebridge://session/ses_1',
      );
      expect(sender.attempts, isEmpty);

      // Time moves outside quiet hours: nothing is owed, nothing replays.
      now = DateTime.utc(2026, 1, 15, 12);
      expect(sender.sent, isEmpty);
      expect(sender.attempts, isEmpty);

      // A fresh event delivers exactly once.
      await quietService.send(
        NotifyKind.turnEnded,
        title: 'Turn finished',
        body: 'fresh',
        link: 'opencodebridge://session/ses_1',
      );
      expect(sender.attempts['tok_a'], 1);
      expect(sender.sent.single.body, 'fresh');
    });

    test(
      're-registration replaces the quiet hours (latest call wins)',
      () async {
        var now = DateTime.utc(2026, 1, 15, 23);
        final quietService = NotifyService(sender: sender, now: () => now);
        quietService.registerDevice('tok_a', {
          NotifyKind.turnEnded,
        }, quietHours: quiet());
        expect(quietService.quietHours('tok_a')?.enabled, isTrue);

        quietService.registerDevice('tok_a', {NotifyKind.turnEnded});
        expect(quietService.quietHours('tok_a'), isNull);
        final sent = await quietService.send(
          NotifyKind.turnEnded,
          title: 'Turn finished',
          body: 'one',
          link: 'opencodebridge://session/ses_1',
        );
        expect(sent, 1);
      },
    );

    test('quiet hours evaluate in the device timezone (DST)', () async {
      // 20:30 UTC on 2026-03-29 is 22:30 CEST in Paris (DST just started),
      // 21:30 CET on 2026-03-28 (still standard time).
      var now = DateTime.utc(2026, 3, 28, 20, 30);
      final quietService = NotifyService(sender: sender, now: () => now);
      quietService.registerDevice('tok_a', {
        NotifyKind.turnEnded,
      }, quietHours: quiet(timezone: 'Europe/Paris'));

      expect(
        await quietService.send(
          NotifyKind.turnEnded,
          title: 'Turn finished',
          body: 'one',
          link: 'opencodebridge://session/ses_1',
        ),
        1,
      );
      now = DateTime.utc(2026, 3, 29, 20, 30);
      expect(
        await quietService.send(
          NotifyKind.turnEnded,
          title: 'Turn finished',
          body: 'two',
          link: 'opencodebridge://session/ses_1',
        ),
        0,
      );
    });
  });

  test('close() releases the sender', () async {
    await service.close();
    expect(sender.closed, isTrue);
  });
}

class _FakeSender extends FcmSender {
  final sent = <_Sent>[];

  /// token → how many sends were attempted (landed or not): the test's read of
  /// "was this device re-attempted" (issue #261, acceptance #1).
  final Map<String, int> attempts = {};
  final failTokens = <String>{};
  var closed = false;

  @override
  Future<void> send({
    required String token,
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  }) async {
    attempts.update(token, (n) => n + 1, ifAbsent: () => 1);
    if (failTokens.contains(token)) throw StateError('delivery failed');
    sent.add(_Sent(token, title, body, link, highPriority));
  }

  @override
  Future<void> close() async => closed = true;
}

class _Sent {
  const _Sent(this.token, this.title, this.body, this.link, this.highPriority);

  final String token;
  final String title;
  final String body;
  final String link;
  final bool highPriority;
}
