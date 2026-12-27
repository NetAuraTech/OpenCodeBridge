import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/root_elevation.dart';
import 'package:opencodebridge/bridge/tunnel/tailscale_daemon.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli_contract.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// A fake CLI child replaying a fixed answer (the `FakeCliProcess` pattern
/// of the tunnel tests): the exit code plus the stdout/stderr payloads.
class FakeDaemonCliProcess implements CliProcess {
  FakeDaemonCliProcess({this.code = 0, this.out = '', this.err = ''});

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

/// A scripted [RootElevator] fake: records the requests, answers with the
/// scripted outcome (and the run the "elevated command" produced) — the
/// `FakeRootElevator` pattern of the serve/elevation tests.
class FakeDaemonElevator implements RootElevator {
  FakeDaemonElevator({this.outcome = RootElevationOutcome.granted, this.run});

  final RootElevationOutcome outcome;
  final CliRun? run;

  final List<RootElevationRequest> requests = [];

  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    requests.add(request);
    return RootElevationResult(outcome: outcome, run: run);
  }
}

void main() {
  late List<List<String>> argvs;

  setUp(() {
    argvs = [];
  });

  TailscaleDaemonController controllerWith(
    FakeDaemonCliProcess child, {
    RootElevator? elevator,
  }) {
    return TailscaleDaemonController(
      spawner: (List<String> argv) async {
        argvs.add(argv);
        return child;
      },
      elevator: elevator,
      timeout: const Duration(milliseconds: 100),
    );
  }

  group('start', () {
    test('drives `tailscale up` through the spawner seam on success', () async {
      await controllerWith(FakeDaemonCliProcess()).start();

      expect(argvs, [
        ['tailscale', 'up'],
      ]);
    });

    test('a plain-run failure offers the on-demand elevation (explicit '
        'consent) and the elevated run applies', () async {
      final elevator = FakeDaemonElevator(
        run: const CliRun(exitCode: 0, stdout: '', stderr: ''),
      );

      await controllerWith(
        FakeDaemonCliProcess(code: 1, err: 'Access denied'),
        elevator: elevator,
      ).start();

      expect(argvs, [
        ['tailscale', 'up'],
      ]);
      expect(elevator.requests, hasLength(1));
      expect(elevator.requests.single.reason, contains('tailscale daemon'));
      expect(elevator.requests.single.argv, ['tailscale', 'up']);
    });

    test('a failure with no elevation seam is sanitized (#777)', () async {
      await expectLater(
        controllerWith(
          FakeDaemonCliProcess(code: 1, err: 'Error: token=SECRET123'),
        ).start(),
        throwsA(
          isA<TailscaleDaemonError>()
              .having((e) => e.message, 'message', isNot(contains('SECRET123')))
              .having(
                (e) => e.category,
                'category',
                TunnelDiagnosticCategory.nonzeroExit,
              ),
        ),
      );
    });

    test('a failure with the elevation consent withheld surfaces the CLI '
        'output (no silent escalation)', () async {
      final elevator = FakeDaemonElevator(outcome: RootElevationOutcome.denied);

      await expectLater(
        controllerWith(
          FakeDaemonCliProcess(code: 1, err: 'Access denied'),
          elevator: elevator,
        ).start(),
        throwsA(isA<TailscaleDaemonError>()),
      );
      expect(elevator.requests, hasLength(1));
    });

    test('an elevated run that fails on its own merits is the error the user '
        'gets (the consent was given)', () async {
      final elevator = FakeDaemonElevator(
        run: const CliRun(exitCode: 1, stdout: '', stderr: 'Error: boom'),
      );

      await expectLater(
        controllerWith(
          FakeDaemonCliProcess(code: 1, err: 'Access denied'),
          elevator: elevator,
        ).start(),
        throwsA(
          isA<TailscaleDaemonError>()
              .having((e) => e.message, 'message', isNot(contains('boom')))
              .having(
                (e) => e.category,
                'category',
                TunnelDiagnosticCategory.nonzeroExit,
              ),
        ),
      );
    });

    test('a spawn failure (no binary) is a sanitized TailscaleDaemonError '
        'with the cli_missing category (#777)', () async {
      final controller = TailscaleDaemonController(
        spawner: (List<String> argv) async {
          argvs.add(argv);
          throw const ProcessException('tailscale', <String>[], 'not found', 2);
        },
        timeout: const Duration(milliseconds: 100),
      );

      await expectLater(
        controller.start(),
        throwsA(
          isA<TailscaleDaemonError>().having(
            (e) => e.category,
            'category',
            TunnelDiagnosticCategory.cliMissing,
          ),
        ),
      );
    });
  });

  group('stop', () {
    test(
      'drives `tailscale down` through the spawner seam on success',
      () async {
        await controllerWith(FakeDaemonCliProcess()).stop();

        expect(argvs, [
          ['tailscale', 'down'],
        ]);
      },
    );

    test('a plain-run failure offers the on-demand elevation with the stop '
        'reason', () async {
      final elevator = FakeDaemonElevator(
        run: const CliRun(exitCode: 0, stdout: '', stderr: ''),
      );

      await controllerWith(
        FakeDaemonCliProcess(code: 1, err: 'Access denied'),
        elevator: elevator,
      ).stop();

      expect(argvs, [
        ['tailscale', 'down'],
      ]);
      expect(
        elevator.requests.single.reason,
        contains('stop the tailscale daemon'),
      );
      expect(elevator.requests.single.argv, ['tailscale', 'down']);
    });

    test(
      'the stop failure with no elevation seam is sanitized (#777)',
      () async {
        await expectLater(
          controllerWith(
            FakeDaemonCliProcess(
              code: 1,
              err: 'Error: token=SECRET123 cannot connect',
            ),
          ).stop(),
          throwsA(
            isA<TailscaleDaemonError>()
                .having(
                  (e) => e.message,
                  'message',
                  isNot(contains('SECRET123')),
                )
                .having(
                  (e) => e.category,
                  'category',
                  TunnelDiagnosticCategory.nonzeroExit,
                ),
          ),
        );
      },
    );
  });
}
