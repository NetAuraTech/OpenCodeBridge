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
  group('cliRunRunner', () {
    test(
      'the factory produces a CliRunContract that runs through the seam',
      () async {
        final runner = cliRunRunner(
          spawner: (List<String> argv) async =>
              FakeCliProcess(code: 0, out: 'hello', err: 'warn'),
          timeout: const Duration(seconds: 5),
          killOnTimeout: true,
        );

        expect(runner, isA<CliRunContract>());

        final run = await runner.run(['tailscale', 'status']);

        expect(run.exitCode, 0);
        expect(run.stdout, 'hello');
        expect(run.stderr, 'warn');
        expect(run.success, isTrue);
      },
    );

    test('killOnTimeout: false (the client install flow\'s exact path) '
        'leaves the child alive on timeout', () async {
      final child = HangingCliProcess();
      final runner = cliRunRunner(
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

    test('killOnTimeout: true kills the child on timeout', () async {
      final child = HangingCliProcess();
      final runner = cliRunRunner(
        spawner: (List<String> argv) async => child,
        timeout: const Duration(milliseconds: 50),
        killOnTimeout: true,
      );

      await expectLater(
        runner.run(['tailscale', 'status']),
        throwsA(isA<CliError>()),
      );

      expect(child.killed, isTrue);
    });
  });
}
