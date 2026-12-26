/// The app's locale infrastructure (issue #784, spec #765): the EN/FR
/// choice persisted in Settings (like the theme), a localized string lookup,
/// and locale-aware date/time/number formatting. English is the fallback:
/// an unknown or missing stored value, and any key without a French entry,
/// answers in English — never blank.
///
/// Client-half only (ADR-0011): the bridge stays plain Dart and never
/// localizes. Presentation migration beyond the shell and main screens
/// belongs to #785–#787; this module is the seam they build on.
enum AppLocale {
  english('en', 'English'),
  french('fr', 'Français');

  const AppLocale(this.code, this.label);

  /// The stored code (`app.locale`).
  final String code;

  /// The choice's own name, shown in Settings in either locale.
  final String label;

  /// Parses a stored code; `null`, blank, or unknown values fall back to
  /// English (tolerant read, never a throw).
  static AppLocale parse(String? value) {
    for (final locale in AppLocale.values) {
      if (locale.code == value) return locale;
    }
    return AppLocale.english;
  }
}

/// The strings the shell and main screens render (issue #784). Later
/// tickets add their domains' keys here; a key with no French entry falls
/// back to English through [AppLocalizations.t].
enum AppStringKey {
  sessions,
  orbs,
  docker,
  settings,
  notifications,
  close,
  theme,
  light,
  dark,
  system,
  followOs,
  language,
  english,
  french,
  hostConnection,
  localBridge,
  afkAgent,
  tunnel,
  about,
  noBridgeConfigured,
}

const Map<AppStringKey, String> _english = {
  AppStringKey.sessions: 'Sessions',
  AppStringKey.orbs: 'Orbs',
  AppStringKey.docker: 'Docker',
  AppStringKey.settings: 'Settings',
  AppStringKey.notifications: 'Notifications',
  AppStringKey.close: 'Close',
  AppStringKey.theme: 'Theme',
  AppStringKey.light: 'Light',
  AppStringKey.dark: 'Dark',
  AppStringKey.system: 'System',
  AppStringKey.followOs: 'Follow the OS',
  AppStringKey.language: 'Language',
  AppStringKey.english: 'English',
  AppStringKey.french: 'French',
  AppStringKey.hostConnection: 'Host connection',
  AppStringKey.localBridge: 'Local bridge',
  AppStringKey.afkAgent: 'AFK agent',
  AppStringKey.tunnel: 'Tunnel',
  AppStringKey.about: 'About',
  AppStringKey.noBridgeConfigured:
      'No bridge configured. Set the tunnel URL in Settings.',
};

const Map<AppStringKey, String> _french = {
  AppStringKey.sessions: 'Sessions',
  AppStringKey.orbs: 'Orbs',
  AppStringKey.docker: 'Docker',
  AppStringKey.settings: 'Paramètres',
  AppStringKey.notifications: 'Notifications',
  AppStringKey.close: 'Fermer',
  AppStringKey.theme: 'Thème',
  AppStringKey.light: 'Clair',
  AppStringKey.dark: 'Sombre',
  AppStringKey.system: 'Système',
  AppStringKey.followOs: 'Suivre le système',
  AppStringKey.language: 'Langue',
  AppStringKey.english: 'Anglais',
  AppStringKey.french: 'Français',
  AppStringKey.hostConnection: 'Connexion à l’hôte',
  AppStringKey.localBridge: 'Pont local',
  AppStringKey.afkAgent: 'Agent AFK',
  AppStringKey.tunnel: 'Tunnel',
  AppStringKey.about: 'À propos',
  AppStringKey.noBridgeConfigured:
      'Aucun pont configuré. Définissez l’URL du tunnel dans Paramètres.',
};

/// Localized lookup and formatting for one [AppLocale].
class AppLocalizations {
  const AppLocalizations(this.locale);

  final AppLocale locale;

  /// The string for [key] in [locale], falling back to English when the
  /// locale has no entry (English itself is the complete table).
  String t(AppStringKey key) => locale == AppLocale.french
      ? (_french[key] ?? _english[key]!)
      : _english[key]!;

  String _pad(int value) => value.toString().padLeft(2, '0');

  /// `2026-12-26` in English, `26/12/2026` in French.
  String formatDate(DateTime when) => locale == AppLocale.french
      ? '${_pad(when.day)}/${_pad(when.month)}/${when.year}'
      : '${when.year}-${_pad(when.month)}-${_pad(when.day)}';

  /// 24-hour `14:05` in both locales (no AM/PM in either).
  String formatTime(DateTime when) => '${_pad(when.hour)}:${_pad(when.minute)}';

  String formatDateTime(DateTime when) =>
      '${formatDate(when)} ${formatTime(when)}';

  /// Groups thousands with `,` / decimal `.` in English and with a narrow
  /// no-break space / decimal `,` in French. Integers stay integers.
  String formatNumber(num value) {
    final separator = locale == AppLocale.french ? '\u202f' : ',';
    final decimal = locale == AppLocale.french ? ',' : '.';
    final sign = value < 0 ? '-' : '';
    final absolute = value.abs();
    final integerPart = absolute.truncate().toString();
    final buffer = StringBuffer();
    for (var i = 0; i < integerPart.length; i++) {
      if (i > 0 && (integerPart.length - i) % 3 == 0) buffer.write(separator);
      buffer.write(integerPart[i]);
    }
    if (absolute != absolute.truncate()) {
      buffer.write(decimal);
      // Keep the fractional digits the caller supplied (no rounding beyond
      // the printed representation).
      final fraction = absolute.toString().split('.').last;
      buffer.write(fraction);
    }
    return '$sign$buffer';
  }
}
