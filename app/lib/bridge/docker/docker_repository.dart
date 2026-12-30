import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/host/host_binary_resolver.dart';
import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import '../../docker/model/compose_project.dart';
import '../../docker/model/compose_resources.dart';
import '../../docker/model/container.dart';
import '../../docker/model/inspect.dart';
import '../../docker/model/stats.dart';
import '../events/bridge_event.dart';
import '../events/event_publisher.dart';
import 'docker_cli_log.dart';
import 'docker_repository_contract.dart';

// The docker CLI seam types and the cross-domain docker exceptions
// (ticket #463, the P8b DAG audit) live in the domain's contract — the type
// plus its meaning, not the shell-out that produces it — so a sibling domain
// imports the contract, never this implementation, to use them.
export 'docker_repository_contract.dart';

/// The bridge's Docker repository (issue #21): it shells out to the host docker
/// CLI and exposes the
/// container list, the name-addressed start/stop/restart actions, the
/// container's log stream, and the host event watch that re-emits
/// `docker.container.stopped` (clean exit) and `docker.container.crashed`
/// (non-zero exit) onto the unified event stream (spec §8).
///
/// The data-access layer of the docker domain (v1.0.0, ticket #455,
/// ADR-0010): the concrete behind the narrow [DockerRepositoryContract] the
/// sibling domains depend on (the composition root injects this one); its
/// container-level methods are the contract's. The docker CLI's run/spawn
/// seams and their host defaults ([hostCli]) stay the component-level way to
/// shell out with the CLI on its own.
class DockerRepository implements DockerRepositoryContract {
  DockerRepository({
    required DockerRunner run,
    required DockerSpawner spawn,
    EventPublisher? emit,
    this.reconnectDelay = const Duration(milliseconds: 200),
  }) {
    _run = run;
    _spawn = spawn;
    _emit = emit;
    if (emit != null) {
      // The event watch is the repository's single upstream subscription, like
      // the event hub's opencode one: it runs for the repository's lifetime.
      unawaited(_watchLoop());
    }
  }

  late final DockerRunner _run;
  late final DockerSpawner _spawn;

  /// Where the watched container events go (the event hub's [emit]); `null`
  /// when this machine has no event hub, in which case there is no watch.
  late final EventPublisher? _emit;

  /// How long to wait before re-subscribing the event watch after the
  /// daemon drops it.
  final Duration reconnectDelay;

  bool _closed = false;
  DockerProcess? _watchProcess;

  /// The host repository: the docker CLI resolved on this host's PATH, the
  /// events watched through `docker events` when [emit] is given. Returns
  /// `null` when the host has no docker CLI, in which case the docker
  /// endpoints report `docker_unavailable`.
  static Future<DockerRepository?> host({
    EventPublisher? emit,
    String? path,
    HostPlatformAdapter? adapter,
  }) async {
    final binary = await findHostDocker(path: path, adapter: adapter);
    if (binary == null) return null;
    return DockerRepository(
      run: (argv, {workingDirectory}) =>
          _hostRun(binary, argv, workingDirectory: workingDirectory),
      spawn: (argv, {workingDirectory}) =>
          _hostSpawn(binary, argv, workingDirectory: workingDirectory),
      emit: emit,
    );
  }

  /// The host docker CLI's [DockerRunner]/[DockerSpawner] seams (issue #92):
  /// the same host invocations [DockerRepository.host] uses, for the components
  /// that shell out to the docker CLI on their own (the orb image builder).
  /// `null` when this host has no docker CLI.
  static Future<({DockerRunner run, DockerSpawner spawn})?> hostCli({
    String? path,
    HostPlatformAdapter? adapter,
  }) async {
    final binary = await findHostDocker(path: path, adapter: adapter);
    if (binary == null) return null;
    return (
      run: (argv, {workingDirectory}) =>
          _hostRun(binary, argv, workingDirectory: workingDirectory),
      spawn: (argv, {workingDirectory}) =>
          _hostSpawn(binary, argv, workingDirectory: workingDirectory),
    );
  }

  /// Stop the event watch and release its child.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final process = _watchProcess;
    _watchProcess = null;
    if (process != null) {
      await process.kill();
    }
  }

  /// Every container on the host (issue #21): name, image, state, uptime, in
  /// the docker CLI's order (newest first).
  @override
  Future<List<DockerContainer>> list() async {
    final result = await _run(const ['ps', '-a', '--format', '{{json .}}']);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    return parseContainerList(result.stdout);
  }

  /// Start the container named [name] (issue #21).
  @override
  Future<void> start(String name) => _act(['start', name], name);

  /// Stop the container named [name] (issue #21).
  @override
  Future<void> stop(String name) => _act(['stop', name], name);

  /// Restart the container named [name] (issue #21).
  @override
  Future<void> restart(String name) => _act(['restart', name], name);

  /// One on-request CPU/memory/network snapshot for the container named
  /// [name] (issue #768), from `docker stats --no-stream`. Missing metrics are
  /// `null` in the result; an unknown container surfaces as
  /// [DockerNotFoundError] and a daemon failure as [DockerUnavailableError].
  @override
  Future<DockerStats> stats(String name) async {
    final result = await _run([
      'stats',
      '--no-stream',
      '--format',
      '{{json .}}',
      name,
    ]);
    if (result.exitCode != 0) {
      throw _cliError(name, result.stderr);
    }
    return parseDockerStats(result.stdout);
  }

  /// One on-request, read-only inspect snapshot for the container named
  /// [name] (issue #769), from `docker inspect`. An unknown container surfaces
  /// as [DockerNotFoundError] and a daemon failure as [DockerUnavailableError].
  @override
  Future<DockerInspect> inspect(String name) async {
    final result = await _run(['inspect', name]);
    if (result.exitCode != 0) {
      throw _cliError(name, result.stderr);
    }
    return parseDockerInspect(result.stdout);
  }

  /// The container's log lines, one per line (issue #21). With [follow] the
  /// stream stays open and keeps yielding the container's new output; without
  /// it, the stream ends after the existing log. The CLI's errors (unknown
  /// container, daemon down) surface as [DockerNotFoundError] /
  /// [DockerUnavailableError] before the first line.
  @override
  Future<DockerLogStream> logs(String name, {required bool follow}) async {
    // The preflight is what makes the unknown-container / daemon-down errors
    // a proper 404 / 502 rather than a silently empty stream: `docker logs`
    // itself only fails by exiting (with no stdout) once spawned.
    final probe = await _run(['inspect', '--format', '{{.Id}}', name]);
    if (probe.exitCode != 0) {
      throw _cliError(name, probe.stderr);
    }
    final process = await _spawn(['logs', if (follow) '--follow', name]);
    return DockerLogStream(process);
  }

  /// The compose files the bridge looks for in a repo root, in priority order
  /// (the first that exists wins).
  static const List<String> composeFileNames = [
    'docker-compose.yml',
    'docker-compose.yaml',
    'compose.yml',
    'compose.yaml',
  ];

  /// The compose file in the directory [dir] (the first of
  /// [composeFileNames] that exists there), or `null` when the directory has
  /// no compose file. A cheap filesystem check, no process.
  static String? findComposeFile(String dir) {
    final base = dir.endsWith('/') ? dir : '$dir/';
    for (final name in composeFileNames) {
      final file = File('$base$name');
      if (file.existsSync()) return file.path;
    }
    return null;
  }

  /// The compose projects among the given repo directories (issue #21 follow-
  /// on): for each [dirs] entry that holds a compose file, the creatable
  /// services (`docker compose config --services`) merged with their live
  /// state (`docker compose ps --all --format json`). Directories without a
  /// compose file are skipped; the result is in [dirs] order.
  @override
  Future<List<ComposeProject>> composeProjects(List<String> dirs) async {
    final projects = <ComposeProject>[];
    for (final dir in dirs) {
      final composeFile = DockerRepository.findComposeFile(dir);
      if (composeFile == null) continue;
      final config = await _run([
        'compose',
        'config',
        '--services',
      ], workingDirectory: dir);
      if (config.exitCode != 0) {
        throw DockerUnavailableError(config.stderr.trim());
      }
      final ps = await _run([
        'compose',
        'ps',
        '--all',
        '--format',
        'json',
      ], workingDirectory: dir);
      if (ps.exitCode != 0) {
        throw DockerUnavailableError(ps.stderr.trim());
      }
      projects.add(
        ComposeProject(
          id: ComposeProject.encodeId(dir),
          project: _composeProjectName(dir),
          path: dir,
          composeFile: composeFile,
          services: parseComposeServices(
            configServices: _serviceNames(config.stdout),
            psOutput: ps.stdout,
          ),
        ),
      );
    }
    return projects;
  }

  /// Start (creating if needed) the compose services [services] in the
  /// project [dir] (`docker compose up -d`); `null` starts the whole project.
  @override
  Future<void> composeUp(String dir, {List<String>? services}) =>
      _composeAct(dir, ['compose', 'up', '-d', ...?services]);

  /// Stop the compose services [services] in the project [dir] (keeping their
  /// containers, `docker compose stop`); `null` stops the whole project.
  @override
  Future<void> composeStop(String dir, {List<String>? services}) =>
      _composeAct(dir, ['compose', 'stop', ...?services]);

  /// Stop the compose services [services] in the project [dir] and remove
  /// their containers and networks (`docker compose down`, volumes kept);
  /// `null` downs the whole project.
  @override
  Future<void> composeDown(String dir, {List<String>? services}) =>
      _composeAct(dir, ['compose', 'down', ...?services]);

  /// Rebuild the compose services [services] in the project [dir] and
  /// recreate (restart) their containers (`docker compose up -d --build
  /// --force-recreate`); `null` recreates the whole project.
  @override
  Future<void> composeRecreate(String dir, {List<String>? services}) =>
      _composeAct(dir, [
        'compose',
        'up',
        '-d',
        '--build',
        '--force-recreate',
        ...?services,
      ]);

  /// Update the images of the compose services [services] in the project
  /// [dir] (`docker compose pull`); `null` pulls the whole project.
  @override
  Future<void> composePull(String dir, {List<String>? services}) =>
      _composeAct(dir, ['compose', 'pull', ...?services]);

  /// The volumes and networks belonging to the compose project in [dir]
  /// (issue #772), read-only: `docker volume ls` / `docker network ls`
  /// filtered by the project's `com.docker.compose.project` label, so
  /// only this project's resources are listed. A directory with no
  /// compose file is [ComposeNotFoundError]; a CLI failure is
  /// [DockerUnavailableError].
  @override
  Future<ComposeResources> composeResources(String dir) async {
    if (DockerRepository.findComposeFile(dir) == null) {
      throw ComposeNotFoundError(dir);
    }
    final filter =
        'label=com.docker.compose.project=${_composeProjectName(dir)}';
    final volumes = await _run([
      'volume',
      'ls',
      '--filter',
      filter,
      '--format',
      '{{json .}}',
    ]);
    if (volumes.exitCode != 0) {
      throw DockerUnavailableError(volumes.stderr.trim());
    }
    final networks = await _run([
      'network',
      'ls',
      '--filter',
      filter,
      '--format',
      '{{json .}}',
    ]);
    if (networks.exitCode != 0) {
      throw DockerUnavailableError(networks.stderr.trim());
    }
    return ComposeResources(
      volumes: parseComposeResourceNames(volumes.stdout),
      networks: parseComposeResourceNames(networks.stdout),
    );
  }

  /// Prune the unused volumes and networks of the compose project in [dir]
  /// (issue #773), scoped to the project: `docker volume prune --all` and
  /// `docker network prune`, each filtered by the project's
  /// `com.docker.compose.project` label (the same scoping as
  /// [composeResources]), so a prune never touches another project's — or
  /// any unlabelled — resources. `--force` only suppresses the CLI's own
  /// prompt; the UI confirms first. A directory with no compose file is
  /// [ComposeNotFoundError]; a CLI failure is [DockerUnavailableError].
  @override
  Future<void> composePrune(String dir) async {
    if (DockerRepository.findComposeFile(dir) == null) {
      throw ComposeNotFoundError(dir);
    }
    final filter =
        'label=com.docker.compose.project=${_composeProjectName(dir)}';
    final volumes = await _run([
      'volume',
      'prune',
      '--force',
      '--all',
      '--filter',
      filter,
    ]);
    if (volumes.exitCode != 0) {
      throw DockerUnavailableError(volumes.stderr.trim());
    }
    final networks = await _run([
      'network',
      'prune',
      '--force',
      '--filter',
      filter,
    ]);
    if (networks.exitCode != 0) {
      throw DockerUnavailableError(networks.stderr.trim());
    }
  }

  Future<void> _composeAct(String dir, List<String> argv) async {
    if (DockerRepository.findComposeFile(dir) == null) {
      throw ComposeNotFoundError(dir);
    }
    final result = await _run(argv, workingDirectory: dir);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
  }

  /// The compose project name the docker CLI derives for a directory: the
  /// directory's basename, lower-cased, with characters outside
  /// `[a-z0-9_-]` replaced by `-` (as `docker compose` does). The basename
  /// splits on `/` and `\` alike (the shared [hostPathBasename]), so a
  /// Windows host path yields the directory name, not the whole path.
  static String _composeProjectName(String dir) {
    final base = hostPathBasename(dir);
    return base.toLowerCase().replaceAll(RegExp('[^a-z0-9_-]'), '-');
  }

  Future<void> _act(List<String> argv, String name) async {
    final result = await _run(argv);
    if (result.exitCode != 0) {
      throw _cliError(name, result.stderr);
    }
  }

  Future<void> _watchLoop() async {
    while (!_closed) {
      DockerProcess? process;
      try {
        process = await _spawn([
          'events',
          '--filter',
          'type=container',
          '--format',
          '{{json .}}',
        ]);
        _watchProcess = process;
        await for (final line in process.stdout) {
          if (_closed) break;
          _handleEventLine(line);
        }
      } catch (_) {
        // The spawn failed (no daemon): re-subscribe after the delay.
      } finally {
        // The watch child is killed on every exit path (issue #841): a
        // mid-stream error or the close's break drops the child without a
        // kill otherwise — the `docker events` process and its pipe file
        // descriptors leak per reconnect iteration (the reconnect delay
        // makes the leak a steady drain under the child's fd ceiling).
        // The kill is best-effort: a child already gone answers it.
        final child = process;
        if (child != null) {
          try {
            await child.kill();
          } catch (_) {
            // Already gone: nothing to kill.
          }
        }
      }
      _watchProcess = null;
      if (!_closed) {
        await Future<void>.delayed(reconnectDelay);
      }
    }
  }

  /// One `docker events --format '{{json .}}'` line: the `die` of a
  /// container is its exit — clean (exit 0) or crashed (non-zero). The
  /// lifecycle actions (`die` / `kill` / `stop`) are additionally logged with
  /// their timestamp (issue #814), so a signal arriving from outside the bridge
  /// is recoverable from the log; the fan-out below is unchanged.
  void _handleEventLine(String line) {
    final emit = _emit;
    if (emit == null) return;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      return; // A malformed line is not an event.
    }
    if (decoded is! Map<String, Object?>) return;
    final actor = decoded['Actor'];
    if (actor is! Map<String, Object?>) return;
    final attributes = actor['Attributes'];
    if (attributes is! Map<String, Object?>) return;
    final action = decoded['Action'];
    final name = attributes['name'];
    // Issue #814 (observability): capture the container lifecycle events — a
    // `die` / `kill` / `stop` — with the wall-clock timestamp and the exit code
    // / signal Docker exposes, so an externally-arriving signal is attributable
    // to a time and (where Docker reports it) the acting container. Additive
    // only: the `die` fan-out below is untouched.
    if (action is String &&
        name is String &&
        name.isNotEmpty &&
        (action == 'die' || action == 'kill' || action == 'stop')) {
      logDockerContainerEvent(
        action: action,
        actorId: actor['ID'] is String ? actor['ID'] as String : null,
        name: name,
        exitCode: attributes['exitCode'],
        signal: attributes['signal'],
      );
    }
    if (action != 'die') return; // Only container exits fan out.
    if (name is! String || name.isEmpty) return;
    final exitCode = _intValue(attributes['exitCode']) ?? 0;
    if (exitCode == 0) {
      emit.emit(
        bridgeEvent(
          type: BridgeEventType.dockerContainerStopped,
          data: {'name': name},
        ),
      );
    } else {
      emit.emit(
        bridgeEvent(
          type: BridgeEventType.dockerContainerCrashed,
          data: {'name': name, 'exitCode': exitCode},
        ),
      );
    }
  }

  /// The docker CLI's error → the typed exception the bridge maps to a 404
  /// or a 502.
  Object _cliError(String name, String stderr) {
    if (stderr.contains('No such container') ||
        stderr.contains('No such object')) {
      return DockerNotFoundError(name);
    }
    return DockerUnavailableError(stderr.trim());
  }

  static int? _intValue(Object? value) => switch (value) {
    num n => n.toInt(),
    String s => int.tryParse(s),
    _ => null,
  };
}

/// Parses the docker CLI's `ps -a --format '{{json .}}'` output (one JSON
/// object per line) into container rows.
List<DockerContainer> parseContainerList(String output) {
  final rows = <DockerContainer>[];
  for (final line in const LineSplitter().convert(output)) {
    if (line.trim().isEmpty) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      continue; // A malformed line is not a container.
    }
    if (decoded is! Map<String, Object?>) continue;
    rows.add(_parseContainerLine(decoded));
  }
  return rows;
}

/// Parses one `docker stats --no-stream --format '{{json .}}'` output line
/// into the metrics snapshot (issue #768). Missing, `N/A`, or malformed
/// fields stay `null` (explicit unknowns), never zero; a genuine zero reported
/// by Docker is kept as zero.
DockerStats parseDockerStats(String output) {
  for (final line in const LineSplitter().convert(output)) {
    if (line.trim().isEmpty) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      continue; // A malformed line is not a stats row.
    }
    if (decoded is! Map<String, Object?>) continue;
    final memory = _splitMetricPair(decoded['MemUsage']);
    final network = _splitMetricPair(decoded['NetIO']);
    return DockerStats(
      cpuPercent: _parsePercent(decoded['CPUPerc']),
      memoryUsageBytes: _parseBytes(memory.$1),
      memoryLimitBytes: _parseBytes(memory.$2),
      memoryPercent: _parsePercent(decoded['MemPerc']),
      networkRxBytes: _parseBytes(network.$1),
      networkTxBytes: _parseBytes(network.$2),
    );
  }
  return DockerStats.unknown;
}

/// Splits a `"a / b"` metric pair (`MemUsage`, `NetIO`) into its two trimmed
/// halves; a missing or malformed value yields `(null, null)`.
(String?, String?) _splitMetricPair(Object? value) {
  if (value is! String) return (null, null);
  final parts = value.split('/');
  if (parts.length < 2) return (parts.first.trim(), null);
  return (parts[0].trim(), parts[1].trim());
}

/// Parses a percentage such as `"0.15%"`; `N/A`, blank, or malformed values
/// are `null`.
double? _parsePercent(Object? value) {
  if (value is! String) return null;
  var raw = value.trim();
  if (raw.isEmpty) return null;
  if (raw.endsWith('%')) raw = raw.substring(0, raw.length - 1).trim();
  final parsed = double.tryParse(raw);
  if (parsed == null || !parsed.isFinite) return null;
  return parsed;
}

/// Parses a Docker human-readable byte size (`"512KiB"`, `"1.2kB"`, `"0B"`,
/// `"2MiB"`), or `null` when the value is not a size (`N/A`, blank,
/// malformed).
int? _parseBytes(Object? value) {
  if (value is! String) return null;
  final raw = value.trim();
  if (raw.isEmpty) return null;
  final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)\s*([a-zA-Z]*)$')
      .firstMatch(raw);
  if (match == null) return null;
  final number = double.tryParse(match.group(1)!);
  if (number == null || !number.isFinite) return null;
  final factor = _byteUnits[match.group(2)!.toLowerCase()];
  if (factor == null) return null;
  return (number * factor).round();
}

/// Parses `docker inspect` output (a JSON array, one object per container)
/// into the read-only inspect snapshot (issue #769). Malformed, empty, or
/// section-less output yields an empty snapshot; fields Docker did not report
/// stay absent rather than fabricated.
DockerInspect parseDockerInspect(String output) {
  Object? decoded;
  try {
    decoded = jsonDecode(output);
  } catch (_) {
    return const DockerInspect();
  }
  final Map<String, Object?>? first = switch (decoded) {
    List<Object?> list
        when list.isNotEmpty && list.first is Map<String, Object?> =>
      list.first as Map<String, Object?>,
    Map<String, Object?> map => map,
    _ => null,
  };
  if (first == null) return const DockerInspect();
  final config = first['Config'] is Map<String, Object?>
      ? first['Config'] as Map<String, Object?>
      : const <String, Object?>{};
  final networkSettings = first['NetworkSettings'] is Map<String, Object?>
      ? first['NetworkSettings'] as Map<String, Object?>
      : const <String, Object?>{};
  return DockerInspect(
    ports: _inspectPorts(networkSettings, first),
    volumes: _inspectVolumes(first['Mounts']),
    networks: _inspectNetworks(networkSettings['Networks']),
    environment: _stringList(config['Env']),
    command: [
      ..._commandPart(config['Entrypoint']),
      ..._stringList(config['Cmd']),
    ],
  );
}

/// Ports from `NetworkSettings.Ports`, falling back to
/// `HostConfig.PortBindings` when the former reports nothing.
List<String> _inspectPorts(
  Map<String, Object?> networkSettings,
  Map<String, Object?> first,
) {
  final ports = _portBindings(networkSettings['Ports']);
  if (ports.isNotEmpty) return ports;
  final hostConfig = first['HostConfig'] is Map<String, Object?>
      ? first['HostConfig'] as Map<String, Object?>
      : const <String, Object?>{};
  return _portBindings(hostConfig['PortBindings']);
}

List<String> _portBindings(Object? value) {
  if (value is! Map<String, Object?>) return const [];
  final ports = <String>[];
  for (final entry in value.entries) {
    final bindings = entry.value;
    if (bindings is! List) {
      ports.add(entry.key);
      continue;
    }
    if (bindings.isEmpty) {
      ports.add(entry.key);
      continue;
    }
    for (final binding in bindings) {
      if (binding is! Map<String, Object?>) {
        ports.add(entry.key);
        continue;
      }
      final hostPort = binding['HostPort'];
      if (hostPort is! String || hostPort.isEmpty) {
        ports.add(entry.key);
        continue;
      }
      final hostIp = binding['HostIp'];
      ports.add(
        hostIp is String && hostIp.isNotEmpty
            ? '${entry.key} -> $hostIp:$hostPort'
            : '${entry.key} -> $hostPort',
      );
    }
  }
  return ports;
}

List<String> _inspectVolumes(Object? value) {
  if (value is! List) return const [];
  final volumes = <String>[];
  for (final mount in value) {
    if (mount is! Map<String, Object?>) continue;
    final source = mount['Source'];
    final destination = mount['Destination'];
    if (destination is! String || destination.isEmpty) continue;
    final label = source is String && source.isNotEmpty
        ? '$source -> $destination'
        : destination;
    volumes.add(mount['Type'] == 'bind' ? '$label (bind)' : label);
  }
  return volumes;
}

List<String> _inspectNetworks(Object? value) {
  if (value is! Map<String, Object?>) return const [];
  final networks = <String>[];
  for (final entry in value.entries) {
    final details = entry.value;
    final ip = details is Map<String, Object?> ? details['IPAddress'] : null;
    networks.add(
      ip is String && ip.isNotEmpty ? '${entry.key} ($ip)' : entry.key,
    );
  }
  return networks;
}

List<String> _stringList(Object? value) => [
  if (value is List)
    for (final item in value)
      if (item is String && item.isNotEmpty) item,
];

List<String> _commandPart(Object? value) {
  if (value is String) return value.isEmpty ? const [] : [value];
  return _stringList(value);
}

const Map<String, num> _byteUnits = {
  '': 1,
  'b': 1,
  'kb': 1000,
  'mb': 1000 * 1000,
  'gb': 1000 * 1000 * 1000,
  'tb': 1000 * 1000 * 1000 * 1000,
  'kib': 1024,
  'mib': 1024 * 1024,
  'gib': 1024 * 1024 * 1024,
  'tib': 1024 * 1024 * 1024 * 1024,
};

/// Merges the creatable service names (from `docker compose config
/// --services`) with their live state (from `docker compose ps --all --format
/// json`, one JSON object per line). A service in [configServices] that is
/// absent from [psOutput] has never been created (its [ComposeService.state]
/// is `null`). The result keeps [configServices] order.
List<ComposeService> parseComposeServices({
  required List<String> configServices,
  required String psOutput,
}) {
  final live = <String, Map<String, Object?>>{};
  for (final line in const LineSplitter().convert(psOutput)) {
    if (line.trim().isEmpty) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      continue; // A malformed line is not a service.
    }
    if (decoded is! Map<String, Object?>) continue;
    final service = decoded['Service'];
    if (service is String && service.isNotEmpty) live[service] = decoded;
  }
  return [
    for (final name in configServices)
      _composeServiceFromLive(name, live[name]),
  ];
}

/// The `Name` values of `docker volume ls` / `docker network ls`
/// `--format '{{json .}}'` output (one JSON object per line), in CLI
/// order. Malformed lines and rows without a name are skipped.
List<String> parseComposeResourceNames(String output) {
  final names = <String>[];
  for (final line in const LineSplitter().convert(output)) {
    if (line.trim().isEmpty) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      continue; // A malformed line is not a resource.
    }
    if (decoded is! Map<String, Object?>) continue;
    final name = decoded['Name'];
    if (name is String && name.isNotEmpty) names.add(name);
  }
  return names;
}

/// One service row: [liveState] is the `ps` row when the service is created,
/// `null` when it has never been created.
ComposeService _composeServiceFromLive(
  String name,
  Map<String, Object?>? liveState,
) {
  if (liveState == null) {
    return ComposeService(
      name: name,
      state: null,
      image: null,
      container: null,
    );
  }
  final image = liveState['Image'];
  final container = liveState['Name'];
  return ComposeService(
    name: name,
    state: DockerState.fromWire(liveState['State']),
    image: image is String && image.isNotEmpty ? image : null,
    container: container is String && container.isNotEmpty ? container : null,
  );
}

/// The service names in `docker compose config --services` output (one per
/// line, trimmed, empties dropped).
List<String> _serviceNames(String output) => [
  for (final line in const LineSplitter().convert(output))
    if (line.trim().isNotEmpty) line.trim(),
];

/// One `docker ps` JSON row → the contract row (name, image, state,
/// uptime).
DockerContainer _parseContainerLine(Map<String, Object?> row) {
  // A container can carry several names; the first is its address.
  final rawName = row['Names'] is String ? (row['Names'] as String) : '';
  final name = rawName.split(',').first.trim();
  final runningFor = row['RunningFor'] is String
      ? (row['RunningFor'] as String).trim()
      : '';
  return DockerContainer(
    name: name,
    image: row['Image'] is String ? (row['Image'] as String) : '',
    state: DockerState.fromWire(row['State']),
    uptime: runningFor.isEmpty ? null : runningFor,
  );
}

/// Resolves the docker CLI on this host's PATH, or `null` when it is not
/// found. The lookup names its binary on the one host-binary resolver
/// (spec #698 candidate 3, ticket #703): [resolveHostBinary] owns the
/// exec-bit PATH rule and the host-platform adapter's `findOnPath` branch
/// (issue #537's contract — the per-OS PATH shape: `:`-joined POSIX PATH vs
/// Windows `;`, the `.exe` suffix, the exec-bit rule), so this site — like
/// the git/gh/opencode ones — names, never re-implements. [adapter] overrides
/// the ambient adapter (the composition roots thread their injected instance
/// through); [path] overrides `PATH` (tests): a non-null [path] keeps the
/// resolver's direct scan (the tests pin the Linux-adapter exec-bit internals
/// and must not depend on the ambient adapter).
Future<String?> findHostDocker({String? path, HostPlatformAdapter? adapter}) =>
    resolveHostBinary('docker', path: path, adapter: adapter);

Future<DockerCliResult> _hostRun(
  String binary,
  List<String> argv, {
  String? workingDirectory,
}) async {
  // Issue #814 (observability): record every docker CLI invocation the bridge
  // issues — argv + timestamp + target — before the child runs, so a
  // bridge-initiated stop/kill is tied to wall-clock time whatever the command's
  // outcome. Additive only: the command's behavior and exit handling are
  // unchanged.
  logDockerCliInvocation(binary: binary, argv: argv);
  final result = await Process.run(
    binary,
    argv,
    workingDirectory: workingDirectory,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return DockerCliResult(
    exitCode: result.exitCode,
    stdout: result.stdout as String,
    stderr: result.stderr as String,
  );
}

Future<DockerProcess> _hostSpawn(
  String binary,
  List<String> argv, {
  String? workingDirectory,
}) async {
  // Issue #814 (observability): the spawned children (`docker logs --follow`,
  // the `docker events` watch) are docker CLI invocations too — logged at the
  // spawn, before the child starts. Additive only.
  logDockerCliInvocation(binary: binary, argv: argv);
  final process = await Process.start(
    binary,
    argv,
    workingDirectory: workingDirectory,
  );
  return DockerProcess(
    stdout: process.stdout
        .transform(const Utf8Decoder())
        .transform(const LineSplitter()),
    stderr: process.stderr
        .transform(const Utf8Decoder())
        .transform(const LineSplitter()),
    exitCode: process.exitCode,
    kill: () async {
      process.kill(ProcessSignal.sigterm);
    },
  );
}
