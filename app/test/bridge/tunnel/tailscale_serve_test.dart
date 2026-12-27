import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/root_elevation.dart';
import 'package:opencodebridge/bridge/tunnel/tailscale_serve.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli_contract.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// A fake CLI child replaying a fixed answer (the `FakeCliProcess` pattern
/// of the tunnel tests): the exit code plus the stdout/stderr payloads.
class FakeServeCliProcess implements CliProcess {
  FakeServeCliProcess({this.code = 0, this.out = '', this.err = ''});

  final int code;
  final String out;
  final String err;

  final Completer<int> _exited = Completer<int>();

  @override
  int get pid => 9201;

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

/// The probe's measured operator-denial shape (`docs/research/
/// tailscale-serve-probe.md` §1.1): "Access denied: serve config denied"
/// plus the one-time-fix hint. The values are fictional — the real ones
/// live in the probe doc, never in tests.
const String kDeniedOutput =
    'Access denied: serve config denied\n'
    'Use `sudo tailscale serve …` or `sudo tailscale set --operator=\$USER` once';

/// The probe's measured "serve configured" shape: the handler list under
/// "Available within your tailnet" (fictional host).
const String kConfiguredOutput =
    'Available within your tailnet:\n'
    '    https://test-host.tailnet-test.ts.net/  '
    '|-- proxy http://127.0.0.1:48201';

/// The probe's measured empty shape: `tailscale serve status` with no
/// config.
const String kNoServeConfigOutput = 'No serve config';

/// A scripted [RootElevator] fake: records the requests, answers with the
/// scripted outcome (and the run the "elevated command" produced).
class FakeRootElevator implements RootElevator {
  FakeRootElevator({
    this.outcome = RootElevationOutcome.granted,
    this.run,
    this.throwOnRequest = false,
  });

  final RootElevationOutcome outcome;
  final CliRun? run;
  final bool throwOnRequest;

  final List<RootElevationRequest> requests = [];

  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    requests.add(request);
    if (throwOnRequest) {
      throw const CliError('the elevation request failed');
    }
    return RootElevationResult(outcome: outcome, run: run);
  }
}

void main() {
  late List<List<String>> argvs;

  setUp(() {
    argvs = [];
  });

  /// A controller whose spawner records the argvs and replays [child] for
  /// every spawn.
  TailscaleServeController controllerWith(
    FakeServeCliProcess child, {
    RootElevator? elevator,
    int bridgePort = 48201,
  }) {
    return TailscaleServeController(
      spawner: (List<String> argv) async {
        argvs.add(argv);
        return child;
      },
      elevator: elevator,
      bridgePort: bridgePort,
      timeout: const Duration(milliseconds: 100),
    );
  }

  group('configure', () {
    test('drives `tailscale serve --bg --https=443 --yes <port>` through the '
        'spawner seam', () async {
      final state = await controllerWith(
        FakeServeCliProcess(out: kConfiguredOutput),
      ).configure();

      expect(argvs, [
        ['tailscale', 'serve', '--bg', '--https=443', '--yes', '48201'],
      ]);
      expect(state, TunnelServeState.active);
    });

    test('the bridge port is the positional argument', () async {
      await controllerWith(
        FakeServeCliProcess(out: kConfiguredOutput),
        bridgePort: 49000,
      ).configure();

      expect(argvs.single.last, '49000');
    });

    test('a non-zero, non-denial failure is a sanitized TailscaleServeError '
        '(#777)', () async {
      await expectLater(
        controllerWith(
          FakeServeCliProcess(code: 1, err: 'Error: invalid argument format'),
        ).configure(),
        throwsA(
          isA<TailscaleServeError>()
              .having(
                (e) => e.message,
                'message',
                TunnelDiagnosticCategory.nonzeroExit.guidance,
              )
              .having(
                (e) => e.category,
                'category',
                TunnelDiagnosticCategory.nonzeroExit,
              ),
        ),
      );
    });

    test('a failure carrying a token never returns the token (#777)', () async {
      await expectLater(
        controllerWith(
          FakeServeCliProcess(code: 1, err: 'Error: token=SECRET123'),
        ).configure(),
        throwsA(
          isA<TailscaleServeError>().having(
            (e) => e.message,
            'message',
            isNot(contains('SECRET123')),
          ),
        ),
      );
    });

    group('the operator denial (the probe\'s measured shape)', () {
      test('without an elevation seam: denied, and the guidance carries the '
          'exact one-time fix', () async {
        // The denial, then the probe (the view re-runs the CLI: the scripted
        // sequence replays the denial for the configure and the empty shape
        // for the probe).
        final controller = _SequenceController([
          FakeServeCliProcess(code: 1, err: kDeniedOutput),
          FakeServeCliProcess(out: kNoServeConfigOutput),
        ]);

        final state = await controller.configure();
        expect(state, TunnelServeState.denied);

        // The guidance says exactly what to run.
        final view = await controller.view(
          magicDnsName: 'test-host.tailnet-test.ts.net.',
        );
        expect(view.state, TunnelServeState.denied);
        expect(view.guidance, contains(r'sudo tailscale set --operator=$USER'));
      });

      test('with the elevation seam granted: the elevated command runs and '
          'the configure applies', () async {
        final elevator = FakeRootElevator(
          run: const CliRun(exitCode: 0, stdout: kConfiguredOutput, stderr: ''),
        );
        final controller = controllerWith(
          FakeServeCliProcess(code: 1, err: kDeniedOutput),
          elevator: elevator,
        );

        final state = await controller.configure();
        expect(state, TunnelServeState.active);

        // The elevation request names the action and carries the plain
        // command (the fulfillment prepends its own wrapper).
        expect(elevator.requests, hasLength(1));
        expect(elevator.requests.single.reason, contains('tailscale serve'));
        expect(elevator.requests.single.argv, [
          'tailscale',
          'serve',
          '--bg',
          '--https=443',
          '--yes',
          '48201',
        ]);
      });

      test('with the elevation seam denied: the guidance is shown', () async {
        final elevator = FakeRootElevator(outcome: RootElevationOutcome.denied);
        final controller = _SequenceController([
          FakeServeCliProcess(code: 1, err: kDeniedOutput),
          FakeServeCliProcess(out: kNoServeConfigOutput),
        ], elevator: elevator);

        final state = await controller.configure();
        expect(state, TunnelServeState.denied);
        expect(elevator.requests, hasLength(1));

        final view = await controller.view(
          magicDnsName: 'test-host.tailnet-test.ts.net.',
        );
        expect(view.state, TunnelServeState.denied);
        expect(view.guidance, contains(r'sudo tailscale set --operator=$USER'));
      });

      test(
        'with the elevation seam unavailable: the guidance is shown',
        () async {
          final elevator = FakeRootElevator(
            outcome: RootElevationOutcome.unavailable,
          );
          final controller = _SequenceController([
            FakeServeCliProcess(code: 1, err: kDeniedOutput),
            FakeServeCliProcess(out: kNoServeConfigOutput),
          ], elevator: elevator);

          final state = await controller.configure();
          expect(state, TunnelServeState.denied);

          final view = await controller.view(
            magicDnsName: 'test-host.tailnet-test.ts.net.',
          );
          expect(view.state, TunnelServeState.denied);
          expect(view.guidance, isNotNull);
        },
      );

      test('an elevated run that fails on its own merits is the error the '
          'user gets (the consent was given)', () async {
        final elevator = FakeRootElevator(
          run: const CliRun(exitCode: 1, stdout: '', stderr: 'Error: boom'),
        );
        final controller = controllerWith(
          FakeServeCliProcess(code: 1, err: kDeniedOutput),
          elevator: elevator,
        );

        await expectLater(
          controller.configure(),
          throwsA(isA<TailscaleServeError>()),
        );
      });

      test(
        'an elevated run that is denied again falls back to the guidance',
        () async {
          final elevator = FakeRootElevator(
            run: const CliRun(exitCode: 1, stdout: '', stderr: kDeniedOutput),
          );
          final controller = _SequenceController([
            FakeServeCliProcess(code: 1, err: kDeniedOutput),
            FakeServeCliProcess(out: kNoServeConfigOutput),
          ], elevator: elevator);

          final state = await controller.configure();
          expect(state, TunnelServeState.denied);

          final view = await controller.view(
            magicDnsName: 'test-host.tailnet-test.ts.net.',
          );
          expect(view.state, TunnelServeState.denied);
          expect(
            view.guidance,
            contains(r'sudo tailscale set --operator=$USER'),
          );
        },
      );
    });
  });

  group('reset', () {
    test('drives `tailscale serve reset` through the spawner seam and the '
        'state returns to inactive', () async {
      final controller = controllerWith(FakeServeCliProcess());

      final state = await controller.reset();
      expect(state, TunnelServeState.inactive);
      expect(argvs, [
        ['tailscale', 'serve', 'reset'],
      ]);
    });

    test('a denied reset shows the guidance (the elevation offer runs '
        'first)', () async {
      final elevator = FakeRootElevator(outcome: RootElevationOutcome.denied);
      final controller = _SequenceController([
        FakeServeCliProcess(code: 1, err: kDeniedOutput),
        FakeServeCliProcess(out: kNoServeConfigOutput),
      ], elevator: elevator);

      final state = await controller.reset();
      expect(state, TunnelServeState.denied);
      expect(elevator.requests.single.reason, contains('reset'));

      final view = await controller.view(
        magicDnsName: 'test-host.tailnet-test.ts.net.',
      );
      expect(view.state, TunnelServeState.denied);
      expect(view.guidance, contains(r'sudo tailscale set --operator=$USER'));
    });
  });

  group('view (the report\'s serve state)', () {
    test('no serve config: inactive', () async {
      final controller = controllerWith(
        FakeServeCliProcess(out: kNoServeConfigOutput),
      );

      final view = await controller.view(
        magicDnsName: 'test-host.tailnet-test.ts.net.',
      );
      expect(view.state, TunnelServeState.inactive);
      expect(view.serveUrl, isNull);
      expect(argvs, [
        ['tailscale', 'serve', 'status'],
      ]);
    });

    test('a configured serve: active with the tailnet HTTPS URL (the '
        'MagicDNS name over https, the trailing dot trimmed)', () async {
      final controller = controllerWith(
        FakeServeCliProcess(out: kConfiguredOutput),
      );

      final view = await controller.view(
        magicDnsName: 'test-host.tailnet-test.ts.net.',
      );
      expect(view.state, TunnelServeState.active);
      expect(view.serveUrl, 'https://test-host.tailnet-test.ts.net');
    });

    test('a configured serve outranks a stale denial memory', () async {
      // First a denied configure (the memory records the guidance)…
      final controller = controllerWith(
        FakeServeCliProcess(code: 1, err: kDeniedOutput),
      );
      await controller.configure();
      // …then a probe that finds the serve configured (the user applied the
      // operator fix and configured through another channel): the probe
      // wins, and the memory clears.
      final configured = TailscaleServeController(
        spawner: (List<String> argv) async {
          argvs.add(argv);
          return FakeServeCliProcess(out: kConfiguredOutput);
        },
        timeout: const Duration(milliseconds: 100),
      );
      // (The memory is per-controller; this documents the probe-first rule
      // on a fresh controller: a configured serve is active, never denied.)
      final view = await configured.view(
        magicDnsName: 'test-host.tailnet-test.ts.net.',
      );
      expect(view.state, TunnelServeState.active);
      expect(view.serveUrl, 'https://test-host.tailnet-test.ts.net');
    });

    test('an applied configure clears the denial memory', () async {
      final controller = _SequenceController([
        // The denial, then the applied configure, then the probe.
        FakeServeCliProcess(code: 1, err: kDeniedOutput),
        FakeServeCliProcess(out: kConfiguredOutput),
        FakeServeCliProcess(out: kConfiguredOutput),
      ]);

      expect(await controller.configure(), TunnelServeState.denied);
      expect(await controller.configure(), TunnelServeState.active);
      final view = await controller.view(
        magicDnsName: 'test-host.tailnet-test.ts.net.',
      );
      expect(view.state, TunnelServeState.active);
      expect(view.guidance, isNull);
    });

    test(
      'a failed serve-status probe reads as not configured (the '
      'conservative answer) with the cli_missing diagnostic (#777)',
      () async {
        final controller = TailscaleServeController(
          spawner: (List<String> argv) async {
            argvs.add(argv);
            throw const ProcessException(
              'tailscale',
              <String>[],
              'not found',
              2,
            );
          },
          timeout: const Duration(milliseconds: 100),
        );

        final view = await controller.view(
          magicDnsName: 'test-host.tailnet-test.ts.net.',
        );
        expect(view.state, TunnelServeState.inactive);
        expect(view.diagnosticCategory, TunnelDiagnosticCategory.cliMissing);
        expect(
          view.diagnosticGuidance,
          TunnelDiagnosticCategory.cliMissing.guidance,
        );
      },
    );

    test('a non-zero serve-status probe reads as not configured with the '
        'nonzero_exit diagnostic (#777)', () async {
      final controller = controllerWith(
        FakeServeCliProcess(code: 1, err: 'cannot connect token=SECRET123'),
      );

      final view = await controller.view(
        magicDnsName: 'test-host.tailnet-test.ts.net.',
      );
      expect(view.state, TunnelServeState.inactive);
      expect(view.diagnosticCategory, TunnelDiagnosticCategory.nonzeroExit);
      expect(view.diagnosticGuidance, isNot(contains('SECRET123')));
    });
  });
}

/// A controller whose spawner replays a sequence of children, one per spawn
/// (the scripted-outcome pattern of the endpoint tests), with an optional
/// elevation seam.
class _SequenceController {
  _SequenceController(this.children, {this.elevator});

  final List<FakeServeCliProcess> children;
  final RootElevator? elevator;
  int _index = 0;

  Future<TunnelServeState> configure() => _controller.configure();
  Future<TunnelServeState> reset() => _controller.reset();

  Future<TunnelServeView> view({String? magicDnsName}) =>
      _controller.view(magicDnsName: magicDnsName);

  late final TailscaleServeController _controller = TailscaleServeController(
    spawner: (List<String> argv) async {
      final child = _index < children.length
          ? children[_index++]
          : children.last;
      return child;
    },
    elevator: elevator,
    timeout: const Duration(milliseconds: 100),
  );
}
