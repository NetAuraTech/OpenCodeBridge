# Device verification checklist — Path A gate (issue #950)

**Who runs this:** a human, on real Android devices. The Docker/orb sandbox
cannot run Android and cannot exercise Doze / battery / OEM behavior — that is
why this gate exists. Fill every box; report the findings before the bridge /
app / robustness / cleanup / ADR-0018 batches are ticketed.

**The build under test:** `prototype/android-push-path-a`, debug APK
(`flutter build apk --debug` → `adb install
build/app/outputs/flutter-apk/app-debug.apk`). It dials its own loopback fake
SSE endpoint — no bridge, no tailnet, no Tailscale app needed for this pass.

## The two device profiles

| Profile | Device | Role |
|---|---|---|
| **Reference** | Pixel 11 — stock Android | The control: proves the mechanism works on reference Android (FGS Doze exemption, overnight screen-off survival, local-notification delivery, deep-link tap). |
| **Hard case** | Huawei P30 — EMUI | Probes Path A's real weak point: an aggressive background-service killer (dontkillmyapp ranks Huawei #1). |

**If only one device is available:** the Huawei probes the actual risk — does
Path A survive the OEM killer, the open question the research flagged as Path
A's weakest point (§2.5) — while the Pixel establishes the baseline — is the
mechanism sound at all. Ideally run both, **Pixel first as the control**: a
Huawei failure on a mechanism that works on the Pixel is an OEM finding (the
kill-wall the research predicted), not a design failure; a Pixel failure
invalidates the approach before any OEM question is worth asking.

**Huawei note:** Path A does NOT depend on Google Play Services — FCM does.
On a P30 (no GMS), FCM-based push is unavailable outright, which is exactly
why a self-managed service remains the viable option there; the EMUI
service-killing is the real test, not GMS.

## 0. Prerequisites (both devices)

- [ ] Debug APK installed; app opens.
- [ ] Android version recorded: Pixel ___ / Huawei ___ (specialUse is enforced
      API 34+; below 34 the platform ignores the type — record if relevant).
- [ ] **Ask notifications** tapped; permission granted? Pixel ___ Huawei ___
- [ ] **Start fake server** → the URL field fills with the loopback endpoint.
- [ ] **Start service** → the persistent FGS notification appears; the in-app
      log shows `SSE connected` and `event received` within ~10s.
- [ ] The event notification shows title "Session finished" + body.

## 1. Baseline mechanism (both profiles)

### 1.1 Event delivery

- [ ] Foreground: notifications arrive every ~10s. ✔/✘
- [ ] Backgrounded (home button, screen off, app NOT killed): notifications
      still arrive for ___ minutes/hours before anything changes.
- [ ] Each notification's body counter increments (no duplicates, no gaps
      beyond what the log shows).

### 1.2 Reconnect / backoff

- [ ] **Drop connections** → log shows `server closed the SSE stream`, then
      `reconnecting in 1000 ms`, then `SSE connected` again (the fake server
      is still serving — the reconnect is immediate after the 1s delay).
- [ ] **Stop fake server** (then Drop/repeat) → attempts now FAIL: the log's
      delays escalate 1000 → 2000 → 4000 → … → capped at 60000 ms. Record the
      observed sequence: ___
- [ ] **Start fake server** again → the next attempt succeeds and the delays
      reset to 1000 ms (a healthy connection clears the schedule). ✔/✘
- [ ] Dead-connection detection (~60s without traffic) is sandbox-verified
      (`test/sse_connection_test.dart`); on the device it is not directly
      triggerable against the loopback fake server (pings every 5s) — record
      if a real-bridge dead-connection case is ever observed later.

### 1.3 Notification tap / deep link

The prototype LOGS the tapped payload (`notification tapped:
payload=opencodebridge://session/proto-N`); routing it to a screen is the app
batch's job. Verify the tap arrives with the right payload in each state:

- [ ] App in foreground: tap → log line appears. ✔/✘
- [ ] App backgrounded: tap → app resumes, log line appears. ✔/✘
- [ ] App killed (Task Manager Stop, then tap): does the tap relaunch the app
      and deliver the payload? Record: ___ (this is the state the research
      calls the accepted trade — §2.7 — confirm what actually happens).

### 1.4 POST_NOTIFICATIONS denied

- [ ] Deny the permission, keep the service running: the FGS notice still
      appears in Task Manager but NOT in the drawer; the connection stays up
      (log keeps showing `SSE connected`); event notifications do not appear.
      Confirm or refute: ___

## 2. Pixel 11 — stock reference (Doze / battery)

### 2.1 Overnight Doze / screen-off

- [ ] Start the service, screen off, overnight (~8h), no interaction.
- [ ] Morning: is the service still running? Log state: ___
- [ ] Did notifications accumulate overnight? Count: ___
- [ ] `adb shell dumpsys deviceidle | grep -i mState` — record the states seen
      (active / light doze / deep doze) and whether the service survived
      transitions.
- Expected per the research (§2.4): "App process is running a foreground
  service → Network: No restrictions", even under "Screen off and doze is
  active". **Confirm or refute on the reference device** — this is the core
  Doze claim Path A rests on.

### 2.2 Battery impact

- [ ] Measure drain with the service running vs an idle baseline:
      `adb shell dumpsys batterystats --reset`, run ___ hours,
      `adb shell dumpsys batterystats > battery.txt` (Battery Historian
      optional). Record %/h: running ___ / idle baseline ___
- [ ] The persistent FGS notification UX: acceptable / noisy? Record: ___
- [ ] Wake-lock note: the prototype runs with `allowWakeLock: true` (package
      default), `allowWifiLock: false`. If drain looks bad, the device pass
      may retry with the wake lock off — record which variant was measured.

### 2.3 FGS-type acceptance (platform level)

- [ ] specialUse starts and persists on this Android version: ___ (the
      manifest/permission shape is in README.md §FGS type).
- [ ] Optional comparison: switch to the remoteMessaging shape (README.md —
      permission + manifest attribute + Dart `serviceTypes`) and rebuild:
      does it also start? Record: ___ (the platform does not judge the
      semantics; this only confirms both shapes are mechanically accepted).

## 3. Huawei P30 — EMUI (aggressive OEM — the hard case)

Context: EMUI prefers battery life over app functionality (dontkillmyapp
#1). Path A's service lives inside the app's process — every kill vector that
hits the app hits the channel. There is no public API for EMUI's killers;
the pass is observational.

### 3.1 The kill test (the real question)

- [ ] Start the service, background the app, leave it. Timeline of the first
      degradation/kill observed: ___ (check every 30 min: 30m ___ / 2h ___ /
      overnight ___)
- [ ] When it dies, HOW: process gone? service removed but process alive?
      `adb shell dumpsys activity services fr.netauratech.push_path_a` —
      record what is still there.
- [ ] Do events/notifications stop at the kill? Record the time: ___

### 3.2 EMUI defenses (try each; record the effect on survival)

- [ ] **App launch / auto-start management** (Settings → Battery → App launch,
      or the Manager app): set to Manual → manage automatically? Enable
      auto-launch? Effect on survival: ___
- [ ] **Battery optimization exemption**: grant "ignore battery optimizations"
      (Settings → Battery → App launch / protected apps). Effect: ___
      (The research §2.4: the exemption is defense against OEM/restricted-state
      killers — measure whether it actually helps here.)
- [ ] **Lock the app in recents** (pull-down / lock icon on the app card):
      effect: ___
- [ ] **Sleeping apps / hibernation**: does EMUI hibernate or restrict the app
      after inactivity? Record: ___
- [ ] Best configuration found: ___ (this feeds the real implementation's
      OEM-guidance batch, if ticketed).

### 3.3 Recovery paths

- [ ] After a kill: does anything bring the service back on its own?
      (Prototype: `autoRunOnBoot: false`, `autoRunOnMyPackageReplaced: false`,
      plugin `allowAutoRestart: true` — record what actually happens: ___)
- [ ] Reboot the device → does the service come back? Expected: NO (no boot
      wiring in the prototype) — confirm: ___
- [ ] Manual restart (open the app, Start service): how long does the user
      stay silent? Record the UX cost: ___

### 3.4 No-GMS confirmation

- [ ] The prototype runs and delivers notifications on the P30 with no Google
      Play Services dependency (unlike FCM). Confirm: ___

## 4. Task Manager Stop / force-stop (both profiles — the accepted trade)

- [ ] Task Manager → **Stop** on the app → the service dies, notifications
      stop (silent until restart). Confirm: ___
- [ ] `adb shell am force-stop fr.netauratech.push_path_a` → same behavior?
      ___ (optional: on next start, `ApplicationExitInfo` reason
      `REASON_USER_REQUESTED` — the research §2.7 notes the system sends no
      callbacks on Stop).
- [ ] Relaunch the app manually → Start service works again; the connection
      re-establishes. Confirm: ___
- This confirms the trade the research accepted up front (§2.7): **a killed
  app delivers no notifications until the user restarts it** — Android's
  user-control contract, not a defect of the design.

## 5. Findings summary

| Check | Pixel 11 (reference) | Huawei P30 (EMUI) |
|---|---|---|
| Mechanism works (event → notification) | | |
| Backgrounded survival (time) | | |
| Overnight Doze / screen-off survival | | |
| Battery drain (%/h, service vs idle) | | |
| OEM kill (time to first kill, how) | n/a (stock) | |
| EMUI defenses that help | n/a | |
| Reconnect / backoff escalation | | |
| Tap → deep-link payload (fg/bg/killed) | | |
| Task Manager Stop trade confirmed | | |
| specialUse accepted by the platform | | |
| remoteMessaging accepted (optional) | | |
| No-GMS delivery | n/a | |

## Verdict (fill after the pass)

- [ ] Path A validated on the reference device (mechanism + Doze + battery).
- [ ] OEM behavior documented: survives / mitigations found / does not survive.
- [ ] FGS-type recommendation (specialUse) confirmed or revised by the pass.
- [ ] Blockers / surprises: ___
- [ ] Decision for the maintainer: ticket the downstream batches
      (bridge / app / robustness / cleanup / ADR-0018), or revisit the
      approach (Path B fallback for aggressive-OEM users stays documented,
      not built).
