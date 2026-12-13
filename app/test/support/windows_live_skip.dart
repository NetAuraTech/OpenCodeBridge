import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/host_paths.dart';

/// The named-skip guard of the `windows-live` tagged leg (issue #628,
/// spec #625 finding H4): the live production-composition leg — the app's
/// server mode against the REAL host (the dev-built app + the resident
/// opencode service) — self-skips by NAMED reason wherever the live
/// prerequisites are absent (the Linux clean base, the root sandbox, the
/// CI `windows-latest` runner: a runner has no resident service). It
/// follows the repo's named-skip convention (`markTestSkipped('<reason>')`
/// + early return) and the `posix_skip.dart` idiom (issue #539 prior art):
/// a guard with a named reason, pinned by its own test
/// (`test/support/windows_live_skip_test.dart`) and against the repo-root
/// AGENTS.md `## Verification` section by
/// `test/steering/verification_signature_test.dart` — the wording below is
/// the pin, and the AGENTS.md copy must carry it verbatim.
///
/// The guard checks the SAME resolution the bridge's own boot reads: the
/// shared opencode service descriptor at
/// `~/.local/state/opencode/service.json` through the host-platform
/// adapter's home (issue #596 — the one home the booter's descriptor write
/// and every reader share).
///
/// The predicate is exported (not private) and its two legs are injectable,
/// so its guard logic is testable on any host without a built app or a
/// resident service: `windows_live_skip_test.dart` asserts the exact truth
/// table; the leg's host run (`scripts/windows-live-test.sh`) is the
/// real-host proof.
const String kWindowsLiveSkipReason =
    'the live prerequisites of the windows-live leg are absent '
    '(no resident opencode service descriptor, or no dev-built app — '
    'build it with "flutter build windows --release" in app/ first), '
    'so the production-composition leg cannot run here';

/// The dev-built app's runner output (the release workflow's layout):
/// `app/build/windows/x64/runner/Release`. [appDir] is the `app/` package
/// dir (the tests' cwd). The single path helper for the leg (issue #625
/// review fix S2): [devBuildExists] and the tagged leg's child resolution
/// (`test/bridge/windows_live_boot_test.dart`) both read the path through
/// it — never a second literal.
Directory devBuildDir([String? appDir]) => Directory(
  '${(appDir ?? Directory.current.path)}${Platform.pathSeparator}'
  'build${Platform.pathSeparator}windows${Platform.pathSeparator}'
  'x64${Platform.pathSeparator}runner${Platform.pathSeparator}Release',
);

/// The real leg of the predicate: the shared opencode service descriptor
/// exists (the resident service published it — the same path the bridge's
/// boot reads through the host-platform adapter's home, issue #596).
bool residentOpencodeServiceExists() =>
    File(opencodeDescriptorPath()).existsSync();

/// The real leg of the predicate: the dev-built app is present at
/// [devBuildDir] (the Windows release runner build). [appDir] defaults to
/// the `app/` package dir (the tests' cwd); injected in the guard's own
/// test so the truth table runs on any host.
bool devBuildExists({String? appDir}) => devBuildDir(appDir).existsSync();

/// Whether this host satisfies the live prerequisites: the resident
/// opencode service (the shared descriptor exists) and the dev-built app
/// both present. Both legs are injectable for the guard's own test — the
/// parameter names deliberately differ from the top-level leg functions
/// ([residentOpencodeServiceExists], [devBuildExists]) so nothing shadows
/// them (issue #625 review fix S3).
bool windowsLivePrerequisitesSatisfied({
  required bool Function() descriptorExists,
  required bool Function() devBuiltAppExists,
}) => descriptorExists() && devBuiltAppExists();

/// The real-host reading of [windowsLivePrerequisitesSatisfied]: the leg
/// runs where the service is resident and the app is built; everywhere
/// else it self-skips by [kWindowsLiveSkipReason].
bool windowsLiveReady() => windowsLivePrerequisitesSatisfied(
  descriptorExists: residentOpencodeServiceExists,
  devBuiltAppExists: devBuildExists,
);

/// Skips the whole [description] group by [kWindowsLiveSkipReason] when the
/// live prerequisites are absent: the group's tests never RUN there (a
/// group-level skip is a real skip — `markTestSkipped` in a `setUp` only
/// marks the result, the body still executes; the `posix_skip.dart`
/// `posixSkipGroup` precedent). For the whole tagged leg file: every test
/// drives the production composition, so none can run without the live
/// prerequisites.
void windowsLiveSkipGroup(String description, void Function() body) {
  group(
    description,
    body,
    skip: windowsLiveReady() ? false : kWindowsLiveSkipReason,
  );
}
