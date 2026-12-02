import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'model/token.dart';

/// Persists the Access login records, one per tunnel host, in
/// [SharedPreferences] (the same store as the rest of the client settings).
class AccessTokenStore {
  AccessTokenStore(this._prefs);

  static const String _keyPrefix = 'access.login.';

  final SharedPreferences _prefs;

  /// Loads the store from the platform [SharedPreferences].
  static Future<AccessTokenStore> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AccessTokenStore(prefs);
  }

  /// The login for [tunnelHost], or `null` when this host is not logged in.
  AccessLoginRecord? recordFor(String tunnelHost) {
    final raw = _prefs.getString(_keyFor(tunnelHost));
    if (raw == null) return null;
    return AccessLoginRecord.fromJson(jsonDecode(raw));
  }

  void save(String tunnelHost, AccessLoginRecord record) =>
      _prefs.setString(_keyFor(tunnelHost), jsonEncode(record.toJson()));

  void delete(String tunnelHost) => _prefs.remove(_keyFor(tunnelHost));

  static String _keyFor(String tunnelHost) => '$_keyPrefix$tunnelHost';
}
