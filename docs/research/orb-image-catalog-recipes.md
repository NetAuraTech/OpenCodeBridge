# Catalogue recipes for python, go, mysql: pinned install mechanisms on ubuntu:24.04

**Ticket**: [#830](https://github.com/NetAuraTech/OpenCodeBridge/issues/830) — "Catalogue recipes for python, go, mysql: pinned install mechanisms on ubuntu:24.04"
**Branch**: `research/orb-catalog-recipes` (research branch — never merged, no PR)
**Date**: 2026-12-30. Every source below was fetched on this date; URL patterns that were probed hands-on (HTTP status) say so.
**Method**: primary sources only — Ubuntu package pages, the Launchpad PPA/source pages, python.org's FTP index, the astral GitHub releases + API, go.dev's install docs and JSON API, the MySQL 8.4 Reference Manual + Oracle download/EOL pages + the Oracle CDN, Percona's docs — cross-checked against the repo's existing pinned recipes in [`app/lib/bridge/orb/orb_embedded.dart`](../../app/lib/bridge/orb/orb_embedded.dart) (the node tarball, the gh release tarball, the typesense checksum pin, the sury/pgdg signed-by apt steps, the build-time pin-enforcement block) and the normative rules in [`docs/orbs-spec.md`](../orbs-spec.md) §5.1 and §6.4.

## The rule every catalogue recipe must satisfy

Spec §5.1: one image for all projects, **every toolchain at an explicit version** (Dockerfile `ARG`s with defaults), **no rolling `latest`**; updating = bump an `ARG` + rebuild → a new `orb:<hash>` tag (the tag hashes the whole build context, so the bump alone yields a new image). The in-repo patterns to mirror:

- **node** (official tarball, exact version): `curl` `https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz`, `tar -xJf … -C /usr/local --strip-components=1`, then `node --version` in the build-time pin block.
- **gh** (official GitHub release tarball, exact version): `curl` `https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_amd64.tar.gz`, extract, `install` the binary to `/usr/local/bin`, `gh --version` in the pin block.
- **typesense** (pinned checksum): the artifact's published md5 is compared against the downloaded file **before install** — "a tampered or wrong-version binary fails the build".
- **sury PHP / pgdg postgres** (apt from a third-party repo): the `signed-by=/usr/share/keyrings/…` keyring idiom, the pinned package/version on the `apt-get install` line.
- **Pin enforcement**: a final `RUN` block greps every tool's `--version` output against its `ARG` — a drifted pin fails the build instead of shipping silently. New `ARG NAME=version` defaults also surface automatically in the `orb_spawn` toolchain answer (`OrbEmbedded.parseToolchain`, issue #354).

The catalogue rule this ticket adds: **every mechanism must support an explicit version pin.** Where a mechanism can only pin a *series* or *major* (apt repos that serve "the latest of the selected series"), that is recorded as series-level pinning, and the tarball route is preferred whenever an exact pin is required.

---

## Python

### What ubuntu 24.04 (noble) apt offers

- `python3` = **3.12.3-0ubuntu2.1** (section main, security) — "the default python3 version", built from the `python3-defaults` source; it depends on `python3.12 (>= 3.12.3-0~)`, and `python3-venv` is suggested alongside it ([packages.ubuntu.com/noble/python3](https://packages.ubuntu.com/noble/python3)).
- The distro archive therefore offers the **3.12 interpreter family only**; every other series needs a PPA or a tarball. The deadsnakes PPA page states the division explicitly: for noble it provides "Python3.7+ (**NOT** Python3.12)" — "Python3.12 (noble) … [is] not provided by deadsnakes as upstream ubuntu provides those packages".

### deadsnakes PPA — the apt route

Source: [launchpad.net/~deadsnakes/+archive/ubuntu/ppa](https://launchpad.net/~deadsnakes/+archive/ubuntu/ppa) (fetched 2026-12-30).

- **Repo line**: `deb https://ppa.launchpadcontent.net/deadsnakes/ppa/ubuntu noble main`; signing key `4096R/F23C5A6CF475977595C89F51BA6932366A755776` (fingerprint `F23C5A6CF475977595C89F51BA6932366A755776`). In the image, add it with the repo's `signed-by` keyring idiom (the sury/pgdg steps), not `add-apt-repository`.
- **What noble gets** (published versions at fetch time): `python3.7` 3.7.17, `python3.8` 3.8.20, `python3.9` 3.9.25, `python3.10` 3.10.22, `python3.11` 3.11.18, `python3.13` 3.13.18, `python3.14` 3.14.11, `python3.15` 3.15.3, `python3.16` 3.16.0~a3 — each `X.Y.Z-1+nobleN`.
- **Package naming**: `python3.X` plus the companion packages `python3.X-dev` (headers for C extensions), `python3.X-venv` (the stdlib `venv` module), `-distutils`, `-lib2to3`, `-gdbm`, `-tk`. The page warns the packages "follow debian's patterns and often do not include a full python distribution with just `apt install python#.#`" — install the interpreter **plus** `-venv` and `-dev` together.
- **Pinning idiom and its limit**: apt pins are exact strings (`python3.13=3.13.18-1+noble1`), but the PPA tracks the *latest patch of each minor series* and rebuilds with a new revision suffix — an exact pin breaks on the next PPA rebuild, so the **stable pin unit is the minor series** (`python3.13`), with the patch level rolling inside it. That is series-level pinning, not the §5.1 exact pin.
- **Caveats the page states itself**: "there's no guarantee of timely updates in case of security problems"; and third-party compiled extension modules packaged for the distro interpreters "generally won't work with the Python interpreters from this PPA" — use the standard packaging tools (venv/pip) on top.

### Official tarball routes

**python.org source tarballs** — every exact release is on the FTP index, verifiable: [python.org/ftp/python/3.13.18/](https://www.python.org/ftp/python/3.13.18/) lists `Python-3.13.18.tar.xz` (23,243,936 B) and `.tgz` (30,215,821 B), dated 2026-10-25, each with `.asc`, `.crt`, `.sig`, `.sigstore` and `.spdx.json` sidecars (GPG / sigstore / SPDX verification). Exact version, but a **source build inside the image** (`configure` + `make`, build deps) is slow — the last resort; the image already installs `build-essential`, so it is feasible, just expensive.

**python-build-standalone (astral)** — the practical tarball analogue of the node/gh recipes:

- "Self-contained, portable, high-performance Python distributions", **Python 3.11–3.16**, standard and free-threaded builds, "portable, can be installed into any path"; maintained by Astral (the uv/ruff/ty team) ([github.com/astral-sh/python-build-standalone](https://github.com/astral-sh/python-build-standalone)).
- Releases are **immutable GitHub releases tagged by build date**: the latest at fetch time is [`20261215`](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215) (2026-12-15), stamped "Immutable release. Only release title and notes can be modified." — 994 assets.
- **Asset naming** (verified via the GitHub API on tag `20261215`): `cpython-<version>+<date>-<target-triple>-install_only.tar.gz`, e.g. `cpython-3.13.18+20261215-x86_64-unknown-linux-gnu-install_only.tar.gz`. Variants: `_install_only_stripped` (no debug symbols), `-freethreaded-install_only`, and the `-full.tar.zst` canonical archives carrying `PYTHON.json` + build artifacts (also `-debug-full`, `-pgo+lto-full`).
- **install_only semantics** ([docs.astral.sh/python-build-standalone/distributions/](https://docs.astral.sh/python-build-standalone/distributions/)): the full archive's `python/install/*` rewritten to the archive root, gzip compression "for maximum compatibility", the fastest build selected (`pgo+lto` > `pgo` > `lto` > `noopt`); free-threaded archives carry `freethreaded` in the filename.
- The download URL resolves (probed hands-on: the release-download URL 302s to the release-assets CDN and returns **200** with the filename preserved; the `+` in the asset name is percent-encoded `%2B` in the URL): `https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.13.18%2B20261215-x86_64-unknown-linux-gnu-install_only.tar.gz`.

**Recipe shape** (mirrors node; sketch for the catalogue, not a code change):

```dockerfile
ARG PYTHON_VERSION=3.13.18
ARG PYTHON_BUILD_DATE=20261215
RUN set -eux; \
    curl -fsSL -o /tmp/cpython.tar.gz \
        "https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON_BUILD_DATE}/cpython-${PYTHON_VERSION}+${PYTHON_BUILD_DATE}-x86_64-unknown-linux-gnu-install_only.tar.gz"; \
    mkdir -p /opt/python; \
    tar -xzf /tmp/cpython.tar.gz -C /opt/python --strip-components=1; \
    rm /tmp/cpython.tar.gz; \
    /opt/python/bin/python3 --version;
# ENV PATH="/opt/python/bin:${PATH}"  (+ pin block: python3 --version | grep -q "Python ${PYTHON_VERSION}")
```

The pin is the **full version + build date** — two `ARG`s (or one carrying `3.13.18+20261215`), both literal in the URL. The immutable release tag *is* the pin; a third `ARG` carrying the asset's sha256 is optional belt-and-braces in the typesense idiom.

### Verdict (python)

- **Exact pin** → python-build-standalone tarball (immutable release, exact full version + date, self-contained, installs to any path).
- **Distro-integrated apt** → deadsnakes PPA, pinning the **minor series** (`python3.13` + `-venv` + `-dev`), accepting the rolling patch inside the series; noble's own apt gives 3.12 only.
- **Source** → python.org FTP tarball with GPG/sigstore/SPDX sidecars — exact but a slow in-image build; last resort.

---

## Go

### What noble apt offers

- `golang-go` = **2:1.22~2build1** (noble main) — Go 1.22 as the distro default ([packages.ubuntu.com/noble/golang-go](https://packages.ubuntu.com/noble/golang-go)).
- noble-updates carries **versioned** `golang-1.x-go` packages: verified `golang-1.23-go` = `1.23.1-1~24.04.1` (universe) and `golang-1.24-go` = `1.24.13-2~24.04.1` (page h1, fetched 2026-12-30). Pins here are **major.minor only** — the patch level rolls with the suite. (Whether the series extends past 1.24 in noble could not be enumerated within the research window — packages.ubuntu.com was intermittently unreachable — and it does not matter: the tarball route covers any version.)

### Official tarball — the exact node analogue (recommended)

- **Procedure** ([go.dev/doc/install](https://go.dev/doc/install), Linux): remove any previous installation (`rm -rf /usr/local/go`), then `tar -C /usr/local -xzf go<version>.linux-amd64.tar.gz` → a fresh tree at `/usr/local/go`; the docs warn "**Do not** untar the archive into an existing `/usr/local/go` tree. This is known to produce broken Go installations." Add `/usr/local/go/bin` to `PATH`; verify with `go version`.
- **Artifact URL**: `https://dl.google.com/go/go<version>.linux-amd64.tar.gz` — probed hands-on: **HTTP 200** for both `go1.27.5` (current stable at fetch) and `go1.22.10`.
- **Checksums**: every release file on [go.dev/dl](https://go.dev/dl/) carries a published **sha256**, machine-readable via `https://go.dev/dl/?mode=json` (current stable releases — `go1.27.5` and `go1.26.12` at fetch, each file with its sha256, e.g. linux-amd64 `174b28ea…fff91`) and `?mode=json&include=all` (all versions including rc — probed hands-on: returns `go1.28rc1` with `stable: false` and the full `go1.22.x` line). Verify with `echo "<sha256>  go<version>.linux-amd64.tar.gz" | sha256sum -c` — the typesense pinned-checksum idiom.
- **Recipe shape** (sketch):

```dockerfile
ARG GO_VERSION=1.27.5
ARG GO_SHA256=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
RUN set -eux; \
    curl -fsSL -o /tmp/go.tar.gz \
        "https://dl.google.com/go/go${GO_VERSION}.linux-amd64.tar.gz"; \
    echo "${GO_SHA256}  /tmp/go.tar.gz" | sha256sum -c; \
    rm -rf /usr/local/go; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    rm /tmp/go.tar.gz; \
    /usr/local/go/bin/go version;
# ENV PATH="/usr/local/go/bin:${PATH}"  (+ pin block: go version | grep -q "go${GO_VERSION}")
```

- **Version-string gotcha**: Go's filename has **no `v` prefix** (`go1.27.5.linux-amd64.tar.gz`), unlike node (`v22.14.0`) and gh (`v2.103.3`) — the `ARG` value and the URL must both carry the bare version.

### Verdict (go)

Official tarball from `dl.google.com/go/` with the published sha256 pinned — the exact-version route, structurally identical to the node recipe. noble apt (1.22 default, versioned 1.x packages in noble-updates) pins major.minor only and is not the catalogue mechanism.

---

## MySQL

### What noble apt ships — server vs client

- **Server**: `mysql-server-8.0` = **8.0.46-0ubuntu0.24.04.4** (amd64; section main; security) — "MySQL database server binaries and system database setup"; it depends on `mysql-client-8.0 (>= 8.0.46-0ubuntu0.24.04.4)` and `mysql-server-core-8.0 (= 8.0.46-0ubuntu0.24.04.4)`; the `mysql-server` metapackage pulls server + client + common files ([packages.ubuntu.com/noble/mysql-server-8.0](https://packages.ubuntu.com/noble/mysql-server-8.0)).
- **Client**: `mysql-client-8.0` (same 8.0.46 version line) — the client binaries only (`mysql`, `mysqladmin`, `mysqldump`, …); `mysql-server-core-8.0` carries the server binaries.
- **The 8.0 series is EOL at Oracle**: "MySQL 8.0 is covered under Oracle Lifetime Sustaining Support" as of **2026-04-21** — "Users are encouraged to upgrade to MySQL 8.4 LTS or 9.7 LTS" ([mysql.com/support/eol-notice.html](https://www.mysql.com/support/eol-notice.html); the same page's 2023 note records the 8.0 binaries' "EOL in April 2026"). noble's apt mysql is therefore an **EOL series** kept alive by distro security updates only — the current LTS lines are **8.4** and **9.7**.
- **MariaDB** (the distro alternative): noble publishes the `mariadb` source **1:10.11.14-0ubuntu0.24.04.1** (updates/universe, 2026-01-20; the noble release version was 1:10.11.7-2ubuntu2) — MariaDB 10.11 LTS, binary packages `mariadb-server` / `mariadb-client` (**no version suffix in the package names**, unlike the mysql packages) ([launchpad.net/ubuntu/+source/mariadb](https://launchpad.net/ubuntu/+source/mariadb)).

### Oracle MySQL APT repository — series-level pinning only

- Source: [dev.mysql.com/downloads/repo/apt/](https://dev.mysql.com/downloads/repo/apt/) — the `mysql-apt-config_0.8.40-1_all.deb` release package (18.0K, MD5 `981ff0a16aab27a0cd97f4c4ee49e9fd`); the repo "provides MySQL packages for … Debian [and] Ubuntu" carrying "the **latest versions** of: MySQL 9.7 LTS, MySQL 8.4 LTS, MySQL Innovation, MySQL 8.0, MySQL 5.7" (+ NDB, Workbench, Router, Shell, connectors).
- **Semantics** (refman 8.4 §2.5.2, [linux-installation-apt-repo.html](https://dev.mysql.com/doc/refman/8.4/en/linux-installation-apt-repo.html)): install the config deb — debconf asks which **series**/components (the innovation track's components carry `-innovation-` in the name); `apt-get update` is mandatory; `apt-get install mysql-server`. "**The latest version in the selected series will then be installed**" — switching series = `dpkg-reconfigure mysql-apt-config`. Once enabled, the repo **replaces the native distro mysql packages**, and a system-wide `apt-get upgrade` auto-upgrades the MySQL packages. There is **no exact patch pin** — this is series-level pinning, the §5.1 rule's failure mode.
- **Manual repo line** (refman appendix A): `deb http://repo.mysql.com/apt/ubuntu/ <suite> mysql-8.4` (components: `mysql-8.4` | `mysql-8.0` | `mysql-innovation`, plus `mysql-tools`); the page's example line is `deb http://repo.mysql.com/apt/ubuntu/ jammy mysql-8.4 mysql-tools`. GPG **KeyID `A8D3785C`** for release packages from 8.0.36 on (earlier releases: `3A79BD29`). The page's `apt-key` instructions are the deprecated idiom — in the image, use the repo's `signed-by` keyring pattern (sury/pgdg).
- **Service lifecycle is systemd-based**: "The MySQL server is started automatically after installation … `systemctl status mysql`" — in a container with no systemd, a manual `mysqld` invocation is required either way (see the service section below).

### Generic tarball — the exact-pin route

- **Naming** (refman 8.4 §2.2, [binary-installation.html](https://dev.mysql.com/doc/refman/8.4/en/binary-installation.html)): compressed tar distributions "have names of the form `mysql-VERSION-OS.tar.xz`, where `VERSION` is a number (for example, `8.4.13`)", plus a **minimal install** variant `mysql-VERSION-OS-GLIBCVER-ARCH-minimal.tar.xz` — "excludes debug binaries and is stripped of debug symbols, making it significantly smaller".
- **Verified concrete names** (probed hands-on against the Oracle CDN, 2026-12-30; a garbage name 404s, so the 200s are real):
  - `https://cdn.mysql.com/Downloads/MySQL-8.4/mysql-8.4.13.1-linux-glibc2.28-x86_64.tar.xz` → 200, 834,301,444 B — the current 8.4 LTS (the [download page](https://dev.mysql.com/downloads/mysql/) lists "8.4.13.1 LTS" at fetch)
  - `…/mysql-8.4.13-linux-glibc2.28-x86_64.tar.xz` → 200, 834,116,500 B (the refman's example version also exists on the CDN)
  - `…/mysql-8.4.13.1-linux-glibc2.28-x86_64-minimal.tar.xz` → 200, 79,749,324 B (the minimal variant — ~10× smaller, as the refman says)
- **Installation layout + procedure** (refman §2.2): unpack under `/usr/local` (creates `mysql-VERSION-OS/` with `bin` — mysqld + client and utility programs — `docs`, `man`, `include`, `lib`, `share`, `support-files`), symlink to `/usr/local/mysql`, create the service user (`groupadd mysql; useradd -r -g mysql -s /bin/false mysql`), `bin/mysqld --initialize --user=mysql`, then `bin/mysqld_safe --user=mysql &`.
- **Dependencies**: **libaio** — "Data directory initialization and subsequent server startup steps fail if this library is not installed locally … on APT-based systems: `apt-get install libaio1`"; plus GNU `tar` and xz support (the repo's system-packages step already installs `xz-utils`).
- **Integrity**: MD5 + GPG per refman §2.1.4 — the download page publishes an MD5 and a Signature link per file ("We suggest that you use the MD5 checksums and GnuPG signatures to verify the integrity of the packages you download").
- **Current series at fetch** (download page version selector): `26.10.0.1` (Innovation), `26.7.0`, `9.7.4.1 LTS`, `8.4.13.1 LTS`, `8.0.46`. The natural catalogue target is the **8.4 LTS tarball** (the 8.0 line is EOL at Oracle).

### Can a mysql server run as a container-local service (spec §6.4)? — Yes

`mysqld` is a plain daemon: the refman's generic-binary procedure starts it with **no service manager at all** (`bin/mysqld_safe --user=mysql &`), and both the tarball and the deb routes need a manual start in a container (the deb/Oracle-APT route assumes systemd; the noble deb route assumes its debconf/systemd lifecycle). The §6.4 entrypoint pattern ([orb_embedded.dart](../../app/lib/bridge/orb/orb_embedded.dart), the postgres/redis/typesense/mailhog blocks) maps onto mysql one-for-one:

| §6.4 pattern (existing services) | mysql mapping |
| --- | --- |
| Declared by `.env*`: `env_value PG_HOST`/`PGHOST` from the merged files (`*.example` skipped, later files win) | `MYSQL_HOST` (and friends) via the same `env_value` |
| `is_local_host` gate — 127.0.0.1/localhost/::1 served in-container, anything else logged + ignored | identical gate |
| Binds 127.0.0.1 **inside the container**, port from `.env` else the conventional default (5432/6379/8108/8025) | `--bind-address=127.0.0.1 --port <port from .env, else 3306>`; socket on the data volume |
| Data on the `orb-<id>-data` volume, never the workspace; postgres initializes only when `$DATA/postgres/PG_VERSION` is missing; stale `postmaster.pid` removed (a dead PID-namespace pid) | `$DATA/mysql`; initialize (`mysqld --initialize`) only when the datadir is empty; stale pid/log handling the same way |
| Runs as its service user (`runuser -u postgres -- … initdb/pg_ctl`) | `mysqld` refuses to run as root without `--user=mysql` → create the `mysql` user/group at image build time (refman's `groupadd`/`useradd -r -s /bin/false`) and start under it (`runuser -u mysql -- …`) |
| Health-check before start, idempotent (`pg_isready`, `redis-cli ping`, HTTP health endpoints) | **`mysqladmin ping`** — refman §6.5.2: "The return status from mysqladmin is **0 if the server is running, 1 if it is not**. This is 0 even in case of an error such as `Access denied`, because this means that the server is running but refused the connection" — exactly the up/down semantics the gate needs ([mysqladmin.html](https://dev.mysql.com/doc/refman/8.4/en/mysqladmin.html)) |
| Health gate (§6.5): every declared service healthy within `SERVICE_HEALTH_TIMEOUT_SECONDS` (~30 s) before `exec opencode serve`; a timeout exits non-zero and the bridge surfaces the boot log | mysql joins the `declared` list and the same loop; boot fails on timeout |
| Provisioning from `.env` (postgres role/DB heredoc, typesense API key) | `CREATE DATABASE`/`CREATE USER` + password from `.env` (mirrors the postgres heredoc); `--initialize-insecure` gives a container-local root with no password to then set |

**Verdict**: a container-local mysql service fits §6.4 exactly like postgres/redis — declare by `.env` local host, bind 127.0.0.1 in-container, data on the data volume, `mysqladmin ping` as the health gate, provision from `.env`. The **tarball build is the cleaner fit** (no systemd/debconf assumptions, exact pin, the refman procedure is written for exactly this manual-daemon shape); the noble apt 8.0 package is an EOL series and assumes systemd; the Oracle APT repo pins only the series.

### Percona and other alternatives

- **Percona Server for MySQL 8.0 — EOL**: "Percona Server for MySQL 8.0 has reached end of life. This core documentation is now read-only." The final **community** release was **8.0.46-37** (2026-06-10); later builds (8.0.46-38…-41, through 2026-12-14) ship under the paid "MySQL 8.0 Post-EOL Support from Percona" service (install pages: [install-eol](https://docs.percona.com/percona-server/8.0/install-eol.html), [tarball-eol](https://docs.percona.com/percona-server/8.0/tarball-eol.html)); community members can build from source ([docs index](https://docs.percona.com/percona-server/8.0/)).
- **Percona APT route** (for the record, [apt-repo.html](https://docs.percona.com/percona-server/8.0/apt-repo.html)): `curl -O https://repo.percona.com/apt/percona-release_latest.generic_all.deb` → install it with `gnupg2 lsb-release` → `percona-release setup ps80 --scheme https` → `apt install percona-server-server`; **Ubuntu 24.04 is supported** (ARM64 packages since 8.0.37-29). Binary tarballs and a source build are also documented.
- **Catalogue verdict**: Percona 8.0 is **not a fresh pin target** (EOL series, read-only docs, paid post-EOL channel) — recorded here so the catalogue does not rediscover it. **MariaDB 10.11** (noble `1:10.11.14-0ubuntu0.24.04.1`) is the live distro alternative if a MySQL-family drop-in via apt is wanted; it follows the same systemd-managed service shape, so the container-local mapping above applies with `mysqladmin`-equivalent health checks.

---

## Cross-cutting recipe rules (what the catalogue must enforce)

1. **`ARG NAME=<exact version>` defaults, no rolling `latest`** (spec §5.1) — and the new `ARG`s surface automatically in the `orb_spawn` toolchain answer (`parseToolchain`).
2. **Tarball routes**: pin the full version string in the URL (node/gh/python-build-standalone/mysql pattern); verify the artifact where upstream publishes a checksum — go sha256 (`sha256sum -c`), python.org GPG/sigstore/SPDX sidecars, mysql MD5/GPG (the typesense pinned-checksum idiom: a wrong-version or tampered artifact fails the build).
3. **PPA/repo apt routes**: the `signed-by` keyring idiom (sury/pgdg); record the pin unit honestly — deadsnakes = **minor series** (patch rolls), Oracle MySQL APT repo = **series** (patch rolls), noble archive = distro version. Where §5.1 demands an exact pin, the tarball route wins.
4. **Build-time pin enforcement**: every tool's `--version` grepped against its `ARG` in the final `RUN` block — the repo's existing pattern; a drifted pin fails the build, never ships silently.
5. **Version-string gotchas**: Go's filename carries **no `v` prefix** (`go1.27.5`, unlike node `v22.14.0` / gh `v2.103.3`); python-build-standalone's full version carries the **build date** (`3.13.18+20261215`, `+` literal — percent-encode `%2B` in the URL); mysql's tarball `VERSION` follows the download page's release string (the 8.4 LTS page entry is `8.4.13.1`; both `8.4.13` and `8.4.13.1` trees exist on the CDN, verified); the mysql tarball needs **`libaio1`** + xz support, the generic-binary install must not collide with native mysql packages (the refman's warning — a clean base image has none).

## Sources (all fetched 2026-12-30)

- Ubuntu packages: [python3 (noble)](https://packages.ubuntu.com/noble/python3) · [golang-go (noble)](https://packages.ubuntu.com/noble/golang-go) · [golang-1.23-go](https://packages.ubuntu.com/noble/golang-1.23-go) · [golang-1.24-go](https://packages.ubuntu.com/noble/golang-1.24-go) · [mysql-server-8.0 (noble)](https://packages.ubuntu.com/noble/mysql-server-8.0)
- Launchpad: [deadsnakes PPA](https://launchpad.net/~deadsnakes/+archive/ubuntu/ppa) · [mariadb source in Ubuntu](https://launchpad.net/ubuntu/+source/mariadb)
- Python: [python.org FTP 3.13.18 index](https://www.python.org/ftp/python/3.13.18/) · [python-build-standalone README](https://github.com/astral-sh/python-build-standalone) · [release 20261215](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215) (+ the GitHub API asset listing for that tag) · [distribution archives docs](https://docs.astral.sh/python-build-standalone/distributions/)
- Go: [go.dev/doc/install](https://go.dev/doc/install) · [go.dev/dl JSON API](https://go.dev/dl/?mode=json) (+ `&include=all`, probed) · `dl.google.com/go/` URLs probed hands-on (HTTP 200)
- MySQL: [refman 8.4 — Installing MySQL](https://dev.mysql.com/doc/refman/8.4/en/installing.html) · [§2.2 generic binaries](https://dev.mysql.com/doc/refman/8.4/en/binary-installation.html) · [§2.5.2 APT repository](https://dev.mysql.com/doc/refman/8.4/en/linux-installation-apt-repo.html) · [§6.5.2 mysqladmin](https://dev.mysql.com/doc/refman/8.4/en/mysqladmin.html) · [community downloads](https://dev.mysql.com/downloads/mysql/) · [APT repository download page](https://dev.mysql.com/downloads/repo/apt/) · [EOL notices](https://www.mysql.com/support/eol-notice.html) · Oracle CDN tarball URLs probed hands-on (HTTP 200 / 404 calibration)
- Percona: [Percona Server for MySQL 8.0 docs index](https://docs.percona.com/percona-server/8.0/) · [APT repositories](https://docs.percona.com/percona-server/8.0/apt-repo.html)
- Repo context: [`docs/orbs-spec.md`](../orbs-spec.md) §5.1/§6.4/§6.5 · [`app/lib/bridge/orb/orb_embedded.dart`](../../app/lib/bridge/orb/orb_embedded.dart) (embedded Dockerfile + entrypoint)