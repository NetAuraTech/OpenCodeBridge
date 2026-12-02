// The structured view's bounded history window (issue #449 finding #1, the
// approved behavior change #3 of the v1.0.0 performance scope).
//
// The parsed history the view renders used to be unbounded: every older page
// the reader pulled in stayed in memory for the session's life (the leak the
// long-session audit, issue #444, found). The window bounds MEMORY, never the
// data: it holds the NEWEST N parsed messages plus whatever the reader is
// actively reading, and anything older is evicted from the OLDEST end — but
// only while the reader sits at the NEWEST end (the view's stick-to-bottom
// state). A reader scrolled up into older pages is never evicted under.
//
// Eviction is always reversible through the cursor: the existing cursor-based
// lazy-load (`_loadOlder` + the persistent `_oldestCursor`) re-fetches an
// evicted page on demand when the reader scrolls back up into it. The one
// accepted user-visible change of this decision is that such a re-fetch is a
// short reload rather than instant content — the identical content, reloaded
// from the bridge. No content is ever lost; the cursor is the proof.
//
// This is a PURE data module: it holds the windowed message list and the
// cursor bookkeeping, and it knows nothing about the view, the provider, the
// timers, or the event stream. The live-state notifier (issue #468) owns a
// window, drives its [applyTurn] / [prependPage] / [evict] from the turn
// boundary and the scroll, and re-indexes its live maps after every change
// (each change hands back a [reseed] callback for exactly that). The pure
// turn-window derivations (row_projection.dart, turn_stats.dart,
// turn_active.dart) consume the window's [messages] and never know this
// exists.
//
// ## The cursor chain
//
// The service paginates the history newest-first by an opaque cursor: a
// cursor names a page, and asking for that cursor returns the page OLDER than
// it. The view's whole loaded history is therefore a chain of pages, each
// carrying its own [Page.nextCursor] — the handle to the page older than it.
//
// The window is that chain in two parts:
//   - the TURN GROUP — the newest pages the authoritative turn read installed
//     (the view's current Turn). It is NEVER evicted: the cursor chain is not
//     defined inside a page, and the turn is the reader's newest content.
//   - the LOADED pages — the older pages the lazy load pulled in as the
//     reader scrolled up. These are the only evictable ones.
//
// [oldestCursor] (the lazy-load continuation) and [oldestLoaded] are DERIVED
// from that chain, never stored: the oldest loaded page's [Page.nextCursor],
// or — once every loaded page is evicted — the turn group's continuation
// ([_turnNextCursor], the page older than the turn). Evicting the oldest
// loaded page therefore restores the exact cursor that re-fetches it on the
// way back up, which is the reversibility the decision requires.

import 'package:opencodebridge/sessions/model/message.dart';

/// The bridge's PartRef of a tool part: the (message id, tool call id) pair
/// that addresses a tool call within its assistant message (issue #426: a raw
/// tool id alone is per-message on some providers, so the pair is the key).
/// The message id rides in the key, so a map keyed by it resolves the owning
/// message without a second map. The window's live maps (the id→index and the
/// tool→tool-index maps the notifier re-indexes after every list change) are
/// keyed by it, so it is a shared contract, defined once here.
typedef ToolRef = ({String messageId, String toolId});

/// Re-indexes the loaded [messages] for the live maps: the assistant-message
/// id → index-in-list map, the in-flight tool-part → tool-index map, and the
/// compaction marker's index. This is the one place a head shift (an eviction
/// of the oldest pages) is reconciled, so no stale index survives it: after
/// any change that shifts positions (evict, prepend, install), the notifier
/// re-runs this and the id→index lookups (the in-flight tool-card updates, the
/// retry poll's sync) and the compaction marker read the correct positions
/// (issue #468, behavior change #3 — the positional invariants the eviction
/// breaks are handled here, not ad hoc at each lookup).
///
/// The `_needsSep` / `_needsSepReasoning` buffers are transient (they track
/// the next streamed part's part-boundary newline) and are reset by the
/// notifier, not derived from the list.
({
  Map<String, int> liveMessages,
  Map<ToolRef, int> liveTools,
  int? compactionIndex,
})
reindexHistory(List<SessionMessage> messages) {
  final liveMessages = <String, int>{};
  final liveTools = <ToolRef, int>{};
  for (var i = 0; i < messages.length; i++) {
    final message = messages[i];
    final id = message.id;
    if (id == null) continue;
    liveMessages[id] = i;
    for (var t = 0; t < message.tools.length; t++) {
      final toolId = message.tools[t].id;
      if (toolId != null) {
        liveTools[(messageId: id, toolId: toolId)] = t;
      }
    }
  }
  // The last content row: the history may end in the idle marker that closed
  // the turn, past which a live compaction marker would ride.
  var last = messages.length - 1;
  while (last >= 0 && messages[last].role == 'idle') {
    last--;
  }
  final compactionIndex = last >= 0 && messages[last].role == 'compaction'
      ? last
      : null;
  return (
    liveMessages: liveMessages,
    liveTools: liveTools,
    compactionIndex: compactionIndex,
  );
}

/// The window's bound: the NEWEST [limit] parsed messages the window holds
/// once the reader is back at the newest end.
///
/// `200` is four pages of the view's existing 50-message load
/// (`_turnPageLimit`), per the recommendation fixed in issue #449 finding
/// #1. A named spec constant, not a literal scattered through the view: the
/// window bound, the page size, and the reader's re-fetch are one decision.
///
/// The bound is a ceiling, not a floor: the loaded pages and the turn group
/// are kept whole (the cursor chain is not defined inside a page), so the
/// window is at most [limit] plus a page, and a turn group wider than
/// [limit] is kept whole — the safe side (the newest content is never
/// dropped).
const int structuredHistoryWindowLimit = 200;

/// One PAGE of the history, as the service serves it (oldest first) and the
/// cursor to the page older than it ([nextCursor]).
class Page {
  const Page(this.messages, this.nextCursor);

  /// The page's messages, oldest first.
  final List<SessionMessage> messages;

  /// The cursor to the page older than this one, or `null` when this is the
  /// oldest page the service knows (the history is exhausted).
  final String? nextCursor;
}

/// The structured view's bounded history window (issue #449 finding #1).
///
/// Holds [messages] — the windowed history, oldest first — bounded to the
/// newest [limit] parsed messages, with the older loaded pages evicted (and
/// reversibly, through [oldestCursor]).
///
/// Invariant: eviction only ever drops whole LOADED pages from the oldest
/// end. The turn group is never touched. The caller drives [evict] only while
/// the reader is at the newest end (the stick-to-bottom state); a reader
/// scrolled up is never evicted under (the caller simply does not evict then,
/// so the window keeps the pages the reader is reading).
///
/// Every mutation hands back a [reseed] callback (the caller supplies it) so
/// the caller re-indexes its live maps against the (possibly repositioned)
/// list. The window is pure data: it only invokes [reseed] and does not know
/// what it does. The caller chooses the reseed's flavor: an authoritative
/// read ([applyTurn], [prependPage]) re-indexes the maps, re-derives the
/// compaction marker, and clears the transient part-boundary buffers; an
/// incremental change ([append], [replaceAt], [evict]) re-indexes the
/// id→index and tool→index maps only — the live-compaction marker is the
/// newest end's state (set from a fresh read, not re-derived here) and the
/// part-boundary buffers are per-message transient, so an append or an
/// eviction of the oldest leaves them alone (the faithful port of the former
/// view's `_seedLiveMessages`, which ran only on an authoritative read).
class SlidingWindow {
  SlidingWindow({this.limit = structuredHistoryWindowLimit});

  /// The bound: the newest [limit] parsed messages the window holds once the
  /// reader is back at the newest end (see [structuredHistoryWindowLimit]).
  final int limit;

  /// The turn group: the newest pages the authoritative turn read installed.
  /// Never evicted.
  List<SessionMessage> _turn = const [];

  /// The turn read's continuation: the cursor to the page older than the turn
  /// group. This is what [oldestCursor] is once every loaded page is evicted.
  String? _turnNextCursor;

  /// The loaded older pages (the lazy load's), OLDEST first. The only
  /// evictable part of the window.
  final List<Page> _loaded = [];

  /// The windowed history, oldest first: the loaded pages then the turn
  /// group. Rebuilt by [_rebuild] after every structural change.
  List<SessionMessage> _messages = const [];

  /// The windowed history, oldest first (the derivations and the list read it).
  List<SessionMessage> get messages => _messages;

  /// The cursor to the next OLDER page (the lazy-load continuation): the
  /// oldest loaded page's [Page.nextCursor], or — once every loaded page is
  /// evicted — the turn group's continuation. `null` at the oldest page (the
  /// history is exhausted, [oldestLoaded]).
  String? get oldestCursor =>
      _loaded.isEmpty ? _turnNextCursor : _loaded.first.nextCursor;

  /// True when the whole history is loaded (no older page remains): the first
  /// Turn's footer is only shown then.
  bool get oldestLoaded => oldestCursor == null;

  /// Whether there is a loaded (evictable) page at the oldest end.
  bool get canEvict => _loaded.isNotEmpty;

  /// Installs an authoritative turn read (the initial load or a turn-boundary
  /// normalize): the window becomes the turn group's pages, [turnNextCursor]
  /// is the page's continuation, and the loaded-page chain is reset — a new
  /// turn boundary re-reads the newest pages, so the older chain restarts
  /// from here (the earlier code discarded the older pages on a normalize
  /// too; the window keeps the same behavior). [reseed] is handed back so the
  /// caller re-indexes its live maps against the new list.
  void applyTurn({
    required List<SessionMessage> turn,
    required String? turnNextCursor,
    required void Function() reseed,
  }) {
    _turn = turn;
    _turnNextCursor = turnNextCursor;
    _loaded.clear();
    _rebuild();
    reseed();
  }

  /// Prepends one loaded older page (the lazy load): [page] goes in front,
  /// and [oldestCursor] advances to [page.nextCursor] (the page older than it).
  /// The page's [Page.nextCursor] is what eviction restores when it drops
  /// [page] — the cursor that re-fetches it on the way back up. [reseed] is
  /// handed back so the caller re-indexes the prepended page.
  void prependPage({required Page page, required void Function() reseed}) {
    _loaded.insert(0, page);
    _rebuild();
    reseed();
  }

  /// Appends [message] to the NEWEST end: the turn group grows (the streamed
  /// in-flight message, the locally-appended prompt, and the live compaction
  /// marker all land here). The cursor chain is untouched — the turn group's
  /// continuation is still the page older than it, and the append adds to what
  /// is read. [reseed] is handed back so the caller re-indexes the new end.
  void append(SessionMessage message, {required void Function() reseed}) {
    _turn = [..._turn, message];
    _rebuild();
    reseed();
  }

  /// Replaces the message at the global [index] of [messages] in place
  /// (copy-on-write: the underlying loaded page — or the turn group — is
  /// replaced by a copy, so a const/immutable seed from a fresh read stays
  /// legal). [index] is a position in the rebuilt list: it may fall in a
  /// loaded older page or the turn group (the caller's id→index map is keyed
  /// over the whole window). An in-place replace shifts no other position, so
  /// the cursor chain and the bound are untouched. [reseed] is handed back so
  /// the caller re-indexes.
  void replaceAt(
    int index,
    SessionMessage message, {
    required void Function() reseed,
  }) {
    var offset = 0;
    for (var p = 0; p < _loaded.length; p++) {
      final page = _loaded[p];
      final size = page.messages.length;
      if (index < offset + size) {
        final list = List<SessionMessage>.of(page.messages)
          ..[index - offset] = message;
        _loaded[p] = Page(list, page.nextCursor);
        _rebuild();
        reseed();
        return;
      }
      offset += size;
    }
    // Beyond the loaded pages: the turn group.
    final list = List<SessionMessage>.of(_turn)..[index - offset] = message;
    _turn = list;
    _rebuild();
    reseed();
  }

  /// Evicts from the oldest end down to the newest [limit] messages, dropping
  /// whole loaded pages. [oldestCursor] is restored automatically (it is
  /// derived), so the next older page the reader pulls is exactly a re-fetch
  /// of what was dropped. Does nothing when there is no loaded page to drop —
  /// the turn group is kept whole even if it is wider than [limit]. [reseed]
  /// is handed back only when something actually dropped, so the caller
  /// re-indexes exactly then.
  void evict({required void Function() reseed}) {
    final before = _loaded.length;
    while (_loaded.isNotEmpty && _messages.length > limit) {
      _loaded.removeAt(0);
      _rebuild(); // The bound check reads the (shrink) updated length.
    }
    if (_loaded.length != before) {
      reseed();
    }
  }

  void _rebuild() {
    _messages = <SessionMessage>[
      for (final page in _loaded) ...page.messages,
      ..._turn,
    ];
  }
}
