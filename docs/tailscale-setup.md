# Tailscale setup — remote access over your tailnet

How remote access works, and the full lifecycle from install to stop.

Remote access runs on **`tailscale serve`** (ADR-0014): the bridge keeps its
loopback-only bind (`127.0.0.1:48201`), and the `tailscaled` daemon's Serve
proxy accepts the tailnet side at the MagicDNS name
`https://<host>.<tailnet>.ts.net` — terminating TLS and forwarding plain HTTP
to the loopback port. The client dials that name. There is **no public
hostname, no domain to own, and no Cloudflare account**; the tailnet is
inaccessible from the public internet by construction.

The whole local side is **piloted** by the app — it drives the Tailscale
lifecycle on user request, but never owns the `tailscaled` process (it is a
piloted system service). This guide is the manual alternative: every step the
app drives, done by hand, with the same commands.

## 1. Install Tailscale on the host (desktop)

**What the app does:** on the first launch in server mode, if Tailscale is
absent the app **prompts to install it** (the desktop package manager /
Tailscale's own installer, guided). The prompt is **skippable** — local mode
stays fully usable without Tailscale (the bridge, the app, and every local
feature run regardless; only remote access needs the tailnet). If Tailscale
is already installed, the flow goes straight to configuration.

**Manually:** install Tailscale from <https://tailscale.com/download> (or
your distribution's package), e.g. on Debian/Ubuntu:

```sh
curl -fsSL https://tailscale.com/install.sh | sh
```

## 2. Sign in (browser SSO)

**What the app does:** the pilot runs a **guided browser SSO login** —
`tailscale up` opens the browser; you authenticate with your identity
provider. Nothing account-shaped is stored by the app.

**Manually:**

```sh
tailscale up
```

The browser opens the login page; sign in with your identity provider. The
node joins your tailnet. **MagicDNS must be on** (it is on by default, on
every plan) — the phone needs the `https://<host>.<tailnet>.ts.net` name to
resolve.

## 3. HTTPS certificates in the tailnet (or plain-HTTP serve)

`tailscale serve` **requires tailnet HTTPS certificates** for the HTTPS edge —
the CLI opens a consent page that enables them for you if they are off. The
certificate is a **Let's Encrypt** leaf for the MagicDNS name only
(`CN=<host>.<tailnet>.ts.net`, 90-day validity; the daemon renews the in-place
cert automatically). Note: enabling HTTPS publishes device machine names on
the public Certificate Transparency ledger — rename sensitive machine names
first.

To enable from scratch: admin console → **DNS** → *HTTPS Certificates* →
**Enable HTTPS** (MagicDNS must be on), then:

```sh
tailscale cert <host>.<tailnet>.ts.net
```

The certificate's SAN is the **MagicDNS name only** (no IP): dialing the
tailnet IP (`100.x.y.z`) over TLS fails the handshake. Always use the name —
which is what the app does with the serve URL.

**Plain-HTTP variant (no certificates at all):**

```sh
tailscale serve --http=<port> 48201
```

serves unencrypted at `http://<host>.<tailnet>.ts.net:<port>`, and the client
is then configured with an explicit `http://…` URL. Two things the probe found
(`docs/research/tailscale-serve-probe.md` §3.3), both invisible to a client
that dials the *name*: the plain-HTTP edge is virtual-host-routed by the
`Host` header (a manual `curl` of the raw IP gets serve's own
`404 page not found`), and it sends `Transfer-Encoding: chunked` (the HTTPS
edge negotiates HTTP/2). Neither buffers the SSE stream. For the app, **the
HTTPS/MagicDNS path is the one to use** — it matches the `https://` default,
verifies against a public CA, and is what the phone's TLS stack expects.

## 4. Front the bridge with `tailscale serve`

The bridge stays bound to `127.0.0.1:48201` — serve dials *out* to it. The
single serve command (the probe's exact shape: the flags select the edge port
and scheme, the positional argument is the loopback target; `--bg` runs it in
the background so the command exits instead of blocking in the foreground):

```sh
sudo tailscale serve --bg --https=443 --yes 48201
# → Available within your tailnet:
#     https://<host>.<tailnet>.ts.net/  |-- proxy http://127.0.0.1:48201
# → Serve started and running in the background.
```

**What the app does:** the Re-configure control drives exactly this command
through the host-platform adapter. The serve config is **tailnet state that
outlives the app** — it lives in the daemon, like the tailnet membership
itself: quitting the app does not touch it, and a quit-then-relaunch returns
to a configured tailnet.

To tear down: `tailscale serve --https=443 off` removes the proxy (a full
`tailscale serve reset` clears *all* serve config).

## 5. Linux operator elevation (one-time)

Serve configuration changes and daemon control need root on Linux
(`tailscaled` is a root system service; without it the CLI answers
`Access denied: serve config denied`). The documented one-time easing is the
**operator role**:

```sh
sudo tailscale set --operator=$USER
```

After that, your own `tailscale serve …` and daemon commands work without
`sudo`. **The app never holds root silently and never requires it up front**:
elevation happens on demand, at the action that needs it, behind explicit
consent (a platform dialog). When the elevation is not granted, the app shows
the one-time-fix guidance above verbatim instead of failing cryptically.

## 6. ACL rule (default-deny tailnets)

A fresh tailnet is **allow-all** by default; a hardened tailnet is
deny-by-default, and then every tailnet member can reach the serve edge only
where an ACL rule allows it. The gate the phone's request passes is the
**serve edge port** — **`tcp:443`**, *not* `48201`: the loopback port is
never visible to the ACL (the ACL gates the tailnet listener, which is
serve's 443).

Minimal rule for a single-user tailnet ("my own devices"):

```json
{ "grants": [ { "src": ["autogroup:member"], "dst": ["autogroup:self"], "ip": ["tcp:443"] } ] }
```

Least-privilege tagged form (device tags in the tailnet policy file):

```json
{
  "acls": [
    { "action": "accept", "src": [ "tag:phone" ], "dst": [ "tag:bridge:443" ] }
  ],
  "tagOwners": { "tag:bridge": [ "autogroup:admin" ] }
}
```

or the equivalent modern grants form:

```json
{
  "grants": [
    { "src": [ "tag:phone" ], "dst": [ "tag:bridge" ], "ip": [ "tcp:443" ] }
  ]
}
```

where `tag:phone` is the client device's tag and `tag:bridge` the host that
runs the bridge. The app does not manage the policy file — it lives in the
tailnet admin console; this guidance is written down for you. (If you had
rebound the bridge to the tailnet interface instead — the **rejected** route,
ADR-0014 — the port would be `48201`, but that path drops the loopback-only
boundary and is not what this setup does.)

## 7. Start / stop semantics

The Settings **Tunnel** section (server mode) shows the Tailscale lifecycle
state — *Tailscale not installed* / *installed, daemon not running* /
*running, not connected* / *Tunnel up* (connected to the tailnet, with the
MagicDNS name and tailnet IP) — plus the serve state: the **serve URL**
(`https://<host>.<tailnet>.ts.net`) when serve is active, or the
one-time-fix guidance when the serve config was denied, or the
not-fronted note. Every lifecycle state also shows the diagnostic fields
(#776) — the MagicDNS name and tailnet IP (`—` when the node is not
connected), the serve state, and the serving bridge version — and a probe
failure answers with bounded, sanitized guidance (#777).

- **Start** runs `tailscale up` (the CLI may open the browser SSO login when
  the node is not signed in).
- **Stop** runs `tailscale down` behind a confirmation dialog. **Stop stops
  only the tailscale daemon — never the bridge**: the bridge and the app keep
  running, local mode is unaffected, and the tailnet goes down with the
  daemon (remote access stops; everything local does not). Stopping may ask
  for elevation — a conscious, documented action, not a silent failure.

Remote reachability follows the daemon, not the app: with the tailnet up and
the serve config in place, remote access survives app quit and relaunch, and
dies only with the daemon (or the host).

## 8. The phone (client mode) — and the URL to enter

**What the app does:** the first launch in client mode **explains that
Tailscale is REQUIRED** — the phone cannot install it for the user; the
Tailscale client (a system `VpnService`, a second app on the phone) must be
installed and signed in by the user before the tailnet URL resolves. The
explanation is guidance, not a gate: client mode with a configured URL works
the moment the tailnet path exists, with **no in-app login** (the Cloudflare
Access "Connect" flow is gone — on a tailnet it can never succeed).

The lifecycle:

1. Install + sign in the **Tailscale app** on the phone; confirm it is on the
   same tailnet as the host.
2. Open OpenCodeBridge → **Settings → Host connection** (client mode) and
   add a **bridge profile** — a name and the serve URL of the host:

   ```
   https://<host>.<tailnet>.ts.net
   ```

   (A bare hostname also works — the app prepends `https://`. For the
   plain-HTTP serve variant, enter the explicit `http://…` URL.) Switch to
   the profile: the switch tests its health endpoint first and only then
   binds the client (#774/#775).
3. Done. The app connects, streams, and shows data with no login of any
   kind. The identity headers serve injects (`Tailscale-User-Login`,
   `Tailscale-User-Name`, `Tailscale-User-Profile-Pic`) are available to the
   bridge as an *optional* per-user signal but are not required and not
   consumed — authorization is "you are an allowed member of the tailnet"
   (the ACL).

## Teardown (leave no residue)

```sh
tailscale serve --https=443 off     # remove the serve proxy
tailscale serve status              # → "No serve config"
```

The bridge's `48201` bind and the tailnet membership/ACL are the only
durable state — there is no app-owned file to clean up.