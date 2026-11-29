/// The Cloudflare Access application's OAuth metadata (issue #23, step 1:
/// RFC 8414/9728 discovery at `/.well-known/oauth-authorization-server`
/// on the tunnel hostname). The Access application is the authorization
/// server; the app is a plain OAuth client.
class AccessMetadata {
  const AccessMetadata({
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.registrationEndpoint,
  });

  /// Where the user's browser is sent for the IdP login.
  final Uri authorizationEndpoint;

  /// Where the code exchange and the silent token refresh are posted.
  final Uri tokenEndpoint;

  /// Dynamic client registration (RFC 8707); `null` when the Access
  /// application does not offer it (the login flow cannot proceed).
  final Uri? registrationEndpoint;
}

/// One opaque token pair issued by the Access token endpoint (issue #23,
/// step 4): the short-lived access token (sent as `Authorization: Bearer`)
/// plus the refresh token that stays valid until the grant session ends.
class AccessTokens {
  const AccessTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresIn,
    required this.acquiredAt,
  });

  /// The opaque token for `Authorization: Bearer <token>`.
  final String accessToken;

  /// The refresh token; silent refresh is impossible without it (then the
  /// login ends with the access token's expiry, not the grant session's).
  final String? refreshToken;

  /// The access token's lifetime as the token endpoint declared it.
  final Duration expiresIn;

  /// When this pair was received.
  final DateTime acquiredAt;

  /// When the access token stops being valid.
  DateTime get expiresAt => acquiredAt.add(expiresIn);

  /// Whether [now] is past the expiry, or within [skew] of it (refresh
  /// early so an in-flight expiry cannot cut a request).
  bool isExpired(DateTime now, {Duration skew = const Duration(seconds: 30)}) =>
      !now.isBefore(expiresAt.subtract(skew));
}

/// A rejection from the Access token/registration endpoints, carrying the
/// OAuth `error` code (RFC 6749 §30; `invalid_grant` covers an ended grant
/// session).
class OAuthError implements Exception {
  const OAuthError(this.code, [this.description]);

  /// The RFC 6749 `error` value, or `http_<status>` when the endpoint
  /// answered without one.
  final String code;

  /// The endpoint's `error_description`, when given.
  final String? description;

  /// The grant session ended: the refresh token is dead, re-login is the
  /// only way back.
  bool get grantEnded =>
      code == 'invalid_grant' ||
      code == 'invalid_client' ||
      code == 'unauthorized_client';

  @override
  String toString() =>
      'OAuthError($code${description == null ? '' : ': $description'})';
}
