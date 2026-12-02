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
    required this.title,
    this.onNewSession,
    this.onOpenSettings,
    this.onThemeModeChanged,
    this.imageReader,
    this.clock,
    this.exitApp,
    this.osLabel,
  });

  /// The session to view (the bridge's `/api/sessions/{id}` family).
  final String sessionId;

  /// The session's title, shown in the header.
  final String title;

  /// The `/` menu's navigation commands (`/new`, `/sessions`, `/open`,
  /// `/clear`): the route closes and the app runs the flow.
  final FutureOr<void> Function()? onNewSession;

  /// `/settings`: open the app's Settings tab.
  final FutureOr<void> Function()? onOpenSettings;

  /// Re-themes the whole app live after `/themes` persists the choice
  /// (issue #49).
  final VoidCallback? onThemeModeChanged;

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
        title: title,
        onNewSession: onNewSession,
        onOpenSettings: onOpenSettings,
        onClose: () => Navigator.of(context).pop(),
        onThemeModeChanged: onThemeModeChanged,
        imageReader: imageReader,
        clock: clock,
        exitApp: exitApp,
        osLabel: osLabel,
      ),
    );
  }
}
