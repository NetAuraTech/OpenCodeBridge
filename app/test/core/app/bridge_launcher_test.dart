import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_contract.dart';
import 'package:opencodebridge/core/app/bridge_launcher.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';

import '../../support/posix_skip.dart';

/// The launcher's fake child: a controllable stdout, a completable exit, and
/// a kill that terminates it (unless the test wants the grace escalation).
class _FakeChild implements BridgeChild {
  _FakeChild(this._pid, {this.diesOnKill = true});

  final int _pid;

  /// Whether `kill()` (the SIGTERM of the lifecycle) terminates the child.
  final bool diesOnKill;

  /// How many times the child was signalled with the SIGTERM of [kill].
  var kills = 0;

  final _stdout = StreamController<List<int>>();
  final _exit = Completer<int>();

  @override
  int get pid => _pid;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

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

  /// Ends the child with [code] (an early exit, or the clean stop's end).
  void die([int code = 0]) {
    if (!_exit.isCompleted) _exit.complete(code);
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
