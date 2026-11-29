/// The filesystem domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #455, ADR-0010): the routes, request handlers, and path definitions
/// of the "New project" file-picker (issue #54) live together in the domain's
/// own HTTP module — the route and what it serves live together. The
/// composition root (the bridge's start wiring) splices this table into the
/// dispatch order; the order is pinned by the route shape test and is
/// unchanged by the move.
library;

import 'dart:convert';
import 'dart:io';

import '../../core/http/router.dart';
import '../fs_service.dart';

/// The "New project" file-picker's drives (issue #54): the host's real
/// filesystem mounts, the picker's top level.
const String fsDrivesPath = '/api/fs/drives';

/// The "New project" file-picker's directory listing (issue #54): the
/// subdirectories of the `path` query parameter, one level at a time.
const String fsDirectoriesPath = '/api/fs/directories';

/// The filesystem domain's route table (v1.0.0, ticket #455): the three
/// "New project" file-picker routes, in dispatch order (the drives read, then
/// the directory-listing read, then the "New folder" create). Built over the
/// domain's live [FsService] seam, so a wiring change is visible to a running
/// bridge without re-building the table.
RouteTable fsRouteTable(FsService fs) => RouteTable([
  RouteEntry.fixed('GET', fsDrivesPath, (request) => _fsDrives(request, fs)),
  RouteEntry.fixed(
    'GET',
    fsDirectoriesPath,
    (request) => _fsDirectories(request, fs),
  ),
  RouteEntry.fixed(
    'POST',
    fsDirectoriesPath,
    (request) => _fsCreateDirectory(request, fs),
  ),
]);

/// The "New project" file-picker's drives (issue #54): the host's real
/// filesystem mounts, a JSON list of absolute paths, sorted.
Future<void> _fsDrives(HttpRequest request, FsService fs) async {
  final response = request.response;
  try {
    final drives = await fs.drives();
    await _jsonOk(response, jsonEncode(drives));
  } on FsError catch (e) {
    _fsError(response, e);
  }
}

/// The "New project" file-picker's directory listing (issue #54): the
/// subdirectories of the `path` query parameter (directories only), a JSON
/// list of absolute paths, sorted. A missing or non-absolute `path` is a
/// 400 `invalid_path`.
Future<void> _fsDirectories(HttpRequest request, FsService fs) async {
  final response = request.response;
  final path = request.uri.queryParameters['path'];
  if (path == null || !isAbsolutePath(path)) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_path'}));
    await response.close();
    return;
  }
  try {
    final subdirectories = await fs.subdirectories(path);
    await _jsonOk(response, jsonEncode(subdirectories));
  } on FsError catch (e) {
    _fsError(response, e);
  }
}

/// The "New project" file-picker's directory creation (issue #54's
/// "New folder"): the body's `path` is created as an empty directory and
/// the response is a 201. A missing or non-absolute `path` is a 400
/// `invalid_path`; a missing parent is a 404 `not_found`; an existing
/// entry is a 409 `already_exists`.
Future<void> _fsCreateDirectory(HttpRequest request, FsService fs) async {
  final response = request.response;
  String? path;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      final p = decoded['path'];
      path = p is String && isAbsolutePath(p) ? p : null;
    }
  } catch (_) {
    path = null; // A non-JSON body is an invalid path.
  }
  if (path == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_path'}));
    await response.close();
    return;
  }
  try {
    await fs.createDirectory(path);
    response.statusCode = HttpStatus.created;
    await response.close();
  } on FsError catch (e) {
    _fsError(response, e);
  }
}

/// Maps an [FsError] to the bridge contract: [FsErrorKind.badPath] is a
/// 400 `invalid_path`, [FsErrorKind.notFound] is a 404 `not_found`,
/// [FsErrorKind.permissionDenied] is a 403 `permission_denied`, and
/// [FsErrorKind.alreadyExists] is a 409 `already_exists`.
void _fsError(HttpResponse response, FsError e) {
  final (status, code) = switch (e.kind) {
    FsErrorKind.badPath => (HttpStatus.badRequest, 'invalid_path'),
    FsErrorKind.notFound => (HttpStatus.notFound, 'not_found'),
    FsErrorKind.permissionDenied => (HttpStatus.forbidden, 'permission_denied'),
    FsErrorKind.alreadyExists => (HttpStatus.conflict, 'already_exists'),
  };
  response.statusCode = status;
  response.write(jsonEncode({'error': code}));
  response.close();
}

Future<void> _jsonOk(HttpResponse response, String json) async {
  response.statusCode = HttpStatus.ok;
  response.write(json);
  await response.close();
}
