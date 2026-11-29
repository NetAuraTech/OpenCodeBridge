# ADR-0011: Riverpod for the client half — plain data layer behind providers, three scopes, committed codegen

- **Status**: accepted (2026-11-29, ticket #452, spec #451)

## Context

The client/UI half manages state and dependencies by hand: a web of **ChangeNotifier** classes and **manual constructor-injection threading** — the app root passes its repositories and services to the shell through a long callback chain, and each screen that needs a service receives it down that chain. This is the Flutter translation of the seam problem ADR-0010 solves: the domains are being restructured, but the mechanism by which a screen reaches its data is per-screen wiring that survives no restructure.

Two pressures make the current mechanism a liability rather than a style choice:

- **Long-session memory.** The app's four tabs live in a single `IndexedStack` that keeps every child's `State` alive; a per-view state that is never disposed outlives the view for the app's lifetime (the structural amplifier found in `docs/research/long-session-ram.md`). Hand-managed disposal does not scale to that: the owner of a piece of state is not the owner of its lifetime.
- **Testability.** The large existing test suite (126 files) fakes its dependencies through **constructor injection** — a repository or service is passed in as a fake. A DI mechanism that does not map those fakes one-to-one would force a rewrite the migration is not supposed to carry.

The bridge half has no such need: it is a long-lived process with a single composition root that constructs everything once, and it has no disposal problem (it is torn down with the process). A state-management framework there would add a second construction mechanism the composition root already is.

## Decision

- **Riverpod is the state-management and dependency-injection mechanism for the client half only.** The **bridge half stays plain Dart**: its composition root (ADR-0010) constructs its domains by constructor injection and keeps doing so. No Riverpod on the bridge, no Riverpod crossing the HTTP boundary.
- **A plain data layer.** Repositories and services remain **plain Dart classes** — they have no Riverpod dependency, no transport concern, and no import of the framework. **Providers wrap them**: the provider is the only place that knows how a given domain object is built and how long it lives. A repository's source of data (the bridge's HTTP API) can be faked or replaced without touching business logic, because the business logic does not know it is being provided.
- **Provider code generation is used and committed.** Providers are declared with the `@riverpod` annotation and the generated `*.g.dart` files are **committed** to the repo, not produced at build time: the generated code is part of the reviewed artifact, the analyzer sees the real types, and a contributor does not need the generator to read a provider.
- **Three provider scopes**, each state living at the scope that owns it so a change invalidates only what depends on it:
  - **App-level** — kept alive for the app's life: the app mode, the connection monitor, app settings, the access login, the session sounds, and the shared domain repositories, including the **single SSE connection** (the app-level `GET /api/events` connection that every consumer shares).
  - **Tab-scoped** — the per-tab list state and caches, one per tab, alive while the tab lives.
  - **View-level** — **auto-disposed**: the open session's live state in the structured view. The provider is disposed when the view goes away, so a per-session state can no longer outlive the session on screen. This is the Riverpod-side lever against the long-session memory growth (ADR-0012 records the bounded-window lever; scoped disposal addresses the other half).
- **The hand-rolled mechanism is fully replaced.** The ChangeNotifier web and the manual constructor-injection threading are removed; the app root's long callback chain to the shell **collapses into providers** — a screen gets its repositories and services from the provider, not from a callback. The four-tab shell keeps its keep-alive behavior (tabs are not torn down on switch) — behavior-preserving; what changes is that the *state* a tab holds is now at the tab scope (or the view scope), not on a `State` object that is never disposed.
- **Adoption is interleaved with the migration, not a separate phase.** Each client domain lands with its Riverpod wiring in the same pull request that moves the domain (ADR-0010's phase plan). There is no phase in which a domain is at its final shape but its providers are not.

## Consequences

- A screen gets its dependencies without a callback chain; adding a repository or a service is a provider, not a signature change threaded through the shell.
- Per-view state is released when its view goes away (auto-disposal), and per-tab state when the tab goes away — the "outlives the visible view" retention class from `docs/research/long-session-ram.md` is addressed at the mechanism level, on top of the bounded-window and bounded-task-log levers of ADR-0012.
- The existing constructor-injection fakes map **one-to-one onto provider overrides**: a fake repository is supplied as an override of the provider that builds it, so the 126-file test suite survives the move without being rewritten from scratch.
- The bridge is untouched by Riverpod: its single construction site, its constructor-injection DI seam, and its inter-domain contracts (ADR-0010) are the only DI on that half, and its tests inject fakes by constructor as they already do.
- The provider code is generated and committed: the generated files are reviewed like any other, and a stale `*.g.dart` is a build break, not a silent drift.
