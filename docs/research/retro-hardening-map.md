# Retro-hardening map — tickets #495–#502

> **CLOSED — batch shipped.** This map served its purpose: all 8 tickets were
> implemented, reviewed (two-axis review + fixes), and merged to `main` via the
> batch PR #504 (squash `72b22e1`, CI green); issues #495–#502 closed. The
> per-ticket line numbers below predate the merges — where they drift, the code
> and the shipped diffs are the truth (the implementers were instructed the
> same). Historical artifact: kept for the trail, not maintained.

Map-depth research note for the 8-ticket retro-hardening batch, gathered while the
working tree sits on branch `v1/retro-hardening`. Per ticket: brief acceptance
criteria, exact files/functions + line numbers to touch, existing patterns to
follow, and traps/ambiguities. Research only — no implementation.

## Shared facts

- **Package**: `opencodebridge` (`app/pubspec.yaml`). Client-side imports use
  `package:opencodebridge/...` URIs for client-half paths; every client→bridge
  import is a *relative* path (`../../bridge/...`) — there are **zero**
  `package:opencodebridge/bridge/...` URIs from outside `lib/bridge/` (verified
  by grep; a URI-only import guard is therefore vacuously green — see #501).
- **`app/lib/` top-level map**: `access/`, `afk/`, `bridge/`, `core/`, `docker/`,
  `fs/`, `notify/`, `orbs/`, `sessions/`, `settings/`, `sound/`, `tunnel/`,
  `main.dart`.
- **Two halves** (ADR-0010): the **bridge half** is `lib/bridge/**` — root
  `bridge_server.dart` + `health.dart`, domains `afk/`, `core/`, `docker/`,
  `events/`, `fs/`, `notify/`, `orb/`, `sessions/`, `tunnel/`. The **client
  half** is everything else; `lib/core/` is the *client* core (`core/app` root
  composition, `core/net` network core, `core/ui` widgets/theme) — not to be
  confused with `lib/bridge/core/`.
- **Test tree**: `app/test/` mirrors `lib/`, plus `fixtures/`, `manual/`,
  `steering/`, `ui/`. `test/steering/` holds doc-guard tests that read repo docs
  (AGENTS.md etc.) via a candidate-path locator and assert on section strings.
  There is **no `dart_test.yaml`** in `app/` — `flutter test` runs everything
  under `app/test`; only the `--exclude-tags docker` exclusion applies.
- **Verification** (repo-root AGENTS.md:21):
  `cd app && flutter pub get --enforce-lockfile && flutter analyze && dart format
  --set-exit-if-changed --output=none lib test && flutter test --exclude-tags
  docker`. Clean-base invariant: **zero failures** in either a non-root host or
  the root orb sandbox; skips are expected and self-explanatory — the skip list
  is AGENTS.md `## Verification` :25-31 (root bullets :27-30, non-root bullet
  :31), and `## Orb sandbox` :33-37 mirrors it.
- **Orb-task status vocabulary** (today): `'running'` / `'succeeded'` /
  `'failed'` / `'interrupted'` / `'push_unverified'` / `'refused'`.
- **Routing plumbing**: `RouteTable`/`RouteEntry` in
  `lib/bridge/core/http/router.dart`; the bridge builds its whole table in
  `bridge_server.dart _buildRoutes` :1248 (entry order: events, notify, health,
  fs, docker, orb, tunnel, sessions); the orb domain's own table is
  `lib/bridge/orb/http/orb_http.dart` :61-180. Comment at bridge_server.dart
  :1244-1247: adding/renaming a route is one table entry plus one handler — not
  a chain.
- **Self-skip conventions** (test side): `markTestSkipped(...)` does **not**
  abort the test body — every existing skip follows it with `return;`.
  - root: `_runningAsRoot()` (`id -u`) in `test/bridge/core/fs/linux_fs_service_test.dart:51`
    (used at :108, :168);
  - env-leak: `Platform.environment.containsKey(...)` pattern in
    `test/bridge/orb/orb_entrypoint_test.dart`;
  - seam: `findHostDocker()` / shared service-descriptor file checks — e.g.
    `bridge_server_test.dart:~5060/5284`, `orb_endpoint_test.dart:67/82`,
    `orb_rebuild_endpoint_test.dart:117`, `orb_completion_resume_test.dart:206`,
    `cancellation_e2e_test_test.dart:418`, `opencode_service_boot_test.dart:675`,
    `orb_shell_probe_docker_test.dart:104/193` + `@Tags(['docker'])`.

---

## #495 — model availability on the orb spawn path

**AC (brief)**: the model requested at spawn must be checked against the model
registry the orb's opencode service actually serves; an unavailable model must
fail the spawn with a clear structured error instead of being silently set; the
availability check must be reachable over HTTP (a probe route or an extension of
the spawn answer).

**Exact files/functions to touch**
- `app/lib/bridge/orb/orb_task_service.dart`:
  - `OrbTaskService.spawn` :412 → `_spawnLocked` :458 (model arrives as
    `ModelRef? model`).
  - Model resolution :587; `setModel` failure **silently swallowed** :588-594 —
    the bug site (set-and-forget: spawn continues on the session default).
  - Dispatch-prompt failure already settles correctly at :626 — the pattern to
    copy: set `status`/`summary`/`completed`, `_persist()`, then `rethrow`.
- Model registry (availability source of truth):
  - `OpencodeService.listModels` = `GET /api/model`:
    `lib/bridge/core/opencode/opencode_service.dart:317`; HTTP impl
    `lib/bridge/core/opencode/opencode_http_service.dart:737` (`setModel` :753).
  - Per-session model endpoints: `lib/bridge/sessions/sessions_http.dart:896-913`.
  - `lib/bridge/sessions/composite_service.dart:340` — composite `listModels` is
    **host-only**: it cannot see an orb's service.
- Where the probe fits: a new entry in the orb domain `RouteTable`
  (`orb_http.dart` :61-180) before the sessions catch-all, or an extension of the
  spawn answer — the answer already carries derived data (e.g.
  `toolchain: OrbEmbedded.toolchain` at ~:617, built from the Dockerfile's own
  ARG pins). Per-orb availability requires the **orb upstream** service (see
  #496), because the composite's `listModels` is host-only.
- Structured-error vocabulary: `StructuredError` / `MessageRetry` in
  `lib/sessions/model/message.dart:206` / :276.

**Traps / ambiguities**
- "Model unavailable" is **opencode turn-outcome text**, not a bridge literal —
  do not grep the bridge for the string as the availability signal; availability
  is only the per-service `GET /api/model`.
- The composite `listModels` is host-only — a probe reading the composite would
  silently report host availability for orb models.
- Today's swallow is "by design" in that spawn continues — the fix must decide
  fail-fast vs explicit fallback; the AC wants the spawn to fail with a
  structured error.

---

## #496 — detect container death before completion

**AC (brief)**: an in-flight orb task whose container dies before completion
must be detected and settled (not left `running` forever); this must be distinct
from the session-404 path, which already settles after a 60 s missing window.

**In-flight tracking (current state)**
- `OrbTaskService._tasks` list ~:345 (inserted at dispatch:
  `_tasks.insert(0, dispatched)` ~:620); `_idleSince` :305; `_missingSince` :308;
  `_spawningByProject` :352; `_plans` :362; `tasks` getter :376; `task(id)` :379.
- HTTP listing: `POST /api/orb/tasks` — `_handleOrbTasks` in
  `lib/bridge/orb/http/orb_http.dart:448+` (running tasks are listable; limit
  1..50, default 20).
- Wait: `OrbTaskService.wait` :660 → `_awaitCompletion` :672 (bounded 20 s
  grace, 2 s poll).
- Task shape: `lib/bridge/orb/orb_task.dart` — fields status/summary/pr/sha/
  completed/deliveryOwed/fallbackSent; `results` getter :177; `toJson` :182;
  `isDone` = `completed != null`.

**Container-death observability (exists, but not wired to tasks)**
- `docker inspect {{.State.Status}}`: `OrbService._inspectState`
  `lib/bridge/orb/orb_service.dart:3617`; callers at :1915, :2605,
  :3381-3382 check `'exited'` / `'dead'`.
- `OrbState.compose` `lib/orbs/model/orb_state_machine.dart:241-299`:
  exited/dead → broken checks → `'stopped'`.
- Task-side detection today happens only via session 404 →
  `_missingReadConclusive` :1491 → settle `'failed'` after the 60 s window
  (:283). There is **no distinct "died before completion" state**.
- Live upstreams module: `lib/bridge/orb/orb_upstreams.dart` (contract
  `lib/bridge/events/orb_upstream_source.dart`) — this is how the bridge reaches
  an orb's own service; a death probe should go through the same seam.

**Traps / ambiguities**
- `OrbState.compose` already collapses exited/dead to `'stopped'` — task settle
  must key on container status **and** `completed == null`, not on orb state
  alone.
- The 60 s missing window exists to tolerate transient 404s — new death
  detection should distinguish "container gone" (conclusive) from "session 404"
  (windowed) and not shorten the window without cause.
- The ticket does not guarantee a new status value — decide between reusing
  `'failed'` + a summary marker vs a new vocabulary entry (the vocabulary is
  already six values, and #495 may also touch it).

---

## #497 — push-fallback hook hardening (embedded entrypoint)

**AC (brief)**: every fresh orb derives the push branch from the current git
state (the checked-out branch), using the env var only as a fallback when HEAD
is detached — so a stale `ORB_BRANCH`/`ORB_ID` env can no longer redirect a
commit to a stray branch. The change lives in the baked image/entrypoint (the
source of the hook), not a per-sandbox patch. On a fresh orb, the first commit
lands on the task-named branch on the remote (no stray branch, push verified).

**Where it lives**
- The entrypoint is an **embedded Dart string, not a repo file**:
  `OrbEmbedded._entrypoint` `lib/bridge/orb/orb_embedded.dart:327`.
- Hook installed **first-start only**, ~:382-433:
  - `PUSH_BRANCH=${ORB_BRANCH:-orb/${ORB_ID}}` :407
  - hook path `$WORKSPACE/.git/hooks/post-commit` :408
  - push body `git push origin HEAD:refs/heads/${PUSH_BRANCH}` :419-423
  - marker `$STATE_DIR/push-failed` :425
  - optional `export GH_CONFIG_DIR='$STATE_DIR/gh'` :427
- Env documented :303-315 (`ORB_ID`, `ORB_BRANCH`, `ORB_REPO_URL`,
  `ORB_GIT_NAME`/`ORB_GIT_EMAIL`, `ORB_BASE_BRANCH`); `OrbService.create` sets
  `'ORB_BRANCH=$resolved'` in the container env at
  `lib/bridge/orb/orb_service.dart:468` (documented :391).
- Build context: materialized at `~/.config/opencodebridge/orb`
  (`lib/bridge/orb/orb_build_context.dart`); the entrypoint is **re-written on
  every startup**; the image tag = content hash. `OrbImageBuilder` is 102 lines
  (`ensureImage`/`rebuild`/`_build`).
- Test surface: `test/bridge/orb/orb_entrypoint_test.dart` (1096 lines;
  fake-toolchain `_Harness`):
  - exact self-skip condition: `Platform.environment.containsKey('ORB_BRANCH')
    || ...('ORB_BASE_BRANCH') || ...('GH_CONFIG_DIR')` + `markTestSkipped` +
    `return;` at :798, :821, :902, :947, :1064;
  - branch-contract group ~:866-915; push-marker group ~:1049 (`runHook` with
    `FAKE_GIT_PUSH_EXIT`);
  - `test/bridge/orb/orb_image_builder_test.dart` (299 lines) covers the
    builder, not the hook.

**Traps / ambiguities**
- "First-start only" — if the install condition drifts (workspace exists but
  hook missing, e.g. a seeded `.git` dir), re-install is silently skipped;
  hardening must define what "first start" means when `.git` pre-exists.
- `PUSH_BRANCH` is derived from env **at hook-run time**, not baked in — tests
  must control `ORB_BRANCH`/`ORB_ID` in the fake env; the sandbox's parent env
  leaks those variables (that leak is exactly why the self-skips exist).
- The embedded string is re-written every startup and the image is content-
  hashed — any change to it changes the image tag; tests pinning the tag must
  recompute.
- Do not extract the entrypoint into a repo file "for testability" — the seam
  is the embedded string + build-context dir; existing tests already drive it
  through the fake toolchain.

---

## #498 — guard the orchestrator against auto-redispatch of a failed/dead orb

> Corrected after the #500 merge: the section originally committed here
> described documenting the new skip signature in AGENTS.md — that is #499's
> scope (its documentation step). The ticket behind #498 is the
> no-auto-redispatch guard below; `gh issue view 498` is the source of truth.

**AC (brief, from the ticket)**: when an orb fails or dies, the orchestrator
reports the cause and does NOT re-dispatch the same task on its own;
re-dispatch only after explicit user confirmation (or the user's own
re-launch). The rule is documented in the repo-root `AGENTS.md` steering so it
is standing behavior, not a per-conversation choice. Retro finding (#473): the
coordinator auto-redispatched a failed/died orb ~5 times during the v1.0.0 run.

**Facts**
- `AGENTS.md` (repo root, 41 lines post-#500): sections `Agent skills`,
  `Architecture (v1.0.0)`, `Verification`, `## Orb sandbox` (:37-41) — the
  nearest existing steering surface for orb behavior.
- The "cause" the rule reports is machine-readable through the sibling
  tickets' settles: #495 (model/provider unavailable → distinct settle +
  recovery path) and #496 (dead-before-completion → distinct status +
  last-known state). The tracker carries the Blocked-by link; it is why this
  ticket is dispatched only after #495 + #496 are merged.

**Traps / ambiguities**
- Do not conflate with the push-mismatch rule: a reported branch/sha that does
  not reach the remote is re-dispatched to RE-PUSH (that rule stays) — the new
  rule covers a task whose ORB failed or died, not a delivery mismatch.
- The retro finding describes coordinator (agent) behavior. Verify in code
  whether any bridge path re-dispatches automatically before writing code —
  the steering rule is the deliverable either way; a code guard is needed only
  if such a path exists.

---

## #499 — pin or self-skip the engine-mismatch failure

**AC (brief)**: the pre-existing `focus_inherited_descendant_test.dart` failure
caused by the sandbox engine discrepancy must be resolved — either a committed
engine pin or a named self-skip documented in AGENTS.md — so the clean base is
green in both environments.

**Facts**
- Failing file: `app/test/ui/focus_inherited_descendant_test.dart` (issue #429;
  nine `testWidgets`, named R1–R8 + P1/P2). **The exact failing case name is not
  recorded in any doc** — the implementer must run the file under the mismatched
  engine to identify it (docs only say "1 pre-existing failure").
- Engine versions on record: host Flutter 3.50.0 (engine
  `bf601093ad255aaf5c6d0fc5c4f9acfa60943b2a`, Dart 3.14.0); CI pinned 3.50.1 —
  `.github/workflows/ci.yml:19,40,67,92` and `.github/workflows/release.yml:111,156`;
  orb sandbox `ARG FLUTTER_VERSION=3.50.1` in `orb_embedded.dart:79` (also
  enforced at :165, :257); the docs record the *observed* sandbox engine as
  3.47.8 — "3.47.8 sandbox engine discrepancy — CI 3.50.1 authoritative":
  `docs/execution/bridge-root-p8b-dag-audit.md:192` and
  `docs/execution/t468-structured-view-handoff.md:6`.
- **No committed engine-pin file exists**, and there is no existing
  `kEngineRevision` / `Platform.version` usage in `lib/` or `test/` — the
  implementer picks the seam: in-process `kEngineRevision` (dart:ui) vs parsing
  `flutter --version` (process call; heavier, needs a flutter binary on PATH).
- Self-skip conventions to copy: root = `_runningAsRoot()` in
  `linux_fs_service_test.dart:51` (:108, :168); env-leak = the
  `orb_entrypoint_test.dart` pattern; seam = the `findHostDocker()` /
  service-descriptor checks listed in Shared facts. `markTestSkipped` does not
  abort → `return;` is mandatory.
- The AGENTS.md skip list (root bullets + non-root bullet, :25-31) gains a new
  bullet naming the engine-mismatch reason.

**Traps / ambiguities**
- The failing case is unnamed in every doc — identify it empirically before
  writing the guard; a guard on the wrong case will "fix" nothing.
- A naive "skip unless engine == 3.50.1" would also skip on the **host**
  (3.50.0) — decide deliberately what to compare (full engine revision vs
  major.minor) and pin both sides, or the skip inverts.
- Pinning vs skipping is a fork in the AC — if pinning is chosen, the pin file
  itself is a deliverable, and a steering test should pin the pin (the
  `test/steering/` pattern).
- `Platform.version` reports the Dart VM, not the engine — the right in-process
  seam for the engine is `kEngineRevision`.

---

## #500 — glossary + ADR vocabulary for the two halves

**AC (brief)**: `GLOSSARY.md` must gain the missing vocabulary entries
(repository, service, contract, core, two halves, one boundary/HTTP boundary,
domain), consistent with ADR-0010/0011; `docs/agents/domain.md` already makes
the glossary the vocabulary authority, and the AGENTS.md pointer must be added.

**Facts**
- `GLOSSARY.md` (111 lines) current sections: The bridge (Bridge, Server/Client
  mode, Tunnel, App-owned files, Assisted setup, App-driven login); Sessions
  (Session, Active, Turn, Permission); Orbs (Orb, Orb session, Stop, Wake, Move,
  Seed, Broken orb); Views (Structured view); The AFK agent (AFK agent, AFK run,
  Ready gate, Arm, AFK settings). Missing: repository, service, contract, core,
  two halves, one boundary/HTTP boundary, domain.
- `docs/adr/0010-v1-0-0-domain-architecture.md` (45 lines): the two halves + one
  boundary + unified vocabulary + roots/cores are defined in the `## Decision`
  bullets; the no-monolith sentence is in `## Consequences`; the re-baseline is
  in `## Amendment (post-#491 review)`.
- `docs/adr/0011-riverpod-client-half.md` (34 lines): `## Decision` first bullet
  = Riverpod is client-half-only.
- `docs/agents/domain.md` already names GLOSSARY.md as the vocabulary authority.
- AGENTS.md pointer: a new `###` under `## Agent skills` (matching the existing
  three `###` entries, :5-15) or a new top-level section.

**Traps / ambiguities**
- Glossary entries must agree with the ADR wording — ADRs are the definition
  source; drift between the two is the failure mode this ticket exists to
  prevent.
- "core" is overloaded: client `lib/core` vs bridge `lib/bridge/core` — the
  entry must disambiguate or the glossary encodes a lie.
- The two-halves entry must state the boundary precisely (HTTP routes +
  contracts), not just "the bridge and the client".

---

## #501 — import-direction guard: client half must not import the bridge half

**AC (brief)**: a structural test must enforce that the client half does not
import the bridge half (the boundary is HTTP routes + contracts); it must pass
on the clean base and fail on a violation.

**The current graph (why a naive guard fails)** — 10 relative imports across 9
client files (verified by grep this session; zero
`package:opencodebridge/bridge/` URIs from outside `lib/bridge/`):
- `lib/afk/model/repo_identity.dart:22` → `bridge/core/opencode/opencode_service.dart`
  (for `OpencodeProject`)
- `lib/core/app/app.dart:12` → `bridge/bridge_server.dart` (composition root)
- `lib/core/app/app.dart:13` → `bridge/core/http/health_http.dart`
- `lib/docker/presentation/container_detail.dart:5` → `bridge/events/bridge_event.dart`
- `lib/docker/presentation/docker_tab.dart:8` → `bridge/events/bridge_event.dart`
- `lib/orbs/presentation/orbs_tab.dart:8` → `bridge/events/bridge_event.dart`
- `lib/sessions/presentation/home_list_state.dart:1` → `bridge/events/bridge_event.dart`
- `lib/sessions/presentation/structured/live_session.dart:67` → `bridge/events/bridge_event.dart`
- `lib/sound/session_sound.dart:7` → `bridge/events/bridge_event.dart`
- `lib/notify/model/firebase_service_account.dart:4` → `bridge/core/host_paths.dart`
  (uses `homeDirectory()`)

Consequences: a guard that fails on **any** client→bridge import fails on the
clean base; a guard matching only `package:opencodebridge/bridge/` URIs passes
**vacuously**. The guard must **resolve relative imports** to their target path.

Bridge inter-domain edges that must stay legal (all contract/core/shared-model):
`sessions_repository_contract.dart:42`, `docker_repository_contract.dart:140`,
`notify_service_contract.dart:49`, `orb_move_contract.dart:27`,
`turn_tracker_contract.dart:26`, `afk_spawn_gate.dart:40`,
`orb_upstream_source.dart`, `event_publisher.dart:21`.

**Patterns to follow**
- Route-shape test model: `test/bridge/core/http/router_test.dart` — group
  "BridgeServer route table" :222, "the table has a pinned shape…" :279 with
  `table.entries.length, 51` at :285 (single no-method catch-all last).
- Structural-test precedents: `test/steering/*.dart` and
  `test/bridge/orb/orb_upstream_contract.dart`.
- Sketch (facts only): walk `app/lib/**/*.dart` outside `lib/bridge/`, parse
  import directives, resolve both `package:opencodebridge/...` URIs and
  relative paths against the importing file, and fail on any target inside
  `lib/bridge/**` — with an explicit allowlist for the 10 edges above (or a
  narrower set once the composition-root question is decided).

**Traps / ambiguities**
- The `app.dart` composition-root imports are the architectural gray zone — the
  root is allowed to wire the bridge; decide whether the root is exempt, because
  today it imports the bridge half directly.
- `host_paths.dart` and `bridge_event.dart` are bridge-core shared models — the
  guard may allow client→bridge shared-model/contract files while forbidding
  services/HTTP; the AC must state which.
- The vacuous-guard trap is the heart of the ticket: any solution that keys on
  URI prefix alone is green today and green after a violation via a relative
  import.
- Generated `*.g.dart` files contain their own imports — walk them or exclude
  them deliberately.

---

## #502 — size ceiling / decomposition audit

**AC (brief)**: no source file should be a several-thousand-line monolith; the
bridge root should be a few hundred lines and large client views should
decompose inside their own domain; establish an auditable ceiling (threshold +
allowlist) and a test or doc that enforces it.

**Top sizes (lines, `app/lib`)**
- 3747 `bridge/orb/orb_service.dart`
- 1909 `bridge/orb/orb_task_service.dart`
- 1459 `bridge/core/opencode/opencode_http_service.dart`
- 1417 `bridge/sessions/sessions_http.dart`
- 1297 `bridge/bridge_server.dart`
- 1043 `settings/settings_tab.dart`
- 991 `bridge/afk/afk_run_service.dart`
- 842 `sessions/presentation/sessions_providers.dart`
- 839 `sessions/presentation/sessions_tab.dart`
- 807 `bridge/orb/http/orb_http.dart`
- 772 `sessions/presentation/prompt_bar.dart`
- 758 `bridge/orb/orb_embedded.dart`
- 736 `bridge/sessions/sessions_repository.dart`
- 703 `sessions/presentation/structured/live_session.dart`
- 666 `sessions/model/message.dart`
- Generated: 13 `*.g.dart` (Riverpod codegen; `riverpod_annotation ^4.0.8`,
  `build_runner ^2.17.1` in pubspec) — exclude from the ceiling.

**Documented re-baseline (bridge root only)**
- ADR-0010 `## Consequences`: "No source file is a several-thousand-line
  monolith: the bridge root goes to a few hundred lines, and a large client view
  decomposes inside its own domain."
- Re-baseline record: `docs/execution/bridge-root-p8b-dag-audit.md:170-189`;
  `bridge_server.dart:70-71` comment references it.
- **No threshold or allowlist is defined anywhere** — the implementer must
  choose one (e.g. a 1000-line ceiling plus an allowlist of the not-yet-
  decomposed files, or a staged per-file plan).

**Verification notes**
- No `dart_test.yaml` — a new structural test (e.g.
  `test/steering/file_size_ceiling_test.dart`) runs under the standard suite;
  only `--exclude-tags docker` is excluded.

**Traps / ambiguities**
- `orb_service.dart` (3747) is the outlier — a ceiling that does not flag it
  (or stage it) misses the point of the ticket.
- The `bridge_server.dart` re-baseline (1297 → "a few hundred") is already
  documented as a *target* — a naive ceiling test on today's base fails; the
  allowlist must carry it until the decomposition lands.
- The 13 `*.g.dart` files are generated — include them and the ceiling is
  meaningless; exclude by extension, not by allowlist.
- The "large client view" half of the sentence targets the client views
  (`settings_tab` / `sessions_tab` / `prompt_bar` / `live_session`) — do not
  conflate the two halves in the plan.
