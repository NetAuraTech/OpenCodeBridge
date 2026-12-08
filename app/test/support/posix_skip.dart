import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The named-skip guard of the POSIX-platform skip family (issue #539,
/// spec #536): the tests that directly exercise Linux-only implementations
/// (`/proc` probes, the POSIX exec-bit scans, the `sh` fake toolchain, the
/// `chmod` fixtures) self-skip by NAMED reason on non-POSIX hosts, following
/// the repo's named-skip convention (`markTestSkipped('<reason>')` + early
/// return). The reasons are pinned against the repo-root AGENTS.md
/// `## Verification` section by `test/steering/verification_signature_test.dart`
/// — the Windows-side counterpart of the root-sandbox self-skips.
///
/// Scope rule (the ticket's): only tests of the Linux-implementation
/// internals skip. A test that touches only the host-platform adapter
/// contract or the fakes never skips — it runs on every platform.
///
/// The predicate is exported (not private) so its guard logic is testable on
/// Linux itself: `test/support/posix_skip_test.dart` asserts the exact truth
/// table without needing a Windows machine.
const String kPosixHostSkipReason =
    'the test exercises the Linux-only implementation internals '
    '(/proc probes, the POSIX exec-bit PATH scans, the sh fake toolchain, '
    'the chmod fixtures), which do not exist on this host OS';

/// Whether this host is POSIX (Linux or macOS): the family the POSIX-shaped
/// test fixtures model. Windows is the only shipping host outside it today
/// (the app ships for Linux, Windows, and Android; the bridge half is
/// desktop-only), so the guard reads as "not Windows" — stated in terms of
/// the POSIX family so a future host is an explicit decision, not a default.
bool get isPosixHost => !Platform.isWindows;

/// Skips the current test by [kPosixHostSkipReason] when the host is not
/// POSIX, and returns whether the caller must return early. The named-skip
/// convention: [markTestSkipped] marks the result but does NOT abort the
/// body, so every call site keeps an early `return` after this guard.
bool skipOnNonPosixHost() {
  if (isPosixHost) return false;
  markTestSkipped(kPosixHostSkipReason);
  return true;
}

/// Skips the whole [description] group by [kPosixHostSkipReason] on a
/// non-POSIX host: the group's tests never RUN there (a group-level skip
/// is a real skip — `markTestSkipped` in a `setUp` only marks the result,
/// the body still executes). For a file whose every test exercises the
/// Linux-implementation internals (the `sh` fake toolchain harness, the
/// `/proc` probes); the mixed files keep the per-test guard.
void posixSkipGroup(String description, void Function() body) {
  group(description, body, skip: isPosixHost ? false : kPosixHostSkipReason);
}
