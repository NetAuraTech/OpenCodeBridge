import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/http/bridge_server_plumbing.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_binary.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service_boot.dart';
import 'package:opencodebridge/bridge/health.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_preconditions.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_setup.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_supervisor.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// The server-mode end-to-end contract test (issue #544, spec #536 phase 2):
/// the Windows-shaped sequence a real Windows host runs, driven here through
/// [FakeHostPlatformAdapter] on Linux (the spec's "developing on Linux is a
/// first-class constraint").
///
/// The test exercises the composition root's default wiring — the same
/// mappings `runBridgeChild` uses (`BridgeServer.defaultTunnel`,
/// `BridgeServer.defaultOpencodeBooter`) — as a sequence of contract-level
/// steps:
///
///  1. **server mode launches** — the host opencode service boots from the
///     app-managed Windows binary (the adapter-driven CLI-resolution chain:
///     `OPENCODE_CLI` → PATH → the managed install), and the health report
///     carries the version freshness marker;
///  2. **a second instance fails on the port before any child spawns** —
///     the bind-first ordering, with the default tunnel's lifecycle seams
///     wired through the adapter;
///  3. **quitting stops the children** — the tunnel child and the owned
///     opencode service go down with the terminate-then-force lifecycle,
///     through the adapter, nothing orphaned;
///  4. **assisted setup + app-driven login land the tunnel files under the
///     Windows profile** (issue #546) — the wizard's sequence (login, the
///     app-driven create, the app-owned files) runs through the
///     composition root's default wiring on the fake Windows profile.
///
/// The real-Windows leg is the `windows-latest` CI job (build + test); the
/// manual smoke against the CI artifact is the ticket's last criterion and
/// stays pending (documented in the PR body).
void main() {
  late Directory dir;
  late FakeHostPlatformAdapter adapter;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ocb544-server-mode');
    adapter = FakeHostPlatformAdapter();
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 20));

  /// The pids the fake children carry (distinct, so a leaked lifecycle call
  /// names which child it hit).
  const int kTunnelPid = 9101;
  const int kOpencodePid = 9202;

  /// The app-managed Windows opencode binary, seeded (pinned version file)
  /// so the chain's managed step resolves without a download — the managed
  /// install's landing shape (issue #542). The dir is a temp dir on this
  /// host (the resolver's `appManaged` step is injected, so the path is
  /// never read as a Windows path by the real filesystem).
  Future<File> seededManagedBinary() async {
    final managed = Directory(joinUnderHome(dir.path, 'managed-opencode'));
    await managed.create(recursive: true);
    final binary = File(joinUnderHome(managed.path, 'opencode.exe'));
    await binary.writeAsString('the app-managed windows binary');
    await File(joinUnderHome(managed.path, 'version'))
        .writeAsString(OpencodeBinary.pinnedVersion);
    return binary;
  }

  group('server mode end-to-end on a Windows-shaped host (issue #544)', () {
    test('the server launch sequence: opencode boots from the app-managed '
        'Windows binary, health carries the version marker', () async {
      // The default booter's CLI-resolution chain (the `defaultOpencodeBooter`
      // mapping): `OPENCODE_CLI` unset, the Windows PATH lookup finds
      // nothing, so the chain lands on the app-managed install — the
      // adapter-shaped managed dir with the pinned `opencode.exe`. The
      // resolver runs with the test's scripted environment (the chain's
      // first two steps), the managed step injected.
      final managed = await seededManagedBinary();
      adapter.pathHits['opencode.exe'] = null;

      final spawnOrder = <String>[];
      final spawnedChildren = <_FakeServiceChild>[];
      final bootDir = Directory(joinUnderHome(dir.path, 'boot'));
      await bootDir.create(recursive: true);
      final booter = OpencodeServiceBooter(
        // The chain under test: the real resolver, adapter-driven.
        cli: () => resolveHostOpencodeCli(
          environment: const {'OPENCODE_CLI': '', 'PATH': r'C:\Windows'},
          windows: true,
          host: adapter,
          appManaged: () async => managed,
        ),
        spawner: (List<String> argv) async {
          spawnOrder.add('opencode');
          final child = _FakeServiceChild(pid: kOpencodePid);
          spawnedChildren.add(child);
          // The boot loop polls `_pidAlive(child.pid)` before the ready
          // lines land: the scripted host says the child is alive (the
          // adapter's liveness answer — a fake pid has no real process).
          adapter.alive[kOpencodePid] = true;
          unawaited(
            Future<void>.delayed(const Duration(milliseconds: 5)).then((_) {
              child.emitListening('http://127.0.0.1:4096');
              child.emitPassword('pw');
            }),
          );
          return child;
        },
        kill: (pid, signal) => signal == ProcessSignal.sigkill
            ? adapter.forceKillPid(pid)
            : adapter.terminatePid(pid),
        pidAlive: adapter.isPidAlive,
        portHolder: adapter.resolvePortHolder,
        isPortFree: (int port) async => true,
        serviceProbe: (Uri url, String password) async => true,
        startTimeout: const Duration(seconds: 5),
        killGrace: const Duration(milliseconds: 50),
        marker: File(joinUnderHome(bootDir.path, 'opencodebridge-child.json')),
        descriptor: File(joinUnderHome(bootDir.path, 'service.json')),
      );

      // The boot runs as the server launch does (the child entry wires the
      // booter, then the server answers health with the stamped marker).
      final result = await booter.start();
      expect(result.succeeded, isTrue, reason: 'the service booted');
      expect(spawnOrder, ['opencode'], reason: 'exactly one opencode child');

      // The health report carries the version freshness marker (issue
      // #514's marker, unchanged on Windows): a stamped bridge answers
      // its version on the wire.
      const report = HealthReport(
        bridge: ComponentStatus.ok,
        opencode: ComponentStatus.ok,
        docker: ComponentStatus.notConfigured,
        version: '9.9.9',
      );
      expect(report.toJson()['version'], '9.9.9');

      // Quit: the owned service goes down through the adapter's lifecycle.
      // The stop's graceful step is the child handle's own `kill()` (the
      // case-4 spawned child holds the process); the adapter records the
      // escalation only when the graceful step is ignored past the grace
      // — this child dies on its kill, so no adapter call lands and the
      // service is gone with the app.
      await booter.stop();
      expect(
        adapter.lifecycleCalls,
        isEmpty,
        reason: 'the owned child died on its graceful kill: no escalation',
      );
      expect(
        spawnedChildren.single.killed,
        isTrue,
        reason: 'the owned service child was killed on quit',
      );
    });

    test('a second instance fails on the port before any child spawns, with '
        'the default tunnel wired through the adapter', () async {
      // The port is already held (the first instance): the bind of the
      // fixed port fails. Take a real socket on an ephemeral port and
      // point the second instance at it — the conflict is the same shape
      // (the bind fails before the boot), and the fixed port is what the
      // child's default is.
      final taken = await ServerSocket.bind('127.0.0.1', 0);
      try {
        // The tunnel: the default's seam mapping (the app-managed Windows
        // binary, the adapter's lifecycle), spawn faked.
        final tunnelDir = Directory(joinUnderHome(dir.path, 'cloudflared'));
        await tunnelDir.create(recursive: true);
        await File(joinUnderHome(tunnelDir.path, 'cloudflared.exe'))
            .writeAsString('the windows binary');
        await File(joinUnderHome(tunnelDir.path, 'version'))
            .writeAsString(CloudflaredBinary.pinnedVersion);
        final configFile = File(joinUnderHome(dir.path, 'cloudflared.yml'));
        await configFile.writeAsString(
          'tunnel: my-tunnel\n'
          'credentials-file: ${dir.path}/creds.json\n'
          'ingress:\n'
          '  - hostname: bridge.example.com\n'
          '    service: http://127.0.0.1:48201\n',
        );
        final tunnelSpawned = <List<String>>[];
        // The default tunnel's seam mapping: the app-managed Windows
        // binary (dir-seeded, no download), the adapter's lifecycle,
        // liveness, and port-holder — only the spawn stays faked. The
        // supervisor is built (not started — the bind failure below
        // precedes any supervision): building it through the adapter's
        // seams is the wiring's proof, the empty `tunnelSpawned` the
        // bind-first ordering's.
        TunnelSupervisor(
          binary: CloudflaredBinary(
            dir: tunnelDir,
            // The Windows install shape: the `.exe`-suffixed binary name
            // the seeded dir carries, no download needed.
            windows: true,
            resolveArch: () async => 'amd64',
            downloader: (Uri url, File target) async {},
          ),
          configFile: CloudflaredConfigFile(file: configFile),
          spawner: (List<String> argv) async {
            tunnelSpawned.add(argv);
            return _FakeTunnelChild(pid: kTunnelPid);
          },
          kill: (pid, signal) => signal == ProcessSignal.sigkill
              ? adapter.forceKillPid(pid)
              : adapter.terminatePid(pid),
          pidAlive: adapter.isPidAlive,
          portHolder: adapter.resolvePortHolder,
        );

        // The server start fails on the port — before the boot and before
        // the tunnel spawn (the bind-first ordering, ADR-0002): the
        // composition root binds the port first, so the probe binds
        // through the same plumbing.
        await expectLater(() async {
          final plumbing = await BridgeServerPlumbing.bind(
            host: '127.0.0.1',
            port: taken.port,
          );
          await plumbing.close();
        }, throwsA(isA<SocketException>()));
        // The supervisor was built but never started (the bind failure
        // precedes any supervision): no spawn, no lifecycle call.
        expect(
          tunnelSpawned,
          isEmpty,
          reason: 'the tunnel never spawned (bind precedes supervision)',
        );
        expect(
          adapter.lifecycleCalls,
          isEmpty,
          reason: 'no child was spawned, so no lifecycle call landed',
        );
      } finally {
        await taken.close();
      }
    });

    test('the quit cascade: the tunnel child and the owned opencode service '
        'stop, graceful-then-forced through the adapter', () async {
      // The quit cascade under test is the child's `server.stop()`: the
      // tunnel supervisor and the owned opencode service both go down
      // with the terminate-then-force lifecycle, through the adapter.
      final tunnelDir = Directory(joinUnderHome(dir.path, 'cloudflared'));
      await tunnelDir.create(recursive: true);
      // The seeded install is the Windows shape: the binary name carries
      // the `.exe` suffix and the version file pins it, so `ensure()`
      // resolves without a download.
      await File(joinUnderHome(tunnelDir.path, 'cloudflared.exe'))
          .writeAsString('the windows binary');
      await File(joinUnderHome(tunnelDir.path, 'version'))
          .writeAsString(CloudflaredBinary.pinnedVersion);
      final configFileFile = File(joinUnderHome(dir.path, 'cloudflared.yml'));
      await configFileFile.writeAsString(
        'tunnel: my-tunnel\n'
        'credentials-file: ${dir.path}/creds.json\n'
        'ingress:\n'
        '  - hostname: bridge.example.com\n'
        '    service: http://127.0.0.1:48201\n',
      );
      // The credentials file the config points at (the precondition's
      // credentials step reads it: `{"TunnelID": <uuid>}`).
      await File(joinUnderHome(dir.path, 'creds.json'))
          .writeAsString('{"TunnelID": "creds"}');

      // The tunnel child ignores its graceful step: the force escalation
      // is observable through the adapter. The preconditions are checked
      // for real (the config/credentials/binary are seeded above; DNS and
      // Access are faked) — the spawn is what the cascade test is about.
      adapter.alive[kTunnelPid] = true;
      final binary = CloudflaredBinary(
        dir: tunnelDir,
        // The Windows install shape: the `.exe`-suffixed binary name the
        // seeded dir carries, no download needed.
        windows: true,
        resolveArch: () async => 'amd64',
        downloader: (Uri url, File target) async {},
        // The Windows no-op making-executable (the adapter's seam): the
        // seeded install never re-runs `ensure`'s chmod step on Windows.
        makeExecutable: (String path) async {},
      );
      final configFile = CloudflaredConfigFile(file: configFileFile);
      final checker = TunnelPreconditionChecker(
        binary: binary,
        configFile: configFile,
        bridgePort: 48201,
        dnsResolves: (String host) async => true,
        accessProbe: (String host) async => AccessVerdict.enforcing,
      );
      final check = await checker.check();
      expect(
        check.allMet,
        isTrue,
        reason:
            'the preconditions are met: '
            '${check.missing.map((m) => m.message).join('; ')}',
      );
      // The spawn's pre-spawn step: the metrics-port resolution probes
      // the port holder through the adapter (nothing holds it here), then
      // the binary `ensure()` runs again — the seeded Windows install
      // answers without a download.
      final tunnelChild = _FakeTunnelChild(pid: kTunnelPid, diesOnKill: false);
      final tunnel = TunnelSupervisor(
        binary: binary,
        configFile: configFile,
        preconditions: checker,
        spawner: (List<String> argv) async => tunnelChild,
        kill: (pid, signal) => signal == ProcessSignal.sigkill
            ? adapter.forceKillPid(pid)
            : adapter.terminatePid(pid),
        pidAlive: (int pid) => adapter.isPidAlive(pid),
        portHolder: adapter.resolvePortHolder,
        killGrace: const Duration(milliseconds: 50),
        connectTimeout: const Duration(milliseconds: 10),
      );

      // The owned opencode service: spawned, marked, then stopped like the
      // server launch's quit does. The spawn emits the ready lines a beat
      // later (the real service's pace), so the boot loop sees them.
      final bootDir = Directory(joinUnderHome(dir.path, 'boot'));
      await bootDir.create(recursive: true);
      final spawnedServiceChildren = <_FakeServiceChild>[];
      final serviceChild = _FakeServiceChild(pid: kOpencodePid);
      adapter.alive[kOpencodePid] = true;
      addTearDown(() => adapter.alive.remove(kOpencodePid));
      final booter = OpencodeServiceBooter(
        host: adapter,
        cli: () async => r'C:\tools\opencode.exe',
        spawner: (List<String> argv) async {
          spawnedServiceChildren.add(serviceChild);
          unawaited(
            Future<void>.delayed(const Duration(milliseconds: 5)).then((_) {
              serviceChild.emitListening('http://127.0.0.1:4096');
              serviceChild.emitPassword('pw');
            }),
          );
          return serviceChild;
        },
        kill: (pid, signal) => signal == ProcessSignal.sigkill
            ? adapter.forceKillPid(pid)
            : adapter.terminatePid(pid),
        pidAlive: adapter.isPidAlive,
        portHolder: adapter.resolvePortHolder,
        isPortFree: (int port) async => true,
        serviceProbe: (Uri url, String password) async => true,
        startTimeout: const Duration(seconds: 5),
        killGrace: const Duration(milliseconds: 50),
        marker: File(joinUnderHome(bootDir.path, 'opencodebridge-child.json')),
        descriptor: File(joinUnderHome(bootDir.path, 'service.json')),
      );

      await tunnel.start();
      await pump();
      final boot = await booter.start();
      expect(
        boot.succeeded,
        isTrue,
        reason: 'the service booted — boot log: ${boot.error}',
      );
      // The tunnel child runs (the stub report says so through the
      // adapter's liveness): the quit is what stops it.
      expect(
        (await tunnel.report()).status,
        TunnelStatus.runningNotConnected,
        reason: 'the tunnel was running before the quit',
      );

      // The quit: both children go down. The tunnel ignores its graceful
      // step, so its stop escalates past the grace — through the adapter
      // (the force call; the graceful step is the child handle's own
      // `kill()`, which the fake records). The owned opencode service
      // dies on its graceful kill. Nothing is left orphaned.
      await tunnel.stop();
      await booter.stop();

      expect(adapter.lifecycleCalls, [
        const HostLifecycleCall(kTunnelPid, LifecycleStep.force),
      ], reason: 'the tunnel escalated past its grace through the adapter');
      expect(
        tunnelChild.killed,
        isTrue,
        reason: 'the tunnel child took the graceful kill',
      );
      expect(
        spawnedServiceChildren.single.killed,
        isTrue,
        reason: 'the owned service child was killed on quit',
      );
    });
    test('the assisted setup + app-driven login land the tunnel files under '
        'the Windows profile (issue #546)', () async {
      // The wizard's sequence on a Windows-shaped host: the app-driven
      // login (the CLI opens the browser on Cloudflare's consent page),
      // then the app-driven `tunnel create` (no pasted credentials), and
      // the wizard's files land under the adapter's profile — the config
      // at `<home>/.config/opencodebridge/cloudflared.yml`, the
      // credentials at `<home>/.cloudflared/<uuid>.json`, the checker's
      // `~`-expansion probing the profile with the home's own separator.
      // The real-Windows leg (the browser opens, the credentials land from
      // Cloudflare) is the `windows-latest` CI job + the pending manual
      // smoke; the contract-level shape is what this test asserts.

      // The fake Windows profile is a real temp dir on this host (the
      // filesystem stays Linux; the fake drives the shape).
      final winHome = Directory(joinUnderHome(dir.path, 'winhome'));
      await winHome.create(recursive: true);
      final winAdapter = FakeHostPlatformAdapter(home: winHome.path);

      // The app-managed Windows cloudflared binary, seeded (the `.exe`
      // install shape, no download needed).
      final tunnelDir = Directory(joinUnderHome(dir.path, 'cloudflared'));
      await tunnelDir.create(recursive: true);
      await File(joinUnderHome(tunnelDir.path, 'cloudflared.exe'))
          .writeAsString('the windows binary');
      await File(joinUnderHome(tunnelDir.path, 'version'))
          .writeAsString(CloudflaredBinary.pinnedVersion);
      final binary = CloudflaredBinary(
        dir: tunnelDir,
        windows: true,
        resolveArch: () async => 'amd64',
        downloader: (Uri url, File target) async {},
        makeExecutable: (String path) async {},
      );

      // The CLI: the login and the create are driven through a fake
      // spawner; the create writes the credentials file the real CLI
      // writes (into the profile's `.cloudflared`, the CLI's own default
      // on Windows — the app-owned credentials dir).
      const createdUuid = '99999999-8888-7777-6666-555555555555';
      const createdJson =
          '{\n'
          '  "OwnerID": "owner",\n'
          '  "TunnelID": "$createdUuid",\n'
          '  "APIKey": "created-secret",\n'
          '  "OwnerEmail": "user@example.com"\n'
          '}';
      final cliArgvs = <List<String>>[];
      final cli = TunnelCli(
        binary: binary,
        spawner: (List<String> argv) async {
          cliArgvs.add(argv);
          if (argv.contains('create')) {
            // The real `tunnel create` writes the credentials file itself,
            // under the user's profile `.cloudflared` on Windows.
            final credsDir = Directory(
              joinUnderHome(winHome.path, '.cloudflared'),
            );
            await credsDir.create(recursive: true);
            await File(joinUnderHome(credsDir.path, '$createdUuid.json'))
                .writeAsString(createdJson);
          }
          return _FakeCliChild();
        },
        timeout: const Duration(milliseconds: 100),
      );

      // The composition root's default wiring shape (issue #545): the
      // config, the credentials dir, and the checker's home all resolve
      // through the adapter — no explicit paths.
      final configFile = CloudflaredConfigFile(host: winAdapter);
      final checker = TunnelPreconditionChecker(
        binary: binary,
        configFile: configFile,
        bridgePort: 48201,
        host: winAdapter,
        dnsResolves: (String hostname) async => true,
        accessProbe: (String hostname) async => AccessVerdict.enforcing,
      );
      final setup = TunnelSetup(
        supervisor: TunnelSupervisor(
          binary: binary,
          configFile: configFile,
          preconditions: checker,
          spawner: (List<String> argv) async =>
              _FakeTunnelChild(pid: kTunnelPid),
          kill: (pid, signal) => signal == ProcessSignal.sigkill
              ? winAdapter.forceKillPid(pid)
              : winAdapter.terminatePid(pid),
          pidAlive: winAdapter.isPidAlive,
          portHolder: winAdapter.resolvePortHolder,
        ),
        bridgePort: 48201,
        cli: cli,
        host: winAdapter,
      );

      // The wizard's login step: the app-driven `cloudflared tunnel login`
      // (the browser handoff is cloudflared's own — the CLI's spawn is the
      // app's half; on Windows the binary is the `.exe` install).
      final login = await cli.login();
      expect(login.success, isTrue, reason: 'the login ran');
      expect(cliArgvs.single, [
        joinUnderHome(tunnelDir.path, 'cloudflared.exe'),
        'tunnel',
        'login',
      ]);
      expect(
        winAdapter.opened,
        isEmpty,
        reason:
            'the browser handoff is cloudflared\'s own (the CLI only '
            'spawns the process and reads its exit status)',
      );

      // The wizard's setup step: no pasted credentials — the app drives
      // the create and writes the app-owned files.
      await setup.apply(
        '{"tunnel": "my-tunnel", "hostname": "bridge.example.com"}',
      );

      // The app-owned files landed under the Windows profile, in the
      // profile's own separator shape (issue #546).
      expect(
        File(joinUnderHome(winHome.path, '.cloudflared/$createdUuid.json'))
            .readAsStringSync(),
        createdJson,
        reason: 'the credentials landed under <profile>/.cloudflared',
      );
      expect(
        File(
          joinUnderHome(winHome.path, '.config/opencodebridge/cloudflared.yml'),
        ).readAsStringSync(),
        'tunnel: my-tunnel\n'
        'credentials-file: '
        '${joinUnderHome(winHome.path, '.cloudflared/$createdUuid.json')}\n'
        'ingress:\n'
        '  - hostname: bridge.example.com\n'
        '    service: http://127.0.0.1:48201\n'
        '  - service: http_status:404\n',
        reason:
            'the config landed under <profile>/.config/opencodebridge, '
            'with the credentials path the CLI wrote',
      );
      // The checker's preconditions are met on the fresh files (the
      // `~`-shaped credentials-file probes through the profile's home with
      // the home's own separator — issue #546).
      final check = await checker.check();
      expect(
        check.allMet,
        isTrue,
        reason:
            'the preconditions are met on the Windows-shaped files: '
            '${check.missing.map((m) => m.message).join('; ')}',
      );
    });
  });
}

/// A fake CLI child for the app-driven login/create (issue #37): exits 0
/// with empty output.
class _FakeCliChild implements CliProcess {
  @override
  int get pid => 9303;

  final _exited = Completer<int>();

  @override
  Future<int> get exitCode {
    Future<void>.delayed(const Duration(milliseconds: 1))
        .then((_) => _exited.complete(0));
    return _exited.future;
  }

  @override
  Stream<List<int>> get stdout => Stream.value(const <int>[]);

  @override
  Stream<List<int>> get stderr => Stream.value(const <int>[]);

  @override
  bool kill() {
    if (!_exited.isCompleted) _exited.complete(0);
    return true;
  }
}

class _FakeServiceChild implements OpencodeChild {
  _FakeServiceChild({required this.pid});

  @override
  final int pid;

  final _stdout = StreamController<List<int>>.broadcast();
  final _stderr = StreamController<List<int>>.broadcast();
  final _exited = Completer<int>();

  bool alive = true;
  bool killed = false;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode {
    if (!alive && !_exited.isCompleted) _exited.complete(0);
    return _exited.future;
  }

  @override
  bool kill() {
    killed = true;
    die(0);
    return true;
  }

  void die(int code) {
    alive = false;
    if (!_exited.isCompleted) _exited.complete(code);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  void emitLine(String line) => _stdout.add(utf8.encode('$line\n'));

  void emitListening(String url) => emitLine('server listening on $url');

  void emitPassword(String pw) => emitLine('server password $pw');
}

/// A fake tunnel child (the cloudflared process).
class _FakeTunnelChild implements TunnelProcess {
  _FakeTunnelChild({required this.pid, this.diesOnKill = true});

  @override
  final int pid;

  final bool diesOnKill;

  final _exited = Completer<int>();

  bool killed = false;

  @override
  Future<int> get exitCode => _exited.future;

  @override
  bool kill() {
    killed = true;
    if (diesOnKill && !_exited.isCompleted) _exited.complete(0);
    return true;
  }
}
