import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_binary.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_cli.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_descriptor_bootstrap.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_http_service.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service_boot.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';

import '../../../support/posix_skip.dart';

/// The environment for the real-e2e child that isolates opencode's own state
/// home in [home] (issue #596's Windows leg): the home variable is the host's
/// own — `HOME` on a POSIX host; `USERPROFILE` on a Windows host, where
/// opencode's state dir hangs off the profile (the same
/// `.local/state/opencode` shape the booter resolves through the adapter).
Map<String, String> isolatedHomeEnvironment(String home) => {
  ...Platform.environment,
  if (Platform.isWindows) 'USERPROFILE': home else 'HOME': home,
};

/// A fake opencode child (the `opencode serve` process): controllable
/// stdout/stderr (the `server listening on …` / `server password …` lines),
/// a settable liveness, and a kill that records the SIGTERM. A
/// `diesOnKill: false` child ignores the SIGTERM so the SIGKILL escalation
/// is observable.
class FakeOpencodeChild implements OpencodeChild {
  FakeOpencodeChild({this.pid = 424242, this.diesOnKill = true});

  @override
  final int pid;

  final bool diesOnKill;

  final _stdout = StreamController<List<int>>.broadcast();
  final _stderr = StreamController<List<int>>.broadcast();
  final _exited = Completer<int>();

  final List<ProcessSignal> kills = [];

  /// Whether the process is still alive (a false liveness is the boot's
  /// early-exit path).
  bool alive = true;

  bool get killed => kills.isNotEmpty;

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
    if (alive) kills.add(ProcessSignal.sigterm);
    if (diesOnKill) die(0);
    return alive;
  }

  void die(int code) {
    alive = false;
    if (!_exited.isCompleted) _exited.complete(code);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  void emitListening(String url) => emitLine('server listening on $url');

  void emitPassword(String pw) => emitLine('server password $pw');

  /// Emits one of the child's stdout lines (the ready handshake).
  void emitLine(String line) => _stdout.add(utf8.encode('$line\n'));
}

/// The fake host around [OpencodeServiceBooter]: records every spawn and
/// signal and answers the port-holder / pid-alive / port-free / service
/// probes. The marker and descriptor live in [dir].
class FakeHost {
  FakeHost(this.dir);

  final Directory dir;

  final List<List<String>> argvs = [];
  final List<FakeOpencodeChild> spawned = [];

  /// The pids signalled, with the signal.
  final List<(int, ProcessSignal)> signals = [];

  /// Who holds the port of a re-attached (case-2) service, per probe.
  PortHolder? portHolder;

  /// Whether the holder dies on the SIGTERM (before the SIGKILL is needed).
  bool holderDiesOnTerm = true;

  final Set<int> deadPids = {};

  /// The opencode CLI path (the `OPENCODE_CLI`/PATH/app-managed resolution is
  /// stubbed to this).
  String? cli;

  /// Whether the service at the resolved url answers (the Basic-auth
  /// `GET /api/session` probe) — the default answer, consumed after any
  /// scripted [probeResults].
  bool serviceAnswers = false;

  /// Scripted probe answers (consumed one per call, in order): a `false`
  /// first entry models a transient failure (the re-check path).
  final List<bool> probeResults = [];

  /// Where each probe was aimed (issue #591): the url string, in call order.
  final List<String> probeUrls = [];

  /// Whether the port holder is the opencode service (the case-2 stop's
  /// identity check).
  bool holderIsOpencode = true;

  /// Whether the base port is free (`true` → the base port is used).
  bool basePortFree = true;

  /// When set, the default spawner makes the spawned child report ready (the
  /// `server listening on …` + `server password …` lines) and the service
  /// answer, on spawn.
  bool emitReadyOnSpawn = false;

  /// The url a ready child reports.
  String readyUrl = 'http://127.0.0.1:4096';

  /// A custom spawner (the boot's early-exit / never-ready children); `null`
  /// uses the default spawn.
  Future<OpencodeChild> Function(List<String> argv)? spawner;

  String get markerPath => '${dir.path}/opencodebridge-child.json';

  String get descriptorPath => '${dir.path}/service.json';

  File get markerFile => File(markerPath);

  File get descriptorFile => File(descriptorPath);

  OpencodeServiceBooter booter({
    Duration startTimeout = const Duration(seconds: 20),
    Duration killGrace = const Duration(milliseconds: 50),
    int portBase = 4096,
  }) {
    return OpencodeServiceBooter(
      cli: () async => cli,
      spawner: (List<String> argv) async =>
          (spawner ?? _defaultSpawn).call(argv),
      kill: (int pid, ProcessSignal signal) async {
        signals.add((pid, signal));
        if (signal == ProcessSignal.sigkill) deadPids.add(pid);
        if (holderDiesOnTerm && signal == ProcessSignal.sigterm) {
          deadPids.add(pid);
        }
        return true;
      },
      pidAlive: (int pid) {
        if (deadPids.contains(pid)) return false;
        // A spawned child that has died on its own (not via a host signal)
        // is not alive either.
        for (final child in spawned) {
          if (child.pid == pid && !child.alive) return false;
        }
        return true;
      },
      portHolder: (int port) async => portHolder,
      isPortFree: (int port) async => port == portBase ? basePortFree : true,
      serviceProbe: (Uri url, String password) async {
        probeUrls.add(url.toString());
        return probeResults.isNotEmpty
            ? probeResults.removeAt(0)
            : serviceAnswers;
      },
      processIsOpencode: (int pid) => holderIsOpencode,
      startTimeout: startTimeout,
      killGrace: killGrace,
      portBase: portBase,
      marker: markerFile,
      descriptor: descriptorFile,
    );
  }

  Future<OpencodeChild> _defaultSpawn(List<String> argv) async {
    argvs.add(argv);
    final child = FakeOpencodeChild();
    spawned.add(child);
    if (emitReadyOnSpawn) {
      serviceAnswers = true;
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 10)).then((_) {
          child.emitListening(readyUrl);
          child.emitPassword('pw');
        }),
      );
    }
    return child;
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('opencodebridge-boot');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('resolution order', () {
    test('no service: the app spawns its own (case 4) and owns it', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.emitReadyOnSpawn = true;
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(result.owned, isTrue, reason: 'a spawned service is the app’s');
      expect(result.url, 'http://127.0.0.1:4096');
      expect(result.password, 'pw');
      expect(host.argvs, [
        ['/bin/opencode', 'serve', '--hostname', '127.0.0.1', '--port', '4096'],
      ]);
      // The descriptor (the bridge reads it) and the marker (the app’s
      // ownership) are both written.
      expect(host.descriptorFile.existsSync(), isTrue);
      expect(host.markerFile.existsSync(), isTrue);
      final descriptor = jsonDecode(
        host.descriptorFile.readAsStringSync(),
      ) as Map<String, Object?>;
      expect(descriptor, {'url': 'http://127.0.0.1:4096', 'password': 'pw'});
      expect(host.spawned.single.alive, isTrue, reason: 'the child is left up');
    });

    test(
      'case 2: a previous instance’s child still alive → attach, owned',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.serviceAnswers = true;
        await host.markerFile.writeAsString(
          '{"url":"http://127.0.0.1:4100","password":"old"}',
        );
        final booter = host.booter();

        final result = await booter.start();

        expect(result.succeeded, isTrue);
        expect(
          result.owned,
          isTrue,
          reason: 'a re-attached child is the app’s',
        );
        expect(result.url, 'http://127.0.0.1:4100');
        expect(result.password, 'old');
        expect(host.argvs, isEmpty, reason: 'never spawn a second service');
      },
    );

    test('case 2: a stale marker (previous child gone) is removed and '
        'resolution continues to the spawn', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      // The marker is present but the service does not answer (dead child).
      host.serviceAnswers = false;
      await host.markerFile.writeAsString(
        '{"url":"http://127.0.0.1:4100","password":"old"}',
      );
      host.emitReadyOnSpawn = true;
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(result.owned, isTrue);
      expect(result.url, 'http://127.0.0.1:4096');
      // A fresh spawn happened (the stale marker was removed and replaced).
      expect(host.argvs, hasLength(1));
      expect(host.markerFile.existsSync(), isTrue);
      final marker = jsonDecode(
        host.markerFile.readAsStringSync(),
      ) as Map<String, Object?>;
      expect(marker['url'], 'http://127.0.0.1:4096');
    });

    test(
      'case 3: a live service.json that answers → attach, never owned',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.serviceAnswers = true;
        await host.descriptorFile.writeAsString(
          '{"url":"http://127.0.0.1:4200","password":"user"}',
        );
        final booter = host.booter();

        final result = await booter.start();

        expect(result.succeeded, isTrue);
        expect(
          result.owned,
          isFalse,
          reason: 'a user/TUI service is never the app’s (never stopped)',
        );
        expect(result.url, 'http://127.0.0.1:4200');
        expect(host.argvs, isEmpty, reason: 'never spawn over a live service');
      },
    );

    test('a stale service.json (service dead) does not attach; the app '
        'spawns', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = false;
      await host.descriptorFile.writeAsString(
        '{"url":"http://127.0.0.1:4200","password":"user"}',
      );
      host.emitReadyOnSpawn = true;
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(result.owned, isTrue);
      expect(host.argvs, hasLength(1));
    });

    test(
      'start is idempotent: a second call reuses the instance’s service',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.emitReadyOnSpawn = true;
        final booter = host.booter();

        final first = await booter.start();
        final second = await booter.start();

        expect(identical(first, second), isTrue);
        expect(host.argvs, hasLength(1), reason: 'never spawn twice');
      },
    );

    test('a transient case-3 probe failure is re-checked: attach, no spawn, '
        'the user’s descriptor is kept', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.emitReadyOnSpawn = true; // Would be ready if case 4 were reached.
      // The first probe (the user's live service) times out; the re-check
      // answers — a transient failure, not a dead service.
      host.probeResults.add(false);
      host.serviceAnswers = true;
      await host.descriptorFile.writeAsString(
        '{"url":"http://127.0.0.1:4200","password":"user"}',
      );
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(result.owned, isFalse, reason: 'attached, never the app’s');
      expect(result.url, 'http://127.0.0.1:4200');
      expect(
        host.argvs,
        isEmpty,
        reason: 'a blip never spawns a second service',
      );
      // The user's descriptor is intact (not overwritten by an app child).
      final descriptor = jsonDecode(
        host.descriptorFile.readAsStringSync(),
      ) as Map<String, Object?>;
      expect(descriptor['url'], 'http://127.0.0.1:4200');
      expect(descriptor['password'], 'user');
    });
  });

  group('spawn', () {
    test('a missing CLI fails the boot and the bridge stays up', () async {
      final host = FakeHost(dir);
      host.cli = null; // No OPENCODE_CLI, no PATH, no app-managed install.
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isFalse);
      expect(result.owned, isFalse);
      expect(result.error, isNotNull);
      expect(result.error, contains('no opencode CLI'));
      expect(host.argvs, isEmpty, reason: 'nothing to spawn');
      expect(host.markerFile.existsSync(), isFalse);
      expect(host.descriptorFile.existsSync(), isFalse);
    });

    test('a boot timeout stops the child and leaves no descriptor', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = false; // The service never answers.
      final booter = host.booter(
        startTimeout: const Duration(milliseconds: 200),
      );
      // Spawn a child that never reports ready.
      host.spawner = (List<String> argv) async {
        host.argvs.add(argv);
        final child = FakeOpencodeChild();
        host.spawned.add(child);
        child.emitLine('starting…');
        return child;
      };

      final result = await booter.start();

      expect(result.succeeded, isFalse);
      expect(result.error, contains('did not answer within'));
      expect(
        host.spawned.single.killed,
        isTrue,
        reason: 'the child is stopped',
      );
      expect(host.markerFile.existsSync(), isFalse);
      expect(host.descriptorFile.existsSync(), isFalse);
    });

    test('a child that exits during boot fails and is cleaned up', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      final booter = host.booter(startTimeout: const Duration(seconds: 5));
      host.spawner = (List<String> argv) async {
        host.argvs.add(argv);
        final child = FakeOpencodeChild();
        host.spawned.add(child);
        child.emitLine('boom');
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 10))
              .then((_) => child.die(1)),
        );
        return child;
      };

      final result = await booter.start();

      expect(result.succeeded, isFalse);
      expect(result.error, contains('exited during boot'));
      expect(host.markerFile.existsSync(), isFalse);
      expect(host.descriptorFile.existsSync(), isFalse);
    });

    test('a taken base port uses the bounded increment', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.basePortFree = false; // Port 4096 is taken → 4097.
      host.emitReadyOnSpawn = true;
      host.readyUrl = 'http://127.0.0.1:4097';
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(host.argvs, [
        ['/bin/opencode', 'serve', '--hostname', '127.0.0.1', '--port', '4097'],
      ]);
      expect(result.url, 'http://127.0.0.1:4097');
    });

    test('the spawn is on loopback with an explicit port', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.emitReadyOnSpawn = true;
      final booter = host.booter();

      await booter.start();

      expect(host.argvs.single.first, '/bin/opencode');
      expect(host.argvs.single, contains('serve'));
      expect(host.argvs.single, contains('--hostname'));
      expect(host.argvs.single, contains('127.0.0.1'));
      expect(host.argvs.single, contains('--port'));
    });
  });

  group('stop (ownership)', () {
    test(
      'a spawned (case-4) child is SIGTERM’d and the files are removed',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.emitReadyOnSpawn = true;
        final booter = host.booter(killGrace: const Duration(milliseconds: 50));
        await booter.start();

        await booter.stop();

        final child = host.spawned.single;
        expect(child.kills, isNotEmpty, reason: 'a SIGTERM was sent');
        expect(child.kills.first, ProcessSignal.sigterm);
        expect(host.markerFile.existsSync(), isFalse);
        expect(host.descriptorFile.existsSync(), isFalse);
        expect(child.alive, isFalse, reason: 'the child exited on the SIGTERM');
      },
    );

    test('a child that ignores the SIGTERM is escalated to SIGKILL', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      final booter = host.booter(killGrace: const Duration(milliseconds: 50));
      host.spawner = (List<String> argv) async {
        host.argvs.add(argv);
        final child = FakeOpencodeChild(diesOnKill: false);
        host.spawned.add(child);
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 10)).then((_) {
            child.emitListening('http://127.0.0.1:4096');
            child.emitPassword('pw');
          }),
        );
        host.serviceAnswers = true;
        return child;
      };
      await booter.start();

      await booter.stop();

      final child = host.spawned.single;
      expect(
        child.kills,
        contains(ProcessSignal.sigterm),
        reason: 'the SIGTERM comes first',
      );
      expect(
        host.signals,
        anyElement((s) => s.$1 == child.pid && s.$2 == ProcessSignal.sigkill),
        reason: 'escalation to SIGKILL after the grace',
      );
    });

    test('a re-attached (case-2) service is stopped by port, and the '
        'descriptor that is the app’s is removed', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = true;
      host.portHolder = const PortHolder(pid: 777, isCloudflared: false);
      await host.markerFile.writeAsString(
        '{"url":"http://127.0.0.1:4100","password":"old"}',
      );
      await host.descriptorFile.writeAsString(
        '{"url":"http://127.0.0.1:4100","password":"old"}',
      );
      final booter = host.booter();
      await booter.start();

      await booter.stop();

      expect(
        host.signals,
        anyElement((s) => s.$1 == 777 && s.$2 == ProcessSignal.sigterm),
        reason: 'the re-attached service’s pid is stopped by port',
      );
      expect(host.argvs, isEmpty, reason: 'nothing was spawned this run');
      expect(host.markerFile.existsSync(), isFalse);
      expect(host.descriptorFile.existsSync(), isFalse);
    });

    test(
      'a re-attached (case-2) service whose descriptor belongs to '
      'someone else is stopped, but the foreign descriptor is kept',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.serviceAnswers = true;
        host.portHolder = const PortHolder(pid: 777, isCloudflared: false);
        await host.markerFile.writeAsString(
          '{"url":"http://127.0.0.1:4100","password":"old"}',
        );
        // A foreign descriptor (a different url) must not be deleted.
        await host.descriptorFile.writeAsString(
          '{"url":"http://127.0.0.1:9999","password":"foreign"}',
        );
        final booter = host.booter();
        await booter.start();

        await booter.stop();

        expect(host.markerFile.existsSync(), isFalse);
        expect(host.descriptorFile.existsSync(), isTrue);
      },
    );

    test('an attached (case-3) service is never stopped', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = true;
      await host.descriptorFile.writeAsString(
        '{"url":"http://127.0.0.1:4200","password":"user"}',
      );
      final booter = host.booter();
      await booter.start();

      await booter.stop();

      expect(host.signals, isEmpty, reason: 'never touch a user/TUI service');
      expect(host.argvs, isEmpty);
      expect(host.descriptorFile.existsSync(), isTrue);
    });

    test('a re-attached (case-2) service whose port is now held by a foreign '
        'process is left alone', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = true;
      host.portHolder = const PortHolder(pid: 777, isCloudflared: false);
      host.holderIsOpencode = false; // The port was re-assigned.
      await host.markerFile.writeAsString(
        '{"url":"http://127.0.0.1:4100","password":"old"}',
      );
      final booter = host.booter();
      await booter.start();

      await booter.stop();

      expect(
        host.signals,
        isEmpty,
        reason: 'the foreign holder of the port is never signalled',
      );
      expect(host.markerFile.existsSync(), isFalse);
    });
  });

  group('boot log (the log surface)', () {
    test('the child’s stdout lines are kept and forwarded to emit', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.emitReadyOnSpawn = true;
      final booter = host.booter();
      final lines = <String>[];
      booter.emit = lines.add;

      await booter.start();

      expect(
        booter.bootLog,
        containsAll([
          'server listening on http://127.0.0.1:4096',
          'server password pw',
        ]),
      );
      expect(lines, contains('server password pw'));
    });
  });

  group('the wildcard descriptor url (issue #591)', () {
    // The shape the opencode CLI (v2.5.1) actually writes: the LISTEN
    // address, `0.0.0.0`. Connecting to it is invalid on Windows
    // (errno 10057 — no Linux-style aliasing), so the attach probes and
    // the attached result must aim at the loopback connect form.
    test(
      'case 3: a 0.0.0.0 descriptor attaches through the loopback probe',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.serviceAnswers = true;
        await host.descriptorFile.writeAsString(
          '{"url":"http://0.0.0.0:4200","password":"user"}',
        );
        final booter = host.booter();

        final result = await booter.start();

        expect(
          result.succeeded,
          isTrue,
          reason:
              'the user service behind a wildcard listen url is reachable '
              '(the #591 attach failure: probing 0.0.0.0 as written)',
        );
        expect(result.owned, isFalse, reason: 'attached, never the app’s');
        expect(
          host.probeUrls,
          isNotEmpty,
          reason: 'the probe ran — aimed at the loopback form',
        );
        expect(
          host.probeUrls.first,
          'http://127.0.0.1:4200',
          reason: 'the wildcard 0.0.0.0 connects as 127.0.0.1',
        );
        expect(
          result.url,
          'http://127.0.0.1:4200',
          reason: 'the attached url the bridge talks to is the connect form',
        );
        expect(host.argvs, isEmpty, reason: 'never spawn over a live service');
      },
    );

    test(
      'case 2: a 0.0.0.0 marker re-attaches through the loopback probe',
      () async {
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.serviceAnswers = true;
        await host.markerFile.writeAsString(
          '{"url":"http://0.0.0.0:4100","password":"old"}',
        );
        final booter = host.booter();

        final result = await booter.start();

        expect(result.succeeded, isTrue);
        expect(
          result.owned,
          isTrue,
          reason: 'a re-attached child is the app’s',
        );
        expect(
          host.probeUrls.first,
          'http://127.0.0.1:4100',
          reason: 'the marker’s wildcard url probes as loopback',
        );
        expect(result.url, 'http://127.0.0.1:4100');
      },
    );

    test('the IPv6 wildcard [::] connects as [::1]', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = true;
      await host.descriptorFile.writeAsString(
        '{"url":"http://[::]:4200","password":"user"}',
      );
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(
        host.probeUrls.first,
        'http://[::1]:4200',
        reason: 'the IPv6 wildcard connects as loopback IPv6',
      );
    });

    test('a concrete host is probed as written (no rewriting)', () async {
      final host = FakeHost(dir);
      host.cli = '/bin/opencode';
      host.serviceAnswers = true;
      await host.descriptorFile.writeAsString(
        '{"url":"http://opencode.local:4200","password":"user"}',
      );
      final booter = host.booter();

      final result = await booter.start();

      expect(result.succeeded, isTrue);
      expect(host.probeUrls.first, 'http://opencode.local:4200');
    });
  });

  group('descriptor compatibility', () {
    test(
      'the descriptor the booter writes reads back through the bootstrap',
      () async {
        // The whole point of the app writing `service.json` (a directly-invoked
        // `opencode serve` writes none — issue #83): the descriptor bootstrap
        // (issue #620 — the one module the clients' `fromHost` read through)
        // must read exactly what the booter writes. The client-lockstep
        // equivalence test this replaced is now the module's own test.
        final host = FakeHost(dir);
        host.cli = '/bin/opencode';
        host.emitReadyOnSpawn = true;
        final booter = host.booter();
        await booter.start();

        final credentials = await readHostOpencodeDescriptor(
          statePath: host.descriptorPath,
        );
        // The descriptor's url/password round-trip into connectable
        // credentials (the url is where the service was reported listening,
        // in its loopback connect form).
        expect(credentials.url, isNotEmpty);
        expect(credentials.password, isNotEmpty);
      },
    );
  });

  group('real end-to-end (the host opencode binary)', () {
    // Boots the actual `opencode serve` in an isolated home and proves the
    // full case-4 loop: spawn → descriptor + marker → the service answers →
    // the bridge's client reads the descriptor → stop tears it all down.
    // Skips when the host has no opencode CLI (CI may not ship one).
    // The isolation is the host's own home fact — `HOME` on a POSIX host,
    // `USERPROFILE` on a Windows host (issue #596's Windows leg: the group
    // used to be POSIX-only, so the case-4 loop had no real Windows proof;
    // the spawnable-candidate resolution is what makes it run there now).
    // The chmod 755 PATH-scan setup of the CLI-resolution group stays the
    // POSIX-internal test it is.

    test('spawns the real service, writes a readable descriptor, and '
        'stops it cleanly', () async {
      final binary = await findHostOpencode();
      if (binary == null) {
        markTestSkipped('no opencode CLI on the host PATH');
        return;
      }
      final isolatedHome = await Directory.systemTemp.createTemp(
        'opencode-e2e-home',
      );
      final stateDir = await Directory.systemTemp.createTemp(
        'opencode-e2e-state',
      );
      final marker = File('${stateDir.path}/opencodebridge-child.json');
      final descriptor = File('${stateDir.path}/service.json');
      // The host's own process seams (issue #596's Windows leg): the running
      // host's adapter answers liveness, termination, the port-holder
      // resolution and the identity check — the Linux host reads `/proc` and
      // signals exactly as the historical [hostPidAlive]/[hostKillPid] did,
      // the Windows host reads `tasklist`/`Get-NetTCPConnection` and
      // force-terminates (no signals there).
      final hostAdapter = hostPlatformAdapter();
      try {
        const portBase = 43777;
        final booter = OpencodeServiceBooter(
          cli: () async => binary,
          spawner: (List<String> argv) async {
            // An isolated home: opencode's own state is thrown away, and the
            // no-`--service` form writes no descriptor (issue #83) — the
            // booter is the one that writes it. The home variable is the
            // host's own: `HOME` on a POSIX host, `USERPROFILE` on a Windows
            // host (opencode's state dir hangs off it there, the same
            // `.local/state/opencode` shape).
            final process = await Process.start(
              argv.first,
              argv.sublist(1),
              environment: isolatedHomeEnvironment(isolatedHome.path),
            );
            return ioProcessAdapter(process);
          },
          // The real host seams: free-port check, liveness, termination, the
          // port holder + identity, and the authenticated `GET /api/session`
          // probe.
          isPortFree: hostPortFree,
          pidAlive: hostAdapter.isPidAlive,
          kill: (int pid, ProcessSignal signal) =>
              signal == ProcessSignal.sigkill
              ? hostAdapter.forceKillPid(pid)
              : hostAdapter.terminatePid(pid),
          portHolder: hostAdapter.resolvePortHolder,
          processIsOpencode: (int pid) =>
              hostAdapter.processHasIdentity(pid, HostProcessIdentity.opencode),
          serviceProbe: probeOpencodeService,
          startTimeout: const Duration(seconds: 60),
          killGrace: const Duration(seconds: 10),
          portBase: portBase,
          marker: marker,
          descriptor: descriptor,
        );

        final result = await booter.start();
        expect(result.succeeded, isTrue, reason: result.error);
        expect(result.owned, isTrue);
        expect(result.url, 'http://127.0.0.1:$portBase');
        expect(result.password, isNotEmpty);

        // The descriptor and marker are written …
        expect(descriptor.existsSync(), isTrue);
        expect(marker.existsSync(), isTrue);
        // … and the bridge's client reads them back.
        final service = await OpencodeHttpService.fromHost(
          statePath: descriptor.path,
        );
        // … and the service answers an authenticated request (a fresh
        // isolated host has no sessions, but the list endpoint answers).
        final sessions = await service.listSessions();
        expect(sessions, isEmpty);

        // Stop: SIGTERM the real child, then tear down the app's files.
        await booter.stop();
        expect(marker.existsSync(), isFalse);
        expect(descriptor.existsSync(), isFalse);
      } finally {
        for (final tmp in [isolatedHome, stateDir]) {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        }
      }
    });
  });

  group('the adapter-routed boot (issue #540, spec #536)', () {
    // The marker/descriptor files resolve through the host-platform
    // adapter's home (issue #537's seam): the Windows-shaped home (a
    // profile path) drives the same resolution as `$HOME` — no hardcoded
    // env, no POSIX-only skip. The isolated home lives in a temp dir (a
    // real dir the fake home names under it), so the write paths round-trip
    // on every host; the Windows CI job proves the real side.
    test(
      'the marker and descriptor resolve under the injected adapter home',
      () {
        final adapter = FakeHostPlatformAdapter(home: '/home/adapter-tester');

        final marker = OpencodeServiceBooter.markerFile(adapter);
        final descriptor = OpencodeServiceBooter.descriptorFile(adapter);

        // The files resolve under the adapter's home, not the host `$HOME`
        // (issue #540: the home is the adapter-owned host fact).
        expect(
          marker.path,
          '/home/adapter-tester/.local/state/opencode/'
          'opencodebridge-child.json',
        );
        expect(
          descriptor.path,
          '/home/adapter-tester/.local/state/opencode/service.json',
        );
        expect(marker.path, startsWith(adapter.homeDirectory));
        expect(descriptor.path, startsWith(adapter.homeDirectory));
      },
    );
  });

  group('CLI resolution', () {
    test('OPENCODE_CLI wins', () async {
      final resolved = await resolveHostOpencodeCli(
        environment: {'OPENCODE_CLI': '/custom/opencode'},
        appManaged: () async => throw StateError('must not be reached'),
      );
      expect(resolved, '/custom/opencode');
    });

    test('else opencode on the PATH', () async {
      // The PATH scan is the POSIX exec-bit scan and the fixture is an
      // `sh` script chmod-755'd (issue #539's skip family).
      if (skipOnNonPosixHost()) return;
      final bin = await Directory.systemTemp.createTemp('cli-path');
      try {
        final opencode = File('${bin.path}/opencode');
        await opencode.writeAsString('#!/bin/sh\n');
        // The PATH scan requires an exec bit.
        await Process.run('chmod', ['755', opencode.path]);
        final resolved = await resolveHostOpencodeCli(
          environment: {'PATH': bin.path},
          appManaged: () async => throw StateError('must not be reached'),
        );
        expect(resolved, opencode.path);
      } finally {
        bin.deleteSync(recursive: true);
      }
    });

    test('the npm-shaped fixture PATH — the unspawnable shim first, the '
        'exec-bit binary after — resolves the exec-bit candidate and runs '
        'it (issue #592, the Linux leg)', () async {
      // The Linux counterpart of the Windows adapter's fixture test (the
      // same npm install shape, the same spawn proof). The Linux adapter's
      // findOnPath reads the process PATH (no injection seam, unlike the
      // Windows adapter's `path:`), so the fixture rides the family's
      // direct-scan seam — the same exec-bit scan (`:`-split, mode & 0x49)
      // the adapter implements (issue #539's skip family).
      if (skipOnNonPosixHost()) return;
      final shimDir = await Directory.systemTemp.createTemp('ocb592-shim');
      final binDir = await Directory.systemTemp.createTemp('ocb592-bin');
      try {
        // The npm shape on a POSIX host: an extension-less shim first with
        // no exec bit (unspawnable — the Linux face of the Windows shim
        // CreateProcess refuses), then the real binary with the exec bit.
        await File('${shimDir.path}/opencode')
            .writeAsString('#!/bin/sh\nexit 0\n');
        final binary = File('${binDir.path}/opencode');
        await binary.writeAsString(
          '#!/bin/sh\necho opencode vfixture\nexit 0\n',
        );
        await Process.run('chmod', ['755', binary.path]);
        final resolved = await resolveHostOpencodeCli(
          environment: {'PATH': '${shimDir.path}:${binDir.path}'},
          appManaged: () async => throw StateError('must not be reached'),
        );
        // The scan skips the unspawnable shim and resolves the exec-bit
        // binary — the candidate the case-4 boot spawns.
        expect(resolved, binary.path);
        // The resolved candidate is the one Process.run can run (the
        // AC's spawn proof, the Linux leg of the Windows fixture test).
        final result = await Process.run(resolved!, const <String>[]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        expect(result.stdout.toString(), contains('opencode vfixture'));
      } finally {
        shimDir.deleteSync(recursive: true);
        binDir.deleteSync(recursive: true);
      }
    });

    test('else the app-managed pinned install', () async {
      final dir2 = await Directory.systemTemp.createTemp('cli-managed');
      try {
        final binary = File('${dir2.path}/opencode');
        await binary.writeAsString('the app-managed binary');
        final resolved = await resolveHostOpencodeCli(
          environment: {'PATH': '/nonexistent-path-for-test'},
          appManaged: () async => binary,
        );
        expect(resolved, binary.path);
      } finally {
        dir2.deleteSync(recursive: true);
      }
    });

    test('none available → null', () async {
      final resolved = await resolveHostOpencodeCli(
        environment: {'PATH': '/nonexistent-path-for-test'},
        appManaged: () async => throw OpencodeBinaryError('no network'),
      );
      expect(resolved, isNull);
    });

    // The Windows fallback chain (issue #542, spec #536): the same
    // precedence, Windows-shaped — `OPENCODE_CLI` first, then the Windows
    // PATH lookup (`opencode.exe`, `;`-separated, no executable bit), then
    // the app-managed Windows install. Driven on Linux with `windows: true`.
    group('on Windows (issue #542)', () {
      test('OPENCODE_CLI wins', () async {
        final resolved = await resolveHostOpencodeCli(
          environment: {'OPENCODE_CLI': r'C:\custom\opencode.exe'},
          windows: true,
          appManaged: () async => throw StateError('must not be reached'),
        );
        expect(resolved, r'C:\custom\opencode.exe');
      });

      test('else opencode.exe on the Windows PATH', () async {
        final bin = await Directory.systemTemp.createTemp('cli-win-path');
        try {
          final opencode = File('${bin.path}/opencode.exe');
          await opencode.writeAsString('the windows binary');
          // No chmod: Windows executables carry no executable bit — the
          // file existing is the hit.
          final resolved = await resolveHostOpencodeCli(
            environment: {'PATH': bin.path},
            windows: true,
            appManaged: () async => throw StateError('must not be reached'),
          );
          expect(resolved, opencode.path);
        } finally {
          bin.deleteSync(recursive: true);
        }
      });

      test('the Linux-shaped scan does not find the .exe', () async {
        // The Windows PATH separator is `;`, the candidate is `opencode.exe`
        // — a Linux-shaped scan (bare name, `:` separator) must not hit it,
        // so the resolution falls through to the app-managed install.
        final bin = await Directory.systemTemp.createTemp('cli-win-sep');
        try {
          final opencode = File('${bin.path}/opencode.exe');
          await opencode.writeAsString('the windows binary');
          final managed = File('${bin.path}/managed.exe');
          await managed.writeAsString('the app-managed windows binary');
          final resolved = await resolveHostOpencodeCli(
            environment: {'PATH': bin.path},
            windows: true,
            appManaged: () async => managed,
          );
          // The Windows scan hits opencode.exe, not the app-managed stub.
          expect(resolved, opencode.path);
        } finally {
          bin.deleteSync(recursive: true);
        }
      });

      test('else the app-managed Windows install', () async {
        final dir2 = await Directory.systemTemp.createTemp('cli-win-managed');
        try {
          final binary = File('${dir2.path}/opencode.exe');
          await binary.writeAsString('the app-managed windows binary');
          final resolved = await resolveHostOpencodeCli(
            environment: {'PATH': r'C:\Windows\nonexistent'},
            windows: true,
            appManaged: () async => binary,
          );
          expect(resolved, binary.path);
        } finally {
          dir2.deleteSync(recursive: true);
        }
      });
    });
  });

  group('the Windows-shaped adapter (issue #543)', () {
    // The booter's logic is platform-agnostic; the host facts come from the
    // adapter. These tests drive a booter wired through a
    // [FakeHostPlatformAdapter] — Windows-shaped behavior on Linux — and
    // assert the lifecycle call order the adapter records: terminate
    // first, force only past the grace, identity-gated port stop.
    late FakeHostPlatformAdapter adapter;
    late Directory winDir;

    setUp(() async {
      adapter = FakeHostPlatformAdapter();
      winDir = await Directory.systemTemp.createTemp('opencodebridge-boot-win');
    });

    tearDown(() async {
      if (winDir.existsSync()) winDir.deleteSync(recursive: true);
    });

    Future<OpencodeChild> winSpawn(List<String> argv) async {
      final child = FakeOpencodeChild();
      child.emitListening('http://127.0.0.1:4096');
      child.emitPassword('pw');
      return child;
    }

    /// The booter wired through the adapter (the composition root's
    /// `defaultOpencodeBooter` mapping): the lifecycle, liveness,
    /// port-holder, and identity seams all come from [adapter].
    OpencodeServiceBooter winBooter({
      Duration killGrace = const Duration(milliseconds: 50),
      void Function(List<String> argv)? onSpawn,
      bool Function(int pid)? identity,
      Future<OpencodeChild> Function(List<String> argv)? spawner,
    }) {
      return OpencodeServiceBooter(
        host: adapter,
        cli: () async => r'C:\tools\opencode.exe',
        spawner: (List<String> argv) async {
          onSpawn?.call(argv);
          return (spawner ?? winSpawn)(argv);
        },
        isPortFree: (int port) async => true,
        serviceProbe: (Uri url, String password) async => true,
        startTimeout: const Duration(seconds: 5),
        killGrace: killGrace,
        marker: File('${winDir.path}/opencodebridge-child.json'),
        descriptor: File('${winDir.path}/service.json'),
      );
    }

    test('the booter resolves its host facts through the adapter', () async {
      // The adapter's home drives the marker/descriptor paths, and the
      // adapter's port-holder/identity answer the case-2 stop: the booter
      // never reaches past the contract.
      adapter.portHolders[4100] = const PortHolder(
        pid: 777,
        isCloudflared: false,
      );
      adapter.identities[777] = HostProcessIdentity.opencode;
      adapter.alive[777] = true;
      // The holder dies on the graceful step: the grace loop sees it go.
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 10)).then((_) {
          adapter.alive.remove(777);
        }),
      );
      await File('${winDir.path}/opencodebridge-child.json')
          .writeAsString('{"url":"http://127.0.0.1:4100","password":"old"}');
      final booter = winBooter();

      final result = await booter.start();

      // Case 2 (attach): the marker's service answers (the probe is faked
      // true), so the boot attaches and owns it — no spawn.
      expect(result.owned, isTrue);
      expect(result.url, 'http://127.0.0.1:4100');

      await booter.stop();

      // The stop resolved the pid from the port through the adapter and
      // stopped it: terminate first (the grace loop saw it die).
      expect(adapter.lifecycleCalls, [
        const HostLifecycleCall(777, LifecycleStep.terminate),
      ]);
    });

    test(
      'the case-2 stop escalates through the adapter past the grace',
      () async {
        adapter.portHolders[4100] = const PortHolder(
          pid: 777,
          isCloudflared: false,
        );
        adapter.identities[777] = HostProcessIdentity.opencode;
        adapter.alive[777] = true; // Never dies: the force step is needed.
        await File('${winDir.path}/opencodebridge-child.json')
            .writeAsString('{"url":"http://127.0.0.1:4100","password":"old"}');
        final booter = winBooter();

        await booter.start();
        await booter.stop();

        expect(adapter.lifecycleCalls, [
          const HostLifecycleCall(777, LifecycleStep.terminate),
          const HostLifecycleCall(777, LifecycleStep.force),
        ], reason: 'terminate first, force past the grace');
      },
    );

    test('a foreign port holder is never signalled (identity check)', () async {
      adapter.portHolders[4100] = const PortHolder(
        pid: 777,
        isCloudflared: false,
      );
      // The pid is NOT opencode: the port was re-assigned since the
      // attach — the stop refuses to signal it.
      adapter.identities[777] = HostProcessIdentity.other;
      await File('${winDir.path}/opencodebridge-child.json')
          .writeAsString('{"url":"http://127.0.0.1:4100","password":"old"}');
      final booter = winBooter();

      await booter.start();
      await booter.stop();

      expect(
        adapter.lifecycleCalls,
        isEmpty,
        reason: 'the foreign holder of the port is never signalled',
      );
    });

    test('the spawned child stop escalates through the adapter', () async {
      // A child that ignores the graceful kill(): the booter's stop
      // escalates through the adapter's force step (the boot-time spawn
      // path, case 4).
      final child = FakeOpencodeChild(diesOnKill: false);
      var spawned = 0;
      final booter = winBooter(
        spawner: (List<String> argv) async {
          spawned++;
          child.emitListening('http://127.0.0.1:4096');
          child.emitPassword('pw');
          return child;
        },
      );

      await booter.start();
      expect(spawned, 1);
      await booter.stop();

      expect(
        child.kills,
        contains(ProcessSignal.sigterm),
        reason: 'the child handle takes the graceful kill()',
      );
      expect(adapter.lifecycleCalls, [
        HostLifecycleCall(child.pid, LifecycleStep.force),
      ], reason: 'the escalation past the grace goes through the adapter');
    });
  });
}
