# OpenCodeBridge

View and control, in real time, [opencode](https://opencode.ai) sessions and Docker containers running on a host PC — from a desktop app, or from your phone.

OpenCodeBridge is a cross-platform Flutter app (Android first, desktop Linux + Windows). The app never talks to opencode or to Docker directly: it talks only to **the bridge**, an HTTP service embedded in the desktop app. The bridge is the single API the app consumes — sessions, Docker, events — in every mode, on every machine.

## How it works

- **Server mode** (desktop): the app hosts the embedded bridge (loopback-only HTTP at `http://127.0.0.1:48201`), pilots the Tailscale lifecycle, and opens its own local client.
- **Client mode** (desktop and Android): the app is a pure client that connects to a bridge at the tailnet URL of a named **bridge profile** — Settings persists the profiles and the last-used one, and switching to a profile tests its connection first. On the phone, this is how you reach the bridge running on your PC.

Remote access runs on your **tailnet** (ADR-0014): the bridge keeps its loopback-only bind (`127.0.0.1:48201`), and `tailscale serve` on the host proxies the tailnet connection to it at the MagicDNS name `https://<host>.<tailnet>.ts.net`. **No domain, no Cloudflare account, no public exposure** — the tailnet is inaccessible from the public internet by construction, and authorization is tailnet membership + ACL. The app **pilots** the Tailscale lifecycle on user request (install prompt, browser SSO login, serve configuration, start/stop of the daemon — never of the bridge); stop stops only the tailscale daemon, and the tailnet goes down with it. The pas-à-pas — first launch, install, login, HTTPS certificates, the serve command, the Linux operator elevation, the ACL rule for default-deny tailnets, and the phone setup — is [docs/tailscale-setup.md](docs/tailscale-setup.md).

## Features

- **Sessions** — the home list of your opencode sessions, with persistence and delete; create a new session, or a new project (with a filesystem browser dialog), directly from the app via the opencode API. Search the list by title, project, or model (over the Active / Archived surfaces); multi-select rows for batch pin, archive, or delete; a prompt typed while the bridge is unreachable is persisted per session and replayed, idempotently, on reconnection.
- **Structured view** — a session's messages, thinking text, tools in flight (readable tool cards for shell, read, grep, execute), costs, and permissions, updated live:
  - a `/` command menu with all opencode slash commands plus your custom commands;
  - an `@` mention menu to attach skills and repo files to the prompt;
  - `Ctrl+V` pastes a clipboard image as an atomic `[Image N]` token;
  - an in-view find bar (`Ctrl+F`) searches the loaded messages and jumps between matches;
  - answer the agent's *question* tool right from the view;
  - a floating permissions banner, above the prompt bar, to answer the agent's permission requests.
- **Docker** — monitor the containers and compose projects on the host: a metrics snapshot and an inspect snapshot (ports, volumes, networks, environment, command) per container, and the compose actions — up, stop, down (with confirmation), recreate, pull, the project's volumes and networks, and a project-scoped prune (with confirmation).
- **Orbs** — a Docker container running its own opencode service on a dedicated clone of one project: the project's long-lived sandboxed workspace, where the agent's tools really run inside the container. Create an orb from the UI or from a session, with an app-owned image build pipeline; **stopping** an orb moves its sessions to the host without loss; **waking** brings it back with the workspace and branch untouched.
- **AFK skill sync** — in server mode the app syncs the `afk` skill into the host's global opencode config (`~/.config/opencode/skills/afk/SKILL.md`, refreshed at startup), so an opencode session on the host can work the project's tracker unattended as the AFK operator: it watches the `ready-for-agent` label, dispatches each issue into orbs, and narrates the run on the issue — ending at the PR, never merging.
- **Push notifications** — in server mode the bridge sends FCM push for the moments that matter: a permission is requested, a turn ended, a Docker container stopped or crashed. On Android the in-app kinds deep-link straight into the relevant session. A per-device quiet hours schedule (an interval plus a timezone) suppresses the fan-out during that window; a suppressed event is not replayed.
- **Sounds** — desktop-only session sounds, a distinct tone per outcome: turn succeeded, failed or stopped, and permission or question asked — played on one shared SSE connection, toggleable in Settings.
- **Settings** — a persisted Light / Dark / System theme and an English / French locale (English fallback); client mode keeps named **bridge profiles** (name + serve URL, a last-used marker, switching behind a connection test); the Tunnel section reports the tailnet lifecycle with diagnostics and sanitized guidance.

## Repository layout

- `app/` — the Flutter app:
  - `lib/bridge/` — the embedded bridge half (plain Dart, no UI framework): the loopback-only HTTP server and its per-domain subdomains — `core/` (the generic router and the host opencode-service dependency), `docker/`, `events/` (the unified event stream), `fs/`, `notify/`, `orb/`, `sessions/`, `tunnel/` — plus `bridge_server.dart` (the composition root), `bridge_child_entry.dart`, `bridge_child_contract.dart`, and `health.dart`;
  - the client half's domains — `sessions/`, `orbs/`, `docker/`, `tunnel/`, `notify/`, `settings/` (each a `model/` + `presentation/` module over its repository and providers), plus `sound/` (desktop session sounds) and `fs/` (the filesystem repository);
  - `lib/core/` — the client core: `core/app` (app root composition, home shell, mode choice, bridge launcher, bridge-down banner), `core/net` (authenticated HTTP, SSE, connection monitor, bridge base providers, browser opener), `core/host` (the Linux/Windows host platform adapters and the binary resolver), `core/ui` (theme, locale/i18n, connection indicator, clipboard image).
- `GLOSSARY.md` — the domain glossary: bridge, session, turn, permission, orb, stop, wake, move, seed, and friends.
- `docs/` — ADRs, the orbs spec, the Tailscale setup guide, and research notes.
- `scripts/git-hooks/` — the committed git hooks (currently the pre-commit Dart format check; see [docs/git-hooks.md](docs/git-hooks.md)).

## Run

```sh
cd app
flutter run -d linux   # desktop — shows the mode choice at launch
```

- **Server mode** — the app hosts the embedded bridge and its client connects to it locally.
- **Client mode** — the app connects to a bridge at the tailnet URL of its bridge profile (Settings persists the profiles and the last-used one). Android always launches in client mode.

The previous mode is preselected at every desktop launch. The small dot in the bottom navigation bar (right of the Settings item) is the connection indicator: green = the bridge's `GET /api/health` answers, red = disconnected, grey = connecting.

### The bridge child process

Since ADR-0013 (ticket #512), the bridge runs as an **app-owned child process**: launching the app in server mode spawns it (it owns the host opencode service), quitting the app stops it. The app resolves the bridge child command in this order:

1. **`OPENCODEBRIDGE_BRIDGE_COMMAND`** (repo convention `OPENCODEBRIDGE_*`): when set, the child command is that space-separated argv (e.g. `dart run bin/bridge_main.dart`) — the development escape hatch for ad-hoc locations.
2. **The `opencodebridge-bridge` binary next to the app executable** — the packaged resolution, and what the release bundle ships (see below).

If neither yields a command, the mode-choice screen surfaces `Could not start the bridge: …`.

**Development workflow** (app run from source): the app's resolution looks for the compiled binary next to the app executable, which a source run does not have — so compile it once into a stable location and point the override at it:

```sh
scripts/build-bridge.sh --dev   # compiles app/bin/bridge_main.dart and prints the export
export OPENCODEBRIDGE_BRIDGE_COMMAND="$PWD/app/build/bridge/opencodebridge-bridge"
cd app && flutter run -d linux  # the app starts the bridge child automatically
```

Or skip the compile entirely with `OPENCODEBRIDGE_BRIDGE_COMMAND="dart run bin/bridge_main.dart"` (from `app/`). Re-run `--dev` after a bridge source change: the compiled executable is a snapshot of the working tree at compile time.

**Release bundle**: the release build compiles the bridge entry into the Linux bundle next to the app executable (`scripts/build-bridge.sh --release-bundle`, wired into `.github/workflows/release.yml`), stamped with the release version — `GET /api/health` then answers with that `version` as a freshness marker, so a bridge source change flows into the packaged behavior (a stale bundle would answer with the old version). The bundle stays a single artifact: launch → bridge + UI up, no toolchain needed at runtime. The bundle-launch smoke test is `app/test/manual/smoke514_manual.dart`.

### Install (Linux)

Each release ships two Linux artifacts: the portable **tarball** (unzip anywhere and run) and a **.deb** (amd64) for an installed app. The `.deb` puts the bundle in `/opt/opencodebridge` with a `.desktop` entry and a hicolor icon, so OpenCodeBridge shows up in the applications panel:

```sh
sudo apt install ./opencodebridge_<version>_amd64.deb   # or: sudo dpkg -i <deb>
```

The packaging lives in `scripts/package-linux-deb.sh` (the same script the release workflow runs); the app icon is `packaging/linux/opencodebridge.png`.

### Install (Windows)

Each release ships a portable **zip** (unzip anywhere and run — same as the tarball on Linux) and an **installer `.exe`** built with [Inno Setup](https://jrsoftware.org/isinfo.php) (`packaging/windows/setup.iss`, compiled by the release workflow). The installer puts the app under `%LOCALAPPDATA%\Programs\OpenCodeBridge` with a Start-menu shortcut; it installs per-user, so no admin rights are needed:

```powershell
.\opencodebridge_<version>_windows_x64-setup.exe
```

The installer is **unsigned** — SmartScreen shows a warning on first run ("Windows protected your PC" → More info → Run anyway). `opencode` is not bundled: the app downloads it at runtime.

### Tests

The single local verification command (see [AGENTS.md](AGENTS.md)):

```sh
cd app
flutter pub get --enforce-lockfile && flutter analyze && dart format --set-exit-if-changed --output=none lib test && flutter test --exclude-tags docker,windows-live
```
