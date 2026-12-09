/// The bridge child process seam (issue #512, ADR-0013): the app root owns
/// the bridge as an app-owned child process — start it, learn its health URI
/// from its ready line, stop it with the ADR-0002 lifecycle. The seam is
/// injectable (spawner/killer/command), so the app-root tests run against a
/// fake child and the real path is covered by the smoke test.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/bridge/bridge_child_contract.dart';
import 'package:opencodebridge/core/host/host_path_join.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';

/// A spawned bridge child as the launcher sees it: the surface of
/// [Process.start] the lifecycle needs. The real path adapts a [Process];
/// the tests supply a controllable fake.
abstract interface class BridgeChild {
  int get pid;

  Future<int> get exitCode;

  Stream<List<int>> get stdout;

  /// The child's stderr (issue #575): where its start-failure diagnostics
  /// and its crash trace go. The launcher drains it for the child's whole
  /// life — the failure paths read the captured tail, and the log file
  /// keeps the whole trace.
  Stream<List<int>> get stderr;

  /// The SIGTERM of the ADR-0002 lifecycle; the SIGKILL escalation goes
  /// through the launcher's pid-based killer.
  void kill();
}

/// The bridge child could not be launched, or did not become ready (the port
/// is held, the binary is missing, it exited before its ready line). The app
/// root surfaces this on the mode-choice screen: `'Could not start the
/// bridge: $error'`.
class BridgeLaunchFailed implements Exception {
  BridgeLaunchFailed(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'BridgeLaunchFailed: $message'
      : 'BridgeLaunchFailed: $message (cause: $cause)';
}

/// Starts the bridge child for the app root and stops it on quit.
abstract interface class BridgeLauncher {
  /// Starts the child and returns its health URI (the one its ready line
  /// announced). Idempotent: a second call returns the same URI. Throws
  /// [BridgeLaunchFailed] when the child cannot be launched or never becomes
  /// ready.
  Future<Uri> start();

  /// Stops the child with the ADR-0002 lifecycle: SIGTERM, bounded grace,
  /// SIGKILL when it ignores the signal. A no-op when nothing is running.
  Future<void> stop();
}

/// The development escape hatch (repo convention `OPENCODEBRIDGE_*`): the
/// child command argv as one space-separated string, e.g.
/// `dart run bin/bridge_main.dart` — the packaged-binary resolution below
/// needs a release bundle (#514), the override does not.
const String kBridgeCommandEnvOverride = 'OPENCODEBRIDGE_BRIDGE_COMMAND';

/// Resolves the bridge child command: the [kBridgeCommandEnvOverride] when
/// set (split on whitespace), else the standalone bridge binary
/// ([kBridgeChildBinaryName]) next to the app executable, with the Windows
/// executable suffix (`.exe`) when [isWindows] — the compiled child carries
/// the platform suffix there (issue #538; the host-platform adapter's
/// executable resolution absorbs this flag later). Throws
/// [BridgeLaunchFailed] when neither yields a command — the mode-choice
/// screen's `'Could not start the bridge: $error'`.
///
/// [environment], [executablePath], and [isWindows] default to the real ones;
/// the tests inject them (Platform.environment is not mutable).
List<String> resolveBridgeChildCommand({
  Map<String, String>? environment,
  String? executablePath,
  bool? isWindows,
}) {
  final env = environment ?? Platform.environment;
  final override = env[kBridgeCommandEnvOverride]?.trim();
  if (override != null && override.isNotEmpty) {
    return override.split(RegExp(r'\s+'));
  }
  final windows = isWindows ?? Platform.isWindows;
  final exe = executablePath ?? Platform.resolvedExecutable;
  final candidate = File(
    '${File(exe).parent.path}${Platform.pathSeparator}'
    '$kBridgeChildBinaryName${windows ? '.exe' : ''}',
  );
  if (!candidate.existsSync()) {
    throw BridgeLaunchFailed(
      'the bridge child binary was not found next to the app executable '
      '(${candidate.path}); set $kBridgeCommandEnvOverride for development',
    );
  }
  return [candidate.path];
}

/// Spawns the bridge child: the command argv, the spawned process.
typedef BridgeProcessSpawner = Future<BridgeChild> Function(
  List<String> command,
);

/// Signals a process by pid: the ADR-0002 escalation past the child handle.
///
/// The historical shape (a raw signal): kept for the injection seam's
/// compatibility. The launcher's real escalation goes through the
/// host-platform adapter's [HostPlatformAdapter.forceKillPid] (issue
/// #543): Windows has no signals, so the contract's terminate-then-force
/// semantics are the platform-agnostic escalation — the adapter owns the
/// Windows mapping (`Process.killPid` ignores the signal and
/// force-terminates).
typedef BridgeProcessKiller = Future<void> Function(
  int pid,
  ProcessSignal signal,
);

/// The real [BridgeChild]: adapts the [Process] [Process.start] returned to
/// the launcher's surface (a [Process] does not implement [BridgeChild] —
/// Dart's nominal typing — so the adapter is explicit).
class ProcessBridgeChild implements BridgeChild {
  ProcessBridgeChild(this._process);

  final Process _process;

  @override
  int get pid => _process.pid;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  /// The SIGTERM of the ADR-0002 lifecycle (the result is discarded: the
  /// launcher's escalation goes through the pid-based killer).
  @override
  void kill() {
    _process.kill();
  }
}

/// The real spawner: [Process.start] with the command argv (the executable
/// first, the rest as arguments).
Future<BridgeChild> spawnBridgeProcess(List<String> command) async {
  return ProcessBridgeChild(
    await Process.start(command.first, command.sublist(1)),
  );
}

/// The real killer: `Process.killPid`, the launcher's own adapter (the
/// bridge half's `hostKillPid` stays on the bridge side of the boundary).
Future<void> hostKillBridgePid(int pid, ProcessSignal signal) async {
  Process.killPid(pid, signal);
}

/// The default ready bound: the child's own opencode boot can take up to its
/// 20s start timeout, plus the server bind — parity with today's inline
/// server-mode startup block.
const Duration kBridgeReadyTimeout = Duration(seconds: 45);

/// The ADR-0002 grace between SIGTERM and SIGKILL, mirroring the tunnel
/// supervisor's.
const Duration kBridgeKillGrace = Duration(seconds: 5);

/// How many of the child's last stderr lines a start-failure message
/// carries (issue #575): enough to read the reason, bounded so the failure
/// text stays a readable diagnostic instead of a flood.
const int kBridgeStderrTailLines = 8;

/// The app-owned stderr log the bridge child's stderr is teed into
/// (issue #575): where the crash trace goes after the ready line, so a
/// post-ready death leaves a trace instead of an unread pipe. The log is
/// truncated on the run's first stderr line (a fresh child that writes to
/// stderr starts a fresh log — one run's diagnostics never mix with the
/// next run's; a stderr-silent run leaves the previous run's file intact).
String defaultBridgeStderrLogPath({HostPlatformAdapter? host}) => joinUnderHome(
  (host ?? hostPlatformAdapter()).homeDirectory,
  '.config/opencodebridge/bridge-child-stderr.log',
);

/// The app-owned stderr drain (issue #575): subscribes to the child's stderr
/// for its whole life — a full pipe can never block the child — keeps the
/// last [kBridgeStderrTailLines] lines for the start-failure diagnostics,
/// and tees every line into the app-owned log file so a post-ready crash
/// leaves a trace. Plain Dart (client half, ADR-0010/0011 boundary).
class _StderrDrain {
  _StderrDrain(Stream<List<int>> stderr, this._logPath) {
    stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _onLine,
          // The drain must never surface the child's stderr error as a
          // launch failure of its own: the tail is best-effort, and the
          // stream is over either way.
          onError: (Object _) => _finish(),
          onDone: _finish,
        );
  }

  final String _logPath;

  /// The child's last stderr lines (bounded to [kBridgeStderrTailLines]),
  /// the diagnostics a failed start surfaces (issue #575).
  final _tail = <String>[];

  final _closed = Completer<void>();

  IOSink? _log;
  bool _logFailed = false;

  /// Completes when the child's stderr is over (the stream closed or
  /// errored) and the log, if any, is flushed and closed.
  Future<void> get closed => _closed.future;

  /// The failure paths' bounded wait for the child's last word (issue
  /// #575): [closed] once the stderr is over, but bounded — a pipe held
  /// open by a longer-lived grandchild process must not hang the failure
  /// report: it settles with whatever tail arrived.
  Future<void> settled() =>
      closed.timeout(const Duration(seconds: 2), onTimeout: () {});

  void _onLine(String line) {
    _tail.add(line);
    if (_tail.length > kBridgeStderrTailLines) _tail.removeAt(0);
    _ensureLog();
    // No per-line flush: IOSink's flush is not reentrant (a write while a
    // flush is pending throws), and the log's close flushes everything —
    // the failure paths close the log (then release [closed]) before they
    // read it, so the trace is whole on disk when it is read.
    _log?.writeln(line);
  }

  /// The diagnostics of the run so far: the bounded tail, each line as-is.
  List<String> get tail => List.unmodifiable(_tail);

  /// The log file opened for this run (truncated: a fresh child, a fresh
  /// log). Every drained line is teed into it; a failure to open the log
  /// (a read-only home, say) degrades to the in-memory tail only — the
  /// drain never fails the start over the log.
  void _ensureLog() {
    if (_log != null || _logFailed) return;
    try {
      final file = File(_logPath);
      file.parent.createSync(recursive: true);
      _log = file.openWrite();
    } on FileSystemException {
      // The log is best-effort: the tail still feeds the failure message.
      _logFailed = true;
    }
  }

  /// The child's stderr is over (it closed or errored — the child exited or
  /// was killed): flush and close the log, then release the failure paths
  /// waiting on [closed] — after the close, so the reported tail is the
  /// child's last word and the log is whole on disk.
  void _finish() {
    final log = _log;
    _log = null;
    if (log == null) {
      _completeClosed();
      return;
    }
    unawaited(_closeLog(log).whenComplete(_completeClosed));
  }

  Future<void> _closeLog(IOSink log) async {
    try {
      await log.close();
    } catch (_) {
      // The log is best-effort: a close failure never fails the start.
    }
  }

  void _completeClosed() {
    if (!_closed.isCompleted) _closed.complete();
  }

  /// The diagnostics suffix for a start-failure message (issue #575): the
  /// captured stderr tail, empty when the child wrote nothing to stderr.
  String failureSuffix() {
    final lines = tail;
    if (lines.isEmpty) return '';
    final body = lines.map((line) => '  $line').join('\n');
    return '\nThe bridge child said:\n$body';
  }
}

/// The real launcher: spawns the bridge child as a process, waits for its
/// ready line, stops it with the ADR-0002 lifecycle.
class ProcessBridgeLauncher implements BridgeLauncher {
  ProcessBridgeLauncher({
    this._command,
    this._spawner = spawnBridgeProcess,
    BridgeProcessKiller? killer,
    this.readyTimeout = kBridgeReadyTimeout,
    this.killGrace = kBridgeKillGrace,
    HostPlatformAdapter? host,
    String? stderrLogPath,
  }) : _killer = killer ?? _adapterKiller(host),
       _stderrLogPath = stderrLogPath ?? defaultBridgeStderrLogPath(host: host);

  /// The adapter-backed killer (issue #543): the contract's
  /// terminate-then-force semantics — the adapter owns the Windows
  /// mapping (no signals; `Process.killPid` ignores the signal and
  /// force-terminates). The historical raw-signal killer stays available
  /// through the [killer] seam.
  static BridgeProcessKiller _adapterKiller(HostPlatformAdapter? host) {
    final adapter = host ?? hostPlatformAdapter();
    return (int pid, ProcessSignal signal) async {
      if (signal == ProcessSignal.sigkill) {
        await adapter.forceKillPid(pid);
      } else {
        await adapter.terminatePid(pid);
      }
    };
  }

  /// The child command argv (executable first), overriding the resolution at
  /// start; `null` (production) resolves via [resolveBridgeChildCommand] —
  /// the environment override is picked up there, at start time. The tests
  /// inject the argv through this seam (the spawner alone cannot: the command
  /// resolves before the spawn).
  final List<String>? _command;

  final BridgeProcessSpawner _spawner;
  final BridgeProcessKiller _killer;

  /// How long [start] waits for the ready line before declaring failure.
  final Duration readyTimeout;

  /// How long [stop] waits for the child to exit after its SIGTERM before
  /// escalating to SIGKILL.
  final Duration killGrace;

  /// The app-owned stderr log (issue #575): [stderrLogPath] when injected,
  /// else the default app-owned path. Resolved once at construction (the
  /// host fact is read from the injected adapter when there is one).
  final String _stderrLogPath;

  BridgeChild? _child;
  Uri? _healthUri;
  Future<Uri>? _starting;

  @override
  Future<Uri> start() {
    final cached = _healthUri;
    if (cached != null) return Future.value(cached);
    final inFlight = _starting;
    if (inFlight != null) return inFlight;
    final starting = _doStart();
    _starting = starting;
    return starting.whenComplete(() {
      if (_starting == starting) _starting = null;
    });
  }

  Future<Uri> _doStart() async {
    final List<String> argv;
    try {
      argv = _command ?? resolveBridgeChildCommand();
    } on BridgeLaunchFailed {
      rethrow;
    } catch (e) {
      throw BridgeLaunchFailed(
        'the bridge child command could not be resolved: $e',
        cause: e,
      );
    }
    final BridgeChild child;
    try {
      child = await _spawner(argv);
    } catch (e) {
      throw BridgeLaunchFailed(
        'the bridge child could not be spawned: $e',
        cause: e,
      );
    }
    // Drain the child's stderr for its whole life (issue #575): both streams
    // read from the spawn on, so a child writing enough to stderr can never
    // stall on a full pipe buffer, and the failure paths below read the
    // captured tail instead of losing the reason.
    final stderr = _StderrDrain(child.stderr, _stderrLogPath);
    final Uri uri;
    try {
      uri = await _awaitReady(child, stderr);
    } catch (e) {
      // The child never became ready: do not leave it running behind the
      // failure (it may hold the bridge port, its tunnel, its opencode).
      await _terminate(child);
      rethrow;
    }
    _child = child;
    _healthUri = uri;
    _watchForExit(child, uri);
    return uri;
  }

  /// Watches [child] for an early exit after its ready line. When the child
  /// dies on its own (not via stop()), clears the cached health URI so the
  /// next [start] spawns a fresh child instead of returning the dead one's
  /// cached URI (issue #513's relaunch path).
  void _watchForExit(BridgeChild child, Uri uri) {
    child.exitCode.then(
      (code) {
        // The child exited on its own: if it is still the launcher's child and
        // its URI is cached, clear the cache so relaunch spawns fresh.
        if (_child == child && _healthUri == uri) {
          _child = null;
          _healthUri = null;
        }
      },
      onError: (Object _) {
        // The exit future errored: same clearing logic (the child is gone).
        if (_child == child && _healthUri == uri) {
          _child = null;
          _healthUri = null;
        }
      },
    );
  }

  /// Waits for the ready line on the child's stdout: any other output — logs,
  /// diagnostics — is ignored. The wait ends in failure when the child exits
  /// first or [readyTimeout] passes; the first ending wins. The failure
  /// carries the child's stderr tail (issue #575): the reason it died, not
  /// just that it did.
  Future<Uri> _awaitReady(BridgeChild child, _StderrDrain stderrDrain) {
    final completer = Completer<Uri>();
    void fail(Object error) {
      if (!completer.isCompleted) completer.completeError(error);
    }

    final timer = Timer(readyTimeout, () {
      // The child is still running: the tail is what has arrived so far —
      // no settle wait, the ready bound already ended this wait.
      fail(
        BridgeLaunchFailed(
          'the bridge child did not become ready within $readyTimeout'
          '${stderrDrain.failureSuffix()}',
        ),
      );
    });
    final lines = child.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    final subscription = lines.listen(
      (line) {
        final uri = parseBridgeReadyLine(line);
        if (uri != null && !completer.isCompleted) completer.complete(uri);
      },
      onError: (Object error) =>
          fail(BridgeLaunchFailed('the bridge child stdout failed: $error')),
    );
    child.exitCode.then(
      (code) async {
        // The child's last diagnostics are written just before it dies:
        // let its stderr finish arriving (bounded) so the reported tail is
        // its last word, not a race with the dying pipe (issue #575).
        await stderrDrain.settled();
        fail(
          BridgeLaunchFailed(
            'the bridge child exited (code $code) before announcing its '
            'health URI${stderrDrain.failureSuffix()}',
          ),
        );
      },
      onError: (Object error) async {
        await stderrDrain.settled();
        fail(
          BridgeLaunchFailed(
            'the bridge child exited with an error before announcing its '
            'health URI${stderrDrain.failureSuffix()}',
          ),
        );
      },
    );
    return completer.future.whenComplete(() {
      timer.cancel();
      return subscription.cancel();
    });
  }

  /// Terminates [child] with the ADR-0002 lifecycle: SIGTERM, then SIGKILL
  /// after [killGrace] when it ignores the signal.
  Future<void> _terminate(BridgeChild child) async {
    try {
      child.kill();
    } catch (_) {
      // The child is probably gone already.
    }
    try {
      await child.exitCode.timeout(killGrace);
    } on TimeoutException {
      try {
        await _killer(child.pid, ProcessSignal.sigkill);
      } catch (_) {
        // Nothing else to do.
      }
    } catch (_) {
      // The child's exit reported an error; nothing left to terminate.
    }
  }

  @override
  Future<void> stop() async {
    // Let an in-flight start settle first: stopping mid-spawn must not leave
    // the spawned child behind.
    final starting = _starting;
    if (starting != null) {
      try {
        await starting;
      } catch (_) {
        // A failed start carries its own cleanup; nothing to stop.
      }
    }
    final child = _child;
    _child = null;
    _healthUri = null;
    if (child != null) await _terminate(child);
  }
}
