import 'package:flutter_test/flutter_test.dart';
import 'package:push_path_a/backoff.dart';

void main() {
  group('ExponentialBackoff', () {
    test('the gate schedule: 1s doubling, capped at 60s', () {
      final backoff = ExponentialBackoff();
      expect(
        [for (var i = 0; i < 9; i++) backoff.next()],
        [
          const Duration(seconds: 1),
          const Duration(seconds: 2),
          const Duration(seconds: 4),
          const Duration(seconds: 8),
          const Duration(seconds: 16),
          const Duration(seconds: 32),
          const Duration(seconds: 60), // 64s capped
          const Duration(seconds: 60),
          const Duration(seconds: 60),
        ],
      );
    });

    test('reset returns the schedule to base', () {
      final backoff = ExponentialBackoff();
      backoff.next();
      backoff.next();
      expect(backoff.attempts, 2);
      backoff.reset();
      expect(backoff.attempts, 0);
      expect(backoff.next(), const Duration(seconds: 1));
    });

    test('a custom base and cap', () {
      final backoff = ExponentialBackoff(
        base: const Duration(milliseconds: 100),
        max: const Duration(milliseconds: 250),
      );
      expect(
        [for (var i = 0; i < 4; i++) backoff.next()],
        [
          const Duration(milliseconds: 100),
          const Duration(milliseconds: 200),
          const Duration(milliseconds: 250),
          const Duration(milliseconds: 250),
        ],
      );
    });

    test('a long failure storm does not overflow the delay', () {
      final backoff = ExponentialBackoff(
        base: const Duration(milliseconds: 50),
        max: const Duration(seconds: 60),
      );
      for (var i = 0; i < 60; i++) {
        backoff.next();
      }
      // Past the shift cap the delay stays at the max — no overflow, no
      // negative or zero duration.
      expect(backoff.next(), const Duration(seconds: 60));
    });
  });
}
