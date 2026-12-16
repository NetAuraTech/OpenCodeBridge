# AGENTS.md

## Agent skills

### Issue tracker

Issues and specs live as GitHub issues on `NetAuraTech/OpenCodeBridge`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five-role vocabulary, each label equal to its role name. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout: `GLOSSARY.md` at the root, ADRs in `docs/adr/`. See `docs/agents/domain.md`.

## Architecture (v1.0.0)

The app has **two halves, one boundary** (ADR-0010, *Decision*): the **embedded bridge** half (plain Dart, no UI framework) and the **client/UI** half. **Riverpod** is the state-management and dependency-injection mechanism of the **client half only** (ADR-0011, *Decision*); the bridge stays plain Dart. The boundary between the halves is **HTTP, in every mode and on every machine** — the rule ADR-0001 established (amended for the control/data-plane split) and ADR-0010 confirmed. The unified repository/service vocabulary the halves share, and the domain/core layout, are defined in ADR-0010 (*Decision*); its *Amendment* re-baselines what a "thin" root composition is. The v1.0.0 terms live in `GLOSSARY.md`.

The deferred-backend re-arm (#211) may build a bridge service after `start`, so a consumer of a bridge service reads it through a lazy closure (or the ambient accessor) — never a captured direct reference (#597's `OrbQuestionRoute` is the reference shape).

## Verification

Run the single local verification command — the fast local sequence (lockfile enforcement + analyze + format + test; CI's Linux release build is not part of it) — from the repo root before considering any change done:

    cd app && flutter pub get --enforce-lockfile && flutter analyze && dart format --set-exit-if-changed --output=none lib test && flutter test --exclude-tags docker,windows-live

**Expected outcome — check your run against this.** The invariant: **zero failures on a clean base in either environment** (a non-root host, or the root orb sandbox). A green run is a run with no failing tests; the skips below are expected and self-explanatory, so match your run on *no failures* plus the skips that fit your environment — not on any count. A deviation is real only once reproduced on the clean base.

Skips are named by the reason that triggers them (what to look for, never a number):

- **Root — the orb sandbox runs as root:**
  - the permission-denial tests self-skip — *permission denial cannot be exercised as root* (a mode-000 dir is still listable and writable as root, so the denial branch is unreachable);
  - the entrypoint default-config and fallback tests self-skip when the sandbox exports `GH_CONFIG_DIR` / `ORB_BASE_BRANCH` / `ORB_BRANCH` — the variable is set in the parent environment and *leaks into the fake container*, so the default-config or `orb/<id>`-fallback assertion is no longer the one under test;
  - the throwaway-container state-dir delete test self-skip — *a recursive delete cannot fail as root*, so the `on FileSystemException` fallback is unreachable.
  - the focus-inheritance widget test (issue #429) self-skips on the diverged sandbox engine — *the sandbox engine (3.47.8) diverges from the committed Flutter (3.50.1), so the `InheritedElement` descendant assert is an engine-divergence artifact, not a regression*; it still runs (and can fail) on CI / the host at the authoritative Flutter version.
- **Non-root host — the environment-conditional skip family:** when a real *docker CLI on PATH* or a shared *opencode service descriptor* is present, the tests that would otherwise reach the docker / opencode fake seams self-skip, because the bridge builds a real backend there and the fake seam is no longer the one under test.
- **Windows — the POSIX-platform skip family (issue #539, spec #536):** on a non-POSIX host (the `windows-latest` CI job), the tests that directly exercise the Linux-only implementation internals self-skip by named reason — *the test exercises the Linux-only implementation internals (/proc probes, the POSIX exec-bit PATH scans, the sh fake toolchain, the chmod fixtures), which do not exist on this host OS*. The guard predicate lives in `app/test/support/posix_skip.dart` and is pinned by its own test; the host-platform adapter contract tests and the fake-driven tests never skip (they test cross-platform behavior, not the Linux implementation).
- **Every environment — the `windows-live` tagged leg (issue #628, spec #625 finding H4):** when the live prerequisites are absent (no resident opencode service, no dev-built app), the `windows-live` tagged integration leg self-skips by named reason — *the live prerequisites of the windows-live leg are absent (no resident opencode service descriptor, or no dev-built app — build it with "flutter build windows --release" in app/ first), so the production-composition leg cannot run here* — so the Linux clean base, the root sandbox, and the CI `windows-latest` runner all skip there; the leg runs where the service is resident and the app is built. The guard predicate lives in `app/test/support/windows_live_skip.dart` and is pinned by its own test and by `app/test/steering/verification_signature_test.dart` (this bullet's reason, verbatim).

**Windows-scoped acceptance gate (issue #628):** a Windows-scoped ticket's acceptance criteria include "the `windows-live` leg is green on the Windows host" — the unit suite alone does not close a Windows ticket. The gate is the host command `scripts/windows-live-test.sh` (runs `flutter test --tags windows-live` wrapped with the dev-build precondition check, exiting non-zero on any failure); the leg is opt-in, exactly as the `docker` tag is — a CI runner has no resident opencode service, so the gate is a host run, not a CI job.

## Orb sandbox

Dispatched orbs run a git clone of this repo at `/workspace`. The toolchain (pinned versions) is carried by the sandbox image definition and reported by the `orb_spawn` / `orb_wait` tool answers — single source; it is not restated here.
The sandbox runs as **root**: the tests affected there are the named self-skips of the clean-base signature (including the focus-inheritance self-skip on the diverged sandbox engine), not failures — see the `## Verification` section above for the exact list and the canonical signature.
The sandbox SDK's dependency resolution can diverge from the committed lockfile (e.g. `test_api`): installs on the orb go through the repo's single verification command (`flutter pub get --enforce-lockfile`) only — a bare `pub get` rewrites `pubspec.lock` with the sandbox resolution (#604's review-fix commits did exactly this; restored by `59cbde1` on main). A lockfile diff on a PR is therefore sandbox drift to regenerate on the host, not a real dependency change; the CI lockfile job is the provenance arbiter.
Before merging any orb work, verify its branch actually reached the remote — see `docs/agents/orb-verify-remote-merge.md` (the orb's self-report is a claim, not a fact: `git ls-remote origin <branch>` after it reports done, before the merger is invoked).

## Redispatch policy

On an orb failure or death: **report the cause and wait** — do NOT re-dispatch the same task on your own. The machine-readable cause is carried by the settle statuses: `model_unavailable` (ticket #495 — the task was never dispatched onto the requested model; the summary carries the cause and the recovery path) and `died` (ticket #496 — the orb's container died before the task settled; the summary carries the last-known container state). Re-dispatch happens only after explicit user confirmation, or when the user re-launches the task themselves.

Do not conflate this with the push-mismatch rule: a reported branch/sha that does not reach the remote is recovered by resuming the orb via `orb_message` — it re-pushes with its context and local commits intact — not by re-dispatching a fresh orb, which restarts the exploration (`docs/agents/orb-verify-remote-merge.md`; the bridge's own push gate names the same recovery). A premature settle (mid-exploration, uncommitted changes) recovers the same way. A task whose orb failed or died is not a delivery mismatch — that rule is not license to re-dispatch it.
