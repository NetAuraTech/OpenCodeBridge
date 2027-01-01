// The structured view's the prompt input (endpoint 7), enabled at any time: the multiline field (issue
// #200), the prompt menus (issue #56) with their live-filtered rows, the TUI
// key convention (Enter sends, Shift+Enter newlines, Tab mode, Ctrl+T variant,
// Ctrl+V image), the committed-mention atomic deletes (issue #58/#140), and
// the Stop control. The #429 deactivate-unfocus of the field's focus node
// is kept.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _PromptBar - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';
import '../../../core/ui/theme.dart';
import 'prompt_menu.dart';
import 'stop_control.dart';

class PromptBar extends StatefulWidget {
  const PromptBar({
    super.key,
    required this.controller,
    required this.onSend,
    required this.menus,
    required this.mentions,
    required this.onMenuOpened,
    required this.onToggleMode,
    required this.onCycleVariant,
    required this.onPasteFromClipboard,
    required this.turnActive,
    required this.onStopTurn,
    required this.stopBusy,
    required this.canCancel,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final TextEditingController controller;

  final Future<void> Function() onSend;

  /// The menus the bar hosts, one per trigger; the first definition whose
  /// trigger is active owns the menu.
  final List<PromptMenuDefinition> menus;

  /// The mentions committed to the field (issue #58): each deletes as one
  /// unit (atomic Backspace/Delete, the menu closed).
  final List<String> mentions;

  /// A menu is open; the screen may need to fetch the project's custom
  /// commands and the session's skills. [fresh] is true when this open
  /// started a menu that was not already open (a new trigger typed, or the
  /// menu re-opened after closing) — the fetches the screen makes for it;
  /// false when the already-open menu merely re-fired (the token changed, or
  /// the menu's own data landed), which must not start a new fetch.
  final void Function(bool fresh) onMenuOpened;

  /// Tab (the menu closed): toggles the session's mode, `build` or `plan`.
  final VoidCallback onToggleMode;

  /// Ctrl+T (the menu closed): cycles the current model's variant (the
  /// reasoning effort), like the TUI's `variant.cycle`.
  final VoidCallback onCycleVariant;

  /// Ctrl+V (the menu closed): the clipboard's image is committed and its
  /// `[Image N]` token inserted at the caret (issue #72); with no image the
  /// clipboard's text is pasted. The screen runs the read and the insertion.
  final Future<void> Function() onPasteFromClipboard;

  /// Whether the open session's turn is Active (issue #163): with the menu
  /// closed, nothing typed, and a turn Active, Escape cancels the turn
  /// instead of clearing the field.
  final bool turnActive;

  /// Escape (the menu closed, nothing typed, a turn Active): cancel the
  /// running turn (issue #163) — the same call the Stop control runs;
  /// resolves `true` when the cancel landed, `false` when it was a no-op
  /// (already in flight) or failed.
  final Future<bool> Function() onStopTurn;

  /// The cancel POST is in flight (issue #160/#163): the Stop control shows
  /// its busy state and ignores further presses, so one turn sends at most
  /// one cancel request.
  final bool stopBusy;

  /// The routed service can cancel the turn (the detail's `canCancel`,
  /// issue #165 / ticket #2's capability check): the Stop control is enabled
  /// on an Active turn only when the service answers the interrupt — a
  /// service without the route would refuse every cancel with a 502, so the
  /// control stays visible but disabled rather than offered as a trap.
  final bool canCancel;

  final AppLocalizations l10n;

  @override
  State<PromptBar> createState() => PromptBarState();
}

class PromptBarState extends State<PromptBar> {
  /// The definition of the menu that is open, or `null` when no menu is.
  PromptMenuDefinition? _active;

  bool get _menuOpen => _active != null;

  /// The open menu's rows, fetched for [_rowsToken].
  List<PromptMenuRow> _matches = const [];

  /// The filter token [_matches] were fetched for; the rows are re-fetched
  /// when the open definition or the token changes, and the previous rows
  /// stay on screen until the new ones land.
  String? _rowsToken;

  /// How many row fetches have been started: a fetch completing with a stale
  /// generation (the token, or the trigger, changed meanwhile) never lands
  /// its rows.
  int _fetches = 0;

  /// The (text, caret) right after a mention insertion (issue #58): the
  /// caret sits on the mention's own tail text, which would read as a live
  /// filter token and re-open the menu; the state is consumed once.
  (String, int)? _inserted;

  /// The same suppression for the state a single Backspace of the inserted
  /// mention's trailing space lands on (issue #140): with the space gone
  /// the caret sits on the mention's own tail text, still no filter token,
  /// so the next Backspace deletes the whole mention; consumed once.
  (String, int)? _insertedTail;

  /// The selected row in [_matches] (`-1` when there is no match).
  int _selected = -1;

  /// The menu list's scroll position: the keyboard keeps the selected row
  /// on screen (the TUI does the same).
  final ScrollController _menuScroll = ScrollController();

  /// The prompt field's own focus node (issue #140): a menu row tap keeps
  /// the focus on the field — the soft keyboard stays up, and the
  /// keyboard's menu controls keep working — and [_activate] claims the
  /// focus back for it in any case.
  final FocusNode _fieldFocus = FocusNode(debugLabel: 'prompt-field');

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncMenu);
  }

  @override
  void didUpdateWidget(covariant PromptBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The row provider's data landed while the menu is open (the project's
    // custom commands, the session's skills): the definitions are new
    // instances, so the re-filter re-fetches and re-selects the top row, as
    // a re-typed token would.
    if (oldWidget.menus != widget.menus && _menuOpen) {
      _syncMenu();
    }
  }

  @override
  void deactivate() {
    super.deactivate();
    // The prompt bar is leaving the tree. Release the field's focus now,
    // while the element is still active, instead of letting
    // `FocusNode.dispose` fire the unfocus from `detach` later, deep in the
    // unmount sweep: the change is marked only (`unfocus` never applies it
    // during the build) and lands in a microtask after the frame, when the
    // focus scope's dependent bookkeeping is already consistent (issue
    // #429 — the `InheritedElement.notifyClients` "descendant" assert, the
    // focus/notification overlap). A no-op when the field holds no focus
    // and no request is pending.
    _fieldFocus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncMenu);
    _menuScroll.dispose();
    _fieldFocus.dispose();
    super.dispose();
  }

  /// The filter token [definition] owns for the field's [text] and
  /// [selection] — as a (token start, token) pair, the token start being
  /// the trigger's position in the text — or `null` when its trigger is
  /// not active.
  (int, String)? _filterToken(
    PromptMenuDefinition definition,
    String text,
    TextSelection selection,
  ) {
    final trigger = definition.trigger;
    if (definition.anchoring == MenuAnchoring.anchored) {
      // The anchored trigger is active only at the start of the field; the
      // token is the text after it up to the first space or newline (the
      // TUI's live filter; a newline ends the token like a space does,
      // issue #200).
      if (!text.startsWith(trigger)) return null;
      var end = text.length;
      for (final terminator in const [' ', '\n']) {
        final index = text.indexOf(terminator);
        if (index >= 0 && index < end) end = index;
      }
      return (
        0,
        end > trigger.length ? text.substring(trigger.length, end) : '',
      );
    }
    // The inline trigger is active while the caret is inside a token that
    // starts with it, wherever the token appears; the token is the text
    // between the trigger and the caret, up to the first newline (a newline
    // ends the token like a space does, issue #200).
    final caret = selection.isCollapsed
        ? selection.baseOffset
        : selection.extentOffset;
    var start = caret;
    while (start > 0 && text[start - 1] != ' ' && text[start - 1] != '\n') {
      start--;
    }
    if (caret < start + trigger.length) return null;
    if (!text.startsWith(trigger, start)) return null;
    var tokenEnd = caret;
    final newline = text.indexOf('\n', start + trigger.length);
    if (newline >= 0 && newline < tokenEnd) tokenEnd = newline;
    return (start, text.substring(start + trigger.length, tokenEnd));
  }

  /// Re-filters the menu from the field's text. The bar's definitions claim
  /// the field in turn: the first whose trigger is active owns the menu,
  /// and its row provider supplies the rows — fetched for the typed token,
  /// and the previous rows stay on screen until the new ones land (a row
  /// fetch is a generation: a stale one never lands). A change of token
  /// (or definition) re-selects the top row on the arrival, as a re-typed
  /// token would; a selection-only change (the cursor moved within the
  /// token) keeps the current row.
  void _syncMenu() {
    final text = widget.controller.text;
    final selection = widget.controller.selection;
    final inserted = _inserted;
    if (inserted != null &&
        text == inserted.$1 &&
        selection.isCollapsed &&
        selection.baseOffset == inserted.$2) {
      // The caret sits right after the just-inserted mention: its own tail
      // text is not a filter token; the menu stays closed.
      _inserted = null;
      _closeMenu();
      return;
    }
    final insertedTail = _insertedTail;
    if (insertedTail != null &&
        text == insertedTail.$1 &&
        selection.isCollapsed &&
        selection.baseOffset == insertedTail.$2) {
      // The insertion's trailing space was just Backspaced away: the caret
      // again sits on the mention's own tail text, still not a filter
      // token; the menu stays closed and the next Backspace finds the
      // mention atomic (issue #140).
      _insertedTail = null;
      _closeMenu();
      return;
    }
    PromptMenuDefinition? active;
    String? token;
    for (final definition in widget.menus) {
      final candidate = _filterToken(definition, text, selection);
      if (candidate != null) {
        active = definition;
        token = candidate.$2;
        break;
      }
    }
    if (active == null || token == null) {
      _closeMenu();
      return;
    }
    final fresh = _active == null || _active?.trigger != active.trigger;
    final definitionChanged = _active != active;
    if (definitionChanged) {
      setState(() => _active = active);
    }
    if (definitionChanged || token != _rowsToken) {
      final fetch = ++_fetches;
      Future.value(active.rows(token)).then((rows) {
        if (!mounted || fetch != _fetches || _active != active) return;
        setState(() {
          _rowsToken = token;
          _matches = rows;
          _selected = rows.isEmpty ? -1 : 0;
        });
        if (rows.isNotEmpty) _showMenuRow(0);
      });
    }
    // Fresh (a new open: the menu was closed, or a different trigger took
    // it) vs. a re-fire of the open menu (the token changed, or the menu's
    // own data landed and the definitions were rebuilt): only a fresh open
    // may start the screen's fetches — a re-fire must not re-fetch (issue
    // #201's no-duplicate contract).
    widget.onMenuOpened(fresh);
  }

  /// The menu closes: its in-flight fetches are stale, its rows and
  /// selection are dropped.
  void _closeMenu() {
    _fetches++;
    if (_active != null) {
      setState(() {
        _active = null;
        _matches = const [];
        _selected = -1;
        _rowsToken = null;
      });
    }
  }

  /// Scrolls the menu so the row [index] is visible (the keyboard keeps the
  /// selection on screen, the TUI does the same). The rows have a uniform
  /// height, so the row's offset is `index × rowHeight` and the list only
  /// moves when the row is actually off screen.
  void _showMenuRow(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_menuScroll.hasClients) return;
      final position = _menuScroll.position;
      if (position.maxScrollExtent <= 0) return; // everything fits
      final content = position.maxScrollExtent + position.viewportDimension;
      final rowHeight = (content / _matches.length).toDouble();
      final top = index * rowHeight;
      final bottom = top + rowHeight;
      final offset = position.pixels;
      if (top < offset) {
        _menuScroll.jumpTo(top);
      } else if (bottom > offset + position.viewportDimension) {
        _menuScroll.jumpTo(bottom - position.viewportDimension);
      }
    });
  }

  /// Runs the tapped (or submitted) row. A row carrying an [insertion]
  /// (the `@` menu's mentions, issue #58) replaces its token — the trigger
  /// and the typed token — with the mention plus a trailing space (issue
  /// #140) in place, the cursor after the space so the user keeps typing
  /// without adding it by hand, and runs with no argument; the other rows
  /// (the `/` menu's commands) clear the field and run with the typed
  /// argument. A `takesArg` row with no argument yet keeps the menu open
  /// and waits for the argument. Whichever way the row runs, the field
  /// keeps the primary focus (issue #140): a tap on a menu row must not
  /// drop it, so the soft keyboard stays up and the keyboard's menu
  /// controls keep working after a tap.
  void _activate(PromptMenuRow row) {
    // Only request the focus when the field's node is still attached to its
    // element: a row tap landing in the same event that drops the prompt bar
    // would otherwise request focus on a node whose element is torn down
    // before the deferred focus change is applied (issue #429 — the
    // `InheritedElement.notifyClients` "descendant" assert, the
    // focus/notification overlap).
    if (mounted) {
      _fieldFocus.requestFocus();
    }
    final insertion = row.insertion;
    final active = _active;
    if (insertion != null && active != null) {
      final value = widget.controller.value;
      final span = _filterToken(active, value.text, value.selection);
      if (span != null) {
        final text = value.text;
        final caret = value.selection.isCollapsed
            ? value.selection.baseOffset
            : value.selection.extentOffset;
        // The mention lands with a trailing space (issue #140): the cursor
        // sits after it, and Backspace removes the space first, the whole
        // mention next.
        final nextCaret = span.$1 + insertion.length + 1;
        final nextText =
            '${text.substring(0, span.$1)}$insertion ${text.substring(caret)}';
        // The caret sits right after the just-inserted mention (and its
        // space): [_syncMenu] suppresses the re-open of the menu on that
        // exact state, and on the state the first Backspace of the space
        // lands on (issue #140).
        _inserted = (nextText, nextCaret);
        _insertedTail = (
          nextText.substring(0, nextCaret - 1) + nextText.substring(nextCaret),
          nextCaret - 1,
        );
        widget.controller.value = TextEditingValue(
          text: nextText,
          selection: TextSelection.collapsed(offset: nextCaret),
        );
      }
      row.onActivate('');
      return;
    }
    final text = widget.controller.text;
    final space = text.indexOf(' ');
    final argument = (space >= 0 ? text.substring(space) : '').trim();
    if (row.takesArg && argument.isEmpty) return;
    widget.controller.clear();
    row.onActivate(argument);
  }

  /// The IME action the prompt field advertises (issue #203): the soft
  /// keyboard (mobile) has no Shift+Enter, so it presents a **send** action
  /// that submits the multiline prompt (firing the field's `onSubmitted`);
  /// the desktop hardware keyboard keeps **done** — its Enter / Shift+Enter
  /// are handled in [_onKeyEvent] (Enter sends, Shift+Enter inserts a
  /// newline), and a bare done does not reach that path. The platform is
  /// read from `defaultTargetPlatform`, which `debugDefaultTargetPlatformOverride`
  /// steers in the view's tests.
  TextInputAction get _textInputAction =>
      defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS
      ? TextInputAction.send
      : TextInputAction.done;

  /// Enter in the field (issue #200): the menu open runs the selected row
  /// (a prefix that matches nothing stays put); otherwise it sends the
  /// prompt. Reached from the field's submit (the keyboard's done action)
  /// and from the field's own Enter handling in [_onKeyEvent].
  void _onSubmitted() {
    if (_menuOpen) {
      if (_selected >= 0 && _selected < _matches.length) {
        _activate(_matches[_selected]);
      }
      return;
    }
    widget.onSend();
  }

  /// Shift+Enter (issue #200): inserts a newline at the caret, replacing any
  /// selection. A newline is plain text — it stays in the field, ends a menu
  /// filter token, and goes out with the prompt. The caret lands just after
  /// it.
  void _insertNewline() {
    final value = widget.controller.value;
    final text = value.text;
    final selection = value.selection;
    final nextText =
        '${text.substring(0, selection.start)}\n${text.substring(selection.end)}';
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: selection.start + 1),
    );
  }

  /// The arrow keys move the menu selection (the TUI parity) and nothing
  /// else: they are handled here, before the app's text shortcuts can move
  /// the field's cursor — a cursor move would re-run [_syncMenu] and jump
  /// the selection back to the top row. Esc clears the field (the menu open:
  /// that clears the filter and closes it). With the menu closed, nothing
  /// typed, and a turn Active, Esc cancels the turn instead (issue #163);
  /// otherwise it keeps clearing the field. Tab toggles the session's mode
  /// (`build`/`plan`) and Ctrl+T cycles the current model's variant (the
  /// TUI's `agent.cycle` / `variant.cycle`), without inserting anything in
  /// the field.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.enter) {
        // The TUI's convention (issue #200): the field is multiline, so the
        // bare Enter the framework would turn into a newline is claimed here
        // instead — Enter sends the prompt (the menu open: it runs the
        // selected row), and Shift+Enter inserts a newline rather than
        // sending. The newline is plain text: it stays in the field and goes
        // out with the prompt (a failed send keeps it, like any other text).
        if (HardwareKeyboard.instance.isShiftPressed) {
          _insertNewline();
        } else {
          _onSubmitted();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        if (_menuOpen) {
          // The menu open: Esc clears the field (closing the menu); the
          // framework's default does the rest, as before.
          widget.controller.clear();
        } else if (widget.turnActive && widget.controller.text.trim().isEmpty) {
          // The menu closed, nothing typed, a turn Active: Esc cancels the
          // turn (issue #163) — the same call the banner's Stop control
          // runs. The event is consumed (handled): it must not also reach the
          // field's default clear, and the field is already empty, so the
          // next keystrokes type normally.
          widget.onStopTurn();
          return KeyEventResult.handled;
        } else {
          widget.controller.clear();
        }
      }
      if (_menuOpen) {
        if (key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.arrowUp) {
          if (_matches.isNotEmpty && _selected >= 0) {
            if (key == LogicalKeyboardKey.arrowDown) {
              setState(() {
                _selected = _selected + 1 < _matches.length
                    ? _selected + 1
                    : _selected;
              });
            } else {
              setState(
                () => _selected = _selected - 1 >= 0 ? _selected - 1 : 0,
              );
            }
            _showMenuRow(_selected);
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      if (key == LogicalKeyboardKey.backspace) {
        // The menu closed: a committed mention deletes as one unit.
        if (_deleteMentionBackward()) return KeyEventResult.handled;
      } else if (key == LogicalKeyboardKey.delete) {
        if (_deleteMentionForward()) return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.tab) {
        widget.onToggleMode();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyT &&
          HardwareKeyboard.instance.isControlPressed) {
        widget.onCycleVariant();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyV &&
          HardwareKeyboard.instance.isControlPressed) {
        // The image wins over the default text paste: handled here (the read
        // is async, the insertion lands when it resolves); with no image the
        // screen pastes the clipboard's text exactly as the default would.
        widget.onPasteFromClipboard();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// The longest committed mention (issue #58) the [text] carries at
  /// [caret] — ending at it (Backspace) or starting from it (Delete) — or
  /// `null`.
  String? _atomicMention(String text, int caret, {required bool forward}) {
    String? best;
    for (final mention in widget.mentions) {
      if (best != null && mention.length <= best.length) continue;
      final match = forward
          ? caret + mention.length <= text.length &&
                text.substring(caret, caret + mention.length) == mention
          : caret >= mention.length &&
                text.substring(caret - mention.length, caret) == mention;
      if (match) best = mention;
    }
    return best;
  }

  /// Backspace (the menu closed) at the end of a committed mention deletes
  /// it whole — the mention is atomic (issue #58); `handled` only then.
  bool _deleteMentionBackward() {
    final value = widget.controller.value;
    if (!value.selection.isCollapsed) return false;
    final text = value.text;
    final caret = value.selection.baseOffset;
    final mention = _atomicMention(text, caret, forward: false);
    if (mention == null) return false;
    widget.controller.value = TextEditingValue(
      text: text.substring(0, caret - mention.length) + text.substring(caret),
      selection: TextSelection.collapsed(offset: caret - mention.length),
    );
    return true;
  }

  /// Delete (the menu closed) right before a committed mention removes it
  /// forward (issue #58); `handled` only then.
  bool _deleteMentionForward() {
    final value = widget.controller.value;
    if (!value.selection.isCollapsed) return false;
    final text = value.text;
    final caret = value.selection.baseOffset;
    final mention = _atomicMention(text, caret, forward: true);
    if (mention == null) return false;
    final end = caret + mention.length;
    widget.controller.value = TextEditingValue(
      text: text.substring(0, caret) + text.substring(end),
      selection: TextSelection.collapsed(offset: caret),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final menu = _active;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (menu != null)
          // The card flexes: on a short screen (the keyboard up) it takes
          // only the height the prompt bar was given, and the list scrolls
          // inside it (the rows keep their uniform height, so the keyboard
          // scroll math still holds).
          Flexible(
            // A row tap is not a tap outside the field (issue #140): the
            // field keeps its focus and the soft keyboard stays up.
            child: TextFieldTapRegion(
              child: Container(
                key: const ValueKey('structured-command-menu-card'),
                margin: const EdgeInsets.fromLTRB(
                  2 * mockupPadding,
                  mockupSpacing,
                  2 * mockupPadding,
                  0,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: scheme.outlineVariant),
                  boxShadow: const [
                    BoxShadow(
                      color: Color.fromRGBO(0, 0, 0, 0.16),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  // The rows run edge to edge (the selection highlight is full
                  // width); the clip keeps them inside the card's rounded
                  // corners.
                  borderRadius: BorderRadius.circular(8),
                  child: _matches.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          child: Text(menu.emptyLabel),
                        )
                      : ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 280),
                          child: ListView.builder(
                            key: const ValueKey('structured-command-menu'),
                            controller: _menuScroll,
                            shrinkWrap: true,
                            itemCount: _matches.length,
                            itemBuilder: (context, index) {
                              final row = _matches[index];
                              final selected = index == _selected;
                              return Material(
                                color: selected
                                    ? scheme.secondaryContainer
                                    : Colors.transparent,
                                child: InkWell(
                                  // A row is not a focus target (issue #140):
                                  // the keyboard drives the selection through
                                  // the field, so a tap must not move the
                                  // primary focus off the field.
                                  canRequestFocus: false,
                                  key: ValueKey(
                                    'structured-command-row-${row.name}',
                                  ),
                                  onTap: () => _activate(row),
                                  child: Padding(
                                    // The text keeps its inset now that the row
                                    // (and its highlight) is full width.
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 8,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              row.label,
                                              style: TextStyle(
                                                fontWeight: selected
                                                    ? FontWeight.bold
                                                    : FontWeight.w600,
                                              ),
                                            ),
                                            if (row.hint != null)
                                              Text(
                                                ' ${row.hint}',
                                                style: TextStyle(
                                                  color: scheme.outline,
                                                  fontSize: 13,
                                                ),
                                              ),
                                            const Spacer(),
                                            if (row.badge != null)
                                              Text(
                                                row.badge!,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                ),
                                              ),
                                          ],
                                        ),
                                        // The subtitle line is always kept so every
                                        // row has the same height: the keyboard
                                        // scroll math relies on it.
                                        Text(
                                          row.subtitle ?? '',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: scheme.outline,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                ),
              ),
            ),
          ),
        Padding(
          key: const ValueKey('structured-prompt'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Focus(
            onKeyEvent: _onKeyEvent,
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('structured-prompt-input'),
                    controller: widget.controller,
                    focusNode: _fieldFocus,
                    enabled: true,
                    autocorrect: false,
                    // Multiline (issue #200): the field grows from one line up
                    // to five, then scrolls internally for longer text. Enter
                    // sends and Shift+Enter inserts a newline (handled in
                    // [_onKeyEvent]). The IME action the soft keyboard
                    // presents switches by platform (issue #203): `send` on
                    // mobile, where the toolbar's send button submits the
                    // prompt (firing `onSubmitted`), and `done` on desktop,
                    // where the hardware Enter / Shift+Enter handling is
                    // unchanged.
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: _textInputAction,
                    decoration: InputDecoration(
                      hintText: widget.l10n.t(AppStringKey.promptHint),
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _onSubmitted(),
                  ),
                ),
                const SizedBox(width: 8),
                // The Stop control (issue #199): the prompt bar's action, in
                // the Send button's old position, and the single Stop
                // affordance — the header's Stop is gone. Always visible so
                // the layout is stable across the turn's state: enabled on an
                // Active turn the service can cancel (its press runs the same
                // bridge-native cancel Escape and `/stop` run); while the
                // cancel POST is in flight it shows a busy state and ignores
                // further presses (one request per turn); otherwise visible
                // but disabled (the turn is not Active, or the service has no
                // interrupt route — offering it there would only 502).
                StopControl(
                  l10n: widget.l10n,
                  enabled: widget.turnActive && widget.canCancel,
                  busy: widget.stopBusy,
                  onStop: widget.onStopTurn,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
