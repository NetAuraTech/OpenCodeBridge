// The full-screen route's wrapper (issue #130, moved with the structured view
// into the sessions domain's presentation by issue #468): the panel on a
// [Scaffold], closing with a navigator pop — the route the list opens
// today, unchanged until the two-pane layout lands. All the view's behavior
// lives in [StructuredSessionPanel].

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'structured_session_panel.dart';

/// The full-screen route's wrapper (issue #130): the panel on a
/// [Scaffold], closing with a navigator pop — the route the list opens
/// today, unchanged until the two-pane layout lands. All the view's
/// behavior lives in [StructuredSessionPanel].
class StructuredSessionScreen extends StatelessWidget {
  const StructuredSessionScreen({
    super.key,
    required this.sessionId,
    this.onOrb = false,
    required this.title,
    this.onNewSession,
    this.imageReader,
    this.clock,
    this.exitApp,
    this.osLabel,
  });

  /// The session to view (the bridge's `/api/sessions/{id}` family).
  final String sessionId;

  /// True when the viewed session lives on an orb (issue #761): the panel
  /// attributes the user-role rows to the host instead of the human —
  /// see [StructuredSessionPanel.onOrb].
  final bool onOrb;

  /// The session's title, shown in the header.
  final String title;

  /// The `/` menu's navigation commands (`/new`, `/sessions`, `/open`,
  /// `/clear`): the route closes and the app runs the flow.
  final FutureOr<void> Function()? onNewSession;

  /// Reads the clipboard's image on Ctrl+V in the prompt bar (issue #72),
  /// or `null` for the default desktop-Linux reader (`xclip` / `wl-paste`).
  final ClipboardImageReader? imageReader;

  /// The wall-clock for the live turn's ticking duration (issue #122).
  final DateTime Function()? clock;

  /// The `/exit` local command's effect (issue #285); see
  /// [StructuredSessionPanel.exitApp].
  final void Function()? exitApp;

  /// The OS label the `/debug` local command shows (issue #285); see
  /// [StructuredSessionPanel.osLabel].
  final String Function()? osLabel;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: StructuredSessionPanel(
        sessionId: sessionId,
        onOrb: onOrb,
        title: title,
        onNewSession: onNewSession,
        onClose: () => Navigator.of(context).pop(),
        imageReader: imageReader,
        clock: clock,
        exitApp: exitApp,
        osLabel: osLabel,
      ),
    );
  }
}
