# Orbs — consolidated feature spec

**Status**: locked. This is the hand-off spec of the Orbs feature for the implementation effort — its entry point. *Historical spec, extended by later work*: the orb system has since grown the per-orb session list and detail view (#722/#728), bridge-injected orb notifications and host-injected "Host" labels (#754/#756, #761/#762), spawn atomicity (#758), stop-import and `moveSessionToOrb` export (#792/#794), spawn reliability (#798/#800), and the orb→orb dispatch ban (#819 — the in-orb surface is host-contact only; §8.2/§8.4 updated, ADR-0007 reversed) — for current truth, read [`GLOSSARY.md`](../GLOSSARY.md) (the Orb terms) and the orb code (`app/lib/bridge/orb/`, `app/lib/orbs/`).
**Source**: wayfinder map [#76 Orbs — spec: opencode agents coding in Docker sandboxes](https://github.com/NetAuraTech/OpenCodeBridge/issues/76). Every section cites the ticket that decided it (GitHub issue numbers). The tickets' resolution comments hold the full deliberation; this document is the consolidated, normative view.

**Domain**: Flutter app OpenCodeBridge; the **bridge** (server mode) is the single API of the app. The orb host is the machine running the bridge — local Docker, Windows and Linux (no WSL). Vocabulary: [`GLOSSARY.md`](../GLOSSARY.md) (Orb, Orb session, Stop, Wake, Move, Seed, Broken orb, Session, Project, Bridge, Server mode).

## 0. Standing invariants

1. **The bridge is the sole orchestrator of orb services.** The app talks only to the bridge (ADR-0001 position, extended to orbs). Users and agents never talk to an orb's service directly. The bridge shells out to the `docker` CLI, as it already does for compose actions.
2. **A session lives on exactly one service at a time** (the host's shared service, or one orb's). Moves preserve the session id and delete at the source after a successful import — no duplicates, ever.
3. **The host is authoritative** for `.env*` files and for opencode config+auth: copied into the orb on **every** start. Agent edits inside the orb never survive a wake.
4. **The remote is always the mirror of the orb branch**: a post-commit hook pushes after every commit.
5. **Orb state lives in Docker labels only** — no registry file. A second state store would drift from Docker's real state.
6. **Nothing is committed to the project repo** as preparation: the base image, boot scripts, and agent tools all live in global, app-owned locations.

## 1. Orb model

### 1.1 What an orb is

An **Orb** is a Docker container running its own opencode service (`opencode serve`) on a dedicated clone of one project, the clone living in a Docker volume. An orb is the project's **long-lived sandboxed workspace** ([#76](https://github.com/NetAuraTech/OpenCodeBridge/issues/76)).

Why its own opencode per orb (not the host's shared service): a sandbox means the agent's tools run where the agent process runs — the host's opencode cannot code inside a container without its shells running on the host. Hence `opencode serve` per orb; only the host's opencode config/auth are shared (copied in, zero setup), never the process.

### 1.2 Artifacts per orb

| Artifact | Naming | Notes |
|---|---|---|
| Container | carries the `ocb.*` labels (§2.1) | **Disposable**: workspace + history live in the volumes, so the container is recreated freely (image update, §2.8) |
| Workspace volume | named volume, labeled `ocb.*` | holds the clone, `.env*`, dependencies |
| Data volume | `orb-<id>-data` (labeled) | service state (postgres/redis/…); **not mounted into the workspace** — the agent reaches services by port only |
| State dir | `~/.config/opencodebridge/orbs/<id>/` → bind-mounted to the container's XDG data/state | the in-flight `opencode.db` survives container recreation ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)) |
| Branch | the orb's branch on the remote (§3.1) — the branch the task named, else the internal `orb/<id>` default | one per orb; the PR's head (§3) |

`<id>` is a short generated token (label `ocb.id`) — the technical identifier of the volumes, the state dir, and the labels, and the fallback value of the orb's branch when the task names none. The user-facing handle is `ocb.name`.

### 1.3 Orb ↔ sessions

- An **orb session** is a session hosted on the orb's opencode service, as opposed to a session on the host's shared service. Subagent/child sessions of an orb session are part of it and move with it.
- Live orb sessions carry an **optional `orb` field** on the shared `Session` contract (absent on host sessions, including moved ones — §7.2).
- **Stop** moves an orb's sessions to the host as **plain host sessions** (no provenance badge; the PR is the story of the work) ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)).
- A woken orb has no old sessions after a **clean** stop (they live on the host); its workspace and branch are untouched. After a **crash**, the bridge auto-wakes the orb and it resumes with its in-orb sessions ([#90](https://github.com/NetAuraTech/OpenCodeBridge/issues/90)).
- "New session in orb" = the existing new-session flow targeted at the orb's workspace ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)).

### 1.4 Cardinality — several orbs per project

"Project" = the checkout the bridge knows, not the git repo: two checkouts of the same repo = two projects = two orbs possible. The **name is the handle, unique within the project**; creating with an already-taken name is refused (UI wizard and agent alike) ([#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84)).

Creation only happens where the project is known: the **UI wizard** (project + name) or **`orb_spawn` from a session** (the session knows its project — §8). Nested orbs (an agent inside an orb spawning more orbs) are allowed and are plain orbs — flat siblings, no special type, no cascade ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87), ADR-0007).

## 2. Lifecycle

### 2.1 State — Docker labels only, no registry file

The container **and** both volumes carry the labels ([#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84), extended by [#90](https://github.com/NetAuraTech/OpenCodeBridge/issues/90)):

| Label | Meaning |
|---|---|
| `ocb.orb=true` | marks the object as an orb artifact |
| `ocb.id` | short generated token — technical identifier |
| `ocb.name` | user-facing handle, **unique within the project** |
| `ocb.project` | project identifier as the bridge knows it |
| `ocb.branch` | the orb's branch (§3.1) — the branch the task named, else the internal `orb/<id>` default |
| `ocb.created` | creation timestamp |
| `ocb.stopped` | clean-stop marker: set at the **end** of the stop path (after `docker stop`), removed on Wake |

No port label (the host port is ephemeral, §2.9). No registry file: the bridge is the OS and container + volumes are the primary artifacts.

### 2.2 Reconstruction at bridge startup

Enumerate labeled containers (`docker ps -a`, running + stopped) **plus** labeled volumes; compose the orb list ([#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84)). For each running orb: URL = ephemeral host port from `docker inspect`, password = last `server password` line of the orb's `docker logs` (§7.1).

- **Orphan** (labeled volume without container) → surfaced in the Orbs tab for **explicit** cleanup — never auto-deleted.
- **Broken orb** (container present, its workspace volume or state dir missing) → surfaced as **broken** (state named after the missing part), deletable, **never silently repaired** (§2.11).

### 2.3 Creation

Creation is refused up front with a clear message when: the name is taken in the project; the project has **no remote** or a **non-GitHub remote** (the push channel is gh-backed, §3) ([#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80), [#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84)).

Sequence (bridge-side, all steps bridge-owned):

1. Ensure the image exists (§5: compute expected tag `orb:<hash>`; missing → auto-`docker build`, logs streamed as events).
2. Create the workspace volume, the data volume `orb-<id>-data`, the state dir, and all labels.
3. Inject the host checkout's `.env*` into the workspace volume (always before start, §6.1).
4. Copy the host's opencode config+auth to the container-local config dir, including the bridge's URL for `host.docker.internal` (§6.2).
5. `docker run` with: `-p 127.0.0.1:0:<in-container-port>` (ephemeral host port, §2.9), `--add-host=host.docker.internal:<host IP>` (§8.5), the read-only `~/.ssh/` and `~/.config/gh/` mounts (§4), and the state-dir bind mount.
6. The container's first start runs the entrypoint's first-start path: clone, hook, installers (§6.3). Boot is health-gated (§6.5).
7. Read back the ephemeral host port (`docker inspect`) and the password (last `server password` log line) — the per-orb service descriptor (§7.1).

Clone source: the project's default branch, **or** a seed — the branch tip of another orb of the same project, read from the remote ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87), §3.3). The clone is **non-empty-dir-tolerant** because the injected `.env*` already occupy the workspace volume (§6.1).

### 2.4 Wake

Wake = re-run the full start path on the same container/volumes/state: `.env*` re-injection + config/auth re-copy (§6, host-authoritative), entrypoint (services + health gate; the first-start path is skipped — the clone exists), ephemeral port re-read, password re-read, session re-attach ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83), [#90](https://github.com/NetAuraTech/OpenCodeBridge/issues/90)). Remove the `ocb.stopped` marker. Wake is **lossless by construction** (nothing to lose: after a clean stop the orb holds no sessions; after a crash it holds its own, re-attached).

### 2.5 Stop — move to host (the single trigger)

**Stop is the single trigger for every orb death path** — manual stop, merged-PR end of life (§3.2), automated stop (§2.10). All of them run the same sequence ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83), ADR-0006). It is **unguarded** (lossless — the guard exists only on delete, §2.7):

1. **Export all** sessions — top-level plus child/subagent sessions, one by one: `OPENCODE_PASSWORD=<pw> opencode session export <id> --server http://127.0.0.1:<orb-port>` → JSON `{ info: { id, projectID, …, location: { directory } }, messages: […] }`. The stdout may carry banner/log noise or the document wrapped as a JSON string (stripped/unwrapped, [#137](https://github.com/NetAuraTech/OpenCodeBridge/issues/137)), and it may carry a **JSON array of documents** instead of one object ([#144](https://github.com/NetAuraTech/OpenCodeBridge/issues/144)): every object element is a session to move (a single-element array is the bare document). A payload with no readable document refuses the stop with the payload excerpt, before `docker stop`.
2. **Import each to the host**: `opencode session import <file> --directory <host-checkout>` (connects to the host background service); **the same session id is preserved**; an id collision returns 409, handled gracefully → the operation is **idempotent**.
3. **Delete each session from the orb** — only after its import succeeded.
4. **`docker stop` last**, then set `ocb.stopped`.

Semantics:

- **Move = delete at the source after successful import** — a session lives in exactly one place; no duplicates on wake.
- **In-flight sessions are moved too**: the partial turn is preserved as history; continuation = a new turn from the host, on the host checkout.
- **Import target = the host checkout of that repo** — forced by the facts: the orb workspace is a Docker volume with no host path, so re-projecting onto the in-container path would create a phantom project. The session lands in the host project group.
- The host service becomes the **single archive of all orb history**.

### 2.6 Session move — the generic, service-agnostic primitive

`move(session, source, target, directory)` = export (source) → import (target, `--directory`) → delete (source). Works in both directions (verified end-to-end on opencode v2.1.4); same no-duplicate rule; import idempotent (409); source deleted only after import succeeds. One constraint: **the target service must be running** (import needs a live URL + password; `--directory` = the workspace path as seen from inside the target).

Uses:

- **Stop** (§2.5): orb → host, every session.
- **Host → orb move** (app action): goes **entirely through the bridge** — one action: the bridge guarantees the target orb is up (wake it if the record exists, otherwise create it, §2.3), then moves. Users never talk to an orb service directly.

### 2.7 Deletion — protected

**Guard**: deletion is **refused** when the tree is dirty — `git status --porcelain` non-empty (untracked included, ignored excluded) — **or** when commits not on any remote exist (unpushed — rare under the post-commit hook, real on push failure) ([#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84)).

"Safe" = clean tree + everything pushed to the orb's branch (§3.1 — the branch the task named, else the `orb/<id>` default) (work safe on GitHub, PR open or not). Explicit **force** overrides: a UI action for humans, `force: true` for agents ([#79](https://github.com/NetAuraTech/OpenCodeBridge/issues/79)) — the "discard the prototype without committing" case is the intended use of force, not an error case. The automated path **never** uses force (§2.10).

Delete = removal of the container + the workspace volume + the data volume + the state dir `~/.config/opencodebridge/orbs/<id>/` (nothing to release port-wise — the port is ephemeral). **Accepted consequence**: deletion wipes the service data volumes — the guard protects git work, not database content; the DBs are disposable dev state by design ([#89](https://github.com/NetAuraTech/OpenCodeBridge/issues/89)).

### 2.8 Image update — per orb, opt-in

Existing orbs keep their image until the human acts — nothing changes underneath a running workspace, and migration is never automatic ([#846](https://github.com/NetAuraTech/OpenCodeBridge/issues/846), story 30). An explicit per-orb **"update"** action = recreate the container on the same volume (workspace preserved — the code lives in the volume; the container is disposable, §1.2). Never forced, no auto-migration on wake: the user picks the moment ([#81](https://github.com/NetAuraTech/OpenCodeBridge/issues/81)). Only a running or a stopped orb is updatable — `preparing`, `broken:*`, a missing state dir refuse (`notUpdatable`); a running orb updates only while it is not busy (§2.10.1: no active session, no pending permission), the busy refusal (`updateBusy`) landing before anything is built or touched. The recreate carries the container's `ORB_*` env forward (the repo and the commit identity it committed under, §3.1) and re-injects the host-authoritative rw layer wake-style (§6): a stopped orb is recreated (created, not started) and stays stopped; a running orb comes back running, with a fresh boot and a fresh ephemeral port (§2.9).

**Update follows the orb's own provenance, never the project default** ([#876](https://github.com/NetAuraTech/OpenCodeBridge/issues/876), [#846](https://github.com/NetAuraTech/OpenCodeBridge/issues/846) story 28): the recreate lands on the image the create recorded — the `ocb.image` label (one of §2.1's `ocb.*` labels, stamped at create — issues [#853](https://github.com/NetAuraTech/OpenCodeBridge/issues/853)/[#856](https://github.com/NetAuraTech/OpenCodeBridge/issues/856)) — read while the container still exists, **as-is**: nothing is rebuilt, nothing re-ensured. The label rides forward onto the recreated container — the provenance survives the update — and the project's image default is never consulted (it is a creation-only fact, [#856](https://github.com/NetAuraTech/OpenCodeBridge/issues/856)): a preset-built orb never silently switches presets, whatever the project default says — the coherence rule the #829↔#826 reconciliation holds ([#829](https://github.com/NetAuraTech/OpenCodeBridge/issues/829) decision 5, [#826](https://github.com/NetAuraTech/OpenCodeBridge/issues/826) amendment). Wake keeps the recorded image the same way — never recreate, never re-image (§2.4; [#846](https://github.com/NetAuraTech/OpenCodeBridge/issues/846) story 21).

**A legacy orb's update is the manual migration path** ([#846](https://github.com/NetAuraTech/OpenCodeBridge/issues/846) story 29; [#877](https://github.com/NetAuraTech/OpenCodeBridge/issues/877); [#829](https://github.com/NetAuraTech/OpenCodeBridge/issues/829) Q11 — the human's own direct, explicit choice, human-confirmed; the [#826](https://github.com/NetAuraTech/OpenCodeBridge/issues/826) amendment): a **legacy** orb carries no `ocb.image` label — it sits on the retired all-in-one image, which the app never builds again ([#881](https://github.com/NetAuraTech/OpenCodeBridge/issues/881), [#846](https://github.com/NetAuraTech/OpenCodeBridge/issues/846) story 31). Its update migrates onto the project's configured image default when one is set: the default's preset image is ensured through the two-tier chain (§5 — base tier first, then the preset, build-if-missing), the recreate lands on it, and `ocb.image` is stamped — the orb is no longer legacy. With no default configured, the recreate lands on the container's own image read as-is — never rebuilt, never replaced; the recreate stays legacy (no stamp); an unreadable image reference is the named `orb_image_unreadable` refusal, which settles nothing — the orb keeps its image until the fact reads again. A default naming a deleted preset refuses with the family's named `preset_not_found`, never a silent fallback. This supersedes #826's delegated "no in-app migration" on this one edge — #826's Q2 was delegated by the human (the #826 orb chose "no migration" on the human's behalf), #829 Q11 is the human's direct choice on the same edge, and the durable reconciliation record lives on #829; the map lock — **no automatic migration**, migration is a human decision — still holds: update is explicit, never automatic, and per-orb (updating one legacy orb never touches another orb of the same project).

**A deleted preset refuses the update** ([#878](https://github.com/NetAuraTech/OpenCodeBridge/issues/878)): an orb whose own referenced preset was deleted ([#864](https://github.com/NetAuraTech/OpenCodeBridge/issues/864)) keeps its image — running or stopped, untouched — and its update refuses with the family's named `preset_not_found`: the descriptor is gone, there is nothing to update onto, until the human acts (re-creating the preset with the same name and content restores the match — the tag derives from content, [#826](https://github.com/NetAuraTech/OpenCodeBridge/issues/826) Q7). A tag naming no preset — the reserved base vocabulary ([#849](https://github.com/NetAuraTech/OpenCodeBridge/issues/849)) — carries nothing to resolve: the recorded tag stands as-is; the check never refuses what it cannot resolve.

### 2.9 Ports — ephemeral, no allocation logic

`-p 127.0.0.1:0:<in-container-port>`; the host port is read from `docker inspect` at **every** start. No range, no pin, no allocation logic. The **in-container** port stays fixed — a single constant shared by the entrypoint (`opencode serve --port`) and the bridge (the `-p` mapping); it supersedes the "pinned host port" wording in [#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83) ([#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84)). The per-orb opencode API itself stands: the agent's tools run where the server process runs — the host's opencode cannot code inside the container; only the config/auth are shared.

### 2.10 Automated lifecycle — idle stop, TTL, cleanup

Automation lives in the **bridge**: a periodic lifecycle pass (~1 min, over all orbs) is the single actor. No new state: the idle clock is in bridge memory (reset on bridge restart — harmless, stop is lossless); the "stopped" clock is the container's last exit, read from `docker inspect`. Bridge down = no automation (already accepted by construction) ([#89](https://github.com/NetAuraTech/OpenCodeBridge/issues/89)).

1. **Idle & auto-stop.** An orb is **busy** if it has any **active** session **or any pending permission** — a pending approve/deny is a mid-turn state, the most fragile thing to carry in a move, so it keeps the orb alive. **Idle** = no busy session for **60 minutes** — a **fixed constant, no knob**. **Auto-stop is exactly the shared stop path** (§2.5): all sessions, in-flight included, move to the host; unguarded by construction.
2. **Stopped-TTL & cleanup.** A stopped orb becomes an auto-delete candidate after **24 h** stopped (clock = the container's last exit). The deletion guard (§2.7) is **re-evaluated on every pass**: a blocked orb is **kept, never forced** — the automated path never uses force; explicit force stays human/agent-only. Guard-blocked orbs are **surfaced**: the card (§9) gains a **"cleanup pending"** state with the reason (uncommitted / unpushed work), so a "blocked forever" orb is a visible state, not a silent leak.
3. **Merged-PR signal.** A merged PR does **not** stop the orb unconditionally — it must never yank a live conversation (an active session or a pending permission keeps the orb alive). The merged state only **bypasses the 24 h stopped-TTL**: the orb stops on the normal idle rule, and the pass following its stop deletes it if the guard passes. End-of-life at merge (§3.2) is preserved: a merged orb dies ~60 min after its last turn, without waiting the 24 h window.
4. **Orphaned variants.** No special auto-reaping, no auto-force: a losing seeded variant (PR closed unmerged, branch deleted) is reaped by the **parent agent** using its existing `force` permission on its spawn tree ([#79](https://github.com/NetAuraTech/OpenCodeBridge/issues/79)). Leak backstop: once the branch is gone from the remote, the orphan's commits read as "unpushed" to the guard, so a leaked orphan stays stopped with the "cleanup pending" badge and waits for a human force from the UI.
5. **User control — none today, architected for.** The thresholds (60 min, 24 h) are **named single-source constants** in the bridge (a knob = config field + UI, zero logic change), and the lifecycle pass consults **one per-orb exemption point** ("is this orb exempt from auto-cleanup?" — always no today). A future pin = answering that point yes, stored as a Docker label (§2.1 state, no registry file).

### 2.11 Recovery after crash / host reboot

**The bridge owns every start — no Docker restart policy** ([#90](https://github.com/NetAuraTech/OpenCodeBridge/issues/90)). At bridge startup, after the orb enumeration (§2.2), for every stopped orb:

- **Clean-stop label present** (`ocb.stopped`) → left stopped. The move already ran; no in-orb sessions.
- **Label absent** → the orb was running at crash/reboot time → the bridge **auto-wakes** it through the full start path (§6 injections, entrypoint, health gate). Its **in-orb sessions stay in the orb** (re-attach on the last `server password` log line) — faithful "the reboot never happened": no move at recovery, because a move would re-home the sessions to the host checkout without the user stopping the orb. A mid-turn session = partial turn preserved, continuable as a new turn. Boot failure of an auto-wake = the existing boot-failure states.

**Startup reconciliation**: the bridge already fetches every live session list at startup (home list). For each session id present on **both** the host and an orb, it **deletes the in-orb copy** (host canonical; import is 409-idempotent). This completes a stop interrupted by the crash (every session ends up exactly once, no direction recorded) and reverts a host→orb move interrupted by the crash (the session stays on the host; the user re-issues the move).

**Documented edges**: a manual `docker stop` outside the app leaves no label → the bridge wakes the orb at its next startup (the container belongs to the bridge); a manual `docker start` → the bridge simply attaches.

**Bottom line**: crash recovery needs **nothing beyond re-attach + move** — in-flight sessions need no special case.

## 3. Work retrieval

### 3.1 Branch model & commit convention

- **The one branch contract** ([#353](https://github.com/NetAuraTech/OpenCodeBridge/issues/353)): an orb's git state lives on **one branch**, and **that branch is what is pushed and reported**. The branch is **named by the task** — `orb_spawn`'s `branch` argument carries it through spawn → create → the `ocb.branch` label → the entrypoint's `ORB_BRANCH` env → the post-commit hook's push refspec → the completion report. When no branch is named the bridge passes its internal default, `orb/<orb-id>` (one per orb, long-lived across the orb's life, **multiple tasks per orb**); `orb/<id>` is then merely a fallback value — it is **never** the reported artifact on its own, and the `orb/<id>` scheme as a *second, separately-pushed* branch is retired. No per-task branches beyond the one the task names ([#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80)).
- **Identity**: the project checkout's git identity (repo-local first, global fallback — the same way `git commit` resolves it in the repo), captured into the container-local gitconfig the entrypoint synthesizes (§4).
- **When to push**: a `post-commit` hook in the orb's clone pushes `HEAD` to **the orb's branch** (the branch the task named, else the `orb/<id>` default) **after every commit** — the remote is always the mirror of the branch; the agent just commits. The hook's target is the entrypoint's `ORB_BRANCH` env (`refs/heads/$ORB_BRANCH`), falling back to `orb/<id>` in the script ([#353](https://github.com/NetAuraTech/OpenCodeBridge/issues/353)). (Hook installation belongs to boot preparation, §6.3.) A failed push must not leave the orb looking healthy ([#120](https://github.com/NetAuraTech/OpenCodeBridge/issues/120)): the hook reports the failure in its output (git streams it to the committing agent; git ignores a post-commit hook's exit code) and writes a `push-failed` marker on the state mount, which the orb list composes as the row's `pushFailing` flag (the card shows "push to the remote is failing" — seed, the PR flow, and the guard's pushed side all silently ride on that push). A successful push clears the marker; so does a start that re-staged the gh credentials (§4 — the verdict is no longer known, the next push proves it).

### 3.2 The PR is the return channel

- The branch accumulates commits/pushes continuously from the first task.
- The **orb's agent opens the PR only once the work is done** — "done" is per task, and the work can span several tasks. On the task that completes the work, the agent runs `gh pr create` (head = **the orb's branch**, §3.1 — the branch the task named, else the `orb/<id>` default; **base = the branch the clone started from** — the remote's default branch for a fresh clone, or the seed parent's branch for a seeded one, §3.3) with the mounted gh auth; the task result includes the PR URL ([#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80), [#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87)).
- **One PR per orb**: later tasks push to the same branch, updating the same PR (never a second PR).
- **The agent never merges its own PR**; merging is human, the `implement-pr` rule applied as-is.
- **Post-merge semantics**: merging the PR = the work is done = the orb is at end of life (deletable — the deletion guard is satisfied; the automated path then applies, §2.10.3). **Safety net** if an orb outlives its work: **at the start of every task**, if the branch tip is an ancestor of the remote default (fully merged), the workspace resets to the new default; otherwise the task continues on the branch.

### 3.3 Seed — cloning from another orb

Creation gains an optional **`seed`** (orb name), agent-facing (`orb_spawn` argument; no UI field) ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87), ADR-0007):

- omitted → fresh clone of the project's default branch (unchanged);
- present → the new clone starts from the seed's **branch tip** (committed state of the parent's branch — the branch its task named, or its `orb/<id>` default, §3.1 — read **from the remote** — the branch is always pushed, so the parent may be stopped); the new orb's own branch (§3.1) is based on that tip;
- the seed is **git state only** — the uncommitted working tree is never in it (the durable state is the branch tip; an agent needing the exact current state commits first — the post-commit push flow). A parent whose branch was never pushed cannot be seeded (its state is the default branch anyway) → refused;
- the seed is **git state only**: the new orb's services start **empty** (clean base + its own migrations); copying the parent's data volume is an escape hatch, not spec;
- the new orb gets the full boot preparation (§6) — only the clone source differs.

**PR base** for a seeded orb: the PR targets the branch the clone started from — it stacks on the parent's branch (the child's branch → the parent's branch, each per §3.1). A winning variant merges into the parent; a losing one is force-deleted (the intended discard case of [#79](https://github.com/NetAuraTech/OpenCodeBridge/issues/79)) and, like any force-deleted orb, leaves its pushed branch on the remote (orphan-branch cleanup is owned by the automated lifecycle, §2.10.4).

### 3.4 `docker cp` export — the WIP escape hatch

Export = **tar.gz of the whole workspace** (untracked files included, `.git` included), placed **next to the project's local clone** on the host (the bridge knows the path from the session's project), deterministic timestamped name. Lossless: the user extracts and resumes exactly where the agent stopped ([#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80)).

Trigger: human (app action — §9) or agent (scoped to its spawn tree, §8.4).

## 4. git/gh authentication inside the orb

Mount the host's auth **surface**, never a specific key file ([#77](https://github.com/NetAuraTech/OpenCodeBridge/issues/77), locked in [#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80)):

- **Mounts** (whole directories, **read-only**): `~/.ssh/` + `~/.config/gh/`.
- The **orb entrypoint synthesizes a container-local gitconfig**: the project checkout's commit identity (repo-local first, global fallback — `user.name`/`user.email` resolved at the checkout) + the git credential helper pointing at the container-local `gh` (in the base image).
- **Staged gh credentials** ([#120](https://github.com/NetAuraTech/OpenCodeBridge/issues/120)): on a host where gh keeps its token in the Secret-Service keyring, the mounted `~/.config/gh/` carries only `hosts.yml` — no token — and every https push/`gh` call in the orb dies. The bridge (which CAN read the keyring) probes the host gh at every create/wake/update; with an active github.com login it stages a **container-local gh config** carrying the host token on the state-dir mount, and the entrypoint points `GH_CONFIG_DIR` at it when it exists (exported for the whole boot, so opencode — the push hook, the agent's `gh pr create` — inherits it). Host-authoritative like §6.2 (re-staged every start; a rotated token replaces the old); no token on the host → nothing staged, the mount stays the surface. The staged file is a bridge-injected secret: mode 600, rides the state dir, deleted with the orb — the §4 surface stays the mount, the app never sees the value (ADR-0001).
- **The token is the verified login's** ([#145](https://github.com/NetAuraTech/OpenCodeBridge/issues/145)): the read is scoped to the active login `gh auth status` just verified (`gh auth token --user <login>`), never the bare `(default)` account — on a multi-credential host those need not be the same login.
- **Boot validation** ([#145](https://github.com/NetAuraTech/OpenCodeBridge/issues/145)): a staged file merely existing is not proof the container's gh can reach GitHub. After the boot wait (create, wake, and the update's re-create) the bridge makes **one authenticated call inside the orb** with the config the agent will use — `docker exec -e GH_CONFIG_DIR=/root/.local/gh … gh api user --jq .login`. `-e` is explicit: `docker exec` is not a child of the entrypoint, so it never inherits the entrypoint's export, and an unpassed exec reads the tokenless mount and fails for every keyring host. `gh auth token` is deliberately **not** the check — it reads config locally and never asks GitHub, so a revoked token still passes it. On refusal the bridge writes the orb state dir's `gh-auth-failed` marker (~ #120's `push-failed`: read host-side, so the list probes no container, §2.2/§2.9) carrying the cause, which the card shows; a passing check clears it. The check **never fails the boot** — a credential-less orb is a degraded orb, and an ssh remote still pushes (the §6.7 rule for a credential sync).
- **Mid-run re-stage on `push-failed`** ([#167](https://github.com/NetAuraTech/OpenCodeBridge/issues/167)): boot validation runs once, at the start — a long-lived orb whose token then rotates, is revoked, or app-OAuth-expires pushes in 401 with no signal (nothing re-probes the container between lists, §2.2/§2.9). The lifecycle pass (§2.10) closes that hole: for every **running** orb whose `push-failed` marker is set (§3.1) it (a) **re-stages the host's current token** onto the state-dir gh config — which is the running container's own `GH_CONFIG_DIR` — so rewriting it updates the orb's `gh` with **no `docker cp` and no restart** (gh re-reads `hosts.yml` on every call); a passing stage clears `push-failed`; and (b) re-runs the boot-validation probe in the container — when the host's token is dead too (full revocation, logged-out host), the stage's refusal (or the probe against a stale staged config) writes the `gh-auth-failed` cause, and the card shows the real reason — **without a wake**. The list stays **probe-free**: the re-stage and the probe live only in the pass. Throttled per marker generation (the marker's mtime): at most one re-stage + probe per fixed backoff (5 min, no knob) while the marker persists; a fresh failure after a clearing re-attempts promptly. Bridge memory only — the gate resets on a bridge restart, at most one redundant probe.
- **Fallback** `ssh-keyscan github.com` when the mounted `known_hosts` has no entry for it.
- The **codebase is not mounted** (the clone lives in the orb's volume; work comes out via push / `docker cp`).
- This replaces the retired skill's `GH_TOKEN`/`insteadOf` mechanism.

Full findings: branch `research/host-git-gh`, file `docs/research/host-git-gh-config.md` (that branch).

## 5. The preset image system

Every orb image is built from a **named image preset** (spec #846; GLOSSARY: Orb image, Image preset, Catalogue, Toolchain): a catalogue-composed description — toolchain and service picks plus free apt packages and sources — stored as a descriptor file and mutated **only through the bridge HTTP API** (the UI and the agent's `orb_presets` tool (#863/#864, host-only — refused from inside an orb) are thin clients of that one boundary, ADR-0001/ADR-0010; the store: #850). The **all-in-one image is retired** (#881): the app never builds it again, no orb is created on a non-preset image again, and the spawn's fallback to it is gone — a spawn with no named image and no project default is refused carrying the preset list (#880). The retirement is an ADR of its own ([ADR-0015](adr/0015-retire-all-in-one-image.md), ticket #884 — hard to reverse, surprising, real trade-off). Existing orbs keep their image — no automatic migration — and the per-orb update is the manual migration path (§2.8; GLOSSARY: Legacy image). Images build in **two tiers** (#849/#852): a shared **mechanism base** — the mandatory set every orb image carries (git, gh, the opencode CLI, openssh-client, curl/ca-certificates, the entrypoint and the boot stages) — built once as its own image, and **thin per-preset images** `FROM` it.

### 5.1 Catalogue composition — contents & versions

**The Catalogue** (#847; GLOSSARY: Catalogue) is the app's list of installable image entries, in exactly two kinds: **toolchains** — language/runtime stacks (node+npm, php, flutter, rust + Tauri deps, python, go) — and **services** — container-local services an image can carry (postgres, redis, typesense, mailhog, mysql; GLOSSARY: Toolchain names both kinds). Every entry is **pinned** to an explicit version by the app — no rolling `latest` anywhere (#81's exact-pin rule stands) — and extending the Catalogue is an **app release**, never a runtime edit.

The catalogue's ENTRY pins live as Dart constants in the Catalogue (`OrbCatalogue`) — **the single source of truth** (ADR-0017): the generated Dockerfile's build `ARG`s are emitted from them, and a pin that moves there moves the Catalogue with it; there is no hand-maintained copy to drift. The embedded Dockerfile's `ARG` parse — #354's single source — is **deprecated for catalogue entries**; the base Dockerfile keeps ARGs only for mechanism pins (the internal node version, the opencode version, the mechanism's git/gh pins). A preset picks entries **by name** — the descriptor never freezes a version; the build installs the Catalogue's **current pin** (the app's tested "latest", which moves with app releases) — explicitly **not** build-time rolling latest (#846). The opencode CLI is pinned in the mechanism base and kept **in step with the host CLI** (v2.2.7 — the v2.1.4 host CLI lost data on its own stdout write on oversized session exports, #173; a client/service mix no longer works).

Every entry installs through its **install recipe** (#851; ADR-0017 — the base carries mechanism only, no entry's install): the layer the generated Dockerfile emits for a pick of it, the build `ARG`s it pins, and its build-time enforcement. A pick whose entry carries no recipe yet is **unsatisfiable** — unpickable, never a silently dropped layer: the #907 gate (the catalogue-row `satisfiable` field, disabled chips + tooltip, the detection pre-fill skip, the create/edit/setImageDefault validation) refuses it, and the generator's **named refusal** (#851) is the backstop; the recipe lands with the entry's recipe ticket (node, python, mysql and go ship; php, flutter, rust, postgres, redis, typesense, mailhog are ahead — flutter first, ADR-0017). **Build-time pin enforcement** (#825, cross-cutting): the produced version is grepped against its pin — a drift fails the build rather than shipping a drifted image (the shipped image's idiom).

The descriptor's free **apt packages** (bare Debian tokens — no pins, options or metacharacters) and **apt sources** (the strict https `deb`/`deb-src` shape) are the user's additions **outside** the Catalogue; their content rules ride with the build that consumes them (#850's contract), the build being the trust arbiter. Non-apt installs happen at runtime (the agent) or via Catalogue extension.

### 5.2 Build context — the app-owned two-tier layout

The app is a built binary — there is no OpenCodeBridge checkout on the host. The app **embeds** the base tier's build context (Dockerfile + boot scripts) and **materializes it at every startup** into the app-owned directory `~/.config/opencodebridge/orb/` (same "app-owned files" pattern as the tunnel's `cloudflared.yml`), now a **two-tier layout** (#848):

- `base/` — the **mechanism base** context: the embedded Dockerfile + boot scripts — the `docker build` context of the base image;
- `presets/` — the **preset descriptor files** (#850) — the API-mutated, user-owned artefacts;
- `images/<slug>/` — the **generated per-preset contexts** (#851/#852).

The base tier keeps **one contract for every file** (issue #932, extending #145's lesson to the whole tier): every embedded file — the Dockerfile included — is the **app's code** and is **re-written from the embedded copy** whenever the on-disk copy differs — a frozen older copy is a stale binary the user never chose (the former blanket create-if-missing froze the 2026-11-05 entrypoint forever and silently starved every merged boot fix; the last create-if-missing pin, the Dockerfile, stranded hosts on a stale base whose toolchains collided with the preset recipes — #932). No file of the base tier is user-owned: the maintainer never hand-edits the Dockerfile, and every preset pick is editable through the bridge. A file already current is left untouched, so the tag does not churn; an app upgrade that changes the embedded content moves the tag, and the stranded old image stays untouched — it is the FROM tier of the images already built from it (its cleanup is #934). The repo copy stays the reviewed source at app-build time.

The base tier's definition is **mechanism-only** ([ADR-0017](adr/0017-mechanism-only-orb-base.md)): the embedded Dockerfile carries the mechanism every orb image needs and nothing pickable — Debian slim + git + gh + curl + ca-certificates + ssh/ssh-keyscan + apt basics + the entrypoint script + the post-commit push hook. No toolchains, no services, no catalogue-entry install layers: the layers the pre-preset image shipped (node, php, flutter, rust + Tauri deps, postgres, redis, typesense, mailhog) are gone from the base — the Tauri prerequisites ride the rust recipe, the service binaries/users/configs/data-dirs ride their service recipes. Node/npm stay **solely as opencode's execution runtime** (opencode is an npm package served by `opencode serve`), pinned internally by a base Dockerfile ARG — not a catalogue pick; the catalogue's `node` entry installs as a project toolchain through its recipe (#851), and divergence between the two is acceptable (the agent runtime is independent of the project toolchain).

The pins split with it (ADR-0017): the catalogue ENTRY pins (the eleven entries) live as Dart constants in the Catalogue (`OrbCatalogue`) — the single source — and the generated Dockerfile emits the build `ARG`s from them; the base Dockerfile keeps ARGs only for mechanism pins (the internal node version, the opencode version, the mechanism's git/gh pins); #354's ARG parse is deprecated for catalogue entries.

Services ride the preset layer, and the **entrypoint does not change** (ADR-0017): it already launches a service only when the project's `.env*` declares a local host and fails boot with a named reason if a declared service is absent (#862); the service recipes install binaries/users/configs to the exact paths it already probes, and the service data-dirs follow the current model (the recipe creates what the entrypoint expects).

**Satisfiability is recipe-only** (ADR-0017): post-slim, an entry is satisfiable iff a recipe exists — the base carries nothing pickable. Issue #907 (PR #908) delivers the gate — `isSatisfiable`, the catalogue-row `satisfiable` field, disabled chips + tooltip, detection pre-fill skip, create/edit/setImageDefault validation — and its `baseCarried` path becomes vacuous post-slim (the empty set): the slimming ticket removes it, and satisfiability reduces to recipe-only.

**Transition + reset** (ADR-0017): the recipe-less entries — php, flutter, rust, postgres, redis, typesense, mailhog (seven today; only node/python/mysql/go have recipes) — become unpickable until their recipe tickets land. The maintainer resets all presets and rebuilds the tier from zero, so no existing default breaks; existing built images lazy-rebuild at the next ensure (no forced sweep), consistent with §2.8's no-migration. The seven recipe tickets land entry-by-entry post-ADR, flutter first (the repo is a Flutter app) — a sequencing note, not a ticket.

**The on-disk build context is the single source of truth for image content** (at build time — the app re-materializes its own files on every startup):

1. **Updating the base = an app release** — the mechanism pins move in the embedded Dockerfile (an ARG bump: the internal node, opencode, git/gh), and the startup replacement moves the tag to the new content. The user does not edit the base Dockerfile (the app's artefact, replaced on difference — #932); the catalogue's pins are no longer there anyway: they live as Dart constants in the Catalogue and move with app releases (#354 is deprecated for catalogue entries, ADR-0017).
2. **No "stale image" warning**: the tag derives from a content hash of the context and the bridge builds the image when it is missing → the image is in sync with the files by construction. No stale state to report.
3. **Reset = delete the files**: at next startup the app re-creates them from the embedded copy. No dedicated restore action.
4. **Broken file** → the build fails, the streamed build logs show why; orb creation is blocked until fixed. No Dockerfile validation.

The **generated per-preset Dockerfile** (#851) is a **pure function** of the descriptor + the Catalogue recipes — the same descriptor generates the same bytes, verifiable without a build: `FROM` the mechanism base's expected tag, one layer per pick in the Catalogue's order (toolchains first, then services), the pinned versions as build `ARG`s (emitted from the Catalogue's pin constants, ADR-0017), the enforcement block. It materializes at `images/<slug>/Dockerfile` at every need and is **overwritten** — the app's artefact, never edited by hand (the #145 app-code contract; the descriptor is the user-owned source it follows).

The **descriptor** (#850) is the user-owned artefact: its name is a globally-unique, path-safe lowercase slug (`^[a-z0-9][a-z0-9-]*$`, ≤64 chars, the `base` prefix **reserved** for the base tag) and the **immutable reference key** — also the descriptor's filename. Picks validate against the Catalogue at create and edit — a name the Catalogue does not carry is `toolchain_unknown`, an entry in the wrong kind's field is `invalid_preset`, a taken name `preset_name_taken`, an unknown preset `preset_not_found` (the family's named errors) — and writes are atomic (a staged sibling renamed over the target — the AFK store's staging contract, #418: a reader mid-write never sees a torn file). **Edit is a full replacement with no rename** — the name never changes (#864); **delete succeeds while referenced**: the image-default references stay stored and the answer warns (the project-side fallout is the invitation — GLOSSARY: Invitation). Presets are **host-global**, not per-project.

### 5.3 Building — tags, lifecycle, coherence

**Tags** — one docker repo, `orb`; every image lives at `orb:<body>`:

- **Mechanism base**: `orb:base-<hash>` — `<hash>` the first 12 hex chars of a SHA-256 content hash over the base tier (Dockerfile + scripts): the scripts evolve (their content is §6's) and are part of the image.
- **Preset image**: `orb:<slug>-<hash>` — `<slug>` the preset's name (the immutable reference key), `<hash>` the first 12 hex of the SHA-256 over the **generated context** — which carries the composition and the base tag in its `FROM` line, so a composition edit or a base bump moves the preset tag with it.
- The `base` prefix is reserved (#850's slug validation rejects any slug starting with `base`), so a preset tag can never collide with the base tag (#849).

Content ↔ tag 1:1; the bridge computes the *expected tag* without comparing anything — missing = build. A recorded tag resolves back to the preset it names (#878) — the orb's image provenance. The retired all-in-one tag `orb:<hash>` (#81/#103) is never built again (#881).

**The bridge builds** — the docker CLI invocations go through the same seams as the compose actions, and the build logs stream as events, like container logs:

- **Lazy — at the create**: the create resolves the image — the spawn's named `image`, else the project's **image default** (#856) — and **ensures** it: the ensure chain's head is the mechanism base (built **once, only when missing** — never per preset, #849), then the generated context materializes and the preset image builds **only when missing**, reuses when present (#852). A wake never builds: a woken orb keeps its own image.
- **Explicit — rebuild**: a per-preset rebuild re-materializes the context and **always** builds (never reuses) — the UI's pre-build; the global **Rebuild** action (Orbs tab — §9.5; #879) sweeps **every preset's** expected image, so a Catalogue bump reaches all projects on demand; the first failed build stops the sweep and surfaces the named `docker_build_failed` (#854).
- **Never auto-built at create or edit**: an edit changes the descriptor only — the image builds lazily at the next need, and running orbs keep their image (#864).
- **Per-tag build lock**: concurrent callers asking for the same tag **join the in-flight build** — two orb creations, or a rebuild racing a create, never run two builds of one tag. The lock releases when the build settles, success or failure — a failed build is retried by the next caller, never cached as failed.
- **Build failure** propagates as the named `docker_build_failed` with the tag and exit code; at a spawn it refuses naming the cause and settles no record — the build retries at respawn (boot/health-gate failures stay separate, §6.5; #854).

**Spawn integration** (#853/#856/#880): `orb_spawn`'s `image` parameter carries a preset **name**, applied **only at create** — a woken orb keeps its own image, like `branch`. No parameter → the project's **image default** (the preset wizard binds one per project; GLOSSARY: Image default); a default naming a deleted preset refuses `preset_not_found` — never a silent fallback. Neither → the refusal **`image_required`** carrying the tier's available preset names: **there is no implicit fallback image** (#880). The spawn answer stamps the image's resolved pins — the preset's Catalogue pins at create (#853), the embedded toolchain on a wake. The create records the tag as the `ocb.image` label: wake keeps it, the update follows the orb's own provenance (§2.8; #876/#878) — the orb's image identity survives its lifecycle.

**Coherence** (#862, spec #846): the image must carry every `.env*`-declared local service — the binaries ride the **preset's Catalogue recipe** (every service — ADR-0017: the base carries mechanism only; mysql's recipe, #859, is the first). A declaration the image does not carry is incoherent with the image the orb was built from: the boot fails at the services stage with the reason naming the service, before any start attempt or the health gate (§6.4/§6.5) — a failure distinct from a service present but failing to start, or starting but never becoming healthy. A service the image carries but `.env*` never declares is simply never started — services are opt-in by declaration (#825). Prevention lives at composition time: the wizard's **stack detection** (#867) pre-fills the composition from the checkout — root manifests map to Catalogue picks (`pubspec.yaml`→flutter, `package.json`→node, `composer.json`→php, `go.mod`→go, `Cargo.toml`/`src-tauri/`→rust, `requirements.txt`/`pyproject.toml`→python — a pick whose entry is unsatisfiable, no recipe yet (ADR-0017), is skipped in the pre-fill, #907), `.env` service keys mirror the entrypoint's exact detection set with the local-host rule (127.0.0.1/localhost/::1), fresh at every open, every detection **pre-selected** for the human to prune — and the wizard's **coherence alert** (#870) names the `.env*`-declared services the composition does not carry: #862's boot failure surfaced at creation time.

## 6. Boot preparation

Division of labor: the **bridge** (host side, before every start) and the **entrypoint** (in-orb; runs on **every** container start — create *and* wake) ([#82](https://github.com/NetAuraTech/OpenCodeBridge/issues/82), with [#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80), [#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83), [#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87)).

### 6.1 `.env*` injection — bridge, every start

Before `docker start`, the bridge copies the host project checkout's `.env*` files (`.env` + `.env.*`, **excluding** `*.example`) into the orb's **workspace volume**. **Always-on** — no disable knob. The host is **authoritative**: the copy is overwritten from the host on every start, so agent edits to `.env` inside the orb do not persist across a wake. The container mounts **no part** of the host checkout (sandbox: the orb sees no host tree).

*Consequence*: at create, the workspace volume already holds the injected `.env*` when the clone runs, so the clone must be **non-empty-dir-tolerant** (`git init` + fetch + checkout, or clone-into-temp + move); plain `git clone <url> /workspace` would fail on the non-empty dir.

### 6.2 Config/auth copy — bridge, every start

The host's opencode **config + auth** are **copied to a container-local config dir** at every start (host-authoritative; no concurrent-write contention) ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)). The bridge additionally writes its **URL** into that config at every copy — the address orbs use to reach the bridge via `host.docker.internal` (§8.5).

The staged copy is **rewritten for container networking** ([#117](https://github.com/NetAuraTech/OpenCodeBridge/issues/117)): every `http(s)` URL whose host is the loopback (`localhost`, `127.0.0.1`, `0.0.0.0`) — provider `baseURL`, MCP server URLs — becomes `host.docker.internal` on the same port/path: inside the container `localhost` is the container itself, so a host-local provider (llama.cpp/llama-swap…) would be dead in every orb. Remote URLs pass through untouched; the **host config file is never modified** (host-authoritative — the rewrite lives only in the staged copy).

opencode v2 discovers skills from a **global config dir** *and* two **global compatibility roots** (`~/.claude/skills`, `~/.agents/skills`). The config copy alone would leave skills installed under those roots invisible in the orb (the host's `tdd`/`pr` live in `~/.agents/skills`), so the §6.2 staging also copies each root's **`skills/` subdir only** (never the rest of `~/.claude`, which can hold the host's Claude project state and credentials) to the root's **native path** in the orb (`/root/.claude/skills`, `/root/.agents/skills`) ([#350](https://github.com/NetAuraTech/OpenCodeBridge/issues/350)). Copy-if-exists, host-authoritative, re-copied at every start — a skill added to the host after the fact appears in the orb on its next start, and opencode in the orb then applies the **same discovery and precedence** as on the host.

### 6.3 First start — clone, hook, installers — entrypoint, create only

On the container's first start (the workspace volume holds only the injected `.env*`):

1. **Clone** (non-empty-dir-tolerant, from the default branch or the seed, §2.3/§3.3).
2. **Install the `post-commit` hook** (push `HEAD` to the orb's branch — `ORB_BRANCH`, falling back to `orb/<id>` — after every commit, §3.1).
3. **Run the installers** — non-fatal (log + continue), triggered purely by file presence in the clone:
   - npm: `npm ci` if `package-lock.json`, else `npm install` (npm only — no yarn/pnpm; that would be a base-image concern, §5);
   - composer: `composer install` if `composer.json`;
   - flutter: `flutter pub get` if `pubspec.yaml`.

Installers run **once, at create** (deps live in the persistent workspace volume; re-running on every wake is slow and redundant).

### 6.4 Local services — entrypoint, every start

postgres, redis, typesense, mailhog, mysql — started **only when declared** by `.env*` local-host detection (host ∈ {127.0.0.1, localhost, ::1}; other hosts logged + ignored):

- **Coherence with the image** (issue #862, spec #846): the image carries a service through the preset's Catalogue recipe (every service — ADR-0017: the base carries mechanism only; mysql — #859); a `.env*` declaring a local service the image does not carry is incoherent with the image the orb was built from — the boot fails at the services stage with the reason naming the service, before any start attempt or the health gate: a failure distinct from a service that is present but fails to start, or that starts but never becomes healthy (§6.5).
- The service binds to the **host:port the app's `.env` expects** — 127.0.0.1 **inside the container**, port from the `.env` when present else the service's conventional default (5432 / 6379 / 8108 / 8025 / 3306) — so app code and `.env` work unmodified. Bound inside the container ⇒ no host port collision, no dynamic allocation.
- **Data**: the dedicated named volume `orb-<id>-data`, **not mounted into the workspace** — the agent reaches services by port only and cannot see or tamper with raw service state. Survives container recreation (the per-orb "update").
- **Idempotent**: health-check before start (`pg_isready`, `redis-cli ping`, `mysqladmin ping`, service health endpoints).
- **Provisioning from `.env`**: postgres role/DB creation (`PG_USER` / `PG_PASSWORD` / `PG_DB_NAME`); mysql role/DB creation (`MYSQL_USER` / `MYSQL_PASSWORD` / `MYSQL_DB_NAME` — created only when missing, the password re-asserted, after the health gate); typesense data-dir + API key from `.env`; mailhog no credentials.

### 6.5 Health gate — entrypoint, every start

After starting the declared services, the entrypoint waits until **all** declared services report healthy (per-service timeout ~30 s, a constant in the boot script) and only then `exec opencode serve` (in-container port fixed, §2.9). If a declared service is not healthy within the timeout, the entrypoint **exits non-zero**: the orb boot **fails** and the bridge surfaces the failure + container logs. An `.env*` declaring no services means no gate (opencode starts immediately).

**Deliberate asymmetry**: an installer failure is **non-fatal** (a missing dep doesn't brick the orb — the agent can install it), but a declared service failing to boot is **fatal** (the app would be broken, so the orb must not come up "ready").

### 6.6 Config location — scripts-as-config

Unified in the image: the boot scripts (with the Dockerfile) live in the app-owned build-context dir (§5.2) and are **baked into the image** (part of the tag hash). **scripts-as-config**: changing boot behavior = editing those global files (the §5 "edit the files" model) — no separate knobs file, no app/bridge settings surface for boot prep. The global opencode plugin tool (§8) stays in `~/.config/opencode/plugins/`, untouched — two config domains, each file where its reader finds it.

### 6.7 Provider-credential sync — bridge, after every successful boot

opencode v2 keeps provider credentials in the service's own DB, not in the legacy `auth.json` the §6.2 copy carries — an orb booted with the copy alone has **no** provider keys, and a dispatched agent dies on its first step with `Login required` ([#138](https://github.com/NetAuraTech/OpenCodeBridge/issues/138)). After a successful boot wait (create/wake/update — the same three paths), the bridge reads the **host** service's stored credentials (`GET /api/credential` on the shared-service descriptor) and posts each one into the **orb's** server (`POST /api/credential`, activated). Host-authoritative like §6.2/§4 (re-synced every start — a rotated token replaces the orb's; a value the orb already holds unchanged is skipped). The DB itself is never copied: the orb shares the host's *credentials*, never the host's *sessions* or project state. A sync failure (no descriptor, unreachable route) is a **boot-log warning, never a failed boot** — a credential-less orb is a degraded orb, and a host without the shared service must still get orbs. The secret crosses bridge→orb-server only — never through the bridge's API surface (ADR-0001).

### 6.8 Shell probe — every start, before serving ([#149](https://github.com/NetAuraTech/OpenCodeBridge/issues/149))

An orb's agent does code tasks **through a shell**: run the tests, typecheck, build, `git commit` (the post-commit hook pushes), `gh pr create`. The spawn prompt (§8.3) asks for exactly those, so an orb whose agent cannot run a command must never come up **ready**.

**The probe** (the entrypoint, after the health gate, before `exec opencode serve`): the image's own `sh` from `PATH` (the orb's `$AGENT_SHELL`, `sh` by default) — `$AGENT_SHELL -c 'printf ok'` must exit 0 **and print `ok`**. No auth, no network: it is the agent's execution path itself, not a proxy for it. It streams as `[orb] stage: shell`, and on success `[orb] shell: usable (<the command>)`.

**On failure** the boot fails (non-zero exit) with `[orb] FATAL: no usable shell — the agent could not run a command` and the details (`shell: tried …`, `shell: exit …`, `shell: output: …`). The bridge reads that back from the container log:

- `OrbService.list` composes the row's state as **`broken:shell`** (never `stopped`, never `running`), and the row's **`bootReason`** is the log's `FATAL`/`shell:` block, verbatim;
- the Orbs card renders it (red `broken`, the reason on the detail line) with **no Stop / Wake / New session** — the `broken:*` actions only (force-delete, §2.7);
- the spawn surface (`orb_spawn`, both the targeting and the single-orb wake-or-create) **refuses before any wake/dispatch** with the refusal code **`no_shell`** and the boot's own reason as `details`: neither a task nor a session is created. The `orb_spawn` tool's text then names the reason and says nothing was dispatched ("spawned, works nowhere" is said with the cause);
- a `create`/`wake` whose boot exits at the shell stage raises `OrbBootError` whose **detail is the boot reason**, not the generic "exited during boot" — the create wizard and the card carry it.

The shell is the **image's** (`bash`/`sh` from `ubuntu:24.04`): the probe needs nothing the base image doesn't already ship, so no host-only dependency is introduced — a host dependency would show up here as a failed probe, not as a silent ready orb. The probe's failure is also **non-destructive**: the volumes and the state dir are untouched, so the human can force-delete, or re-create on a fixed image.

This settles the ticket's "which shell" question: the agent runtime advertises `opencode.tool.shell` independently of the bridge config, and `POST /api/shell` runs it; but the **ground truth the bridge owns** is the boot-time `printf ok` the entrypoint runs, and the boot log is what both the card and the spawn refusal read.

## 7. Bridge architecture

### 7.1 Per-orb service descriptor — no descriptor file

There is **no descriptor file to read**: a directly-invoked `opencode serve` writes no `service.json` (verified on v2.1.4 with an isolated XDG state home) ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)). The per-orb descriptor — **URL + password** — is derived at **every** start:

- **URL** = `http://127.0.0.1:<host-port>`, host port ephemeral from `docker inspect` (§2.9);
- **password** = the **last** `server password <pw>` line of the orb's `docker logs` (`opencode serve` prints it to stdout; every start/respawn generates a new password — the last line wins);
- **Auth**: v2 API Basic `opencode:<pw>`; CLI operations with `--server` require the `OPENCODE_PASSWORD=<pw>` env (verified).

### 7.2 Session aggregation & routing

- Per-session routing via an in-memory `sessionID → service` table (host shared service + each running orb) ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)).
- The shared `Session` contract gains an **optional `orb` field** (present on live orb sessions, absent on host sessions — including moved ones).
- **Main list**: orb sessions are **flat rows in the existing project groups**, wearing a tappable orb chip that navigates to the orb's card (UI, §9.2 — [#85](https://github.com/NetAuraTech/OpenCodeBridge/issues/85) supersedes the earlier "one group per orb" wording).
- `active` = merged across live services (`activeSessionIds()` union).
- **No special permission handling**: in-orb permission requests get the same approve/deny banner as host ones.
- The **spawn tree** (parent/child agent↔orb links) is bridge-internal state keyed by **session id** (preserved across moves, so the session that spawned an orb keeps control of it after being moved to the host) — used for permissions only, never shown ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87)).

### 7.3 Events — the composite event service

- **Composite `OpencodeEventService`**: one self-healing upstream `GET /api/event` per live service (the host shared service + each running orb) ([#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83)).
- **Raw pass-through, no envelope** — session ids are globally unique across services.
- `EventHub`, the SSE contract, and the push dispatcher are **unchanged**.
- Orb events also drive push notifications.

### 7.4 Registries

Models/agents/skills registries are exposed **once** (identical across orbs — the host config is copied into every orb, §6.2).

### 7.5 Bridge contract changes (summary)

1. Per-orb service access: ephemeral host port (`docker inspect`) + password (last `server password` log line) + Basic auth; `OPENCODE_PASSWORD` for CLI operations (export/import, §2.5/§2.6).
2. Composite, self-healing multi-upstream event service (raw pass-through).
3. Cross-service session-move primitive (`export → import --directory → delete`): used by the stop flow (orb → host) and by the move action (host → orb, bridge-guaranteed target up-state).
4. `Session.orb` optional field on the shared contract.
5. In-memory `sessionID → service` routing table.
6. Orb lifecycle ownership: creation, wake, stop, delete, image build/update, labels, the ~1-min lifecycle pass (§2.10), and startup recovery (§2.11) — the bridge owns every start.

## 8. Agent-facing spawn surface & contract

### 8.1 The surface — a global opencode plugin tool

A global opencode **plugin** (a dependency-free TypeScript file in `~/.config/opencode/plugins/` exporting `{ id, setup }` and registering the tools through `ctx.tool.transform`) that calls the **bridge's HTTP API** (localhost) — the tool never talks to Docker directly. No MCP server, no CLI command ([#79](https://github.com/NetAuraTech/OpenCodeBridge/issues/79); extension-point research: [#78](https://github.com/NetAuraTech/OpenCodeBridge/issues/78), branch `research/opencode-agent-tools`, file `docs/research/opencode-agent-tools.md` (that branch)). A v1 `tools/` file (the `tool()` helper shape) is *not* loaded by opencode v2 servers (verified on v2.1.4) — the plugin dir is where v2's reader finds agent tools.

Global placement on purpose: no scripts committed to any repo (spirit of the global preparation), and **every orb's opencode inherits the tool** through the host config copied at every start (§6.2). Issue [#819](https://github.com/NetAuraTech/OpenCodeBridge/issues/819) reverses what that inheritance used to enable ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87), ADR-0007): inside an orb the plugin registers the **host-contact surface only** (`orb_notify` — detection: the container's own env marker `ORB_ID`); the management tools stay host-side, and the bridge refuses them for an orb-hosted caller at runtime regardless (403 `orb_host_only`, the authoritative layer — a stale plugin copy cannot resurrect them). The question flow rides opencode's native question tool: the orb raises it, the bridge relays the "orb is asking" notification to the host, the host answers with `orb_answer_question`.

Every tool registration carries **`options: { codemode: false }`** ([#141](https://github.com/NetAuraTech/OpenCodeBridge/issues/141)): opencode v2's registry defaults *every* registered tool into Code Mode, so without the opt-out the plain names the model sees are decoys whose first direct call always fails. Startup materialization likewise **refreshes** an installed copy still byte-identical to a previous materialization (existing installs self-heal; the former blanket create-if-missing froze the fix out of them, the #145 lesson) and leaves a user-tuned copy untouched.

### 8.2 `orb_spawn`

Idempotent **wake-or-create** on the project's workspace orb. The project is **not** an argument: the session knows it. The spawn itself is async — the tool returns an orb handle immediately.

| Argument | Required | Meaning |
|---|---|---|
| `task` | yes | Free text given to the orb's agent |
| `model` | no | Default = the calling session's model |
| `orb` | no | **Name** of the target orb ([#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84)) — see targeting below |
| `seed` | no | **Name** of the orb to clone from ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87)) — see §3.3 |
| `branch` | no | **Name** of the branch the work lands on ([#353](https://github.com/NetAuraTech/OpenCodeBridge/issues/353), the one branch contract) — threaded to the create, the hook pushes it, and the completion report carries it as its single branch artifact. Omitted → the orb's internal `orb/<id>` default. Parameterizes a creation: a woken (existing) orb keeps its own branch |

**Idempotent dispatch** ([#143](https://github.com/NetAuraTech/OpenCodeBridge/issues/143)): a spawn whose task text matches (normalized) a task **still running** on the target orb returns that task instead of dispatching a second one -- the retry of a call whose transport timed out is not duplicate work. A deliberately different task still dispatches normally. The timeout-aware plugin asks the bridge for the project's recent tasks (`POST /api/orb/tasks`) before reporting a failed fetch, so the caller learns the dispatch landed rather than retrying blind.

**`orb` targeting**: omitted → the project's single orb (wake it); several orbs exist → the tool **refuses and lists** the project's orbs (the agent retries with an explicit name); none → **create** (name derived from the task). An explicit name not yet taken → **additional orb** (fresh clone, a fresh branch — the one the task names via `branch`, else the `orb/<id>` default, §3.1), attached to the calling agent's spawn tree.

**Host-session tool only** ([#819](https://github.com/NetAuraTech/OpenCodeBridge/issues/819)): `orb_spawn` is not available to an orb's agent — an orb-hosted caller is refused with 403 `orb_host_only` **before any dispatch** (nothing is created, no session messaged), and the refusal carries the task-steering reason: the task is the orb's own, to be done here on its contract branch; the orb reaches its host through `orb_notify` or its question tool. The plugin does not register the tool inside an orb at all (§8.1's tool policy); the bridge-side refusal is the authoritative layer — a stale plugin copy cannot resurrect it.

### 8.3 Completion — notification-only wake

Issue [#887](https://github.com/NetAuraTech/OpenCodeBridge/issues/887) removed the synchronous wait surface — the `orb_wait` tool, `POST /api/orb/wait`, and `orb_spawn`'s `wait` parameter (with [#143](https://github.com/NetAuraTech/OpenCodeBridge/issues/143)'s bounded grace and [#169](https://github.com/NetAuraTech/OpenCodeBridge/issues/169)'s hold): `orb_spawn` answers the dispatched task immediately, and the completion notification below is the **only** wake path — no polling surface exists, and none is offered. End your turn; the completion wakes you.

- **Settling without an outcome** ([#169](https://github.com/NetAuraTech/OpenCodeBridge/issues/169)): a task whose orb session reports no outcome is not left running forever — opencode persists no outcome for a turn whose session was migrated to the host when its orb stopped. A session read **idle** (not in the service's active list, no permission parked on it) without an outcome for a settle window completes the task `succeeded`; a session the service reports **gone** (404) for one settles it `failed`. Without these, a task survives its orb's death (and every bridge restart, §8.3's resume) as a permanent `running` record the completion watcher polls forever.
- **Async path**: when the task completes, the bridge (which aggregates the orb's opencode session) **injects a message** into the calling session ("Orb X done — work on branch `<the orb's branch>`" — the branch the task named, else the `orb/<id>` default, §3.1). The result carries **exactly one branch artifact** ([#353](https://github.com/NetAuraTech/OpenCodeBridge/issues/353)). The work itself comes back via commit/push on that branch (the primary channel, §3), not via the tool.
- **Calling session ends before the orb finishes**: the orb keeps running (it is the project's workspace, not an ephemeral process); the result is persisted; the notification to a dead session is dropped. Cleanup of such orphaned orbs belongs to the lifecycle (§2.10).

### 8.4 Permissions — host sessions scoped to the spawn tree; orb sessions manage nothing

**Host sessions** (and their subagents on the host): the agent has full rights — spawn, status, stop, delete, `docker cp` export — but they are **scoped to its spawn tree**: the orbs it spawned itself or had its subagents spawn. An agent never stops, deletes, or exports another agent's orb (nor one created by the human in the app). The tree is **transitive with no depth limit** (A spawns B, B spawns C ⇒ C is in A's tree; B's agent cannot stop B — its own orb is outside its tree); the human is unrestricted ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87)). Since [#819](https://github.com/NetAuraTech/OpenCodeBridge/issues/819) the walk's in-orb edge cannot occur (an orb spawns nothing) — the tree's depth is bounded host-side; the mechanism is unchanged.

**Orb sessions** ([#819](https://github.com/NetAuraTech/OpenCodeBridge/issues/819) — reverses [#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87) / ADR-0007): **no management rights at all**. `orb_spawn`, `orb_stop`, `orb_delete`, `orb_export`, `orb_sessions`, `orb_message`, `orb_presets` ([#863](https://github.com/NetAuraTech/OpenCodeBridge/issues/863)) are **host-only**: the bridge refuses an orb-hosted caller with 403 `orb_host_only` — the task-steering reason (the task is the orb's own, to be done here on its contract branch; the orb reaches its host through `orb_notify` or its question tool), never a bare permission error — and the plugin registers only the host-contact surface inside an orb (§8.1). What survives is host contact: `orb_notify` (mid-task flags and independent messages to the calling session) and the question flow (the orb asks → the host is notified → the host answers with `orb_answer_question`).

**Deletion guard**: applied to the agent exactly as to the human (refused when changes are uncommitted, §2.7), overridable with an explicit `force: true` — the "prototype not kept, I discard without committing" case is the intended use of `force`, not an error case. (Host-side only per #819 — an orb session reaches no control.)

### 8.5 Orb → bridge networking

Every orb (even one spawned from a host session) reaches the bridge from inside a container, where localhost is not the host — since [#819](https://github.com/NetAuraTech/OpenCodeBridge/issues/819) through its host-contact channels (`orb_notify`, the question relay; the management tools are host-only). Orbs reach the bridge via **`host.docker.internal`** (`--add-host=host.docker.internal:<host IP>`); the bridge writes its URL into the container-local config at every copy (§6.2) ([#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87)).

## 9. UI

Variant B "**Workspace cards**" — decided by the user after poking the prototype (branch [`prototype/orbs-ui`](https://github.com/NetAuraTech/OpenCodeBridge/tree/prototype/orbs-ui), throwaway, in-memory mock) ([#85](https://github.com/NetAuraTech/OpenCodeBridge/issues/85)).

### 9.1 The Orbs tab — workspace cards

A grid of **workspace cards** (280 px). **The card is the view of the orb — no detail screen**:

- state dot + word (the current boot stage while preparing);
- `project · branch`;
- the session count;
- a **PR badge** when the PR is open;
- the actions **on the card itself**: **Wake/Stop** (gated by state), **New session in the orb**.

### 9.2 Orb sessions in the main list

**Flat rows, no nesting**: the project groups stay as they are. Orb sessions are plain rows wearing a **tappable orb chip** (state dot + orb name) — tapping the chip **highlights the card** in the Orbs tab (the session → orb navigation). Host sessions wear a muted "host" label. No per-orb subgroups, no filter banner (see also §7.2 — [#85](https://github.com/NetAuraTech/OpenCodeBridge/issues/85)).

### 9.3 The create-orb flow

**FAB → bottom-sheet wizard**: the project + the orb name first, then the **live staged boot log in the sheet** as the prep stages run — the sheet stays open while the orb boots, the card appears in the grid behind it. No pushed screen, no dedicated entry in the Sessions tab.

### 9.4 Orb states (card)

- **preparing** (amber) — the current boot stage is shown as the state word;
- **running** (green);
- **stopped** (grey);
- **cleanup pending** (badge + reason — uncommitted / unpushed work) for guard-blocked auto-delete candidates (§2.10.2);
- **broken** — names the missing part (workspace volume / state dir) or the failed boot (**`broken:shell`**: the shell probe, §6.8 — the detail line is the boot's own `FATAL`/`shell:` reason); no Wake/Stop/New session; actions: **force-delete** (always) and, when only the state dir is missing, **start with fresh state** — a normal Wake with a fresh `opencode.db`: keeps the workspace (uncommitted work included), loses the in-orb sessions (stated in the confirmation dialog) (§2.11, [#90](https://github.com/NetAuraTech/OpenCodeBridge/issues/90)).
- Orphaned volumes (labeled volume without container) are surfaced for **explicit** cleanup — never auto-deleted (§2.2).

**Stop** renders per the vocabulary: it moves the orb's sessions to the host first, as plain host sessions with **no provenance** shown in the UI; **Wake** re-runs only the service stages.

### 9.5 Lifecycle actions (surface)

On the card: Wake / Stop / New session / per-orb **update** (recreate on the image, §2.8) / **force-delete**. Global (Orbs tab): image **rebuild** (§5.3). On the session row / detail: **`docker cp` export** (§3.4) and the **host → orb move** action (§2.6 — one action, entirely through the bridge).

## 10. Out of scope

Ruled beyond this effort (map [#76](https://github.com/NetAuraTech/OpenCodeBridge/issues/76)):

- **Portals** (exposing the orb's web servers by URL, comments to the agent).
- **Terminal inside the orb** (interactive terminal sharing the filesystem + the agent's tmux).
- **Dedicated Secrets & Env store** — env comes from the repo's `.env*` via the preparation, no vault.
- **Bidirectional sync** a la `amp sync` (mirror orb ↔ local checkout while the agent works).
- **`.agents/setup` / `.agents/resume` scripts committed to the repo** — the preparation is global, not committed to git.
- **Multi-host / orb snapshots** (image snapshots a la `docker commit`, recreating an orb on another host).
- The **old `orbs` skill** (WSL / Git Bash / Herdr) — leftover, inspiration only, not a base.

## 11. References

### Decided tickets (map #76)

| Ticket | Decision |
|---|---|
| [#77](https://github.com/NetAuraTech/OpenCodeBridge/issues/77) (research) | Host git/gh auth: mount the auth surface (`~/.ssh/` + `~/.config/gh/` RO), synthesized container gitconfig |
| [#78](https://github.com/NetAuraTech/OpenCodeBridge/issues/78) (research) | opencode extension points: custom tools recommended |
| [#79](https://github.com/NetAuraTech/OpenCodeBridge/issues/79) | Agent spawn surface & contract: global custom tool `orb_spawn`/`orb_wait` on the bridge HTTP API |
| [#80](https://github.com/NetAuraTech/OpenCodeBridge/issues/80) | Work retrieval: `orb/<id>` branch, post-commit push, PR as the return channel, `docker cp` export |
| [#81](https://github.com/NetAuraTech/OpenCodeBridge/issues/81) | Shared base image: app-owned build context, `orb:<hash>`, pinned versions, per-orb update |
| [#82](https://github.com/NetAuraTech/OpenCodeBridge/issues/82) | Boot preparation: `.env*` injection, installers, local services, health gate, scripts-as-config |
| [#83](https://github.com/NetAuraTech/OpenCodeBridge/issues/83) | Bridge aggregation: per-orb service access, composite events, move-on-stop, routing |
| [#84](https://github.com/NetAuraTech/OpenCodeBridge/issues/84) | Lifecycle & state: Docker labels only, ephemeral ports, several orbs per project, deletion guard |
| [#85](https://github.com/NetAuraTech/OpenCodeBridge/issues/85) | UI: variant B "Workspace cards" (Orbs tab, flat rows with orb chip, FAB wizard) |
| [#87](https://github.com/NetAuraTech/OpenCodeBridge/issues/87) | Nested orbs: flat siblings, seed, stacked PR base, no cascade |
| [#89](https://github.com/NetAuraTech/OpenCodeBridge/issues/89) | Automated lifecycle: ~1-min bridge pass, 60-min idle auto-stop, 24-h TTL, merged-PR bypass |
| [#90](https://github.com/NetAuraTech/OpenCodeBridge/issues/90) | Recovery: bridge owns every start, `ocb.stopped` marker, startup reconciliation, broken orb |

### ADRs

- [ADR-0006](adr/0006-orb-stop-moves-sessions.md) — stop moves sessions to the host; cross-service move preserves identity.
- [ADR-0007](adr/0007-nested-orbs-are-flat-siblings.md) — nested orbs are flat siblings; spawn tree without cascade. **Reversed by [#819](https://github.com/NetAuraTech/OpenCodeBridge/issues/819)**: nested orbs are no longer allowed (the Amendment records the reversal; the flat-siblings model stands for host-spawned orbs).
- [ADR-0017](adr/0017-mechanism-only-orb-base.md) — the orb base image is mechanism-only; every catalogue entry installs through a preset-layer recipe (amends §5.1/§5.2; refines ADR-0015's two-tier chain).

### Research & prototype assets

- Branch `research/host-git-gh` → `docs/research/host-git-gh-config.md` (host git/gh configuration, auth mechanism).
- Branch `research/opencode-agent-tools` → `docs/research/opencode-agent-tools.md` (opencode v2.1.4 extension points for the spawn tool).
- Branch `prototype/orbs-ui` → throwaway Flutter prototype of the UI (variant B), `app/lib/ui/prototype/` — a pointer to react against, not code to fold in.

### Known risks

- The stop/recovery design depends on opencode's **session export/import endpoints** (experimental API surface, v2.1.4): if opencode removes them, the **stop sequence** — not the orb model — is what breaks (ADR-0006).
- The image pins opencode **v2.1.4**; all verified mechanisms (no descriptor file, password log line, export/import, 409 idempotency) were verified against that exact version.
