# Long-session RAM: where OpenCodeBridge leaks (code audit)

Ticket: #444 "Investigate: where the app leaks memory on long sessions".
Map #441 (v1.0.0 rearchitecture spec) — this feeds the spec; nothing here is executed.

**Method & honesty note.** This sandbox is headless (Docker, no display), so a
runtime profile of the long-lived Flutter desktop app was **not** possible.
Everything below is a **code-level audit** of the suspects named in the ticket
plus anything found. Every finding is therefore **audit-only**: the mechanism
is traced through the code, but the growth has not been observed at runtime.
Each finding states its own severity estimate. Nothing is marked
verified-by-runtime.

**The one structural fact that multiplies everything.** The app's four tabs
(Sessions / Orbs / Docker / Settings) live in a single `IndexedStack`
(`app/lib/ui/home_shell.dart:208`). An `IndexedStack` keeps **every** child
built and **every** child's `State` **alive**; switching tabs only flips the
`index` — it never disposes the non-visible tab. So the Sessions tab's detail
pane — the `StructuredSessionPanel`, a `StatefulWidget` holding the selected
session's full in-memory history — is **not torn down when you switch away
from Sessions**, and it is not torn down on a plain tab change at all. A
per-session growth therefore outlives the session on screen, for as long as
the app runs. Every finding below should be read against that: "outlives the
visible view" is literally true, because the view is never unmounted by a tab
switch.

---

## Top suspects (summary)

Ranked by (expected contribution to a long-session's RAM) × (confidence the
growth is real from the code):

1. **[HIGH] Structured-view history is never evicted** —
   `structured_view.dart:563` (`_messages`), grown unbounded by lazy
   older-page loads (`_loadOlder`, `:1862`) and by streaming, indexed by
   `_liveMessages`/`_liveTools`/`_needsSep*` (`:658/:672/:677/:680`), and kept
   alive by the `IndexedStack` (no dispose on tab switch). The loaded history
   holds every parsed `SessionMessage` with full text, reasoning, and every
   `ToolCall`'s `input`/`patch`/`error` strings. A long, tool-heavy session
   scrolled to the top pins its whole history in memory.
2. **[HIGH, bridge side] `OrbTaskService` task records grow forever** —
   `orb_task_service.dart:254` (`_tasks` list, appended on every spawn at
   `:476/:518`, loaded from `tasks.json` at `:1682`) is **never removed or
   capped**, and each record is also persisted to `~/.config/opencodebridge/
   tasks.json` (`_persist`, `:~1675`). Both heap and disk grow one entry per
   orb task the bridge has ever dispatched — directly proportional to bridge
   lifetime, not to live work.
3. **[MEDIUM] Per-rebuild full-history recompute driven by the turn timers** —
   `_rowProjections()` (`:3004`, called on every build at `:3035`) re-walks the
   whole `_messages` list (`computeTurnFooters` + a `turnFailureAt` per idle
   marker + one `RowProjection` per row) on **every** rebuild, and the
   `200ms` `_turnTick` (`:1128`) and `1s` `_retryPoll` (`:1144`) call
   `setState` on the whole panel for the lifetime of an active turn. This is
   mostly CPU/garbage churn (the reported **lag**) rather than a retained leak,
   but it is continuous while a turn runs and feeds the GC pressure of #1.
4. **[MEDIUM] Copy-on-write churn of the message list on every tool event and
   every 48ms delta flush** — `_setMessageAt` (`:1454`), `_ensureLiveMessage`
   (`:1398`), `_ensureToolCard`/`_updateToolCard` (`:1750/:1761`) rebuild the
   whole `_messages` list (and the touched message's `tools` list) per event;
   `_flushPending` (`:1487`) does it again on a `48ms` cadence during
   streaming. Retained size is the same as #1, but it allocates a fresh full
   list per event — a constant allocation rate that keeps the live list hot.
5. **[LOW-MED, several small unbounded maps]** per-session bookkeeping that
   accumulates one entry per session the bridge/app has ever seen and is never
   pruned on session close/delete:
   - bridge `TurnTracker._turns` (`turn_tracker.dart:34`);
   - bridge `CompositeOpencodeSessionService._owner` (`composite_service.dart:68`,
     populated by `_registerOwners` `:448`, removed only when an *orb* is
     dropped, `:440-445`);
   - app `EventsClient._lastSeq` (`events_client.dart:104`, preserved across
     reconnects by design, never pruned).
   Each entry is tiny, so these are bounded-by-session-count, not by
   session-length. Real, but a slow creep.
6. **[LOW] Bridge AFK run rows are never removed** — `AfkStore` (
   `afk_store.dart`) adds a row per admitted (repo, issue) via `addRun`
   (`:341`) and has **no `removeRun`**; rows persist to `afk.json`. Unbounded
   over a very long-lived AFK workflow.
7. **[LOW / not a leak]** the SSE plumbing itself is well-bounded: the
   `EventHub` holds no event history (it fans each frame out verbatim and
   drops, it does not buffer — `event_hub.dart:62-67`), per-orb upstreams are
   reconciled away when an orb stops
   (`composite_event_service.dart:142-147`), the `LlamaSpeedFeed` closes its
   `HttpClient` in a `finally` (`llama_speed_feed.dart:100-105`), the
   `ConnectionMonitor` opens and closes a fresh `HttpClient` per probe
   (`connection_monitor.dart:101-114`), and the markdown rows cache their style
   sheet so settled rows never re-parse (`structured_view.dart:4271-4324`).
   These were checked and are **not** leak suspects.

---

## Detailed findings

### F1 — Structured-view history is retained for the app's lifetime (not evicted)

**Where.** `app/lib/ui/structured_view.dart`:
- `_messages` (line 563): `List<SessionMessage>` — the loaded history.
- `_loadOlder()` (1843-1874): on scroll-up, prepends the next older page
  (`_messages = [...page.messages, ..._messages]`, 1862) with **no cap and no
  eviction** of the newest side. Once you have scrolled through a session's
  full history, the whole history is resident.
- `_switchToSession()` (870-925) clears `_messages` and the index maps, but
  only when the **selected session changes** — and only if the panel is
  actually rebuilt with a different `sessionId`.
- The index maps that keep every loaded message/tool reachable:
  `_liveMessages` (658, id → index), `_liveTools` (672, (msg,tool) → index),
  `_needsSep` / `_needsSepReasoning` (677 / 680). All re-seeded on every load
  (`_seedLiveMessages`, 1208-1234) but their size tracks `_messages` — they do
  not shrink it.

**What is retained and why.** Each `SessionMessage` (`model/message.dart:324`)
carries `text` (354), `reasoning` (359), and `tools` (371) where each `ToolCall`
(`message.dart:8`) carries `input` (35), `patch` (44), `error` (39) — all
`String`/`Object` payloads that can be large (a `write` tool's full file
content is stored as a synthesized patch, `ToolCall.writePatch`
`message.dart:147`; a `read`/`grep`/`execute` output rides `input`/`error`).
A long, agentic session that performed many large-file edits or read large
outputs therefore pins megabytes of strings in `_messages`, plus the
`_liveTools` keys (a `_ToolRef` record per tool call, structured_view.dart
~1741).

**Why it outlives the visible view.** The `IndexedStack` (home_shell.dart:208)
never disposes the Sessions tab on a tab switch, so the selected session's
`_messages` survives until you explicitly select a different session or the
app closes. For "a long session" (one user, one app, many turns, lots of
scrolling up), this is the dominant retained set.

**Severity: HIGH** (retained size is proportional to the selected session's
full history × payload size, and it is never freed while that session is
selected across the app's life).

**Fix sketch (structural, v1.0.0-friendly).** In the planned domain-based
restructure, the session *history* should be a paged, cacheable read owned by a
session-history domain object, not a field on a `State` that is never disposed.
Concretely: (a) give the in-memory history a bounded window — keep the current
turn + N older pages and evict the oldest fully-scrolled pages (the data is
always re-fetchable by cursor, `_oldestCursor` 730, so eviction is safe); or
(b) move the panel behind a `AutomaticKeepAliveClientMixin: false` / a
dispose-on-deselect so selecting another session or leaving the tab drops the
history. Both are small and local to the session-view domain module.

---

### F2 — Bridge `OrbTaskService` task records (heap + `tasks.json`) grow forever

**Where.** `app/lib/bridge/orb/orb_task_service.dart`:
- `_tasks` (254): `List<OrbTask>` newest-first.
- Appended on every spawn: `_tasks.insert(0, refused)` (476),
  `_tasks.insert(0, dispatched)` (518); loaded from disk at startup
  (`_load`, 1682).
- **No removal and no cap anywhere** in the file: there is no
  `remove`/`removeWhere`/cap on `_tasks`. The completion watcher
  (`_watch`, 1144-1165) stops *polling* a task once it is settled-and-delivered
  (`_owesWork`, 1139), but it does **not** remove the record from `_tasks`.
- Every record is persisted in full: `_persist` (1664) writes
  `file.writeAsStringSync(... [for (final task in _tasks) task.toJson()])`
  to `~/.config/opencodebridge/tasks.json` (the file, declared at :167). `OrbTask` carries
  the full `task` text and `summary` (`orb_task.dart:193/:201`), so each record
  is non-trivial in size.

**What is retained and why.** One heap entry *and* one on-disk entry per orb
task the bridge has ever dispatched (or that was admitted and refused). They
accumulate for the bridge's entire life and are only ever re-read, never
pruned. This is growth proportional to **bridge lifetime / number of dispatched
orbs**, independent of any single session — so it keeps climbing across a long
session exactly as reported.

**Severity: HIGH (bridge process + disk)**. The bridge is the long-lived
process in server mode; this is the clearest unbounded, monotonic growth found
on the bridge side, and it is visible on disk (`tasks.json`), which makes it
the easiest to confirm at runtime later.

**Fix sketch.** Add a retention policy to the orb-task domain module: keep
records for live/owed tasks (the watcher's `_owesWork` set) and archive or
delete settled-and-delivered tasks beyond a bounded window/count (the durable
"owed"/"once-sent" facts that a restart needs are the only state that must
survive — `deliveryOwed`/`fallbackSent`, orb_task.dart; the watcher restores
plans from those facts, `planFor` ~1523). A bounded, GC-able task list plus a
pruned `tasks.json` (rewrite on prune) is a small, self-contained change to the
task domain and does not touch the event plumbing.

---

### F3 — Per-rebuild full-history recompute driven by the turn timers (lag)

**Where.** `app/lib/ui/structured_view.dart`:
- `_rowProjections()` (3004) → `computeRowProjections` (row_projection.dart:201)
  walks the **whole** `_messages` list: `computeTurnFooters` (turn_stats.dart:309)
  + a `turnFailureAt` per `idle` marker (row_projection.dart:212-216) + one
  `RowProjection` per row. Called **on every build** (3035).
- The active-turn timers force a full-panel `setState` continuously:
  `_turnTick` at `200ms` (`_startTurnTick`, 1126-1131) and `_retryPoll` at `1s`
  (1142-1147, which additionally re-fetches the turn, `_pollRetry` 1164). Both
  run for the entire lifetime of an active turn and are only stopped on the
  turn-end normalize.

**What happens and why.** While a turn is active, every 200ms the whole panel
rebuilds, re-running `computeTurnFooters` (an O(history) walk that, for a
marker-less first turn, can scan back through the whole loaded list) and
re-projecting every row. This is CPU work, not retained memory — it is the
**lag** half of the symptom and the garbage generator that keeps F1's list hot
for the GC.

**Severity: MEDIUM** (continuous CPU/GC during active turns; scales with
loaded-history size, so it compounds F1).

**Fix sketch.** Decouple the ticking live footer from the row projection:
drive only the single live footer row (and the cost bar) from the tick, and
make the per-row projections a cached derivation that is invalidated only when
`_messages` identity/content actually changes, not on every clock tick. In the
restructure this is exactly the kind of "pure derivation recomputed on demand"
that a domain module should own behind a cache key rather than being recomputed
in `build` per frame.

---

### F4 — Copy-on-write churn of the message list per event / per 48ms flush

**Where.** `app/lib/ui/structured_view.dart`:
- `_setMessageAt` (1454): `List<SessionMessage>.of(_messages)..[index] = m` — a
  fresh full list per call.
- `_ensureLiveMessage` (1398): appends by copying the whole list.
- `_ensureToolCard` (1750) / `_updateToolCard` (1761): copy the message's
  `tools` list (`List<ToolCall>.of`) and re-wrap the message — per tool event.
- `_flushPending` (1487-1524): on a `48ms` timer during streaming, re-applies
  all buffered deltas, calling `_setMessageAt` for each in-flight message —
  i.e. a full-list copy per message per flush.

**What happens and why.** Retained size is the same list as F1, but the
*allocation rate* is high: every `session.tool.*` event and every 48ms
streaming flush allocates a new full `List<SessionMessage>` (plus per-message
`tools` lists and `ToolCall` copies via `_rebuildTool`, 1774). This is
transient (the old lists are GC-able), so it is not a leak by itself — but it
is a constant churn that, combined with the retained history (F1) and the
per-rebuild projection (F3), produces the sustained pressure/lag on a long
streaming session.

**Severity: MEDIUM** (allocation-rate / GC-pressure contributor).

**Fix sketch.** Make the in-flight update path in-place where the list is
mutable: hold `_messages` as a growable list the panel owns and mutate the
single affected message (and its one tool) in place instead of copying the
whole list, reserving the copy-on-write only for the immutable pages that come
back from the paged read. This is a local change to the view's live-update
path and is orthogonal to the domain restructure.

---

### F5 — Small per-session bookkeeping that is never pruned on close/delete

These are each one tiny entry per session the bridge (or app) has ever seen;
they grow with the **number of sessions**, not session length, so the creep is
slow, but none is pruned on `session.deleted` / `session.closed`:

- **Bridge `TurnTracker._turns`** — `app/lib/bridge/events/turn_tracker.dart:34`,
  `Map<String, _Turn>`; `_turns.putIfAbsent(sessionID, _Turn.new)` in `write`
  (52) with **no removal** on any terminal/close event. The tracker is a
  long-lived `EventConnection` on the hub (wired at
  `bridge_server.dart:552-553`) for the bridge's whole life.
- **Bridge `CompositeOpencodeSessionService._owner`** —
  `app/lib/bridge/sessions/composite_service.dart:68`,
  `Map<String, String>` (session id → orb id). `_registerOwners` (448) does
  `_owner[session.id] = orbId` on every list pass; entries are removed only in
  `_reconcileUpstreams` when an **orb** is dropped (440-445), and host sessions
  never enter it. A session deleted while its orb stays alive keeps its entry
  until that orb drops.
- **App `EventsClient._lastSeq`** — `app/lib/client/events_client.dart:104`,
  `Map<String, int>` keyed by durable aggregate id (session id); deliberately
  preserved across reconnects (documented, 102-103) and never pruned. It is
  owned per-tab and dies with the client on `disconnect` (133-140), so it is
  bounded by the tab's life, but within that it is one entry per session seen.

**What is retained and why.** One small object per historical session, on the
bridge (F5a/F5b) for as long as the bridge runs, or on the app's event client
(F5c) for as long as that tab's client is connected. Individually negligible;
the note is that the bridge-side two (F5a/F5b) have **no** prune path at all,
which is the same shape as F2 (accumulate, never remove).

**Severity: LOW-MED** (slow creep, bounded by total sessions not by session
length).

**Fix sketch.** These map cleanly onto the planned event/bridge domain: the
session-identity set is the same set the home list and the order store already
observe, so a single "session left" signal (the existing
`session.deleted`/`session.closed` events that `OrderStoreCleanup` already
consumes — `sessions/order_cleanup.dart:26-48`) should also drive
`TurnTracker` and the composite `_owner` to drop the id. One shared
session-lifecycle subscription pruning all three is small and structural.

---

### F6 — Bridge AFK run rows are never removed

**Where.** `app/lib/bridge/afk/afk_store.dart`: `addRun` (341) writes a row per
(repo, issue); `updateRun` (365) rewrites it. There is **no `removeRun` /
prune** — the store's only deletions are of the whole file when the map empties
(478-484). Rows persist to `~/.config/opencodebridge/afk.json`. The run service
(`afk_run_service.dart:381/464`) walks `allRuns()` every poll pass.

**What is retained and why.** One row per issue ever admitted to the AFK
workflow, in both heap (re-read each pass) and on disk, for the bridge's life.
AFK is a specific workflow so the growth is gated on its use, but it is
unbounded in principle and has no retention.

**Severity: LOW** (workflow-gated; same accumulate-never-remove shape as F2).

**Fix sketch.** Give the AFK run store a terminal-row retention: a `done`/
`failed` row whose PR has settled can be archived beyond a bounded window.
Local to the AFK domain module.

---

### F7 — Checked and NOT leak suspects (so the spec can dismiss them)

Verified during the audit to be bounded or self-released:

- **`EventHub` keeps no event history.** It fans each verbatim `data:` frame to
  live connections and drops on `done` (`event_hub.dart:47-54, 62-67`); it
  stores no ring buffer / list of past events. `HttpEventConnection` cancels its
  keep-alive `Timer` and closes the response on `close`/`_markGone`
  (`event_hub.dart:159-177`).
- **Per-orb event upstreams are reconciled away.** `CompositeOpencodeEventService`
  removes a stopped orb's upstream and cancels its subscription
  (`composite_event_service.dart:142-147`); `close()` cancels all timers,
  subscriptions, and the controller (179-197). Bounded by live orbs.
- **`LlamaSpeedFeed`** closes its `HttpClient` in a `finally`
  (`llama_speed_feed.dart:100-105`) and is emitted through the hub with a
  `_minEmitGap` throttle; its `_prefill/_decode/_lastPhase` are scalars.
- **`ConnectionMonitor`** opens a fresh `HttpClient` per probe and closes it in
  `finally` (`connection_monitor.dart:101-114`); the periodic `Timer` is
  cancelled in `disconnect`/`dispose` (66-71, 118-122). The re-probe behavior
  (`reprobe`, 58-63) is a one-shot extra tick, not an accumulating timer.
- **Markdown rows cache their style sheet** so a settled row re-parses never
  again (`structured_view.dart:4271-4324`, issue #415) — so the list's retained
  memory is the model objects (F1), not re-parsed ASTs.
- **Home-list app state is pruned.** `HomeListState._positions` is cleared on
  each authoritative read and `_unread` is reconciled against the rows
  (`home_list_state.dart:108-113, 596-601`); both are bounded by the visible
  list.
- **`OrbTaskService` idle/missing clocks** (`_idleSince`, `_missingSince`,
  248-251) are pruned per pass and on settle (1234-1286, 1334); only `_tasks`
  (F2) and `_plans` (one per settled task, ~268) accumulate — `_plans` is
  bounded by the same never-pruned `_tasks`.
- **`OpencodeHttpService._contextLimits`** (opencode_http_service.dart:289) is a
  one-shot cached model registry, bounded by model count.

---

## Cross-cutting observations for the v1.0.0 spec

1. **The `IndexedStack` keep-alive is the amplifier.** It is arguably a correct
   UX choice (state survives a tab switch), but it converts every
   per-selection/per-session in-`State` retention into app-lifetime retention.
   The restructure should make "what outlives the visible view" an explicit
   property: session *history* and per-session *live state* should be owned by
   domain objects with explicit dispose/eviction, not by `State` fields that
   only clear on session change.

2. **"Accumulate, never remove" is the recurring bridge-side shape** (F2 tasks,
   F5a/F5b session maps, F6 AFK rows). A single shared **session/task
   lifecycle** subscription (the same `session.deleted`/`session.closed` signal
   the order store already uses) plus a bounded retention per store would cover
   all of it. This is a natural seam for the domain-based restructure.

3. **The per-frame work in the structured view (F3) and per-event list copying
   (F4)** are the lag/pressure contributors and both reduce to "cache a pure
   derivation + mutate in place" — small, local wins that do not depend on the
   bigger restructure and could be carried as targeted v1.0.0 fixes on their
   own.

4. **Verification follow-up (when a display is available):** F2 is the cheapest
   to confirm at runtime (watch `~/.config/opencodebridge/tasks.json` size and
   the bridge's RSS over a session that dispatches orbs); F1/F3 are confirmed by
   a Flutter memory profile of the app held on a long, tool-heavy session with
   heavy scroll-up, sampling heap after tab-switching away from and back to
   Sessions.
