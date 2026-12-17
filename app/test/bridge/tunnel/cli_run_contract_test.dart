import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/cli_run_contract.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli_contract.dart';

/// A fake CLI child replaying a fixed answer (the `FakeCliProcess` pattern
/// of the tunnel tests): the exit code plus the stdout/stderr payloads.
class FakeCliProcess implements CliProcess {
  FakeCliProcess({this.code = 0, this.out = '', this.err = ''});

  final int code;
  final String out;
  final String err;

  final Completer<int> _exited = Completer<int>();

  @override
  int get pid => 8101;

  @override
  Future<int> get exitCode {
    Future<void>.delayed(const Duration(milliseconds: 1))
        .then((_) => _exited.complete(code));
    return _exited.future;
  }

  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode(out));

  @override
  Stream<List<int>> get stderr => Stream.value(utf8.encode(err));

  @override
  bool kill() {
    if (!_exited.isCompleted) _exited.complete(code);
    return true;
  }
}

/// A fake CLI child that never exits (the timeout path).
class HangingCliProcess implements CliProcess {
  @override
  int get pid => 8102;

  @override
  Future<int> get exitCode => Completer<int>().future;

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  bool killed = false;

  @override
  bool kill() {
    killed = true;
    return true;
  }
}

void main() {
  late List<List<String>> argvs;

  setUp(() {
    argvs = [];
  });

  group('runCli', () {
    test('spawns through the seam, joins stdout/stderr, and produces a '
        'CliRun with the exit code', () async {
      final runner = CliRunRunner(
        spawner: (List<String> argv) async {
          argvs.add(argv);
          return FakeCliProcess(code: 0, out: 'hello', err: 'warn');
        },
      );

      final run = await runner.run(['tailscale', 'status']);

      expect(argvs, [
        ['tailscale', 'status'],
      ]);
      expect(run.exitCode, 0);
      expect(run.stdout, 'hello');
      expect(run.stderr, 'warn');
      expect(run.success, isTrue);
    });

    test('honors the timeout and kills the child on timeout', () async {
      final child = HangingCliProcess();
      final runner = CliRunRunner(
        spawner: (List<String> argv) async => child,
        timeout: const Duration(milliseconds: 50),
      );

      await expectLater(
        runner.run(['tailscale', 'serve']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );

      expect(child.killed, isTrue);
    });

    test('uses the default timeout when none is specified', () async {
      final runner = CliRunRunner(
        spawner: (List<String> argv) async =>
            FakeCliProcess(code: 42, out: 'x', err: 'y'),
      );

      final run = await runner.run(['tailscale', 'status']);

      expect(run.exitCode, 42);
      expect(run.stdout, 'x');
      expect(run.stderr, 'y');
    });

    test('the firstOutputLine getter works on the produced CliRun', () async {
      final runner = CliRunRunner(
        spawner: (List<String> argv) async =>
            FakeCliProcess(code: 1, out: '', err: 'Error: boom'),
      );

      final run = await runner.run(['tailscale', 'serve']);

      expect(run.firstOutputLine, 'Error: boom');
      expect(run.success, isFalse);
    });

    test('custom timeoutMessage is thrown on timeout', () async {
      final child = HangingCliProcess();
      final runner = CliRunRunner(
        spawner: (List<String> argv) async => child,
        timeout: const Duration(milliseconds: 50),
        timeoutMessage: 'the elevation request timed out',
      );

      await expectLater(
        runner.run(['pkexec', 'tailscale', 'serve']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            equals('the elevation request timed out'),
          ),
        ),
      );

      expect(child.killed, isTrue);
    });

    test('killOnTimeout: false leaves the child alive on timeout', () async {
      final child = HangingCliProcess();
      final runner = CliRunRunner(
        spawner: (List<String> argv) async => child,
        timeout: const Duration(milliseconds: 50),
        killOnTimeout: false,
      );

      await expectLater(
        runner.run(['tailscale', 'up']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );

      expect(child.killed, isFalse);
    });
  });

  group('runStreaming', () {
    test(
      'streams output through the callbacks and produces the CliRun',
      () async {
        final stdoutChunks = <String>[];
        final stderrChunks = <String>[];

        final runner = CliRunRunner(
          spawner: (List<String> argv) async => FakeCliProcess(
            code: 0,
            out:
                'To authorize, use this link:\n\n'
                '    https://login.tailscale.com/a/g9d648318fbd5aadc\n\n'
                'Your existing preferences will be retained.\n',
            err: '',
          ),
        );

        final run = await runner.runStreaming(
          ['tailscale', 'up'],
          onStdout: (chunk) => stdoutChunks.add(chunk),
          onStderr: (chunk) => stderrChunks.add(chunk),
        );

        expect(run.exitCode, 0);
        expect(run.stdout, contains('https://login.tailscale.com/a/'));
        expect(run.stderr, isEmpty);
        expect(stdoutChunks, isNotEmpty);
        // An empty stderr payload may stream as zero chunks on one platform
        // seam and as a single empty chunk on another (the Windows CI run);
        // the contract is that no non-empty chunk ever reaches onStderr.
        expect(stderrChunks.where((chunk) => chunk.isNotEmpty), isEmpty);
      },
    );

    test('the login URL is captured mid-run through the callbacks', () async {
      // The measured 1.106.6 stderr shape: the URL appears on stderr while
      // stdout stays empty — the callback observes it mid-run (the
      // install-flow login's browser-open seam, #686).
      final capturedUrls = <String>[];
      final loginUrlPattern = RegExp(r'https://\S+');

      final runner = CliRunRunner(
        spawner: (List<String> argv) async => FakeCliProcess(
          code: 0,
          out: '',
          err:
              '\nTo authenticate, visit:\n\n'
              '\thttps://login.tailscale.com/a/ge84461eb14ed61da\n\n',
        ),
      );

      final run = await runner.runStreaming(
        ['tailscale', 'up'],
        onStderr: (chunk) {
          final match = loginUrlPattern.firstMatch(chunk);
          if (match != null) capturedUrls.add(match.group(0)!);
        },
      );

      expect(capturedUrls, ['https://login.tailscale.com/a/ge84461eb14ed61da']);
      expect(run.exitCode, 0);
    });

    test('honors the timeout and kills the child on timeout', () async {
      final child = HangingCliProcess();
      final runner = CliRunRunner(
        spawner: (List<String> argv) async => child,
        timeout: const Duration(milliseconds: 50),
      );

      await expectLater(
        runner.runStreaming(['tailscale', 'up']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );

      expect(child.killed, isTrue);
    });

    test('killOnTimeout: false leaves the child alive on timeout', () async {
      final child = HangingCliProcess();
      final runner = CliRunRunner(
        spawner: (List<String> argv) async => child,
        timeout: const Duration(milliseconds: 50),
        killOnTimeout: false,
      );

      await expectLater(
        runner.runStreaming(['tailscale', 'up']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );

      expect(child.killed, isFalse);
    });
  });
}
