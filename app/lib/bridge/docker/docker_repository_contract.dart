/// The docker domain's repository contract (v1.0.0 domain-based
/// rearchitecture, ticket #455, ADR-0010): the narrow type sibling domains
/// depend on instead of the implementation, so the inter-domain dependency
/// graph is acyclic and each domain is testable in isolation. The
/// composition root wires the concrete — today's only implementation,
/// [DockerRepository] (the host docker CLI) — and any future data source is a
/// new implementation of this type, invisible to the consumers.
///
/// The contract is the container-level data access: the list and the
/// name-addressed actions, the log stream, and the compose project list and
/// actions.
///
/// It is also the canonical home of the docker CLI's run/spawn seams
/// ([DockerRunner] / [DockerSpawner] over [DockerProcess] /
/// [DockerCliResult]) and of the two daemon-failure exceptions that cross
/// domain boundaries — [DockerUnavailableError] and [DockerNotFoundError]
/// (ticket #463, the P8b DAG audit): the orb domain shells out to the docker
/// CLI on its own (its containers and image builds) and reports the daemon
/// being down through these types, and the sessions domain's move-to-orb
/// catches [DockerUnavailableError] when the host has no docker. They are
/// contract material — the type plus its meaning, not the shell-out that
/// produces it — so a sibling imports this file, never the
/// [DockerRepository] implementation, to use them; [DockerRepository]
/// re-exports them from here.
library;

import '../../docker/model/compose_project.dart';
import '../../docker/model/compose_resources.dart';
import '../../docker/model/container.dart';
import '../../docker/model/inspect.dart';
import '../../docker/model/stats.dart';

/// The result of one short docker CLI invocation (the list and the
/// start/stop/restart actions).
class DockerCliResult {
  const DockerCliResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

/// Runs one docker CLI argv and waits for it to exit (the short commands).
/// [workingDirectory] is the child's working directory (the `docker compose`
/// commands need it to resolve their compose file); `null` inherits the
/// bridge's, as the plain `docker` commands do.
typedef DockerRunner = Future<DockerCliResult> Function(
  List<String> argv, {
  String? workingDirectory,
});

/// One spawned docker CLI child (the streaming commands: `docker logs`,
/// `docker events`).
class DockerProcess {
  const DockerProcess({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    required this.kill,
  });

  /// The child's stdout, UTF-8 decoded, split into lines.
  final Stream<String> stdout;

  /// The child's stderr, UTF-8 decoded, split into lines.
  final Stream<String> stderr;

  /// Completes with the child's exit code once it exits.
  final Future<int> exitCode;

  /// Terminates the child (best-effort).
  final Future<void> Function() kill;
}

/// Spawns one docker CLI argv as a child (the streaming commands).
/// [workingDirectory] is the child's working directory; `null` inherits the
/// bridge's (the streaming commands never set one).
typedef DockerSpawner = Future<DockerProcess> Function(
  List<String> argv, {
  String? workingDirectory,
});

/// The container does not exist on the host (the docker CLI's `No such
/// container` / `No such object`).
class DockerNotFoundError implements Exception {
  const DockerNotFoundError(this.name);

  final String name;

  @override
  String toString() => 'DockerNotFoundError($name)';
}

/// Docker cannot be reached: the daemon is down, or the docker CLI failed
/// some other way.
class DockerUnavailableError implements Exception {
  const DockerUnavailableError(this.detail);

  final String detail;

  @override
  String toString() => 'DockerUnavailableError($detail)';
}

/// No docker-compose file in the project directory, so the compose project is
/// unknown (a compose action addressed a directory that has no compose file).
class ComposeNotFoundError implements Exception {
  const ComposeNotFoundError(this.detail);

  final String detail;

  @override
  String toString() => 'ComposeNotFoundError($detail)';
}

/// The container's live log stream (issue #21), one CLI child.
class DockerLogStream {
  /// The spawned CLI child the stream reads (built by [DockerRepository],
  /// which owns the spawn).
  DockerLogStream(this.process);

  final DockerProcess process;

  /// The log lines, one per event, in order.
  Stream<String> get lines => process.stdout;

  /// The CLI child's exit code (the stream ends when it completes).
  Future<int> get exitCode => process.exitCode;

  /// Terminates the CLI child (the bridge calls it when the request's client
  /// disconnects).
  Future<void> close() => process.kill();
}

/// The docker domain's repository contract (v1.0.0, ticket #455, ADR-0010):
/// the type sibling domains depend on, not the [DockerRepository]
/// implementation. Implemented by [DockerRepository] (the host docker CLI);
/// the composition root injects the concrete.
abstract interface class DockerRepositoryContract {
  /// Every container on the host (issue #21): name, image, state, uptime, in
  /// the docker CLI's order (newest first).
  Future<List<DockerContainer>> list();

  /// Start the container named [name] (issue #21).
  Future<void> start(String name);

  /// Stop the container named [name] (issue #21).
  Future<void> stop(String name);

  /// Restart the container named [name] (issue #21).
  Future<void> restart(String name);

  /// One on-request CPU/memory/network snapshot for the container named
  /// [name] (issue #768), from `docker stats --no-stream`. Missing metrics are
  /// `null` in the result; an unknown container surfaces as
  /// [DockerNotFoundError] and a daemon failure as [DockerUnavailableError].
  Future<DockerStats> stats(String name);

  /// One on-request, read-only inspect snapshot for the container named
  /// [name] (issue #769), from `docker inspect`: ports, volumes, networks,
  /// environment, and command. An unknown container surfaces as
  /// [DockerNotFoundError] and a daemon failure as [DockerUnavailableError].
  Future<DockerInspect> inspect(String name);

  /// The container's log lines, one per line (issue #21). With [follow] the
  /// stream stays open and keeps yielding the container's new output; without
  /// it, the stream ends after the existing log. The CLI's errors (unknown
  /// container, daemon down) surface as [DockerNotFoundError] /
  /// [DockerUnavailableError] before the first line.
  Future<DockerLogStream> logs(String name, {required bool follow});

  /// The compose projects among the given repo directories (issue #21
  /// follow-on): for each [dirs] entry that holds a compose file, the
  /// creatable services (`docker compose config --services`) merged with
  /// their live state (`docker compose ps --all --format json`). Directories
  /// without a compose file are skipped; the result is in [dirs] order.
  Future<List<ComposeProject>> composeProjects(List<String> dirs);

  /// Start (creating if needed) the compose services [services] in the
  /// project [dir] (`docker compose up -d`); `null` starts the whole project.
  Future<void> composeUp(String dir, {List<String>? services});

  /// Stop the compose services [services] in the project [dir] (keeping their
  /// containers, `docker compose stop`); `null` stops the whole project.
  Future<void> composeStop(String dir, {List<String>? services});

  /// Stop the compose services [services] in the project [dir] and remove
  /// their containers and networks (`docker compose down`, volumes kept);
  /// `null` downs the whole project.
  Future<void> composeDown(String dir, {List<String>? services});

  /// Rebuild the compose services [services] in the project [dir] and
  /// recreate (restart) their containers (`docker compose up -d --build
  /// --force-recreate`); `null` recreates the whole project.
  Future<void> composeRecreate(String dir, {List<String>? services});

  /// Update the images of the compose services [services] in the project
  /// [dir] (`docker compose pull`); `null` pulls the whole project.
  Future<void> composePull(String dir, {List<String>? services});

  /// The volumes and networks belonging to the compose project in [dir]
  /// (issue #772), read-only: `docker volume ls` / `docker network ls`
  /// filtered by the project's `com.docker.compose.project` label. A
  /// directory with no compose file surfaces as [ComposeNotFoundError]
  /// and a daemon failure as [DockerUnavailableError].
  Future<ComposeResources> composeResources(String dir);

  /// Prune the unused volumes and networks of the compose project in [dir]
  /// (issue #773): `docker volume prune` / `docker network prune`, each
  /// filtered by the project's `com.docker.compose.project` label — never
  /// a global prune. A directory with no compose file surfaces as
  /// [ComposeNotFoundError] and a daemon failure as
  /// [DockerUnavailableError].
  Future<void> composePrune(String dir);
}
