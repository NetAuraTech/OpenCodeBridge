import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
import 'package:opencodebridge/bridge/tunnel/root_elevation.dart';
import 'package:opencodebridge/bridge/tunnel/tailscale_daemon.dart';
import 'package:opencodebridge/bridge/tunnel/tailscale_serve.dart';
import 'package:opencodebridge/bridge/tunnel/tailscale_status.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_preconditions.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_setup.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_supervisor.dart';

/// The cloudflared binary file name for the current host OS: `cloudflared.exe`
/// on Windows (the executable suffix the process identity and the PATH lookup
/// carry), `cloudflared` elsewhere (Linux/macOS). Used by test fixtures that
/// write the binary file for [CloudflaredBinary.ensure] to find.
String get kCloudflaredBinaryName =>
    Platform.isWindows ? 'cloudflared.exe' : 'cloudflared';
const String _kCredentialsUuid = '11111111-2222-3333-4444-555555555555';
const int _kChildPid = 4242;

/// A fake supervised child: kill() records and completes its exit code.
class FakeTunnelProcess implements TunnelProcess {
  FakeTunnelProcess({this.pid = _kChildPid, this.diesOnKill = true});

  @override
  final int pid;

  final bool diesOnKill;

  final Completer<int> _exited = Completer<int>();

  bool killed = false;

  void exit(int code) {
    if (!_exited.isCompleted) _exited.complete(code);
  }

  @override
  Future<int> get exitCode => _exited.future;

  @override
  bool kill() {
    killed = true;
    if (diesOnKill) exit(0);
    return true;
  }
}

/// A fake CLI child: exits with [code], carrying [out] on stdout and [err]
/// on stderr (the tailscale detector reads stdout; the cloudflared login
/// reads stderr).
class FakeCliProcess implements CliProcess {
  FakeCliProcess(this.code, {this.out = '', this.err = ''});

  final int code;
  final String out;
  final String err;

  final Completer<int> _exited = Completer<int>();

  @override
  int get pid => 9001;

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

/// The fake tailscale CLI: the argv-driven replay of the tailscale + pkexec
/// children the serve controller and the detector drive, with a stateful
/// "tailnet" side — the serve config the configure/reset actions flip is
/// what the `serve status` probe answers (the config is tailnet state that
/// outlives the app; the fake mirrors that). The values are fictional — the
/// real ones live in the probe doc, never in tests.
class FakeTailscaleCli {
  /// The `tailscale status --json` payload the detection child replays (a
  /// connected node by default; the tests script the other states).
  String statusOut = '';
  int statusCode = 0;
  String statusErr = '';

  /// Whether the tailscale CLI spawn itself fails (the binary is absent:
  /// the not-installed path).
  bool spawnFails = false;

  /// The fake's tailnet state: whether a serve config exists (the configure
  /// action flips it true, the reset flips it false; the `serve status`
  /// probe answers it).
  bool serveConfigured = false;

  /// The scripted outcome of the next serve configure/reset action (exit
  /// code + output); on a success exit the fake's tailnet state flips
  /// accordingly.
  int actionCode = 0;
  String actionOut = '';
  String actionErr = '';

  /// The scripted outcome of the pkexec elevation run (the on-demand root
  /// elevation the denied configure offers).
  int pkexecCode = 0;
  String pkexecOut = '';
  String pkexecErr = '';

  /// Whether the pkexec spawn itself fails (no pkexec on this host: the
  /// unavailable path).
  bool pkexecSpawnFails = false;

  /// The recorded spawns, in order.
  final List<List<String>> argvs = [];

  /// The spawner seam: records the argv and replays the scripted child (the
  /// spawn failures throw, as a missing binary would).
  Future<CliProcess> spawn(List<String> argv) async {
    argvs.add(argv);
    if (spawnFails) {
      throw const ProcessException('tailscale', <String>[], 'not found', 2);
    }
    if (argv.first == 'pkexec') {
      if (pkexecSpawnFails) {
        throw const ProcessException('pkexec', <String>[], 'not found', 2);
      }
      // pkexec runs the elevated command itself: its output is the command's
      // own (the serve-configured shape on a granted consent), and a success
      // flips the fake's tailnet side.
      if (pkexecCode == 0) {
        serveConfigured = true;
        return FakeCliProcess(0, out: _kServeConfiguredOutput, err: pkexecErr);
      }
      return FakeCliProcess(pkexecCode, out: pkexecOut, err: pkexecErr);
    }
    if (argv.length >= 2 && argv[0] == 'tailscale' && argv[1] == 'status') {
      return FakeCliProcess(statusCode, out: statusOut, err: statusErr);
    }
    if (argv.length >= 3 && argv[0] == 'tailscale' && argv[1] == 'serve') {
      if (argv[2] == 'status') {
        return FakeCliProcess(
          0,
          out: serveConfigured ? _kServeConfiguredOutput : 'No serve config',
        );
      }
      if (actionCode == 0) serveConfigured = argv[2] != 'reset';
      return FakeCliProcess(actionCode, out: actionOut, err: actionErr);
    }
    return FakeCliProcess(1, err: 'unexpected argv: ${argv.join(' ')}');
  }

  /// The probe's measured "serve configured" shape (fictional host).
  static const String _kServeConfiguredOutput =
      'Available within your tailnet:\n'
      '    https://test-host.tailnet-test.ts.net/  '
      '|-- proxy http://127.0.0.1:48201';

  /// The probe's measured operator-denial shape (fictional host).
  static const String kDeniedOutput =
      'Access denied: serve config denied\n'
      'Use `sudo tailscale serve …` or `sudo tailscale set --operator=\$USER` once';
}

/// A scripted [RootElevator] fake: records the requests, answers with the
/// scripted outcome (and the run the "elevated command" produced).
class FakeRootElevator implements RootElevator {
  FakeRootElevator({this.outcome = RootElevationOutcome.granted, this.run});

  final RootElevationOutcome outcome;
  final CliRun? run;

  final List<RootElevationRequest> requests = [];

  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    requests.add(request);
    return RootElevationResult(outcome: outcome, run: run);
  }
}

/// The fake daemon-control CLI: replays `tailscale up` / `tailscale down`
/// with a scripted outcome and the pkexec elevation children the daemon
/// control offers on failure.
class FakeDaemonCli {
  /// The scripted outcome of the daemon-control action (exit code + output);
  /// tests set it to fail the plain run.
  int code = 0;
  String out = '';
  String err = '';

  /// The recorded spawns, in order.
  final List<List<String>> argvs = [];

  /// The spawner seam: records the argv and replays the scripted child (the
  /// elevation children go through the granted [FakeRootElevator], not here).
  Future<CliProcess> spawn(List<String> argv) async {
    argvs.add(argv);
    return FakeCliProcess(code, out: out, err: err);
  }
}

/// An [RootElevator] that replays the pkexec fulfillment through a spawner:
/// the consent is the platform dialog (scripted through the spawner's exit
/// codes), and the granted outcome carries the elevated command's own run —
/// exactly what [PkexecRootElevator] does, so the controller parses the run
/// the fake's tailnet side produced.
class SpawningRootElevator implements RootElevator {
  SpawningRootElevator(this._spawn);

  final Future<CliProcess> Function(List<String> argv) _spawn;

  @override
  Future<RootElevationResult> request(RootElevationRequest request) async {
    final run = await _spawn(['pkexec', ...request.argv]);
    final stdout = await run.stdout
        .transform(const SystemEncoding().decoder)
        .join();
    final stderr = await run.stderr
        .transform(const SystemEncoding().decoder)
        .join();
    final code = await run.exitCode;
    return RootElevationResult(
      outcome: code == 126 || code == 127
          ? RootElevationOutcome.denied
          : RootElevationOutcome.granted,
      run: CliRun(exitCode: code, stdout: stdout, stderr: stderr),
    );
  }
}

/// The fake host around the supervised child: records the spawns and
/// signals, and answers the probes.
class FakeHost {
  FakeHost(this.dir);

  final Directory dir;

  final List<List<String>> argvs = [];
  final List<FakeTunnelProcess> spawned = [];

  /// The registered edge connections the scrape returns.
  int connections = 3;

  late final File configFile;
  late final CloudflaredConfigFile config;
  late final CloudflaredBinary binary;
  late final TunnelPreconditionChecker preconditions;

  Future<void> setup() async {
    await File(joinUnderHome(dir.path, kCloudflaredBinaryName))
        .writeAsString('the binary');
    await File(joinUnderHome(dir.path, 'version'))
        .writeAsString(CloudflaredBinary.pinnedVersion);
    configFile = File(joinUnderHome(dir.path, 'cloudflared.yml'));
    await configFile.writeAsString(
      'tunnel: my-tunnel\n'
      'credentials-file: '
      '${joinUnderHome(dir.path, '$_kCredentialsUuid.json')}\n'
      'ingress:\n'
      '  - hostname: bridge.example.com\n'
      '    service: http://127.0.0.1:48201\n',
    );
    await File(joinUnderHome(dir.path, '$_kCredentialsUuid.json'))
        .writeAsString('{"TunnelID": "$_kCredentialsUuid"}');
    config = CloudflaredConfigFile(file: configFile);
    binary = CloudflaredBinary(
      dir: Directory(dir.path),
      resolveArch: () async => 'amd64',
      downloader: (Uri url, File target) async {},
    );
    preconditions = TunnelPreconditionChecker(
      binary: binary,
      configFile: config,
      bridgePort: 48201,
      dnsResolves: (String host) async => true,
      accessProbe: (String host) async => AccessVerdict.enforcing,
    );
  }

  TunnelSupervisor supervisor() => TunnelSupervisor(
    binary: binary,
    configFile: config,
    preconditions: preconditions,
    spawner: (List<String> argv) async {
      argvs.add(argv);
      final child = FakeTunnelProcess();
      spawned.add(child);
      return child;
    },
    kill: (int pid, ProcessSignal signal) async => true,
    pidAlive: (int pid) => pid == _kChildPid,
    scrape: (int port) async => connections,
    portHolder: (int port) async => null,
    killGrace: const Duration(milliseconds: 50),
    connectTimeout: const Duration(milliseconds: 10),
  );

  FakeTunnelProcess? get lastChild => spawned.isEmpty ? null : spawned.last;
}

/// One bridge request: the status code and the decoded JSON body. [body] is
/// sent as the raw request body (the `POST /api/tunnel/setup` payload).
Future<(int, Map<String, Object?>)> request(
  Uri base,
  String method,
  String path, {
  String? body,
}) async {
  final client = HttpClient();
  try {
    final request = method == 'GET'
        ? await client.getUrl(base.replace(path: path))
        : await client.postUrl(base.replace(path: path));
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(body);
    }
    final response = await request.close();
    final raw = await response.transform(const Utf8Decoder()).join();
    return (response.statusCode, jsonDecode(raw) as Map<String, Object?>);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('BridgeServer tunnel endpoints', () {
    late Directory dir;
    late FakeHost host;
    late BridgeServer server;
    late Uri base;
    late TunnelSupervisor tunnel;
    late TailscaleStatusDetector tailscale;
    late TailscaleServeController tailscaleServe;
    late FakeTailscaleCli fakeTailscale;
    late FakeTunnelProcess initialChild;
    late List<List<String>> cliArgvs;

    /// The exit code / stderr the fake cloudflared CLI child reports (tests
    /// set these).
    int cliCode = 0;
    String cliErr = '';

    /// A `tailscale status --json` payload for a connected node (the `Self`
    /// block carries the MagicDNS name and the tailnet IP). The values are
    /// fictional — the real ones live in the probe doc, never in tests.
    String connectedStatusJson() => jsonEncode({
      'Version': '1.106.5',
      'BackendState': 'Running',
      'Self': {
        'DNSName': 'test-host.tailnet-test.ts.net.',
        'Addresses': <String>['100.100.100.100', 'fd00::2'],
        'OS': 'linux',
      },
      'Peer': <String, Object>{},
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp(
        'opencodebridge-tunnel-endpoints',
      );
      host = FakeHost(dir);
      await host.setup();
      tunnel = host.supervisor();
      // The fake tailscale CLI: the argv-driven replay of the detection and
      // the serve children, with the stateful tailnet side (the serve config
      // the actions flip is what the probe answers).
      fakeTailscale = FakeTailscaleCli()..statusOut = connectedStatusJson();
      tailscale = TailscaleStatusDetector(
        spawner: fakeTailscale.spawn,
        timeout: const Duration(milliseconds: 100),
      );
      tailscaleServe = TailscaleServeController(
        spawner: fakeTailscale.spawn,
        timeout: const Duration(milliseconds: 100),
      );
      cliArgvs = [];
      server = await BridgeServer.start(
        port: 0,
        tunnel: tunnel,
        tailscale: tailscale,
        tailscaleServe: tailscaleServe,
        tunnelSetup: (supervisor) => TunnelSetup(
          supervisor: supervisor,
          bridgePort: 48201,
          credentialsDir: Directory(joinUnderHome(dir.path, '.cloudflared')),
          configFile: host.config,
          cli: TunnelCli(
            binary: host.binary,
            spawner: (List<String> argv) async {
              cliArgvs.add(argv);
              return FakeCliProcess(cliCode, err: cliErr);
            },
            timeout: const Duration(milliseconds: 100),
          ),
        ),
      );
      base = server.baseUri;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      initialChild = host.lastChild!;
    });

    tearDown(() async {
      await server.stop();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test(
      'BridgeServer.start supervises the tunnel (the child is spawned)',
      () async {
        expect(host.argvs, hasLength(1));
        expect(
          host.argvs.single.first,
          joinUnderHome(dir.path, kCloudflaredBinaryName),
        );
        expect(host.argvs.single, contains('--no-autoupdate'));
        expect(host.argvs.single, contains('127.0.0.1:$kPrimaryMetricsPort'));
        expect(tunnel.active, isTrue);
      },
    );

    test('GET /api/tunnel answers the Tailscale lifecycle report', () async {
      final (status, reported) = await request(base, 'GET', '/api/tunnel');
      expect(status, HttpStatus.ok);
      // The connected node: the report carries the lifecycle state plus the
      // serve-URL raw material (the MagicDNS name and the tailnet IP), and
      // the serve state (no serve config yet: inactive). The old cloudflared
      // fields (running, connections, port, hostname, missing, details) are
      // gone from the shape (#654); the serve fields extend it (#655).
      expect(reported, {
        'status': 'connected',
        'magic_dns_name': 'test-host.tailnet-test.ts.net.',
        'tailnet_ip': '100.100.100.100',
        'serve': 'inactive',
        'serve_url': null,
        'serve_guidance': null,
      });
    });

    group('the four lifecycle states (#654)', () {
      test('not installed: the CLI is not on the PATH', () async {
        fakeTailscale.spawnFails = true;
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported, {
          'status': 'not_installed',
          'magic_dns_name': null,
          'tailnet_ip': null,
          'serve': 'inactive',
          'serve_url': null,
          'serve_guidance': null,
        });
        // Restore the fake's defaults for the tests that follow.
        fakeTailscale.spawnFails = false;
      });

      test('installed but the daemon does not run', () async {
        fakeTailscale.statusCode = 1;
        fakeTailscale.statusErr = 'Tailscale is stopped.';
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'installed_not_running');
        expect(reported['magic_dns_name'], isNull);
        expect(reported['tailnet_ip'], isNull);
        // Restore the fake's defaults for the tests that follow.
        fakeTailscale.statusCode = 0;
        fakeTailscale.statusErr = '';
      });

      test('the daemon runs but the node is not connected', () async {
        fakeTailscale.statusOut = jsonEncode({
          'BackendState': 'NeedsLogin',
          'Self': <String, Object>{},
        });
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'running_not_connected');
        expect(reported['magic_dns_name'], isNull);
        expect(reported['tailnet_ip'], isNull);
        // The serve state stays inactive on a disconnected node (the tailnet
        // path is the only thing serve fronts — #655).
        expect(reported['serve'], 'inactive');
        // Restore the connected-node default.
        fakeTailscale.statusOut = connectedStatusJson();
      });

      test('connected: the MagicDNS name and the tailnet IP', () async {
        // The setUp default is the connected node.
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'connected');
        expect(reported['magic_dns_name'], 'test-host.tailnet-test.ts.net.');
        expect(reported['tailnet_ip'], '100.100.100.100');
      });
    });

    test('POST /api/tunnel/check re-runs the precondition pass', () async {
      await host.configFile.delete();
      final (status, reported) = await request(
        base,
        'POST',
        '/api/tunnel/check',
      );
      expect(status, HttpStatus.ok);
      // The report is the Tailscale lifecycle state (the connected node the
      // fake detector replays); the cloudflared missing-steps shape is gone
      // from the endpoint's answer (#654).
      expect(reported['status'], 'connected');
      expect(reported['magic_dns_name'], 'test-host.tailnet-test.ts.net.');
    });

    test('POST /api/tunnel/start respawns the child', () async {
      final (status, _) = await request(base, 'POST', '/api/tunnel/start');
      expect(status, HttpStatus.ok);

      expect(host.argvs, hasLength(2));
      expect(initialChild.killed, isTrue);
      expect(host.lastChild, isNot(initialChild));
    });

    test('POST /api/tunnel/setup writes the app-owned files and (re)starts the child', () async {
      final credentials = jsonEncode({
        'TunnelID': _kCredentialsUuid,
        'APIKey': 'secret',
      });
      final (status, reported) = await request(
        base,
        'POST',
        '/api/tunnel/setup',
        body: jsonEncode({
          'tunnel': 'setup-tunnel',
          'hostname': 'setup.example.com',
          'credentials': credentials,
        }),
      );
      expect(status, HttpStatus.ok);
      // The answer is the fresh Tailscale lifecycle report (the connected
      // node the fake detector replays, serve inactive — no serve config);
      // the cloudflared fields are gone from the shape (#654).
      expect(reported['status'], 'connected');
      expect(reported['magic_dns_name'], 'test-host.tailnet-test.ts.net.');
      expect(reported['tailnet_ip'], '100.100.100.100');
      expect(reported['serve'], 'inactive');

      // The pasted credentials are written verbatim.
      expect(
        File(joinUnderHome(dir.path, '.cloudflared/$_kCredentialsUuid.json'))
            .readAsStringSync(),
        credentials,
      );
      // The generated config routes the hostname to the bridge's loopback
      // port, after the catch-all cloudflared requires.
      final configText = host.configFile.readAsStringSync();
      expect(configText, contains('tunnel: setup-tunnel'));
      expect(
        configText,
        contains(
          'credentials-file: '
          '${joinUnderHome(dir.path, '.cloudflared/$_kCredentialsUuid.json')}',
        ),
      );
      expect(configText, contains('hostname: setup.example.com'));
      expect(configText, contains('service: http://127.0.0.1:48201'));
      expect(configText, contains('http_status:404'));
      // The child was (re)started on the fresh files.
      expect(initialChild.killed, isTrue);
      expect(host.lastChild, isNot(initialChild));
    });

    test(
      'POST /api/tunnel/setup answers 400 invalid_body on a bad payload',
      () async {
        final goodCredentials = jsonEncode({
          'TunnelID': _kCredentialsUuid,
          'APIKey': 'secret',
        });
        for (final body in [
          '{not json',
          // A space is not a valid tunnel name.
          jsonEncode({
            'tunnel': 'bad tunnel',
            'hostname': 'nope.example.com',
            'credentials': goodCredentials,
          }),
          // A hostname that is not a DNS name.
          jsonEncode({
            'tunnel': 'setup-tunnel',
            'hostname': 'no dot',
            'credentials': goodCredentials,
          }),
          // Credentials without an API key/token.
          jsonEncode({
            'tunnel': 'setup-tunnel',
            'hostname': 'nope.example.com',
            'credentials': jsonEncode({'TunnelID': _kCredentialsUuid}),
          }),
        ]) {
          final (status, reported) = await request(
            base,
            'POST',
            '/api/tunnel/setup',
            body: body,
          );
          expect(status, HttpStatus.badRequest);
          expect(reported['error'], 'invalid_body');
          expect(reported['details'], isA<String>());
        }
        // A bad payload leaves the child untouched.
        expect(initialChild.killed, isFalse);
      },
    );

    test(
      'POST /api/tunnel/login drives the app-managed tunnel login',
      () async {
        final (status, reported) = await request(
          base,
          'POST',
          '/api/tunnel/login',
        );
        expect(status, HttpStatus.ok);
        expect(reported, {'status': 'ok'});
        // The bridge ran the app-managed binary's `tunnel login`.
        expect(cliArgvs, [
          [joinUnderHome(dir.path, kCloudflaredBinaryName), 'tunnel', 'login'],
        ]);
      },
    );

    test('POST /api/tunnel/login answers 500 when the login fails', () async {
      cliCode = 1;
      cliErr = 'Error: not logged in';
      final (status, reported) = await request(
        base,
        'POST',
        '/api/tunnel/login',
      );
      expect(status, HttpStatus.internalServerError);
      expect(reported['error'], 'tunnel_login_failed');
      expect(reported['details'], contains('the Cloudflare login failed'));
    });

    group('the tailscale serve endpoints (#655)', () {
      test('POST /api/tunnel/serve configures the serve edge and the report '
          'moves to active + the tailnet HTTPS URL', () async {
        // The probe's measured configure success shape (fictional host).
        fakeTailscale.actionOut =
            'Available within your tailnet:\n'
            '    https://test-host.tailnet-test.ts.net/  '
            '|-- proxy http://127.0.0.1:48201';
        final (status, reported) = await request(
          base,
          'POST',
          '/api/tunnel/serve',
        );
        expect(status, HttpStatus.ok);
        // The answer is the fresh report: the serve state moved to active
        // with the tailnet HTTPS URL (the MagicDNS name over https, the
        // trailing dot trimmed — the probe verified the serve edge serves
        // TLS with a Let's Encrypt cert for the name).
        expect(reported['status'], 'connected');
        expect(reported['serve'], 'active');
        expect(reported['serve_url'], 'https://test-host.tailnet-test.ts.net');
        expect(reported['serve_guidance'], isNull);
        // The bridge drove the probe's exact command shape through the
        // seam (the flags select the edge, the positional argument is the
        // loopback target).
        expect(
          fakeTailscale.argvs,
          containsAll(<List<String>>[
            ['tailscale', 'serve', '--https=443', '--yes', '48201'],
          ]),
        );
        // The config is tailnet state: a later GET reports it active too
        // (the serve-status probe answers the fake's tailnet side).
        final (_, later) = await request(base, 'GET', '/api/tunnel');
        expect(later['serve'], 'active');
        expect(later['serve_url'], 'https://test-host.tailnet-test.ts.net');
      });

      test('POST /api/tunnel/serve on the operator denial surfaces the '
          'one-time-fix guidance, not a raw error', () async {
        fakeTailscale.actionCode = 1;
        fakeTailscale.actionErr = FakeTailscaleCli.kDeniedOutput;
        final (status, reported) = await request(
          base,
          'POST',
          '/api/tunnel/serve',
        );
        expect(status, HttpStatus.ok);
        // The state says exactly what to run (the guidance carries the
        // exact command), and the report holds it until the next applied
        // configure or reset.
        expect(reported['serve'], 'denied');
        expect(
          reported['serve_guidance'],
          contains(r'sudo tailscale set --operator=$USER'),
        );
        expect(reported['serve_url'], isNull);

        final (_, later) = await request(base, 'GET', '/api/tunnel');
        expect(later['serve'], 'denied');
        expect(
          later['serve_guidance'],
          contains(r'sudo tailscale set --operator=$USER'),
        );
      });

      test(
        'POST /api/tunnel/serve on the denial offers the on-demand '
        'elevation first; a granted elevation configures the serve',
        () async {
          // The serve controller under test carries a granted elevation
          // seam. The fake replays the pkexec fulfillment's contract: the
          // consent is the platform dialog, and the granted outcome carries
          // the elevated command's own run (the serve-configured shape) —
          // the controller parses that run, exactly as it would the real
          // pkexec output.
          final served = TailscaleServeController(
            spawner: fakeTailscale.spawn,
            elevator: SpawningRootElevator(fakeTailscale.spawn),
            timeout: const Duration(milliseconds: 100),
          );
          final elevated = await BridgeServer.start(
            port: 0,
            tunnel: tunnel,
            tailscale: tailscale,
            tailscaleServe: served,
          );
          addTearDown(elevated.stop);
          final elevatedBase = elevated.baseUri;

          fakeTailscale.actionCode = 1;
          fakeTailscale.actionErr = FakeTailscaleCli.kDeniedOutput;
          final (status, reported) = await request(
            elevatedBase,
            'POST',
            '/api/tunnel/serve',
          );
          expect(status, HttpStatus.ok);
          expect(reported['serve'], 'active');
          expect(
            reported['serve_url'],
            'https://test-host.tailnet-test.ts.net',
          );
          // The elevation request named the action and carried the plain
          // command (the fulfillment prepends its own wrapper).
          expect(
            fakeTailscale.argvs,
            containsAll(<List<String>>[
              ['pkexec', 'tailscale', 'serve', '--https=443', '--yes', '48201'],
            ]),
          );
        },
      );

      test('POST /api/tunnel/serve on the denial with a withheld elevation '
          'consent falls back to the guidance', () async {
        final elevator = FakeRootElevator(outcome: RootElevationOutcome.denied);
        final served = TailscaleServeController(
          spawner: fakeTailscale.spawn,
          elevator: elevator,
          timeout: const Duration(milliseconds: 100),
        );
        final withheld = await BridgeServer.start(
          port: 0,
          tunnel: tunnel,
          tailscale: tailscale,
          tailscaleServe: served,
        );
        addTearDown(withheld.stop);

        fakeTailscale.actionCode = 1;
        fakeTailscale.actionErr = FakeTailscaleCli.kDeniedOutput;
        final (status, reported) = await request(
          withheld.baseUri,
          'POST',
          '/api/tunnel/serve',
        );
        expect(status, HttpStatus.ok);
        expect(reported['serve'], 'denied');
        expect(
          reported['serve_guidance'],
          contains(r'sudo tailscale set --operator=$USER'),
        );
        expect(elevator.requests, hasLength(1));
        expect(elevator.requests.single.reason, contains('tailscale serve'));
        expect(elevator.requests.single.argv, [
          'tailscale',
          'serve',
          '--https=443',
          '--yes',
          '48201',
        ]);
      });

      test('POST /api/tunnel/serve answers 500 when the configure fails on its '
          'own merits', () async {
        fakeTailscale.actionCode = 1;
        fakeTailscale.actionErr = 'Error: invalid argument format';
        final (status, reported) = await request(
          base,
          'POST',
          '/api/tunnel/serve',
        );
        expect(status, HttpStatus.internalServerError);
        expect(reported['error'], 'serve_configure_failed');
        expect(reported['details'], contains('invalid argument format'));
      });

      test('POST /api/tunnel/serve/reset clears the config and the report '
          'returns to no serve', () async {
        // Configure first (the fake's tailnet side flips to configured)…
        fakeTailscale.actionOut =
            'Available within your tailnet:\n'
            '    https://test-host.tailnet-test.ts.net/  '
            '|-- proxy http://127.0.0.1:48201';
        await request(base, 'POST', '/api/tunnel/serve');
        // …then reset: the CLI's reset form, and the report returns to
        // "no serve".
        final (status, reported) = await request(
          base,
          'POST',
          '/api/tunnel/serve/reset',
        );
        expect(status, HttpStatus.ok);
        expect(reported['serve'], 'inactive');
        expect(reported['serve_url'], isNull);
        expect(reported['serve_guidance'], isNull);
        expect(
          fakeTailscale.argvs,
          containsAll(<List<String>>[
            ['tailscale', 'serve', 'reset'],
          ]),
        );
      });

      test('POST /api/tunnel/serve/reset answers 500 when the reset fails on '
          'its own merits', () async {
        fakeTailscale.actionCode = 1;
        fakeTailscale.actionErr = 'Error: boom';
        final (status, reported) = await request(
          base,
          'POST',
          '/api/tunnel/serve/reset',
        );
        expect(status, HttpStatus.internalServerError);
        expect(reported['error'], 'serve_reset_failed');
        expect(reported['details'], contains('boom'));
      });
    });

    group('the tailscale daemon endpoints (#656)', () {
      late TailscaleDaemonController daemon;
      late FakeDaemonCli daemonCli;
      late BridgeServer daemonServer;
      late Uri daemonBase;

      setUp(() async {
        // The daemon control drives its own fake CLI (the `tailscale up` /
        // `tailscale down` children) plus a granted elevation seam, with a
        // fake detector/serve so the report composition stays scripted.
        daemonCli = FakeDaemonCli();
        daemon = TailscaleDaemonController(
          spawner: daemonCli.spawn,
          elevator: FakeRootElevator(
            run: const CliRun(exitCode: 0, stdout: '', stderr: ''),
          ),
          timeout: const Duration(milliseconds: 100),
        );
        daemonServer = await BridgeServer.start(
          port: 0,
          tailscale: tailscale,
          tailscaleServe: tailscaleServe,
          tailscaleDaemon: daemon,
        );
        daemonBase = daemonServer.baseUri;
      });

      tearDown(() async {
        await daemonServer.stop();
      });

      test('POST /api/tunnel/daemon/start drives `tailscale up` and answers '
          'the fresh report', () async {
        final (status, reported) = await request(
          daemonBase,
          'POST',
          '/api/tunnel/daemon/start',
        );
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'connected');
        expect(
          daemonCli.argvs,
          containsAll(<List<String>>[
            ['tailscale', 'up'],
          ]),
        );
      });

      test('POST /api/tunnel/daemon/stop drives `tailscale down` — the daemon '
          'only, never the bridge — and answers the fresh report', () async {
        final (status, reported) = await request(
          daemonBase,
          'POST',
          '/api/tunnel/daemon/stop',
        );
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'connected');
        expect(
          daemonCli.argvs,
          containsAll(<List<String>>[
            ['tailscale', 'down'],
          ]),
        );
        // The stop semantics (ADR-0014): the tailscale daemon, never the
        // bridge — the bridge server is still up and answering.
        final (health, _) = await request(daemonBase, 'GET', '/api/health');
        expect(health, HttpStatus.ok);
      });

      test('POST /api/tunnel/daemon/start answers 500 when the daemon start '
          'fails on its own merits', () async {
        // No elevation seam: the plain-run failure is the answer (a denied
        // elevation also surfaces the CLI output — the consent was withheld).
        final strict = TailscaleDaemonController(
          spawner: daemonCli.spawn,
          timeout: const Duration(milliseconds: 100),
        );
        final strictServer = await BridgeServer.start(
          port: 0,
          tailscale: tailscale,
          tailscaleServe: tailscaleServe,
          tailscaleDaemon: strict,
        );
        daemonCli.code = 1;
        daemonCli.err = 'Error: login required';
        final (status, reported) = await request(
          strictServer.baseUri,
          'POST',
          '/api/tunnel/daemon/start',
        );
        expect(status, HttpStatus.internalServerError);
        expect(reported['error'], 'daemon_start_failed');
        expect(reported['details'], contains('login required'));
        await strictServer.stop();
      });

      test('POST /api/tunnel/daemon/stop answers 500 when the daemon stop '
          'fails on its own merits', () async {
        final strict = TailscaleDaemonController(
          spawner: daemonCli.spawn,
          timeout: const Duration(milliseconds: 100),
        );
        final strictServer = await BridgeServer.start(
          port: 0,
          tailscale: tailscale,
          tailscaleServe: tailscaleServe,
          tailscaleDaemon: strict,
        );
        daemonCli.code = 1;
        daemonCli.err = 'Error: cannot connect to tailscaled';
        final (status, reported) = await request(
          strictServer.baseUri,
          'POST',
          '/api/tunnel/daemon/stop',
        );
        expect(status, HttpStatus.internalServerError);
        expect(reported['error'], 'daemon_stop_failed');
        expect(reported['details'], contains('cannot connect to tailscaled'));
        await strictServer.stop();
      });
    });

    test('stop() terminates the tunnel child', () async {
      await server.stop();
      expect(initialChild.killed, isTrue);
      expect(tunnel.active, isFalse);
    });
  });

  group('BridgeServer without a tunnel', () {
    late BridgeServer server;
    late Uri base;

    setUp(() async {
      server = await BridgeServer.start(port: 0);
      base = server.baseUri;
    });

    tearDown(() async {
      await server.stop();
    });

    test('GET /api/tunnel answers not_configured', () async {
      final (status, reported) = await request(base, 'GET', '/api/tunnel');
      expect(status, HttpStatus.ok);
      expect(reported, {
        'status': 'not_configured',
        'magic_dns_name': null,
        'tailnet_ip': null,
        'serve': 'inactive',
        'serve_url': null,
        'serve_guidance': null,
      });
    });

    test('the login, check, start, setup, serve, and daemon actions answer '
        '404 tunnel_not_configured', () async {
      for (final path in [
        '/api/tunnel/login',
        '/api/tunnel/check',
        '/api/tunnel/start',
        '/api/tunnel/setup',
        '/api/tunnel/serve',
        '/api/tunnel/serve/reset',
        '/api/tunnel/daemon/start',
        '/api/tunnel/daemon/stop',
      ]) {
        final (status, reported) = await request(base, 'POST', path);
        expect(status, HttpStatus.notFound);
        expect(reported, {'error': 'tunnel_not_configured'});
      }
    });
  });
}
