# Windows port — map (branch `spec/536-windows-port`)

Map-depth exploration for tickets #537–#548: exact files, symbols, and injection
seams each ticket touches. Not an audit. Repo root paths below are relative to
the repository root; the Dart package lives in `app/`.

## 1. Ticket #537 — host-platform adapter

Where the bridge's core host facts live today:

- `app/lib/bridge/core/host_paths.dart` — `homeDirectory()` (line 18:
  `Platform.environment['HOME'] ?? '/'`, direct env read, NOT injectable — the
  one host fact every domain imports as a top-level function); `isAbsolutePath`
  (line 32, already accepts `C:\…`/`C:/…` drive-letter forms). Re-exported by
  `app/lib/bridge/fs/fs_service.dart` (line 12).
- `app/lib/bridge/core/host_process.dart` — the process/port primitives file
  (moved here from tunnel in ticket #463): `procPath` const (line 21),
  `PortHolder` class (pid + `isCloudflared`), `PortHolderProbe` typedef
  (line 35), `portHolderProbe` (line 38: parses `/proc/net/tcp` +
  `/proc/net/tcp6` LISTEN inodes, then scans every `/proc/<pid>/fd` for
  `socket:[<inode>]`), `isCloudflaredProcess` (line 51: argv[0] base-name from
  `/proc/<pid>/cmdline`), `hostKillPid` (line 64: `Platform.isLinux` guard +
  `Process.killPid`), `hostPidAlive` (line 74: `/proc/<pid>` dir exists).
- Process-identity classification (opencode): `isOpencodeProcess` in
  `app/lib/bridge/core/opencode/opencode_service_boot.dart` (line 571, same
  `/proc/<pid>/cmdline` base-name pattern) + `OpencodeProcessIdentity` typedef
  (line 57).
- Process lifecycle SIGTERM → grace → SIGKILL, four independent sites:
  - client side: `app/lib/core/app/bridge_launcher.dart` — `BridgeChild`
    interface (line 17), `BridgeProcessKiller` typedef (line 100),
    `hostKillBridgePid` (line 140, `Process.killPid`), `kBridgeKillGrace`
    (5 s, line 151), `ProcessBridgeLauncher._terminate` (line 305:
    `child.kill()` → `exitCode.timeout(killGrace)` → `_killer(pid, sigkill)`).
  - child side: `app/lib/bridge/bridge_child_entry.dart` — `runBridgeChild`
    (line 58) watches `ProcessSignal.sigterm`/`sigint` (lines 107–108),
    `server.stop()`, exit 0.
  - tunnel: `app/lib/bridge/tunnel/tunnel_supervisor.dart` — `ProcessKiller`
    typedef (line 35), `PidAlive` (line 38), `_killOrphan` (SIGTERM →
    grace → SIGKILL, ~line 360), `killGrace` ctor param (line 104).
  - opencode boot: `opencode_service_boot.dart` — `OpencodeChild` interface
    (line 519), `_stopChild` (line 433: `child.kill()` → grace →
    `_kill(pid, ProcessSignal.sigkill)`), `_stopByPort` (case-2 stop: resolves
    pid from the port, identity-checks via `_processIsOpencode` before
    signalling).
- `hostPortFree` (opencode_service_boot.dart line 584): `ServerSocket.bind`
  probe on 127.0.0.1 — platform-neutral already.
- Archive handling (tar.gz): `OpencodeBinary._extract`
  (`app/lib/bridge/core/opencode/opencode_binary.dart` line 144,
  `Process.run('tar', ['-xOf', ...])`). Cloudflared ships as a raw binary
  (no archive). Windows release assets are `.exe` (cloudflared) and a zip or
  .exe (opencode) — the extractor seam must become platform-aware.
- Executable resolution + chmod: `OpencodeBinary._chmod` (line 134) and
  `CloudflaredBinary._chmod` (`app/lib/bridge/tunnel/cloudflared_binary.dart`
  line 109), both `Process.run('chmod', ['755', path])`; both behind the
  injectable `makeExecutable` ctor param. Exec-bit check on PATH scan:
  `findHostOpencode` (`app/lib/bridge/core/opencode/opencode_cli.dart`
  line 33, `(stat.mode & 0x49) == 0` filter, line 41).
- Browser opening: `app/lib/access/browser_opener.dart` — `BrowserOpener`
  typedef (line 9), `defaultBrowserOpener` (line 13: android →
  `openInDeviceBrowser` via url_launcher, else `openInBrowser`),
  `openInBrowser` (line 35: `Process.start('xdg-open', ...)`).
- PATH lookup, `where` vs `which`: `app/lib/sound/session_sound.dart`
  `AudioBackend._canRun` (lines 306–315): `Platform.isWindows ? cmd /c where
  : which`. The *other* PATH lookups are hand-rolled `PATH.split(':')` scans
  with no which/where at all: `findHostOpencode` (opencode_cli.dart),
  `findHostDocker` (`app/lib/bridge/docker/docker_repository.dart` line 427),
  `findHostGit` / `findHostGh` (`app/lib/bridge/orb/orb_service.dart`
  lines 51 / 81).
- Composition root where implementations get injected:
  `app/lib/bridge/bridge_server.dart` — `BridgeServer.start` (line 333) with
  named constructor params (`fs`, `tunnel`, `tunnelSetup`, `bootstrapOpencode`,
  `docker`, `orbs`, `afk`, …); the host defaults are the static `_default*`
  factories: `_defaultSessions` (1006), `_defaultEvents` (1028),
  `_defaultDocker` (1046, `DockerRepository.host`), `_defaultOrb` (1061),
  `_defaultOrbs` (1089: `DockerRepository.hostCli`, `findHostGit`,
  `findHostGh`, `homeDirectory()`, stateRoot), `_defaultHealth` (1214),
  `defaultTunnel` (1190), `defaultOpencodeBooter` (1236); inline:
  `fs ?? const LinuxFsService()` (432), `TunnelSetup(... credentialsDir:
  Directory('${homeDirectory()}/.cloudflared'))` (533–538), `AfkComponent`
  (510).
- Existing injection precedents to mirror:
  - app-managed binary executable-bit setter: `OpencodeBinary`/`CloudflaredBinary`
    ctor params `resolveArch`, `downloader`, `extractor` (opencode only),
    `makeExecutable` — tests already inject fakes
    (`app/test/bridge/tunnel/cloudflared_binary_test.dart` line 32).
  - bridge-child command resolution: `resolveBridgeChildCommand({environment,
    executablePath})` (`bridge_launcher.dart` line 72) — env + executable-path
    defaults, tests inject both.
  - booter seam: `OpencodeServiceBooter({cli, spawner, kill, pidAlive,
    portHolder, isPortFree, serviceProbe, processIsOpencode, marker,
    descriptor})` (opencode_service_boot.dart line 321) — every host function
    is a ctor param with the host default. This is the repo's dominant
    per-OS-adapter pattern.

Ticket must change: extract these host facts into a per-OS adapter behind the
existing typedefs (`PortHolderProbe`, `ProcessKiller`, `PidAlive`,
`OpencodeProcessIdentity`, `makeExecutable`, …); add Windows impls (
`TerminateProcess`/job objects for kill, `Get-NetTCPConnection` or a
`netstat` parse for the port holder, `USERPROFILE`/`HOMEDRIVE`+`HOMEPATH` for
home, `url_launcher`/`ShellExecute` for browser, PATHEXT-aware PATH scan,
`.exe` resolution, no-op chmod, zip/.exe extraction).

## 2. Tickets #538/#541 — Windows runner, client mode, release zip

- Entrypoints: `app/lib/main.dart` (the Flutter app entry — one file, no
  `main_*.dart` split) and `app/bin/bridge_main.dart` (the standalone bridge
  child entry: `exit(await runBridgeChild(args))`, thin by design).
- Mode choice: `app/lib/core/app/app.dart` — `OpenCodeBridgeApp` root;
  `_showsModeChoice` (line 132) is hard-coded
  `defaultTargetPlatform == TargetPlatform.linux`; `_enter` (line 329) is the
  boot: server branch calls `_launcher.start()` then `_syncAfkSettings`, seeds
  providers, wires the connection monitor; client branch builds `AccessService`
  at the tunnel URL. `app/lib/core/app/app_mode.dart` — `enum AppMode
  {server, client}` (doc: Android is always client). `app/lib/core/app/
  mode_choice_screen.dart` — `ModeChoiceScreen` (server preselected default,
  line 37), reads `appSettingsProvider`/`appModeProvider`.
- Launcher child-executable resolution: `app/lib/core/app/bridge_launcher.dart`
  — `kBridgeCommandEnvOverride = 'OPENCODEBRIDGE_BRIDGE_COMMAND'` (line 62);
  `resolveBridgeChildCommand` (line 72): env override (whitespace-split) else
  `kBridgeChildBinaryName` (`'opencodebridge-bridge'`, from
  `app/lib/bridge/bridge_child_contract.dart` line 15) next to
  `Platform.resolvedExecutable`; `ProcessBridgeLauncher` (line 155, ctor seams
  `_command`/`_spawner`/`_killer`); `kBridgeReadyTimeout` 45 s (147).
- Health-version marker: `kBridgeChildVersion =
  String.fromEnvironment('opencodebridge.version')`
  (`bridge_child_entry.dart` line 43); stamped via
  `dart compile exe --define=opencodebridge.version=...` in
  `scripts/build-bridge.sh` (`--release-bundle` mode; `--dev` mode compiles to
  `app/build/bridge/opencodebridge-bridge` and prints the env override).
  Wire side: `HealthReport.version` (`app/lib/bridge/health.dart` line 54) via
  `BridgeServer._defaultHealth` (1214) — only present when stamped.
- url_launcher usage in the client half: `app/lib/access/browser_opener.dart`
  (Android branch) and `app/lib/orbs/presentation/orb_card.dart` line 178
  (`launchUrl`, opens the PR URL).
- Sound: `app/lib/sound/session_sound.dart` `AudioBackend` — already has a
  Windows branch (`_playWindows`, PowerShell `SoundPlayer` via env var
  `OPENCODEBRIDGE_SOUND_WAV`, lines 262–287) and the `where`/`which` probe;
  `SessionSoundService.live` gates Android out (line 186). Desktop-Windows
  sound is already wired; only the `where` probe is the platform-sensitive bit
  (covered by #537's PATH work).
- `app/pubspec.yaml`: single Flutter package, `sdk: ^3.13.7`, Flutter from
  `sdk: flutter` (CI pin 3.50.1). No `app/windows/` directory exists yet —
  `flutter create --platforms=windows .` (or equivalent) is part of #538.
- `.github/workflows/release.yml`: jobs `version` (tag resolution, pubspec
  match check, lines 41–96), `build-linux` (Flutter 3.50.1 + GTK deps,
  `flutter build linux --release`, `scripts/build-bridge.sh --release-bundle
  --version --bundle-dir`, tarball `opencodebridge_${VERSION}_linux_x64.tar.gz`
  line 141, `.deb` via `scripts/package-linux-deb.sh` line 150, artifact
  `release-linux`), `build-android` (JDK 17, keystore secrets, APK + AAB,
  artifact `release-android`), `release` (downloads `release-*`, publishes via
  `softprops/action-gh-release@v3`). Windows = a new `build-windows` job
  (`windows-latest`, `flutter build windows --release`, bridge child
  `dart compile exe` with the version define, zip packaging →
  `release-windows` artifact); `scripts/build-bridge.sh` and
  `package-linux-deb.sh` are the packaging precedents.

## 3. Tickets #539/#540 — CI test job + host-fact test routing

- `.github/workflows/ci.yml`: four jobs, all `ubuntu-latest` + Flutter 3.50.1
  (`subosito/flutter-action@v2`, `cache: true`): `lockfile` (pub
  `--enforce-lockfile`), `analyze` (needs lockfile: `flutter analyze` +
  `dart format --set-exit-if-changed --output=none lib test`), `test`
  (needs lockfile: `flutter test --exclude-tags docker` — the `docker` tag
  boots REAL containers), `build-linux` (needs lockfile: GTK deps +
  `flutter build linux --release`). A `test-windows` job (or `strategy:
  matrix: [ubuntu-latest, windows-latest]` on `test`) is the routing surface;
  the local verification command in the repo-root `AGENTS.md` `## Verification`
  is the same sequence.
- Tests hard-coding POSIX assumptions (the host-fact set):
  - `/proc` probes: `app/test/bridge/core/host_process_test.dart` (whole file —
    live listener + `portHolderProbe` + `isCloudflaredProcess`);
    `app/test/bridge/core/opencode/opencode_service_boot_test.dart` (identity,
    `kill`, `pidAlive` real-host tests; the full-boot test at ~line 667 boots a
    real `opencode serve` in an isolated HOME with `chmod 755` PATH-scan setup
    at lines 758–759).
  - permission denial: `app/test/bridge/fs/linux_fs_service_test.dart`
    (`chmod 0` + `_runningAsRoot()` guard, `markTestSkipped('permission
    denial cannot be exercised as root')` at lines 54, 111, 171).
  - `$HOME` env injection: `opencode_service_boot_test.dart` line 697
    (`environment: {...Platform.environment, 'HOME': isolatedHome.path}`);
    `app/test/bridge/orb/orb_entrypoint_test.dart` lines 129, 436
    (fake-container harness `HOME: <root>/home`); `app/test/bridge/
    bridge_server_test.dart` line 2377.
  - path separators / PATH scans: `app/test/bridge/core/opencode/
    opencode_cli_test.dart` (PATH `:` split, exec-bit expectations, `sh -c`
    echo probes at lines 85/109); `findHostDocker`/`findHostGit`/`findHostGh`
    tests in `test/bridge/docker/docker_repository_test.dart` and
    `test/bridge/orb/orb_service_test.dart`.
- Named-skip convention (test side): `markTestSkipped('<reason string>')`
  (flutter_test) with a self-explanatory reason, plus an early `return`
  (the body continues after the call — several tests comment on this).
  Reasons are pinned textually by `app/test/steering/
  verification_signature_test.dart`, which reads the repo-root `AGENTS.md`
  `## Verification` section and asserts each skip reason is present there.
  Existing named reasons: `'permission denial cannot be exercised as root'`,
  `'GH_CONFIG_DIR is set in the parent environment and leaks into the fake
  container'` (orb_entrypoint_test.dart:881), the `ORB_BASE_BRANCH` analogue
  (line 1122), `'a recursive delete cannot fail as root, so the throwaway-…'`
  (orb_service_exit_paths_test.dart:1187), `'no opencode CLI on the host
  PATH'` (opencode_service_boot_test.dart:675), `'no docker daemon, or no
  orb:<hash> base image'` + `@Tags(['docker'])` (orb_shell_probe_docker_test.
  dart:1, 104, 193), and the engine-revision-pinned focus self-skip
  (`test/ui/focus_inherited_descendant_test.dart`:315, reason const at
  line 848). #540 must add Windows-routed skips on the same pattern and extend
  the AGENTS.md signature + the steering test.

## 4. Ticket #542 — app-managed binaries (opencode, cloudflared)

- `app/lib/bridge/core/opencode/opencode_binary.dart` — `OpencodeBinary`:
  **`pinnedVersion = '2.2.7'` (line 32)**; release URL
  `https://github.com/anomalyco/opencode/releases/download/v2.2.7/
  opencode-linux-$arch.tar.gz` (`_releaseUrl`, lines 100–102 — Linux asset,
  `v` prefix); dir = `XDG_DATA_HOME ?? $HOME/.local/share` +
  `/opencodebridge/opencode` (`_hostDir`, lines 105–110); `_hostArch` (line
  114: `uname -m` → `x64`/`arm64`); `ensure()` (line 51): version-file check →
  download to `.download.tar.gz` → extract member `opencode` to staging file →
  `makeExecutable` → rename → write `version` file; `OpencodeBinaryError`.
- `app/lib/bridge/tunnel/cloudflared_binary.dart` — `CloudflaredBinary`:
  **`pinnedVersion = '2026.10.7'` (line 24)**; asset
  `https://github.com/cloudflare/cloudflared/releases/download/2026.10.7/
  cloudflared-linux-$arch` (raw binary, no `v` prefix; `_hostArch` maps
  x64/arm64/**armhf**, lines 88–105); dir `…/opencodebridge/cloudflared`;
  `ensure()` (line 38) same stage-and-rename pattern; `CloudflaredBinaryError`.
- Version-sync invariant: `opencode_binary.dart` lines 30–31 ("kept in step
  with the orb base image's `OPENCODE_VERSION`", issue #173) ↔
  `app/lib/bridge/orb/orb_embedded.dart` line 85 `ARG OPENCODE_VERSION=2.2.7`
  (used at 147, 262); asserted by `app/test/bridge/orb/orb_build_context_test.
  dart` lines 156, 210 (`OPENCODE_VERSION=2.2.7`). A version bump must touch
  both consts (and the test expectations).
- OPENCODE_CLI override + PATH fallback: `resolveHostOpencodeCli`
  (`opencode_service_boot.dart` line 63): `OPENCODE_CLI` env → `findHost
  Opencode(path:)` → `OpencodeBinary().ensure()` (injectable `appManaged`
  param). The booter receives this as its `cli` seam.
- Injection seam for the executable bit: `makeExecutable` ctor param on BOTH
  binary classes (defaults `_chmod` = `chmod 755`); `downloader`, `extractor`
  (opencode), `resolveArch` are sibling seams. #542 supplies the Windows
  defaults (no-op makeExecutable, `.exe`/zip assets, `PROCESSOR_ARCHITECTURE`
  or `Platform.version` for arch, `%LOCALAPPDATA%`-style data dir) without
  breaking the Linux path or the `cloudflared_binary_test.dart` fake.

## 5. Ticket #543 — process lifecycle + port resolution

- Fixed port + loopback: `app/lib/bridge/bridge_server.dart` lines 99–102 —
  `defaultPort = 48201`, `loopbackHost = '127.0.0.1'`.
- Bind-first ordering (second-instance detection): `BridgeServer.start`
  (line 333) binds the port FIRST (`BridgeServerPlumbing.bind`,
  `app/lib/bridge/core/http/bridge_server_plumbing.dart` line 40) → then the
  opencode boot → then the tunnel starts, so a second server-mode instance
  fails on the port conflict before spawning a second tunnel/opencode. Child
  side: `kDefaultBridgeChildPort` (`bridge_child_entry.dart` line 32); a
  start failure prints to stderr, exits 1, no ready line → the launcher's
  `BridgeLaunchFailed` surfaces on the mode-choice screen.
- Bridge child lifecycle (no-respawn): client side `ProcessBridgeLauncher`
  (`bridge_launcher.dart`): SIGTERM via `BridgeChild.kill` → `exitCode
  .timeout(kBridgeKillGrace=5s)` → `Process.killPid(sigkill)` (line 305);
  early-exit watching `_watchForExit` (line 238); the ONLY respawn path is
  manual (`app.dart` `relaunchBridge`, line 495, ADR-0013). Child side:
  signal watch in `runBridgeChild` (lines 102–116).
- Tunnel capped respawn: `TunnelSupervisor` ctor (tunnel_supervisor.dart
  line 94): `killGrace 5s`, **`respawnCap 3`**, `respawnWindow 60s`,
  `connectTimeout 10s`; exit handler `_onChildExit` re-checks preconditions
  and respawns, cap enforced by `_respawnTimes`/`_respawnCapExhausted`
  (~lines 389–396); `applySetup`/`restart` reset the cap; `stop()` sets
  `_stopping` so exits are not respawned.
- Metrics-port orphan handling: `kPrimaryMetricsPort = 20241`,
  `kFallbackMetricsPort = 20242` (lines 15–16); `_resolveMetricsPort` (line
  ~348): holder is cloudflared → `_killOrphan` (SIGTERM → grace → SIGKILL) and
  use primary; holder is anything else → fallback port. Spawn argv (line ~326):
  `cloudflared tunnel --config <app-owned yml> --no-autoupdate --metrics
  127.0.0.1:<port> run <tunnel>`.
- Opencode-service lifecycle: `OpencodeServiceBooter` — `startTimeout 20s`,
  `killGrace 5s`, `portBase 4096`, `portRange 20`; cases 1–4 in `_resolve`
  (already-started / spawned / attached / re-attached); `_stopChild`
  (line 433) SIGTERM→grace→SIGKILL; `_stopByPort` (case-2) resolves the pid
  from the port via `_portHolder` and refuses to kill a pid whose identity
  check fails.
- `/proc`-based port holder: `portHolderProbe` / `_listenInodes` /
  `_processPids` / `_pidHoldsSocket` in `host_process.dart` (see §1) —
  consumers: `TunnelSupervisor._portHolder`, `OpencodeServiceBooter.
  _portHolder`, both defaulted at construction. The Windows adapter's
  `PortHolderProbe` (e.g. `netstat -ano` parse or WMI) slots into both
  without touching callers.

## 6. Tickets #544–#548 — server mode, tunnel, assisted setup, orbs, AFK

- Tunnel domain files: `app/lib/bridge/tunnel/` — `tunnel_supervisor.dart`
  (`TunnelSupervisor`, `TunnelProcess`, `hostSpawnProcess`),
  `tunnel_preconditions.dart` (`TunnelPreconditionChecker.check`: config →
  credentials (`TunnelID` present) → binary → DNS route → Access enforcement;
  `_expandHome`), `tunnel_setup.dart` (`TunnelSetup.apply`: writes the
  app-owned config + credentials, drives `cloudflared tunnel create` when no
  pasted credentials, re-runs preconditions, `(re)starts` the child),
  `tunnel_cli.dart` (`TunnelCli.login` = `cloudflared tunnel login` — opens
  the default browser on Cloudflare's consent page; `createTunnel`;
  `CliProcess`/`hostCliSpawn` seam, 5-min timeout), `cloudflared_config.dart`
  (`CloudflaredConfigFile.host()` = `~/.config/opencodebridge/cloudflared.
  yml`), `tunnel_api.dart`, `tunnel_metrics.dart` (edge-connection scrape),
  `http/tunnel_http.dart` (route table).
- App-owned tunnel files under home: config
  `~/.config/opencodebridge/cloudflared.yml` (bridge-written, spawned with
  `--config`); credentials `~/.cloudflared/<uuid>.json` (written by
  cloudflared itself — `TunnelSetup.credentialsDir` wired at
  `bridge_server.dart` line 537 to `Directory('${homeDirectory()}/.cloudflared')`).
  All other app-owned home files (one list for the port): `afk.json`
  (`app/lib/bridge/afk/afk_store.dart` line 241), `session-order.json`
  (`app/lib/bridge/sessions/order_store.dart` line 25), firebase
  `service-account.json` (`app/lib/notify/model/firebase_service_account.
  dart` line 40), orbs state root `~/.config/opencodebridge/orbs`
  (`bridge_server.dart` line ~1112), orb build context `~/.config/
  opencodebridge/orb/` (`app/lib/bridge/orb/orb_build_context.dart`),
  opencode marker/descriptor `~/.local/state/opencode/
  opencodebridge-child.json` + `service.json`
  (`opencode_service_boot.dart` lines 121–128), managed-binary dirs under
  `XDG_DATA_HOME`/`~/.local/share` (see §4).
- Assisted-setup wizard (client half): `app/lib/tunnel/presentation/
  tunnel_setup_wizard.dart` — `TunnelSetupWizardDialog` (`_submit` →
  `repository.setup(name, hostname, credentialsSource)`, line 149; `_login` →
  `repository.login()`, line 167–176); data layer `app/lib/tunnel/
  tunnel_repository.dart` — `TunnelRepository.setup/login/check/start/report`
  (POST `api/tunnel/setup|login|check|start`, step ids in
  `app/lib/tunnel/model/tunnel_report.dart` `TunnelSetupStep`); bridge side
  `tunnel_setup.dart` `TunnelSetup.apply` (sole file owner).
- Orb service + docker CLI + host mounts: `app/lib/bridge/orb/
  orb_service.dart` — `OrbService` (line 254, ctor: `imageBuilder`, `run`
  (DockerRunner), `spawn` (DockerSpawner), `git` (GitRunner), `gh`, `home`,
  `stateRoot`, `hostIp` seam, `opencodeCli`, …); the `docker create` mount
  list is lines 441–484: `-v $home/.ssh:/root/.ssh:ro`, `-v
  $home/.config/gh:/root/.config/gh:ro`, workspace/data volumes, `-v
  $stateDir:/root/.local`, env `ORB_*`; gh config staging `_stageGhConfig`
  (state dir `<id>/gh/hosts.yml` → `/root/.local/gh`, `GH_CONFIG_DIR`), opencode
  config staging `_stageConfig` (bridge URL injected, copied in), `_copyAuth`,
  `_envFiles` `.env*` injection; `hostDockerHostIp` (line 109: `ip -4 addr
  show docker0` → fallback `172.17.0.1`); PATH finders `findHostGit` (51),
  `findHostGh` (81) + runners `hostGitRunner`/`hostGhRunner`. Docker CLI seam:
  `app/lib/bridge/docker/docker_repository.dart` `DockerRepository.host`
  (line 65) / `hostCli` (line 84) / `findHostDocker` (line 427); contract
  `DockerRunner`/`DockerSpawner` in
  `app/lib/bridge/docker/docker_repository_contract.dart` (lines 48, 77).
  Entrypoint/baked context: `app/lib/bridge/orb/orb_embedded.dart` (the
  container entrypoint + Dockerfile, `OPENCODE_VERSION` ARG, gh-config
  staging logic) and `orb_build_context.dart` (materialization into the
  app-owned dir).
- AFK files: `app/lib/bridge/afk/` — `afk_wiring.dart` (`afkReaderFor(repo,
  directory)` → `GhGitHubReader(workingDirectory: Directory(directory))`, line
  39; per-repo checkout resolution), `afk_ready_gate_poller.dart`
  (`AfkReadyGatePoller` start/stop/syncArmed — the ready gate),
  `afk_component.dart` (`AfkComponent` — repo arming: `ensureSession`,
  `isArmed`, checkout resolution via `resolveRepoDirectories`, lines 124–197),
  `afk_run_service.dart` (`AfkRunService`, state machine use, per-repo
  liveness), `github_reader.dart` (`GitHubReader` abstract line 119 — all `gh`
  calls are `Process.run(ghBinary, …, workingDirectory: checkout)`;
  `GhGitHubReader` line 157; `readyLabel = 'ready-for-agent'`,
  `listLimit = 200`), `afk_spawn_gate.dart` (`AfkSpawnGate` — parallel-orbs
  cap), `afk_rules.dart`, `afk_store.dart` (`AfkStore`, `afk.json`),
  `afk_run_state.dart` (state machine).

## 7. Docs

- `docs/adr/0002-server-mode-process-model.md` — the "**Server mode v1 is
  Linux-host only**" bullet is line 16 (Decision section); same file holds the
  lifecycle facts the port re-scopes (respawn cap 3/60 s, metrics ports
  20241/20242, SIGTERM 5 s SIGKILL, second-instance port conflict).
- `GLOSSARY.md` line 3 — "A cross-platform app (**Android first, desktop
  Linux**)…" is the platform line to amend.
- Other "Linux only" textual anchors: `app/lib/bridge/core/host_paths.dart`
  line 17 comment, `app/lib/bridge/fs/fs_service.dart` lines 3–6 (the
  per-OS `FsService` seam doc — the Windows fs adapter is a new
  `FsService` implementation; the Linux one is `linux_fs_service.dart`,
  `mountsPath = '/proc/self/mounts'`), repo-root `AGENTS.md` (Verification +
  orb-sandbox sections), `docs/agents/*` triage docs reference the ADR.

## Cross-cutting

- **How domains reach host facts today.** Two patterns coexist. (1) The core
  bottom layer is imported *directly* by every domain:
  `bridge/core/host_paths.dart` (`homeDirectory`, `isAbsolutePath`) and
  `bridge/core/host_process.dart` (`portHolderProbe`, `hostKillPid`,
  `hostPidAlive`, `isCloudflaredProcess`) — the deliberate acyclic home for
  host facts (ticket #463). (2) Every other host function is a *domain-level*
  top-level function with a default, passed in as a constructor param
  (typdef seams): `TunnelSupervisor` (`ProcessSpawner`/`ProcessKiller`/
  `PidAlive`/`MetricsScraper`/`PortHolderProbe`), `OpencodeServiceBooter`
  (`OpencodeCliResolver`/`OpencodeSpawner`/kill/pidAlive/portHolder/isPortFree/
  `OpencodeProcessIdentity`), `TunnelCli` (`CliSpawner`), `OpencodeBinary`/
  `CloudflaredBinary` (`resolveArch`/`downloader`/`extractor`/
  `makeExecutable`), `DockerRepository` (`DockerRunner`/`DockerSpawner`),
  `OrbService` (`GitRunner`/`GhRunner`/`hostIp`), the client-half
  `ProcessBridgeLauncher` (`BridgeProcessSpawner`/`BridgeProcessKiller`/
  `_command`), `OAuthLoopbackServer` (plain `HttpServer.bind 127.0.0.1`,
  already cross-platform). The composition root (`BridgeServer.start` + its
  `_default*` statics) is the single place where host defaults are
  instantiated — the Windows port keeps that shape: new Windows host
  implementations selected per platform at the defaults, not per call site.
  The gaps the adapter must fill: `homeDirectory()` is a non-injectable top-
  level function (every app-owned path hangs off it), the PATH finders
  (`findHostOpencode/Docker/Git/Gh`) hard-code `PATH.split(':')` + exec-bit,
  the tar/chmod/`uname`/`ip`/`which`/`xdg-open`/`Process.killPid`/`/proc`
  calls in §1 are the raw `Process`/`Platform` touch points.
- **Test fake seams the Windows port reuses (already platform-neutral):**
  `PortHolderProbe`, `ProcessKiller`/`PidAlive`/`ProcessSpawner` (tunnel +
  booter share the same typedefs), `OpencodeChild`/`ioProcessAdapter`,
  `CliProcess`/`hostCliSpawn`, `BridgeChild`/`BridgeProcessSpawner`/
  `BridgeProcessKiller`, `DockerRunner`/`DockerSpawner`, `GitRunner`/
  `GhRunner`, `GitHubReader`, `FsService` (impl swap, not fake), the binary
  class ctors, `BrowserOpener`, `SessionSoundService({play, asset, platform,
  enabled})`, `AfkComponent(backend:)`, `OpencodeServiceBooter(marker:,
  descriptor:)` file injection. Host-real tests (the `/proc` probe tests,
  permission-denial, `chmod`-based PATH tests, `HOME`-isolation boot test,
  `sh -c` shell probes) are the set #540 must route per-OS — they exercise
  the *defaults*, so a Windows CI run needs either Windows defaults + matching
  host tests or the named-skip convention (`markTestSkipped` + AGENTS.md
  signature + `test/steering/verification_signature_test.dart`).
