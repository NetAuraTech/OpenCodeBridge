# OpenCodeBridge

A cross-platform app (Android first, desktop Linux + Windows) for viewing and controlling, in real time, opencode sessions and Docker containers running on a host PC.

## Language

### The bridge

**Bridge**:
The HTTP service hosted as an app-owned child process of the app (server mode) that is the single API the app consumes: sessions, Docker, events. The app talks only to the bridge, in every mode and on every machine.
_Avoid_: gateway, service (too generic), backend

**Server mode**:
Desktop launch mode in which the app hosts the bridge, pilots the Tailscale lifecycle, and opens its own local client.
_Avoid_: host mode, listen mode

**Client mode**:
Desktop launch mode in which the app is a pure client connecting to a bridge.
_Avoid_: remote mode, consumer mode

### Remote access (the tailnet)

**Tailnet**:
The user's private WireGuard mesh (Tailscale): the network every remote-access device joins, inaccessible from the public internet by construction. Authorization is tailnet membership + ACL, not a per-request token.
_Avoid_: VPN (it is a mesh, and the mechanism is not the point), tunnel

**Tailscale serve**:
The `tailscaled` daemon's Serve proxy that fronts the loopback bridge at the MagicDNS name: it accepts the tailnet side (HTTPS on 443, terminating TLS) and forwards plain HTTP to `127.0.0.1:48201` — the only route that preserves the loopback-only bind (ADR-0014).
_Avoid_: reverse proxy, funnel (funnel is the public-internet variant, rejected)

**Serve config**:
The `tailscale serve` configuration of the bridge's port — tailnet state that outlives the app (it lives in the daemon, like the tailnet membership): quitting the app does not touch it, and it is re-probed, never remembered app-side.
_Avoid_: tunnel config, app-owned files (retired with the cloudflared path)

**Serve URL**:
The tailnet HTTPS URL of the serve edge (`https://<host>.<tailnet>.ts.net`, the MagicDNS name) — the URL the client enters in Settings.
_Avoid_: tunnel URL, hostname

**MagicDNS name**:
The node's tailnet DNS name (`<host>.<tailnet>.ts.net`), the certificate SAN and the serve URL's host.
_Avoid_: domain, hostname (too generic)

**Piloted system service**:
The `tailscaled` daemon's relationship to the app: the app **pilots** the Tailscale lifecycle **on user request** — install prompt, browser SSO login, serve configuration, daemon start/stop — but never owns the process (amends ADR-0013's supervision model). Stop stops only the daemon: the bridge and the app keep running, local mode is unaffected, and the tailnet goes down with the daemon.
_Avoid_: app-owned child, tunnel supervisor

**Operator elevation**:
The Linux easing of the root gating around `tailscaled`: `sudo tailscale set --operator=$USER` once, after which the user's own `tailscale serve …` and daemon commands work without sudo. The app's own elevation is **on demand, at the action that needs it, behind explicit consent** — never held silently, never required up front.
_Avoid_: sudo (the mechanism, not the model), root

### Sessions

**Session**:
An opencode conversation. A session lives on exactly one service at a time: the host's shared service, or one of an orb's.
_Avoid_: conversation (in UI copy), thread

**Active**:
A session whose agent is currently working (generating or running tools).
_Avoid_: busy, running

**Turn**:
One unit of agent work in a session; it ends when the agent goes from active to idle.
_Avoid_: request, exchange

**Permission**:
An approval request raised by the opencode agent during a turn; answered once, always, or rejected.
_Avoid_: prompt, consent

### Orbs

**Orb**:
A Docker container running its own opencode service on a dedicated clone of one project — the long-lived sandboxed workspace of that project.
_Avoid_: container (too generic), sandbox, devcontainer

**Orb session**:
A session hosted on an orb's service, as opposed to a session on the host's shared service.
_Avoid_: child session, subagent session (those are subagent sessions)

**Stop**:
Stopping an orb, without loss: the orb's sessions move to the host first.
_Avoid_: kill, terminate

**Wake**:
Bringing a stopped orb back up, workspace and branch untouched: after a clean stop it starts with no old sessions — they live on the host; after a crash the bridge wakes it at startup and it resumes with its in-orb sessions.
_Avoid_: resume, restart

**Move**:
Transferring a session between the host and an orb, preserving the session's identity; after a move the session lives on exactly one service.
_Avoid_: transfer, sync, export/import (those are mechanisms)

**Seed**:
The state a new orb's clone starts from: the project's default branch, or the branch tip of another orb of the same project. Committed state only — never the uncommitted working tree.
_Avoid_: fork, copy, snapshot

**Broken orb**:
An orb whose container exists but whose workspace volume or state dir is missing. Never repaired: force-deletable, and startable with a fresh state dir only when the workspace volume is intact (its in-orb sessions are lost).
_Avoid_: orphan, corrupted

### Views

**Structured view**:
The app view of a session (any row in the home list): messages, tools in flight, costs, permissions.
_Avoid_: message view, chat view

### The AFK agent

**AFK agent**:
One resident opencode session per armed project (per repo identity), on the host's shared service and visible in the app's session list; each lives in its own checkout of its project and reads its own tracker (its own `gh` reader from that checkout, its run rows scoped by repo). The bridge feeds it the project's ready issues; per issue it runs the `implement-spec` skill and dispatches implementation into orbs. It runs the **default agent** (no custom agent — its standing rules ride the feed, versioned in the app source, and its human-boundary denials are applied to the session at creation). It never merges, force-pushes, or deletes: its runs end at a PR.
_Avoid_: pilot, bot, worker, daemon

**AFK run**:
One complete execution of the AFK agent for one issue: from the bridge's dispatch of the issue to the PR (or to a recorded failure). The run's implementers are the orbs it spawned; the run is durable only in the bridge's state, the tracker, and the PRs.
_Avoid_: task (that's an orb task), job

**Ready gate**:
The `ready-for-agent` label as the entry to the AFK system: an issue enters when the label is added and leaves the run's input side when the run reaches its PR (the human's review is the exit). The label is the gate, not a remote control: removing it mid-run does not stop the run.
_Avoid_: trigger (mechanism-impl specific), queue

**Arm** (a repo):
Opting a project in to the AFK system: the per-project-group toggle in the Sessions tab (server mode only) adds the repo identity to the persisted `afk.armedRepos` set, and the bridge creates (or reuses) that repo's AFK session. Arming is per repo identity: disarming holds the work — the session and its stored id outlive the disarm, and a re-arm reuses the session.
_Avoid_: enable, activate, arm the AFK agent (the system is per repo)

**AFK settings**:
The persisted settings that shape every armed repo's AFK agent: the model (a `provider/model` reference, empty = inherit the service's default) and the parallel-orb cap (the max concurrent AFK orbs across the repo's runs). Changed in the Settings tab's AFK section; a changed model applies from the next AFK session creation, a changed cap from the next orb spawn — no restart.
_Avoid_: AFK config, agent settings

### v1.0.0 architecture (the two halves, one boundary)

**Two halves**:
The two logical halves of the app in the v1.0.0 architecture (ADR-0010): the **embedded bridge** half (hosts the HTTP API; plain Dart, no UI framework) and the **client/UI** half (consumes that API). _Avoid_: front and back, tiers

**One boundary**:
The single boundary between the two halves — HTTP, in every mode and on every machine (ADR-0001, amended for the control/data-plane split; confirmed by ADR-0010). _Avoid_: split, seam

**Repository**:
The data-access layer of a domain — its source of data (ADR-0010). Client side: the per-domain API clients. Bridge side: the per-domain backends that wrap an external system (the opencode service, the docker CLI, the tailscale CLI). _Avoid_: dao, accessor, gateway

**Service**:
A use case / business logic, present in both halves (ADR-0010). _Avoid_: controller, manager, handler

**Domain**:
The unit that owns everything for one concern (ADR-0010): the domains are sessions, orbs, docker, tunnel (the Tailscale tailnet), notify, afk, access, settings, and filesystem (fs) — each one module holding its models, repository, service, and (client side) presentation — plus the cross-cutting **core** of support that belongs to no single domain. A change to one concern stays inside one domain.

**Contract**:
The narrow interface (a type) one domain exposes to its siblings: inter-domain dependencies are sanitized into contracts (ADR-0010) — a bridge domain that depends on a sibling depends on the sibling's contract, not its implementation, and the composition root injects the concrete, keeping the dependency graph acyclic. A domain's models are its serialized contract (one physical copy, both halves).

**Core**:
A cross-cutting home for support that belongs to no single domain (ADR-0010): on the bridge side the **core/HTTP** home (the generic router and server plumbing) and the **core/opencode** home (the host opencode-service dependency); on the client side the **client core** (`core/app` the app root composition, `core/net` the network core, `core/ui` the shared widgets and theme). _Avoid_: common, utils, shared (too generic)
