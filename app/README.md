# OpenCodeBridge (app)

The Flutter app. The project README ([../README.md](../README.md)) has the full picture: features, the bridge, the tunnel, and the repository layout.

## Run

```sh
flutter run -d linux   # desktop (shows the mode choice at launch)
```

- **Server mode** — the app hosts the embedded bridge (localhost-only,
  `http://127.0.0.1:48201`) and its client connects to it locally.
- **Client mode** — the app connects to a bridge at the tunnel URL entered in
  Settings.

The previous mode is preselected at every desktop launch. Android always
launches in client mode.

The connection indicator is the small dot in the bottom navigation bar,
right of the Settings item: green = the bridge's `GET /api/health` answers,
red = disconnected, grey = connecting.

## Tests

The single local verification command (see [../AGENTS.md](../AGENTS.md)):

```sh
flutter pub get --enforce-lockfile && flutter analyze && dart format --set-exit-if-changed --output=none lib test && flutter test --exclude-tags docker
```

## Layout

- `lib/bridge/` — the embedded bridge: loopback-only HTTP server over
  sessions, Docker, events, filesystem, notifications, tunnel, orbs, and the
  AFK system (the resident agent, the ready-gate poller, the run service).
- `lib/client/` — the client side: authenticated HTTP, SSE events, the
  connection monitor, and per-domain clients (sessions, Docker, fs, events,
  notifications, tunnel).
- `lib/access/` — Cloudflare Access: managed OAuth against the app-managed
  cloudflared, loopback server, and the token store.
- `lib/ui/` — mode choice screen, 4-tab shell (Sessions, Orbs, Docker,
  Settings), the structured view with its `/` and `@` menus and permission
  banner, the Docker tab, and the tunnel setup wizard.
- `lib/model/` — the data models (sessions, messages, permissions, containers,
  tunnel reports).
- `lib/sse/` — the SSE transport.
- `lib/notify/` — FCM push (Android) and the deep links.
- `lib/sound/` — the desktop session sounds (one tone per turn outcome).
- `lib/settings/` — persisted settings: last mode, tunnel URL, theme, push
  toggles, AFK settings (armed repos, model, parallel-orb cap).
