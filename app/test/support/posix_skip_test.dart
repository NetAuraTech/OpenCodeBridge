import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'posix_skip.dart';

/// The guard predicate of the POSIX-platform skip family (issue #539,
/// spec #536), testable on Linux (the ticket's TDD note): the family's
/// per-test guards all read [isPosixHost] / [skipOnNonPosixHost], so the
/// predicate's truth table is pinned here once — the Windows leg of the
/// `windows-latest` CI job proves the same predicate on the real host.
void main() {
  group('the POSIX-platform skip guard (issue #539)', () {
    test('the predicate matches the running host OS', () {
      expect(
        isPosixHost,
        !Platform.isWindows,
        reason:
            'the guard skips exactly the non-POSIX hosts — on Linux (the '
            'local sequence and the CI ubuntu leg) it never skips',
      );
    });

    test('the skip reason names the Linux-only implementation internals', () {
      // The named-skip convention: the reason is self-explanatory and
      // pinned against the AGENTS.md Verification section by
      // verification_signature_test.dart — the wording below is the pin.
      expect(
        kPosixHostSkipReason,
        contains('Linux-only implementation internals'),
        reason: 'the reason must name what is being skipped',
      );
      expect(
        kPosixHostSkipReason,
        contains('/proc probes'),
        reason: 'the reason must name the /proc probe family',
      );
      expect(
        kPosixHostSkipReason,
        contains('exec-bit PATH scans'),
        reason: 'the reason must name the exec-bit PATH scan family',
      );
      expect(
        kPosixHostSkipReason,
        contains('sh fake toolchain'),
        reason: 'the reason must name the sh fake-toolchain family',
      );
      expect(
        kPosixHostSkipReason,
        contains('chmod fixtures'),
        reason: 'the reason must name the chmod fixture family',
      );
    });

    test('skipOnNonPosixHost answers the predicate without throwing', () {
      // On a POSIX host the guard is a no-op false (the tests run); the
      // markTestSkipped branch is the non-POSIX leg, which the
      // windows-latest CI job exercises for real. The call must not throw
      // on either leg.
      expect(skipOnNonPosixHost(), !isPosixHost);
    });
  });
}
