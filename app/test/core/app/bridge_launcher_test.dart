import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_contract.dart';
import 'package:opencodebridge/core/app/bridge_launcher.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';

import '../../support/posix_skip.dart';

/// The launcher's fake child: a controllable stdout, a controllable stderr
/// (issue #575), a completable exit, and a kill that terminates it (unless
/// the test wants the grace escalation).
class _FakeChild implements BridgeChild {
  _FakeChild(this._pid, {this.diesOnKill = true});

  final int _pid;

  /// Whether `kill()` (the SIGTERM of the lifecycle) terminates the child.
  final bool diesOnKill;

  /// How many times the child was signalled with the SIGTERM of [kill].
  var kills = 0;

  final _stdout = StreamController<List<int>>();

  /// Whether anything listens on stderr right now (the drain's liveness —
  /// issue #575: a full stderr pipe must never block the child).
  var stderrDraining = false;

  // late: the onListen closure references the instance field above.
  late final _stderr = StreamController<List<int>>(
    onListen: () => stderrDraining = true,
  );
  final _exit = Completer<int>();

  @override
  int get pid => _pid;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  bool kill() {
    kills++;
    if (diesOnKill) die(0);
    return true;
  }

  /// Emits one stdout line, as the child's logs and ready line do: the real
  /// child prints with `print`, so the line carries its trailing newline
  /// (a `LineSplitter` holds unterminated content until stdout closes).
  void emit(String line) => _stdout.add(utf8.encode('$line\n'));

  /// Emits one stderr line, as the child's start-failure diagnostics and
  /// crash trace do (issue #575).
  void emitError(String line) => _stderr.add(utf8.encode('$line\n'));

  /// Ends the child with [code] (an early exit, or the clean stop's end).
  /// The child's stderr ends with it: a dead process holds no pipes open,
  /// and the launcher's stderr drain relies on that to settle the failure
  /// tail (issue #575).
  void die([int code = 0]) {
    if (!_exit.isCompleted) _exit.complete(code);
    if (!_stderr.isClosed) _stderr.close();
  }
}

void main() {
  group('ProcessBridgeLauncher (issue #512)', () {
    final health = Uri.parse('http://127.0.0.1:48201/api/health');

    test('start returns the health URI the child announces', () async {
      final child = _FakeChild(4242);
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        readyTimeout: const Duration(seconds: 5),
      );

      final started = launcher.start();
      child.emit(bridgeReadyLine(health));

      expect(await started, health);
      await launcher.stop();
    });

    test('start fails when the child exits before its ready line', () async {
      final child = _FakeChild(4243);
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        readyTimeout: const Duration(seconds: 5),
      );

      final started = launcher.start();
      child.die(1);

      await expectLater(
        started,
        throwsA(
          isA<BridgeLaunchFailed>().having(
            (e) => e.message,
            'message',
            contains('exited'),
          ),
        ),
      );
      // The failed start left nothing running: stop is a clean no-op.
      await launcher.stop();
    });

    test(
      'start fails and escalates to SIGKILL when the child ignores SIGTERM',
      () async {
        final child = _FakeChild(4244, diesOnKill: false);
        final escalated = <ProcessSignal>[];
        final launcher = ProcessBridgeLauncher(
          command: ['bridge-child'],
          spawner: (argv) async => child,
          killer: (pid, signal) async => escalated.add(signal),
          readyTimeout: const Duration(milliseconds: 200),
          killGrace: const Duration(milliseconds: 100),
        );

        await expectLater(launcher.start(), throwsA(isA<BridgeLaunchFailed>()));
        // The failure path terminated the child: SIGTERM first, then — when the
        // child ignored it past the grace — SIGKILL through the pid killer.
        expect(child.kills, 1);
        expect(escalated, [ProcessSignal.sigkill]);
      },
    );

    test('stop signals the running child and is a no-op otherwise', () async {
      final child = _FakeChild(4245);
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
      );

      // Nothing running yet: stop must not throw and must not signal.
      await launcher.stop();
      expect(child.kills, 0);

      final started = launcher.start();
      child.emit(bridgeReadyLine(health));
      await started;

      await launcher.stop();
      expect(child.kills, 1);

      // Stopped: a second stop is a no-op (the child is gone, state cleared).
      await launcher.stop();
      expect(child.kills, 1);
    });

    test(
      'start is idempotent: repeated and concurrent starts spawn once',
      () async {
        var spawns = 0;
        final child = _FakeChild(4246);
        final launcher = ProcessBridgeLauncher(
          command: ['bridge-child'],
          spawner: (argv) async {
            spawns++;
            return child;
          },
        );

        // Two starts in flight before the ready line: one spawn, one URI.
        final first = launcher.start();
        final second = launcher.start();
        child.emit(bridgeReadyLine(health));
        expect(await first, health);
        expect(await second, health);

        // A start after ready: the cached URI, no second spawn.
        expect(await launcher.start(), health);
        expect(spawns, 1);
        await launcher.stop();
      },
    );

    test('a start after the child dies on its own spawns a fresh child '
        '(issue #513 relaunch)', () async {
      final first = _FakeChild(4247);
      final second = _FakeChild(4248);
      final relaunch = Uri.parse('http://127.0.0.1:48202/api/health');
      var spawns = 0;
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => ++spawns == 1 ? first : second,
      );

      final started = launcher.start();
      first.emit(bridgeReadyLine(health));
      expect(await started, health);

      // The child dies on its own (a crash, a kill from outside): the
      // launcher observes the exit and drops the cached URI — the app
      // detects the death via the connection monitor and never calls stop.
      first.die(1);
      // Let the exit observation settle (a microtask after the completer).
      await Future<void>.delayed(Duration.zero);

      // The relaunch path: start() again must spawn a fresh child, not
      // return the dead child's cached URI.
      final relaunched = launcher.start();
      second.emit(bridgeReadyLine(relaunch));
      expect(await relaunched, relaunch);
      expect(spawns, 2);
      await launcher.stop();
      expect(second.kills, 1);
    });
  });

  group('ProcessBridgeLauncher stderr capture (issue #575)', () {
    final health = Uri.parse('http://127.0.0.1:48203/api/health');

    /// A throwaway dir for the injected app-owned stderr log, reaped with
    /// the test.
    Directory stderrLogDir(String tag) {
      final dir = Directory.systemTemp.createTempSync('ocb575-$tag');
      addTearDown(() => dir.deleteSync(recursive: true));
      return dir;
    }

    test('a failed start surfaces the child\'s stderr diagnostics, not just '
        'the exit code', () async {
      final child = _FakeChild(4250);
      final logDir = stderrLogDir('fail');
      final logPath =
          '${logDir.path}${Platform.pathSeparator}bridge-child-stderr.log';
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        stderrLogPath: logPath,
      );

      final started = launcher.start();
      child.emitError('FATAL: the bridge port 48201 is already held');
      child.emitError('opencodeboot: giving up');
      child.die(1);

      Object? caught;
      try {
        await started;
      } on BridgeLaunchFailed catch (e) {
        caught = e;
      }
      expect(caught, isA<BridgeLaunchFailed>());
      final message = (caught! as BridgeLaunchFailed).message;
      expect(message, contains('exited (code 1)'));
      expect(message, contains('the bridge port 48201 is already held'));
      expect(message, contains('opencodeboot: giving up'));
      // The same diagnostics also landed in the app-owned log: the
      // failed run leaves a trace too.
      final log = File(logPath);
      expect(log.readAsStringSync(), contains('already held'));
      expect(log.readAsStringSync(), contains('giving up'));

      // The failed start left nothing running: stop is a clean no-op.
      await launcher.stop();
    });

    test('the ready timeout carries the stderr tail too', () async {
      final child = _FakeChild(4251);
      final logDir = stderrLogDir('timeout');
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        readyTimeout: const Duration(milliseconds: 150),
        stderrLogPath:
            '${logDir.path}${Platform.pathSeparator}bridge-child-stderr.log',
      );

      final started = launcher.start();
      child.emitError('binding 48201: address already in use');

      await expectLater(
        started,
        throwsA(
          isA<BridgeLaunchFailed>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('did not become ready'),
              contains('address already in use'),
            ),
          ),
        ),
      );
      await launcher.stop();
    });

    test('the child\'s post-ready stderr lands in the app-owned log (the '
        'crash trace)', () async {
      final child = _FakeChild(4252);
      // The relaunch spawns a fresh child (a single-subscription stream
      // is listened to once — the same pattern as the #513 relaunch
      // test above).
      final replacement = _FakeChild(4253);
      final logDir = stderrLogDir('crash');
      final logPath =
          '${logDir.path}${Platform.pathSeparator}bridge-child-stderr.log';
      var spawns = 0;
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          spawns++;
          return spawns == 1 ? child : replacement;
        },
        stderrLogPath: logPath,
      );

      final started = launcher.start();
      child.emit(bridgeReadyLine(health));
      expect(await started, health);
      expect(spawns, 1);

      // The child crashes after its ready line: the trace goes to stderr
      // and then it exits (a crash, or a kill from outside).
      child.emitError('Unhandled exception: SocketException ...');
      child.emitError('  #0 BridgeServer.start');
      child.die(70);

      // The drain settles once the child's streams close on exit; the
      // log then carries the trace.
      final log = File(logPath);
      await _waitUntil(
        () =>
            log.existsSync() &&
            log.readAsStringSync().contains('#0 BridgeServer.start'),
      );
      expect(log.readAsStringSync(), contains('Unhandled exception'));

      // The death observation is unchanged (issue #513): the cached URI
      // is dropped, so the relaunch spawns a fresh child instead of
      // returning the dead one's URI.
      await Future<void>.delayed(Duration.zero);
      final relaunched = launcher.start();
      replacement.emit(bridgeReadyLine(health));
      expect(await relaunched, health);
      expect(spawns, 2);
      await launcher.stop();
    });

    test('both child streams are drained from the spawn — a stderr-heavy '
        'child never stalls', () async {
      final child = _FakeChild(4260);
      final logDir = stderrLogDir('drain');
      final logPath =
          '${logDir.path}${Platform.pathSeparator}bridge-child-stderr.log';
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        stderrLogPath: logPath,
      );

      final started = launcher.start();
      // The drain subscription is live before the ready line arrives: a
      // full stderr pipe can never block the child (issue #575).
      await Future<void>.delayed(Duration.zero);
      expect(
        child.stderrDraining,
        isTrue,
        reason: 'the stderr drain is live from the spawn on',
      );

      // A stderr-heavy child: more than a pipe buffer of lines before
      // the ready line — the drain keeps up and the start still succeeds.
      for (var i = 0; i < 1000; i++) {
        child.emitError('boot noise $i');
      }
      child.emit(bridgeReadyLine(health));
      expect(await started, health);

      // The child ends: the drain finishes the backlog and the log
      // carries all of it.
      child.die(0);
      final log = File(logPath);
      await _waitUntil(() {
        if (!log.existsSync()) return false;
        return log.readAsStringSync().contains(RegExp(r'boot noise 999\s*$'));
      });
      expect(
        log.readAsStringSync().split('\n').where((l) => l.isNotEmpty).length,
        1000,
        reason: 'every stderr line was logged, none dropped',
      );

      await launcher.stop();
    });
  });

  group('ProcessBridgeLauncher bounded auto-respawn (issue #834)', () {
    final health = Uri.parse('http://127.0.0.1:48301/api/health');

    List<BridgeRespawnEvent> listenEvents(ProcessBridgeLauncher launcher) {
      final events = <BridgeRespawnEvent>[];
      final sub = launcher.respawnEvents.listen(events.add);
      addTearDown(sub.cancel);
      return events;
    }

    test(
      'auto-respawns an unexpected death and emits visible attempt events',
      () async {
        final first = _FakeChild(4301);
        final second = _FakeChild(4302);
        var spawns = 0;
        final launcher = ProcessBridgeLauncher(
          command: ['bridge-child'],
          spawner: (argv) async => ++spawns == 1 ? first : second,
          respawnDelay: const Duration(milliseconds: 5),
        );
        final events = listenEvents(launcher);

        final started = launcher.start();
        first.emit(bridgeReadyLine(health));
        expect(await started, health);

        first.die(1);
        await _waitUntil(() => spawns == 2);
        expect(events, hasLength(1));
        expect(events.single.kind, BridgeRespawnEventKind.attempting);
        expect(events.single.attempt, 1);
        expect(events.single.maxAttempts, 3);

        second.emit(bridgeReadyLine(health));
        await _waitUntil(() => events.length >= 2);
        expect(events[1].kind, BridgeRespawnEventKind.restarted);
        expect(events[1].attempt, 1);
        expect(events[1].healthUri, health);
        expect(
          await launcher.start(),
          health,
          reason: 'the fresh URI is cached',
        );
        expect(spawns, 2);
        await launcher.stop();
      },
    );

    test('caps at 3 failed attempts, emits exhausted with the stderr tail, and '
        'never spawns a fourth child', () async {
      final first = _FakeChild(4310);
      final spawned = <_FakeChild>[];
      var spawns = 0;
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          spawns++;
          if (spawns == 1) return first;
          final child = _FakeChild(4310 + spawns);
          spawned.add(child);
          return child;
        },
        respawnDelay: const Duration(milliseconds: 5),
        readyTimeout: const Duration(seconds: 5),
      );
      final events = listenEvents(launcher);

      final started = launcher.start();
      first.emit(bridgeReadyLine(health));
      expect(await started, health);
      first.die(1);

      for (var attempt = 0; attempt < 3; attempt++) {
        await _waitUntil(() => spawned.length >= attempt + 1);
        spawned[attempt].emitError('fatal attempt ${attempt + 1}');
        spawned[attempt].die(2);
      }

      await _waitUntil(
        () => events.any((e) => e.kind == BridgeRespawnEventKind.exhausted),
      );
      expect(spawns, 4, reason: 'the initial child + 3 attempts, no fourth');
      expect(
        events
            .where((e) => e.kind == BridgeRespawnEventKind.attempting)
            .map((e) => e.attempt)
            .toList(),
        [1, 2, 3],
      );
      final exhausted = events.last;
      expect(exhausted.kind, BridgeRespawnEventKind.exhausted);
      expect(exhausted.attempt, 3);
      expect(exhausted.error, isA<BridgeLaunchFailed>());
      expect(exhausted.error!.message, contains('fatal attempt 3'));

      // No fourth attempt after the delay.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(spawns, 4);
      expect(
        events.where((e) => e.kind == BridgeRespawnEventKind.exhausted),
        hasLength(1),
      );
      await launcher.stop();
    });

    test('resets the counter after the healthy-uptime window', () async {
      final children = <_FakeChild>[];
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          final child = _FakeChild(4320 + children.length);
          children.add(child);
          return child;
        },
        respawnDelay: const Duration(milliseconds: 5),
        healthyResetWindow: const Duration(milliseconds: 60),
      );
      final events = listenEvents(launcher);

      final started = launcher.start();
      children[0].emit(bridgeReadyLine(health));
      expect(await started, health);

      children[0].die(1);
      await _waitUntil(() => children.length >= 2);
      children[1].emit(bridgeReadyLine(health));
      await _waitUntil(
        () => events.any(
          (e) => e.kind == BridgeRespawnEventKind.restarted && e.attempt == 1,
        ),
      );

      // Stay healthy past the reset window: the next death starts at
      // attempt 1 again.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      children[1].die(1);
      await _waitUntil(() => children.length >= 3);
      children[2].emit(bridgeReadyLine(health));
      await _waitUntil(
        () =>
            events
                .where((e) => e.kind == BridgeRespawnEventKind.restarted)
                .length >=
            2,
      );
      final restarts = events
          .where((e) => e.kind == BridgeRespawnEventKind.restarted)
          .map((e) => e.attempt)
          .toList();
      expect(restarts, [1, 1]);
      await launcher.stop();
    });

    test('a manual start after exhaustion resets the counter', () async {
      final children = <_FakeChild>[];
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          final child = _FakeChild(4330 + children.length);
          children.add(child);
          return child;
        },
        respawnDelay: const Duration(milliseconds: 5),
        maxRespawnAttempts: 1,
      );
      final events = listenEvents(launcher);

      final started = launcher.start();
      children[0].emit(bridgeReadyLine(health));
      expect(await started, health);
      children[0].die(1);

      await _waitUntil(() => children.length >= 2);
      children[1].emitError('attempt 1 failed');
      children[1].die(1);
      await _waitUntil(
        () => events.any((e) => e.kind == BridgeRespawnEventKind.exhausted),
      );
      expect(
        events
            .where((e) => e.kind == BridgeRespawnEventKind.exhausted)
            .single
            .attempt,
        1,
      );

      // The manual relaunch resets the counter: the next death gets a full
      // attempt budget again (attempt 1, not immediate exhaustion).
      final manual = launcher.start();
      await _waitUntil(() => children.length >= 3);
      children[2].emit(bridgeReadyLine(health));
      expect(await manual, health);
      children[2].die(1);
      await _waitUntil(
        () =>
            events
                .where((e) => e.kind == BridgeRespawnEventKind.attempting)
                .length >=
            2,
      );
      expect(
        events
            .where((e) => e.kind == BridgeRespawnEventKind.attempting)
            .last
            .attempt,
        1,
      );
      await _waitUntil(() => children.length >= 4);
      children[3].emit(bridgeReadyLine(health));
      await _waitUntil(
        () => events.any((e) => e.kind == BridgeRespawnEventKind.restarted),
      );
      await launcher.stop();
    });

    test('never respawns on stop() and cancels a pending respawn', () async {
      final first = _FakeChild(4340);
      var spawns = 0;
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          spawns++;
          return first;
        },
        respawnDelay: const Duration(milliseconds: 20),
      );
      final events = listenEvents(launcher);

      final started = launcher.start();
      first.emit(bridgeReadyLine(health));
      expect(await started, health);
      await launcher.stop();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(spawns, 1);
      expect(events, isEmpty);

      // A pending auto-respawn is cancelled by stop() too.
      final pendingChild = _FakeChild(4341);
      var pendingSpawns = 0;
      final pendingLauncher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          pendingSpawns++;
          return pendingChild;
        },
        respawnDelay: const Duration(milliseconds: 120),
      );
      final pendingEvents = listenEvents(pendingLauncher);
      final pendingStarted = pendingLauncher.start();
      pendingChild.emit(bridgeReadyLine(health));
      expect(await pendingStarted, health);
      pendingChild.die(1);
      await Future<void>.delayed(Duration.zero);
      await pendingLauncher.stop();
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(pendingSpawns, 1);
      expect(
        pendingEvents.where((e) => e.kind == BridgeRespawnEventKind.restarted),
        isEmpty,
      );
    });

    test('never respawns on a failed first start', () async {
      final child = _FakeChild(4350);
      var spawns = 0;
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async {
          spawns++;
          return child;
        },
        respawnDelay: const Duration(milliseconds: 5),
      );
      final events = listenEvents(launcher);

      final started = launcher.start();
      child.emitError('the bridge port is already held');
      child.die(1);
      await expectLater(started, throwsA(isA<BridgeLaunchFailed>()));

      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(spawns, 1);
      expect(events, isEmpty);
      await launcher.stop();
    });
  });

  group('resolveBridgeChildCommand (issue #512)', () {
    test('the environment override wins, split on whitespace', () {
      final command = resolveBridgeChildCommand(
        environment: const {
          'OPENCODEBRIDGE_BRIDGE_COMMAND': 'dart run bin/bridge_main.dart',
        },
        executablePath: '/opt/app/opencodebridge',
      );
      expect(command, ['dart', 'run', 'bin/bridge_main.dart']);
    });

    test(
      'a blank override falls through to the binary next to the executable',
      () {
        // The fallthrough names the POSIX binary (`opencodebridge-bridge`,
        // no suffix) and the fixture is an `sh` script — the POSIX shape
        // of the resolution (issue #539's skip family; the Windows
        // `.exe` shape has its own test below).
        if (skipOnNonPosixHost()) return;
        final dir = Directory.systemTemp.createTempSync('ocb512');
        addTearDown(() => dir.deleteSync(recursive: true));
        final binary = File(
          '${dir.path}${Platform.pathSeparator}opencodebridge-bridge',
        );
        binary.writeAsStringSync('#!/bin/sh\n');
        final command = resolveBridgeChildCommand(
          environment: const {'OPENCODEBRIDGE_BRIDGE_COMMAND': '   '},
          executablePath: '${dir.path}${Platform.pathSeparator}opencodebridge',
        );
        expect(command, [binary.path]);
      },
    );

    test('a missing binary fails with BridgeLaunchFailed', () {
      expect(
        () => resolveBridgeChildCommand(
          environment: const {},
          executablePath: '/nonexistent-opencodebridge-dir/app',
        ),
        throwsA(isA<BridgeLaunchFailed>()),
      );
    });

    test('on Windows the binary carries the .exe suffix (issue #538)', () {
      final dir = Directory.systemTemp.createTempSync('ocb538');
      addTearDown(() => dir.deleteSync(recursive: true));
      final binary = File(
        '${dir.path}${Platform.pathSeparator}opencodebridge-bridge.exe',
      );
      binary.writeAsStringSync('MZ');
      final command = resolveBridgeChildCommand(
        environment: const {},
        executablePath:
            '${dir.path}${Platform.pathSeparator}opencodebridge.exe',
        isWindows: true,
      );
      expect(command, [binary.path]);
    });

    test('on Windows a missing suffixed binary still fails with '
        'BridgeLaunchFailed', () {
      expect(
        () => resolveBridgeChildCommand(
          environment: const {},
          executablePath: 'C:\\app\\opencodebridge.exe',
          isWindows: true,
        ),
        throwsA(isA<BridgeLaunchFailed>()),
      );
    });
  });

  group('ProcessBridgeLauncher on the Windows-shaped adapter (issue #543)', () {
    // The launcher's lifecycle is the ADR-0002 terminate-then-force; the
    // escalation past the child handle goes through the host-platform
    // adapter (the contract's lifecycle semantics — Windows has no
    // signals). These tests drive the launcher with a
    // [FakeHostPlatformAdapter] and assert the adapter's recorded call
    // order.
    final health = Uri.parse('http://127.0.0.1:48201/api/health');

    test(
      'the pid escalation goes through the adapter, never a raw signal',
      () async {
        final adapter = FakeHostPlatformAdapter();
        final child = _FakeChild(4244, diesOnKill: false);
        final launcher = ProcessBridgeLauncher(
          command: ['bridge-child'],
          spawner: (argv) async => child,
          host: adapter,
          readyTimeout: const Duration(milliseconds: 200),
          killGrace: const Duration(milliseconds: 100),
        );

        await expectLater(launcher.start(), throwsA(isA<BridgeLaunchFailed>()));

        // The child handle took the graceful kill(); the escalation past
        // the grace went through the adapter's force step.
        expect(child.kills, 1);
        expect(adapter.lifecycleCalls, [
          const HostLifecycleCall(4244, LifecycleStep.force),
        ]);
      },
    );

    test('stop escalates through the adapter past the grace', () async {
      final adapter = FakeHostPlatformAdapter();
      final child = _FakeChild(4245, diesOnKill: false);
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        host: adapter,
        killGrace: const Duration(milliseconds: 100),
      );

      final started = launcher.start();
      child.emit(bridgeReadyLine(health));
      await started;

      await launcher.stop();

      expect(child.kills, 1, reason: 'the child handle took the SIGTERM');
      expect(adapter.lifecycleCalls, [
        const HostLifecycleCall(4245, LifecycleStep.force),
      ], reason: 'the escalation went through the adapter');
    });

    test('a well-behaved child is never force-killed', () async {
      final adapter = FakeHostPlatformAdapter();
      final child = _FakeChild(4246);
      final launcher = ProcessBridgeLauncher(
        command: ['bridge-child'],
        spawner: (argv) async => child,
        host: adapter,
      );

      final started = launcher.start();
      child.emit(bridgeReadyLine(health));
      await started;

      await launcher.stop();

      expect(
        adapter.lifecycleCalls,
        isEmpty,
        reason: 'the graceful stop was enough: no force',
      );
    });
  });
}

/// Waits until [condition] holds (the drain settles asynchronously after
/// the child's exit — the log write lands on the stream's last event).
Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
