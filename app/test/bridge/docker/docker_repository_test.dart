import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_cli_log.dart';
import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/events/event_publisher.dart';
import 'package:opencodebridge/docker/model/compose_project.dart';
import 'package:opencodebridge/docker/model/compose_resources.dart';
import 'package:opencodebridge/docker/model/container.dart';
import 'package:opencodebridge/docker/model/inspect.dart';
import 'package:opencodebridge/docker/model/stats.dart';

import '../../support/posix_skip.dart';

/// A scripted docker CLI child for the spawner seam.
class _FakeProcess {
  final StreamController<String> stdout = StreamController<String>();
  final StreamController<String> stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();
  bool killed = false;

  DockerProcess toProcess() => DockerProcess(
    stdout: stdout.stream,
    stderr: stderr.stream,
    exitCode: _exit.future,
    kill: kill,
  );

  Future<void> kill() async {
    killed = true;
    // Like the real SIGTERM: the streams are closed, but not waited on — a
    // stream nobody listened to never delivers its done event.
    stdout.close();
    stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

/// The DockerRunner/DockerSpawner seam, scripted.
class _FakeDocker {
  final List<List<String>> runArgs = [];
  final List<String?> runWorkingDirs = [];
  final List<List<String>> spawnArgs = [];
  final List<_FakeProcess> spawned = [];
  final List<String> emitted = [];
  DockerCliResult runResult = const DockerCliResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  /// Results queued for the next [run] calls, in order; consumed before
  /// [runResult] (which is the fallback for any un-queued call). Lets one
  /// repository return distinct output for `config --services` and `ps --all`.
  final List<DockerCliResult> runResults = [];

  /// The next children the spawner returns, in order.
  final List<_FakeProcess> processes = [];

  DockerRepository bind({
    bool watch = false,
    Duration reconnectDelay = const Duration(milliseconds: 1),
  }) => DockerRepository(
    run: _run,
    spawn: _spawn,
    emit: watch ? FunctionEventPublisher(emitted.add) : null,
    reconnectDelay: reconnectDelay,
  );

  Future<DockerCliResult> _run(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    runArgs.add(List.of(argv));
    runWorkingDirs.add(workingDirectory);
    return runResults.isNotEmpty ? runResults.removeAt(0) : runResult;
  }

  Future<DockerProcess> _spawn(
    List<String> argv, {
    String? workingDirectory,
  }) async {
    spawnArgs.add(List.of(argv));
    if (processes.isNotEmpty) {
      final process = processes.removeAt(0);
      spawned.add(process);
      return process.toProcess();
    }
    final process = _FakeProcess();
    spawned.add(process);
    return process.toProcess();
  }
}

const _psOutput = '''
{"Names": "web, web-1", "Image": "nginx:latest", "State": "running", "RunningFor": "2 hours ago"}
{"Names": "db", "Image": "postgres:16", "State": "exited", "RunningFor": ""}
''';

String _dieEvent(String name, String exitCode, {String action = 'die'}) =>
    jsonEncode({
      'Action': action,
      'Actor': {
        'Attributes': {'exitCode': exitCode, 'name': name},
      },
      'Type': 'container',
    });

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for the condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  group('DockerRepository.list', () {
    test('returns the containers in the CLI order', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 0,
        stdout: _psOutput,
        stderr: '',
      );
      final repository = fake.bind();
      try {
        final rows = await repository.list();
        expect(rows, [
          const DockerContainer(
            name: 'web',
            image: 'nginx:latest',
            state: DockerState.running,
            uptime: '2 hours ago',
          ),
          const DockerContainer(
            name: 'db',
            image: 'postgres:16',
            state: DockerState.exited,
            uptime: null,
          ),
        ]);
        expect(fake.runArgs.single, const [
          'ps',
          '-a',
          '--format',
          '{{json .}}',
        ]);
      } finally {
        await repository.close();
      }
    });

    test('a CLI failure is DockerUnavailableError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.list(),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
      }
    });
  });

  group('DockerRepository actions', () {
    test('start, stop, restart address the container by name', () async {
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.start('web');
        await repository.stop('web');
        await repository.restart('web');
        expect(fake.runArgs, [
          const ['start', 'web'],
          const ['stop', 'web'],
          const ['restart', 'web'],
        ]);
      } finally {
        await repository.close();
      }
    });

    test('an unknown container is DockerNotFoundError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such container: web',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.start('web'),
          throwsA(isA<DockerNotFoundError>()),
        );
        await expectLater(
          repository.stop('web'),
          throwsA(isA<DockerNotFoundError>()),
        );
        await expectLater(
          repository.restart('web'),
          throwsA(isA<DockerNotFoundError>()),
        );
      } finally {
        await repository.close();
      }
    });

    test('a daemon failure is DockerUnavailableError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.stop('web'),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
      }
    });
  });

  group('DockerRepository.logs', () {
    test(
      'probes with inspect, then spawns docker logs with --follow',
      () async {
        final fake = _FakeDocker();
        final child = _FakeProcess();
        fake.processes.add(child);
        final repository = fake.bind();
        try {
          final stream = await repository.logs('web', follow: true);
          expect(fake.runArgs.single, [
            'inspect',
            '--format',
            '{{.Id}}',
            'web',
          ]);
          expect(fake.spawnArgs.single, ['logs', '--follow', 'web']);

          final lines = <String>[];
          final sub = stream.lines.listen(lines.add);
          child.stdout.add('alpha');
          child.stdout.add('beta');
          child.stdout.close();
          await sub.asFuture<void>();
          expect(lines, ['alpha', 'beta']);
          await stream.close();
        } finally {
          await repository.close();
        }
      },
    );

    test('follow: false omits --follow', () async {
      final fake = _FakeDocker();
      final child = _FakeProcess();
      fake.processes.add(child);
      final repository = fake.bind();
      try {
        final stream = await repository.logs('web', follow: false);
        expect(fake.spawnArgs.single, ['logs', 'web']);
        child.stdout.close();
        await stream.close();
      } finally {
        await repository.close();
      }
    });

    test('an unknown container fails before spawning', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error: No such container: web',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.logs('web', follow: true),
          throwsA(isA<DockerNotFoundError>()),
        );
        expect(fake.spawnArgs, isEmpty);
      } finally {
        await repository.close();
      }
    });

    test('a daemon failure fails with DockerUnavailableError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.logs('web', follow: true),
          throwsA(isA<DockerUnavailableError>()),
        );
        expect(fake.spawnArgs, isEmpty);
      } finally {
        await repository.close();
      }
    });
  });

  group('DockerRepository stats', () {
    test('fetches a no-stream snapshot for the container', () async {
      final fake = _FakeDocker();
      fake.runResult = DockerCliResult(
        exitCode: 0,
        stdout:
            '${jsonEncode({'BlockIO': '0B / 0B', 'CPUPerc': '0.15%', 'Container': 'abc', 'ID': 'abc', 'MemPerc': '0.59%', 'MemUsage': '12MiB / 2GiB', 'Name': 'web', 'NetIO': '1.2kB / 3.4kB', 'PIDs': '4'})}\n',
        stderr: '',
      );
      final repository = fake.bind();
      try {
        final stats = await repository.stats('web');
        expect(fake.runArgs.single, const [
          'stats',
          '--no-stream',
          '--format',
          '{{json .}}',
          'web',
        ]);
        expect(
          stats,
          const DockerStats(
            cpuPercent: 0.15,
            memoryUsageBytes: 12582912,
            memoryLimitBytes: 2147483648,
            memoryPercent: 0.59,
            networkRxBytes: 1200,
            networkTxBytes: 3400,
          ),
        );
      } finally {
        await repository.close();
      }
    });

    test('missing or N/A metrics stay unknown, never zero', () async {
      final fake = _FakeDocker();
      fake.runResult = DockerCliResult(
        exitCode: 0,
        stdout:
            '${jsonEncode({'CPUPerc': 'N/A', 'MemPerc': '', 'MemUsage': '1.5MiB / N/A', 'NetIO': 'N/A / N/A'})}\n',
        stderr: '',
      );
      final repository = fake.bind();
      try {
        final stats = await repository.stats('web');
        expect(stats.cpuPercent, isNull);
        expect(stats.memoryPercent, isNull);
        expect(stats.memoryUsageBytes, 1572864);
        expect(stats.memoryLimitBytes, isNull);
        expect(stats.networkRxBytes, isNull);
        expect(stats.networkTxBytes, isNull);
      } finally {
        await repository.close();
      }
    });

    test('an unknown container is DockerNotFoundError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such container: web',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.stats('web'),
          throwsA(isA<DockerNotFoundError>()),
        );
      } finally {
        await repository.close();
      }
    });

    test('a daemon failure is DockerUnavailableError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.stats('web'),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
      }
    });
  });

  group('DockerRepository inspect', () {
    test('fetches a read-only inspect snapshot for the container', () async {
      final fake = _FakeDocker();
      fake.runResult = DockerCliResult(
        exitCode: 0,
        stdout: jsonEncode([
          {
            'Config': {
              'Env': ['FOO=bar', 'PATH=/usr/bin'],
              'Cmd': ['nginx', '-g', 'daemon off;'],
              'Entrypoint': ['docker-entrypoint.sh'],
            },
            'Mounts': [
              {'Type': 'volume', 'Source': 'web_data', 'Destination': '/data'},
              {
                'Type': 'bind',
                'Source': '/host/config',
                'Destination': '/config',
              },
            ],
            'NetworkSettings': {
              'Ports': {
                '80/tcp': [
                  {'HostIp': '0.0.0.0', 'HostPort': '8080'},
                ],
                '443/tcp': null,
              },
              'Networks': {
                'bridge': {'IPAddress': '172.17.0.2'},
                'custom': {'IPAddress': ''},
              },
            },
          },
        ]),
        stderr: '',
      );
      final repository = fake.bind();
      try {
        final inspect = await repository.inspect('web');
        expect(fake.runArgs.single, const ['inspect', 'web']);
        expect(
          inspect,
          const DockerInspect(
            ports: ['80/tcp -> 0.0.0.0:8080', '443/tcp'],
            volumes: ['web_data -> /data', '/host/config -> /config (bind)'],
            networks: ['bridge (172.17.0.2)', 'custom'],
            environment: ['FOO=bar', 'PATH=/usr/bin'],
            command: ['docker-entrypoint.sh', 'nginx', '-g', 'daemon off;'],
          ),
        );
      } finally {
        await repository.close();
      }
    });

    test('an unknown container is DockerNotFoundError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Error response from daemon: No such container: web',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.inspect('web'),
          throwsA(isA<DockerNotFoundError>()),
        );
      } finally {
        await repository.close();
      }
    });

    test('a daemon failure is DockerUnavailableError', () async {
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.inspect('web'),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
      }
    });
  });

  group('parseDockerInspect', () {
    test('malformed or empty output is an empty snapshot', () {
      expect(parseDockerInspect(''), const DockerInspect());
      expect(parseDockerInspect('not json'), const DockerInspect());
      expect(parseDockerInspect('[]'), const DockerInspect());
      expect(
        parseDockerInspect(
          jsonEncode([
            {'Config': {}},
          ]),
        ),
        const DockerInspect(),
      );
    });

    test('entrypoint as a string and a binding without host ip', () {
      final inspect = parseDockerInspect(
        jsonEncode([
          {
            'Config': {
              'Entrypoint': '/entry',
              'Cmd': ['run'],
            },
            'NetworkSettings': {
              'Ports': {
                '80/tcp': [
                  {'HostIp': '', 'HostPort': '8080'},
                ],
              },
              'Networks': {'bridge': {}},
            },
          },
        ]),
      );
      expect(inspect.ports, ['80/tcp -> 8080']);
      expect(inspect.networks, ['bridge']);
      expect(inspect.command, ['/entry', 'run']);
    });
  });

  group('DockerRepository event watch', () {
    test('a clean die emits docker.container.stopped', () async {
      final fake = _FakeDocker();
      final child = _FakeProcess();
      fake.processes.add(child);
      final repository = fake.bind(watch: true);
      try {
        await _until(() => fake.spawnArgs.length == 1);
        expect(fake.spawnArgs.single, const [
          'events',
          '--filter',
          'type=container',
          '--format',
          '{{json .}}',
        ]);

        child.stdout.add(_dieEvent('web', '0'));
        await _until(() => fake.emitted.isNotEmpty);
        final event = jsonDecode(fake.emitted.single) as Map<String, Object?>;
        expect(event['type'], 'docker.container.stopped');
        expect(event['data'], {'name': 'web'});
      } finally {
        await repository.close();
      }
    });

    test(
      'a non-zero die emits docker.container.crashed with the exit code',
      () async {
        final fake = _FakeDocker();
        final child = _FakeProcess();
        fake.processes.add(child);
        final repository = fake.bind(watch: true);
        try {
          await _until(() => fake.spawnArgs.length == 1);

          child.stdout.add(_dieEvent('web', '137'));
          await _until(() => fake.emitted.isNotEmpty);
          final event = jsonDecode(fake.emitted.single) as Map<String, Object?>;
          expect(event['type'], 'docker.container.crashed');
          expect(event['data'], {'name': 'web', 'exitCode': 137});
        } finally {
          await repository.close();
        }
      },
    );

    test(
      'a die/kill/stop event is captured in the lifecycle log (issue #814)',
      () async {
        final fake = _FakeDocker();
        final child = _FakeProcess();
        fake.processes.add(child);
        final repository = fake.bind(watch: true);
        final lines = <String>[];
        dockerCliLogSink = lines.add;
        addTearDown(() => dockerCliLogSink = null);
        try {
          await _until(() => fake.spawnArgs.length == 1);

          child.stdout.add(_dieEvent('orb-x', '130'));
          child.stdout.add(_dieEvent('orb-y', '0', action: 'stop'));
          child.stdout.add(_dieEvent('orb-z', '130', action: 'kill'));
          await _until(() => lines.length == 3);

          expect(lines[0], contains('event=die'));
          expect(lines[0], contains('container=orb-x'));
          expect(lines[0], contains('exitCode=130'));
          expect(lines[1], contains('event=stop'));
          expect(lines[1], contains('container=orb-y'));
          expect(lines[2], contains('event=kill'));
          expect(lines[2], contains('container=orb-z'));
          // The fan-out is unchanged: the non-zero die still crashes.
          expect(fake.emitted, isNotEmpty);
        } finally {
          await repository.close();
        }
      },
    );

    test(
      'non-die actions, malformed lines, and nameless dies are ignored',
      () async {
        final fake = _FakeDocker();
        final child = _FakeProcess();
        fake.processes.add(child);
        final repository = fake.bind(watch: true);
        try {
          await _until(() => fake.spawnArgs.length == 1);

          child.stdout.add(_dieEvent('web', '0', action: 'update'));
          child.stdout.add('not json');
          child.stdout.add(
            jsonEncode({
              'Action': 'die',
              'Actor': {
                'Attributes': {'exitCode': '1'},
              },
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(fake.emitted, isEmpty);
        } finally {
          await repository.close();
        }
      },
    );

    test('the watch re-subscribes when the child exits', () async {
      final fake = _FakeDocker();
      final first = _FakeProcess();
      fake.processes.add(first);
      fake.processes.add(_FakeProcess());
      final repository = fake.bind(watch: true);
      try {
        await _until(() => fake.spawnArgs.length == 1);
        first.stdout.close(); // The daemon dropped the watch.
        await _until(
          () => fake.spawnArgs.length == 2,
          timeout: const Duration(seconds: 5),
        );
      } finally {
        await repository.close();
      }
    });

    test('a mid-stream stdout error kills the child and re-subscribes '
        '(issue #841)', () async {
      final fake = _FakeDocker();
      final first = _FakeProcess();
      fake.processes.add(first);
      fake.processes.add(_FakeProcess());
      final repository = fake.bind(watch: true);
      try {
        await _until(() => fake.spawnArgs.length == 1);

        // The pipe breaks mid-stream: the watch loop's `await for`
        // throws. The child must be killed on that exit path too, not
        // dropped — a leaked `docker events` process and its pipe file
        // descriptors drain the child's fd ceiling one reconnect
        // iteration at a time (the incident's leak shape).
        first.stdout.addError(StateError('the pipe broke mid-stream'));
        await _until(
          () => fake.spawnArgs.length == 2,
          timeout: const Duration(seconds: 5),
        );
        expect(
          first.killed,
          isTrue,
          reason: 'the errored child is killed, not dropped',
        );
      } finally {
        await repository.close();
      }
    });

    test('close kills the watch child and stops re-subscribing', () async {
      final fake = _FakeDocker();
      final child = _FakeProcess();
      fake.processes.add(child);
      final repository = fake.bind(watch: true);
      await _until(() => fake.spawnArgs.length == 1);
      await repository.close();
      expect(child.killed, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.spawnArgs.length, 1);
    });
  });

  group('parseContainerList', () {
    test('parses the CLI rows, taking the first of several names', () {
      final rows = parseContainerList(_psOutput);
      expect(rows, [
        const DockerContainer(
          name: 'web',
          image: 'nginx:latest',
          state: DockerState.running,
          uptime: '2 hours ago',
        ),
        const DockerContainer(
          name: 'db',
          image: 'postgres:16',
          state: DockerState.exited,
          uptime: null,
        ),
      ]);
    });

    test('skips malformed and blank lines', () {
      final rows = parseContainerList(
        'not json\n\n'
        '{"Names": "web", "Image": "nginx:latest", "State": "running", '
        '"RunningFor": "1 hour ago"}\n',
      );
      expect(rows, [
        const DockerContainer(
          name: 'web',
          image: 'nginx:latest',
          state: DockerState.running,
          uptime: '1 hour ago',
        ),
      ]);
    });

    test('an unknown state falls back to created', () {
      final rows = parseContainerList(
        '{"Names": "web", "Image": "img", "State": "time-traveling", '
        '"RunningFor": ""}\n',
      );
      expect(rows.single.state, DockerState.created);
    });

    test('empty output is no containers', () {
      expect(parseContainerList(''), isEmpty);
    });
  });

  posixSkipGroup('DockerRepository.host', () {
    // The host resolution scans the POSIX exec-bit PATH (`:` split,
    // mode & 0x49) and the fixture is an `sh` script chmod-755'd
    // (issue #539's skip family). The fake-seam groups above never skip.
    test('resolves the docker CLI on the given PATH', () async {
      final dir = await Directory.systemTemp.createTemp('oc-docker-host');
      try {
        final binary = File('${dir.path}/docker');
        await binary.writeAsString('#!/bin/sh\n');
        Process.runSync('chmod', ['755', binary.path]);
        final repository = await DockerRepository.host(path: dir.path);
        expect(repository, isNotNull);
        await repository?.close();
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('returns null when the docker CLI is absent', () async {
      final dir = await Directory.systemTemp.createTemp('oc-docker-none');
      try {
        expect(await DockerRepository.host(path: dir.path), isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  posixSkipGroup('findHostDocker', () {
    // The exec-bit PATH scan internals (issue #539's skip family).
    test('skips non-executable files and keeps going', () async {
      final dir = await Directory.systemTemp.createTemp('oc-docker-exec');
      try {
        final binary = File('${dir.path}/docker');
        await binary.writeAsString('#!/bin/sh\n');
        Process.runSync('chmod', ['644', binary.path]);
        expect(await findHostDocker(path: dir.path), isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('returns null when nothing matches', () async {
      expect(
        await findHostDocker(path: '/definitely/not/a/path-$_pid'),
        isNull,
      );
    });
  });

  posixSkipGroup('docker CLI argv logging (issue #814)', () {
    // The host run/spawn chokepoint spawns a real child, so this leg needs the
    // POSIX exec-bit PATH scan internals (issue #539's skip family).
    test('a docker CLI call made by the bridge produces a log line', () async {
      final dir = await Directory.systemTemp.createTemp('oc-docker-argv-log');
      try {
        final binary = File('${dir.path}/docker');
        await binary.writeAsString('#!/bin/sh\nexit 0\n');
        Process.runSync('chmod', ['755', binary.path]);
        final lines = <String>[];
        dockerCliLogSink = lines.add;
        addTearDown(() => dockerCliLogSink = null);
        final repository = await DockerRepository.host(path: dir.path);
        expect(repository, isNotNull);
        await repository!.stop('orb-x');
        expect(lines, hasLength(1));
        expect(lines.single, contains('docker-cli'));
        expect(lines.single, contains('stop orb-x'));
        expect(lines.single, contains('target=orb-x'));
        await repository.close();
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('findComposeFile', () {
    test('finds the compose file in the directory', () async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-file');
      try {
        final file = File('${dir.path}/docker-compose.yml');
        await file.writeAsString('services: {}\n');
        expect(DockerRepository.findComposeFile(dir.path), file.path);
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('returns null when no compose file is present', () async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-none');
      try {
        expect(DockerRepository.findComposeFile(dir.path), isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('parseComposeServices', () {
    test('merges the creatable names with their live state', () {
      const psOutput = '''
{"Service": "web", "Name": "proj-web-1", "Image": "nginx:latest", "State": "running"}
{"Service": "db", "Name": "proj-db-1", "Image": "postgres:16", "State": "exited"}
''';
      final services = parseComposeServices(
        configServices: ['web', 'db', 'cache'],
        psOutput: psOutput,
      );
      expect(services, [
        const ComposeService(
          name: 'web',
          state: DockerState.running,
          image: 'nginx:latest',
          container: 'proj-web-1',
        ),
        const ComposeService(
          name: 'db',
          state: DockerState.exited,
          image: 'postgres:16',
          container: 'proj-db-1',
        ),
        // `cache` is creatable but never created: no live row.
        const ComposeService(name: 'cache', state: null),
      ]);
    });
  });

  group('parseDockerStats', () {
    test('parses decimal and binary byte units and percents', () {
      final stats = parseDockerStats(
        '{"CPUPerc": "0.00%", "MemPerc": "1.5%", '
        '"MemUsage": "512KiB / 1GiB", "NetIO": "0B / 2MB"}\n',
      );
      expect(
        stats,
        const DockerStats(
          cpuPercent: 0,
          memoryUsageBytes: 524288,
          memoryLimitBytes: 1073741824,
          memoryPercent: 1.5,
          networkRxBytes: 0,
          networkTxBytes: 2000000,
        ),
      );
    });

    test('malformed or empty output is all unknowns', () {
      const unknown = DockerStats();
      expect(parseDockerStats(''), unknown);
      expect(parseDockerStats('not json'), unknown);
      expect(
        parseDockerStats('{"CPUPerc": "garbage", "MemUsage": "???"}'),
        unknown,
      );
    });
  });

  group('DockerRepository.composeProjects', () {
    Future<Directory> repo() async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-repo');
      await File('${dir.path}/docker-compose.yml')
          .writeAsString('services: {}\n');
      return dir;
    }

    test('skips directories without a compose file', () async {
      final withCompose = await repo();
      final without = await Directory.systemTemp.createTemp('oc-compose-skip');
      final fake = _FakeDocker();
      fake.runResults
        ..add(const DockerCliResult(exitCode: 0, stdout: 'web\n', stderr: ''))
        ..add(const DockerCliResult(exitCode: 0, stdout: '', stderr: ''));
      final repository = fake.bind();
      try {
        final projects = await repository.composeProjects([
          without.path,
          withCompose.path,
        ]);
        expect(projects, hasLength(1));
        expect(projects.single.path, withCompose.path);
        // Only the directory with a compose file ran docker.
        expect(fake.runWorkingDirs, [withCompose.path, withCompose.path]);
      } finally {
        await repository.close();
        await withCompose.delete(recursive: true);
        await without.delete(recursive: true);
      }
    });

    test('reports the project with its services and live state', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResults
        ..add(
          const DockerCliResult(exitCode: 0, stdout: 'web\ndb\n', stderr: ''),
        )
        ..add(
          const DockerCliResult(
            exitCode: 0,
            stdout: '{"Service": "db", "Name": "x-db-1", "Image": "alpine", "State": "exited"}\n',
            stderr: '',
          ),
        );
      final repository = fake.bind();
      try {
        final projects = await repository.composeProjects([dir.path]);
        final project = projects.single;
        expect(project.path, dir.path);
        expect(project.project, _basename(dir.path));
        expect(project.id, ComposeProject.encodeId(dir.path));
        expect(project.services, [
          const ComposeService(name: 'web', state: null),
          const ComposeService(
            name: 'db',
            state: DockerState.exited,
            image: 'alpine',
            container: 'x-db-1',
          ),
        ]);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('a config failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResults.add(
        const DockerCliResult(
          exitCode: 1,
          stdout: '',
          stderr: 'cannot connect to the daemon',
        ),
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeProjects([dir.path]),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });
  });

  group('DockerRepository compose actions', () {
    Future<Directory> repo() async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-act');
      await File('${dir.path}/docker-compose.yml')
          .writeAsString('services: {}\n');
      return dir;
    }

    test('up the whole project', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeUp(dir.path);
        expect(fake.runArgs.single, const ['compose', 'up', '-d']);
        expect(fake.runWorkingDirs.single, dir.path);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('up one service', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeUp(dir.path, services: ['web']);
        expect(fake.runArgs.single, const ['compose', 'up', '-d', 'web']);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('down the whole project removes containers and networks', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeDown(dir.path);
        expect(fake.runArgs.single, const ['compose', 'down']);
        expect(fake.runWorkingDirs.single, dir.path);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('down one service', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeDown(dir.path, services: ['web']);
        expect(fake.runArgs.single, const ['compose', 'down', 'web']);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('down without a compose file is ComposeNotFoundError', () async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-none');
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeDown(dir.path),
          throwsA(isA<ComposeNotFoundError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('a down failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'no such service',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeDown(dir.path),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('recreate one service rebuilds and restarts it', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeRecreate(dir.path, services: ['web']);
        expect(fake.runArgs.single, const [
          'compose',
          'up',
          '-d',
          '--build',
          '--force-recreate',
          'web',
        ]);
        expect(fake.runWorkingDirs.single, dir.path);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('recreate the whole project rebuilds and restarts it', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeRecreate(dir.path);
        expect(fake.runArgs.single, const [
          'compose',
          'up',
          '-d',
          '--build',
          '--force-recreate',
        ]);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('pull updates the project images', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composePull(dir.path);
        expect(fake.runArgs.single, const ['compose', 'pull']);
        expect(fake.runWorkingDirs.single, dir.path);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('pull one service updates its image', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composePull(dir.path, services: ['web']);
        expect(fake.runArgs.single, const ['compose', 'pull', 'web']);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('recreate without a compose file is ComposeNotFoundError', () async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-none');
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeRecreate(dir.path, services: ['web']),
          throwsA(isA<ComposeNotFoundError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('pull without a compose file is ComposeNotFoundError', () async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-none');
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composePull(dir.path),
          throwsA(isA<ComposeNotFoundError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('a recreate failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'no such service',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeRecreate(dir.path, services: ['web']),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('a pull failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'cannot connect to the daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composePull(dir.path),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test(
      'prune removes only this project\'s unused volumes and networks',
      () async {
        final dir = await repo();
        final fake = _FakeDocker();
        final repository = fake.bind();
        try {
          await repository.composePrune(dir.path);
          final filter =
              'label=com.docker.compose.project=${_basename(dir.path)}';
          expect(fake.runArgs, [
            ['volume', 'prune', '--force', '--all', '--filter', filter],
            ['network', 'prune', '--force', '--filter', filter],
          ]);
          // Both prunes carry the project label filter: no global prune.
          expect(fake.runArgs.every((argv) => argv.contains(filter)), isTrue);
          expect(fake.runWorkingDirs, [null, null]);
        } finally {
          await repository.close();
          await dir.delete(recursive: true);
        }
      },
    );

    test('prune without a compose file is ComposeNotFoundError', () async {
      final dir = await Directory.systemTemp.createTemp('oc-compose-none');
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composePrune(dir.path),
          throwsA(isA<ComposeNotFoundError>()),
        );
        expect(fake.runArgs, isEmpty);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('a volume prune failure stops before the network prune', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composePrune(dir.path),
          throwsA(isA<DockerUnavailableError>()),
        );
        expect(fake.runArgs, hasLength(1));
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('a network prune failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResults
        ..add(const DockerCliResult(exitCode: 0, stdout: '', stderr: ''))
        ..add(
          const DockerCliResult(
            exitCode: 1,
            stdout: '',
            stderr: 'Cannot connect to the Docker daemon',
          ),
        );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composePrune(dir.path),
          throwsA(isA<DockerUnavailableError>()),
        );
        expect(fake.runArgs, hasLength(2));
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test(
      'composeResources lists the project volumes and networks by label',
      () async {
        final dir = await repo();
        final fake = _FakeDocker();
        fake.runResults
          ..add(
            const DockerCliResult(
              exitCode: 0,
              stdout:
                  '{"Driver": "local", "Name": "proj-data", '
                  '"Mountpoint": "/var/lib/docker/volumes/proj-data/_data"}\n'
                  '{"Driver": "local", "Name": "proj-cache"}\n',
              stderr: '',
            ),
          )
          ..add(
            const DockerCliResult(
              exitCode: 0,
              stdout:
                  '{"ID": "abc", "Name": "proj_default", '
                  '"Driver": "bridge", "Scope": "local"}\n',
              stderr: '',
            ),
          );
        final repository = fake.bind();
        try {
          final resources = await repository.composeResources(dir.path);
          final filter =
              'label=com.docker.compose.project=${_basename(dir.path)}';
          expect(fake.runArgs, [
            ['volume', 'ls', '--filter', filter, '--format', '{{json .}}'],
            ['network', 'ls', '--filter', filter, '--format', '{{json .}}'],
          ]);
          expect(
            resources,
            const ComposeResources(
              volumes: ['proj-data', 'proj-cache'],
              networks: ['proj_default'],
            ),
          );
        } finally {
          await repository.close();
          await dir.delete(recursive: true);
        }
      },
    );

    test(
      'composeResources without a compose file is ComposeNotFoundError',
      () async {
        final dir = await Directory.systemTemp.createTemp('oc-compose-none');
        final fake = _FakeDocker();
        final repository = fake.bind();
        try {
          await expectLater(
            repository.composeResources(dir.path),
            throwsA(isA<ComposeNotFoundError>()),
          );
          expect(fake.runArgs, isEmpty);
        } finally {
          await repository.close();
          await dir.delete(recursive: true);
        }
      },
    );

    test('a composeResources CLI failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Cannot connect to the Docker daemon',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeResources(dir.path),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test('stop the services', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      final repository = fake.bind();
      try {
        await repository.composeStop(dir.path, services: ['db', 'web']);
        expect(fake.runArgs.single, const ['compose', 'stop', 'db', 'web']);
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });

    test(
      'a directory without a compose file is ComposeNotFoundError',
      () async {
        final dir = await Directory.systemTemp.createTemp('oc-compose-none');
        final fake = _FakeDocker();
        final repository = fake.bind();
        try {
          await expectLater(
            repository.composeUp(dir.path),
            throwsA(isA<ComposeNotFoundError>()),
          );
        } finally {
          await repository.close();
          await dir.delete(recursive: true);
        }
      },
    );

    test('a compose failure is DockerUnavailableError', () async {
      final dir = await repo();
      final fake = _FakeDocker();
      fake.runResult = const DockerCliResult(
        exitCode: 1,
        stdout: '',
        stderr: 'no such service',
      );
      final repository = fake.bind();
      try {
        await expectLater(
          repository.composeStop(dir.path),
          throwsA(isA<DockerUnavailableError>()),
        );
      } finally {
        await repository.close();
        await dir.delete(recursive: true);
      }
    });
  });
}

/// The directory's basename as the repository derives the compose project name
/// (lower-cased; splits on `/` and `\` alike so a Windows temp path yields the
/// directory name, not the whole path).
String _basename(String path) {
  final trimmed = path.replaceAll(r'\', '/');
  return trimmed.split('/').last.toLowerCase();
}

final int _pid = Random().nextInt(1 << 30);
