// In-view find bar (issue #767): the Ctrl+F search field rendered between
// the AppBar and the message list. It searches only the loaded window (the
// panel owns the matching, via `in_view_find.dart`) and navigates to the
// current match; it never fetches.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

/// The in-view find bar: query field, match count, next/previous/close.
class FindBar extends StatelessWidget {
  const FindBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.countLabel,
    required this.onChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String countLabel;
  final ValueChanged<String> onChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;
  final AppLocalizations l10n;

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.enter) {
        if (HardwareKeyboard.instance.isShiftPressed) {
          onPrevious();
        } else {
          onNext();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        onClose();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Focus(
        onKeyEvent: _onKeyEvent,
        child: Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('structured-find-input'),
                controller: controller,
                focusNode: focusNode,
                autocorrect: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: l10n.t(AppStringKey.findInLoaded),
                  border: OutlineInputBorder(),
                ),
                onChanged: onChanged,
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              key: const ValueKey('structured-find-count'),
              child: Text(countLabel),
            ),
            IconButton(
              key: const ValueKey('structured-find-previous'),
              icon: const Icon(Icons.keyboard_arrow_up),
              tooltip: l10n.t(AppStringKey.previousMatch),
              onPressed: onPrevious,
            ),
            IconButton(
              key: const ValueKey('structured-find-next'),
              icon: const Icon(Icons.keyboard_arrow_down),
              tooltip: l10n.t(AppStringKey.nextMatch),
              onPressed: onNext,
            ),
            IconButton(
              key: const ValueKey('structured-find-close'),
              icon: const Icon(Icons.close),
              tooltip: l10n.t(AppStringKey.closeFind),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}
