// The structured view's markdown rendering in the TUI's own colors (issue
// #423's explicit body/table colors, issue #415's cached style sheet): the
// message bodies and the compaction summary render as the terminal renders
// them.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _TuiMarkdownColors, _TuiSpeedColors and
// _Markdown (one file; the two palettes are file-private) - only the class
// names lost their leading underscore (the host and the extracted siblings
// reference them across files); nothing else changed.

import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:material_ui/material_ui.dart';

/// The markdown colors of the opencode TUI theme (the `markdown` section of
/// its `opencode` theme document, resolved against its light and dark hue
/// palettes): this view renders the same colors as the terminal.
class TuiMarkdownColors {
  const TuiMarkdownColors({
    required this.heading,
    required this.strong,
    required this.em,
    required this.code,
    required this.link,
    required this.listBullet,
    required this.blockQuote,
  });

  static const _light = TuiMarkdownColors(
    heading: Color(0xFFD68C27),
    strong: Color(0xFFD68C27),
    em: Color(0xFFB0851F),
    code: Color(0xFF3D9A57),
    link: Color(0xFF3B7DD8),
    listBullet: Color(0xFF3B7DD8),
    blockQuote: Color(0xFFB0851F),
  );

  static const _dark = TuiMarkdownColors(
    heading: Color(0xFF9D7CD8),
    strong: Color(0xFFF5A742),
    em: Color(0xFFE5C07B),
    code: Color(0xFF7FD88F),
    link: Color(0xFFFAB283),
    listBullet: Color(0xFFFAB283),
    blockQuote: Color(0xFFE5C07B),
  );

  final Color heading;
  final Color strong;
  final Color em;
  final Color code;
  final Color link;
  final Color listBullet;
  final Color blockQuote;

  static TuiMarkdownColors resolve(Brightness brightness) =>
      brightness == Brightness.dark ? _dark : _light;
}

/// The speed chip's colors: the `text.feedback` section of the opencode TUI
/// theme document — `info` (`$hue.cyan.200`) for the prefill throughput and
/// `success` (`$hue.green.200`) for the decode throughput, the same colors
/// the `llama-speed` TUI plugin renders.
class TuiSpeedColors {
  const TuiSpeedColors({required this.prefill, required this.decode});

  static const _light = TuiSpeedColors(
    prefill: Color(0xFF318795),
    decode: Color(0xFF3D9A57),
  );

  static const _dark = TuiSpeedColors(
    prefill: Color(0xFF56B6C2),
    decode: Color(0xFF7FD88F),
  );

  final Color prefill;

  final Color decode;

  /// The color for the active phase (at most one of [prefill] / [decode] is
  /// set at a time); `null` while idle (the chip is not rendered then).
  Color? forPhase(double? prefill, double? decode) => prefill != null
      ? this.prefill
      : decode != null
      ? this.decode
      : null;

  static TuiSpeedColors resolve(Brightness brightness) =>
      brightness == Brightness.dark ? _dark : _light;
}

/// Markdown text: the message bodies and the compaction summary are markdown
/// (headings, bold, lists, code) — the service stores them as written, the
/// TUI renders them as such, and so does this view, in the TUI's own colors
/// ([TuiMarkdownColors]). With no [base] the theme's text styles apply
/// (regular message text); a [base] carries the size of the small panes or
/// the flat gray of the dimmed one (the thinking text, like the terminal's).
class Markdown extends StatefulWidget {
  const Markdown({super.key, required this.data, this.base, this.dim = false});

  final String data;

  /// The base style every markdown style derives from: the font size of the
  /// small panes, the gray of the dimmed pane.
  final TextStyle? base;

  /// True for the thinking text: flat gray, no palette (the terminal shows
  /// the thinking in its muted style too).
  final bool dim;

  @override
  State<Markdown> createState() => MarkdownState();
}

class MarkdownState extends State<Markdown> {
  /// The cached markdown style sheet and the inputs it was built from
  /// (issue #415).
  ///
  /// `MarkdownBody` re-parses the message's markdown into its AST whenever its
  /// `data` **or** its `styleSheet` changes — and `MarkdownStyleSheet` defines
  /// no `operator ==`/`hashCode`, so `flutter_markdown` compares it by
  /// **identity**. The previous build constructed a fresh `MarkdownStyleSheet`
  /// on every build, so the identity changed on every rebuild and the whole
  /// message re-parsed on every rebuild of every visible row — even for
  /// settled, immutable messages. Caching one stable instance per
  /// (palette, base, dim, size) keeps the identity stable across rebuilds, so
  /// a message re-parses only when its text actually changes (the in-flight
  /// message), and a settled message re-parses never again.
  MarkdownStyleSheet? _sheet;
  TuiMarkdownColors? _sheetPalette;
  TextStyle? _sheetBase;
  bool? _sheetDim;
  double? _sheetSize;
  Color? _sheetSurface;
  Color? _sheetBodyColor;

  /// The style sheet for [palette]/[b]/[dim]/[size]/[surface]/[bodyColor],
  /// cached: returns the previous instance unchanged when its inputs did not
  /// (so `MarkdownBody` sees the same identity and does not reparse), building
  /// a fresh one only when any input moved.
  MarkdownStyleSheet _styleSheetFor(
    TuiMarkdownColors palette,
    TextStyle b,
    bool dim,
    double size,
    Color? surface,
    Color? bodyColor,
  ) {
    final current = _sheet;
    if (current != null &&
        identical(palette, _sheetPalette) &&
        b == _sheetBase &&
        dim == _sheetDim &&
        size == _sheetSize &&
        surface == _sheetSurface &&
        bodyColor == _sheetBodyColor) {
      return current;
    }
    final sheet = _buildSheet(palette, b, dim, size, surface, bodyColor);
    _sheet = sheet;
    _sheetPalette = palette;
    _sheetBase = b;
    _sheetDim = dim;
    _sheetSize = size;
    _sheetSurface = surface;
    _sheetBodyColor = bodyColor;
    return sheet;
  }

  /// Builds the TUI-theme markdown style sheet: the one place its content is
  /// derived from the palette, the base style, the dim flag, the body size,
  /// the surface the quote/code boxes paint on, and the body text color.
  MarkdownStyleSheet _buildSheet(
    TuiMarkdownColors palette,
    TextStyle b,
    bool dim,
    double size,
    Color? surface,
    Color? bodyColor,
  ) {
    TextStyle style({
      Color? color,
      double? fontSize,
      FontWeight? fontWeight,
      FontStyle? fontStyle,
      String? fontFamily,
    }) {
      final style = b.copyWith(
        fontSize: fontSize,
        fontWeight: fontWeight,
        fontStyle: fontStyle,
        fontFamily: fontFamily,
      );
      return color == null
          ? style
          : style.copyWith(color: dim ? b.color : color);
    }

    // The quote/code box's surface: the theme's surface (passed in so the
    // cache is a pure function of its inputs, not of the build context),
    // `null` when dimmed (the dimmed pane paints no box).
    final boxColor = dim ? null : surface;
    return MarkdownStyleSheet(
      // The body paragraph (and, via flutter_markdown's aliases, the list
      // items and code-block prelude) carries its color explicitly, and so do
      // the table cells ([tableBody]): material_ui's `Theme` widget installs
      // no `flutter/material` `Theme` in the tree, so `flutter_markdown`'s
      // fallback stylesheet — built from material's `Theme.of` at parse time
      // — resolves to the light `ThemeData.fallback()` in either mode, and a
      // style left colorless would inherit its light `bodyMedium` color
      // (issue #423). The dimmed pane keeps its base color instead.
      p: dim ? b : b.copyWith(color: bodyColor),
      h1: style(
        fontSize: size * 1.3,
        fontWeight: FontWeight.w700,
        color: palette.heading,
      ),
      h2: style(
        fontSize: size * 1.15,
        fontWeight: FontWeight.w700,
        color: palette.heading,
      ),
      h3: style(fontWeight: FontWeight.w600, color: palette.heading),
      h4: style(fontWeight: FontWeight.w600, color: palette.heading),
      h5: style(fontWeight: FontWeight.w600, color: palette.heading),
      h6: style(fontWeight: FontWeight.w600, color: palette.heading),
      em: style(fontStyle: FontStyle.italic, color: palette.em),
      strong: style(fontWeight: FontWeight.bold, color: palette.strong),
      code: style(fontFamily: 'monospace', fontSize: size, color: palette.code),
      a: style(color: palette.link)
          .copyWith(decoration: dim ? b.decoration : TextDecoration.underline),
      listBullet: style(color: palette.listBullet),
      blockquote: style(color: palette.blockQuote),
      // The table cells' text: the theme's body color (the fallback's
      // `tableBody` carries its light `bodyMedium` color — see [p] above).
      tableBody: style(color: bodyColor),
      // The quote's box: the theme's surface, like the code blocks — the
      // markdown default is a fixed light box the light quote color is
      // unreadable on in dark mode.
      blockquoteDecoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(4),
      ),
      codeblockDecoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = TuiMarkdownColors.resolve(theme.brightness);
    final b = widget.base ?? const TextStyle();
    // The body size the paragraph text actually renders in: the base when the
    // pane sets one, else the theme's body size (the markdown fallback
    // stylesheet merges under ours, so the code size must be set explicitly
    // to win over its shrunken default).
    final size = b.fontSize ?? theme.textTheme.bodyMedium?.fontSize ?? 14;
    // The surface the quote/code boxes paint on, part of the cache key so a
    // theme swap (a new surface) rebuilds the sheet rather than reusing a
    // sheet that painted the previous surface.
    final surface = theme.colorScheme.surfaceContainerHighest;
    // The body text color, from the app's actual theme: material_ui's
    // `Theme.of` resolves the real theme, while `flutter_markdown`'s
    // fallback stylesheet reads material's `Theme.of` — which material_ui's
    // `Theme` widget never installs — and so always falls back to the light
    // default (issue #423). Part of the cache key: a theme swap changes it,
    // which rebuilds the sheet and re-parses with the new color.
    final bodyColor = theme.textTheme.bodyMedium?.color;
    return MarkdownBody(
      data: widget.data,
      styleSheet: _styleSheetFor(
        palette,
        b,
        widget.dim,
        size,
        surface,
        bodyColor,
      ),
    );
  }
}
