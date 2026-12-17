import 'dart:io';

/// Performs one HTTP request against the bridge.
///
/// The client half's requests carry no `Authorization` header: the Access
/// auth stack that fed one was removed with the Managed-OAuth cleanup
/// (#659, ADR-0014's pivot) — issue #707 deleted the dead provider param and
/// the 401-refresh-and-retry branch that went with it.
///
/// The caller owns [client] (and closes it after the response is consumed).
Future<HttpClientResponse> bridgeRequest(
  HttpClient client,
  String method,
  Uri uri, {
  String? body,
  ContentType? contentType,
}) async {
  final request = await client.openUrl(method, uri);
  if (contentType != null) request.headers.contentType = contentType;
  if (body != null) request.write(body);
  return request.close();
}
