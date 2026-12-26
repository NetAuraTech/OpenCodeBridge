import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/docker/model/compose_project.dart';
import 'package:opencodebridge/docker/model/compose_resources.dart';
import 'package:opencodebridge/docker/model/container.dart';
import 'package:opencodebridge/docker/model/inspect.dart';
import 'package:opencodebridge/docker/model/stats.dart';
import 'package:opencodebridge/core/net/sse.dart';

/// The app-side data layer of the bridge's docker endpoints (issue #21). The
/// app talks only to the bridge (ADR-0001): in server mode that is
/// loopback, in client mode the same API behind the tunnel.
///
/// The plain data layer behind the [dockerProvider] (ADR-0011): it knows how
/// to talk to the bridge, nothing about how it is provided or how long it
/// lives. The Docker tab's presentation reads it through the provider.
class DockerRepository {
  DockerRepository(this._base);

  /// The bridge's base URI, e.g. `http://127.0.0.1:48201/`.
  final Uri _base;

  /// The base URI the repository points at. Exposed so the docker tab can
  /// build (and re-point) its own event stream when the base moves.
  Uri get base => _base;

  /// Every container on the host: name, image, state, uptime (issue #21).
  Future<List<DockerContainer>> list() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/docker/containers'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final list = decoded is List ? decoded : const <Object?>[];
      return [for (final item in list) DockerContainer.fromJson(item)];
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// The compose projects among the repos opencode lists (issue #21 follow-
  /// on): the docker-compose files found, each with its creatable services and
  /// their live state.
  Future<List<ComposeProject>> compose() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/docker/compose'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final list = decoded is List ? decoded : const <Object?>[];
      return [for (final item in list) ComposeProject.fromJson(item)];
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// The volumes and networks belonging to the compose project [id]
  /// (its URL-encoded directory) (issue #772). Read-only: the bridge
  /// lists them scoped to the project by its docker label.
  Future<ComposeResources> composeResources(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/docker/compose/$id/resources'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
      return ComposeResources.fromJson(jsonDecode(body));
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// Take the [action] on the compose project [id] (its URL-encoded
  /// directory), or on one of its services when [service] is given (issue #21
  /// follow-on). The bridge blocks until the `docker compose` command
  /// completes.
  Future<void> composeAction(
    String id,
    ComposeAction action, {
    String? service,
  }) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/docker/compose/$id/action'),
        body: jsonEncode({'action': action.wire, 'service': ?service}),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// Take the [action] on the container named [name] (issue #21). The
  /// bridge blocks until the docker CLI's command completes.
  Future<void> action(String name, DockerAction action) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(
          path: 'api/docker/containers/${Uri.encodeComponent(name)}/action',
        ),
        body: jsonEncode({'action': action.wire}),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// One on-request CPU/memory/network snapshot for the container named
  /// [name] (issue #768). The bridge takes a single `docker stats --no-stream`
  /// snapshot; missing metrics decode as explicit unknowns (`null`).
  Future<DockerStats> stats(String name) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(
          path: 'api/docker/containers/${Uri.encodeComponent(name)}/stats',
        ),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
      return DockerStats.fromJson(jsonDecode(body));
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// One on-request, read-only inspect snapshot for the container named
  /// [name] (issue #769): ports, volumes, networks, environment, and
  /// command from the bridge's `docker inspect`.
  Future<DockerInspect> inspect(String name) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(
          path: 'api/docker/containers/${Uri.encodeComponent(name)}/inspect',
        ),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw DockerRepositoryError(response.statusCode, body);
      }
      return DockerInspect.fromJson(jsonDecode(body));
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }

  /// The container's log lines, one per event, from the bridge's SSE log
  /// stream (issue #21). With [follow] the stream stays open on the
  /// container's new output; keyword filtering is this repository's caller's
  /// job (the bridge never filters). The stream errors with a
  /// [DockerRepositoryError] when the bridge rejects the request (unknown
  /// container, docker unreachable) or the bridge goes away mid-stream.
  Stream<String> logs(String name, {bool follow = true}) async* {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(
          path: 'api/docker/containers/${Uri.encodeComponent(name)}/logs',
          query: follow ? 'follow=1' : null,
        ),
      );
      if (response.statusCode != HttpStatus.ok) {
        final body = await response.transform(const Utf8Decoder()).join();
        throw DockerRepositoryError(response.statusCode, body);
      }
      await for (final line in sseDataLines(
        response.transform(const Utf8Decoder()),
      )) {
        yield line;
      }
    } on DockerRepositoryError {
      rethrow;
    } catch (error) {
      throw DockerRepositoryError(0, '$error');
    }
  }
}

/// A failure of a bridge docker endpoint, carrying the bridge's status
/// (0 when the bridge could not be reached at all).
class DockerRepositoryError implements Exception {
  const DockerRepositoryError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'DockerRepositoryError($statusCode: $message)';
}
