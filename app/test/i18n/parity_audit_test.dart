import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/ui/locale.dart';

/// The i18n contract audit (issue #788, spec #765): English and French key
/// sets are in parity, and no hard-coded user-facing string remains in the
/// client UI surface.
///
/// Seams: the public [AppLocalizations] lookup for parity (a missing French
/// entry would silently fall back to English, so parity is asserted on the
/// key sets, not on rendered text), and a source scan of the presentation
/// files for literal user-facing strings. The scan scope is the client UI
/// surface only: `lib/**/presentation/`, `lib/core/app/` and `lib/core/ui/`
/// (the bridge half stays plain Dart and never localizes, per ADR-0010;
/// wire/model strings are data, not UI copy). Generated `.g.dart` files and
/// the locale tables themselves are excluded.
void main() {
  group('EN/FR key parity (issue #788)', () {
    test('every AppStringKey has both an English and a French entry', () {
      final all = AppStringKey.values.toSet();
      expect(
        AppLocalizations.englishKeys,
        all,
        reason: 'English must cover every key',
      );
      expect(
        AppLocalizations.frenchKeys,
        all,
        reason: 'French must cover every key (no silent English fallback)',
      );
    });

    test('every key renders non-empty in both locales', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      for (final key in AppStringKey.values) {
        expect(en.t(key), isNotEmpty, reason: 'English ${key.name}');
        expect(fr.t(key), isNotEmpty, reason: 'French ${key.name}');
      }
    });

    test('French entries differ from English where translation exists', () {
      // Spot-check the shell keys: a French table that merely duplicated
      // English would pass the set check but not be a translation.
      final fr = AppLocalizations(AppLocale.french);
      expect(fr.t(AppStringKey.settings), 'Paramètres');
      expect(fr.t(AppStringKey.language), 'Langue');
      expect(fr.t(AppStringKey.close), 'Fermer');
    });
  });

  group('no hard-coded user-facing strings (issue #788)', () {
    Directory libDir() {
      for (final c in ['lib', '../lib', '../../lib']) {
        final d = Directory(c);
        if (d.existsSync()) return d;
      }
      fail('app/lib source tree not found');
    }

    // Files whose space-containing literals are not UI copy:
    // - slash_commands.dart: the English base catalog + French map, both
    //   served through catalogFor(locale) (tested in slash_commands_test).
    // - tool_card_content.dart: tool-input field names (`offset`, `limit`,
    //   `in`) derived from data, not sentences.
    // - live_session_prompt.dart: `[Image ...]` tokens sent to the model.
    // - orb_detail_sheet.dart: the 'no bridge' error sentinel (only its
    //   statusCode is rendered, via a localized key).
    // - settings_tab.dart: the 'OpenCodeBridge v...' proper-noun version.
    // - orb_card.dart: the '[orb] stage: ' entrypoint log-line prefix
    //   (protocol data matched against process output, not UI copy).
    // - bridge_launcher.dart: launcher diagnostics (exception messages
    //   surfaced through the localized bridge-down surface, not UI copy).
    final allowedFiles = {
      'sessions/presentation/structured/slash_commands.dart',
      'sessions/presentation/structured/tool_card_content.dart',
      'sessions/presentation/structured/live_session_prompt.dart',
      'orbs/presentation/orb_detail_sheet.dart',
      'settings/presentation/settings_tab.dart',
      'orbs/presentation/orb_card.dart',
      'core/app/bridge_launcher.dart',
    };

    bool inScope(String rel) {
      if (rel.endsWith('.g.dart')) return false;
      if (rel == 'core/ui/locale.dart') return false;
      return rel.contains('/presentation/') ||
          rel.startsWith('core/app/') ||
          rel.startsWith('core/ui/');
    }

    test('presentation and core UI files contain no space-bearing literals '
        'outside the locale tables', () {
      final dir = libDir();
      final offenders = <String>[];
      final literal = RegExp(r"""(['"])((?:\\.|(?!\1).)*)\1""");
      for (final e in dir.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final rel = e.path
            .substring(dir.path.length)
            .replaceFirst(RegExp(r'^[\\/]+'), '')
            .replaceAll('\\', '/');
        if (!inScope(rel) || allowedFiles.contains(rel)) continue;
        final lines = e.readAsStringSync().split('\n');
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trim();
          if (line.startsWith('//')) continue;
          for (final m in literal.allMatches(lines[i])) {
            final value = m.group(2)!;
            // Interpolated templates are assembled from localized/data
            // values, not hard-coded copy; punctuation-only separators and
            // regex patterns (backslash escapes) are not prose either, and
            // leading/trailing-space literals are string fragments.
            if (!value.contains(' ') ||
                value.contains('://') ||
                value.contains(r'$') ||
                value.contains(r'\') ||
                value.contains(RegExp(r'[{}\()]')) ||
                value != value.trim() ||
                !value.contains(RegExp(r'[A-Za-z]'))) {
              continue;
            }
            offenders.add('$rel:${i + 1}: $value');
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'Hard-coded user-facing strings must go through AppLocalizations '
            '(see #784-#787):\n${offenders.join('\n')}',
      );
    });
  });
}
