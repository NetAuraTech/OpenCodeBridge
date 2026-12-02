// The structured view's message → plain-text derivation (issue #198): the
// content a message row copies to the system clipboard, markup-free. It used
// to live inline in the (now decomposed) structured view; it is its own
// module because BOTH the live-state notifier (the row's copy button) and the
// row widget (the rendered body's copy source) need it, and it depends only on
// the pure models + the tool-card content derivation, never on the view.

import '../sessions/model/message.dart';
import 'tool_card_content.dart';

/// The message's full text as plain text (issue #198): the content the
/// structured view renders for the row, in display order — the reasoning
/// text (dimmed, above the body), the body, and each tool card's content
/// (header, input, patch, question lines, error) — with the markdown markup
/// stripped from the bodies. One tap of a message row's copy button puts
/// exactly this on the system clipboard: the whole message without selecting
/// it by hand, and without any `**` or backtick markup surviving the copy.
///
/// `''` when the row carries no content (the idle marker, a user message
/// without text): its row shows no copy button at all, so this is only
/// called for rows that do.
String messagePlainText(SessionMessage message) {
  final sections = <String>[];
  if (message.reasoning != null) {
    sections.add(_stripMarkdown(message.reasoning!));
  }
  if (message.text != null) {
    sections.add(_stripMarkdown(message.text!));
  }
  for (final tool in message.tools) {
    sections.add(_toolCardPlainText(tool));
  }
  return sections.join('\n');
}

/// The tool card's plain text, line for line in the order the card renders
/// them (issue #198): the header, then the patch's path and the patch itself
/// (or the question's lines with their answers, or the input's one-line
/// summary / raw input), then the error. The lines come from the one
/// derivation ([ToolCardContent], issue #265): the card renders the same
/// values, so the copy and the card cannot drift.
String _toolCardPlainText(ToolCall tool) {
  final content = ToolCardContent.derive(tool);
  final lines = <String>[content.header];
  final patch = content.patch;
  if (patch != null) {
    final path = content.patchPath;
    if (path != null && path.isNotEmpty) {
      lines.add(path);
    }
    lines.add(patch);
  } else {
    final questions = content.questions;
    if (questions != null) {
      for (final q in questions) {
        lines.add(q.question);
        final answers = q.answers;
        lines.add(
          answers == null || answers.isEmpty ? '—' : answers.join(', '),
        );
      }
    } else {
      final text = content.bodyText;
      if (text.isNotEmpty) lines.add(text);
    }
  }
  final error = content.error;
  if (error != null) {
    lines.add(error);
  }
  return lines.join('\n');
}

/// The rendered plain text of a markdown body (issue #198): the text the
/// `MarkdownBody` shows — the code spans and emphasis without their markers,
/// the links reduced to their labels, everything else as written — so the
/// copy carries what the user sees, not the source. The walk is line-aware
/// in the constructs it strips: headings (`# …`), block quotes (`> …`), and
/// list bullets (`-` / `*` / `+` / `1.`) are block constructs the body
/// renders without their markers, and are stripped per line; the inline
/// constructs (code spans, `**` / `*` / `_` emphasis, `~~`, links) are
/// stripped wherever they sit. A ` ``` ` code block's fence and language
/// tag are dropped and its body kept as literal text (no inline parsing
/// inside it).
String _stripMarkdown(String data) {
  final lines = data.split('\n');
  final out = StringBuffer();
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    if (line.trimLeft().startsWith('```')) {
      // A code block: skip the fence, keep the body literal, skip the close.
      i++;
      while (i < lines.length && !lines[i].trimLeft().startsWith('```')) {
        if (out.isNotEmpty) out.writeln();
        out.write(lines[i]);
        i++;
      }
      i++; // the closing fence (or the end)
      continue;
    }
    var rest = line;
    // The block constructs, in the order the body renders them without
    // their markers: a heading, else a block quote, else a list bullet.
    if (rest.startsWith('#')) {
      rest = rest.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
    } else if (rest.startsWith('>')) {
      rest = rest.replaceFirst(RegExp(r'^>\s?'), '');
    } else if (rest.startsWith('- ') ||
        rest.startsWith('* ') ||
        rest.startsWith('+ ')) {
      rest = rest.substring(2);
    } else {
      final bullet = _orderedBullet(rest);
      if (bullet != null) {
        rest = rest.substring(bullet);
      }
    }
    if (out.isNotEmpty) out.writeln();
    out.write(_stripMarkdownInline(rest));
    i++;
  }
  return out.toString();
}

/// The ordered-list bullet (`1.`, `2)`, …) at the start of [line], with its
/// width, or `null` when the line is not an ordered list item.
int? _orderedBullet(String line) {
  final match = RegExp(r'^(\d{1,9})([.)])\s+').firstMatch(line);
  return match?.end;
}

/// The inline constructs of [data], stripped: a code span's content kept
/// literal (its backticks dropped, no inline parsing inside it), the
/// emphasis markers dropped (the inner text kept), a link's label kept (its
/// target dropped). A marker with no matching close is literal text (the
/// body shows it as such too).
String _stripMarkdownInline(String data) {
  final out = StringBuffer();
  _collectMarkdownText(data, out);
  return out.toString();
}

/// Writes the rendered text of [data] to [out], walking the source
/// character by character: a plain run is written as-is, an inline
/// construct recurses on its inner text and skips its markers.
void _collectMarkdownText(String data, StringBuffer out) {
  var i = 0;
  while (i < data.length) {
    final ch = data[i];
    if (ch == '`') {
      final run = _markdownRun(data, i, '`', 1, 1);
      if (run == null) {
        out.write(ch);
        i++;
        continue;
      }
      // A code span renders its content literally: no inline parsing in.
      out.write(data.substring(run.start, run.end));
      i = run.skip;
      continue;
    }
    if (ch == '*' || ch == '_') {
      final marker = ch;
      var advanced = false;
      if (marker == '*' || _boundary(data, i, before: true)) {
        for (var count = 3; count >= 1; count--) {
          final run = _markdownRun(data, i, marker, count, count);
          if (run == null) continue;
          _collectMarkdownText(data.substring(run.start, run.end), out);
          i = run.skip;
          advanced = true;
          break;
        }
      }
      if (advanced) continue;
      out.write(ch);
      i++;
      continue;
    }
    if (ch == '~' && i + 1 < data.length && data[i + 1] == '~') {
      final run = _markdownRun(data, i, '~', 2, 2);
      if (run != null) {
        _collectMarkdownText(data.substring(run.start, run.end), out);
        i = run.skip;
        continue;
      }
      out.write(ch);
      i++;
      continue;
    }
    if (ch == '[') {
      final link = _markdownLink(data, i);
      if (link != null) {
        _collectMarkdownText(link.label, out);
        i = link.skip;
        continue;
      }
      out.write(ch);
      i++;
      continue;
    }
    var j = i + 1;
    while (j < data.length) {
      final c = data[j];
      if (c == '`' ||
          c == '*' ||
          c == '[' ||
          (c == '~' && j + 1 < data.length && data[j + 1] == '~') ||
          (c == '_' && _boundary(data, j, before: true))) {
        break;
      }
      j++;
    }
    out.write(data.substring(i, j));
    i = j;
  }
}

/// Whether the `_` at [i] sits at a word boundary on [before], the rule the
/// body applies before treating a run of `_` as emphasis (a `_` inside a
/// word is a literal, e.g. `snake_case`).
bool _boundary(String data, int i, {required bool before}) {
  if (before) {
    if (i == 0) return true;
    final left = data[i - 1];
    return left == ' ' || left == '\n' || _punctuation(left);
  }
  if (i >= data.length) return true;
  final right = data[i];
  return right == ' ' || right == '\n' || _punctuation(right);
}

/// Whether [ch] is neither an ASCII letter nor a digit.
bool _punctuation(String ch) => !ch.codeUnits.every(
  (u) => (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122),
);

/// The run of [marker] of exactly [count] that opens at [i], and its
/// closing run: the closing run must itself be exactly [count] (not part of
/// a longer run), and a `_` one must sit at a word boundary on its right.
/// `null` when there is no matching closing run.
({int start, int end, int skip})? _markdownRun(
  String data,
  int i,
  String marker,
  int count,
  int closeCount,
) {
  var j = i;
  var run = 0;
  while (j < data.length && data[j] == marker) {
    run++;
    j++;
  }
  if (run != count) return null;
  if (marker == '_' && !_boundary(data, i, before: true)) return null;
  var searchFrom = j;
  while (true) {
    final k = data.indexOf(marker * count, searchFrom);
    if (k < 0) return null;
    final before = k > 0 ? data[k - 1] : ' ';
    final after = k + closeCount < data.length ? data[k + closeCount] : ' ';
    if (before == marker || after == marker) {
      searchFrom = k + 1;
      continue;
    }
    if (marker == '_' && !_boundary(data, k + count, before: false)) {
      searchFrom = k + 1;
      continue;
    }
    return (start: j, end: k, skip: k + count);
  }
}

/// The link `[label](target)` opening at [i] (the `[`): `null` when the
/// `[` does not open a link (no matching `]` / `(` … `)` pair, or an image
/// link, whose label the body does not render as text either).
({String label, int skip})? _markdownLink(String data, int i) {
  var j = i + 1;
  var depth = 1;
  while (j < data.length && depth > 0) {
    final c = data[j];
    if (c == '[') depth++;
    if (c == ']') depth--;
    j++;
  }
  if (depth != 0) return null;
  // j is past the matching `]`.
  if (j >= data.length || data[j] != '(') return null;
  var k = j + 1;
  depth = 1;
  while (k < data.length && depth > 0) {
    final c = data[k];
    if (c == '(') depth++;
    if (c == ')') depth--;
    k++;
  }
  if (depth != 0) return null;
  // An image link (`![alt](url)`) renders as an image, not as text.
  if (i > 0 && data[i - 1] == '!') return null;
  return (label: data.substring(i + 1, j - 1), skip: k);
}
