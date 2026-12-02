# #468 structured view — decomposition handoff (remaining work)

Status as of `92782f6`: the **foundation** and the **panel move** are landed and
green on `v1/t468-client-structured-view`. The remaining work is one cohesive,
hard-to-atomize unit (widget extraction + thin host + test migration + old-file
deletion). It is done in green steps; the 8,361-line test is the gate.

## Done (do not redo)

- `b4774e5` — `SlidingWindow` core (applyTurn/prependPage/evict) + `reindexHistory`
  + `ToolRef` + `structuredHistoryWindowLimit = 200` (sliding_window.dart:123).
- `fbdf9ad` — the notifier `live_session.dart` (family `liveSessionProvider(sessionId)`,
  autoDispose), `SlidingWindow.append`/`replaceAt`, the two-flavor reseed
  (`_reseedMaps` incremental / `_reseedAll` authoritative), per-notifier
  context-bound ports (`_pickPort`/`_snackBarPort`/`_dialogPort`/`_imageReader`,
  bound via `LiveSession.bind`), `message_plain_text.dart`, and
  `PromptMention`/`PromptPendingImage` in `prompt_menu.dart`.
- `92782f6` — the 7 panels (`diff_view`, `question_panel`, `permission_banner`,
  `tool_card_content`, `prompt_menu`, `slash_commands`, `process_ports`) +
  `message_plain_text` + their mirrored tests → `lib/sessions/presentation/structured/`
  and `test/sessions/presentation/structured/`.

The notifier is **not yet wired to any view** — `lib/ui/structured_view.dart`
(5,698 lines) + `test/ui/structured_view_test.dart` (8,361 lines) still hold the
old self-contained State and are green. The old file's `_CostBar`/`_Row`/... are
still private classes there.

## Remaining steps (one cohesive unit, green-gated)

1. **Extract the render widgets** from `structured_view.dart` into
   `lib/sessions/presentation/structured/` as public classes (drop the `_`):
   `_CostBar`→cost_bar, `_Row`→message_row, `_TurnStatsFooter`→turn_stats_footer,
   `_TurnActivityIndicator`→turn_activity_indicator, `_RetryNotice`→retry_notice,
   `_MessagePane`→message_pane, `_TuiMarkdownColors`+`_TuiSpeedColors`+`_Markdown`
   →markdown (one file; the palettes are markdown.dart-private or shared),
   `_CompactionPane`→compaction_pane, `_TurnFailureBlock`→turn_failure_block,
   `_TurnStoppedLine`→turn_stopped_line, `_ToolCard`→tool_card, `_StopControl`
   →stop_control, `_PromptBar`→prompt_bar, `_PickDialog`→pick_dialog,
   `_CenteredMessage`→centered_message. Class map (lines in the OLD file):
   messagePlainText+strip 53–334 (already in message_plain_text.dart); Panel 357;
   Screen 459; State 552–3278; _PickDialog 3285; _CostBar 3399; _Row 3634;
   _TurnStatsFooter 3728; _TurnActivityIndicator 3797; _RetryNotice 3945;
   _MessagePane 4060; _TuiMarkdownColors 4172; _TuiSpeedColors 4219; _Markdown 4254;
   _CompactionPane 4446; _TurnFailureBlock 4564; _TurnStoppedLine 4677; _ToolCard
   4710; _StopControl 4863; _PromptBar 4891; _CenteredMessage 5643; _Mention 5661;
   _PendingImage 5683 (already in prompt_menu.dart).
   The widgets depend on the **notifier's public surface**: messages, atBottom,
   scroll (ScrollController), prompt (TextEditingController), contextUsed, speed,
   turnFacts(), sendPrompt, stopTurn, reply, submitAnswers, dismissQuestion,
   toggleMode, cycleVariant, pasteFromClipboard, onMenuOpened, copyMessage,
   jumpToEnd, title, loading, loadError, pending, questions, answerBusyId,
   replyBusyId, turnActive, stopBusy, canCancel, mentions, images, commands, menus,
   compacting. **Expose `detail`** (`SessionDetail? get detail`) — `_CostBar` reads
   it directly (it is currently private `_detail`).
2. **Thin host** `structured_session_panel.dart` (`StructuredSessionPanel`
   ConsumerStatefulWidget): AppBar, SelectionArea + `skipTraversal` focus node
   (the #429 deactivate-unfocus), the build()'s LayoutBuilder column (cost bar /
   list / pending panels / prompt bar), and the dialog/snackbar/pick-dialog seam.
   It `ref.watch(liveSessionProvider(sessionId))`, calls `liveSession.bind(...)`
   every build (idempotent), and supplies the context-bound ports:
   `pick:` → `showDialog` over `_PickDialog`, `snackBar:` → `ScaffoldMessenger.of
   (context)`, `dialog:` → `showDialog` an `AlertDialog` (the `_dialog` shape:
   title + `ConstrainedBox(maxHeight:420)` + `SingleChildScrollView` +
   `SelectableText`, monospace when `mono`), `imageReader:` → the injected reader.
   Keep `keep-alive` `IndexedStack` in the shell; session switch = family
   recreation (fresh notifier, old auto-disposes). Keep the #429 workarounds:
   panel `deactivate` unfocuses `_selectionFocus` (skipTraversal: true),
   `_PromptBarState.deactivate` unfocuses `_fieldFocus`.
3. **Screen wrapper** `StructuredSessionScreen` (the old route's Scaffold+pop),
   same constructor minus client/events/gaps/settings.
4. **Re-wire importers** (drop client/events/gaps/settings; keep
   title/onNewSession/onOpenSettings/onClose/showCloseButton/onThemeModeChanged/
   imageReader/clock/exitApp/osLabel): `sessions_tab.dart` `_buildDetailPane`
   ~622 (imports `../../ui/structured_view.dart` line 16, constructs
   `StructuredSessionPanel` line 631); `orbs_tab.dart` line 13 import, line 240
   `StructuredSessionScreen`. Both must add a `ProviderScope`-visible context —
   they already run under the app's `ProviderScope` (the app root provides
   `liveSessionProvider`'s dependencies), so just point the import at the new
   domain file.
5. **Migrate the test**: `git mv test/ui/structured_view_test.dart
   test/sessions/presentation/structured/structured_view_test.dart`. Change the
   import (line 20 `opencodebridge/ui/structured_view.dart`) → the new domain
   host. Change `_pump` (~667) / `_pumpEmbedded` (~707) / `_ThemedRoot` (~755)
   from constructor injection (`StructuredSessionPanel(client: fake, events:,
   gaps:, settings:)`) to `ProviderScope(overrides: [
   sessionsProvider.overrideWithValue(client),
   eventsSourceProvider.overrideWithValue(fakeSource),   // the fake EventSource
   appSettingsProvider.overrideWithValue(settings) if used
   ])` wrapping the host (precedent: `orbs/presentation/orbs_tab_test.dart`
   ~483). The test's `_FakeClient implements SessionsRepository` + the broadcast
   `StreamController` EventSource map 1:1 onto the overrides (ADR-0011). The
   bulk of the 8,361 lines (assertions, `_FakeClient`, `_PagedClient` ~546,
   `_ThemedRoot`) are unchanged — only the harness wiring.
6. **Add the 5 new widget-level window tests** (a)–(e) of behavior change #3 —
   drive the live window through the real widget: (a) eviction only from the
   oldest end; (b) no eviction while scrolled up; (c) scroll-up into evicted
   territory re-fetches identical content (cursor reversibility — the `_PagedClient`
   cursor is an int-parsed offset, newest-first, slice reversed); (d) the window
   bounds the list to N (200) + read region; (e) id→index map + compaction marker
   consistent across eviction.
7. **Delete** `lib/ui/structured_view.dart` and `test/ui/structured_view_test.dart`
   (after the migration). Keep the `ClipboardImage`/`ClipboardImageRead`/
   `ClipboardImageReader` re-export the old file carried (line 39–40) — the test
   and the view's `imageReader` port consume it; re-export from the new host or
   from `ui/clipboard_image.dart` (which stays in `ui/`).
8. **Verify** (single command, repo root): `cd app && flutter pub get
   --enforce-lockfile && flutter analyze && dart format --set-exit-if-changed
   --output=none lib test && flutter test --exclude-tags docker`. NOTE: the
   sandbox (Flutter 3.47.8) fails `--enforce-lockfile` on a clean base — use plain
   `flutter pub get` and **keep `pubspec.lock` byte-identical** (restore it after
   every `pub get`; never commit a regenerated lock). `dart run build_runner build`
   (FULL, never `--build-filter`) if codegen is needed; `git checkout` any
   unrelated regenerated `.g.dart` after.
   **Baseline signature to match:** 2471 passed / 8 skipped / 1 failed (the sole
   failure is the known `focus_inherited_descendant_test.dart` #429 — 3.47.8
   sandbox engine discrepancy, CI 3.50.1 authoritative). The +14 over the clean
   base's 2457 = the committed window tests; adding the 5 new window tests lands
   at 2476.
9. **Merge** `origin/v1.0.0-rearchitecture`, re-verify, push, `git ls-remote origin
   v1/t468-client-structured-view` to confirm the remote sha, then the PR to
   `v1.0.0-rearchitecture` with `Closes #468` (invoke the `pr` skill first).

## Gotchas discovered (do not re-learn)

- **Reseed two-flavor semantics (the correctness crux):** the original's
  `_seedLiveMessages` (re-index maps AND recompute `_compactionIndex` AND clear
  the `_needsSep`/`_needsSepReasoning` buffers) ran ONLY on an authoritative read
  (initial load, `_applyTurn`, and `_loadOlder`'s prepend). An append, an
  in-place `_setMessageAt`, and an eviction re-index the id/tool maps only — the
  `_compactionIndex` is the newest end's state (set directly by
  `_ensureCompactionMessage`, not re-derived) and the part-boundary buffers are
  per-message transient. The notifier encodes this as `_reseedAll` (applyTurn,
  prependPage) vs `_reseedMaps` (append, replaceAt, evict). Do not "simplify"
  this to a single reindex — it changes `_compactionIndex` behavior.
- **`Page` name clash:** `material_ui` (via navigator) and `sliding_window.dart`
  both export `Page`. The notifier imports material_ui with `hide Page`.
- **`_dialog` vs `_snackBar`:** the original renders `help`/`debug`/`btw`/`connect`/
  the payload commands in a modal `_dialog` (title + scrollable SelectableText,
  monospace for payloads), NOT a snackbar. The notifier's `_dialog(title, text,
  {mono})` port must be wired to that AlertDialog, distinct from the snackbar.
- **riverpod v4 family idiom:** `@Riverpod() class LiveSession extends _$LiveSession
  { int build(String sessionId) }` + `part 'live_session.g.dart'` → generated
  `liveSessionProvider(sessionId)` (family `.call`), a `String get sessionId =>
  _$args` on `_$LiveSession`, `isAutoDispose: true`, `.notifier`. The notifier
  accesses the arg via a `String get id => sessionId` alias.
- **`material_ui` provides** `ScrollController`, `TextEditingController`,
  `BuildContext`, `Curves`, `ThemeMode`, `ValueNotifier`, `unawaited` (it re-exports
  `flutter/widgets.dart`) — no separate `flutter/foundation` needed.
- **Pre-existing `test/ui/message_plain_text_test.dart`** (from #227/#474) imports
  `messagePlainText` from `structured_view.dart`; it moved to the domain and now
  imports the extracted module. When the old file is deleted this is already
  repointed — confirm nothing else imports `messagePlainText` from the old path.
- **ValueKey stability (tests search these — keep them):** structured-jump-to-end,
  structured-cost, structured-context, structured-outcome, structured-speed,
  structured-model/variant/mode, structured-prompt, structured-prompt-input,
  structured-command-menu(-card), structured-command-row-*, structured-pick-search,
  structured-pending-panels, turn-stats, turn-activity-indicator(-square),
  message-retry, turn-failure(-type/-attempts/-body), turn-stopped,
  question-banner/row-*/dismiss-*/back-*/next-*/submit-*/tab-*/recap-*/option-*/
  text-*, tool-*, sessions-detail-*.
- **Post-commit hook** auto-pushes HEAD to the branch after every commit (all
  commits are auto-pushed); verify with `git ls-remote`.
