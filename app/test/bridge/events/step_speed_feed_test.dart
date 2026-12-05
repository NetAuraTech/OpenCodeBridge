import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/events/event_hub.dart';
import 'package:opencodebridge/bridge/events/opencode_event_service.dart';
import 'package:opencodebridge/bridge/events/step_speed_feed.dart';

/// The per-session prefill/decode tok/s the bridge derives off the opencode
/// event stream (issue #533, spec #532): the [StepSpeedFeed] folds the
/// recorded real-world sequences below (the controlled captures of
/// `docs/research/step-speed-anchor.md`) into session-scoped `step.speed`
/// events — prefill marker at `step.started`, guarded + throttled live decode
/// estimate, exact figures at `step.ended` (frozen prefill formula, 1024-token
/// guard), idle clear.
void main() {
  // The smoke capture's `step.started.data.started` (2026-12-05T13:29:24.310Z,
  // ms epoch): every sequence below is offset from it, exactly as recorded.
  final base = DateTime.utc(
    2026,
    12,
    5,
    13,
    29,
    24,
    310,
  ).millisecondsSinceEpoch;

  late StepSpeedFeed feed;
  late List<Map<String, Object?>> emitted;

  setUp(() {
    emitted = <Map<String, Object?>>[];
    feed = StepSpeedFeed(
      emit: (raw) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?> &&
            decoded['type'] == 'step.speed') {
          emitted.add(
            (decoded['data'] as Map<String, Object?>?) ??
                const <String, Object?>{},
          );
        }
      },
    );
  });

  tearDown(() async {
    await feed.close();
  });

  // A session-scoped opencode event (a durable seq names the session).
  String ev(
    String type, {
    String session = 'ses_1',
    Map<String, Object?>? data,
    int created = 0,
    int seq = 1,
  }) => jsonEncode({
    'id': 'evt_${seq}_$type',
    'created': created,
    'type': type,
    'data': data ?? const <String, Object?>{},
    'durable': {'aggregateID': session, 'seq': seq, 'version': 1},
  });

  Future<void> write(
    String type, {
    String session = 'ses_1',
    Map<String, Object?>? data,
    int created = 0,
    int seq = 1,
  }) => feed.write(
    ev(type, session: session, data: data, created: created, seq: seq),
  );

  test(
    'step.started opens the step with a prefill marker (null speeds)',
    () async {
      await write(
        'session.step.started',
        created: base,
        data: {'started': base, 'assistantMessageID': 'msg_1'},
      );
      expect(emitted, hasLength(1));
      final marker = emitted.single;
      expect(marker['sessionID'], 'ses_1');
      expect(marker['phase'], 'prefill');
      expect(marker['prefill'], isNull);
      expect(marker['decode'], isNull);
      expect(marker['estimated'], isFalse);
      expect(marker['messageID'], 'msg_1');
    },
  );

  test('the exact decode figure at step.ended matches the controlled capture '
      '(67 tok / 945 ms ≈ 71 tok/s)', () async {
    // The controlled capture's decode regression: first delta at T, step
    // ended 945 ms later with 40 output + 27 reasoning tokens.
    await write(
      'session.step.started',
      created: base,
      data: {'started': base - 2000, 'assistantMessageID': 'msg_ctrl'},
    );
    await write('session.reasoning.delta', created: base + 2000);
    await write(
      'session.step.ended',
      created: base + 2945,
      data: {
        'tokens': {'input': 49, 'output': 40, 'reasoning': 27},
      },
    );
    // marker, exact figure, idle clear.
    expect(emitted, hasLength(3));
    final exact = emitted[1];
    expect(exact['phase'], 'decode');
    expect(exact['decode'], closeTo(67 * 1000 / 945, 0.05));
    expect(exact['estimated'], isFalse);
    expect(
      exact['prefill'],
      isNull,
      reason: 'the 1024-token guard nulls a 49-token prefill',
    );
    expect(exact['messageID'], 'msg_ctrl');
    final idle = emitted[2];
    expect(idle['phase'], 'idle');
    expect(idle['prefill'], isNull);
    expect(idle['decode'], isNull);
  });

  test(
    'the prefill figure at step.ended follows the frozen formula (smoke '
    'capture: 8117 tok over the 3710 ms data.started → first-delta window)',
    () async {
      await write(
        'session.step.started',
        created: base,
        data: {'started': base, 'assistantMessageID': 'msg_smoke'},
      );
      // First reasoning delta 3710 ms after the logical step start; the step
      // ended 83 ms later (the recorded smoke capture).
      await write('session.reasoning.delta', created: base + 3710);
      await write(
        'session.step.ended',
        created: base + 3793,
        data: {
          'tokens': {'input': 8117, 'output': 15},
        },
      );
      expect(emitted, hasLength(3));
      final exact = emitted[1];
      expect(exact['phase'], 'decode');
      expect(exact['prefill'], closeTo(8117 * 1000 / 3710, 0.5));
      expect(exact['decode'], closeTo(15 * 1000 / 83, 0.5));
      expect(exact['estimated'], isFalse);
    },
  );

  test(
    'the 1024-token prefill guard: 1023 fresh tokens null, 1024 stands',
    () async {
      // Below the guard: the figure is gap-dominated noise (task 0, −48% to
      // −85% measured) — the client renders the in-flight marker with a null
      // speed.
      await write(
        'session.step.started',
        created: base,
        data: {'started': base, 'assistantMessageID': 'm_lo'},
      );
      await write('session.text.delta', created: base + 3000);
      await write(
        'session.step.ended',
        created: base + 4000,
        data: {
          'tokens': {'input': 1023, 'output': 5},
        },
      );
      expect(emitted[1]['prefill'], isNull);
      expect(emitted[1]['decode'], closeTo(5.0, 0.01));
      // At the guard: the figure stands.
      await write(
        'session.step.started',
        created: base + 10000,
        data: {'started': base + 10000, 'assistantMessageID': 'm_hi'},
      );
      await write('session.text.delta', created: base + 13000);
      await write(
        'session.step.ended',
        created: base + 14000,
        data: {
          'tokens': {'input': 1024, 'output': 5},
        },
      );
      final hi = emitted[emitted.length - 2];
      expect(hi['messageID'], 'm_hi');
      expect(hi['prefill'], closeTo(1024 * 1000 / 3000, 0.01));
    },
  );

  test('the live decode estimate is guarded (≥3 chunks, >200 ms window) and '
      'throttled (~400 ms)', () async {
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_1'},
    );
    // Three deltas inside a 100 ms window: the guard withholds the first
    // wild figure (window ≤ 200 ms).
    await write('session.text.delta', created: base + 5000);
    await write('session.text.delta', created: base + 5050);
    await write('session.text.delta', created: base + 5100);
    expect(emitted, hasLength(1), reason: 'the estimate is still guarded');
    // The fourth delta crosses the window guard (300 ms > 200 ms); the
    // phase change (prefill → decode) is never throttled.
    await write('session.text.delta', created: base + 5300);
    expect(emitted, hasLength(2));
    expect(emitted[1]['phase'], 'decode');
    expect(emitted[1]['decode'], closeTo(4 * 1000 / 300, 0.01));
    expect(emitted[1]['estimated'], isTrue);
    expect(emitted[1]['prefill'], isNull);
    // 200 ms later: under the 400 ms gap — throttled.
    await write('session.text.delta', created: base + 5500);
    expect(emitted, hasLength(2));
    // 500 ms after the last emit: through.
    await write('session.text.delta', created: base + 5800);
    expect(emitted, hasLength(3));
    expect(emitted[2]['decode'], closeTo(6 * 1000 / 800, 0.01));
    expect(emitted[2]['estimated'], isTrue);
  });

  test(
    'step.streamed is ignored for timing (the first delta anchors)',
    () async {
      // The recorded shape: the first delta anchors; `step.streamed` (a
      // mid-stream message-state transition, tokens null) must not re-anchor.
      await write(
        'session.step.started',
        created: base,
        data: {'started': base, 'assistantMessageID': 'msg_1'},
      );
      await write('session.text.delta', created: base + 2000);
      await write(
        'session.step.streamed',
        created: base + 2500,
        data: {'tokens': null},
      );
      await write('session.text.delta', created: base + 2600);
      await write('session.text.delta', created: base + 2900);
      // Three chunks over the 900 ms first-delta window (not the streamed
      // frame's 400 ms): 3.33 tok/s.
      expect(emitted, hasLength(2));
      expect(emitted[1]['decode'], closeTo(3 * 1000 / 900, 0.01));
      expect(emitted[1]['estimated'], isTrue);
    },
  );

  test('a failed turn mid-step clears the session to idle', () async {
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_1'},
    );
    await write('session.text.delta', created: base + 5000);
    await write('session.text.delta', created: base + 5300);
    await write('session.text.delta', created: base + 5600);
    expect(emitted, hasLength(2), reason: 'marker + one estimate');
    await write('session.execution.failed', created: base + 6000);
    expect(emitted, hasLength(3));
    final idle = emitted[2];
    expect(idle['phase'], 'idle');
    expect(idle['prefill'], isNull);
    expect(idle['decode'], isNull);
    expect(idle['estimated'], isFalse);
    expect(idle['messageID'], 'msg_1');
    // The state is cleared: later deltas of the dead step emit nothing.
    await write('session.text.delta', created: base + 7000);
    expect(emitted, hasLength(3));
  });

  test('execution.succeeded after a settled step is silent (the idle frame '
      'already went out at step.ended)', () async {
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_1'},
    );
    await write('session.reasoning.delta', created: base + 3710);
    await write(
      'session.step.ended',
      created: base + 3793,
      data: {
        'tokens': {'input': 8117, 'output': 15},
      },
    );
    expect(emitted, hasLength(3)); // marker, exact, idle
    await write('session.execution.succeeded', created: base + 3795);
    expect(emitted, hasLength(3), reason: 'nothing left to state');
  });

  test('two interleaved sessions keep independent step state', () async {
    // Session A's step.
    await write(
      'session.step.started',
      session: 'ses_a',
      created: base,
      data: {'started': base, 'assistantMessageID': 'ma'},
      seq: 1,
    );
    // Session B's step, 10 s later in the stream.
    await write(
      'session.step.started',
      session: 'ses_b',
      created: base + 10000,
      data: {'started': base + 10000, 'assistantMessageID': 'mb'},
      seq: 2,
    );
    // A's deltas: the estimate reads A's own first-delta anchor.
    await write(
      'session.text.delta',
      session: 'ses_a',
      created: base + 12000,
      seq: 3,
    );
    await write(
      'session.text.delta',
      session: 'ses_b',
      created: base + 12100,
      seq: 4,
    );
    await write(
      'session.text.delta',
      session: 'ses_a',
      created: base + 12300,
      seq: 5,
    );
    await write(
      'session.text.delta',
      session: 'ses_a',
      created: base + 12600,
      seq: 6,
    );
    final estimate = emitted.lastWhere((d) => d['estimated'] == true);
    expect(estimate['sessionID'], 'ses_a');
    expect(estimate['decode'], closeTo(3 * 1000 / 600, 0.01));
    // A ends: its figures come from A's anchors only (B is still streaming).
    await write(
      'session.step.ended',
      session: 'ses_a',
      created: base + 13000,
      data: {
        'tokens': {'input': 2048, 'output': 30},
      },
      seq: 7,
    );
    final aFinal = emitted.lastWhere(
      (d) =>
          d['messageID'] == 'ma' &&
          d['estimated'] == false &&
          d['phase'] != 'idle',
    );
    expect(aFinal['prefill'], closeTo(2048 * 1000 / 12000, 0.01));
    expect(aFinal['decode'], closeTo(30 * 1000 / 1000, 0.01));
    // B ends on its own anchors (its first delta was +12100, its step start
    // +10000): a different prefill window than A's.
    await write(
      'session.step.ended',
      session: 'ses_b',
      created: base + 14000,
      data: {
        'tokens': {'input': 1024, 'output': 10},
      },
      seq: 8,
    );
    final bFinal = emitted.lastWhere(
      (d) =>
          d['messageID'] == 'mb' &&
          d['estimated'] == false &&
          d['phase'] != 'idle',
    );
    expect(bFinal['sessionID'], 'ses_b');
    expect(bFinal['prefill'], closeTo(1024 * 1000 / 2100, 0.01));
    expect(bFinal['decode'], closeTo(10 * 1000 / 1900, 0.01));
  });

  test('a step with no delta events emits no figure — only the idle clear '
      'that closes its marker', () async {
    // The degenerate guard: no first delta → no prefill window, no decode
    // window — no figure goes out. The idle clear still closes the marker the
    // step's start opened, so the client never keeps the in-flight `prefill…`
    // marker for a step that ended without a figure (spec #532 D3).
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_1'},
    );
    await write(
      'session.step.ended',
      created: base + 500,
      data: {
        'tokens': {'input': 5000, 'output': 0},
      },
    );
    expect(emitted, hasLength(2), reason: 'the marker, then the idle close');
    expect(emitted[0]['phase'], 'prefill');
    final close = emitted[1];
    expect(close['phase'], 'idle');
    expect(close['prefill'], isNull);
    expect(close['decode'], isNull);
    expect(close['messageID'], 'msg_1');
  });

  test('cache.read tokens never leave the prefill figure (the input count '
      'already excludes them — regression)', () async {
    // The frozen formula reads `tokens.input` only: a step whose context is
    // mostly cached (cache.read large) still divides by the full fresh-input
    // count — never subtracting cache.read (issue #533, task 0).
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_cache'},
    );
    await write('session.text.delta', created: base + 2000);
    await write(
      'session.step.ended',
      created: base + 3000,
      data: {
        'tokens': {
          'input': 2000,
          'output': 10,
          'cache': {'read': 15000, 'write': 0},
        },
      },
    );
    final exact = emitted.lastWhere(
      (d) => d['messageID'] == 'msg_cache' && d['phase'] != 'idle',
    );
    expect(
      exact['prefill'],
      closeTo(2000 * 1000 / 2000, 0.01),
      reason:
          '2000 fresh tokens over the 2000 ms window — cache.read '
          'untouched',
    );
  });

  test('session.deleted drops the session state (the map does not grow '
      'unboundedly)', () async {
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_1'},
    );
    expect(emitted, hasLength(1));
    await write('session.deleted', created: base + 100);
    expect(emitted, hasLength(1), reason: 'deletion emits nothing');
    // The state is gone: a late frame of the deleted session emits nothing
    // (before the eviction it would have resumed the stale step).
    await write(
      'session.step.ended',
      created: base + 200,
      data: {
        'tokens': {'input': 4096, 'output': 10},
      },
    );
    expect(emitted, hasLength(1), reason: 'the deleted session stays gone');
  });

  test('a step ending with zero output+reasoning emits no decode figure (the '
      'prefill figure still stands)', () async {
    await write(
      'session.step.started',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_1'},
    );
    await write('session.text.delta', created: base + 2000);
    await write(
      'session.step.ended',
      created: base + 3000,
      data: {
        'tokens': {'input': 4096, 'output': 0, 'reasoning': 0},
      },
    );
    expect(emitted, hasLength(3)); // marker, prefill-only figure, idle
    final exact = emitted[1];
    expect(exact['phase'], 'prefill');
    // The frozen formula: 4096 tok over the data.started → first-delta
    // window (base → base+2000 = 2000 ms).
    expect(exact['prefill'], closeTo(4096 * 1000 / 2000, 0.01));
    expect(exact['decode'], isNull);
    expect(exact['estimated'], isFalse);
    expect(emitted[2]['phase'], 'idle');
  });

  test('degenerate windows are skipped silently, never crash', () async {
    // (a) A prefill window ≤ 0 (the delta's created precedes the logical
    // step start — clock skew): no prefill figure, the decode still stands.
    await write(
      'session.step.started',
      created: base,
      data: {'started': base + 5000, 'assistantMessageID': 'msg_skew'},
    );
    await write('session.text.delta', created: base + 1000);
    await write(
      'session.step.ended',
      created: base + 2000,
      data: {
        'tokens': {'input': 4096, 'output': 10},
      },
    );
    final skew = emitted.lastWhere(
      (d) => d['messageID'] == 'msg_skew' && d['phase'] != 'idle',
    );
    expect(skew['prefill'], isNull);
    expect(skew['decode'], closeTo(10.0, 0.01));
    // (b) A decode window of 0 (the step ends on the first delta's ms): no
    // decode figure; the prefill figure stands.
    await write(
      'session.step.started',
      session: 'ses_2',
      created: base,
      data: {'started': base, 'assistantMessageID': 'msg_zero'},
      seq: 2,
    );
    await write(
      'session.text.delta',
      session: 'ses_2',
      created: base + 2000,
      seq: 3,
    );
    await write(
      'session.step.ended',
      session: 'ses_2',
      created: base + 2000,
      data: {
        'tokens': {'input': 4096, 'output': 5},
      },
      seq: 4,
    );
    final zero = emitted.lastWhere(
      (d) => d['messageID'] == 'msg_zero' && d['phase'] != 'idle',
    );
    expect(zero['decode'], isNull);
    expect(zero['prefill'], closeTo(4096 * 1000 / 2000, 0.01));
    // (c) A step with no `data.started`: the prefill window is unknown →
    // null figure, the decode stands.
    await write(
      'session.step.started',
      session: 'ses_3',
      created: base,
      data: {'assistantMessageID': 'msg_nostart'},
      seq: 5,
    );
    await write(
      'session.text.delta',
      session: 'ses_3',
      created: base + 2000,
      seq: 6,
    );
    await write(
      'session.step.ended',
      session: 'ses_3',
      created: base + 3000,
      data: {
        'tokens': {'input': 4096, 'output': 5},
      },
      seq: 7,
    );
    final nostart = emitted.lastWhere(
      (d) => d['messageID'] == 'msg_nostart' && d['phase'] != 'idle',
    );
    expect(nostart['prefill'], isNull);
    expect(nostart['decode'], closeTo(5.0, 0.01));
    // (d) Malformed frames never throw and never emit.
    final before = emitted.length;
    await feed.write('not json at all');
    await feed.write(jsonEncode({'type': 42}));
    await feed.write(jsonEncode({'created': 1, 'type': 'session.step.ended'}));
    expect(emitted, hasLength(before));
  });

  test(
    'the feed ignores its own step.speed frames (no feedback loop)',
    () async {
      // The hub fans the feed's own emits back to it (it is attached as an
      // EventConnection): its own `step.speed` frames must not re-enter the
      // state machine.
      await write(
        'session.step.started',
        created: base,
        data: {'started': base, 'assistantMessageID': 'msg_1'},
      );
      expect(emitted, hasLength(1));
      await feed.write(
        jsonEncode({
          'id': 'evt_own',
          'created': base + 1,
          'type': 'step.speed',
          'data': {
            'sessionID': 'ses_1',
            'phase': 'decode',
            'prefill': null,
            'decode': 999.0,
            'estimated': true,
            'messageID': 'msg_1',
          },
        }),
      );
      expect(emitted, hasLength(1), reason: 'the own frame changed nothing');
      // The step is still open and tracked normally: a delta anchors the
      // decode window, the step.ended then emits the exact figure.
      await write('session.text.delta', created: base + 1000);
      await write(
        'session.step.ended',
        created: base + 2000,
        data: {
          'tokens': {'input': 4096, 'output': 10},
        },
      );
      final exact = emitted[emitted.length - 2];
      expect(exact['decode'], closeTo(10.0, 0.01));
      expect(exact['estimated'], isFalse);
    },
  );

  test('attached to the hub it consumes the fanned-out stream (no second '
      'upstream subscription) and closes with it', () async {
    final upstream = _FakeUpstream();
    final hub = EventHub(service: upstream);
    hub.add(feed);
    var closed = false;
    feed.done.then((_) => closed = true);
    // The recorded smoke sequence rides the upstream the hub ingests.
    upstream.add(
      OpencodeEvent(
        raw: ev(
          'session.step.started',
          created: base,
          data: {'started': base, 'assistantMessageID': 'msg_smoke'},
        ),
        type: 'session.step.started',
      ),
    );
    upstream.add(
      OpencodeEvent(
        raw: ev('session.reasoning.delta', created: base + 3710),
        type: 'session.reasoning.delta',
      ),
    );
    upstream.add(
      OpencodeEvent(
        raw: ev(
          'session.step.ended',
          created: base + 3793,
          data: {
            'tokens': {'input': 8117, 'output': 15},
          },
        ),
        type: 'session.step.ended',
      ),
    );
    await _until(() => emitted.length >= 3);
    final exact = emitted[1];
    expect(exact['prefill'], closeTo(8117 * 1000 / 3710, 0.5));
    expect(exact['estimated'], isFalse);
    expect(emitted[2]['phase'], 'idle');
    await feed.close();
    await _until(() => closed);
    await hub.close();
  });
}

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
      fail('timed out waiting for the feed to settle');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
