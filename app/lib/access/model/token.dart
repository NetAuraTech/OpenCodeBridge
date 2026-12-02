/// The persisted Cloudflare Access login for one tunnel host (issue #23):
/// the dynamically registered client and the opaque token pair, so a
/// restart within the grant session does not force a re-login.
class AccessLoginRecord {
  const AccessLoginRecord({
    required this.clientId,
    required this.accessToken,
    required this.refreshToken,
    required this.accessTokenExpiresAt,
  });

  /// The client id from the dynamic registration (RFC 8707).
  final String clientId;

  final String accessToken;

  /// `null` when the token endpoint did not grant one (then the login ends
  /// with the access token's expiry, not the grant session's).
  final String? refreshToken;

  final DateTime accessTokenExpiresAt;

  Map<String, Object?> toJson() => {
    'version': 1,
    'clientId': clientId,
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'accessTokenExpiresAt': accessTokenExpiresAt.millisecondsSinceEpoch,
  };

  static AccessLoginRecord? fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    if (raw['version'] != 1) return null;
    final clientId = raw['clientId'];
    final accessToken = raw['accessToken'];
    final expiresAt = raw['accessTokenExpiresAt'];
    if (clientId is! String || accessToken is! String) return null;
    if (expiresAt is! int) return null;
    final refreshToken = raw['refreshToken'];
    return AccessLoginRecord(
      clientId: clientId,
      accessToken: accessToken,
      refreshToken: refreshToken is String ? refreshToken : null,
      accessTokenExpiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt),
    );
  }
}
