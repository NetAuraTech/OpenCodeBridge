#!/usr/bin/env bash
# The windows-live acceptance leg (issue #628, spec #625 finding H4): runs
# the `windows-live` tagged integration group — the app's server-mode
# production composition on a real host — and exits non-zero on any
# failure. This is the artifact the Windows-scoped acceptance gate names
# (AGENTS.md `## Verification`): the unit suite alone does not close a
# Windows ticket; the leg being green on the Windows host does.
#
#   scripts/windows-live-test.sh
#
# The dev-build precondition is checked first (the tag's named skip
# reason, `app/test/support/windows_live_skip.dart`): the dev-built app
# (`flutter build windows --release` — `app/build/windows/x64/runner/Release`)
# must ALREADY be present — the script never builds — or the script fails
# loudly with that reason instead of letting the leg self-skip into a silent
# pass. The resident opencode service check lives in the tag itself (the
# group self-skips with the named reason when the descriptor is absent).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$REPO_ROOT/app"
DEV_BUILD_DIR="$APP_DIR/build/windows/x64/runner/Release"
# Must stay byte-identical to kWindowsLiveSkipReason in
# app/test/support/windows_live_skip.dart (pinned there and in
# app/test/steering/verification_signature_test.dart — issue #625 review
# fix S1/F5).
SKIP_REASON='the live prerequisites of the windows-live leg are absent (no resident opencode service descriptor, or no dev-built app — build it with "flutter build windows --release" in app/ first), so the production-composition leg cannot run here'

# The dev-build precondition: the release runner build (the same output the
# release workflow packages — `flutter build windows --release`). A bare
# call on an unprepared host fails loudly, not silently (the ticket's rule).
if [[ ! -d "$DEV_BUILD_DIR" ]]; then
  echo "windows-live-test: the dev build is missing: $DEV_BUILD_DIR" >&2
  echo "windows-live-test: $SKIP_REASON" >&2
  echo "windows-live-test: run 'flutter build windows --release' in app/ first" >&2
  exit 1
fi

# The tagged leg: the production composition (the real bridge child + the
# resident opencode service) — no fake bridge, no fake opencode.
echo "windows-live-test: running the windows-live leg (flutter test --tags windows-live)"
(cd "$APP_DIR" && flutter test --tags windows-live)
