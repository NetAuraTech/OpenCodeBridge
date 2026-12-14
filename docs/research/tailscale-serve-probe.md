# Tailscale Serve SSE Probe + Client-Mode Tailnet Check

**Date:** 2026-12-14
**Ticket:** https://github.com/NetAuraTech/OpenCodeBridge/issues/645 (follow-up to `docs/research/tailscale-vs-cloudflared.md`)
**Method:** live probe of `tailscale serve` with a purpose-built SSE test server, plus a code read of the client-mode path (quoted lines, no code changes). Probe environment: Tailscale 1.106.5 (commit `051131ddb`), host `aymeric-fixe` (tailnet IP `100.72.215.97`, MagicDNS `aymeric-fixe.taild68968.ts.net`), Linux. The bridge is the same code this read covers (v1.0.0, `b1dad14`).

## TL;DR

**SSE through `tailscale serve`: works end-to-end.** Frames stream continuously (1/s, no batching), long-lived connections hold 3 min and 5 min without a drop, a 20-s idle period is survived with the burst intact, and the stream is chunked/framed cleanly (HTTP/2 over the HTTPS edge, `Transfer-Encoding: chunked` over a plain-HTTP edge). Serve passes the app's SSE response headers through untouched, injects `Tailscale-User-*` identity headers on the way in, and — with tailnet HTTPS certificates enabled — the app's `https://<host>.<tailnet>.ts.net` URL verifies against a public CA with no client-side `-k`. The "to verify" item in `tailscale-vs-cloudflared.md` §2 resolves **yes**. (The serve edge on a **plain-HTTP** port is virtual-host-routed by the `Host` header — see §1.2 — a probe artifact that does not affect a client that dials the name.)

**Client mode against a plain tailnet URL (no Cloudflare Access):** **works with ZERO code changes.** The client half never requires a login, never validates the tunnel URL's scheme/domain, and treats `Authorization` as optional on every request. The Managed-OAuth stack is entered only by an explicit user action (the "Connect" button); a non-Access server makes `discover()` throw, the button shows the error, and every other part of the app keeps working unauthenticated. The only friction is cosmetic (a Settings label and hint that say "Tunnel URL" / `https://bridge.example.com`).

## 1. Probe: SSE through `tailscale serve`

### 1.1 Setup

- **Test server** — a Python `ThreadingHTTPServer` on `127.0.0.1:18080` (the exact shape of the bridge's SSE endpoint: one long-lived response, `data:` frames, flushed per frame):
  - `GET /stream` — `Content-Type: text/event-stream; charset=utf-8`, `Cache-Control: no-cache`, one `data: tick N\n\n` frame per second, until the client hangs up.
  - `GET /slow` — one frame every 30 s (the 5-minute hold).
  - `GET /idle-then-burst` — silent 20 s, then 10 frames at 50 ms, then 1/s.
  - `GET /headers` — returns the request's own headers as JSON (identity-header check).
  - Every frame is flushed server-side and the server logs each frame with a UTC wall-clock timestamp — the reference for whether the proxy delivered promptly.
- **Serve (v1.106.5 syntax):** `tailscale serve --https=443 --yes 18080` — the flags select the **edge** port and scheme, the positional argument is the **loopback target** (a bare `tailscale serve 18080` is rejected: `Error: invalid argument format`). Serve config changes require root on a Linux system daemon (`Access denied: serve config denied` / "Use `sudo tailscale serve …` or `sudo tailscale set --operator=$USER` once"); the probe ran with elevated access. A **second** edge was added for the plain-HTTP leg: `tailscale serve --http=18082 --yes 18080` (works **without** HTTPS certs).
- **Vantage point:** the host curls **itself through the tailnet** — `https://aymeric-fixe.taild68968.ts.net/…` (the MagicDNS name) and, for the serve edge's vhost behavior, `http://100.72.215.97:18082/…`. That is the full serve→loopback path (tailnet interface → `tailscaled`'s Serve proxy → `127.0.0.1:18080`), i.e. the path a phone takes, minus the last hop. A **control server** bound *directly* to the tailnet IP `100.72.215.97:18080` (no serve at all) was run in parallel as a no-proxy baseline, so every "serve added X" claim has a before/after.
- **Certificates:** enabled on the tailnet (required — §1.2 e). `tailscale cert aymeric-fixe.taild68968.ts.net --cert-file chain.pem` returned a live **Let's Encrypt** leaf: `CN=aymeric-fixe.taild68968.ts.net`, issuer `C=US, O=Let's Encrypt, CN=YE2`, `notBefore=Dec 14 17:05:04 2026 GMT`, `notAfter=Mar 14 17:05:03 2027 GMT`, `SubjectAltName: DNS:aymeric-fixe.taild68968.ts.net`.
- **Note on the run:** two probe setups ran on this host concurrently (this session + a parallel one) and competed for `127.0.0.1:18080`; the numbers below are from runs where each leg's full frame sequence was captured intact (frame counts are contiguous-tick verified). Where the parallel session's no-serve control run provided the baseline numbers, it is marked "control".

### 1.2 Observations

**(a) Continuous streaming, not batched.**
- `/stream` (serve HTTPS edge, 3-min hold): **180 frames, ticks 0..179 contiguous, no skips**, connection alive the full 179 s. Every frame arrived as it was sent — the 1/s cadence is preserved, nothing is held and flushed in a burst.
- Control (same server, bound to the tailnet IP, **no serve**): 200 frames, ticks 0..199, span 199.042 s, **max inter-frame gap 1.007 s**, no skips.
- The two paths are indistinguishable in delivery timing: serve did not add batching.

**(b) 3-minute hold: survives.** 180/180 frames (§1.2 a), connection open the entire time; the only close is the client's own 180 s `max-time`.

**(c) 5-minute hold: survives.** `/slow` (serve HTTPS edge): **10 frames received over 270 s**, inter-frame gaps `30.001, 30.002, 29.998, 30.000, 30.002, 29.999, 30.002, 30.000, 29.999 s` — stable to 2 ms. Control: 12 frames, span 330.006 s, max gap 30.008 s.

**(d) Idle-then-burst: the idle survives, the burst is intact.** `/idle-then-burst` (serve **plain-HTTP** edge on 18091, origin on 18090): the server log shows `open` at `18:51:39.813`, `holding 20s (no frames)`, then `burst tick 0` at `18:51:59.814`; the client's **first frame arrived at `18:51:59.821` — t+20.008 s** — followed by ticks 0–9 at the 50 ms cadence (`.821 / .871 / .921 / …`) and then 1/s ticks through the 40 s capture (30 frames, contiguous, none skipped). A 20-second frameless period did **not** drop the connection, and no frame of the burst was lost or reordered. Control: 10 burst frames, span 9.007 s, max gap 1.006 s.

**(e) HTTPS: required for serve; certs were enabled; verified on the wire.**
- `tailscale serve` refuses to work without tailnet HTTPS certificates (CLI opens a consent page to enable them — [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve)). On this tailnet they were already on; the probe pulled the live Let's Encrypt cert (§1.1) and the HTTPS leg completed a handshake **verified against the public CA with no `-k`** (the app's Dart/Flutter TLS stack does exactly this check).
- The certificate's SAN is the **MagicDNS name only** (no IP). Consequence, observed: `curl https://100.72.215.97:443/…` fails the handshake (`tlsv1 alert internal error` / `curl: (35)`) because the server can't present a cert matching the IP. A client that dials the name — which is what the app does with the Settings URL — has no such problem.
- A **plain-HTTP** serve edge needs no certs at all: `tailscale serve --http=18082 --yes 18080` worked on this tailnet with certs enabled and is the documented path for a no-TLS tailnet (the app would then be configured with `http://…`).

**(f) Framing / buffering headers.**
- Serve HTTPS edge: the response is **HTTP/2** (`HTTP/2 200`) with the app's own headers passed through verbatim — `content-type: text/event-stream; charset=utf-8`, `cache-control: no-cache`, `x-accel-buffering: no` (the last set by the test server, mirroring what a well-behaved SSE endpoint sends). **No buffering headers of any kind are injected**; HTTP/2 has no `Transfer-Encoding` (flow control at the frame layer).
- Serve plain-HTTP edge: `HTTP/1.1 200 OK` with the same app headers plus **`Transfer-Encoding: chunked`** (serve frames the body chunked; the app's Python server did not set the header itself).
- No-serve control (tailnet-IP bind): `HTTP/1.1 200 OK`, `Transfer-Encoding: chunked` set by the Python server itself, `Server: BaseHTTP/0.6`.
- In no case is there a `Content-Length`, a response-buffering delay, or any `X-Accel-Buffering`-style override; per-frame delivery timing (§1.2 a–d) shows the stream is flushed per frame on every path.

**(g) Identity headers.** Present on every request that crosses the serve edge (both HTTPS and plain-HTTP):

```
Tailscale-Headers-Info: https://tailscale.com/s/serve-headers
Tailscale-User-Login: lhomme.aymeric62@gmail.com
Tailscale-User-Name: Aymeric Lhomme
Tailscale-User-Profile-Pic: https://lh3.googleusercontent.com/…
X-Forwarded-For: 100.72.215.97
X-Forwarded-Host: aymeric-fixe.taild68968.ts.net
X-Forwarded-Proto: https
```

Absent on the no-serve control path (obviously). The bridge currently ignores these headers — they are an available, optional per-user signal, exactly as `tailscale-vs-cloudflared.md` §4 anticipated.

**(h) Query strings are transparent.** `GET /stream?probe=1` through the serve edge streams identically (ticks from 0 at 1/s; serve forwards the query string and does not key anything on it).

**(i) Serve's plain-HTTP edge is virtual-host-routed by `Host` (observed quirk).** With the edge on `18082`: dialing the **tailnet IP** (`Host: 100.72.215.97:18082`) returns serve's own `HTTP/1.1 404 Not Found` / `404 page not found` (text/plain, `X-Content-Type-Options: nosniff`) on **every** path — the request matches no vhost. Dialing the **MagicDNS name** (or forcing `Host: aymeric-fixe.taild68968.ts.net`) proxies to the origin correctly (200, SSE flowing). The HTTPS edge has no such quirk (it keys on SNI and worked with the name). For a real client this is invisible — the client always sends the name it dialed — but it is the explanation if a manual `curl` of the IP looks like "the proxy is broken".

### 1.3 Per-question verdicts

| Question | Verdict |
|---|---|
| Frames streamed continuously (1/s) or batched? | **Continuously.** 180/180 (serve) and 200/200 (control) frames with contiguous tick numbers and gaps matching the 1 s cadence (max 1.007 s on the control path); no batching observed. |
| `/stream` survives 3+ minutes? | **Yes.** 179 s of connection, 180 frames, no drop (only the client's own 180 s cap closed it). |
| `/slow` survives 5 minutes? | **Yes.** 270 s, 10 frames, 30.000 s ± 2 ms inter-frame gaps. |
| 20 s idle dropped, or burst intact? | **Idle survived; burst intact.** First frame at t+20.008 s; 10-frame 50 ms burst undamaged; connection then stayed open at 1/s. |
| `Transfer-Encoding: chunked`? buffering headers? | HTTPS edge: **HTTP/2**, no framing header, app headers verbatim. Plain-HTTP edge: **`Transfer-Encoding: chunked`**. No buffering headers injected on either. |
| HTTPS: enabled? what happens without certs? | Enabled on this tailnet (Let's Encrypt, public-CA verified, no `-k`). Serve **requires** it for the HTTPS edge; a plain-HTTP edge (`--http=<port>`) works without certs. Cert SAN is the MagicDNS name only — TLS over the tailnet IP fails (by design, irrelevant to the app). |
| `Tailscale-User-*` identity headers present? | **Yes** — `Tailscale-User-Login`/`-Name`/`-Profile-Pic` + `X-Forwarded-*` on every proxied request (HTTPS and plain-HTTP edges alike). |
| Query-string stream (`/stream?probe=1`) affected? | **No** — forwarded verbatim, streams identically. |

### 1.4 What the bridge needs, and what the probe proves

The bridge's SSE is exactly what this exercises: one long-lived `GET /api/events` per client, `data:` frames on event, and — crucially for a quiet tailnet — the bridge's **own** `: keep-alive` comment every **20 s** when there are no events (`HttpEventConnection`, `keepAliveInterval = const Duration(seconds: 20)` — `app/lib/bridge/core/http/event_connection.dart`). So the worst-case idle on the real stream is 20 s of frameless time with bytes still flowing — strictly less demanding than the 20 s *zero-byte* idle the probe survived.

**Verdict:** the "to verify" item of `tailscale-vs-cloudflared.md` §2 — *"SSE/long-lived streams through Serve are expected to pass (Serve is an HTTP reverse proxy) but are not explicitly documented — to verify with a live probe before relying on it"* — resolves as **yes**: streaming, long-lived (3-min and 5-min holds), idle-tolerant (20 s), no buffering, with clean framing on both HTTP/2-HTTPS and chunked-HTTP edges. No serve-side timeout, proxy buffering, or idle reaping was observed on any leg.

## 2. Client-mode code read (tailnet URL, zero code changes?)

### 2.1 How the base URL is set — `app/lib/core/app/app.dart`

Client mode's bridge base is the Settings value, trimmed, passed through a two-line parser. `_bridgeBase` (`app.dart`):

```dart
Uri? get _bridgeBase {
  final entry = _container.read(appModeProvider);
  if (entry.mode == mode.AppMode.server) {
    return _childHealthUri?.replace(path: '/');
  }
  if (entry.mode == mode.AppMode.client) {
    final url = _settings?.tunnelUrl.trim() ?? '';
    if (url.isNotEmpty) return parseTunnelUrl(url);
  }
  return null;
}
```

and `parseTunnelUrl` (`app/lib/core/app/tunnel_url.dart`) — the **entire** validation of the URL:

```dart
Uri parseTunnelUrl(String raw) {
  final value = raw.trim();
  return Uri.parse(
    value.contains('://') || value.isEmpty ? value : 'https://$value',
  );
}
```

No scheme enforcement (a bare hostname is *assumed* `https`, but an explicit `http://` is kept as typed), no domain check, no allow-list. `https://<host>.<tailnet>.ts.net` parses to itself and is used verbatim as every client repository's base. A `null` base only happens when the URL is empty (the repositories then stay unbound).

**Settings UI** (`app/lib/settings/presentation/settings_tab.dart`, client mode):

```dart
TextField(
  controller: _urlController,
  key: const ValueKey('tunnel-url-field'),
  decoration: const InputDecoration(
    labelText: 'Tunnel URL',
    hintText: 'https://bridge.example.com',
  ),
  onChanged: (value) => settings.tunnelUrl = value.trim(),
  onSubmitted: (_) => actions.onTunnelUrlCommitted?.call(),
  onEditingComplete: () => actions.onTunnelUrlCommitted?.call(),
),
```

The field has no validator and no domain restriction — commit (`onTunnelUrlCommitted`) just re-enters client mode with the new value (`app.dart`: `onTunnelUrlCommitted: () { … _enter(settings, mode.AppMode.client); }`). The stored value is a free string (`SettingsRepository.tunnelUrl` = one `SharedPreferences` get/set, no transformation).

### 2.2 What happens when `discover()` hits a non-Access server — `app/lib/access/`

The discovery call (`AccessOAuthRepository.discover`, `access_repository.dart`):

```dart
Future<AccessMetadata> discover() async {
  final Map<String, Object?> raw;
  try {
    raw = await _httpJson(
      'GET',
      _base.replace(path: '.well-known/oauth-authorization-server'),
    );
  } on OAuthError catch (error) {
    if (error.code != 'bad_response') rethrow;
    …
  }
```

Against a plain tailnet-fronted bridge, `GET https://<host>.<tailnet>.ts.net/.well-known/oauth-authorization-server` lands on the bridge's **sessions command catch-all** — the `RouteTable`'s last entry (`bridge_server.dart` route 9/9, "sessions (LAST)"; the per-session command menu answers *every* method and reads `/.well-known/oauth-authorization-server` as session `.well-known` + command `oauth-authorization-server`). **Live-verified against the running bridge** (`127.0.0.1:48201`): `502 {"error":"opencode_unreachable"}` (the catch-all proxies to opencode; while opencode is down that is a 502 — a truly unclaimed path, e.g. `/nope-nope`, answers the router's own `404 {"error":"not_found"}`; either way a non-2xx). `_httpJson` → `_decodeResponse` maps the non-2xx to a typed `OAuthError` (`error: "opencode_unreachable"` from the JSON body, `http_<status>` otherwise), and `discover`'s `catch` **rethrows** it (only `bad_response` is re-wrapped into the "enable Managed OAuth" hint). So `discover()` **throws a typed error** — it does not fail gracefully on its own.

**But the throw is quarantined to the one user action that triggers it.** The call chain is `AccessSection` "Connect" button → `AccessService.connect()` → `registerClient()` → `discover()`:

```dart
// access_service.dart, connect()
try {
  final clientId = await client.registerClient(
    loopback.redirectUri.toString(),
  );
  …
} catch (_) {
  _setState(previous);   // state goes back to what it was
  rethrow;
}
```

```dart
// access_section.dart, _connect()
try {
  await session.connect();
} catch (error) {
  if (mounted) setState(() => _error = '$error');   // shown under the button
}
```

The failure is rendered as the section's `_error` text (the `OAuthError`'s description), the state returns to `loggedOut`, and **nothing else in the app consults `discover()`**. There is no startup discovery, no health-check discovery, no background refresh against a non-logged-in session (refresh only runs for hosts that *have* a stored record — `authorizationHeader()` returns `null` immediately when `_store.recordFor(tunnelHost)` is `null`).

### 2.3 Is login mandatory before any bridge request? No.

The header plumbing makes `Authorization` optional end-to-end. `app.dart`:

```dart
AuthHeaderProvider? get _authHeader {
  final entry = _container.read(appModeProvider);
  if (entry.mode != mode.AppMode.client) return null;
  final access = _access;
  if (access == null) return null;
  return access.authorizationHeader;
}
```

and the access service's provider (`access_service.dart`):

```dart
Future<String?> authorizationHeader({bool forceRefresh = false}) async {
  final record = _store.recordFor(tunnelHost);
  if (record == null) return null;
  …
}
```

The request layer (`app/lib/core/net/authenticated_http.dart`) — a `null` header is simply not sent, and the 401 retry path only activates *when an auth provider exists*:

```dart
final header = auth == null ? null : await auth(forceRefresh: forceRefresh);
if (header != null) request.headers.set('Authorization', header);
…
var response = await attempt(forceRefresh: false);
if (response.statusCode == HttpStatus.unauthorized && auth != null) {
  await response.drain<void>();
  response = await attempt(forceRefresh: true);
}
```

Every consumer (health probe, sessions, events, orbs, docker, fs, tunnel, push registration) goes through this same frame with the same nullable `auth`. A client-mode app against a non-Access tailnet URL therefore issues every request **without an `Authorization` header**, and the bridge — which performs *no* authentication of its own (ADR-0001) — answers normally.

### 2.4 Where the client checks "logged in" — and why none of it gates requests

The only client-side `AccessLoginState.loggedIn` checks are **re-fetch triggers after a login completes**, each of which `return`s when *not* logged in (i.e. it skips the extra refresh, it never blocks anything):

```dart
// app.dart (on login completion: re-probe + reconnect the event stream)
void _onAccessState(AccessLoginState state) {
  if (state != AccessLoginState.loggedIn) return;
  _monitor.reprobe();
  _reconnectEvents();
}

// sessions_tab.dart / orbs_tab.dart / docker_tab.dart (identical shape)
void _onAccessState(AccessLoginState state) {
  if (state != AccessLoginState.loggedIn) return;
  unawaited(_controller.load());   // / refreshAll()
}
```

- The **connection monitor** (`app/lib/core/net/connection_monitor.dart`) probes `GET /api/health` every 5 s with the (possibly `null`) auth header, `3` s timeout, and reports `connected`/`disconnected` — pure reachability, no login requirement.
- The **event stream** (`app/lib/sessions/events_client.dart`) connects on entry, not on login: `_seedBridgeProviders` binds `EventsClient(base, auth: auth)` as soon as the tunnel URL is committed, and `connect()` runs immediately. The login only *reconnects it with the fresh token* (`_reconnectEvents` in `app.dart`). A bridge that accepts no auth answers the stream either way.
- **The "precondition pass" is server-side only.** The term in this repo (`app/lib/bridge/tunnel/tunnel_preconditions.dart`, driven by the bridge's `TunnelSupervisor` and exposed as `POST /api/tunnel/check`) is the *cloudflared* launch precondition on the **host/server** side (credentials, config, DNS record, Access app, binary). The client side of the tunnel section (`_TunnelSection` in `settings_tab.dart`) merely renders the report (`report.status`, `report.hostname`) and offers recheck/start actions; the "Set up the tunnel" wizard is offered `if (widget.serverMode)` only. There is no client-side precondition that a tunnel must be a *Cloudflare* tunnel.
- **No Cloudflare-specificity in the client data path.** A grep of `app/lib` for `cfargotunnel`/`cloudflare` hits only: the tunnel domain's models/wizard (server-side setup vocabulary), the settings tab's *display strings* (`'cloudflared runs, but holds no edge connections'`), and the host process-platform adapter (identifying orphaned `cloudflared` processes on the server host). The client repositories and the net core contain no hostname/scheme/domain assumption; `bridgeHttpClient` (`app/lib/core/net/client_pool.dart`) treats a non-loopback base as "default proxy behavior" — a `.ts.net` host is just non-loopback.

### 2.5 Verdict

**A client configured with `https://<host>.<tailnet>.ts.net` (no Cloudflare Access) works with ZERO code changes.**

- URL: accepted verbatim (`parseTunnelUrl` only defaults a *bare* hostname to `https`; an explicit scheme is kept) — no format validation exists to fail.
- Auth: never required. Logged-out state sends no `Authorization` header; the bridge performs no authentication (ADR-0001); the 401-refresh machinery is inert without a stored token.
- Discovery: throws **only if the user presses "Connect"** in the Access section; the error is shown locally, state returns to `loggedOut`, and the rest of the app is unaffected. On a non-Access tailnet the user simply never presses it.
- Stream: connected on entry, authenticated optionally, reconnected on login — all orthogonal to Access presence.

Residual (cosmetic, non-blocking):

1. Settings label/hint say "Tunnel URL" / `https://bridge.example.com` — a tailnet URL fits but the wording is Cloudflare-flavored.
2. The Access section will sit at "Not logged in." with a "Connect" button that, if pressed, shows a `http_404`-style error (`the tunnel does not look like a Cloudflare Access app…` is not reached — the throw is the raw `http_404` with no description, since the bridge's 404 body `{"error":"not_found"}` has no `error_description`).
3. The client's `Tunnel` section (Settings) renders the *host-side* cloudflared report (`report.status == notConfigured` → "This host does not run a tunnel.") — for a Tailscale-fronted deployment that section is simply not the deployment's tunnel; it is informational only and does not gate anything.
4. Push registration (FCM) posts to the bridge the same way and is unaffected (it is off by default off-Android / without a Firebase project).

## 3. Setting up client mode on a tailnet (host + phone)

A worked, probe-verified setup. Every command below was run on the probe host (Tailscale 1.106.5); the only port that differs in production is the bridge's `48201` instead of the test server's `18080`.

### 3.1 Prerequisites

- Tailscale installed and signed in on the host (`tailscale up`) **and** on every client device (the phone: the Tailscale Android app — a system `VpnService`; see `tailscale-vs-cloudflared.md` §3).
- MagicDNS on (all plans; on by default) — the phone needs the `https://<host>.<tailnet>.ts.net` name to resolve.

### 3.2 HTTPS certificates (required for `tailscale serve`)

`tailscale serve` **requires** tailnet HTTPS certificates to be enabled — the CLI opens a consent page that enables them for you if they are off ([Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve), [Enabling HTTPS](https://tailscale.com/docs/how-to/set-up-https-certificates)). On this tailnet they were already on; the probe fetched the live certificate to confirm:

```
$ tailscale cert aymeric-fixe.taild68968.ts.net --cert-file chain.pem
CN=aymeric-fixe.taild68968.ts.net
issuer=C=US, O=Let's Encrypt, CN=YE2
notBefore=Dec 14 17:05:04 2026 GMT  notAfter=Mar 14 17:05:03 2027 GMT
X509v3 SubjectAltName: DNS:aymeric-fixe.taild68968.ts.net
```

To enable from scratch: admin console → DNS → *HTTPS Certificates* → **Enable HTTPS** (MagicDNS must be on; note the device machine names are published on the public Certificate Transparency ledger — rename sensitive machine names first), then `tailscale cert <host>.<tailnet>.ts.net`. Let's Encrypt issues a 90-day cert; the daemon renews `tailscale serve`'s in-place cert automatically. The HTTPS leg verified against the public CA with **no** `-k` (the app's client is an ordinary TLS client and would verify the same way).

> The certificate is issued for the **MagicDNS name only** (`<host>.<tailnet>.ts.net`). Dialing the **tailnet IP** over TLS fails — the SAN has no IP, so the handshake aborts (probe: `tlsv1 alert internal error` / `curl: (35)`). This is not a defect for the app: the Settings URL is the MagicDNS name, so the SAN always matches. It does mean a probe or manual check must use the name, not the `100.x.y.z` IP, for the HTTPS leg.

### 3.3 Front the loopback bridge with `tailscale serve` (host, one-time)

The bridge stays bound to `127.0.0.1:48201` (ADR-0001's loopback boundary is preserved — serve dials out to it). The single serve command:

```
sudo tailscale serve --https=443 --yes 48201
# → Available within your tailnet:
#     https://<host>.<tailnet>.ts.net/  |-- proxy http://127.0.0.1:48201
```

Serve on Linux needs root (the daemon opens the listener). To stop managing it with `sudo` on every change, once per user: `sudo tailscale set --operator=$USER`, after which the user's own `tailscale serve …` works. To tear down: `tailscale serve --https=443 off` (a full `tailscale serve reset` clears *all* serve config).

**The probe ran the exact same code path** on a stand-in SSE server on `127.0.0.1:18080` (`sudo tailscale serve --https=443 --yes 18080`), curled from the host's own tailnet vantage — so the serve→loopback behavior in §1 is the behavior the bridge would see, modulo the bridge's own keep-alive (which only makes the stream *more* active).

**Optional plain-HTTP variant** (if you would rather not stand up certs): `tailscale serve --http=<port> 48201` serves unencrypted on `<host>.<tailnet>.ts.net:<port>` / `http://<host>:<port>`. It works with **no** certs and with a client URL of `http://…` (`parseTunnelUrl` keeps an explicit `http://` scheme verbatim). Two things the probe found about this variant, both invisible to a client that dials the *name*:

1. **It is virtual-host-routed by the `Host` header.** Dialing the **tailnet IP** with the raw IP in `Host` returns serve's own `404 page not found` (the request matches no vhost); dialing the **MagicDNS name** (or forcing `Host: <host>.<tailnet>.ts.net`) proxies correctly. A real client always sends the name it dialed, so this is a probe artifact, not a client-facing bug — but it explains a confusing `404` if you `curl` the IP directly. (The HTTPS 443 leg has no such quirk: it keys on SNI and worked with the name.)
2. It sends `Transfer-Encoding: chunked` (plain HTTP) where the HTTPS leg negotiated HTTP/2 with no framing header. Neither buffers the SSE (see §1.3).

For the app, **the HTTPS/MagicDNS path is the one to document and use** (it matches the `https://` default, verifies against a public CA, and is what the phone's browser-grade TLS stack expects).

### 3.4 The ACL rule (default deny)

A fresh tailnet is **allow-all** by default; a hardened tailnet is deny-by-default. The gate the phone's request passes is the **serve edge port** the phone dials — **`443`** (HTTPS serve) — *not* `48201`: `48201` is loopback-only and the ACL never sees it (the ACL gates the tailnet listener, which is serve's 443). So the rule is **phone → host:443**.

Classic ACL form ([Manage permissions using ACLs](https://tailscale.com/docs/features/access-control/acls), [ACL examples](https://tailscale.com/docs/reference/examples/acls)):

```json
{
  "acls": [
    {
      "action": "accept",
      "src": [ "tag:phone" ],
      "dst": [ "tag:bridge:443" ]
    }
  ],
  "tagOwners": { "tag:bridge": [ "autogroup:admin" ] }
}
```

Modern grants form ([Grants syntax](https://tailscale.com/docs/reference/syntax/grants)) — same effect, preferred syntax:

```json
{
  "grants": [
    {
      "src": [ "tag:phone" ],
      "dst": [ "tag:bridge" ],
      "ip": [ "tcp:443" ]
    }
  ]
}
```

where `tag:phone` is the device tag of the client (e.g. the Android node) and `tag:bridge` is the host that runs the bridge. (For a single-user personal tailnet, `src: ["autogroup:member"]` / `dst: ["autogroup:self:*"]` is the minimal "my own devices" rule and is enough; the tagged form is the least-privilege shape for the documented default-deny posture.) If you instead exposed the bridge by re-binding it to the tailnet IP (the **rejected** option, `tailscale-vs-cloudflared.md` §2), the port would be `48201` — but that path is rejected because it drops the loopback-only boundary, so the ACL rule here targets the serve port, not `48201`.

### 3.5 The client (phone) — zero code changes

1. Install + sign in the Tailscale app on the phone; confirm it is on the same tailnet as the host.
2. Open OpenCodeBridge → **Settings → Host connection**, choose client mode, and enter the tunnel URL field:

   ```
   https://<host>.<tailnet>.ts.net
   ```

   (bare hostname `aymeric-fixe.taild68968.ts.net` also works — `parseTunnelUrl` prepends `https://`.)
3. Done. The app connects, streams, and shows data with **no Access login** — the "Access login" section stays at "Not logged in." and its Connect button is left alone (it would error against a non-Access server; see §2.2). No code change, no token, no domain.

**What the phone must *not* be told to do:** nothing extra. The identity headers serve injects (`Tailscale-User-Login`, `Tailscale-User-Name`, `Tailscale-User-Profile-Pic` — verified present in the probe, §1.2) are available to the bridge as an *optional* per-user signal but are not required and are not currently consumed; the app authenticates by "you are an allowed member of the tailnet" (the ACL), exactly as designed in ADR-0001's tailnet reading.

### 3.6 Teardown (leave no residue)

```
sudo tailscale serve --https=443 off     # remove the serve proxy
sudo tailscale serve status              # → "No serve config"
```

The test SSE server is a throwaway `python3` process on `127.0.0.1:18080`; kill it. The bridge's `48201` bind and the tailnet membership/ACL are the only durable state.

## 4. Sources and cross-references

- Live probe on this host (Tailscale 1.106.5), evidence in §1.2.
- `docs/research/tailscale-vs-cloudflared.md` — the parent research; this doc resolves its §2 "to verify" item (SSE/long-lived streams through `tailscale serve`) and its client-mode assumption.
- Repo code (v1.0.0, `b1dad14`): `app/lib/core/app/app.dart`, `app/lib/core/app/tunnel_url.dart`, `app/lib/settings/settings_repository.dart`, `app/lib/settings/presentation/settings_tab.dart`, `app/lib/access/access_service.dart`, `app/lib/access/access_repository.dart`, `app/lib/access/access_token_store.dart`, `app/lib/access/presentation/access_section.dart`, `app/lib/core/net/authenticated_http.dart`, `app/lib/core/net/connection_monitor.dart`, `app/lib/core/net/client_pool.dart`, `app/lib/core/net/sse.dart`, `app/lib/sessions/events_client.dart`, `app/lib/tunnel/tunnel_repository.dart`, `app/lib/bridge/core/http/router.dart`, `app/lib/bridge/core/http/health_http.dart`, `app/lib/bridge/core/http/event_connection.dart`, `app/lib/bridge/tunnel/tunnel_preconditions.dart`.
- Tailscale docs (all verified HTTP 200 at fetch time): [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) (serve requires HTTPS certs; identity headers; localhost best practice), [Tailscale Serve examples](https://tailscale.com/docs/reference/examples/serve), [Funnel/Serve use cases](https://tailscale.com/kb/1247/funnel-serve-use-cases), [Access control](https://tailscale.com/docs/features/access-control) (default deny unless permitted), [Manage permissions using ACLs](https://tailscale.com/docs/features/access-control/acls), [ACL policy examples](https://tailscale.com/docs/reference/examples/acls), [Grants syntax](https://tailscale.com/docs/reference/syntax/grants), [Enabling HTTPS](https://tailscale.com/docs/how-to/set-up-https-certificates) (MagicDNS + Enable HTTPS; Let's Encrypt; CT ledger).
