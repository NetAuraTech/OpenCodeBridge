# Git & GitHub auth on the orb host — reusable design

> Research for the Orbs feature (map #76). This document records the **mechanism**
> only. No host-specific values are recorded here: no identities, no key file
> names, no fingerprints, no absolute host paths, no account handles. The
> deliverable is a design that works on any host with the same *shape* of setup.

## Facts (mechanism level only)

- **Commit identity**: set globally in `~/.gitconfig` (`user.name` + `user.email` present).
- **Push transport for HTTPS remotes**: a *program* credential helper of the form
  `!<absolute path to the host's gh binary> auth git-credential`, configured for
  `https://github.com` (and `https://gist.github.com`). Design-relevant fact: it is an
  **absolute host path**, which would not resolve inside a container.
- **No** system-level gitconfig, **no** gitconfig includes, **no** `~/.git-credentials`
  file, **no** `GIT_*` / `GH_*` environment variables.
- **SSH**: one SSH keypair in `~/.ssh` plus `known_hosts`.
- **gh CLI**: authenticated to `github.com`; a token is present (value not recorded)
  with scopes `repo`, `gist`, `read:org`; `git_protocol` is set to `ssh`.
- **Remotes**: every repo inspected on this host uses an **HTTPS** URL to github.com.

## Recommended mount list (reusable)

Mounts derive from **categories of the host's auth surface**, not from specific key
files. The list is the same on every host:

| Host path | Container path | R/W | Reason |
|-----------|----------------|-----|--------|
| `~/.ssh` (whole directory) | `<home>/.ssh` | RO | whatever SSH key the host uses (today or later), plus `known_hosts` and any ssh `config`. No key file is named. |
| `~/.config/gh/` | `<home>/.config/gh` | RO | gh auth state (the token) that the credential helper consults. |

Explicitly **not** mounted:
- **The codebase is not mounted**: the orb's clone lives in the orb's Docker volume;
  work comes out via commit/push or `docker cp` (ticket #80).
- **`~/.gitconfig` is not mounted as-is**: its `credential.helper` is an absolute host
  path to the `gh` binary that would not resolve inside the container. Instead the orb
  entrypoint **synthesizes** a container-local gitconfig: commit identity (read from
  the host at orb start) + a `credential.helper` pointing at the container-local `gh`
  binary (installed in the base image, resolved via `PATH`).

## Recommended mechanism

The effective mechanism for HTTPS remotes is the **gh-backed credential helper**: on
push, git invokes the helper, which reads the mounted `~/.config/gh` state and hands
over the token. Mounting the `~/.ssh` directory additionally covers SSH-protocol
remotes on hosts that use them.

No hardcoded key, no per-host branching: one mount set + one synthesized gitconfig
everywhere.

(Resolves the "HTTPS remotes vs `git_protocol: ssh`" confusion: `git_protocol` only
governs which protocol gh *creates* remotes with; pushes from existing HTTPS remotes
always go through the credential helper.)

## Open questions

1. **Token scopes**: `repo` covers push/PR on user-owned repos — confirm nothing extra
   is needed (`workflow`? `admin:*`?) for the app-opening-a-PR flow.
2. **Synthesized gitconfig identity**: read the host's `git config --global user.name` /
   `user.email` once at orb start — confirm.
3. **`known_hosts`**: mount the host's (RO, part of `~/.ssh`) or regenerate at start
   with `ssh-keyscan github.com`?
