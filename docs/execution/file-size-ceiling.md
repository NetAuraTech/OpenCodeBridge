# File-size ceiling — threshold, allowlist, and flagged debt (#502)

The deterministic guard is `app/test/steering/file_size_ceiling_test.dart`
(it runs under the standard `flutter test --exclude-tags docker`; there is no
`dart_test.yaml` to wire). This doc records its threshold, allowlist, and
flagged-debt list with their rationale and re-baseline pointers. The test
header repeats the same table so a failure names every rule inline.

## The rule

Every non-generated `.dart` file under `app/lib` whose line count exceeds
**THRESHOLD** must be either:

- **(a) allowlisted** — a documented re-baseline (a named justification), or
- **(b) flagged debt** — named, documented as pending decomposition, and
  reported by the test in its output.

A file above the threshold that is on **neither** list fails the test, with
its path and line count in the failure message. This enforces ADR-0010's
consequence — *"No source file is a several-thousand-line monolith: the
bridge root goes to a few hundred lines, and a large client view decomposes
inside its own domain"* (`docs/adr/0010-v1-0-0-domain-architecture.md`,
`## Consequences`) — which was stated but previously unguarded.

## Threshold

**THRESHOLD = 2000 lines.**

Rationale: the "several-thousand-line monolith" boundary per ADR-0010, set
just above the next-largest file on the clean base —
`bridge/orb/orb_task_service.dart` at **1909** — so the set the test computes
stays exactly the documented one (the re-baselined allowlist plus the
flagged-debt list). The value is not tuned to the current tree; a new
several-thousand-line file that crosses it fails the guard.

The sizes on the clean base this is anchored to (re-verified against
`docs/research/retro-hardening-map.md`, `#502`):

| lines | file |
|------:|------|
| 3747 | `lib/bridge/orb/orb_service.dart` |
| 1909 | `lib/bridge/orb/orb_task_service.dart` |
| 1459 | `lib/bridge/core/opencode/opencode_http_service.dart` |
| 1417 | `lib/bridge/sessions/http/sessions_http.dart` |
| 1297 | `lib/bridge/bridge_server.dart` |
| 1043 | `lib/settings/presentation/settings_tab.dart` |
| 991  | `lib/bridge/afk/afk_run_service.dart` |
| 842 / 839 / 807 / 772 / 758 / 736 / 703 / 666 | … and below |

## Allowlist (documented re-baseline)

- `bridge/bridge_server.dart` (1297) — the bridge's thin composition root.
  Its "few hundred lines" size target was re-baselined **by content, not a
  line count**, by ADR-0010 `## Amendment (post-#491 review)`: the
  ADR-mandated construction order + environment defaults alone are ~750
  lines, so the original ceiling was unreachable without moving the
  construction order out of the one place that owns it.
  - Re-baseline record: `docs/execution/bridge-root-p8b-dag-audit.md:170-189`
  - Source comment: `bridge_server.dart:70-71`

## Flagged debt (no re-baseline — flagged, not failing)

- `bridge/orb/orb_service.dart` (3747) — the bridge orb domain service. This
  is the exact disease ADR-0010 named ("a bridge domain service near four
  thousand"); it has **no** re-baseline, so it is the monolith the ticket
  exists to flag. It is named here as **pending decomposition** and reported
  by the test on every run, but it does **not** fail the clean base — the
  ticket requires both "flagged" and "passes on the current clean base."
  Decomposing it is future work; this ticket flags it, it does not fix it.
- `bridge/orb/orb_task_service.dart` (2189 after the #495/#496 features; 1909
  on the clean base) — the bridge orb task domain service. It has **no**
  re-baseline; it is named here as **pending decomposition** and reported by
  the test on every run, but it does **not** fail. Rationale, recorded
  verbatim from the #502 decision (made upstream for the #496 follow-up):
  the file crossed the 2000-line ceiling as a direct consequence of two
  legitimate batch features landing on top of its 1992-line state (the #495
  model-availability settle and the #496 fleet/dead-before-completion settle);
  it was already a documented watch candidate in
  docs/execution/file-size-ceiling.md; the flagging mechanism with a
  pending-decomposition reason is the exact precedent of
  lib/bridge/orb/orb_service.dart (ADR-0010's named disease, no re-baseline).
  Decomposition is future work, out of batch scope.

- `core/ui/locale.dart` (2069) — the client's EN/FR string tables. It has
  **no** re-baseline; it is named here as **pending decomposition** and
  reported by the test on every run, but it does **not** fail. It crossed the
  2000-line ceiling with the #784–#788 i18n batches (2040 lines at #788; the
  #789–#791 multi-selection presentation batches, and the lint fixes this
  branch carries, added the remaining lines), and the decomposition of the
  EN/FR tables is the pending follow-on of the i18n batches #784–#788.

- `bridge/orb/http/orb_http.dart` (2020 after the #867 features; 1937 on the
  clean base) — the bridge orb domain's HTTP surface (the routes, handlers,
  and path definitions of every orb endpoint). It has **no** re-baseline; it
  is named here as **pending decomposition** and reported by the test on
  every run, but it does **not** fail. Rationale: the file crossed the
  2000-line ceiling as a direct consequence of one legitimate batch feature
  landing on top of its 1937-line state — issue #867's stack-detection
  endpoint (the spec #846 preset / image-default batches had already grown
  it); the flagging mechanism with a pending-decomposition reason is the
  exact precedent of `orb_task_service.dart` (crossed with the #495/#496
  features). Decomposition of the orb HTTP surface (per-endpoint handler
  modules) is future work, out of the #867 batch scope.

**Semantics the guard encodes:** the test asserts that the *computed*
over-threshold-and-unallowlisted set is a **subset** of the flagged-debt list
— so a new, undocumented monster file fails the guard — but it does **not**
hard-assert the set equals the list. If a flagged file is later decomposed
under the threshold, the computed set shrinks and the test stays green. The
documented debt stays visible via the test's printed output.

## Generated files

The 13 `*.g.dart` Riverpod codegen files are excluded **by extension**
(`.g.dart`), deliberately and not via the allowlist — including them would
make the ceiling meaningless. A codegen file that crosses the threshold is a
sign its input is itself over-sized; that is the input file's problem, not
the generated one's.

## Watch candidates (near the ceiling, documented but not failing)

These sit below THRESHOLD today and are named so a future re-baseline review
sees them; they do not fail the guard and need no action until they cross.

- `bridge/core/opencode/opencode_http_service.dart` (1459)
- `bridge/sessions/http/sessions_http.dart` (1417)

(`bridge/orb/orb_task_service.dart` was the largest watch candidate — the one
the threshold is set just above; it crossed the ceiling with the #495/#496
features and moved to the flagged-debt list above.)

## Re-baseline pointers

- ADR-0010 `## Consequences` (the invariant) + `## Amendment (post-#491
  review)` (the bridge-root content re-baseline):
  `docs/adr/0010-v1-0-0-domain-architecture.md`
- Bridge-root re-baseline record: `docs/execution/bridge-root-p8b-dag-audit.md`
  (`## Result`, re-baseline note, ticket #491)
- Batch research note with the exact base sizes:
  `docs/research/retro-hardening-map.md` (`#502`)

## How to change this list

- **Allow a new file:** give it a documented re-baseline (a doc naming the
  mandated content and why the size is honest), then add it to `kAllowlist`
  in the test with the pointer.
- **Flag a new large file as debt:** add it to `kFlaggedDebt` in the test and
  name it here as pending decomposition, with the ticket that will fix it.
- **Decompose flagged debt:** when a flagged file drops under the threshold
  (or is otherwise resolved), remove it from `kFlaggedDebt` and this doc; the
  test keeps passing on its own.
- **Tighten the threshold:** lower `kThreshold` only once every
  over-threshold file is either allowlisted or flagged, so the clean base
  stays green.
