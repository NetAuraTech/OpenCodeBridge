# Android push without FCM — self-managed foreground service vs UnifiedPush

**Date:** 2027-01-02
**Ticket:** https://github.com/NetAuraTech/OpenCodeBridge/issues/948
**Method:** every cited URL verified HTTP 200 at fetch time (2027-01-02); GitHub repos/issues verified via the GitHub API at fetch time; claims are quoted from, or directly implied by, the fetched pages. Repo docs (ADRs), the notify sources, and the Android manifest are cross-referenced locally and not treated as fetched URLs. Where a page did not state something explicitly, it is flagged "to verify" rather than asserted.

## TL;DR

Start with the contradiction this ticket must settle: **"flutter_unifiedpush without ntfy" is a contradiction in terms.** UnifiedPush *fundamentally* requires a distributor app — the FAQ: "Your application server sends push messages to the mobile application through a distributor (e.g. ntfy or NextPush)"; the distributors page: "In order to use UnifiedPush, **you need to choose a distributor to use**"; and the `unifiedpush` package's own README: "To receive notifications with UnifiedPush, users must have a dedicated application, a distributor, installed on their system." Path B is therefore never "no second app" — it is "a second app that is not Google." **Path A (a self-managed Android foreground service holding a persistent socket to the bridge over the tailnet) is the only no-distributor option.**

Path A rides infrastructure the phone already runs (the Tailscale client, ADR-0014) and reuses the most repo machinery (the ADR-0001 HTTP/SSE boundary, the volatile device registry, the notify seam). Its costs: the Android 14+ foreground-service type declaration + Play Console review (`specialUse` is the honest type — `dataSync` is disqualified by its 6h/24h cap), OEM battery killers, and the accepted trade — **app fully killed (Task Manager Stop, force-stop, or an OEM kill with no restart path) → no OpenCodeBridge notifications until the user restarts the app.**

Path B's one structural win: the delivery channel lives in the *distributor's* process, not the app's — killing OpenCodeBridge does not kill the channel, and the distributor's MESSAGE broadcast can wake the app (the spec's RAISE_TO_FOREGROUND service exists precisely so "the application [can] start a foreground service from the background without unrestricted battery usage rights"). Its costs: a second app + server-URL setup, a self-hosted ntfy server as a new app-owned child (ADR-0013), and the bridge becoming a Web Push sender (RFC8030/8291/8292 VAPID). It does not escape OEM killers — it moves them onto the distributor.

**Firebase/FCM is rejected for this architecture (§4)** — traced, not implied: the per-user Firebase project + service-account paste is exactly the setup burden this ticket removes; the "shared/generic service account" shortcut is not viable (a secret server credential distributed across N independent bridges, quota concentration, project-wide IAM isolation) even though FCM's token-addressed routing means a shared project does not leak notifications across bridges; and under Path A it is redundant — the bridge already emits these events over the HTTP/SSE boundary. **v1 recommendation: drop FCM for Android push**; the Desktop/bridge emits over the existing boundary, the mobile app delivers via the foreground-service socket (Path A), and UnifiedPush+ntfy (Path B) is the documented fallback for aggressive-OEM users.

iOS is out of scope (deferred): UnifiedPush cannot run a distributor on iOS at all.

## 1. The contradiction to settle first: UnifiedPush *is* the distributor

**The FAQ answer.** "How does UnifiedPush work?" — "Your application server sends push messages to the mobile application through a distributor (e.g. ntfy or NextPush). The distributor tells the mobile application the configuration it needs to know to do it." ([FAQ](https://unifiedpush.org/users/faq/))

**The distributors page is blunter.** "In order to use UnifiedPush, **you need to choose a distributor to use**. A distributor is the application that serves as **the middle-man that receives the notification** from its server and pushes it to your other applications on your phone." And: "Central to the distributor is **its push server** … you often have a choice of using the distributor's default push server, or hosting your own."

**The client library says the same.** The `unifiedpush` package's README: "To receive notifications with UnifiedPush, users must have a dedicated application, a distributor, installed on their system."

**The spec hard-codes it.** AND_3.1.0 requires the distributor to expose a Registration Broadcast Receiver (`org.unifiedpush.android.distributor.REGISTER`/`UNREGISTER`/`MESSAGE_ACK`) and a Link Activity (`unifiedpush://link`), and the app to expose a Messaging Broadcast Receiver (NEW_ENDPOINT / MESSAGE / UNREGISTERED / REGISTRATION_FAILED / TEMP_UNAVAILABLE) plus the RAISE_TO_FOREGROUND service. There is no spec path in which the app receives push without a distributor in the middle.

**The FCM-based distributor is not an escape hatch.** gCompat-UP is "a distributor that uses Google Play Services. It is mainly designed for testing purposes" — a UnifiedPush *front* for FCM, i.e. the Google dependency this ticket exists to remove, wrapped in distributor plumbing.

**Verdict:** "flutter_unifiedpush without ntfy" is a contradiction in terms — Path B always means a second app on the phone (plus, for self-hosting, a push server). The ticket's "no distributor app" constraint excludes Path B as the *default*; Path B survives only as an opt-in fallback. Path A is the only no-distributor option.

## 2. Path A — self-managed foreground service + persistent socket

### 2.1 Mechanism

The phone's app runs an Android foreground service holding a long-lived SSE (or WebSocket) connection to the bridge over the tailnet — the same `tailscale serve` front (MagicDNS URL, loopback-only bridge) that client mode already dials (ADR-0014); the Tailscale Android client is already a required install for remote access ("accept the prompts to install a VPN configuration, and allow push notifications", [Tailscale Android install](https://tailscale.com/docs/install/android)). Events arrive on the connection; the service posts local notifications (the app already owns deep links — the `opencodebridge://` scheme, `DeepLink.sessionUri`/`containerUri`). Nothing new is installed on the phone. Bridge side: fan-out to registered connections — the notify seam's `FcmSender` abstraction generalizes to a socket sender (§7).

### 2.2 The foreground-service type (Android 14+)

"Beginning with Android 14 (API level 34), you must declare an appropriate service type for each foreground service" plus the type-specific permission. Today's manifest declares only INTERNET + POST_NOTIFICATIONS — `FOREGROUND_SERVICE`, the type permission, and the `foregroundServiceType` attribute are all new.

- **`dataSync` — disqualified for a persistent socket.** "Runtime prerequisites: None", but apps targeting API 35+ hit the cap: "The system permits an app's `dataSync` services to run for a total of 6 hours in a 24-hour period"; "The 6-hour time limit is shared by all of an app's `dataSync` foreground services"; the timer resets only "if the user brings the app to the foreground"; starting another dataSync service after exhaustion throws `ForegroundServiceStartNotAllowedException` ("Time limit already exhausted for foreground service type dataSync"); and Android 15 forbids `BOOT_COMPLETED` launches of dataSync. A 24/7 socket cannot live under that cap.
- **`remoteMessaging` — narrow official description.** "Transfer text messages from one device to another. Assists with continuity of a user's messaging tasks when they switch devices." Play's use-case row is looser ("Relay text communication to another device … Not limited to SMS") but its demo video must "show the user initiate the syncing or transfer of text messages and transferring between the phone and an external web client or device" — a stretch for server→app event push. Possible, but a review risk without guidance.
- **`specialUse` — the honest type.** "Covers any valid foreground service use cases that aren't covered by the other foreground service types", declared with the `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` manifest property: "These values and corresponding use cases are reviewed when you submit your app in the Google Play Console"; FAQ: "All foreground service types are subject to review." Subtype: real-time delivery of the user's own bridge events to this app.
- **Launch paths exist.** The background-start exemptions include "After the device reboots and receives the `ACTION_BOOT_COMPLETED` … or `ACTION_MY_PACKAGE_REPLACED` intent action in a broadcast receiver" and "The user turns off battery optimizations for your app" — and Android 15's `BOOT_COMPLETED`-forbidden list (dataSync, camera, mediaPlayback, phoneCall, mediaProjection, microphone) does **not** include specialUse or remoteMessaging.

### 2.3 Play policy and the declaration

The FGS permission policy allows declaration only if the use "provides a feature that is beneficial to the user and relevant to the core functionality of the app", "is initiated by the user or is user perceptible", "can be terminated or stopped by the user", "can't be interrupted or deferred by the system without causing a negative user experience or causing the user anticipated feature to not work as intended", and "runs only for as long as necessary to complete the task". The Play Console declaration (App content page) requires: a description of the functionality, the user impact if the task is deferred/interrupted, a demo video, and use-case selection. Honest tension to flag: "runs only for as long as necessary" vs a 24/7 socket — the declaration must argue the service runs only while the user has notifications enabled and can stop it (Task Manager Stop exists precisely for this). FGS type permissions are install-time normal permissions: "Users cannot revoke these permissions."

### 2.4 Battery, Doze, restricted state

- **Doze is covered while the service runs.** The power-details app-state table: "App process is running a foreground service → Network: No restrictions" — even under "Screen off and doze is active", where everything else gets "Restricted during doze" (Doze "Suspends network access").
- **The FCM counter-argument, honestly.** "FCM provides a single, persistent connection to the cloud. All apps needing real-time messaging can share this connection. This shared connection significantly optimizes battery consumption by making it unnecessary for multiple apps to maintain their own, separate persistent connections, which can deplete the battery rapidly." That argument is fleet-scale (millions of apps sharing one connection); this app is a single-user personal tool with exactly one connection to a host the user owns. Path A's battery cost is real but bounded.
- **Restricted state can kill the service.** "Restricted: Fully prevents an app from running in the background"; on AOSP 9+ a restricted app "Can't launch foreground services / Existing foreground services are removed from the foreground / Alarms aren't triggered / Jobs aren't executed"; Android 13+ restricted apps get no `BOOT_COMPLETED` until manually launched. And the excessive-wake-lock trigger — "1 partial wake lock held for an hour when screen is off" — is exactly the persistent-socket pattern the system notices and may prompt the user to restrict.
- **Battery-optimization exemption: conditional.** Play policies "prohibit apps from requesting direct exemption from Power Management features—Doze and App Standby—in Android 6.0 and above unless the core function of the app is adversely affected"; the acceptable-use table accepts exemption requests where the app "can't use FCM because of technical dependency on another messaging service or Doze and App Standby break the core function of the app". Path A's honest posture: the FGS already covers Doze (network unrestricted while running); an exemption request (`ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, checkable via `isIgnoringBatteryOptimizations()`) is defense against OEM/restricted-state killers and should be user-initiated — `flutter_foreground_task` ships `requestIgnoreBatteryOptimization()` for exactly this.
- **POST_NOTIFICATIONS.** "Apps don't need to request the `POST_NOTIFICATIONS` permission in order to launch a foreground service. However, apps must include a notification when they start a foreground service" — and if denied, the user still sees "notices related to foreground services in the Task Manager but don't see them in the notification drawer": the connection can stay up with notifications off, but the user then gets no event notifications.

### 2.5 OEM killers — Path A's weakest point

dontkillmyapp ranks vendors by background-app killing — "Android manufacturers listed below prefer battery life over proper functionality of your apps": "#1 Huawei … #2 Xiaomi … #3 OnePlus … #4 Samsung … especially after Android P update" (then Meizu, Asus, Oppo, Vivo, realme, Motorola…; AOSP/Pixel/Nokia/HTC score clean). Xiaomi's page documents the MIUI background-autostart permission, app pinning/locking in recents, "MIUI optimizations" in developer options, and battery-manager protected apps — with no public APIs for any of it. The `flutter_background_service` FAQ admits the problem in two lines: "Some android device manufacturers have a custom android os for example MIUI from Xiaomi. You have to deal with that policy." and "Service killed by system and not respawn? Try to disable battery optimization for your app." Path A's service lives inside the app's process — every kill vector that hits the app hits the channel.

### 2.6 Flutter package reality

- **`flutter_foreground_task` 11.0.3** (published Sep 7, 2026; verified publisher pravera.me; MIT; 584 likes / 330k downloads) — the active choice: TaskHandler in a service isolate with two-way comms (`sendDataToMain`/`sendDataToTask`/`addTaskDataCallback`), `autoRunOnBoot`/`autoRunOnMyPackageReplaced`, `allowWakeLock`/`allowWifiLock`, `requestIgnoreBatteryOptimization()`/`requestNotificationPermission()` utilities; documents the Android 15 dataSync cap and BOOT_COMPLETED restrictions. Caveat: the package's manifest sample declares `android:foregroundServiceType="dataSync|remoteMessaging"` and `startService` accepts manual `serviceTypes` — specialUse is in the type list, but the specialUse path through the package is **to verify** before committing; the fallback is a minimal Kotlin FGS + MethodChannel. Requires Kotlin 2.2.20+/Gradle 8.11.1+.
- **`flutter_background_service` 5.1.0** (last published Dec 21, 2024 — ~2 years stale; maseka.dev; MIT; 1.59k likes / 129k downloads) — its README's socket.io-in-a-background-service example is *exactly* the Path A pattern ("Very useful to fetch realtime data from a server and push notifications"), and `isForegroundMode: false` "requires disabling battery optimization so that the service stays up when the user closes the application" — but the stale Gradle 7.4.2/Kotlin 1.8.10 requirements and the two-year publish gap make it the wrong base today.

### 2.7 The app-killed trade-off (accepted)

Android 13+ Task Manager: "When the user presses the **Stop** button next to your app in the Task Manager … your **entire app stops**, not just the running foreground service", and "The system doesn't send your app any callbacks when the user taps the **Stop** button" (check `REASON_USER_REQUESTED` via `ApplicationExitInfo` on restart). Scheduled jobs/alarms still fire — but the socket is gone. Force-stop behaves the same. So: **a killed app means no OpenCodeBridge push until the user restarts it.** This is the trade this ticket accepts; it is Android's user-control contract, not a defect of the design — no foreground-service approach removes it.

**Verdict:** Path A is the only option that needs no second app, and it reuses the most repo machinery (tailnet already on the phone, HTTP/SSE boundary, volatile registry's drop tolerance, the `FcmSender` seam). Its costs are concrete and bounded: a one-time Play declaration/review for specialUse, OEM-killer vulnerability mitigated (not solved) by battery-optimization exemption + user guidance, a persistent FGS notification, and the app-killed silence window.

## 3. Path B — UnifiedPush + distributor + self-hosted ntfy

### 3.1 Mechanism (spec AND_3.1.0)

Flow: the app registers with the distributor (connection token — UUIDv4 recommended, ≤100 bytes — plus optional VAPID public key, 87 bytes, P-256/SEC1/base64url) → the distributor returns NEW_ENDPOINT (the push-server URL: RFC8030 "Generic Event Delivery Using HTTP Push", ≤1000 bytes, capability-URL entropy recommended) → the app sends the endpoint to its server → the server sends Web Push to the push server: RFC8030 request format, RFC8291 required payload encryption ("Its size is between 1 and 4096 bytes (inclusive). It means the cleartext content is at most 3993 bytes"), RFC8292 VAPID sender authorization (per the package README, "optional with most distributors, required by others"; the spec carries a `VAPID_REQUIRED` registration failure) → the distributor broadcasts MESSAGE to the app and "MUST raise the application to the foreground importance for 5 seconds". The RAISE_TO_FOREGROUND service: "The distributor MAY bind to this service during 5 seconds when sending a message to raise the application to the foreground. This allows the application to start a foreground service from the background without unrestricted battery usage rights." Urgency follows RFC8030 §5.3 (very-low → high by device state: power/Wi-Fi/low battery).

### 3.2 Distributor landscape

- **ntfy** — Android distributor; "License: Apache2 | GPLv2"; server at github.com/binwiederhier/ntfy; "Technology: WebSockets (default) or HTTP JSON stream (Like HTTP Server Sent Events)"; self-hostable ("installed with a package, available for most Linux distributions, with Docker, or using the standalone binary").
- **NextPush** — "a push server that can be hosted as a Nextcloud app" (AGPL-3.0, Redis-backed).
- **Sunup** — "Mozilla's autopush-rs server. It can be self-hosted with or without Docker"; WebSocket; "doesn't contain a built-in gateway".
- **Conversations** — XMPP delivery via the up.conversations.im rewrite proxy (self-hostable).
- **KUnifiedPush** — Linux/KDE; can use ntfy, Gotify, autopush-rs, or NextPush servers.
- **gCompat-UP** — FCM-based, "mainly designed for testing purposes" — rejected (§1).

The FAQ confirms self-hosting is first-class: "Yes! You can self-host your own push service using ntfy, NextPush, or others to have full control over your notifications and data."

### 3.3 Self-hosting ntfy on the bridge host

The server is a userspace static binary: "The ntfy server comes as a statically linked binary and is shipped as tarball, deb/rpm packages and as a Docker image. We support amd64, armv7 and arm64" — run with `ntfy serve`. As an app-owned child it fits ADR-0013's process model (a userspace child the app spawns and supervises — unlike `tailscaled`, which ADR-0013's amendment treats as a *piloted system service*). Lockdown for a UP-only server: `auth-default-access: "deny-all"` + user accounts, and "make UnifiedPush topics (which start with up*) writable by anyone: `ntfy access '*' 'up*' write-only`". The phone reaches the server over the tailnet — the same ADR-0014 prerequisite Path A has (the server binds on the host; the phone dials it as a tailnet member — the exact fronting, `tailscale serve` vs the host's tailnet address, is an implementation choice, to verify). User setup cost: install the ntfy app, "If you're self-hosting ntfy, enter your server's URL", pick it as the distributor in OpenCodeBridge. The Distributors page names the trade honestly: "The downside is the complexity and time in getting up and running, so it depends on how important complete control is to you." (The project keeps a dedicated troubleshooting page for self-hosted ntfy setups.)

### 3.4 Client and bridge integration

Client: the `unifiedpush` package (6.2.1, verified publisher unifiedpush.org, Apache-2.0, published Nov 25, 2026) — `UnifiedPush.initialize(onNewEndpoint/onRegistrationFailed/onUnregistered/onMessage/onTempUnavailable)`, `registerApp(instance, vapid: ...)`, `getDistributors()`/`saveDistributor()`, and `unifiedpush_ui` "provides a dialog to pick the user choice". Background starts pass `--unifiedpush-bg` to the dart executor ("When the application starts from the background, an argument (`--unifiedpush-bg`) is passed to the dart executor"), so the app needs no persistent service of its own — matching the FAQ's battery claim: "It avoids the need for apps to run background services, reducing battery usage compared to traditional methods." Dependency friction is documented in the package README (webcrypto android-31 override; tink duplicate-class resolution). Bridge: becomes a Web Push sender — VAPID keypair, endpoint/subscription registry (per device), RFC8291 payload encryption, HTTP POST to each distributor endpoint (RFC8030). The `FcmSender` seam generalizes the same way Path A's does (§7).

### 3.5 Reliability and battery — the real delta

- **Channel fate.** The delivery channel lives in the *distributor's* process. An OEM kill or crash of OpenCodeBridge does not take the channel down, and the distributor's MESSAGE broadcast reaches the app's receiver — an explicit broadcast can start a stopped-but-not-force-stopped app process, and RAISE_TO_FOREGROUND then lets it hold foreground importance. Path A has no equivalent wake path: when the app process dies, the socket dies with it, and only BOOT_COMPLETED/MY_PACKAGE_REPLACED/battery-exemption restarts it.
- **Battery.** The app itself needs no persistent service — but the distributor is a background app too: ntfy's own quickstart says "Grant the necessary permissions (e.g., notifications and battery optimization exemptions) to ensure it runs properly in the background." OEM killers are *moved*, not eliminated.
- **Force-stop.** A force-stopped OpenCodeBridge is in Android's stopped state and does not receive broadcasts until manually launched — the same silence window as Path A. What Path B changes is the *involuntary*-kill window (crash, OEM service kill), not the user's Stop.
- **Message size.** 1–4096 bytes per message (cleartext ≤3993) — fine for the notify payload shape (title/body/link), but it caps payload richness vs a socket connection.

**Verdict:** Path B's structural win is real but narrow: the channel outlives the app's process and can wake it. Everything else is a cost — a second app, server-URL configuration, a supervised ntfy child, a Web Push sender on the bridge, dependency friction, and OEM vulnerability relocated onto the distributor. It is a fallback for specific devices, not a better default.

## 4. Firebase/FCM rejected — the incumbent, traced

The repo's current Android push path is FCM (ticket #9 research: `docs/research/bridge-fcm-push.md`; `README.md`: "in server mode the bridge sends FCM push for the moments that matter"). This section records why it is the wrong fit for *this* architecture, so the v1 drop is traced rather than implied.

### 4.1 The per-user setup burden

Push today is opt-in per Firebase project, and the setup is user-supplied: the Settings notifications section carries "the push setup steps — the Firebase project pasted once (client mode) or the service account pasted once (server mode)" (issue #24). Client mode: "the user pastes the `google-services.json` of their Firebase project (the Firebase Console downloads it for this app's Android package)". Server mode: the bridge authenticates with a service account — the ticket-#9 research is explicit that "Both approaches use **Firebase service account credentials** for authentication", obtained by downloading the "service account key JSON from Firebase Console"; the bridge pins "The service-account path … at start (issue #511)", and the Settings-save reload (#511) re-runs it in-process. So every user who wants notifications must: create a Firebase project, download the project config or a service-account key, and paste it into Settings. That is exactly the setup burden this ticket is removing — and it is a *secret* the user must now protect on the bridge side.

### 4.2 The shared-service-account shortcut, and why it fails

**The routing fact first — a shared project does not leak across bridges.** FCM is token-addressed, not project-broadcast: the REST send API targets "a Firebase Installation ID (FID), registration token, topic, or condition" (`POST https://fcm.googleapis.com/v1/projects/{project_id}/messages:send`). The repo uses strictly the per-token form: `NotifyService.send` iterates its `_devices` map ("Sends the push to every device that has [kind] enabled") and calls `sender.send(token: token, …)` per device; `FirebaseAdminFcmSender` posts a single token via `messaging.send`; `FcmHttpV1Sender` POSTs to `projects/{projectId}/messages:send` with a `required String token` (googleapis_auth exchanges the service-account JWT for a one-hour OAuth2 token). There are no topics, no multicast, no conditions anywhere in `app/lib` — even though the Admin SDK exposes "send, sendEach, sendEachForMulticast, topic management". Consequence: bridge A only ever reaches the device tokens registered with bridge A; a shared Firebase project does **not** broadcast one bridge's notifications to other bridges' users, and the tailnet is irrelevant to FCM routing (delivery goes via Google's public infrastructure, `fcm.googleapis.com`, not the tailnet).

**Why it is still rejected:**

- **The service account is a secret server credential.** Sharing one means distributing it across N independent bridges; anyone who extracts it can send as the project and burn its quota. Today each user's bridge holds only that user's own credential.
- **Quota/abuse/rate-limits concentrate on the maintainer's single project** — one abusive or buggy bridge degrades push for everyone.
- **Isolation relies entirely on each bridge only registering its own devices.** The account is not scoped per-bridge (IAM is project-wide: `cloudmessaging.messages.create` on the parent project); a leaked device token is addressable by any bridge holding the shared account, because token is the only addressing and the account grants send to any token in the project.
- **It makes the maintainer the third party operating infrastructure for all users** — the inverse of the product's private-tailnet, no-third-party-service posture — and notification content would traverse Google's servers on every send.

**Caveat to record — never fan out via a shared FCM topic.** A topic is project-scoped: every subscriber of that topic in the project receives the message, and any holder of the shared account can publish to it — so a shared topic name *would* broadcast across users regardless of publisher. Today's per-device-token design avoids this; keep it that way. (If a shared project were ever revisited, per-bridge topic namespacing is the only safe fan-out shape — and the rejection reasons above still apply.)

### 4.3 Posture inconsistency

The product's posture is private and tailnet-first: the bridge is loopback-only (ADR-0001), remote access is `tailscale serve` over the user's own tailnet (ADR-0014), and the manifest calls the app "a pure client" reaching the bridge over the tunnel's HTTPS. FCM routing sends notification content (title, body, deep link) through Google's public infrastructure — the one hop that leaves the tailnet, with a third party in the delivery path. FCM's platform advantages are real and worth naming honestly (the shared-connection battery argument in §2.4; high-priority messages get "No execution limits" in Doze and are a background-start exemption) — but at single-user scale they buy nothing Path A does not already have inside the tailnet, and they cost the posture.

### 4.4 Redundancy under Path A

The bridge already emits these events over the existing HTTP/SSE boundary (ADR-0001) for the in-app channel — `PushDispatcher` fans out to registered connections regardless of push transport, and a suppressed push event "still reaches the client-side notification center, which reads the event stream independently of this fan-out". Under Path A, the mobile foreground service receives those same events over the tailnet socket and posts local notifications. The Desktop/bridge side then drops, with zero loss of delivery behavior: the service account (server mode), the Firebase project paste (client mode), the Firebase dependencies (`firebase_admin_sdk`, `firebase_core`, `firebase_messaging` in `app/pubspec.yaml`), and the Settings-save reload machinery (#511: start-pinned service-account path + in-process reload handoff). Firebase then adds only friction + a secret to protect on the sender side — nothing on the delivery path needs it.

### 4.5 The "classic app" model does not map here

The standard counter-argument — "every app ships with one Firebase project; just use a shared/generic one" — describes a **classic app with one backend sender**: the developer's server holds the secret, users' devices register tokens, the secret never leaves the developer. This product has **N independent bridges/senders** — each user self-hosts their own bridge on their own host. There is no single developer backend to hold the secret; sharing one service account across N independent senders is not the classic model, it is N senders holding the maintainer's secret (§4.2). The per-user-project design *is* the classic model applied N times — and its cost is exactly the §4.1 friction. Path A sidesteps the whole question: no push project, no secret, no third party.

**Verdict:** FCM is rejected for v1 — neither the per-user project/setup (friction + a secret per user) nor the shared-account variant (secret distribution, quota concentration, project-wide isolation, third-party posture). The `FcmSender` seam generalizes rather than blocks this: the sender abstraction survives, the Firebase implementation does not.

## 5. Side-by-side (Android)

| Axis | Path A — self-managed FGS + socket | Path B — UnifiedPush + ntfy | FCM (rejected, §4) |
|---|---|---|---|
| Second app on the phone | None | ntfy (or another distributor) + server-URL setup | None — but Firebase project + credential paste |
| Setup burden per user | Notifications toggle + FGS permission prompts | Install distributor, set server URL, pick distributor | Create Firebase project, paste project config / service account |
| Google dependency | None in delivery; Play review gate for the FGS declaration | None in delivery (gCompat-UP variant is FCM — rejected) | Delivery *is* Google (content traverses Google infra) |
| Delivery-channel fate | The app's process — dies with the app | The distributor's process — survives app death; can wake the app | Google's system connection — platform-managed |
| Doze behavior | FGS running → "Network: No restrictions" | App needs no persistent service; distributor holds the connection | High priority: "No execution limits" in Doze |
| OEM killers | Kills the service in-process | Relocated to the distributor | Largely immune (system connection) |
| User Stop / force-stop | "entire app stops", no callbacks → silence until restart | Stopped state blocks delivery → same window | App must restart to receive — same window |
| Battery profile | One persistent socket + FGS notice; bounded (single-user) | No app-side persistent service | Shared system connection (fleet-scale argument) |
| Play burden | FGS type declaration + App content declaration + review | No FGS declaration for the app | FCM quota/priority rules |
| Bridge-side work | Generalize `FcmSender` → socket sender (small) | Web Push sender + endpoint registry + ntfy child (large) | None (incumbent) — but secret handling + #511 reload |
| Secret to protect | None | None on the bridge (server ACL) | Service-account JSON per bridge |
| Tailnet prerequisite | Yes — socket rides `tailscale serve` | Yes — the phone's ntfy app reaches the server | No (public internet) |

## 6. Prior art (verified, and what could not be verified)

- **goose-roaming** (aaif-goose/goose issue #10906, closed) — the coding-agent world's answer to "reach my device without vendor push" is a self-managed endpoint, not FCM: "`goose-roaming` gives any goose agent a peer-to-peer, NAT-traversing ACP endpoint (iroh QUIC + relays, end-to-end encrypted, allowlist-gated)", with SSH-style key pairing and connection cards. Adjacent to Path A's posture: own the transport, skip the vendor push channel.
- **clrd** (thejdubb02/clrd, Apache-2.0, Go, pre-1.0 0.3.0) — "Self-hosted notifications. Dismiss once, gone everywhere."; its README states "Android works without Google Play Services" — a verified instance of the self-hosted-notification-server + Android-app pattern this ticket explores, positioned as an ntfy/Gotify alternative (server: "one 16.3 MB binary … ntfy 2.38.1: 77.5 MB", measured 2026-12).
- **svarla** (packetmoose/svarla) — "Self-hosted VoIP/SMS app: make calls and send SMS from your own numbers via USB modems or cloud providers" — adjacent self-hosted messaging prior art.
- **Could not verify (recorded for honesty):** a goose "push-without-relay" research write-up — not found in aaif-goose/goose via GitHub issue/code search at fetch time; "Acktide" — not found; "IRNoti" — a commercial Iranian notification platform, not an instance of this pattern (the ticket's example list was loose). None change the analysis; they are recorded so the record does not overstate.

## 7. Integration with the existing notify seam

Today's shape (all local): the bridge's notify domain — `FcmSender` (`app/lib/bridge/notify/fcm_sender.dart`: abstract `send({token, title, body, link, highPriority})`, `FirebaseAdminFcmSender`, `defaultFcmSender()` with `OPENCODEBRIDGE_FCM_TRANSPORT=http` → `FcmHttpV1Sender`); `NotifyService`'s device registry (token→kinds, token→QuietHours (#783); "registry is in-process and volatile on purpose … a device that stops re-registering simply stops receiving"; "Each device's plan is a single non-durable primary channel"); the HTTP routes (`POST /api/notify/device-token` with `{token, events, quietHours}`, 400 malformed / 503 `notify_unconfigured`; `POST /api/notify/reload` — the Settings-save handoff, issue #511); `PushDispatcher`'s EventConnection fan-out (docker stopped/crashed with a 5-min per-name throttle, turnCancelled, permissionAsked, session execution outcomes); the app-side client (`app/lib/notify/notify_client.dart`: `registerDevice`/`reload`); the Settings setup steps (`app/lib/notify/presentation/notify_section.dart`, issue #24: Firebase project paste / service-account paste); deep links (`DeepLink.sessionUri`/`containerUri`, the `opencodebridge://` scheme); and the manifest's "pure client" posture with only INTERNET + POST_NOTIFICATIONS.

**Path A changes:** `FcmSender` generalizes to a push-sender abstraction over registered socket connections (SSE/WS); the device-token route's identity shifts from FCM token → connection identity; the reconnect posture matches the registry's existing drop-and-re-register tolerance, and the durable session seq the SSE event stream carries (ADR-0001) is the dedup material for a reconnecting consumer. Quiet hours, DeliveryPlan policy, dispatcher classification, and deep links are unchanged. ADR-0010's boundary is untouched (bridge stays loopback-only; the socket rides `tailscale serve`). The Firebase implementation and its Settings setup steps go away (§4.4).

**Path B changes:** the bridge gains a Web Push sender + endpoint/subscription registry; the device-token route gains an endpoint/VAPID-key payload shape; the ntfy server becomes a new supervised child in ADR-0013's vocabulary. Everything else — dispatcher, quiet hours, plans, deep links — is unchanged.

**Either way:** the sender abstraction is the seam both paths generalize; the FCM implementation is the one that leaves (§4).

## Recommendation

**v1 recommendation (explicit): drop FCM for the Android push feature.** The Desktop/bridge emits over the existing HTTP/SSE boundary (ADR-0001) — it already does, for the in-app channel — and the mobile app delivers via the foreground-service socket (Path A). Firebase is removed from the sender side entirely: no Firebase project per user, no service-account secret, no Settings-save reload for notify config (#511's notify half), no firebase deps in `pubspec.yaml` (§4.4). The "classic app" model does not map: a classic app has one backend sender; this product has N independent bridges — sharing one service account across N senders is not that model (§4.5).

**Path A is the v1 posture** because: (1) it is the only option meeting the ticket's actual constraint — no distributor app; (2) it rides infrastructure the phone already runs (the Tailscale client, ADR-0014); (3) it reuses the most repo machinery (HTTP/SSE boundary, volatile registry's drop tolerance, the sender seam, quiet hours, deep links); (4) the Play gate is a one-time cost — a specialUse declaration (subtype: real-time delivery of the user's own bridge events) with a demo video, and the policy criteria are arguable: user-perceptible (persistent FGS notification), user-stoppable (Task Manager), running only while notifications are enabled.

**Path B (UnifiedPush + self-hosted ntfy) is the documented fallback for aggressive-OEM users**, not a built-in default: for devices where dontkillmyapp-ranked OEM killers make the foreground service untenable, the user installs the ntfy distributor and points it at a self-hosted server. Path B's structural win (the channel outlives the app's process; the distributor can wake the app) is real but narrow — OEM killers move onto the distributor, and a force-stopped app is silent under both paths. Build it only if users actually hit the kill wall; the bridge-side Web Push sender + ntfy child supervisor is the larger of the two builds.

**Accepted trade, stated up front:** an app that is fully killed — Task Manager Stop, force-stop, or an OEM kill with no restart path — delivers no OpenCodeBridge notifications until the user restarts the app. This is Android's user-control contract (no callbacks on Stop; stopped state blocks broadcasts), not a defect of either path; Path B narrows only the *involuntary*-kill window.

**iOS: out of scope (deferred).** Apple support has not started, and neither path changes that: "iOS doesn't support running services in the background, so running a UnifiedPush distributor won't be possible without jailbreaking or Apple's approval for the foreseeable future." iOS push would need a separate line of work — noted for when Apple support starts, not analyzed here.

**Do not build the hybrid now.** Same posture as `docs/research/tailscale-vs-cloudflared.md`: the option is cheap to document and expensive to productize. Path A first; Path B documented as fallback; revisit if kill-wall reports accumulate.

## Sources (all verified HTTP 200 at fetch time, 2027-01-02)

1. [UnifiedPush — homepage](https://unifiedpush.org/)
2. [UnifiedPush — FAQ](https://unifiedpush.org/users/faq/)
3. [UnifiedPush — Distributors](https://unifiedpush.org/users/distributors/)
4. [UnifiedPush — Android spec (AND_3.1.0)](https://unifiedpush.org/developers/spec/android/)
5. [UnifiedPush — ntfy distributor](https://unifiedpush.org/users/distributors/ntfy/)
6. [UnifiedPush — NextPush distributor](https://unifiedpush.org/users/distributors/nextpush/)
7. [UnifiedPush — Sunup distributor](https://unifiedpush.org/users/distributors/sunup/)
8. [UnifiedPush — gCompat-UP (Google) distributor](https://unifiedpush.org/users/distributors/fcm/)
9. [UnifiedPush — Self-Hosted ntfy Server troubleshooting](https://unifiedpush.org/users/troubleshooting/self-hosted-ntfy/)
10. [pub.dev — unifiedpush 6.2.1](https://pub.dev/packages/unifiedpush)
11. [pub.dev — flutter_foreground_task 11.0.3](https://pub.dev/packages/flutter_foreground_task)
12. [pub.dev — flutter_background_service 5.1.0](https://pub.dev/packages/flutter_background_service)
13. [Android — Foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types)
14. [Android — Restrictions on starting foreground services from background](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start)
15. [Android — Handle user stopping (Task Manager)](https://developer.android.com/develop/background-work/services/fgs/handle-user-stopping)
16. [Android 15 — behavior changes (dataSync timeout, BOOT_COMPLETED restrictions)](https://developer.android.com/about/versions/15/behavior-changes-15)
17. [Android — Power management restrictions](https://developer.android.com/topic/performance/power/power-details)
18. [Android — Doze and App Standby (FCM shared connection; exemption use cases)](https://developer.android.com/training/monitoring-device-state/doze-standby)
19. [Android — Background process optimization (restricted state)](https://developer.android.com/topic/performance/background-optimization)
20. [Android — POST_NOTIFICATIONS runtime permission](https://developer.android.com/develop/ui/views/notifications/notification-permission)
21. [Play Console Help — Device and Network Abuse / Permissions for Foreground Services](https://support.google.com/googleplay/android-developer/answer/13315670)
22. [Play Console Help — Understanding foreground service and full-screen intent requirements](https://support.google.com/googleplay/android-developer/answer/13392821)
23. [Firebase — Cloud Messaging REST reference: projects.messages.send](https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages/send)
24. [ntfy docs — Installing (self-hosting)](https://docs.ntfy.sh/install/)
25. [Tailscale — Install Tailscale on Android](https://tailscale.com/docs/install/android)
26. [Don't kill my app!](https://dontkillmyapp.com/)
27. [Don't kill my app! — Xiaomi](https://dontkillmyapp.com/xiaomi)

GitHub references (verified via the GitHub API at fetch time):

28. [aaif-goose/goose issue #10906 — p2p Goose Mobile/web ↔ Goose Desktop (goose-roaming)](https://github.com/aaif-goose/goose/issues/10906)
29. [thejdubb02/clrd — self-hosted notifications](https://github.com/thejdubb02/clrd)
30. [packetmoose/svarla — self-hosted VoIP/SMS](https://github.com/packetmoose/svarla)

**Repo cross-references** (local, not fetched) — `app/lib/bridge/notify/fcm_sender.dart` (the `FcmSender` seam both paths generalize); `app/lib/bridge/notify/notify_service.dart` (volatile registry, per-token fan-out, QuietHours #783, single non-durable primary DeliveryPlan); `app/lib/bridge/notify/fcm_http_v1_sender.dart` (single-token POST to `messages:send`); `app/lib/bridge/notify/http/notify_http.dart` (`/api/notify/device-token`, `/api/notify/reload`, #511); `app/lib/bridge/notify/push_dispatcher.dart` (EventConnection fan-out); `app/lib/bridge/bridge_server.dart` (#511 start-pinned service-account path); `app/lib/core/app/app.dart` (#511 fire-and-forget reload); `app/lib/notify/notify_client.dart`, `presentation/notify_section.dart` (#24 setup steps), `firebase_project.dart`, `model/firebase_service_account.dart`, `quiet_hours.dart`, `deep_link.dart`, `delivery_policy.dart`, `notify_kind.dart`; `app/android/app/src/main/AndroidManifest.xml` ("pure client", INTERNET + POST_NOTIFICATIONS only); `app/pubspec.yaml` (firebase deps — the incumbent); `README.md` (push bullet); `docs/adr/0001-bridge-api-shape.md` (loopback-only HTTP/SSE boundary, durable session seq); `docs/adr/0010-v1-0-0-domain-architecture.md` (notify seam, #459); `docs/adr/0013-bridge-as-app-owned-child-process.md` (app-owned children; tailscaled as piloted system service); `docs/adr/0014-tailscale-serve-pivot.md` (remote access = tailscale serve); `docs/research/bridge-fcm-push.md` (the FCM research, ticket #9); `docs/research/tailscale-vs-cloudflared.md` (the remote-access posture Path A rides).