import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
import 'package:opencodebridge/bridge/core/host_process.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_preconditions.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_supervisor.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// The cloudflared binary file name for the current host OS: `cloudflared.exe`
/// on Windows (the executable suffix the process identity and the PATH lookup
/// carry), `cloudflared` elsewhere (Linux/macOS). Used by test fixtures that
/// write the binary file for [CloudflaredBinary.ensure] to find.
String get kCloudflaredBinaryName =>
    Platform.isWindows ? 'cloudflared.exe' : 'cloudflared';
const String _kCredentialsUuid = '11111111-2222-3333-4444-555555555555';
const int _kChildPid = 4242;

/// A fake supervised child: records kill(), completes its exit code when
/// told (a child with `diesOnKill: false` ignores the SIGTERM).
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

/// The fake host around [TunnelSupervisor]: records every spawn and every
/// signal, and answers the port-holder / pid / scrape probes.
class FakeHost {
  FakeHost(this.dir);

  final Directory dir;

  final List<List<String>> argvs = [];
  final List<FakeTunnelProcess> spawned = [];
  final List<(int, ProcessSignal)> signals = [];
  final Set<int> deadPids = {};

  /// Who holds the primary metrics port, per probe.
  PortHolder? portHolder;

  /// The registered connections the scrape returns.
  int connections = 0;

  /// Whether a freshly spawned child dies on the SIGTERM of [FakeTunnelProcess.kill].
  bool diesOnKill = true;

  /// Whether the orphan dies on the SIGTERM (before the SIGKILL is needed).
  bool orphanDiesOnTerm = true;

  late final File configFile;
  late final CloudflaredConfigFile config;
  late final CloudflaredBinary binary;
  late final TunnelPreconditionChecker preconditions;

  Future<void> setup({bool withConfig = true}) async {
    await File(joinUnderHome(dir.path, kCloudflaredBinaryName))
        .writeAsString('the binary');
    await File(joinUnderHome(dir.path, 'version'))
        .writeAsString(CloudflaredBinary.pinnedVersion);
    configFile = File(joinUnderHome(dir.path, 'cloudflared.yml'));
    if (withConfig) {
      await configFile.writeAsString(
        'tunnel: my-tunnel\n'
        'credentials-file: ${dir.path}/$_kCredentialsUuid.json\n'
        'ingress:\n'
        '  - hostname: bridge.example.com\n'
        '    service: http://127.0.0.1:48201\n',
      );
    }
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
      final child = FakeTunnelProcess(diesOnKill: diesOnKill);
      spawned.add(child);
      return child;
    },
    kill: (int pid, ProcessSignal signal) async {
      signals.add((pid, signal));
      if (signal == ProcessSignal.sigkill) deadPids.add(pid);
      if (orphanDiesOnTerm &&
          signal == ProcessSignal.sigterm &&
          pid != _kChildPid) {
        deadPids.add(pid);
      }
      return true;
    },
    pidAlive: (int pid) => pid == _kChildPid || !deadPids.contains(pid),
    scrape: (int port) async => connections,
    portHolder: (int port) async => portHolder,
    killGrace: const Duration(milliseconds: 50),
    connectTimeout: const Duration(milliseconds: 10),
  );

  FakeTunnelProcess? get lastChild => spawned.isEmpty ? null : spawned.last;
}

void main() {
  late Directory dir;
  late FakeHost host;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('opencodebridge-supervisor');
    host = FakeHost(dir);
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 10));

  Future<TunnelSupervisor> started() async {
    await host.setup();
    final supervisor = host.supervisor();
    await supervisor.start();
    await pump();
    return supervisor;
  }

  group('TunnelSupervisor.start', () {
    test(
      'spawns cloudflared with the pinned argv on the primary port',
      () async {
        final supervisor = await started();
        addTearDown(() => supervisor.stop());

        // `cloudflared tunnel [tunnel command options] run [TUNNEL]`: the
        // command options go before `run`, the tunnel name is the last
        // argument; anything else makes the CLI refuse the command.
        expect(host.argvs, [
          [
            joinUnderHome(dir.path, kCloudflaredBinaryName),
            'tunnel',
            '--config',
            joinUnderHome(dir.path, 'cloudflared.yml'),
            '--no-autoupdate',
            '--metrics',
            '127.0.0.1:$kPrimaryMetricsPort',
            'run',
            'my-tunnel',
          ],
        ]);
        expect(supervisor.metricsPort, kPrimaryMetricsPort);
      },
    );

    test('does not spawn while a precondition is missing', () async {
      await host.setup(withConfig: false);
      final supervisor = host.supervisor();
      await supervisor.start();
      await pump();

      expect(host.spawned, isEmpty);
      final report = await supervisor.report();
      expect(report.status, TunnelStatus.installedNotRunning);
      await supervisor.stop();
    });
  });

  group('TunnelSupervisor orphan handling', () {
    test('terminates a cloudflared orphan holding the primary port', () async {
      host.portHolder = const PortHolder(pid: 999, isCloudflared: true);
      final supervisor = await started();
      addTearDown(() => supervisor.stop());

      expect(host.signals, [(999, ProcessSignal.sigterm)]);
      final argv = host.argvs.single;
      expect(
        argv[argv.indexOf('--metrics') + 1],
        '127.0.0.1:$kPrimaryMetricsPort',
      );
    });

    test('falls back to the fallback port for a foreign holder', () async {
      host.portHolder = const PortHolder(pid: 999, isCloudflared: false);
      final supervisor = await started();
      addTearDown(() => supervisor.stop());

      expect(host.signals, isEmpty);
      final argv = host.argvs.single;
      expect(
        argv[argv.indexOf('--metrics') + 1],
        '127.0.0.1:$kFallbackMetricsPort',
      );
    });
  });

  group('TunnelSupervisor respawning', () {
    test('respawns a child that exits', () async {
      final supervisor = await started();
      addTearDown(() => supervisor.stop());

      host.lastChild!.exit(1);
      await pump();

      expect(host.spawned.length, 2);
    });

    test('stops respawning after the cap, and restart() respawns', () async {
      final supervisor = await started();
      addTearDown(() => supervisor.stop());

      // Initial child + 3 auto-respawns fill the cap of 3.
      for (var i = 0; i < 3; i++) {
        host.lastChild!.exit(1);
        await pump();
      }
      expect(host.spawned.length, 4);
      // The 4th child's exit hits the cap: no 5th spawn.
      host.lastChild!.exit(1);
      await pump();
      expect(host.spawned.length, 4);
      expect(supervisor.respawnCapExhausted, isTrue);

      await supervisor.restart();
      await pump();
      expect(host.spawned.length, 5);
    });
  });

  group('TunnelSupervisor.stop', () {
    test('SIGTERMs a well-behaved child and waits for its exit', () async {
      final supervisor = await started();
      await supervisor.stop();

      expect(host.lastChild!.killed, isTrue);
      expect(
        host.signals,
        isEmpty, // No SIGKILL needed.
      );
    });

    test('escalates to SIGKILL after the grace period', () async {
      host.diesOnKill = false;
      final supervisor = await started();
      await supervisor.stop();

      expect(host.signals, [(_kChildPid, ProcessSignal.sigkill)]);
    });
  });

  group('TunnelSupervisor.report', () {
    // The cloudflared-shaped report is dead code since the Tailscale pivot
    // (ADR-0014, ticket #654): the endpoints answer the Tailscale lifecycle
    // report, never this one. These tests pin the stub's contract until the
    // cleanup ticket #659 removes the whole supervisor.
    test('the stub answers the lifecycle state for a running child', () async {
      host.connections = 3;
      final supervisor = await started();
      addTearDown(() => supervisor.stop());

      final report = await supervisor.report();
      expect(report.status, TunnelStatus.runningNotConnected);
    });

    test('the stub answers installed_not_running when no child runs', () async {
      await host.setup();
      final supervisor = host.supervisor();
      addTearDown(() => supervisor.stop());

      final report = await supervisor.report();
      expect(report.status, TunnelStatus.installedNotRunning);
    });
  });

  group('TunnelSupervisor.check', () {
    test('spawns the child when every step is met', () async {
      await host.setup();
      host.connections = 3;
      final supervisor = host.supervisor();
      addTearDown(() => supervisor.stop());

      final check = await supervisor.check();

      expect(check, isNotNull);
      expect(check!.allMet, isTrue);
      expect(host.spawned, hasLength(1));
      final report = await supervisor.report();
      expect(report.status, TunnelStatus.runningNotConnected);
    });

    test('does not spawn while a step is missing', () async {
      await host.setup(withConfig: false);
      final supervisor = host.supervisor();
      addTearDown(() => supervisor.stop());

      final check = await supervisor.check();

      expect(check!.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.config]);
      expect(host.spawned, isEmpty);
    });

    test('leaves a running child alone', () async {
      final supervisor = await started();
      addTearDown(() => supervisor.stop());

      final check = await supervisor.check();

      expect(check!.allMet, isTrue);
      expect(host.spawned, hasLength(1));
    });
  });

  group('TunnelSupervisor.applySetup', () {
    test(
      're-runs the pass and (re)starts the child on the fresh files',
      () async {
        final supervisor = await started();
        addTearDown(() => supervisor.stop());
        final firstChild = host.lastChild;

        host.connections = 3;
        await supervisor.applySetup();

        expect(host.spawned, hasLength(2));
        expect(firstChild!.killed, isTrue);
        final report = await supervisor.report();
        expect(report.status, TunnelStatus.runningNotConnected);
      },
    );

    test('spawns the child when none runs and every step is met', () async {
      await host.setup(withConfig: false);
      final supervisor = host.supervisor();
      addTearDown(() => supervisor.stop());
      expect(host.spawned, isEmpty);

      host.connections = 3;
      await host.configFile.writeAsString(
        'tunnel: my-tunnel\n'
        'credentials-file: ${dir.path}/$_kCredentialsUuid.json\n'
        'ingress:\n'
        '  - hostname: bridge.example.com\n'
        '    service: http://127.0.0.1:48201\n',
      );
      await supervisor.applySetup();

      expect(host.spawned, hasLength(1));
    });

    test('leaves the child untouched while a step is missing', () async {
      final supervisor = await started();
      addTearDown(() => supervisor.stop());
      final firstChild = host.lastChild;

      await host.configFile.delete();
      await supervisor.applySetup();

      expect(host.spawned, hasLength(1));
      expect(firstChild!.killed, isFalse);
      // The child was left running (the setup step is missing, so
      // applySetup did not touch it): the stub reports it as running.
      final report = await supervisor.report();
      expect(report.status, TunnelStatus.runningNotConnected);
    });
  });

  group('TunnelSupervisor on the Windows-shaped adapter (issue #543)', () {
    // The supervisor's logic is platform-agnostic (the ticket's hard
    // invariant); the host facts come from the adapter. These tests drive
    // the adapter-injected supervisor with a [FakeHostPlatformAdapter] —
    // Windows-shaped behavior on Linux — and assert the lifecycle call
    // order the adapter records: terminate first, force only past the
    // grace, never a raw signal.
    late FakeHostPlatformAdapter adapter;
    late FakeHost winHost;

    setUp(() async {
      adapter = FakeHostPlatformAdapter();
      winHost = FakeHost(dir);
      await winHost.setup();
    });

    /// The supervisor wired through the adapter (the composition root's
    /// `defaultTunnel` mapping): the lifecycle seams, liveness, and
    /// port-holder resolution all come from [adapter]; only the spawn and
    /// the scrape stay faked (the child is a fake process either way).
    winSupervisor() => TunnelSupervisor(
      binary: winHost.binary,
      configFile: winHost.config,
      preconditions: winHost.preconditions,
      spawner: (List<String> argv) async {
        winHost.argvs.add(argv);
        final child = FakeTunnelProcess(diesOnKill: winHost.diesOnKill);
        winHost.spawned.add(child);
        return child;
      },
      kill: (pid, signal) => signal == ProcessSignal.sigkill
          ? adapter.forceKillPid(pid)
          : adapter.terminatePid(pid),
      pidAlive: adapter.isPidAlive,
      portHolder: adapter.resolvePortHolder,
      killGrace: const Duration(milliseconds: 50),
      connectTimeout: const Duration(milliseconds: 10),
    );

    test(
      'the orphan lifecycle is terminate-then-force, in that order',
      () async {
        // A cloudflared orphan holds the primary metrics port and ignores
        // the graceful step: the supervisor terminates it, waits the grace,
        // and escalates — through the adapter, never a raw signal.
        adapter.portHolders[kPrimaryMetricsPort] = const PortHolder(
          pid: 999,
          isCloudflared: true,
        );
        adapter.alive[999] = true; // The orphan never dies: force is needed.

        final supervisor = winSupervisor();
        await supervisor.start();
        await pump();

        expect(adapter.lifecycleCalls, [
          const HostLifecycleCall(999, LifecycleStep.terminate),
          const HostLifecycleCall(999, LifecycleStep.force),
        ], reason: 'terminate first, force past the grace');
        // The supervisor logic is unchanged: the child spawned on the
        // primary port (the orphan was cleared).
        final argv = winHost.argvs.single;
        expect(
          argv[argv.indexOf('--metrics') + 1],
          '127.0.0.1:$kPrimaryMetricsPort',
        );
        await supervisor.stop();
      },
    );

    test('a graceful orphan is not force-killed', () async {
      // The orphan dies on the graceful step: no force call lands.
      adapter.portHolders[kPrimaryMetricsPort] = const PortHolder(
        pid: 999,
        isCloudflared: true,
      );
      adapter.alive[999] = true;

      final supervisor = winSupervisor();
      // The orphan dies on the terminate: the graceful step removes it.
      final terminateOnce = adapter.terminatePid;
      adapter.killVerdict = true;
      // Simulate the orphan taking the signal: mark it dead once the
      // graceful call lands (the fake's alive map is read by the grace loop).
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 10)).then((_) {
          adapter.alive.remove(999);
        }),
      );
      expect(terminateOnce, isNotNull);

      await supervisor.start();
      await pump();

      expect(adapter.lifecycleCalls, [
        const HostLifecycleCall(999, LifecycleStep.terminate),
      ], reason: 'the graceful step was enough: no force');
      await supervisor.stop();
    });

    test('a foreign metrics-port holder sends no signal at all', () async {
      // The holder is not cloudflared: the supervisor falls back to the
      // fallback port and signals nobody (orphan handling is
      // cloudflared-only — unchanged platform-agnostic logic).
      adapter.portHolders[kPrimaryMetricsPort] = const PortHolder(
        pid: 888,
        isCloudflared: false,
      );

      final supervisor = winSupervisor();
      await supervisor.start();
      await pump();

      expect(adapter.lifecycleCalls, isEmpty);
      final argv = winHost.argvs.single;
      expect(
        argv[argv.indexOf('--metrics') + 1],
        '127.0.0.1:$kFallbackMetricsPort',
      );
      await supervisor.stop();
    });

    test('the capped respawn accounting is unchanged under the adapter (issue '
        '#545): cap of 3 in the window, then manual restart only', () async {
      // The respawn policy is platform-agnostic supervisor logic (the
      // ticket's hard invariant): under the adapter-wired supervisor the
      // cap counts exactly as on Linux — initial child + 3 auto-respawns
      // fill it, the 4th exit stops the respawn, and a manual restart()
      // resets it.
      adapter.portHolders[kPrimaryMetricsPort] = null;
      adapter.alive[_kChildPid] = true;

      final supervisor = winSupervisor();
      await supervisor.start();
      await pump();
      expect(winHost.spawned, hasLength(1));

      // Initial child + 3 auto-respawns fill the cap of 3.
      for (var i = 0; i < 3; i++) {
        winHost.lastChild!.exit(1);
        await pump();
      }
      expect(winHost.spawned, hasLength(4));

      // The 4th child's exit hits the cap: no 5th spawn, and the
      // supervisor reports no running child until a manual restart.
      winHost.lastChild!.exit(1);
      await pump();
      expect(winHost.spawned, hasLength(4));
      expect(supervisor.respawnCapExhausted, isTrue);
      expect(
        (await supervisor.report()).status,
        TunnelStatus.installedNotRunning,
      );

      // A manual restart resets the cap and spawns again — the
      // user-driven recovery, unchanged.
      await supervisor.restart();
      await pump();
      expect(winHost.spawned, hasLength(5));
      expect(supervisor.respawnCapExhausted, isFalse);
      await supervisor.stop();
    });

    test(
      'stop escalates the child through the adapter, never a raw signal',
      () async {
        // A child that ignores the graceful kill(): the supervisor's stop
        // escalates through the adapter's force step.
        adapter.portHolders[kPrimaryMetricsPort] = null;
        winHost.diesOnKill = false;

        final supervisor = winSupervisor();
        await supervisor.start();
        await pump();
        expect(adapter.lifecycleCalls, isEmpty, reason: 'nothing to kill yet');

        await supervisor.stop();

        // The child handle took the graceful kill() (its own, not the
        // adapter's); the escalation past the grace went through the
        // adapter's force step.
        expect(winHost.lastChild!.killed, isTrue);
        expect(adapter.lifecycleCalls, [
          const HostLifecycleCall(_kChildPid, LifecycleStep.force),
        ]);
      },
    );
  });
}
