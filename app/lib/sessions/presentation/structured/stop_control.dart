// The structured view's the prompt bar's Stop control (issues #160/#163/#165, relocated to the prompt
// bar in #199, reshaped by #919's mockup): the single Stop affordance - a
// square outlined button right of the message field, enabled on an active
// turn the service can cancel, busy while the cancel POST is in flight,
// visible but disabled otherwise.
//
// Extracted from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _StopControl - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); issue #919 then reshaped the control itself (the square
// outlined button).

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

/// The prompt input (endpoint 7), enabled at any time: the field is never
/// disabled and the send button is only busy while a send is in flight.
/// A mid-turn prompt is queued by the service (`delivery: steer`).
///
/// The field is multiline (issue #200): it grows from one line up to a
/// five-line cap and scrolls internally beyond it. The keys take on the
/// TUI's convention: Enter sends the prompt (the menu open: it runs the
/// selected row), and Shift+Enter inserts a newline instead of sending.
/// A newline is plain text: it stays in the field, ends a menu filter token
/// (like a space does), and goes out with the prompt; a failed send keeps it.
///
/// The prompt menus (issue #56): the bar hosts one menu per [menus]
/// definition, and the chrome is shared across triggers. The `/` command
/// menu (issue #46) opens when the input starts with `/`, filtered live as
/// the user types (matching command names and their aliases, exactly like
/// the TUI). Enter runs the selected row; a row that takes an argument
/// (`takesArg`) takes the text typed after the name and keeps the menu open
/// until the argument is typed (the TUI behavior). A token that matches no
/// row stays put on Enter — it is neither run nor sent.
///
/// With no menu open, two keys take on the TUI's mode shortcuts: Tab
/// toggles the session's mode (`build`/`plan`, the TUI's `agent.cycle`)
/// and Ctrl+T cycles the current model's variant (the TUI's
/// `variant.cycle`); both are reported through the screen's handlers.
/// The turn's Stop control (issue #160/#163/#165, relocated to the prompt
/// bar in #199, reshaped by #919's mockup): the single Stop affordance, a
/// **square outlined button** right of the message field. [enabled] keeps it
/// actionable — a turn Active on a service that can cancel; it stays visible
/// but disabled otherwise (a service without the interrupt route would refuse
/// every cancel with a 502, so offering it there would only be a trap).
/// [busy] is set while the cancel POST is in flight: the spinner shows and
/// further presses are ignored, so one turn sends at most one cancel request.
class StopControl extends StatelessWidget {
  const StopControl({
    super.key,
    required this.enabled,
    required this.busy,
    required this.onStop,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final bool enabled;

  final bool busy;

  final Future<bool> Function() onStop;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: l10n.t(AppStringKey.stopTurn),
    child: OutlinedButton(
      key: const ValueKey('structured-stop'),
      // Square (issue #919's mockup): the button hugs its icon — no text
      // padding, a 40x40 footprint, the outlined shape of the scheme.
      style: OutlinedButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: const Size(40, 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: enabled && !busy ? onStop : null,
      child: busy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.stop, size: 18),
    ),
  );
}
