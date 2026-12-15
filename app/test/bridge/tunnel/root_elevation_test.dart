import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/root_elevation.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli_contract.dart';

/// A fake CLI child replaying a fixed answer (the `FakeCliProcess` pattern
/// of the tunnel tests).
class FakeElevationCliProcess implements CliProcess {
  FakeElevationCliProcess({this.code = 0, this.out = '', this.err = ''});

  final int code;
  final String out;
  final String err;

  final Completer<int> _exited = Completer<int>();

  @override
  int get pid => 9301;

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

void main() {
  late List<List<String>> argvs;

  setUp(() {
    argvs = [];
  });

  PkexecRootElevator elevatorWith(FakeElevationCliProcess child) {
    return PkexecRootElevator(
      spawner: (List<String> argv) async {
        argvs.add(argv);
        return child;
      },
      timeout: const Duration(milliseconds: 100),
    );
  }

  const request = RootElevationRequest(
    reason: 'configure tailscale serve for the bridge (port 48201)',
    argv: ['tailscale', 'serve', '--https=443', '--yes', '48201'],
  );

  test('runs the command under pkexec (the wrapper is prepended)', () async {
    final result = await elevatorWith(FakeElevationCliProcess())
        .request(request);

    expect(argvs, [
      ['pkexec', 'tailscale', 'serve', '--https=443', '--yes', '48201'],
    ]);
    expect(result.outcome, RootElevationOutcome.granted);
    expect(result.run, isNotNull);
    expect(result.run!.success, isTrue);
  });

  test('exit 126 (the dialog dismissed) is denied', () async {
    final result = await elevatorWith(FakeElevationCliProcess(code: 126))
        .request(request);

    expect(result.outcome, RootElevationOutcome.denied);
    expect(result.run, isNull);
  });

  test('exit 127 (the authentication failed) is denied', () async {
    final result = await elevatorWith(FakeElevationCliProcess(code: 127))
        .request(request);

    expect(result.outcome, RootElevationOutcome.denied);
    expect(result.run, isNull);
  });

  test(
    'the command\'s own non-zero exit is granted with the run attached '
    '(the consent was given; the command failed on its own merits)',
    () async {
      final result = await elevatorWith(
        FakeElevationCliProcess(code: 3, err: 'Error: boom'),
      ).request(request);

      expect(result.outcome, RootElevationOutcome.granted);
      expect(result.run, isNotNull);
      expect(result.run!.success, isFalse);
    },
  );

  test('a spawn failure (no pkexec on this host) is unavailable', () async {
    final elevator = PkexecRootElevator(
      spawner: (List<String> argv) async {
        argvs.add(argv);
        throw const ProcessException('pkexec', <String>[], 'not found', 2);
      },
      timeout: const Duration(milliseconds: 100),
    );

    final result = await elevator.request(request);
    expect(result.outcome, RootElevationOutcome.unavailable);
    expect(result.run, isNull);
  });
}
