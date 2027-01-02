# Path A prototype — Android foreground service + SSE + local notification

**Issue #950 — STOP-AND-REPORT gate of the drop-FCM effort.** The decision is
traced in [`docs/research/android-push-no-fcm.md`](../../docs/research/android-push-no-fcm.md)
(#948, merged): Path A = a self-managed Android foreground service holding a
persistent SSE connection to the bridge over the tailnet, posting local
notifications. No FCM, no Firebase, no third-party service, no extra app. iOS
is out of scope.

**This is a throwaway prototype.** It validates the approach on a real Android
device before the bridge / app / robustness / cleanup / ADR-0018 batches are
built. It may be discarded or folded into the real implementation. The device
pass is human-run — see [`DEVICE-VERIFICATION.md`](DEVICE-VERIFICATION.md).

## Architecture

```
┌────────────────────────── app process ──────────────────────────┐
│  UI isolate (lib/main.dart)          Task isolate (TaskHandler) │
│  ─ renders the log, drives buttons    ─ lib/task_handler.dart   │
│  ─ owns flutter_local_notifications    ─ owns lib/sse_connection│
│  ─ posts the event notification         (SSE + backoff + dead   │
│       ↑                                   detection), pure      │
│  FlutterForegroundTask.addTaskDataCallback dart:io              │
│  ←── sendDataToMain({kind: event|log}) ─→                       │
└─────────────────────────────────────────────────────────────────┘
         │                                      │
         │  flutter_local_notifications         │  GET /events
         │  (main isolate only)                 │  Accept: text/event-stream
         ▼                                      ▼
   the notification drawer            fake server (lib/fake_sse_server.dart,
                                       loopback, for the gate) — later: the
                                       real bridge over the tailnet
```

Why the split: the plugin runs the `TaskHandler` in its **own FlutterEngine
with no plugins registered**, so the connection cannot post notifications
itself — every received event is forwarded to the main isolate, which owns
`flutter_local_notifications`. The SSE client lives in the TaskHandler
isolate per the issue's scope rule: no Riverpod, no shared UI state.

| File | Role |
|---|---|
| `lib/sse_parser.dart` | WHATWG SSE line parser (comments = keep-alive pings, blank-line dispatch, last-event-id persists) — pure Dart |
| `lib/backoff.dart` | Exponential reconnect backoff: 1s doubling, capped 60s; reset after a healthy connection — pure Dart |
| `lib/notification_payload.dart` | SSE `data` JSON → `BridgeEvent` (type/title/body/link); total mapping — one malformed event never kills the connection — pure Dart |
| `lib/sse_connection.dart` | The connect/reconnect loop: dead after 60s without ANY traffic, backoff between attempts, `stop()` cuts in — pure dart:io |
| `lib/task_handler.dart` | The `TaskHandler`: owns one `SseConnection`, forwards events/logs via `sendDataToMain` |
| `lib/fake_sse_server.dart` | The fake local SSE endpoint (loopback): ping every 5s, event every 10s, `dropConnections()` for the reconnect check |
| `lib/main.dart` | Minimal UI + the main-isolate notification posting + tap logging |

## Run it (device pass)

```sh
cd prototype/android-push-path-a
flutter build apk --debug
adb install build/app/outputs/flutter-apk/app-debug.apk
```

On the device: **Ask notifications** → **Start fake server** (the URL field
fills with the loopback endpoint) → **Start service**. The persistent FGS
notification appears; an event notification arrives within ~10s. **Drop
connections** exercises the reconnect; **Stop fake server** makes attempts
fail so the backoff escalates (1s→2s→4s→…→60s, visible in the log).

## FGS type — both shapes (recommend, don't assume)

Android 14+ (API 34) requires a `foregroundServiceType` per foreground
service plus the type-specific permission. The research (§2.2) recommends
**specialUse** — the honest catch-all, declared with a subtype property,
Play-reviewed — over **remoteMessaging** (narrow official description:
"transfer text messages from one device to another" — a Play-review risk for
server→app event push). **The prototype builds specialUse; the device pass
confirms which shape the platform and Play accept.**

### specialUse — what this prototype builds

`AndroidManifest.xml` (as shipped):

```xml
<uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE"/>
...
<service
    android:name="com.pravera.flutter_foreground_task.service.ForegroundService"
    android:foregroundServiceType="specialUse"
    android:exported="false">
    <property
        android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
        android:value="Real-time delivery of the user's own OpenCodeBridge
            session events over the user's tailnet, so the app can post
            local notifications while closed. The user stops it with Task
            Manager Stop or by stopping the service in the app."/>
</service>
```

Runtime (`lib/main.dart`): `serviceTypes: const [ForegroundServiceTypes.specialUse]`
(the plugin maps raw value 11 → `FOREGROUND_SERVICE_TYPE_SPECIAL_USE`; the
runtime type must be covered by the manifest declaration).

Play Console: the specialUse declaration is reviewed at submission (App
content page — functionality description, user impact if deferred/interrupted,
demo video, use-case selection). The honest tension the research flags
(§2.3): "runs only for as long as necessary" vs a 24/7 socket — the argument
is that the service runs only while the user has notifications enabled and
can stop it (Task Manager Stop exists for this).

### remoteMessaging — the alternative to compare

```xml
<uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_REMOTE_MESSAGING"/>
...
<service
    android:name="com.pravera.flutter_foreground_task.service.ForegroundService"
    android:foregroundServiceType="remoteMessaging"
    android:exported="false"/>
```

Runtime: `serviceTypes: const [ForegroundServiceTypes.remoteMessaging]`
(raw value 9; no subtype property required). To compare on the device, switch
the manifest permission + attribute and the Dart `serviceTypes` list — both
shapes start the same way; the platform does not judge the semantics, Play
does. The risk to weigh: remoteMessaging's official description is narrow
(device-to-device text continuity), and its demo video requirement ("show the
user initiate the syncing or transfer of text messages … between the phone
and an external web client or device") is a stretch for server→app event
push — a review risk without guidance.

## Notes for the real implementation (what the prototype learned)

- **dart:io buffers `HttpResponse` output by default and the write-path
  `flush()` is a no-op** — an SSE server that writes small frames never sends
  them until `close()`, so the client sees a dead connection. The fake server
  sets `response.bufferOutput = false` (the same switch the repo's own SSE
  tests use — `app/test/sessions/events_client_test.dart`). Any server-side
  SSE in the real batches inherits this.
- **The TaskHandler isolate has no plugins** — events route through
  `sendDataToMain`; the main isolate posts. The real implementation keeps
  this shape (the service owns the socket, the app owns the notifications).
- **Dead detection counts any line** (event, comment ping, field) — the
  bridge's keep-alive cadence must stay under the 60s timeout.
- **Backoff resets only when a connection survived at least `backoffBase`** —
  a flapping endpoint escalates instead of resetting forever.
- The plugin's manifest sample declares `dataSync|remoteMessaging`;
  specialUse is NOT in its sample — the app manifest declares the service
  itself (as the plugin example does), which is what makes specialUse work.

## Out of scope (downstream batches — do NOT build here)

Quiet hours, the device registry, the bridge-side socket sender, deep-link
routing (the prototype only LOGS the tapped payload), boot/auto-restart
wiring (`autoRunOnBoot` stays off), battery-optimization exemption UX,
the real bridge endpoint (the prototype dials its own loopback fake server),
iOS. Those are the batches this gate decides whether to ticket.

## Tests

```sh
cd prototype/android-push-path-a
flutter test        # 33 tests
flutter analyze
```

Sandbox-testable: SSE parsing, the backoff schedule, the payload mapping, and
the full reconnect loop against a real local fake server (dead detection,
backoff escalation, non-200 rejection, prompt stop). Doze / battery / OEM /
Play review are NOT sandbox-testable — that is the human device pass.
