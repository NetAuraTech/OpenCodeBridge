import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/ui/locale.dart';

void main() {
  group('AppLocale (issue #784)', () {
    test('parses the stored codes and falls back to English', () {
      expect(AppLocale.parse('en'), AppLocale.english);
      expect(AppLocale.parse('fr'), AppLocale.french);
      expect(AppLocale.parse(null), AppLocale.english);
      expect(AppLocale.parse('de'), AppLocale.english);
      expect(AppLocale.parse(''), AppLocale.english);
    });

    test('codes round-trip through parse', () {
      for (final locale in AppLocale.values) {
        expect(AppLocale.parse(locale.code), locale);
      }
      expect(AppLocale.english.code, 'en');
      expect(AppLocale.french.code, 'fr');
    });
  });

  group('localized lookup (issue #784)', () {
    test('English is the default and French translates the shell keys', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      expect(en.t(AppStringKey.settings), 'Settings');
      expect(fr.t(AppStringKey.settings), 'Paramètres');
      expect(fr.t(AppStringKey.theme), 'Thème');
      expect(fr.t(AppStringKey.language), 'Langue');
      expect(fr.t(AppStringKey.notifications), 'Notifications');
      expect(fr.t(AppStringKey.close), 'Fermer');
      expect(fr.t(AppStringKey.light), 'Clair');
      expect(fr.t(AppStringKey.dark), 'Sombre');
      expect(fr.t(AppStringKey.system), 'Système');
      expect(fr.t(AppStringKey.english), 'Anglais');
      expect(fr.t(AppStringKey.french), 'Français');
      expect(
        fr.t(AppStringKey.noBridgeConfigured),
        'Aucun pont configuré. Définissez l’URL du tunnel dans Paramètres.',
      );
    });

    test('unknown keys fall back to English, never blank', () {
      // A key with no French entry still answers in English.
      expect(AppLocalizations(AppLocale.french).t(AppStringKey.orbs), 'Orbs');
      expect(
        AppLocalizations(AppLocale.french).t(AppStringKey.docker),
        'Docker',
      );
    });
  });

  group('localized formatting (issue #784)', () {
    test('dates and times follow the chosen locale', () {
      final when = DateTime(2026, 12, 26, 14, 5, 9);
      expect(
        AppLocalizations(AppLocale.english).formatDate(when),
        '2026-12-26',
      );
      expect(AppLocalizations(AppLocale.french).formatDate(when), '26/12/2026');
      expect(AppLocalizations(AppLocale.english).formatTime(when), '14:05');
      expect(AppLocalizations(AppLocale.french).formatTime(when), '14:05');
      expect(
        AppLocalizations(AppLocale.english).formatDateTime(when),
        '2026-12-26 14:05',
      );
      expect(
        AppLocalizations(AppLocale.french).formatDateTime(when),
        '26/12/2026 14:05',
      );
    });

    test('numbers use locale grouping and decimal separators', () {
      expect(AppLocalizations(AppLocale.english).formatNumber(1234), '1,234');
      expect(
        AppLocalizations(AppLocale.french).formatNumber(1234),
        '1\u202f234',
      );
      expect(
        AppLocalizations(AppLocale.english).formatNumber(1234.5),
        '1,234.5',
      );
      expect(
        AppLocalizations(AppLocale.french).formatNumber(1234.5),
        '1\u202f234,5',
      );
      expect(AppLocalizations(AppLocale.english).formatNumber(-42), '-42');
      expect(AppLocalizations(AppLocale.french).formatNumber(0), '0');
    });
  });
}
