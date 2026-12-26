/// The docker domain's HTTP surface (v1.0.0 domain-based rearchitecture,
/// ticket #455, ADR-0010): the routes, request handlers, and path definitions
/// of the docker endpoints (issue #21 and its compose follow-on) live
/// together in the domain's own HTTP module — the route and what it serves
/// live together. The composition root (the bridge's start wiring) splices
/// this table into the dispatch order; the order is pinned by the route
/// shape test and is unchanged by the move.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../docker/model/compose_project.dart';
import '../../../docker/model/container.dart';
import '../../core/http/router.dart';
import '../../core/opencode/opencode_service.dart';
import '../../core/http/event_connection.dart';
import '../../sessions/sessions_repository_contract.dart';
import '../docker_repository.dart';
import '../docker_repository_contract.dart';

/// The container list (issue #21); the per-container action and logs
/// endpoints hang off it by name.
const String dockerContainersPath = '/api/docker/containers';

/// The compose project list (issue #21 follow-on): the docker-compose files
/// found in the repos opencode lists, with their creatable services. The
/// per-project action hangs off it by the project's address.
const String dockerComposePath = '/api/docker/compose';

/// The docker domain's route table (v1.0.0, ticket #455): the container
/// list, the compose list, the compose project's volumes/networks, the
/// container's log stream, the container action, and the compose action,
/// in dispatch order. Built over the domain's
/// live components — the [DockerRepositoryContract] (the narrow contract the
/// composition root wires the concrete into, `null` when this machine has no
/// docker CLI) and the sessions backend's project list the compose scan walks
/// (the [SessionsRepositoryContract] the composition root wires the concrete
/// into) — so a wiring change is visible to a running bridge without
/// re-building the table.
RouteTable dockerRouteTable(
  DockerRepositoryContract? docker,
  SessionsRepositoryContract? sessions,
  Duration dockerLogKeepAlive,
) => RouteTable([
  RouteEntry.fixed(
    'GET',
    dockerContainersPath,
    (request) => _listDockerContainers(request, docker),
  ),
  RouteEntry.fixed(
    'GET',
    dockerComposePath,
    (request) => _listComposeProjects(request, sessions, docker),
  ),
  // The container's log stream (`/api/docker/containers/{name}/logs`).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _dockerLogsIn(uri),
    handler: (request, params) {
      final (name, follow) = params! as (String, bool);
      return _handleDockerLogs(
        request,
        name,
        follow,
        docker,
        dockerLogKeepAlive,
      );
    },
  ),
  // The container's metrics snapshot
  // (`/api/docker/containers/{name}/stats`, issue #768).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _dockerStatsIn(uri.path),
    handler: (request, params) =>
        _handleDockerStats(request, params as String, docker),
  ),
  // The container's inspect snapshot
  // (`/api/docker/containers/{name}/inspect`, issue #769).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _dockerInspectIn(uri.path),
    handler: (request, params) =>
        _handleDockerInspect(request, params as String, docker),
  ),
  // The container action (`/api/docker/containers/{name}/action`).
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _dockerActionIn(uri.path),
    handler: (request, params) =>
        _handleDockerAction(request, params as String, docker),
  ),
  // The compose project's volumes and networks
  // (`/api/docker/compose/{dir}/resources`, issue #772).
  RouteEntry(
    methods: {'GET'},
    match: (uri) => _composeResourcesIn(uri.path),
    handler: (request, params) =>
        _handleComposeResources(request, params as String, docker),
  ),
  // The compose action (`/api/docker/compose/{dir}/action`).
  RouteEntry(
    methods: {'POST'},
    match: (uri) => _composeActionIn(uri.path),
    handler: (request, params) =>
        _handleComposeAction(request, params as String, docker),
  ),
]);

/// The container list (issue #21): name, image, state, uptime per
/// container.
Future<void> _listDockerContainers(
  HttpRequest request,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  try {
    final rows = await docker.list();
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final c in rows) c.toJson()]));
  } on DockerNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The container's on-request metrics snapshot (issue #768): CPU, memory, and
/// network from `docker stats --no-stream`, with unknown metrics as explicit
/// JSON nulls. An unknown container is a 404; a daemon failure is a 502.
Future<void> _handleDockerStats(
  HttpRequest request,
  String name,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  try {
    final stats = await docker.stats(name);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(stats.toJson()));
  } on DockerNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The container's on-request, read-only inspect snapshot (issue #769):
/// ports, volumes, networks, environment, and command from `docker inspect`.
/// An unknown container is a 404; a daemon failure is a 502.
Future<void> _handleDockerInspect(
  HttpRequest request,
  String name,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  try {
    final inspect = await docker.inspect(name);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(inspect.toJson()));
  } on DockerNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The container action (issue #21): the body is
/// `{"action": "start"|"stop"|"restart"}`; anything else is a 400. An
/// unknown container is a 404; a daemon failure is a 502.
Future<void> _handleDockerAction(
  HttpRequest request,
  String name,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  DockerAction? action;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    final value = decoded is Map<String, Object?> ? decoded['action'] : null;
    action = DockerAction.fromWire(value); // throws on an unknown value
  } catch (_) {
    action = null; // A non-JSON body or unknown action is invalid.
  }
  if (action == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  try {
    switch (action) {
      case DockerAction.start:
        await docker.start(name);
      case DockerAction.stop:
        await docker.stop(name);
      case DockerAction.restart:
        await docker.restart(name);
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'name': name}));
  } on DockerNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The compose project list (issue #21 follow-on): the docker-compose files
/// found in the repos opencode lists (the project list's canonical
/// directories), each with its creatable services and their live state.
/// Without docker the endpoint reports `docker_unavailable`; without an
/// opencode service (no projects to scan) it is an empty list. A compose
/// file that cannot be read is a 502.
Future<void> _listComposeProjects(
  HttpRequest request,
  SessionsRepositoryContract? sessions,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  try {
    var projects = const <ComposeProject>[];
    if (sessions != null) {
      final projectList = await sessions.service.projects();
      final dirs = [for (final p in projectList) p.canonical];
      projects = await docker.composeProjects(dirs);
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode([for (final p in projects) p.toJson()]));
  } on ComposeNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  } on OpencodeServiceError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'opencode_unreachable'}));
  }
  await response.close();
}

/// The compose project's volumes and networks (issue #772), read-only:
/// `docker volume ls` / `docker network ls` scoped to the project by its
/// `com.docker.compose.project` label. A directory with no compose file
/// is a 404; a docker failure is a 502.
Future<void> _handleComposeResources(
  HttpRequest request,
  String dir,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  try {
    final resources = await docker.composeResources(dir);
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode(resources.toJson()));
  } on ComposeNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The compose project action (issue #21 follow-on): the body is
/// `{"action": "up"|"stop"|"down"|"recreate"|"pull"|"prune",
/// "service": "name"?}`; a `service` targets one service, its absence
/// the whole project. `prune` is project-scoped only (volumes/networks
/// belong to the project, not a service), so a `service` is ignored for
/// it. Anything but those actions is a 400; a directory with no compose
/// file is a 404; a docker failure is a 502.
Future<void> _handleComposeAction(
  HttpRequest request,
  String dir,
  DockerRepositoryContract? docker,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  ComposeAction? action;
  String? service;
  try {
    final raw = await utf8.decodeStream(request);
    final decoded = jsonDecode(raw);
    final map = decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
    action = ComposeAction.fromWire(
      map['action'],
    ); // throws on an unknown value
    final serviceValue = map['service'];
    service = serviceValue is String && serviceValue.isNotEmpty
        ? serviceValue
        : null;
  } catch (_) {
    action = null; // A non-JSON body or unknown action is invalid.
  }
  if (action == null) {
    response.statusCode = HttpStatus.badRequest;
    response.write(jsonEncode({'error': 'invalid_body'}));
    await response.close();
    return;
  }
  final services = service == null ? null : [service];
  try {
    switch (action) {
      case ComposeAction.up:
        await docker.composeUp(dir, services: services);
      case ComposeAction.stop:
        await docker.composeStop(dir, services: services);
      case ComposeAction.down:
        await docker.composeDown(dir, services: services);
      case ComposeAction.recreate:
        await docker.composeRecreate(dir, services: services);
      case ComposeAction.pull:
        await docker.composePull(dir, services: services);
      case ComposeAction.prune:
        await docker.composePrune(dir);
    }
    response.statusCode = HttpStatus.ok;
    response.write(jsonEncode({'path': dir, 'service': ?service}));
  } on ComposeNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
  }
  await response.close();
}

/// The compose resources path's directory: the percent-encoded project
/// directory so it rides the path as a single segment; `Uri.path` keeps
/// percent-escapes, so the extracted id is decoded back to the directory.
String? _composeResourcesIn(String path) {
  const prefix = '/api/docker/compose/';
  const suffix = '/resources';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  // An empty id (`.../compose/resources`) is not a resources path.
  if (path.length < prefix.length + suffix.length) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  // A raw `/` would mean the id is not the percent-encoded directory.
  if (id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The compose action path's directory: the percent-encoded project
/// directory so it rides the path as a single segment; `Uri.path` keeps
/// percent-escapes, so the extracted id is decoded back to the directory.
String? _composeActionIn(String path) {
  const prefix = '/api/docker/compose/';
  const suffix = '/action';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  // An empty id (`.../compose/action`) is not a compose action path.
  if (path.length < prefix.length + suffix.length) return null;
  final id = path.substring(prefix.length, path.length - suffix.length);
  // A raw `/` would mean the id is not the percent-encoded directory.
  if (id.contains('/')) return null;
  return Uri.decodeComponent(id);
}

/// The container's log stream (issue #21): the `docker logs` output as an
/// SSE stream, one log line per `data:` frame; `?follow=1` keeps the
/// stream open on the container's new output. The keyword filtering is the
/// app's (the bridge never filters). An unknown container is a 404; a
/// daemon failure is a 502.
Future<void> _handleDockerLogs(
  HttpRequest request,
  String name,
  bool follow,
  DockerRepositoryContract? docker,
  Duration keepAlive,
) async {
  final response = request.response;
  if (docker == null) {
    _dockerUnavailable(response);
    return;
  }
  DockerLogStream stream;
  try {
    stream = await docker.logs(name, follow: follow);
  } on DockerNotFoundError {
    response.statusCode = HttpStatus.notFound;
    response.write(jsonEncode({'error': 'not_found'}));
    await response.close();
    return;
  } on DockerUnavailableError {
    response.statusCode = HttpStatus.badGateway;
    response.write(jsonEncode({'error': 'docker_unreachable'}));
    await response.close();
    return;
  }
  // The SSE response setup (UTF-8 content-type, headers, the `: connected`
  // flush) is the shared writer's: a container with no output yet would
  // otherwise hold the response open without a single byte.
  final conn = HttpEventConnection(response, keepAliveInterval: keepAlive);
  // One log line per `data:` frame; the shared writer's keep-alive is what
  // completes [conn.done] when the client disconnects (a silent container
  // would otherwise hold the CLI child with no write left to fail).
  stream.lines.listen(
    (line) => conn.write(line),
    onDone: () => conn.close(),
    onError: (_) => conn.close(),
  );
  // The CLI child lives for this connection: it is killed when the client
  // disconnects or the log ends.
  unawaited(conn.done.then((_) => stream.close()));
}

/// The single container name in an action path, or `null` when [path] is
/// not `api/docker/containers/{name}/action` (exactly one segment, so it
/// falls through to the 404).
String? _dockerActionIn(String path) {
  const prefix = '/api/docker/containers/';
  const suffix = '/action';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  // An empty name (`.../containers/action`) is not a container path.
  if (path.length < prefix.length + suffix.length) return null;
  final name = path.substring(prefix.length, path.length - suffix.length);
  if (name.contains('/')) return null;
  return Uri.decodeComponent(name);
}

/// The single container name in a stats path
/// (`/api/docker/containers/{name}/stats`), or `null` when [path] is not that
/// shape.
String? _dockerStatsIn(String path) {
  const prefix = '/api/docker/containers/';
  const suffix = '/stats';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  if (path.length < prefix.length + suffix.length) return null;
  final name = path.substring(prefix.length, path.length - suffix.length);
  if (name.contains('/')) return null;
  return Uri.decodeComponent(name);
}

/// The single container name in an inspect path
/// (`/api/docker/containers/{name}/inspect`), or `null` when [path] is not
/// that shape.
String? _dockerInspectIn(String path) {
  const prefix = '/api/docker/containers/';
  const suffix = '/inspect';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  if (path.length < prefix.length + suffix.length) return null;
  final name = path.substring(prefix.length, path.length - suffix.length);
  if (name.contains('/')) return null;
  return Uri.decodeComponent(name);
}

/// The (container name, follow) of a logs path, or `null` when [uri] is
/// not `api/docker/containers/{name}/logs` (exactly one segment, so it
/// falls through to the 404).
(String, bool)? _dockerLogsIn(Uri uri) {
  final path = uri.path;
  const prefix = '/api/docker/containers/';
  const suffix = '/logs';
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  // An empty name (`.../containers/logs`) is not a container path.
  if (path.length < prefix.length + suffix.length) return null;
  final name = path.substring(prefix.length, path.length - suffix.length);
  if (name.contains('/')) return null;
  return (Uri.decodeComponent(name), uri.queryParameters['follow'] == '1');
}

/// No docker CLI on this host (issue #21).
void _dockerUnavailable(HttpResponse response) {
  response.statusCode = HttpStatus.serviceUnavailable;
  response.write(jsonEncode({'error': 'docker_unavailable'}));
  response.close();
}
