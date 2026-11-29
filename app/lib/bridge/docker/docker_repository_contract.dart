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
/// actions. The docker CLI's run/spawn seams ([DockerRunner] /
/// [DockerSpawner]) and their host defaults ([DockerRepository.hostCli]) are
/// the CLI invocations a component shells out with on its own (the orb
/// domain's containers and image builds): they are not container-level data
/// access, and the orb's phase (#460) takes them through the composition
/// root instead of a dependency on this type.
library;

import '../../docker/model/compose_project.dart';
import '../../docker/model/container.dart';
import 'docker_repository.dart';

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
}
