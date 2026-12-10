import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_entry.dart';

/// The stop-signal watch arm (issue #589, root cause in #576): a signal that
/// cannot be watched on this host must degrade to "not available" instead of
/// taking the child down. The current Dart SDK reports the failure as an
/// **asynchronous stream error** on the `watch()` stream (the Windows SIGTERM
/// watch, errno = 50 / WSAEAFNOSUPPORT) — a sync `try/catch` around the arm
/// does not catch it; only the subscription's `onError` does. The injected
/// [watch] in the tests reproduces that exact shape (a stream that emits an
/// error) and its sync cousin (a `watch` call that throws), neither of which
/// the #544 `FakeHostPlatformAdapter` contract test can reach (it never
/// exercises a real `ProcessSignal.watch()` stream).
void main() {
  group('the bridge child stop-signal arm (issue #589)', () {
    /// The Windows SIGTERM watch failure shape: a `watch` call that returns a
    /// stream whose first event is an error (the async failure mode).
    Stream<ProcessSignal> failingWatch(ProcessSignal signal) =>
        Stream<ProcessSignal>.error(
          const SignalException(
            'Failed to listen for SIGTERM, '
            'osError: OS Error: not supported, errno = 50',
          ),
        );

    test('a watch that fails with an async stream error does not take the '
        'child down, and the surviving signal still stops it', () async {
      // The surviving watch (SIGINT): a controllable stand-in — the test
      // delivers its signal through this controller.
      final sigint = StreamController<ProcessSignal>();
      // The injected watch: SIGTERM fails the Windows way (async stream
      // error), SIGINT arms cleanly.
      Stream<ProcessSignal> watch(ProcessSignal signal) =>
          signal == ProcessSignal.sigterm
          ? failingWatch(signal)
          : sigint.stream;

      final received = <ProcessSignal>[];
      var leaked = 0;
      late List<StreamSubscription<ProcessSignal>> subscriptions;
      await runZonedGuarded(() async {
        subscriptions = armStopSignals(received.add, watch: watch);
        // Let the async watch failure land: the error event arrives on the
        // event loop after the arm returns.
        await Future<void>.delayed(const Duration(milliseconds: 10));
        // The surviving signal's stop path: a delivered SIGINT reaches the
        // entry's stop (the arm's `onSignal`). The delivery is a
        // microtask after the `add` — pump it in before leaving the zone.
        sigint.add(ProcessSignal.sigint);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }, (Object e, StackTrace s) => leaked++);

      expect(
        leaked,
        0,
        reason:
            'the SIGTERM watch failure must not surface as an unhandled '
            'error (that is the crash: an unhandled stream error kills the '
            'child, issue #589)',
      );
      expect(
        received,
        [ProcessSignal.sigint],
        reason:
            'the surviving (SIGINT) watch must still deliver its signal '
            'to the stop',
      );
      // Clean up the armed subscriptions (the entry does this after the
      // stop).
      for (final s in subscriptions) {
        await s.cancel();
      }
      await sigint.close();
    });

    test('a watch that fails synchronously degrades the same way: no '
        'leak, and the surviving signal still stops the child', () async {
      // A future SDK could throw synchronously at the arm: the sync
      // try/catch is the arm for that failure mode (both arms are kept).
      final sigint = StreamController<ProcessSignal>();
      Stream<ProcessSignal> watch(ProcessSignal signal) {
        if (signal == ProcessSignal.sigterm) {
          throw const SignalException('Failed to listen for SIGTERM');
        }
        return sigint.stream;
      }

      final received = <ProcessSignal>[];
      var leaked = 0;
      late List<StreamSubscription<ProcessSignal>> subscriptions;
      await runZonedGuarded(() async {
        subscriptions = armStopSignals(received.add, watch: watch);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        sigint.add(ProcessSignal.sigint);
        // The delivery is a microtask after the `add` — pump it in before
        // leaving the zone (as in the async test).
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }, (Object e, StackTrace s) => leaked++);

      expect(leaked, 0, reason: 'a sync watch failure must not leak');
      expect(received, [
        ProcessSignal.sigint,
      ], reason: 'the surviving watch must still deliver its signal');
      for (final s in subscriptions) {
        await s.cancel();
      }
      await sigint.close();
    });
  });
}
