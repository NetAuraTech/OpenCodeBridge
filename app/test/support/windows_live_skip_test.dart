import 'package:flutter_test/flutter_test.dart';

import 'windows_live_skip.dart';

/// The guard predicate of the `windows-live` skip family (issue #628,
/// spec #625 finding H4), following the `posix_skip_test.dart` prior art
/// (issue #539): the predicate is exported and its legs are injectable, so
/// its exact truth table is pinned here — no Windows machine, no resident
/// service, and no dev-built app needed. The leg's host run
/// (`scripts/windows-live-test.sh`) is the real-host proof of the same
/// predicate.
void main() {
  group('the windows-live skip guard (issue #628)', () {
    test('the skip reason names the live prerequisites it checks', () {
      // The named-skip convention: the reason is self-explanatory and
      // pinned against the AGENTS.md Verification section by
      // verification_signature_test.dart — the wording below is the pin.
      expect(
        kWindowsLiveSkipReason,
        contains('windows-live leg'),
        reason: 'the reason must name the leg it skips',
      );
      expect(
        kWindowsLiveSkipReason,
        contains('no resident opencode service'),
        reason: 'the reason must name the resident-service prerequisite',
      );
      expect(
        kWindowsLiveSkipReason,
        contains('no dev-built app'),
        reason: 'the reason must name the dev-built-app prerequisite',
      );
      expect(
        kWindowsLiveSkipReason,
        contains('scripts/windows-live-test.sh'),
        reason: 'the reason must point at the host command that prepares it',
      );
    });

    test('the predicate is the conjunction of its two legs', () {
      // The truth table: both legs present → the leg runs (true); either
      // absent → it skips (false).
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => true,
          devBuildExists: () => true,
        ),
        isTrue,
        reason: 'a resident service and a dev-built app run the leg',
      );
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => false,
          devBuildExists: () => true,
        ),
        isFalse,
        reason: 'no resident service skips the leg',
      );
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => true,
          devBuildExists: () => false,
        ),
        isFalse,
        reason: 'no dev-built app skips the leg',
      );
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => false,
          devBuildExists: () => false,
        ),
        isFalse,
        reason: 'neither prerequisite runs the leg',
      );
    });

    test('the real legs answer without throwing on this host', () {
      // The real-host reading of the predicate: the descriptor leg reads
      // the host's shared service descriptor (the same path the bridge's
      // boot reads), the dev-build leg reads this checkout's build dir —
      // neither may throw on any host; only the boolean varies. The legs
      // agree with the predicate's composition (both false on the clean
      // base, which is why the family self-skips there).
      expect(() => windowsLiveReady(), returnsNormally);
      final expected = residentOpencodeServiceExists() && devBuildExists();
      expect(windowsLiveReady(), expected);
    });
  });
}
