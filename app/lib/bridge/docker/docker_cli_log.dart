/// The docker domain's observability log seam (issue #814): every docker CLI
/// invocation the bridge makes, and every container lifecycle event it sees,
/// is written here so a future orb crash / signal is **attributable** to a
/// sender and a wall-clock time.
///
/// This is the bridge's minimal logging seam — it had none before (the boot
/// log in `opencode_service_boot.dart` and the `[orb]` boot script lines are
/// the only other log surfaces, and neither carries the docker CLI argv).
/// Production writes to `dart:developer`'s [developer.log] (the platform log,
/// surfaced by `flutter logs` / the VM service); tests replace [dockerCliLogSink]
/// to capture the lines. The seam is purely additive: logging never changes a
/// command's behavior, its exit handling, or the event fan-out.
///
/// Optional operator complement (the in-app watch only runs when the bridge has
/// an event hub): a passive, read-only `docker events` listener records the same
/// lifecycle events to a file an operator can keep after the bridge stops —
///
/// ```sh
/// docker events \
///   --filter event=kill --filter event=die --filter event=stop \
///   --format '{{.Time}} {{.Action}} {{.Actor.ID}} {{.Actor.Attributes.name}}' \
///   >> /var/log/orb-events.log
/// ```
library;

import 'dart:developer' as developer;

/// One docker observability log line's destination. Production is `null` (the
/// line goes to [developer.log]); tests set a sink that captures the lines.
typedef DockerCliLogSink = void Function(String line);

/// The seam's sink. `null` (the default) routes every line to
/// [developer.log]; a test sets it to capture the lines, and restores `null`
/// afterwards. It is public and mutable so the docker repository and the orb
/// domain's tests can capture the seam without threading a logger through the
/// run/spawn seams.
DockerCliLogSink? dockerCliLogSink;

/// Logs one docker CLI invocation (issue #814): the argv, the wall-clock
/// timestamp, and the container/orb the argv targets. Called at the host
/// run/spawn chokepoint, so every docker CLI command the bridge issues — the
/// repository's actions, the orb service's `stop`/`rm`, the image builder's
/// `build` — is tied to the time the bridge invoked it. Additive: the command
/// itself is unaffected.
void logDockerCliInvocation({
  required String binary,
  required List<String> argv,
  DateTime? at,
}) {
  _emitLine(
    formatDockerCliLog(binary: binary, argv: argv, at: at ?? DateTime.now()),
  );
}

/// Logs one container lifecycle event (issue #814): a `die` / `kill` / `stop`
/// the bridge's `docker events` watch saw, with the wall-clock timestamp and,
/// where Docker exposes it, the acting container and the exit code / signal.
/// This is what records a signal arriving from **outside** the bridge. The
/// event fan-out (the `docker.container.stopped` / `docker.container.crashed`
/// events) is untouched — this only adds the log line.
void logDockerContainerEvent({
  required String action,
  String? actorId,
  String? name,
  Object? exitCode,
  Object? signal,
  DateTime? at,
}) {
  _emitLine(
    formatDockerContainerEventLog(
      action: action,
      actorId: actorId,
      name: name,
      exitCode: exitCode,
      signal: signal,
      at: at ?? DateTime.now(),
    ),
  );
}

/// Routes one line to [dockerCliLogSink] when a test set it, otherwise to
/// [developer.log]. The single write point, so every line carries the same
/// destination semantics.
void _emitLine(String line) {
  final sink = dockerCliLogSink;
  if (sink != null) {
    sink(line);
    return;
  }
  developer.log(line, name: 'opencodebridge.docker');
}

/// The docker CLI argv log line: the ISO-8601 timestamp, the docker binary,
/// the argv, and the targeted container/orb (`-` when the command targets no
/// single container). Pure, so tests pin the exact shape.
String formatDockerCliLog({
  required String binary,
  required List<String> argv,
  required DateTime at,
}) {
  final target = dockerCliTarget(argv);
  return '${at.toIso8601String()} docker-cli binary=$binary '
      'argv="${argv.join(' ')}" target=${target ?? '-'}';
}

/// The container lifecycle event log line: the ISO-8601 timestamp, the action
/// (`die` / `kill` / `stop`), the container name, the actor id, the exit code,
/// and — where Docker exposes it on a `kill` — the signal. Pure, so tests pin
/// the exact shape.
String formatDockerContainerEventLog({
  required String action,
  String? actorId,
  String? name,
  Object? exitCode,
  Object? signal,
  required DateTime at,
}) {
  final parts = <String>[
    at.toIso8601String(),
    'docker-container',
    'event=$action',
    'container=${name ?? '-'}',
    'id=${actorId ?? '-'}',
    'exitCode=${exitCode ?? '-'}',
  ];
  if (signal != null) parts.add('signal=$signal');
  return parts.join(' ');
}

/// docker subcommands whose first argument names a resource kind rather than a
/// single container, so there is no container/orb target to extract.
const Set<String> _resourceSubcommands = {
  'builder',
  'build',
  'checkpoint',
  'compose',
  'config',
  'context',
  'history',
  'image',
  'info',
  'login',
  'logout',
  'network',
  'node',
  'plugin',
  'pull',
  'push',
  'secret',
  'stack',
  'swarm',
  'system',
  'tag',
  'trust',
  'version',
  'volume',
};

/// docker flags that consume the NEXT argv element as their value, so the
/// element after one is not a positional (and never mistaken for the target).
const Set<String> _valueFlags = {
  '--add-host',
  '--cap-add',
  '--cap-drop',
  '--cidfile',
  '--config',
  '--context',
  '--cpuset-cpus',
  '--cpuset-mems',
  '--cpus',
  '--device',
  '--device-cgroup-rule',
  '--dns',
  '--dns-option',
  '--dns-search',
  '--entrypoint',
  '--env',
  '--env-file',
  '--filter',
  '--format',
  '--group-add',
  '--health-cmd',
  '--health-interval',
  '--health-retries',
  '--health-start-period',
  '--health-timeout',
  '--hostname',
  '--ip',
  '--ip6',
  '--isolation',
  '--label',
  '--link',
  '--link-local-ip',
  '--log-driver',
  '--log-format',
  '--log-level',
  '--log-opt',
  '--mac-address',
  '--memory',
  '--memory-reservation',
  '--memory-swap',
  '--mount',
  '--name',
  '--network',
  '--net',
  '--pids-limit',
  '--platform',
  '--publish',
  '--secret',
  '--security-opt',
  '--shm-size',
  '--signal',
  '--stop-signal',
  '--stop-timeout',
  '--storage-opt',
  '--sysctl',
  '--tmpfs',
  '--ulimit',
  '--user',
  '--userns',
  '--volume',
  '--workdir',
  '-c',
  '-e',
  '-h',
  '-m',
  '-p',
  '-s',
  '-u',
  '-v',
  '-w',
};

/// The container/orb a docker CLI argv targets: the first positional argument
/// after the subcommand, skipping flags and the values of value-consuming
/// flags. `null` when the command targets no single container (`ps`, `events`,
/// `compose`, `volume`, …). Best-effort by design — the argv itself is always
/// logged in full, so the ground truth is present even where this yields `null`;
/// for the attribution-critical `stop` / `rm` / `kill` / `start` it names the
/// container exactly.
String? dockerCliTarget(List<String> argv) {
  if (argv.isEmpty) return null;
  if (_resourceSubcommands.contains(argv.first)) return null;
  for (var i = 1; i < argv.length; i++) {
    final arg = argv[i];
    if (arg.startsWith('-')) {
      // A value-consuming flag skips the element it consumes.
      if (_valueFlags.contains(arg)) i++;
      continue;
    }
    return arg;
  }
  return null;
}
