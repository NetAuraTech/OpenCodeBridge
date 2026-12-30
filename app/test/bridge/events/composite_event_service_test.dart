import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/events/composite_event_service.dart';
import 'package:opencodebridge/bridge/events/opencode_event_service.dart';
import 'package:opencodebridge/bridge/orb/orb_upstreams.dart';
import 'package:opencodebridge/orbs/model/orb.dart';

/// A scripted [OpencodeEventService]: an emittable broadcast stream plus a
/// [closed] flag (close semantics).
class FakeEventService implements OpencodeEventService {
  FakeEventService()
    : _controller = StreamController<OpencodeEvent>.broadcast();

  final StreamController<OpencodeEvent> _controller;
  bool closed = false;

  /// A **one-shot** `close()` error (issue #837): thrown once, then
  /// cleared — the transient failure the reconcile guard must survive and
  /// retry past (the reset is what makes "the next pass retries"
  /// observable; close is idempotent, so the retried entry closes cleanly).
  Object? closeErrorOnce;

  /// A **one-shot** `subscription.cancel()` error (issue #837): arm it
  /// before the composite attaches — the subscriptions this service yields
  /// carry it, read at cancel time, thrown once, then cleared (the reset
  /// is what makes the retry observable; cancel is idempotent). See
  /// [_CancelSeamStream] for why the seam wraps the subscription.
  Object? cancelErrorOnce;

  /// Whether a listener (the composite's subscription) is attached.
  bool get hasListener => _controller.hasListener;

  void emit(OpencodeEvent event) {
    if (!_controller.isClosed) _controller.add(event);
  }

  @override
  Stream<OpencodeEvent> get events {
    if (cancelErrorOnce == null) return _controller.stream;
    return _CancelSeamStream(this);
  }

  @override
  Future<void> close() async {
    final once = closeErrorOnce;
    if (once != null) {
      closeErrorOnce = null; // The transient lands once, then clears.
      throw once;
    }
    closed = true;
    await _controller.close();
  }
}

/// Issue #837 seam: a [Stream] whose subscriptions'
/// [StreamSubscription.cancel] consults the fake's one-shot cancel error
/// **at cancel time** — the composite holds the subscription it got at
/// attach, so the error must be read when cancel runs (arming before
/// attach is what lands). The error completes the cancel future in the
/// listening zone — a controller `onCancel` throw would instead be
/// reported to the zone unhandled by dart:async (the very escape shape
/// the guard exists for), so the seam wraps the subscription, not the
/// controller.
class _CancelSeamStream extends Stream<OpencodeEvent> {
  _CancelSeamStream(this._fake);

  final FakeEventService _fake;

  @override
  StreamSubscription<OpencodeEvent> listen(
    void Function(OpencodeEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _CancelSeamSubscription(
    _fake,
    _fake._controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
  );
}

/// The cancel-seam subscription: delegates every member to the real one,
/// except [cancel], which throws the fake's one-shot error once (then
/// clears — the retry pass's cancel succeeds; cancel is idempotent).
class _CancelSeamSubscription implements StreamSubscription<OpencodeEvent> {
  _CancelSeamSubscription(this._fake, this._inner);

  final FakeEventService _fake;
  final StreamSubscription<OpencodeEvent> _inner;

  @override
  Future<void> cancel() async {
    final once = _fake.cancelErrorOnce;
    if (once != null) {
      _fake.cancelErrorOnce = null; // The transient lands once, then clears.
      throw once;
    }
    await _inner.cancel();
  }

  @override
  void onData(void Function(OpencodeEvent data)? handleData) =>
      _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture<E>(futureValue);
}

OpencodeEvent event(String type, {String? aggregateID, int? seq}) =>
    OpencodeEvent(
      raw: '{"type":"$type"}',
      type: type,
      aggregateID: aggregateID,
      seq: seq,
    );

OrbRecord runningOrb(String id, {String url = 'http://127.0.0.1:41234'}) =>
    OrbRecord(
      id: id,
      name: 'n-$id',
      project: 'proj',
      branch: 'orb/$id',
      state: 'running',
      created: '2026-01-01T00:00:00Z',
      url: url,
    );

CompositeOpencodeEventService makeComposite({
  required FakeEventService host,
  Future<List<OrbRecord>> Function()? orbs,
  Future<String?> Function(String)? passwords,
  Map<String, FakeEventService>? upstreams,
  Duration? bootRetryInterval,
}) {
  final upstreamMap = upstreams ?? const {};
  return CompositeOpencodeEventService(
    host: host,
    // The live-upstream module (issue #278) over the scripted seams: the
    // same list + password facts the composite used to take bare.
    upstreams: LiveOrbUpstreams(
      orbList: orbs ?? () async => const [],
      orbPassword: passwords ?? ((_) async => null),
    ),
    upstreamFactory: (baseUrl, password) {
      final fake = upstreamMap['$baseUrl|$password'];
      if (fake == null) {
        throw StateError('no scripted upstream for $baseUrl|$password');
      }
      return fake;
    },
    refreshInterval: const Duration(milliseconds: 5),
    bootRetryInterval: bootRetryInterval ?? const Duration(milliseconds: 5),
  );
}

Future<void> _until(
  bool Function() condition, {
  String message = 'condition',
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for $message');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  group('CompositeOpencodeEventService', () {
    test('host events pass through raw (no envelope)', () async {
      final host = FakeEventService();
      final composite = makeComposite(host: host);
      final seen = <OpencodeEvent>[];
      final subscription = composite.events.listen(seen.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      host.emit(event('session.idle', aggregateID: 'ses_host'));

      await _until(() => seen.length == 1, message: 'expected the host event');
      expect(seen.single.type, 'session.idle');
      expect(
        seen.single.raw,
        '{"type":"session.idle"}',
        reason: 'raw must pass through verbatim',
      );
      await subscription.cancel();
      await composite.close();
    });

    test('a running orb gets an upstream; its events flow', () async {
      final host = FakeEventService();
      final orb1 = FakeEventService();
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      final seen = <OpencodeEvent>[];
      final subscription = composite.events.listen(seen.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      orb1.emit(event('session.idle', aggregateID: 'ses_orb'));

      await _until(() => seen.length == 1, message: 'expected the orb event');
      expect(seen.single.raw, '{"type":"session.idle"}');
      await subscription.cancel();
      await composite.close();
    });

    test('a newly started orb is picked up on the next refresh', () async {
      final host = FakeEventService();
      final orb1 = FakeEventService();
      final orbs = <OrbRecord>[]; // nothing running at first
      final composite = makeComposite(
        host: host,
        orbs: () async => orbs,
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      final seen = <OpencodeEvent>[];
      final subscription = composite.events.listen(seen.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // The orb starts: the periodic refresh adds its upstream.
      orbs.add(runningOrb('orb1'));
      await _until(
        () => orb1.hasListener,
        message: 'the orb upstream to subscribe',
      );
      orb1.emit(event('session.idle', aggregateID: 'ses_orb'));

      await _until(
        () => seen.length == 1,
        message: 'expected the late orb event',
      );
      await subscription.cancel();
      await composite.close();
    });

    test('a stopped orb closes its upstream', () async {
      final host = FakeEventService();
      final orb1 = FakeEventService();
      final orbs = [runningOrb('orb1')];
      final composite = makeComposite(
        host: host,
        orbs: () async => orbs,
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      final subscription = composite.events.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(orb1.closed, isFalse);

      orbs.clear(); // the orb stops

      await _until(
        () => orb1.closed,
        message: 'expected the upstream to close',
      );
      await subscription.cancel();
      await composite.close();
    });

    test(
      'a password rotation closes the old upstream and opens the new one',
      () async {
        final host = FakeEventService();
        final orb1a = FakeEventService();
        final orb1b = FakeEventService();
        String password = 'pw1';
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => password,
          upstreams: {
            'http://127.0.0.1:41234|pw1': orb1a,
            'http://127.0.0.1:41234|pw2': orb1b,
          },
        );
        final seen = <OpencodeEvent>[];
        final subscription = composite.events.listen(seen.add);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // The orb respawns: new password.
        password = 'pw2';
        await _until(
          () => orb1b.hasListener,
          message: 'the rotated upstream to subscribe',
        );
        orb1b.emit(event('session.idle', aggregateID: 'ses_orb'));

        await _until(
          () => orb1a.closed && seen.length == 1,
          message: 'expected the rotated upstream to take over',
        );
        expect(seen.single.raw, '{"type":"session.idle"}');
        await subscription.cancel();
        await composite.close();
      },
    );

    test(
      'an orb still booting (no password yet) is attached shortly after '
      'its log line lands, without waiting for the next full refresh',
      () async {
        final host = FakeEventService();
        final orb1 = FakeEventService();
        final password = <String?>[null]; // Running, no `server password` yet.
        final composite = CompositeOpencodeEventService(
          host: host,
          upstreams: LiveOrbUpstreams(
            orbList: () async => [runningOrb('orb1')],
            orbPassword: (_) async => password.single,
          ),
          upstreamFactory: (baseUrl, _) => orb1,
          // A full pass so rare the boot retry is the only thing that can
          // attach the orb within this
          refreshInterval: const Duration(seconds: 30),
          bootRetryInterval: const Duration(milliseconds: 5),
        );
        final seen = <OpencodeEvent>[];
        final subscription = composite.events.listen(seen.add);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(orb1.hasListener, isFalse);

        // The orb finishes booting: the log now carries its password.
        password[0] = 'pw1';
        await _until(
          () => orb1.hasListener,
          message: 'the boot retry to attach the orb upstream',
        );

        orb1.emit(event('session.created', aggregateID: 'ses_orb'));
        await _until(() => seen.isNotEmpty, message: 'the orb event');
        expect(seen.single.aggregateID, 'ses_orb');
        await subscription.cancel();
        await composite.close();
      },
    );

    test('an orb-list failure keeps the host flowing', () async {
      final host = FakeEventService();
      final composite = makeComposite(
        host: host,
        orbs: () async => throw const DockerUnavailableError('docker down'),
      );
      final seen = <OpencodeEvent>[];
      final subscription = composite.events.listen(seen.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      host.emit(event('session.idle', aggregateID: 'ses_host'));

      await _until(
        () => seen.length == 1,
        message: 'expected the host event after the orb-list failure',
      );
      await subscription.cancel();
      await composite.close();
    });

    test(
      'close() closes the host, every upstream, and completes the stream',
      () async {
        final host = FakeEventService();
        final orb1 = FakeEventService();
        final composite = makeComposite(
          host: host,
          orbs: () async => [runningOrb('orb1')],
          passwords: (_) async => 'pw1',
          upstreams: {'http://127.0.0.1:41234|pw1': orb1},
        );
        var done = false;
        final subscription = composite.events.listen(
          (_) {},
          onDone: () => done = true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        await composite.close();

        expect(host.closed, isTrue);
        expect(orb1.closed, isTrue);
        expect(done, isTrue, reason: 'the events stream completes on close');
        await subscription.cancel();
      },
    );

    test(
      'the default factory wires a real SSE upstream: orb events flow',
      () async {
        const password = 'orb-secret';
        final server = await HttpServer.bind('127.0.0.1', 0);
        final base = Uri.parse('http://127.0.0.1:${server.port}/');
        var connections = 0;
        String? lastAuth;
        server.listen((req) async {
          final resp = req.response;
          if (req.uri.path != '/api/event') {
            resp.statusCode = HttpStatus.notFound;
            await resp.close();
            return;
          }
          lastAuth = req.headers.value(HttpHeaders.authorizationHeader);
          ++connections;
          resp.headers.contentType = ContentType.parse('text/event-stream');
          resp.bufferOutput = false;
          resp.write(
            'data: {"type":"session.idle","durable":{"aggregateID":"ses_orb","seq":1,"version":1}}\n\n',
          );
          await resp.done; // Hold until the client disconnects.
        });

        final composite = CompositeOpencodeEventService(
          host: FakeEventService(),
          // The live-upstream module (issue #278) over the scripted running
          // orb.
          upstreams: LiveOrbUpstreams(
            orbList: () async => [runningOrb('orb1', url: base.toString())],
            orbPassword: (_) async => password,
          ),
          refreshInterval: const Duration(milliseconds: 5),
        );
        final seen = <OpencodeEvent>[];
        final subscription = composite.events.listen(seen.add);
        await _until(
          () => seen.length == 1,
          message: 'expected the real orb event',
        );
        expect(seen.single.type, 'session.idle');
        expect(seen.single.aggregateID, 'ses_orb');
        expect(
          lastAuth,
          'Basic ${base64Encode(utf8.encode('opencode:$password'))}',
          reason: 'the orb upstream authenticates as opencode:<password>',
        );
        expect(connections, greaterThanOrEqualTo(1));
        await subscription.cancel();
        await composite.close();
        await server.close(force: true);
      },
    );

    test('a throwing upstreamFactory degrades only its entry: the pass '
        'survives and the next one attaches the orb (issue #837)', () async {
      final host = FakeEventService();
      final orb1 = FakeEventService();
      final factoryCalls = <String>[];
      final composite = CompositeOpencodeEventService(
        host: host,
        upstreams: LiveOrbUpstreams(
          orbList: () async => [runningOrb('orb1')],
          orbPassword: (_) async => 'pw1',
        ),
        upstreamFactory: (baseUrl, password) {
          factoryCalls.add('$baseUrl|$password');
          // The #837 escape shape, armed once (the transient #833's
          // detailErrorOnce models for the watcher): the factory dies
          // on the boot pass. The reconcile pass runs `unawaited` (boot,
          // the periodic timer, the boot retry) with no guard, so the
          // error escaped the pass to the zone unhandled — the #833 zone
          // guard logged it and exited 1, taking the whole bridge child
          // (the lifecycle pass, the host boot, the tailscale serve with
          // it) over one orb's upstream.
          if (factoryCalls.length == 1) throw StateError('factory down');
          return orb1;
        },
        refreshInterval: const Duration(milliseconds: 5),
        bootRetryInterval: const Duration(milliseconds: 5),
      );
      final seen = <OpencodeEvent>[];
      final subscription = composite.events.listen(seen.add);

      // Red before the fix: the boot pass escaped to the zone — the
      // test fails on the unhandled error. The guard degrades the entry
      // instead, and the next pass (the 5ms refresh) retries and
      // attaches.
      await _until(
        () => orb1.hasListener,
        message: 'the orb upstream to subscribe',
      );
      orb1.emit(event('session.idle', aggregateID: 'ses_orb'));
      await _until(
        () => seen.isNotEmpty,
        message: 'the orb event after the retry pass',
      );

      // The loop kept running past the failed pass: the factory ran
      // again (the retry built the upstream), not just on the dying
      // pass — the #833 regression's detailCalls shape.
      expect(
        factoryCalls.length,
        greaterThanOrEqualTo(2),
        reason: 'the next pass retried the factory past the failure',
      );
      expect(seen.single.raw, '{"type":"session.idle"}');
      await subscription.cancel();
      await composite.close();
    });

    test('a throwing upstream.close in the gone loop degrades only its entry: '
        'the entry stands for the retry and the next pass closes it '
        '(issue #837)', () async {
      final host = FakeEventService();
      final orb1 = FakeEventService();
      final orbs = [runningOrb('orb1')];
      final composite = makeComposite(
        host: host,
        orbs: () async => orbs,
        passwords: (_) async => 'pw1',
        upstreams: {'http://127.0.0.1:41234|pw1': orb1},
      );
      final subscription = composite.events.listen((_) {});
      await _until(
        () => orb1.hasListener,
        message: 'the orb upstream to subscribe',
      );

      // The #837 escape shape, armed once: the orb stops, and the gone
      // loop's close dies on the transient. The pass runs `unawaited`
      // with no guard: the error escaped to the zone (the #833 zone
      // guard shape — logged exit 1 over one stopped orb) — and the old
      // remove-first shape dropped the entry from the map before the
      // awaits, so the upstream was lost with no retry.
      orb1.closeErrorOnce = StateError('close down');
      orbs.clear();

      // Red before the fix: the error escaped (the test fails on the
      // unhandled error) and the entry was already removed — the
      // upstream never closes (the deadline below is the timeout).
      await _until(
        () => orb1.closed,
        message: 'the stopped orb upstream to close',
      );

      // The guard held: the close failed once, the entry stood, and the
      // next pass retried it — the upstream closed (cancel and close are
      // idempotent, so the retry cleans up cleanly).
      await subscription.cancel();
      await composite.close();
    });

    test('a throwing subscription.cancel in the replace path degrades only '
        'its entry: the pass survives and the next one completes the '
        'rotation (issue #837)', () async {
      final host = FakeEventService();
      final orb1a = FakeEventService();
      final orb1b = FakeEventService();
      var password = 'pw1';
      // Armed before the composite attaches: the fake's subscriptions
      // carry the one-shot cancel error, read at cancel time (the
      // transient #833's detailErrorOnce models for the watcher).
      orb1a.cancelErrorOnce = StateError('cancel down');
      final composite = makeComposite(
        host: host,
        orbs: () async => [runningOrb('orb1')],
        passwords: (_) async => password,
        upstreams: {
          'http://127.0.0.1:41234|pw1': orb1a,
          'http://127.0.0.1:41234|pw2': orb1b,
        },
      );
      final seen = <OpencodeEvent>[];
      final subscription = composite.events.listen(seen.add);
      await _until(
        () => orb1a.hasListener,
        message: 'the first upstream to subscribe',
      );

      // The orb respawns: new password → the replace path cancels the
      // old subscription. The #837 escape shape, armed once: that
      // cancel dies. The pass runs `unawaited` with no guard: the error
      // escaped to the zone (the #833 zone guard shape — logged exit 1
      // over one respawned orb).
      password = 'pw2';

      // Red before the fix: the error escaped (the test fails on the
      // unhandled error). The guard holds the pass and the next one
      // retries the whole entry — the rotation completes.
      await _until(
        () => orb1b.hasListener,
        message: 'the rotated upstream to subscribe',
      );
      orb1b.emit(event('session.idle', aggregateID: 'ses_orb'));
      await _until(
        () => seen.isNotEmpty,
        message: 'the orb event from the rotated upstream',
      );
      expect(
        orb1a.closed,
        isTrue,
        reason: 'the retry pass closed the replaced upstream',
      );
      expect(seen.single.raw, '{"type":"session.idle"}');
      await subscription.cancel();
      await composite.close();
    });
  });
}
