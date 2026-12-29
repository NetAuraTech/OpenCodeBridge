import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/docker/docker_cli_log.dart';

/// The docker observability log seam (issue #814): the argv / lifecycle log
/// lines and the target extraction. The seam is additive observability, so the
/// tests pin the line shapes and the routing without touching any command
/// behavior.
void main() {
  group('dockerCliTarget', () {
    test('names the container for the attribution-critical commands', () {
      expect(dockerCliTarget(['stop', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['rm', '-f', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['kill', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['kill', '--signal', 'INT', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['start', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['restart', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['inspect', 'orb-x']), 'orb-x');
      expect(dockerCliTarget(['logs', '--follow', 'orb-x']), 'orb-x');
      expect(
        dockerCliTarget([
          'stats',
          '--no-stream',
          '--format',
          '{{json .}}',
          'orb-x',
        ]),
        'orb-x',
      );
    });

    test('skips a flag value so it is never mistaken for the target', () {
      // `--format` consumes `{{json .}}`; the target is the next positional.
      expect(
        dockerCliTarget(['inspect', '--format', '{{.State.Status}}', 'orb-x']),
        'orb-x',
      );
      // `-f` on `rm` is a boolean flag (force), not a value flag.
      expect(dockerCliTarget(['rm', '-f', 'orb-x']), 'orb-x');
    });

    test('is null for host-wide and resource commands', () {
      expect(dockerCliTarget(['ps', '-a', '--format', '{{json .}}']), isNull);
      expect(
        dockerCliTarget([
          'events',
          '--filter',
          'type=container',
          '--format',
          '{{json .}}',
        ]),
        isNull,
      );
      expect(dockerCliTarget(['volume', 'rm', 'vol']), isNull);
      expect(dockerCliTarget(['network', 'ls']), isNull);
      expect(dockerCliTarget(['compose', 'up', '-d']), isNull);
      expect(dockerCliTarget(['image', 'inspect', 'tag']), isNull);
      expect(dockerCliTarget([]), isNull);
      expect(dockerCliTarget(['ps']), isNull);
    });
  });

  group('formatDockerCliLog', () {
    test('carries the timestamp, the binary, the argv, and the target', () {
      final at = DateTime.utc(2026, 12, 29, 12, 34, 56, 789);
      expect(
        formatDockerCliLog(
          binary: '/usr/bin/docker',
          argv: ['stop', 'orb-x'],
          at: at,
        ),
        '${at.toIso8601String()} docker-cli binary=/usr/bin/docker '
        'argv="stop orb-x" target=orb-x',
      );
    });

    test('marks a command with no single target with a dash', () {
      final at = DateTime.utc(2026, 12, 29, 12, 34, 56);
      expect(
        formatDockerCliLog(
          binary: '/usr/bin/docker',
          argv: ['ps', '-a'],
          at: at,
        ),
        '${at.toIso8601String()} docker-cli binary=/usr/bin/docker '
        'argv="ps -a" target=-',
      );
    });
  });

  group('formatDockerContainerEventLog', () {
    test('carries the timestamp, action, container, id, and exit code', () {
      final at = DateTime.utc(2026, 12, 29, 12, 34, 56);
      expect(
        formatDockerContainerEventLog(
          action: 'die',
          actorId: 'abc123',
          name: 'orb-x',
          exitCode: '130',
          at: at,
        ),
        '${at.toIso8601String()} docker-container event=die '
        'container=orb-x id=abc123 exitCode=130',
      );
    });

    test('adds the signal only when Docker exposes it', () {
      final at = DateTime.utc(2026, 12, 29, 12, 34, 56);
      expect(
        formatDockerContainerEventLog(
          action: 'kill',
          name: 'orb-x',
          exitCode: '130',
          signal: '2',
          at: at,
        ),
        '${at.toIso8601String()} docker-container event=kill '
        'container=orb-x id=- exitCode=130 signal=2',
      );
      expect(
        formatDockerContainerEventLog(
          action: 'stop',
          name: 'orb-x',
          exitCode: '0',
          at: at,
        ),
        '${at.toIso8601String()} docker-container event=stop '
        'container=orb-x id=- exitCode=0',
      );
    });

    test('keeps the unknown fields as dashes rather than fabricating them', () {
      final at = DateTime.utc(2026, 12, 29, 12, 34, 56);
      expect(
        formatDockerContainerEventLog(action: 'die', at: at),
        '${at.toIso8601String()} docker-container event=die '
        'container=- id=- exitCode=-',
      );
    });
  });

  group('the log sink routing', () {
    test('a docker CLI invocation lands on the sink as one line', () {
      final lines = <String>[];
      dockerCliLogSink = lines.add;
      addTearDown(() => dockerCliLogSink = null);
      logDockerCliInvocation(
        binary: '/usr/bin/docker',
        argv: ['rm', '-f', 'orb-x'],
        at: DateTime.utc(2026, 12, 29),
      );
      expect(lines, hasLength(1));
      expect(lines.single, contains('docker-cli'));
      expect(lines.single, contains('rm -f orb-x'));
      expect(lines.single, contains('target=orb-x'));
    });

    test('a container lifecycle event lands on the sink as one line', () {
      final lines = <String>[];
      dockerCliLogSink = lines.add;
      addTearDown(() => dockerCliLogSink = null);
      logDockerContainerEvent(
        action: 'kill',
        name: 'orb-x',
        exitCode: '130',
        at: DateTime.utc(2026, 12, 29),
      );
      expect(lines, hasLength(1));
      expect(lines.single, contains('docker-container'));
      expect(lines.single, contains('event=kill'));
      expect(lines.single, contains('container=orb-x'));
      expect(lines.single, contains('exitCode=130'));
    });

    test('the sink defaults to null so production routes to developer.log', () {
      // No sink set: the line goes to developer.log (not captured here). The
      // call must not throw, which is the production path's contract.
      dockerCliLogSink = null;
      expect(
        () => logDockerCliInvocation(binary: 'docker', argv: ['stop', 'orb-x']),
        returnsNormally,
      );
    });
  });
}
