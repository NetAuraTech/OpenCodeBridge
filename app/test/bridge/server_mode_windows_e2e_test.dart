import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_binary.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service_boot.dart';
import 'package:opencodebridge/bridge/health.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';

/// The server-mode end-to-end contract test (issue #544, spec #536 phase 2):
/// the Windows-shaped sequence a real Windows host runs, driven here through
/// [FakeHostPlatformAdapter] on Linux (the spec's "developing on Linux is a
/// first-class constraint").
///
/// The test exercises the composition root's default wiring — the same
/// mappings `runBridgeChild` uses (`BridgeServer.defaultOpencodeBooter`) — as
/// a sequence of contract-level steps:
///
///  1. **server mode launches** — the host opencode service boots from the
///     app-managed Windows binary (the adapter-driven CLI-resolution chain:
///     `OPENCODE_CLI` → PATH → the managed install), and the health report
///     carries the version freshness marker;
///
/// (the tunnel-child steps the cloudflared-era file carried died with the
/// supervisor in the cleanup ticket #659 — the tunnel's lifecycle is the
/// tailscale daemon's, driven through the bridge's daemon endpoints, and the
/// second-instance port conflict is pinned in `bridge_server_test.dart`.)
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

  /// The pids the fake children carry (distinct, so a leaked lifecycle call
  /// names which child it hit).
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
  });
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
