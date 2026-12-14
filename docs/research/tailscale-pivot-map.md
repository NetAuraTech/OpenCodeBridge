# Tailscale-pivot implementation map (spec #652)

Exploration note for the implementation tickets #653–#659 — the exact files
and symbols each ticket touches. Written once (map-depth exploration), read
per dispatch. The ADR (#653) is the decision's source of truth; this note is
the code map.

## The tunnel domain today (cloudflared era)

### Bridge side (`app/lib/bridge/tunnel/`)

| File | Role | Fate |
|---|---|---|
| `tunnel_supervisor.dart` | `TunnelProcess` (pid/exitCode/kill), `ProcessSpawner` typedef, `ProcessKiller`, `MetricsScraper`, spawn/respawn/orphan machinery, `TunnelApi` impl (`report`, `check`, `restart`, `start`), `defaultTunnel()` wiring | **The seam survives** (`TunnelProcess`/`ProcessSpawner` reused for tailscale CLI per spec #652); the cloudflared supervisor machinery dies in #659 |
| `http/tunnel_http.dart` | `api/tunnel*` routes: `_tunnelStatus` (GET report), `_tunnelAction` (check/start), `_tunnelSetup`, `_tunnelLogin` | Report route re-shaped for tailscale (#654); setup/login routes die (#659) |
| `tunnel_preconditions.dart` | `TunnelPreconditionChecker`, `PreconditionResult`, `MissingStep` | Dies in #659 |
| `tunnel_setup.dart` | `TunnelSetup.apply` — app-owned files writing | Dies in #659 |
| `cloudflared_binary.dart` | `CloudflaredBinary.ensure()` — pinned download | Dies in #659 |
| `tunnel_cli.dart` | `TunnelCli.login()`/`createTunnel()`, `CliRun`, `CliSpawner` | Dies in #659; **`CliSpawner`/`CliRun` shape is the prior art for tailscale CLI driving** |

### Report model (`app/lib/tunnel/model/tunnel_report.dart`)

`TunnelStatus` (up/down/notConfigured), `TunnelSetupStep` (cloudflared step
ids: credentials/config/dns_route/access/binary), `TunnelReport` (status,
running, connections, port, hostname, missing, missingDetails) with
`toJson`/`fromJson`. **Re-shaped in #654**: the four tailscale lifecycle
states (not installed / installed-not-running / running-not-connected /
connected + MagicDNS name + tailnet IP) replace the cloudflared fields.
#655 extends it with the serve state (inactive / active + URL).

### Composition (`app/lib/bridge/bridge_server.dart`)

`BridgeServer.start(...)` takes `TunnelSupervisor? tunnel` +
`tunnelSetup` factory; `defaultTunnel()` (line ~1226) builds the
cloudflared supervisor from the `HostPlatformAdapter`. The bridge binds
loopback `127.0.0.1:48201` (`defaultPort`, line 108) — **preserved through
the pivot** (ADR-0001). #654/#655 re-point this composition at the
tailscale side; #659 removes the old one.

### Client side

- `app/lib/tunnel/tunnel_repository.dart` — `report()/check()/start()/login()/setup()` over HTTP; `TunnelRepositoryError`. #654–#656 reshape it (lifecycle controls replace setup/login).
- `app/lib/tunnel/tunnel_providers.dart` — kept-alive `Tunnel` provider (`bind`), seeded by the app root (`app/lib/core/app/app.dart` `_seedBridgeProviders`).
- `app/lib/core/app/tunnel_url.dart` — `parseTunnelUrl`: bare hostname → `https://` coercion. **Unchanged through the pivot** (probe-verified); its test stays green.
- `app/lib/settings/presentation/settings_tab.dart` — `_TunnelSection` (server mode: wizard; client mode: URL field + report), `AccessSection` block (client mode). #656 re-shapes.
- `app/lib/tunnel/presentation/tunnel_setup_wizard.dart` — the cloudflared-driven wizard. Dies in #657 (replaced by the install/configure flow) / #659.
- `app/lib/access/` — Managed-OAuth client stack (`access_service.dart`, `access_repository.dart`, `access_token_store.dart`, `loopback_server.dart`, `model/oauth.dart`, `presentation/access_section.dart`, `browser_opener.dart`, curl/platform form posts). UI section goes in #656; **the whole directory dies in #659**.

### Tests (prior art)

- `app/test/bridge/tunnel/` — supervisor, setup, preconditions, CLI, metrics, cloudflared binary/config tests. The **fake-process pattern** (`FakeTunnelProcess`, `FakeCliProcess`, injectable `ProcessSpawner`) is the model for the tailscale CLI tests (#654/#655).
- `app/test/bridge/tunnel_endpoints_test.dart` — endpoint tests through the fake seam; carries the report shapes (#654/#655 extend).
- `app/test/core/app/tunnel_url_test.dart` — `parseTunnelUrl` (stays green).
- `app/test/settings/presentation/settings_tab_test.dart` — `FakeTunnelClient`; #656 reshapes.
- First-run/mode-choice widget tests are the model for #657's first-launch prompt.

### Other touchpoints

- `app/test/bridge/server_mode_windows_e2e_test.dart` — `_FakeTunnelChild`; e2e carries the tunnel composition (check for cloudflared assumptions in #659).
- CI (`.github/workflows/ci.yml`): **no cloudflared step today** (grep is silent) — #659's "no CI step installs/probes cloudflared" is a verification, not necessarily a removal.
- `docs/cloudflare-setup.md` — replaced by `docs/tailscale-setup.md` in #658.
- `GLOSSARY.md` — rewritten in #658 (domain-modeling skill).

## Per-ticket pointers

- **#653 (ADR)**: `docs/adr/0001`, `0002`, `0003`, `0013`; evidence `docs/research/tailscale-vs-cloudflared.md` + `docs/research/tailscale-serve-probe.md` (on main). Docs only.
- **#654 (detection + report)**: reshape `tunnel_report.dart`; new tailscale detection through the `ProcessSpawner` seam; `tunnel_http.dart` report route; tests in `app/test/bridge/tunnel/` + `tunnel_endpoints_test.dart`.
- **#655 (serve + elevation)**: extend the report with serve state; `tailscale serve` config/reset through the seam; operator-elevation guidance; reusable elevation seam (explicit consent); tests via fake-process.
- **#656 (client)**: `settings_tab.dart` (`_TunnelSection`, Access section removal), `tunnel_repository.dart` (lifecycle controls), first-launch mobile explanation, widget tests.
- **#657 (desktop install flow)**: first-launch prompt (desktop), install → browser login → configure flow reusing #655's seams; replaces `tunnel_setup_wizard.dart`'s driving; widget tests following first-run prior art.
- **#658 (docs)**: `docs/tailscale-setup.md` (new), `docs/cloudflare-setup.md` (removed), README *Remote access*, `GLOSSARY.md` (domain-modeling skill).
- **#659 (cleanup)**: `app/lib/bridge/tunnel/` cloudflared machinery, `app/lib/access/` (all), their tests, CI check; research branches/docs untouched.