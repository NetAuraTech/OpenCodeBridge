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
      // pinned here as the FULL string (issue #625 review fix S1 — a
      // fragment pin let the wording drift from the AGENTS.md and
      // scripts/windows-live-test.sh copies; the AGENTS.md copy is pinned
      // verbatim by verification_signature_test.dart, and the script's
      // SKIP_REASON must match this string). The reason describes what
      // the script actually does: it checks for an EXISTING dev build —
      // it never builds (issue #625 review fix F5).
      expect(
        kWindowsLiveSkipReason,
        'the live prerequisites of the windows-live leg are absent '
        '(no resident opencode service descriptor, or no dev-built app — '
        'build it with "flutter build windows --release" in app/ first), '
        'so the production-composition leg cannot run here',
        reason:
            'the full skip reason is the pin — keep the AGENTS.md and '
            'scripts/windows-live-test.sh copies identical',
      );
    });

    test('the predicate is the conjunction of its two legs', () {
      // The truth table: both legs present → the leg runs (true); either
      // absent → it skips (false).
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => true,
          devBuiltAppExists: () => true,
        ),
        isTrue,
        reason: 'a resident service and a dev-built app run the leg',
      );
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => false,
          devBuiltAppExists: () => true,
        ),
        isFalse,
        reason: 'no resident service skips the leg',
      );
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => true,
          devBuiltAppExists: () => false,
        ),
        isFalse,
        reason: 'no dev-built app skips the leg',
      );
      expect(
        windowsLivePrerequisitesSatisfied(
          descriptorExists: () => false,
          devBuiltAppExists: () => false,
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
