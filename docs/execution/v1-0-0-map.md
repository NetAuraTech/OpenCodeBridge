# v1.0.0 execution map (shared dispatch note)

Read this before starting any ticket of spec #451. It is the shared pointer for
every implementer: the task graph, the invariants, and the target layout. The
spec is [#451](https://github.com/NetAuraTech/OpenCodeBridge/issues/451); the
phase plan is [#450](https://github.com/NetAuraTech/OpenCodeBridge/issues/450);
per-ticket instructions live in each ticket's body — this note complements, not
replaces, the ticket.

## Task graph (18 tickets)

- **Independent (docs)**: #452 (ADRs) — no blockers.
- **Bridge chain**: #453 → #454 → #455 → #456 → #457 → #458 → #459 → #460 → #461 → #462 → #463
- **Client chain**: #453 → #464 → #465 → #466 → #467 → #468 → #469

The two chains touch disjoint regions (`lib/bridge/**` vs `lib/client|lib/ui|lib/<domain>|lib/core/**`)
and run in parallel on the same integration branch; merges are sequential per
chain, each re-based onto the integration tip before merging.

## Invariants (every ticket)

- Behavior-preserving — except the three approved changes, each isolated in its
  own phase: #1 kept-open HTTP client (lands in #453), #2 bounded bridge task
  log (lands in #460), #3 bounded structured-view history window (lands in #468).
- The repo's single verification command is green before you report done
  (repo root):

  ```
  cd app && flutter pub get --enforce-lockfile && flutter analyze && dart format --set-exit-if-changed --output=none lib test && flutter test --exclude-tags docker
  ```

  Clean-base signature: **zero failures**; a small set of named self-skips is
  expected (see `AGENTS.md` → Verification — it varies by environment: root
  sandbox vs non-root host, docker CLI presence, leaked env vars).
- No half-migrated domain: at the end of a ticket, the files it moves are at
  their **final** paths with their mirrored tests moved the same way.
- The route dispatch order is pinned by the existing route shape test — it must
  pass unchanged through the bridge decomposition (#454–#463).
- Files and tests mirror: `lib/<path>` ↔ `test/<path>`.

## Target layout (from #442 / #446 / #450)

```
app/lib/
  bridge/                    # embedded bridge half (plain Dart, no Riverpod)
    core/http/               # generic router + server plumbing (P1)
    core/opencode/           # opencode-service client + booter (ADR-0008) (P1)
    <domain>/                # sessions, orbs, docker, tunnel, events, notify, afk, fs
      <domain>_repository.dart   # data access (renamed from "backend"); role naming
      <domain>_service.dart      # use cases
      model/                 # domain-owned models
      http/                  # this domain's routes + handlers + path definitions
  core/net/                  # client: one shared HTTP client per base URL + SSE + connection monitor
  core/ui/                   # client: shared domain-agnostic widgets + theme
  core/app/                  # client: app root composition, mode choice, tunnel-URL parsing
  <domain>/                  # client domains: access, settings, docker, tunnel, fs, orbs,
                             # sessions, afk, notify, sound
    <domain>_repository.dart # API client (data access)
    <domain>_service.dart    # use cases
    model/                   # domain-owned models (the shared contract, one copy)
    presentation/            # screens/widgets/view logic (domain-first)
```

- `lib/model/` (the orphan shared-model root) is **dissolved in #453**: every
  model moves to its owning domain's `model/` folder; both halves import the
  same physical types.
- Layer vocabulary, both halves: **repository** = data access, **service** =
  use cases. No `actions/`, no `queries/`.
- Naming: role-bearing files are snake_case `<name>_<type>`
  (`sessions_repository.dart`); model/domain files keep plain singular names
  (`session.dart`, `orb.dart`). Files that already conform are untouched.
- The bridge keeps its 8-domain partition; its two classes historically named
  "backend" are renamed to `SessionsRepository` / `DockerRepository`
  (in their phases, #457 and #455 respectively).
- Riverpod is **client half only**: interleaved per domain (each client domain
  lands with its wiring), `@riverpod` codegen with committed `*.g.dart`, plain
  data layer behind providers, three scopes (app-level keepAlive / tab-scoped /
  view-level autoDispose). The bridge half stays plain Dart.

## Per-ticket migration map (current → target)

Current state at base (paths relative to `app/lib`):

### Bridge camp

| Today | Target | Ticket |
| --- | --- | --- |
| `bridge/router.dart` + server plumbing in `bridge/bridge_server.dart` | `bridge/core/http/` (router + dispatch + loopback bind + shutdown) | #454 |
| `bridge/sessions/opencode_http_service.dart`, `opencode_service.dart`, `opencode_service_boot.dart`, `opencode_binary.dart`, `opencode_cli.dart` | `bridge/core/opencode/` (client + booter of the second child process, ADR-0008); sessions/orbs/events/AFK consume by injection | #454 |
| `bridge/fs/**` | `bridge/fs/` + `bridge/fs/http/` (fs routes/handlers/paths) | #455 |
| `bridge/docker/docker_backend.dart` | `bridge/docker/docker_repository.dart` + `bridge/docker/http/` | #455 |
| `bridge/tunnel/**` | `bridge/tunnel/` + `bridge/tunnel/http/` | #456 |
| `bridge/events/**` (event hub, composite service, opencode event types) | `bridge/events/` + `bridge/events/http/` (the SSE surface); publisher/tunnel/orb-upstream contracts | #456 |
| `bridge/sessions/backend.dart` | `bridge/sessions/sessions_repository.dart` + `bridge/sessions/http/` | #457 |
| `bridge/sessions/composite_service.dart` + siblings consuming it | sessions backend contract; siblings switched to the contract | #458 |
| `bridge/notify/**` | `bridge/notify/` + `bridge/notify/http/` + notify-service contract | #459 |
| `bridge/orb/**` (orb_service, orb_task_service, orb_agent_tools, orb_upstreams, …) | `bridge/orb/` with outgoing deps on sibling **contracts** (sessions, events, docker, notify, AFK); orb-upstream-source implemented; **bounded task log** (#2) | #460 |
| `bridge/afk/**` | `bridge/afk/` + `bridge/afk/http/` + spawn-gate contract | #461 |
| `bridge/bridge_server.dart` routes/handlers/paths (all domains) | every route/handler/path out to its owning domain's `http/` | #462 |
| `bridge/bridge_server.dart` remainder | thin composition root (re-baselined #491 — "thin" defined by content, not a line count: no routes/handlers/domain business logic in the root; the ADR-0010-mandated construction order + environment defaults dominate the size, ~750 lines measured at #463; **1297 lines after #491**): server plumbing + production construction order (`_defaultX` centralized) + shared wiring + **documented dispatch order** concatenating the domain `RouteTable`s; DAG verified | #463 |
| `bridge/health.dart` | stays at the root (cross-domain, owned by the composition root) | #462/#463 |

### Shared models (dissolved in #453 — both halves import from the new home)

| Today (`lib/model/`) | Owns it → new home |
| --- | --- |
| `session.dart`, `session_detail.dart`, `message.dart`, `question.dart`, `permission.dart`, `command.dart`, `turn_active.dart`, `turn_stats.dart`, `row_projection.dart` | **sessions** domain `model/` (the client half owns them; the bridge reads the same physical types) |
| `orb.dart` | **orbs** domain `model/` |
| `project.dart` | **sessions** domain `model/` (new-session picker rows, served by the bridge) |
| `container.dart`, `compose_project.dart` | **docker** domain `model/` |
| `tunnel_report.dart`, `tunnel_setup.dart` | **tunnel** domain `model/` |

Six shared contracts the client half imports **from the bridge** today (these
move to the owning domain's model layer in #453; the client then imports the
domain home, never `bridge/`):

- SSE event contract (`bridge/events/event_frame.dart`) + opencode event types
  (`bridge/events/opencode_event_types.dart`) + cancel-dedup type
  (`bridge/sessions/cancel_dedup.dart`) → **sessions** `model/`
- orb state machine (`bridge/orb/orb_state_machine.dart`) → **orbs** `model/`
- AFK repo identity + settings (`bridge/afk/repo_identity.dart`,
  `bridge/afk/afk_settings.dart`) → **afk** `model/`
- Firebase service-account shape (`bridge/notify/firebase_service_account.dart`)
  → **notify** `model/`

(`bridge/events/bridge_event.dart` is a bridge-side domain type, not a client
contract — it stays in the events domain in #456.)

### Client camp (each ticket decomposes its domain + Riverpod wiring)

| Today | Target | Ticket |
| --- | --- | --- |
| `lib/access/**` (oauth_client, token_store, loopback_server, …) | `lib/access/` domain (repository = API clients, service, model, presentation) | #464 |
| `lib/settings/app_settings.dart` | `lib/settings/` domain | #464 |
| `client/authenticated_http.dart`, `sse/sse.dart`, `client/connection_monitor.dart`, `tunnel_url.dart`, `app_mode.dart`, `app.dart`, `main.dart`, `app_info.dart` | `core/net/` (single HTTP plumbing + **one shared kept-open client per base URL** — behavior change #1 — + SSE + connection monitor), `core/app/` (root composition, mode choice, tunnel-URL parsing), `core/ui/` (shared widgets + theme) | #453 (client core), then #469 (root on Riverpod, shell callback chain collapses) |
| `client/docker_client.dart` + `ui/docker_tab.dart` | `lib/docker/` (repository, service, model, presentation) | #465 |
| `client/tunnel_client.dart` + `ui/tunnel_setup_wizard.dart` | `lib/tunnel/` | #465 |
| `client/fs_client.dart` | `lib/fs/` (repository, service, model) | #465 |
| `client/orbs_client.dart` + `ui/orbs_tab.dart` | `lib/orbs/` (repository, service, model, presentation, tab-scoped providers) | #466 |
| `client/sessions_client.dart` + `ui/sessions_tab.dart` + `ui/home_list_state.dart` + `home_shell.dart` list part | `lib/sessions/` (list half: tab + home-list, tab-scoped providers) | #467 |
| `ui/structured_view.dart` (5.7k lines) + its panels (diff_view, question_panel, permission_banner, tool_card_content, prompt_menu, slash_commands, **process_ports.dart** — the view's /exit + /debug injection ports) | `lib/sessions/presentation/` decomposed (message list, tool cards, cost/turn footer, permissions/questions panels) + per-view autoDispose provider + **bounded history window** (behavior change #3) | #468 |
| `client/events_client.dart` + `client/events_decode.dart` | `lib/sessions/` (the single SSE connection belongs to the sessions domain — app-level keepAlive provider) | #467/#468 |
| `client/notify_client.dart` + `notify/**` | `lib/notify/` | #465 or #469 (see ticket) |
| `sound/session_sound.dart` | `lib/sound/` (app-level keepAlive provider) | #469 |
| `ui/**` shared (home_shell, mode_choice_screen, connection_indicator, clipboard_image, new_project_dialog, process_ports) | `core/ui/` + `core/app/` | spread across #464–#469 per ticket |

**When a client domain ticket says "its models"**: the models were already moved
to the domain's `model/` in #453; the ticket wires them, it does not move them.

## Per-domain acceptance shorthand

A domain ticket is done when: the domain's files (and mirrored tests) are at
their final paths; its contracts/seams are in place (the ticket names them);
the verification command is green; it is one commit set on the ticket branch.

## Branch contract (every implementer)

- Branch: `v1/t<NNN>-<slug>` from the **integration tip** (`v1.0.0-rearchitecture`),
  re-based onto it at start (`git fetch origin && git rebase origin/v1.0.0-rearchitecture`).
- Commit on the branch; the post-commit hook pushes it after every commit.
- Before reporting done, **re-run the verification command after rebasing onto
  the integration tip** (the tip may have moved while you worked).
- Confirm with `git ls-remote origin v1/t<NNN>-<slug>` and report the printed sha.

## Integration (orchestrator, not the implementers)

- Integration branch: `v1.0.0-rearchitecture` (one PR → main at the end,
  `Closes #451, #452, …, #469` — closing keywords only fire on merge into main).
- After each ticket: `git ls-remote origin <branch>` at the reported sha, then
  merge into the integration tip, re-run the verification command, push.
- Draft PR opened after the first merge; marked ready after the last + code review.
