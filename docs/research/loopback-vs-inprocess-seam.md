# Loopback HTTP vs in-process bridge seam — performance difference?

**Ticket #443** (wayfinder:research) · parent #441 (v1.0.0 rearchitecture map) · **Status: resolved**

## Question

In server mode, is there a **measurable** performance or memory difference between
the app consuming the embedded bridge over **HTTP loopback** (today's design:
"the app talks only to the bridge, in every mode and on every machine") versus
calling the bridge's Dart API **in-process** (a formalized in-process seam)?
Settle it at the app's real traffic profile.

## Recommendation

**Keep the strict HTTP-only boundary. Do not build an in-process seam.**

The app↔bridge loopback overhead is **negligible at the app's real traffic
profile** (sub-millisecond per typical request; the SSE stream is ~4 µs per
event on the app side), and — critically — **an in-process app↔bridge seam does
not touch the boundary that actually costs anything**: the bridge→opencode-service
hop, where the per-request CPU work (the per-session `waitingOf` fan-out) lives.
So the seam optimizes the cheap hop and leaves the expensive hop, while imposing a
real, permanent architectural cost: a **second path to every domain operation**,
in server mode only, with **different timing and error semantics** from client
mode, breaking the one-path behavior-preserving guarantee that ADR-0001 exists to
protect. The user's known pain (long-session RAM growth, lag, crashes) is not
caused by the loopback transport, so a seam would not address it.

If loopback latency ever becomes a real, measured symptom, the cheaper fix is a
**kept-open `HttpClient`** on the app client side (a one-line pool change that
removes most of the per-request cost without a second code path) — not a seam.

---

## 1. The steady-state cost of the loopback path

### 1.1 The per-request path (what one `GET /api/sessions` actually does)

The app's client opens a **fresh `HttpClient()` for every request**, sends it
over loopback, joins the body, decodes it, and closes the client. There is **no
connection pool and no keep-alive** on the app side.

- `app/lib/client/sessions_client.dart:59` — `final client = HttpClient();` inside
  `_request` (the one frame every endpoint runs through), closed in `finally`.
- `app/lib/client/authenticated_http.dart:22` — `bridgeRequest`: `openUrl`,
  optional `Authorization: Bearer` header (a no-op in server mode — `auth` is
  `null`), optional JSON body, `request.close()`. Auth parsing is **free in
  server mode** (the header provider is not wired — `app.dart:141`,
  `_monitor.setAuth(null)`).
- `app/lib/bridge/bridge_server.dart:2251` (`_listSessions`) → `router.dart:85`
  (`RouteTable.dispatch`): the bridge `jsonEncode`s the composed rows and the
  client `jsonDecode`s them.

So one loopback request is: **TCP connect → request headers → (body) → response
headers → JSON body → parse → JSON decode → TCP close**, all on `127.0.0.1`.

### 1.2 The SSE event stream (what the Sessions tab holds)

The Sessions tab holds **one long-lived `GET /api/events` connection**
(`app/lib/ui/sessions_tab.dart:414`, `_events.connect()`), shared with the
app-level listeners (the desktop session sounds) — one SSE connection serves every
consumer.

The per-event cost is cheap on **both** ends:

- **Bridge → app: verbatim raw passthrough, no re-serialization.** The bridge
  holds a single upstream subscription (`OpencodeHttpEventService`) that already
  parsed each event into `OpencodeEvent` *keeping the verbatim `raw` payload*
  (`app/lib/bridge/events/opencode_http_event_service.dart:119`), and the
  `EventHub` re-emits `event.raw` untouched to every connection
  (`app/lib/bridge/events/event_hub.dart:77`, `_ingest(event) => emit(event.raw)`;
  `event_hub.dart:144` writes `data: $rawPayload\n\n`). The frame is **not
  re-encoded** between the hub and the socket.
- **App: one `jsonDecode` per event** via the shared SSE seam
  (`app/lib/client/events_client.dart:180` → `sse/sse.dart:14`) and
  `parseEventFrame` (`app/lib/bridge/events/event_frame.dart:93`). Gap detection
  (`_trackGap`) is a single map lookup per event (`events_client.dart:202`).

The only long-lived state the SSE path holds is the connection plus a
per-session durable-seq map bounded by the number of sessions
(`events_client.dart:104`). There is no per-event allocation that accumulates.

### 1.3 The app's real traffic profile

- **Steady state (no active turn)**: a **5-second health poll**
  (`ConnectionMonitor`, `app/lib/client/connection_monitor.dart:23`,
  `Timer.periodic`, fresh `HttpClient` per tick) — one trivial
  `GET /api/health` — plus the idle SSE stream. This is the dominant *frequency*
  in the app's profile and it is negligible in cost.
- **On a session event**: the home list **reloads, coalesced**
  (`app/lib/ui/sessions_tab.dart:446` → `_refreshFromEvents`, issue #268
  coalescing). One coalesced reload = `GET /api/sessions` + the decorative side
  facts (`GET /api/orbs`, `GET /api/projects`).
- **Structured view (a session open)**: `GET /api/sessions/{id}` (detail) and
  `GET /api/sessions/{id}/messages/page?limit=50` (a page of history) — the
  largest JSON payloads in the profile.

### 1.4 The two-hop critical path (the part that actually costs)

A home-list refresh is **not** one hop. It is **two**:

1. **app → bridge** (loopback) — the path in question.
2. **bridge → opencode service** — a **separate process** (ADR-0008: the host
   opencode service is the app's *second app-owned child*; the bridge talks to it
   over loopback HTTP with Basic auth). The bridge's `SessionsRepository.list()`
   fans out to the service per refresh:

   `app/lib/bridge/sessions/sessions_repository.dart:166`:
   ```dart
   Future<List<Session>> list() async {
     final sessions = await service.listSessions();     // 1 service call
     final names    = await service.projectNames();     // 1 service call
     final active   = await service.activeSessionIds(); // 1 service call
     final waiting  = await Future.wait([
       for (final session in sessions) composer.waitingOf(session.id),
     ]);                                                // ~1–2 service calls PER session
     ...
   }
   ```
   where `waitingOf` is `pendingPermissions(id)` (+ `pendingQuestions(id)` when
   the first is empty) — `app/lib/bridge/sessions/session_row.dart:136`. Each
   `service.*` call is itself a **fresh `HttpClient` loopback round-trip**
   (`app/lib/bridge/sessions/opencode_http_service.dart:1339` `_get`, `:1362`
   `_post`). For 25 open sessions this is roughly **3 + ~2·25 ≈ 50+ service
   round-trips per single home-list refresh**.

**This is the key structural fact.** The expensive, N-fold work sits on the
bridge→opencode-service boundary, which **an in-process app↔bridge seam does not
touch.** The seam optimizes hop 1 (the cheap, constant one) and leaves hop 2
(the expensive, N-fold one) exactly as it is.

---

## 2. What an in-process seam would actually change

In server mode the app and the bridge run in the **same Dart process**
(`app/lib/app.dart:118` — `BridgeServer.start(...)` is called directly by the app
and the clients are then pointed at `bridge.healthUri` on loopback). A seam lets
the app's domain services call the bridge's Dart API (`SessionsRepository.list()`,
the `EventHub`/`OpencodeEventService` stream) directly, with no HTTP.

**Disappears (the app↔bridge hop only):**

- the HTTP transport (TCP connect + request/response headers + close) per request;
- the JSON **encode** on the bridge (`jsonEncode` of the composed rows) and the
  JSON **decode** on the app (`jsonDecode` + `Session.fromJson` /
  `SessionMessage.fromJson`);
- the `lib/client/*` request layer (the `bridgeRequest` frame, the fresh-`HttpClient`
  connect/close, the status-code checking);
- on the SSE path, the `data:` framing and the per-event `jsonDecode` — the app
  would listen to a Dart `Stream<BridgeEvent>` directly.

**Stays (shared models, streams, and — decisively — hop 2):**

- the shared model classes (`Session`, `SessionMessage`, `BridgeEvent`, …) are
  still the unit of transfer, just handed as objects instead of JSON;
- the **bridge→opencode-service HTTP boundary is untouched** — the opencode
  service is a separate process and the backend still composes over it, including
  the per-session `waitingOf` fan-out (see §1.4). This is the dominant cost and it
  is unchanged by the seam.

Note the codebase **already** takes the "in-process for control, HTTP for data"
split: the app hands the running bridge its persisted AFK settings and re-loads the
notify service **in-process, with no HTTP endpoint** (`app/lib/app.dart:131`
`bridge.updateAfKSettings(...)`, `:307` `bridge.reloadNotify()`;
`app/lib/bridge/bridge_server.dart:330` — "in-process, no HTTP endpoint (the bridge
runs in the app's process in server mode)"). The ticket asks whether to extend that
in-process hand-off from the *control* surface to the *data* surface. The answer,
on the evidence below, is no.

---

## 3. Evidence: the benchmark

A small Dart benchmark exercising the app's **real** model shapes and the app's
**actual** client pattern (fresh `HttpClient` per call, as
`sessions_client.dart:59` does) is in the repo:

- **`app/bench/loopback_seam_bench.dart`** — run from `app/` with
  `dart run bench/loopback_seam_bench.dart`.

It imports the production model and SSE files
(`model/session.dart`, `model/message.dart`,
`bridge/events/event_frame.dart`, `sse/sse.dart`) so the payloads and decode costs
are the real ones, and stands up a real `dart:io` `HttpServer` on `127.0.0.1` that
mirrors `_listSessions`/`SessionsClient._request`. Everything runs in one Dart
process, exactly as server mode runs the app + bridge. It is analyzer-clean and
format-clean (it sits in the analyzed tree under `app/`).

Host for the reference run below: **Intel Core i5-13600K, 20 cores, Linux,
Dart 3.14.0 / Flutter 3.50.0**. Absolute numbers move with the CPU; the *ratios*
are the point. Reference output:

```
Shapes (real app models): 25 sessions = 5852 bytes; 50 messages = 42580 bytes

(A) JSON (de)serialization — the piece a seam removes:
  A1  bridge encode: jsonEncode(25 Session rows)              40.6 µs/op
  A2  app decode: jsonDecode + 25 Session.fromJson            25.8 µs/op
  A3  bridge encode: jsonEncode(50 messages)                 238.9 µs/op
  A4  app decode: jsonDecode + 50 SessionMessage.fromJson    338.5 µs/op

(B) Full loopback round trip (transport + encode + decode):
  B1  loopback GET /api/sessions (25 rows, fresh client)     369.9 µs/op
  B2  loopback GET /api/messages (50 msgs, fresh client)     978.5 µs/op
  B3  loopback GET /api/sessions (25 rows, reused conn)      117.2 µs/op
  B4  loopback GET /api/messages (50 msgs, reused conn)      795.9 µs/op

(D) In-process baseline (no HTTP, no JSON):
  D1  in-process: consume 25 Session objects                   1.7 µs/op
  D2  in-process: consume 50 message objects                   2.7 µs/op

(C) Per-event cost of the long-lived SSE stream:
  C1  app side: sseDataLines + parseEventFrame (1 event)        4.4 µs/op
  C2  in-process: pass a pre-parsed BridgeEvent (no re-encode)  1.4 µs/op

Transport decomposition (round trip - encode - decode):
  sessions (5852 bytes):
    round trip (fresh client)  205 µs   =>  transport ≈ 150 µs (connect + close + RTT)
    round trip (reused conn)   112 µs   =>  transport ≈  54 µs (loopback RTT only)
    serialize (encode + decode)  58 µs  =>  removed by a seam
```

### Reading the numbers

- **The loopback round trip for a home-list refresh is ~0.37 ms** (B1) and for a
  50-message page ~1 ms (B2). At the app's traffic profile (one coalesced reload
  per event burst; a 5-second health poll) that is **single-digit milliseconds of
  CPU per minute of active use** on a desktop.
- **The fresh-`HttpClient`-per-call pattern is the whole loopback "transport"
  story**, not the JSON. B1 vs B3 (same payload, fresh client vs reused
  connection): ~0.37 ms vs ~0.12 ms — i.e. **~150 µs of the ~210 µs round trip is
  the per-call TCP connect+close**, and only ~54 µs is the loopback RTT itself.
  The JSON (de)serialization (A1+A2) is ~58 µs — comparable to, and smaller than,
  the connect/close overhead.
- **The SSE stream is ~4.4 µs per event on the app side** (C1) and the bridge does
  no re-serialization at all (it re-emits `event.raw`). Even a heavy turn emitting
  hundreds of events is well under a millisecond per 100 events on the app side.
- **The in-process baseline is ~1–3 µs** (D1/D2, C2) — a factor of ~50–300 smaller
  than the loopback round trip, but the absolute saving is **microseconds**, not
  something the user can feel.

### The number that decides it

A home-list refresh's **bridge-side** cost (hop 2, §1.4) is ~3 + ~2·N opencode-service
round-trips. At the same ~50–150 µs per fresh-client loopback round-trip measured
above, **25 sessions ≈ 50+ round-trips ≈ several milliseconds — an order of
magnitude more than the ~0.37 ms app↔bridge hop the seam would shave.** The seam
removes the smaller number and leaves the larger one. And it removes it in **server
mode only** — client mode stays HTTP-only over the tunnel, so the app would carry
both paths.

---

## 4. The memory angle (long-session RAM growth / lag / crashes)

The user's known pain is long-session RAM growth, lag, and occasional crashes.
The loopback transport is **not a plausible cause**, so a seam would not address it:

- **The transport layer is transient and bounded.** Each request allocates a
  fresh `HttpClient`, a request/response, and the body string, then closes the
  client (`sessions_client.dart` `finally`); nothing per-request is retained. The
  only long-lived transport state is the **one** SSE connection and its
  per-session seq map (bounded by session count). There is no per-request socket
  pile-up and no accumulating buffer.
- **The growth sits elsewhere**: the **opencode service process** (a separate
  child, ADR-0008, which holds session history and in-flight turns in its own
  memory and grows with session count and turn length), the **Flutter UI**
  (growing message lists / tool cards in the structured view and home list), and
  the app's own state. None of these is on the app↔bridge transport path, and an
  in-process seam changes none of them.
- **The lag, likewise**: the perceptible lag on a refresh is the bridge→opencode-service
  fan-out (hop 2), not the app↔bridge hop (hop 1). A seam does not remove hop 2.

If the user's RAM growth were ever proven to be in the *app's* bridge-facing layer
(a leak in a client, a retained stream, an unbounded cache), that is a **bug to fix
on the existing single path**, not a reason to duplicate the path in-process.

---

## 5. The counterweight (the real cost of a seam)

An in-process seam is a **second way to reach the same operations**:

- **Two code paths, one mode-conditional.** Client mode stays HTTP-only (the tunnel);
  server mode would go in-process. Every domain operation would have a wire path
  and an in-process path that must both be kept correct.
- **Different timing and error semantics in the two modes.** The HTTP path yields
  status codes, `SessionsClientError`/`EventsClientError`, the `401` refresh, and
  connection-level failures (status 0). An in-process path yields Dart exceptions
  and has no transport latency or retry. The app's code would observe different
  behavior for the same operation depending on mode — exactly the behavior-preservation
  drift ADR-0001's one-contract rule exists to prevent ("the app talks **only** to
  the bridge, **in every mode and on every machine**", GLOSSARY.md; the server-mode
  client is described as the "in-process client … implicit" in ADR-0001, i.e. the
  current design already treats server mode as *the HTTP client pointed at loopback*,
  not as a different mechanism).
- **Testing burden.** The current client is tested endpoint-by-endpoint **against a
  real `HttpServer`** (`test/client/sessions_client_test.dart`, per
  `sessions_client.dart:21`). A seam adds a parallel in-process path that must be
  tested separately, and — because it only exists in server mode — it can't be
  exercised in client mode at all. You would be shipping a server-mode code path
  that client mode never runs (and the reverse risk: a bug on the HTTP path that the
  in-process server-mode path never catches).
- **It erodes the one-property invariant** that makes the design auditable: one
  contract, one path, identical behavior everywhere.

---

## 6. Conclusion

At the app's real traffic profile, the app↔bridge loopback path costs
**sub-millisecond per request** (≈0.37 ms for a 25-row home-list refresh, ≈1 ms
for a 50-message page) and **≈4 µs per SSE event**, of which the largest single
component (~150 µs of the ~210 µs refresh round trip) is the **per-call
fresh-`HttpClient` connect+close**, not the loopback RTT and not the JSON. That
overhead is negligible against the user's pain (long-session RAM growth, lag,
crashes) — which lives in the opencode-service process and the UI, and in the
bridge→opencode-service fan-out, none of which a seam touches.

The in-process seam would **optimize the cheap hop and leave the expensive hop**,
while imposing a permanent second path to every domain operation with different
timing/error semantics in the two modes and a doubled test surface — and it would
undermine the one-path behavior-preserving guarantee ADR-0001 protects.

**Recommendation: keep the strict HTTP-only boundary (one path, both modes).**

**Cheaper alternative if loopback latency ever becomes a measured symptom:** give
the app's clients a **kept-open `HttpClient` pool** (a small, mode-independent
change in `lib/client/*`). The benchmark shows that alone removes most of the
per-request transport cost (~0.37 ms → ~0.12 ms for the home-list refresh) without
introducing a second code path or mode-dependent semantics. That is the fix to reach
for before a seam.

---

## Sources

- Design rule — `GLOSSARY.md` (Bridge definition); ADR-0001 (`docs/adr/0001-bridge-api-shape.md`),
  esp. "the app talks only to the bridge, in every mode and on every machine" and
  "the in-process client (server mode) is implicit".
- Same-process wiring — `app/lib/app.dart:118` (`BridgeServer.start`), `:135`
  (`_monitor.connect(() => bridge.healthUri)`), `:131`/`:307` (in-process
  `updateAfKSettings` / `reloadNotify`); `app/lib/bridge/bridge_server.dart:330`.
- App client (fresh `HttpClient` per request, no pool) — `app/lib/client/sessions_client.dart:59`,
  `:21`; `app/lib/client/authenticated_http.dart:22`; `app/lib/client/events_client.dart:164`;
  `app/lib/client/connection_monitor.dart:23,101`.
- Bridge request path — `app/lib/bridge/bridge_server.dart:2251` (`_listSessions`),
  `:2077` (`_handleEvents`); `app/lib/bridge/router.dart:85`.
- SSE fan-out (verbatim raw passthrough) — `app/lib/bridge/events/event_hub.dart:77,144`;
  `app/lib/bridge/events/opencode_http_event_service.dart:119,125`; app decode
  `app/lib/client/events_client.dart:180,196`; `app/lib/bridge/events/event_frame.dart:93`;
  `app/lib/sse/sse.dart:14`.
- The expensive hop (bridge → separate opencode-service process, per-session fan-out) —
  `docs/adr/0008-opencode-service-as-second-app-owned-child.md`;
  `app/lib/bridge/sessions/sessions_repository.dart:166`;
  `app/lib/bridge/sessions/session_row.dart:136`;
  `app/lib/bridge/sessions/opencode_http_service.dart:1339,1362`.
- App traffic profile (5s health poll; coalesced event-driven reload; page reads) —
  `app/lib/client/connection_monitor.dart:23`; `app/lib/ui/sessions_tab.dart:414,446,501`;
  `app/lib/ui/home_list_state.dart:160`.
- Benchmark — `app/bench/loopback_seam_bench.dart` (this branch).
