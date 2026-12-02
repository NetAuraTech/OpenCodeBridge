# #468 structured view — decomposition handoff (closed)

**Closed:** all work landed on `v1/t468-client-structured-view`, merged into
`v1.0.0-rearchitecture`'s tip and re-verified. Final signature: **2476 passed /
8 self-skips / 1 pre-existing failure** (`focus_inherited_descendant_test.dart`
#429, the 3.47.8 sandbox engine discrepancy — CI 3.50.1 authoritative).

## Landed

- `b4774e5` — `SlidingWindow` core (applyTurn/prependPage/evict),
  `reindexHistory`, `ToolRef`, `structuredHistoryWindowLimit = 200`.
- `fbdf9ad` — the notifier `live_session.dart` (family
  `liveSessionProvider(sessionId)`, autoDispose), the two-flavor reseed
  (`_reseedMaps` incremental / `_reseedAll` authoritative), per-notifier
  context-bound ports, `message_plain_text.dart`, `PromptMention`/
  `PromptPendingImage`.
- `92782f6` — the 7 panels + `message_plain_text` + mirrored tests to the
  sessions domain.
- `859b2e5` — Unit 1: the render widgets (cost bar, rows, panes, markdown,
  prompt bar, stop control, …) extracted to
  `lib/sessions/presentation/structured/`, the thin host
  `structured_session_panel.dart` + `StructuredSessionScreen`, importers
  re-wired, old `lib/ui/structured_view.dart` deleted.
- `c059449` — Unit 2: the 8k-line test migrated to
  `test/sessions/presentation/structured/structured_view_test.dart` against the
  domain seam (client via the app-level `sessionsProvider`, ADR-0011), the
  sibling tests re-seeded, the notifier's initial load deferred to a
  microtask (its synchronous `client == null` branch called `_notify`, which
  reads the provider's own state during `build`), and the five widget-level
  bounded-window tests (a)–(e) of behavior change #3.
- `8ae1ed7` — merge of `origin/v1.0.0-rearchitecture` (bridge root P8b,
  #463), re-verified at the same signature.

## Durable notes (the correctness crux, in case of future edits)

- **Reseed two-flavor semantics:** an authoritative read (initial load,
  applyTurn, `_loadOlder`'s prepend) re-indexes the id/tool maps AND
  re-derives `_compactionIndex` AND clears the part-boundary buffers
  (`_reseedAll`); an append, an in-place replace, and an eviction re-index
  the maps only (`_reseedMaps`) — the compaction index is newest-end state,
  set directly by `_ensureCompactionMessage`. Do not collapse this to a
  single reindex.
- **Behavior change #3 (the accepted change):** at the newest end the window
  evicts whole loaded pages from the oldest end down to the 200 bound; the
  cursor chain makes it reversible — scrolling back into evicted territory
  re-fetches identical content (pinned by the (a)–(e) widget tests). No
  content is ever lost.
- **ValueKey stability:** the migrated test suite searches the
  `structured-*`, `turn-*`, `message-*`, `question-*`, `tool-*`,
  `sessions-detail-*` keys — keep them if the widgets move again.
