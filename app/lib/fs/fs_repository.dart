import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';

/// The app-side data layer of the bridge's filesystem endpoints (issue #54's
/// "New project" file-picker): the host's drives, the subdirectories of a
/// directory one level at a time, and a "New folder" creation. Like every
/// other bridge endpoint it works in both modes — loopback in server mode,
/// the tunnel in client mode (issue #23: every request carries
/// `Authorization: Bearer` from [auth] — see [bridgeRequest]).
///
/// The plain data layer behind the [fsProvider] (ADR-0011): it knows how to
/// talk to the bridge, nothing about how it is provided or how long it lives.
class FsRepository {
  FsRepository(this._base, {this._auth});

  /// The bridge's base URI, e.g. `http://127.0.0.1:48201/`.
  final Uri _base;

  /// The Access login's header provider (issue #23); `null` in server mode.
  final AuthHeaderProvider? _auth;

  /// The host's drives (the picker's top level), a sorted list of absolute
  /// paths.
  Future<List<String>> drives() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/fs/drives'),
        auth: _auth,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw FsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final list = decoded is List ? decoded : const <Object?>[];
      return [for (final item in list) item as String];
    } on FsRepositoryError {
      rethrow;
    } catch (error) {
      throw FsRepositoryError(0, '$error');
    }
  }

  /// The subdirectories of [path] (directories only, no files), a sorted list
  /// of absolute paths.
  Future<List<String>> subdirectories(String path) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(
          path: 'api/fs/directories',
          queryParameters: {'path': path},
        ),
        auth: _auth,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw FsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final list = decoded is List ? decoded : const <Object?>[];
      return [for (final item in list) item as String];
    } on FsRepositoryError {
      rethrow;
    } catch (error) {
      throw FsRepositoryError(0, '$error');
    }
  }

  /// Creates [path] as an empty directory on the bridge host (the picker's
  /// "New folder").
  Future<void> createDirectory(String path) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/fs/directories'),
        body: jsonEncode({'path': path}),
        contentType: ContentType.json,
        auth: _auth,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.created) {
        throw FsRepositoryError(response.statusCode, body);
      }
    } on FsRepositoryError {
      rethrow;
    } catch (error) {
      throw FsRepositoryError(0, '$error');
    }
  }
}

/// A failure of a bridge filesystem endpoint, carrying the bridge's status
/// (0 when the bridge could not be reached at all).
class FsRepositoryError implements Exception {
  const FsRepositoryError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'FsRepositoryError($statusCode: $message)';
}
