import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_server.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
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
    late FakeTunnelProcess initialChild;
    late List<List<String>> cliArgvs;

    /// The exit code / stderr the fake CLI child reports (tests set these).
    int cliCode = 0;
    String cliErr = '';

    /// The `tailscale status --json` payload the fake detector child replays
    /// (tests set this; the default is a connected node).
    String tailscaleOut = '';
    int tailscaleCode = 0;
    String tailscaleErr = '';

    /// Whether the tailscale CLI spawn itself fails (the binary is absent:
    /// the not-installed path).
    bool tailscaleSpawnFails = false;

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
      tailscale = TailscaleStatusDetector(
        spawner: (List<String> argv) async {
          if (tailscaleSpawnFails) {
            throw const ProcessException(
              'tailscale',
              <String>[],
              'not found',
              2,
            );
          }
          return FakeCliProcess(
            tailscaleCode,
            out: tailscaleOut,
            err: tailscaleErr,
          );
        },
        timeout: const Duration(milliseconds: 100),
      );
      tailscaleOut = connectedStatusJson();
      tailscaleCode = 0;
      tailscaleErr = '';
      tailscaleSpawnFails = false;
      cliArgvs = [];
      server = await BridgeServer.start(
        port: 0,
        tunnel: tunnel,
        tailscale: tailscale,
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
      // serve-URL raw material (the MagicDNS name and the tailnet IP). The
      // old cloudflared fields (running, connections, port, hostname,
      // missing, details) are gone from the shape (#654).
      expect(reported, {
        'status': 'connected',
        'magic_dns_name': 'test-host.tailnet-test.ts.net.',
        'tailnet_ip': '100.100.100.100',
      });
    });

    group('the four lifecycle states (#654)', () {
      test('not installed: the CLI is not on the PATH', () async {
        tailscaleSpawnFails = true;
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported, {
          'status': 'not_installed',
          'magic_dns_name': null,
          'tailnet_ip': null,
        });
      });

      test('installed but the daemon does not run', () async {
        tailscaleCode = 1;
        tailscaleErr = 'Tailscale is stopped.';
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'installed_not_running');
        expect(reported['magic_dns_name'], isNull);
        expect(reported['tailnet_ip'], isNull);
        // Restore the fake's defaults for the tests that follow.
        tailscaleCode = 0;
        tailscaleErr = '';
      });

      test('the daemon runs but the node is not connected', () async {
        tailscaleOut = jsonEncode({
          'BackendState': 'NeedsLogin',
          'Self': <String, Object>{},
        });
        final (status, reported) = await request(base, 'GET', '/api/tunnel');
        expect(status, HttpStatus.ok);
        expect(reported['status'], 'running_not_connected');
        expect(reported['magic_dns_name'], isNull);
        expect(reported['tailnet_ip'], isNull);
        // Restore the connected-node default.
        tailscaleOut = connectedStatusJson();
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
      // node the fake detector replays); the cloudflared fields are gone
      // from the shape (#654).
      expect(reported['status'], 'connected');
      expect(reported['magic_dns_name'], 'test-host.tailnet-test.ts.net.');
      expect(reported['tailnet_ip'], '100.100.100.100');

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
      });
    });

    test('the login, check, start, and setup actions answer 404 '
        'tunnel_not_configured', () async {
      for (final path in [
        '/api/tunnel/login',
        '/api/tunnel/check',
        '/api/tunnel/start',
        '/api/tunnel/setup',
      ]) {
        final (status, reported) = await request(base, 'POST', path);
        expect(status, HttpStatus.notFound);
        expect(reported, {'error': 'tunnel_not_configured'});
      }
    });
  });
}
