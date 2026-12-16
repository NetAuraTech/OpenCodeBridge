/// The desktop Tailscale setup flow's tests (ADR-0014, ticket #657): the
/// four acceptance-criteria scenarios — the first-launch prompt
/// (shown/skipped), the install leg (accepted/denied), the
/// already-installed shortcut, and the login → configure completion —
/// driven through the fake-process seam (the `CliSpawner`/`CliRun` +
/// `RootElevator` + scripted-repository fakes the tunnel tests use).
///
/// The split follows the repo's own prior art: the flow's **choreography**
/// is pinned by direct `test()` calls over the fakes (the
/// `tailscale_serve_test.dart` pattern — the real zone resolves the
/// flow's async legs), and the dialog's **user-visible shapes** by
/// `testWidgets()` (the fake zone cannot settle a successful spawn while
/// the dialog's progress spinner animates — the widget tests pin the
/// shape transitions and the failure shapes, the unit tests the
/// choreography behind them).
///
/// Every host detail stays behind the three seams the AC names (the
/// injectable process seam, the on-demand root elevation, the bridge's
/// tunnel endpoints). The fixture values are fictional
/// (`test-host.tailnet-test.ts.net`, `100.100.100.100`) — the real ones
/// live nowhere in the tests.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/bridge/tunnel/operator_denial_contract.dart';
import 'package:opencodebridge/bridge/tunnel/root_elevation_contract.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli_contract.dart';
import 'package:opencodebridge/core/net/browser_opener.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';
import 'package:opencodebridge/tunnel/presentation/tailscale_setup.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';

/// A fake CLI child replaying a fixed answer (the `FakeServeCliProcess`
/// pattern of the tunnel tests): the exit code plus the stdout/stderr
/// payloads. [immediate] completes the exit future without a delay — the
/// widget tests use it so no pending timer outlives the test (the fake
/// zone cannot resolve the delayed future while the dialog's spinner
/// animates; the unit tests keep the delayed pattern).
class FakeSetupCliProcess implements CliProcess {
  FakeSetupCliProcess({this.code = 0, this.out = '', this.err = ''})
    : immediate = false;

  FakeSetupCliProcess.immediate({this.code = 0, this.out = '', this.err = ''})
    : immediate = true;

  final int code;
  final String out;
  final String err;

  /// Whether [exitCode] completes immediately (no fake-zone timer).
  final bool immediate;

  final Completer<int> _exited = Completer<int>();

  @override
  int get pid => 9401;

  @override
  Future<int> get exitCode {
    if (immediate) {
      if (!_exited.isCompleted) _exited.complete(code);
      return _exited.future;
    }
    Future<void>.delayed(const Duration(milliseconds: 1)).then((_) {
      if (!_exited.isCompleted) _exited.complete(code);
    });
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

/// A scripted [RootElevator] fake (the `FakeRootElevator` pattern): records
/// the requests, answers with the scripted outcome (and the run the
/// "elevated command" produced).
class FakeSetupElevator implements RootElevator {
  FakeSetupElevator({this.outcome = RootElevationOutcome.granted, this.run});

  final RootElevationOutcome outcome;
  final CliRun? run;

  final List<RootElevationRequest> requests = [];

  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    requests.add(request);
    return RootElevationResult(outcome: outcome, run: run);
  }
}

/// The recording [BrowserOpener] fake (issue #686): records the URLs the
/// login flow opens; [throws] makes the opener fail (the swallowed-error
/// path — a host with no browser must still proceed). A class cannot
/// `implements` a function typedef, so the injectable seam is [opener].
class FakeBrowserOpener {
  FakeBrowserOpener({this.throws = false});

  /// Whether the opener throws (the swallowed-error test).
  final bool throws;

  /// The opened URLs, in order.
  final List<Uri> opened = [];

  /// The [BrowserOpener] to inject as the seam.
  BrowserOpener get opener => (Uri url) async {
    opened.add(url);
    if (throws) throw StateError('no browser on this host');
  };
}

/// The scripted [TunnelRepository]: the report queue the flow walks (each
/// [report] advances one step, the last one repeating — the flow's fresh
/// report after the configuration), and the serve-configuration calls it
/// records.
class FakeSetupRepository extends TunnelRepository {
  FakeSetupRepository(this._script) : super(Uri.parse('http://bridge.test/'));

  final List<TunnelReport> _script;
  int _cursor = 0;

  /// The serve-configuration actions, in order (`configureServe`).
  final List<String> actions = [];

  /// Whether [report] fails (the bridge-unreachable path).
  bool unreachable = false;

  @override
  Future<TunnelReport> report() async {
    if (unreachable) {
      throw const TunnelRepositoryError(0, 'connection refused');
    }
    final current = _script[_cursor];
    if (_cursor < _script.length - 1) _cursor++;
    return current;
  }

  @override
  Future<TunnelReport> configureServe() async {
    actions.add('configureServe');
    return _script.last;
  }
}

/// The fictional finished state: connected + serve active with the tailnet
/// HTTPS URL (the fake fixtures — never real values).
const TunnelReport kFinishedReport = TunnelReport(
  status: TunnelStatus.connected,
  magicDnsName: 'test-host.tailnet-test.ts.net',
  tailnetIp: '100.100.100.100',
  serve: TunnelServeState.active,
  serveUrl: 'https://test-host.tailnet-test.ts.net',
);

/// The fictional connected-but-not-served state.
const TunnelReport kConnectedReport = TunnelReport(
  status: TunnelStatus.connected,
  magicDnsName: 'test-host.tailnet-test.ts.net',
  tailnetIp: '100.100.100.100',
);

void main() {
  late List<List<String>> argvs;

  setUp(() {
    argvs = [];
  });

  /// The flow over the fakes: the spawner records the argvs and replays
  /// [cli] (or a fresh child per spawn when [cliSequence] is given — one
  /// scripted child per spawn, the last one repeating), the elevator the
  /// scripted one (or null — the plain-install fallback). The username
  /// resolver (#683) is injected so the one-time fix's argv is pinnable
  /// regardless of the test environment; [browserOpener] (#686) is the
  /// recording opener fake the login URL's open is asserted against.
  (TailscaleSetupFlow, FakeSetupRepository, FakeSetupElevator?) flowWith(
    List<TunnelReport> script, {
    FakeSetupElevator? elevator,
    FakeSetupCliProcess? cli,
    List<FakeSetupCliProcess>? cliSequence,
    String username = 'tester',
    Duration timeout = const Duration(milliseconds: 100),
    BrowserOpener? browserOpener,
  }) {
    final repository = FakeSetupRepository(script);
    // A FRESH child per flow: the shared one's delayed completion could
    // outlive its test and complete a later test's future (the "denied"
    // test's install leg replays the "accepted" test's child).
    final spawnChild = cli ?? FakeSetupCliProcess();
    var sequenceCursor = 0;
    final flow = TailscaleSetupFlow(
      seams: TailscaleSetupSeams(
        spawner: (List<String> argv) async {
          argvs.add(argv);
          if (cliSequence != null) {
            final child =
                cliSequence[sequenceCursor < cliSequence.length - 1
                    ? sequenceCursor
                    : cliSequence.length - 1];
            sequenceCursor++;
            return child;
          }
          return spawnChild;
        },
        elevator: elevator,
        browserOpener: browserOpener,
        timeout: timeout,
      ),
      repository: repository,
      currentUser: () => username,
    );
    return (flow, repository, elevator);
  }

  group('the flow choreography (the AC scenarios over the fakes)', () {
    test('accepted: the elevation request names the install command, and the '
        'flow completes through login and configuration', () async {
      final elevator = FakeSetupElevator(
        run: const CliRun(exitCode: 0, stdout: '', stderr: ''),
      );
      final (flow, repository, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
        TunnelReport(status: TunnelStatus.runningNotConnected),
        kConnectedReport,
        kFinishedReport,
      ], elevator: elevator);

      final outcome = await flow.run();

      // The accepted install runs through the on-demand elevation seam
      // (#655's RootElevator): the request names the official install
      // script and its reason (#681) — the explicit-consent request, never
      // a silent privilege escalation — and carries the install's longer
      // timeout (the repo add + download can exceed the two-minute default
      // on a slow link).
      expect(elevator.requests, hasLength(1));
      expect(elevator.requests.single.argv, [
        'sh',
        '-c',
        'curl -fsSL https://tailscale.com/install.sh | sh',
      ]);
      expect(elevator.requests.single.reason, contains('install Tailscale'));
      expect(elevator.requests.single.timeout, isNotNull);
      expect(
        elevator.requests.single.timeout,
        greaterThan(const Duration(minutes: 2)),
      );
      // The granted elevation settles the install through the post-install
      // detection (the `tailscale version` probe through the process seam —
      // the script's exit code is not the signal, #681); the login leg then
      // drives `tailscale up` through the process seam (the browser SSO).
      expect(argvs, [
        ['tailscale', 'version'],
        ['tailscale', 'up'],
      ]);
      // The configuration half ran through the bridge's endpoint (#655's
      // controller behind it — reuse, not a second implementation).
      expect(repository.actions, ['configureServe']);
      // The finished state: the flow's outcome carries the finished
      // report — "remote access is live at https://… — open this on your
      // phone".
      expect(outcome.result, TailscaleSetupResult.completed);
      expect(outcome.report, kFinishedReport);
    });

    test('denied: the withheld consent falls back to the plain install through '
        'the process seam', () async {
      final elevator = FakeSetupElevator(outcome: RootElevationOutcome.denied);
      final (flow, repository, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
        TunnelReport(status: TunnelStatus.runningNotConnected),
        kConnectedReport,
        kFinishedReport,
      ], elevator: elevator);

      final outcome = await flow.run();

      // The denied consent: the install falls back to the official script
      // through the spawner (the script's own sudo path), the post-install
      // detection probes the binary (`tailscale version` — #681), then the
      // login runs — the flow still completes.
      expect(argvs, [
        ['sh', '-c', 'curl -fsSL https://tailscale.com/install.sh | sh'],
        ['tailscale', 'version'],
        ['tailscale', 'up'],
      ]);
      expect(repository.actions, ['configureServe']);
      expect(outcome.result, TailscaleSetupResult.completed);
      expect(outcome.report, kFinishedReport);
    });

    test('installed but not connected: the browser login runs, then the serve '
        'configuration, then the finished state', () async {
      final (flow, repository, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.installedNotRunning),
        TunnelReport(status: TunnelStatus.installedNotRunning),
        kConnectedReport,
        kFinishedReport,
      ]);

      final outcome = await flow.run();

      // The installed state skips the install leg: the browser SSO login
      // (`tailscale up` — the CLI opens the browser and waits) through
      // the process seam, then the serve configuration through the
      // bridge's endpoint, then the finished state.
      expect(argvs, [
        ['tailscale', 'up'],
      ]);
      expect(repository.actions, ['configureServe']);
      expect(outcome.result, TailscaleSetupResult.completed);
      expect(outcome.report, kFinishedReport);
    });

    test('the login denied by the operator gate: the one-time fix is offered, '
        'then the login is retried without root (#683)', () async {
      // The scripted sequence: the first `tailscale up` is denied by the
      // operator gate (the Tailscale 1.106.6 shape — "Access denied:
      // checkprefs access denied" plus the `sudo tailscale set
      // --operator=$USER` hint), the fix runs under the granted elevation,
      // and the retry succeeds — the login completes.
      final elevator = FakeSetupElevator(
        run: const CliRun(exitCode: 0, stdout: '', stderr: ''),
      );
      final (flow, repository, _) = flowWith(
        const [
          TunnelReport(status: TunnelStatus.installedNotRunning),
          TunnelReport(status: TunnelStatus.installedNotRunning),
          kConnectedReport,
          kFinishedReport,
        ],
        elevator: elevator,
        cliSequence: [
          FakeSetupCliProcess(
            code: 1,
            err:
                'Access denied: checkprefs access denied\n'
                "Use 'sudo tailscale up'.\n"
                "To not require root, use 'sudo tailscale set "
                "--operator=\$USER' once.",
          ),
          FakeSetupCliProcess(), // the retry after the fix: exit 0
        ],
      );

      final outcome = await flow.run();

      // The direct attempt ran first (the AC: avoid elevation when
      // possible), the one-time fix was offered under the explicit
      // consent — the reason names the action, and the argv carries the
      // resolved username, never a literal `$USER` — and the login was
      // retried direct (no elevation on the retry).
      expect(argvs, [
        ['tailscale', 'up'],
        ['tailscale', 'up'],
      ]);
      expect(elevator.requests, hasLength(1));
      expect(
        elevator.requests.single.reason,
        contains('set the tailscale operator role (one time)'),
      );
      expect(elevator.requests.single.argv, [
        'tailscale',
        'set',
        '--operator=tester',
      ]);
      expect(repository.actions, ['configureServe']);
      expect(outcome.result, TailscaleSetupResult.completed);
      expect(outcome.report, kFinishedReport);
    });

    test('the login denied and the operator fix denied: the sign-in failure '
        'answers with the one-time-fix guidance (#683)', () async {
      // The polkit dialog dismissed (the consent withheld): no retry — the
      // flow answers the sign-in failure whose guidance names the one-time
      // fix (mirroring the serve's denial guidance, #655).
      final elevator = FakeSetupElevator(outcome: RootElevationOutcome.denied);
      final (flow, repository, _) = flowWith(
        const [
          TunnelReport(status: TunnelStatus.installedNotRunning),
          TunnelReport(status: TunnelStatus.installedNotRunning),
        ],
        elevator: elevator,
        cliSequence: [
          FakeSetupCliProcess(
            code: 1,
            err: 'Access denied: checkprefs access denied',
          ),
        ],
      );

      final outcome = await flow.run();

      expect(outcome.result, TailscaleSetupResult.failed);
      expect(outcome.message, contains('sign-in did not complete'));
      expect(outcome.message, contains(kOperatorFixCommand));
      // The fix ran once (denied) and no retry followed.
      expect(elevator.requests, hasLength(1));
      expect(argvs, [
        ['tailscale', 'up'],
      ]);
      expect(repository.actions, isEmpty);
    });

    test(
      'the login denied and the fix failed on its own merits: the '
      'sign-in failure answers with the one-time-fix guidance (#683)',
      () async {
        // The consent was granted but `tailscale set --operator=<user>`
        // failed (a non-zero exit under the granted consent): no retry —
        // the failure message names the one-time fix.
        final elevator = FakeSetupElevator(
          run: const CliRun(exitCode: 1, stdout: '', stderr: 'set failed'),
        );
        final (flow, repository, _) = flowWith(
          const [
            TunnelReport(status: TunnelStatus.installedNotRunning),
            TunnelReport(status: TunnelStatus.installedNotRunning),
          ],
          elevator: elevator,
          cliSequence: [
            FakeSetupCliProcess(
              code: 1,
              err: 'Access denied: checkprefs access denied',
            ),
          ],
        );

        final outcome = await flow.run();

        expect(outcome.result, TailscaleSetupResult.failed);
        expect(outcome.message, contains('sign-in did not complete'));
        expect(outcome.message, contains(kOperatorFixCommand));
        expect(argvs, [
          ['tailscale', 'up'],
        ]);
        expect(repository.actions, isEmpty);
      },
    );

    test('a failed install answers the failure with the explanation', () async {
      final (flow, repository, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
      ], cli: FakeSetupCliProcess(code: 1, err: 'installer: no candidate'));

      final outcome = await flow.run();

      // The installation's failure is the flow's failure (the command ran
      // under the granted consent and failed on its own merits — or the
      // plain install failed): the explanation, never a throw.
      expect(outcome.result, TailscaleSetupResult.failed);
      expect(outcome.message, contains('installation did not complete'));
      expect(repository.actions, isEmpty);
    });

    test('the install success is the post-install detection: the binary '
        'resolving (#681)', () async {
      // The shared fake child exits 0: the script runs, and the `tailscale
      // version` probe the detection drives exits 0 too — the binary
      // resolves, so `install()` answers true.
      final (flow, _, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
      ]);

      expect(await flow.install(), isTrue);
    });

    test('the install success is NOT the script exit code: the binary still '
        'missing answers false — the fallback guide shows (#681)', () async {
      // The script exits 0 (its own merits) but the `tailscale version`
      // probe exits non-zero (the binary does not resolve — a failed repo
      // add): the detection answers false, and the flow's failure message
      // points at the manual guide.
      final (flow, repository, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
      ], cli: FakeSetupCliProcess(code: 1, err: 'tailscale: not found'));

      expect(await flow.install(), isFalse);

      final outcome = await flow.run();
      expect(outcome.result, TailscaleSetupResult.failed);
      expect(outcome.message, contains('installation did not complete'));
      expect(outcome.message, contains('tailscale.com/download'));
      expect(repository.actions, isEmpty);
    });

    test(
      'a failed sign-in answers the failure with the browser guidance',
      () async {
        final (flow, repository, _) = flowWith(const [
          TunnelReport(status: TunnelStatus.installedNotRunning),
          TunnelReport(status: TunnelStatus.installedNotRunning),
        ], cli: FakeSetupCliProcess(code: 1, err: 'connection refused'));

        final outcome = await flow.run();

        expect(outcome.result, TailscaleSetupResult.failed);
        expect(outcome.message, contains('sign-in did not complete'));
        expect(repository.actions, isEmpty);
      },
    );

    test('the login URL from tailscale up stdout is opened via the app '
        'BrowserOpener (#686)', () async {
      // The measured 1.106.6 stdout shape: the URL on its own line after
      // "To authorize, use this link:" — the app opens it through its own
      // opener (the bridge child's xdg-open fails silently there), and the
      // run's exit 0 completes the login as before.
      final opener = FakeBrowserOpener();
      final (flow, repository, _) = flowWith(
        const [
          TunnelReport(status: TunnelStatus.installedNotRunning),
          TunnelReport(status: TunnelStatus.installedNotRunning),
          kConnectedReport,
          kFinishedReport,
        ],
        browserOpener: opener.opener,
        cli: FakeSetupCliProcess(
          out:
              'To authorize, use this link:\n\n'
              '    https://login.tailscale.com/a/g9d648318fbd5aadc\n\n'
              'Your existing preferences will be retained.\n',
        ),
      );

      final outcome = await flow.run();

      expect(opener.opened, [
        Uri.parse('https://login.tailscale.com/a/g9d648318fbd5aadc'),
      ]);
      expect(outcome.result, TailscaleSetupResult.completed);
      expect(outcome.report, kFinishedReport);
    });

    test(
      'the login URL on tailscale up stderr is opened via the app '
      'BrowserOpener (the measured 1.106.6 interactive-login shape)',
      () async {
        // The measured reality: the interactive login writes the URL to
        // **stderr** ("To authenticate, visit:" + a tab-indented URL) and
        // stdout stays empty — scanning only stdout never found a URL, the
        // browser never opened, and the run timed out. Both streams are
        // scanned; a URL on either opens through the app's opener.
        final opener = FakeBrowserOpener();
        final (flow, _, _) = flowWith(
          const [
            TunnelReport(status: TunnelStatus.installedNotRunning),
            TunnelReport(status: TunnelStatus.installedNotRunning),
            kConnectedReport,
            kFinishedReport,
          ],
          browserOpener: opener.opener,
          cli: FakeSetupCliProcess(
            out: '',
            err:
                '\nTo authenticate, visit:\n\n'
                '\thttps://login.tailscale.com/a/ge84461eb14ed61da\n\n',
          ),
        );

        final outcome = await flow.run();

        expect(opener.opened, [
          Uri.parse('https://login.tailscale.com/a/ge84461eb14ed61da'),
        ]);
        expect(outcome.result, TailscaleSetupResult.completed);
      },
    );

    test('a login run without a URL (already signed in) opens nothing '
        '(#686)', () async {
      // The run exits 0 straight away — no stdout URL: the opener is never
      // called, and the login still completes.
      final opener = FakeBrowserOpener();
      final (flow, _, _) = flowWith(
        const [
          TunnelReport(status: TunnelStatus.installedNotRunning),
          TunnelReport(status: TunnelStatus.installedNotRunning),
          kConnectedReport,
          kFinishedReport,
        ],
        browserOpener: opener.opener,
        cli: FakeSetupCliProcess.immediate(),
      );

      final outcome = await flow.run();

      expect(opener.opened, isEmpty);
      expect(outcome.result, TailscaleSetupResult.completed);
    });

    test('a throwing browser opener is swallowed: the run exit code decides '
        '(#686)', () async {
      // No browser on this host (the opener throws): the error is swallowed
      // — the run's exit 0 still completes the login (a second open on the
      // same URL would be harmless anyway; the failure guidance names the
      // URL for a manual open).
      final opener = FakeBrowserOpener(throws: true);
      final (flow, repository, _) = flowWith(
        const [
          TunnelReport(status: TunnelStatus.installedNotRunning),
          TunnelReport(status: TunnelStatus.installedNotRunning),
          kConnectedReport,
          kFinishedReport,
        ],
        browserOpener: opener.opener,
        cli: FakeSetupCliProcess(
          out: 'Log in at: https://login.tailscale.com/a/g9d648318fbd5aadc\n',
        ),
      );

      final outcome = await flow.run();

      expect(opener.opened, [
        Uri.parse('https://login.tailscale.com/a/g9d648318fbd5aadc'),
      ]);
      expect(outcome.result, TailscaleSetupResult.completed);
      expect(repository.actions, ['configureServe']);
    });

    test(
      'an unreachable bridge answers the start-the-server message',
      () async {
        final repository = FakeSetupRepository(const [kFinishedReport])
          ..unreachable = true;
        final flow = TailscaleSetupFlow(
          seams: TailscaleSetupSeams(
            spawner: (List<String> argv) async {
              argvs.add(argv);
              return FakeSetupCliProcess();
            },
            timeout: const Duration(milliseconds: 100),
          ),
          repository: repository,
        );

        final outcome = await flow.run();

        expect(outcome.result, TailscaleSetupResult.failed);
        expect(outcome.message, contains('Cannot reach the bridge'));
        expect(argvs, isEmpty);
      },
    );
  });

  group('the first-launch prompt (AC: shown / skipped)', () {
    testWidgets('the prompt shows with the install / skip choice', (
      tester,
    ) async {
      final (flow, repository, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => TailscaleSetupDialog.show(
                    context,
                    flow: flow,
                    prompt: true,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();

      // The prompt: the install question, the "Later" and "Install"
      // choices — nothing ran yet (the flow starts on the answer).
      expect(find.text('Install Tailscale?'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tailscale-prompt-install')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tailscale-prompt-skip')),
        findsOneWidget,
      );
      expect(argvs, isEmpty);
      expect(repository.actions, isEmpty);
    });

    testWidgets(
      '"Later" settles the skipped outcome without running the flow',
      (tester) async {
        final (flow, repository, _) = flowWith(const [
          TunnelReport(status: TunnelStatus.notInstalled),
        ]);

        FlowOutcome? outcome;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      outcome = await TailscaleSetupDialog.show(
                        context,
                        flow: flow,
                        prompt: true,
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('tailscale-prompt-skip')));
        await tester.pumpAndSettle();

        // The skip: the dialog closes with the skipped outcome, the flow
        // never ran (no report read, no seam touched — the app stays fully
        // usable in local mode).
        expect(outcome?.result, TailscaleSetupResult.skipped);
        expect(argvs, isEmpty);
        expect(repository.actions, isEmpty);
      },
    );
  });

  group('the dialog shapes (the user-visible flow)', () {
    testWidgets('the accepted prompt transitions into the progress shape', (
      tester,
    ) async {
      // An immediately-completing child (no delayed future): the flow's
      // install leg settles without a pending timer, so the test can end
      // cleanly — the shape transition is the widget group's claim, the
      // choreography behind it the unit group's.
      final (flow, _, _) = flowWith(const [
        TunnelReport(status: TunnelStatus.notInstalled),
      ], cli: FakeSetupCliProcess.immediate(code: 1, err: 'no candidate'));

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => TailscaleSetupDialog.show(
                    context,
                    flow: flow,
                    prompt: true,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tailscale-prompt-install')));
      await tester.pump();

      // The accepted answer: the prompt gives way to the progress shape
      // (installing → the browser sign-in → configuring) — the flow runs,
      // its first report read and the install leg in flight.
      expect(find.text('Install Tailscale?'), findsNothing);
      expect(
        find.byKey(const ValueKey('tailscale-progress-title')),
        findsOneWidget,
      );
      expect(find.text('Setting up Tailscale'), findsOneWidget);
    });

    testWidgets(
      'already installed and served: the done shape, without touching any '
      'seam',
      (tester) async {
        final (flow, repository, _) = flowWith(const [kFinishedReport]);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => TailscaleSetupDialog.show(
                      context,
                      flow: flow,
                      prompt: true,
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('tailscale-prompt-install')),
        );
        await tester.pumpAndSettle();

        // The finished-state shortcut: no reinstall, no re-login, no
        // re-serve — the seam record stays empty and the done shape shows
        // the tailnet URL ("open this on your phone").
        expect(argvs, isEmpty);
        expect(repository.actions, isEmpty);
        expect(find.text('Remote access is live'), findsOneWidget);
        expect(
          find.text('https://test-host.tailnet-test.ts.net'),
          findsOneWidget,
        );
      },
    );

    testWidgets('a failed run answers the failure shape with the Retry', (
      tester,
    ) async {
      // The failed install (the unit group pins the choreography): the
      // dialog answers the failure with the explanation and a Retry from
      // the same prompt — the flow never throws.
      final (flow, _, _) = flowWith(
        const [TunnelReport(status: TunnelStatus.notInstalled)],
        cli: FakeSetupCliProcess.immediate(
          code: 1,
          err: 'installer: no candidate',
        ),
        timeout: const Duration(milliseconds: 500),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => TailscaleSetupDialog.show(
                    context,
                    flow: flow,
                    prompt: true,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tailscale-prompt-install')));
      // The immediate child settles the pass: the failure shape answers.
      await tester.pumpAndSettle();

      expect(
        find.textContaining('installation did not complete'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tailscale-progress-retry')),
        findsOneWidget,
      );
    });

    testWidgets('the re-triggered path runs the flow straight away', (
      tester,
    ) async {
      // The re-triggered path (Settings, #656): no first-launch prompt —
      // the user already asked; the finished state answers on mount.
      final (flow, _, _) = flowWith(const [kFinishedReport]);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => TailscaleSetupDialog.show(
                    context,
                    flow: flow,
                    prompt: false,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();

      // No first-launch prompt (the user already asked from Settings):
      // the flow runs on mount and answers the finished state.
      expect(find.text('Install Tailscale?'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('Remote access is live'), findsOneWidget);
    });
  });
}
