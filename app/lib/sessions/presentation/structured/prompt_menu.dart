import 'dart:async';
import 'dart:typed_data';

/// How a menu trigger anchors to the field's text.
enum MenuAnchoring {
  /// The menu opens only when the field's text starts with the trigger
  /// (the TUI's `/` trigger). The filter token is the text after the
  /// trigger up to the first space.
  anchored,

  /// The menu opens while the caret is inside a token that starts with the
  /// trigger, wherever the token appears in the text (the TUI's `@`
  /// trigger). The filter token is the text between the trigger and the
  /// caret.
  inline,
}

/// One prompt menu (issue #56): the [trigger] character that opens it,
/// [anchoring] how the trigger binds to the field's text, [rows] the rows
/// for a filter token (the bar re-asks on every keystroke and cursor move,
/// keeping the previous rows on screen until new ones land), and
/// [emptyLabel] the line the chrome shows when [rows] yields none.
///
/// The prompt bar hosts one menu per definition, and the chrome — the
/// popup, the live filtering as the token changes, the keyboard selection
/// with the top row re-selected on a re-typed token, the scroll that
/// follows it, Escape to dismiss — is shared across triggers; a trigger
/// differs only in its character, how it anchors, and the rows it
/// provides.
class PromptMenuDefinition {
  const PromptMenuDefinition({
    required this.trigger,
    required this.anchoring,
    required this.rows,
    required this.emptyLabel,
  });

  /// The trigger character (one character).
  final String trigger;

  /// How the trigger anchors to the field's text.
  final MenuAnchoring anchoring;

  /// The rows for a filter token; may resolve asynchronously (the `@` menu
  /// re-queries the service's file search per token).
  final FutureOr<List<PromptMenuRow>> Function(String token) rows;

  /// The line the menu chrome shows when the rows yield none.
  final String emptyLabel;
}

/// One row in a prompt menu, whichever trigger's rows produced it. The menu
/// chrome renders and activates every row the same way; a trigger decides
/// what its rows look like and what activating them does.
class PromptMenuRow {
  const PromptMenuRow({
    required this.name,
    required this.label,
    this.subtitle,
    this.hint,
    this.badge,
    this.insertion,
    this.takesArg = false,
    required this.onActivate,
  });

  /// A stable per-row identity (the menu's row key is built from it).
  final String name;

  /// The row's main line (e.g. `/models`).
  final String label;

  /// The row's secondary line (the TUI subtitle); `null` leaves the line
  /// empty (the rows keep a uniform height).
  final String? subtitle;

  /// The argument hint appended to the main line (e.g. `<title>`); `null`
  /// hides it.
  final String? hint;

  /// The trailing badge (e.g. `custom`); `null` hides it.
  final String? badge;

  /// The text the bar inserts in place of the trigger's token when the row
  /// activates (the `@` menu's mentions, issue #58): the surrounding text
  /// stays, the cursor lands right after it. `null` rows clear the field
  /// instead (the `/` menu's commands).
  final String? insertion;

  /// Whether the row takes an argument typed after it: the bar holds the
  /// activation until the argument is typed (the TUI behavior).
  final bool takesArg;

  /// Runs the row with its typed argument (trimmed); the bar has already
  /// cleared the field.
  final void Function(String argument) onActivate;
}

/// One mention committed to the prompt by the `@` menu (issue #58): its
/// text as typed in the field, and what it refers to — a skill id or a file
/// path relative to the session's working directory. Held in the prompt bar
/// until the field is cleared (a send, Esc, or a `/` command), and resolved
/// into a `files` entry (a file) or a `skills` entry (a skill) on send.
class PromptMention {
  const PromptMention({
    required this.text,
    required this.isSkill,
    required this.target,
  });

  /// The mention's text in the field (`@<id>` / `@<path>`).
  final String text;

  /// Whether the mention is a skill (rather than a file).
  final bool isSkill;

  /// The skill id, or the file path relative to the working directory.
  final String target;
}

/// One image committed to the prompt by a Ctrl+V paste (issue #72): the
/// number that renders as the field's atomic `[Image N]` token, and the
/// bytes + mime it refers to (sent as a `files` data-URI attachment, name
/// `clipboard`). Held until the prompt is cleared (a send, Esc, or a `/`
/// command).
class PromptPendingImage {
  const PromptPendingImage({
    required this.label,
    required this.bytes,
    required this.mime,
  });

  /// The image-part number (the `N` of the `[Image N]` token).
  final int label;

  /// The image's raw bytes.
  final Uint8List bytes;

  /// The image's mime type (e.g. `image/png`).
  final String mime;
}
