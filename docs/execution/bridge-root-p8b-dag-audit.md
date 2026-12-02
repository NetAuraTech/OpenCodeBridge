# Bridge root P8b — inter-domain DAG audit (issue #463)

This is the DAG audit ticket #463 requires to land: every import in
`app/lib/bridge/<domain>/` that crosses into a sibling domain (or core) is
listed with its classification, and the result is stated — the
inter-domain graph is **acyclic with zero sibling-implementation (d) edges**,
and the root is the only place a concrete of one domain is injected into
another.

## Classification vocabulary

| Class | Meaning | Permitted? |
|-------|---------|------------|
| **(a) core** | Into `bridge/core/` — the bottom layer: `http/` (router + transport), `opencode/` (the shared upstream service), `host_paths.dart` (host path facts), `host_process.dart` (host process/port facts). Every domain may import core; core imports no domain. | Always |
| **(b) model** | Into the shared pure-data layer outside `lib/bridge/` (`lib/sessions/model/`, `lib/orbs/model/`, `lib/docker/model/`, …): data classes, enums, and pure parsers/composers over them — no services, no I/O beyond decoding a payload. | Always (shared leaf layer) |
| **(c) contract** | Into a sibling's **contract/seam** file: `*_contract.dart`, or the named seams `AfkSpawnGate` (`afk_spawn_gate.dart`), `OrbUpstreamSource` (`orb_upstream_source.dart`), `EventPublisher` (`event_publisher.dart`), `TunnelApi` (`tunnel_api.dart`) — plus the three seams this ticket extracts (§Fixes). The file holds the type plus its meaning, never the shell-out/behavior that produces it. | Always (ADR-0010) |
| **(d) sibling-implementation** | Into a sibling's concrete implementation (service, repository, hub, tracker, http module) outside the contract layer. | **Violation** — fixed or documented per edge. |

`bridge/health.dart` is **root-owned** (kept at the root per #462/#463: it is
cross-domain and belongs to the composition root), so an import of it is not a
domain edge. `bridge_server.dart` (the root) is excluded from the table by
definition — it is the one place allowed to touch every concrete.

## Intra-bridge audit (the behavioral graph)

Raw edge count at audit time: **73 intra-bridge cross-domain imports** (all
classified below) plus **74 imports into the shared pure-data model layer**
outside `lib/bridge/` (§b).

### (a) core — 37 edges

| Importer → core file | Domain(s) importing |
|----------------------|---------------------|
| `core/opencode/opencode_service.dart` (the shared upstream service) | afk, docker, orb, sessions (+ the root) |
| `core/opencode/opencode_cli.dart`, `opencode_http_service.dart` | orb, sessions |
| `core/http/router.dart` | docker, events, fs, notify, orb, sessions, tunnel (route tables) |
| `core/http/event_connection.dart` | docker (log-stream SSE), notify (push dispatcher), sessions (order cleanup), events (the hub itself) |
| `core/host_paths.dart` (`homeDirectory`, `isAbsolutePath`) | afk, events, fs, orb, sessions, tunnel |
| `core/host_process.dart` (`PortHolder`, `hostKillPid`, `hostPidAlive`, …) | tunnel |

### (b) model — shared pure-data layer (outside `lib/bridge/`)

| Model file | Imported by (bridge domains) |
|------------|------------------------------|
| `sessions/model/command.dart` (`OpencodeCommand`, `ModelOption`) | core, orb, sessions |
| `sessions/model/event_frame.dart` (`Durable`, `parseEventFrame`) | events, notify, sessions |
| `sessions/model/opencode_event_types.dart` (`OpencodeEventType`) | events, notify, sessions |
| `sessions/model/message.dart`, `permission.dart`, `question.dart` | core, sessions |
| `sessions/model/session.dart`, `session_detail.dart` | orb, sessions (+ core for detail) |
| `sessions/model/cancel_dedup.dart` | notify |
| `orbs/model/orb.dart`, `orb_state_machine.dart` | events, orb |
| `docker/model/container.dart`, `compose_project.dart` | docker |
| `notify/deep_link.dart`, `notify_kind.dart` | notify, orb |
| `notify/model/firebase_service_account.dart` | notify |
| `afk/model/afk_settings.dart`, `repo_identity.dart` | afk |
| `tunnel/model/tunnel_report.dart`, `tunnel_setup.dart` | tunnel |
| `core/net/sse.dart` | events |

Each is a data class / enum / pure composer (verified: `toJson`/`fromJson`,
`==`/`hashCode`, `copyWith`, parse helpers — no services, no I/O beyond
decoding). This layer is shared by the client half (`lib/client/**`) as well,
which is why it sits outside `lib/bridge/`.

### (c) contract — 36 edges

| Seam / contract file | Consumed by (sibling domains) |
|----------------------|-------------------------------|
| `events/event_publisher.dart` (`EventPublisher`) | afk, docker, orb, sessions |
| `events/bridge_event.dart` (value: event-type constants + JSON builder) | afk, docker, notify, orb, sessions |
| `events/orb_upstream_source.dart` (`OrbUpstreamSource` + `OrbUpstream`/`UpstreamVerdict` value types) | orb (producer side), sessions |
| `sessions/sessions_repository_contract.dart` | afk, docker, orb |
| `orb/orb_move_contract.dart` (`OrbMoveContract` + the 7 move error types) | sessions |
| `docker/docker_repository_contract.dart` (repository + CLI seams `DockerRunner`/`DockerSpawner`, `DockerCliResult`, `DockerProcess`, `DockerLogStream`, `DockerUnavailableError`, `DockerNotFoundError`, `ComposeNotFoundError`) | orb, sessions |
| `afk/afk_spawn_gate.dart` (`AfkSpawnGate` value type) | orb |
| `notify/notify_service_contract.dart`, `notify/delivery_policy.dart` (value enums) | orb |
| `sessions/session_row.dart` (pure composer over models) | orb |
| `events/turn_tracker_contract.dart` (`TurnTrackerContract` — extracted by this ticket) | sessions |

The three value-type files `bridge_event.dart`, `delivery_policy.dart`, and
`session_row.dart` are classified (c)-equivalent **shared value/contract
leaves**: pure event-type constants + a JSON builder, pure data enums, and a
pure composer over models — no domain implementation behavior, no I/O. The
one-way directions into them (`afk → events`, `orb → sessions`, `orb →
notify`) match the design stated in `session_row.dart`'s own doc ("import
graph is one-way `orb/ → sessions/`") and ADR-0010.

### (d) sibling-implementation — 0 edges

None. The pre-fix audit found five (d) domain-pair edges — `docker →
events`, `notify → events`, `orb → docker`, `sessions → docker`, and
`sessions → events` (eight import statements between them); each was fixed
(§Fixes), not documented. The behavioral graph (d-edges only) is:

```
nodes: (none)    edges: (none)    => acyclic, trivially
```

### Root-only concrete injection

Verified across `lib/bridge/**` (excluding `bridge_server.dart`): no domain's
constructor is called with a sibling's concrete outside the root. The only
cross-domain constructions found are (i) value/contract/exception types
(const, no state) and (ii) same-domain defaults (`OrbTaskService`'s
`LiveOrbUpstreams` fallback is orb→orb; `DockerRepository.host` is
docker→docker). Every concrete a sibling *uses* reaches it through a contract
argument the root fills (`DockerRunner`/`DockerSpawner` closures from
`DockerRepository.hostCli()`, the shared `OrbUpstreamSource`, the
`TurnTrackerContract`, `EventPublisher`, `SessionsRepositoryContract`, …).

## Fixes (this ticket, commit 4)

Behavior-preserving — each fix is a pure move or a contract extraction behind
an existing seam; the full suite runs green with the clean-base signature and
the route shape test passes unchanged (51 entries).

1. **`core/host_paths.dart` (new)** — `homeDirectory()` moved out of
   `sessions/paths.dart` (the file deleted; 16 importers rewired) and
   `isAbsolutePath` (a 2-line POSIX/Windows predicate shared by fs and
   sessions) moved in as well. Host facts, not domain facts — core is the
   bottom layer. Breaks the `core ↔ sessions` and `sessions → fs` cycles.
   `fs_service.dart` re-exports `isAbsolutePath` so the fs surface is
   unchanged.
2. **`core/host_process.dart` (new)** — `PortHolder`/`portHolderProbe`
   (from `tunnel/port_holder.dart`, deleted) and `hostKillPid`/`hostPidAlive`
   (from `tunnel_supervisor.dart`) moved as-is, including their private
   `Set<int>`/`List<int>` helpers. Breaks the `core ↔ tunnel` cycle; the
   test mirror moved to `test/bridge/core/host_process_test.dart`.
3. **`docker_repository_contract.dart`** now owns the docker CLI seam types
   (`DockerRunner`, `DockerSpawner`, `DockerCliResult`, `DockerProcess`,
   `DockerLogStream`) and the cross-domain exceptions
   (`DockerUnavailableError`, `DockerNotFoundError`,
   `ComposeNotFoundError`); `docker_repository.dart` re-exports them (zero
   churn for the docker domain and its tests). The four importers that used
   only contract material — `orb/http/orb_http.dart`,
   `orb/orb_image_builder.dart`, `orb/orb_service.dart`,
   `sessions/http/sessions_http.dart` — now import the contract. Fixes
   `orb → docker` (×3 files) and `sessions → docker`.
4. **`core/http/event_connection.dart` (new)** — the SSE fan-out contract
   `EventConnection` and its `HttpEventConnection` HTTP adapter moved out of
   `events/event_hub.dart` (pure `dart:io` transport — it knows no event
   type); `event_hub.dart` imports + re-exports them. Cross-domain importers
   (`docker/http/docker_http.dart`, `notify/push_dispatcher.dart`,
   `sessions/order_cleanup.dart`) now import core. Fixes `docker → events`
   and removes the `notify → events` / `sessions → events` edges that went
   through the hub file.
5. **`events/turn_tracker_contract.dart` (new)** — the narrow read seam
   `TurnTrackerContract` (`isRunning` / `inFlightMessageID`) beside the
   implementation; `TurnTracker implements … , TurnTrackerContract`, and
   `sessions/session_lifecycle.dart` now depends on the contract. Fixes the
   last (d) edge, `sessions → events` — the same seam shape as
   `OrbUpstreamSource` / `AfkSpawnGate` / `OrbMoveContract` (ADR-0010).

   Also in this commit: `orb/http/orb_http.dart` repointed from the concrete
   `SessionsRepository` to `SessionsRepositoryContract` (the `orb → sessions`
   impl edge); and `orb/orb_move_contract.dart` (new) — the
   `OrbMoveContract` seam plus the 7 cross-domain move error types as its
   canonical home, `OrbService implements OrbMoveContract`, with
   `orb_service.dart`/`orb_image_builder.dart` re-exporting it — breaking the
   `sessions ↔ orb` cycle (`sessions_http` depends only on the contract).

## Result

- **Intra-bridge behavioral graph: acyclic, zero (d) edges.** All 73
  intra-bridge cross-domain imports are (a) core or (c) contract/seam, and
  the 74 model-layer imports are (b) shared pure data — nothing crosses into
  a sibling's implementation.
- **Root-only injection holds**: the composition root is the only place a
  concrete of one domain is built and handed to another.
- The monolith is gone: no route table, handler, or path definition in the
  root; `bridge_server.dart` is 1297 lines (was 1337 at this audit's writing,
  1441 at P8b start) and its remainder is honest — the `start()` orchestration,
  the `_defaultX` production construction, `_buildRoutes` + its dispatch-order
  doc, `_armTasksWhenBackendResolves`, and `stop()` — kept centralized by
  design (one explicit dispatch order, one construction order).
- **Re-baseline note (ticket #491).** The map's original "~400–600 lines"
  target predates the measurement of the ADR-0010-mandated content: the
  construction order + environment defaults alone are ~750 lines (`start()`
  ~408 + the `_defaultX` statics ~340 + `_buildRoutes` 51), so the 600-line
  ceiling was unreachable without violating the ADR (extracting ADR-mandated
  content would move the construction order out of the one place that owns it).
  "Thin" is therefore re-baselined by **content**, not a line count: no
  routes/handlers/domain business logic in the root (verified — the domain
  `RouteTable`s, all handlers, and the domain services live in their domains),
  and the root stays the only concrete-injection site. The residual glue that
  was **not** ADR-mandated construction was moved out of the root in #491: the
  AFK in-process runtime (the arming diff, the poller re-sync, and the
  per-repo bootstrap) into `afk/afk_wiring.dart` (`afkApplySettings`), and the
  notify reload orchestration into `notify/notify_reload.dart`
  (`notifyReload`). The root lands at 1297 lines after #491.
- Verification: the repo's single local verification command green (analyze
  clean, format clean, test suite at the clean-base signature — the only
  failure is `test/ui/focus_inherited_descendant_test.dart`, issue #429, the
  sandbox engine discrepancy that fails identically on the clean base; CI's
  Flutter 3.50.1 is the authoritative gate).
