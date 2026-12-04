// SMOKE (issue #512, manual — not part of the suite): the standalone bridge
// child's real lifecycle against the REAL host: the child process (the app
// root's launcher seam's counterpart) starts, announces its health URI on
// stdout through the ready-line contract, serves the health endpoint, and
// stops gracefully on SIGTERM (its tunnel and host opencode children go down
// with it). Proves end to end:
//   1. `dart run bin/bridge_main.dart --port <free>` starts and prints the
//      ready line (`opencodebridge:bridge-ready <healthUri>`) — the line the
//      app's launcher scans for;
//   2. the announced health URI answers `GET /api/health` with the bridge's
//      health report (`bridge: ok`);
//   3. SIGTERM stops the child cleanly (the process exits, the port is freed)
//      — the ADR-0002 lifecycle the launcher's stop drives.
// Run: flutter test test/manual/smoke512_manual.dart
// Isolation: a throwaway HOME (no host opencode descriptor/marker), so the
// child's host opencode boot runs its case-4 spawn (or degrades when no CLI
// is reachable) — the child still serves either way; only the child's own
// process tree is signalled.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_contract.dart';

const _readyTimeout = Duration(seconds: 60);

void main() {
  test('smoke #512: the standalone bridge child starts, serves, and stops on '
      'SIGTERM', () async {
    // A free port: bind :0, read the port, close — the child re-binds it.
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();

    // The throwaway HOME: no host opencode descriptor or marker, so the
    // child's boot runs its own spawn path (case 4) — or degrades when no
    // CLI is reachable. Either way the child still serves.
    final home = await Directory.systemTemp.createTemp('oc-smoke512-home');
    final dataHome = Directory(
      '${home.path}${Platform.pathSeparator}.local${Platform.pathSeparator}share',
    );

    // The SDK's dart: the child is plain Dart, and under the test binding
    // `Platform.resolvedExecutable` is the Flutter embedder (it cannot run a
    // plain-Dart entry — "Could not prepare isolate"). Resolve the SDK dart
    // from the test's own script path (the sdk's `bin/`), with the PATH dart
    // as the fallback.
    final dartBinary = _resolveDartBinary();

    // The child: the standalone entry, run through the SDK dart (the same
    // executable the launcher would spawn for the dev escape hatch).
    final child = await Process.start(
      dartBinary,
      <String>['run', 'bin/bridge_main.dart', '--port', '$port'],
      workingDirectory: _repoRoot(),
      environment: {'HOME': home.path, 'XDG_DATA_HOME': dataHome.path},
    );

    try {
      // 1. The ready line: the child prints it once its server is up (the
      //    port bound, the tunnel and the host opencode boot run).
      final ready = await _awaitReadyLine(child.stdout);
      expect(
        ready,
        isNotNull,
        reason: 'the child must announce its health URI (ready line)',
      );
      final healthUri = parseBridgeReadyLine(ready!);
      expect(healthUri, isNotNull, reason: 'the ready line must parse');
      expect(healthUri!.port, port);
      expect(healthUri.path, endsWith('/api/health'));

      // 2. The health endpoint answers with the bridge's report.
      final health = await _getJson(healthUri);
      expect(health['bridge'], 'ok', reason: 'the bridge must report ok');

      // 3. SIGTERM: the ADR-0002 stop — the child exits cleanly, the port
      //    is freed (its tunnel and opencode children go down with it).
      child.kill(ProcessSignal.sigterm);
      final exitCode = await child.exitCode.timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('the child did not exit after SIGTERM'),
      );
      expect(exitCode, 0, reason: 'a clean stop exits 0');

      // The port is freed: nothing listens on it anymore.
      await _expectPortFree(port);
    } finally {
      // Never leave the child (or its tree) behind.
      child.kill(ProcessSignal.sigkill);
      await child.exitCode.catchError((Object _) => -1);
      try {
        await home.delete(recursive: true);
      } on FileSystemException {
        // Root-owned remnants (the opencode child wrote through the
        // mount): the OS reaps the temp dir.
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// The repo root (the `app/` package dir): the tests run with cwd `app/`, so
/// the child's `bin/bridge_main.dart` resolves from here.
String _repoRoot() => Directory.current.path;

/// Resolves the SDK's `dart` executable. Under the test binding
/// `Platform.resolvedExecutable` is the Flutter embedder
/// (`<flutter>/bin/cache/artifacts/engine/<platform>/flutter_tester`), so the
/// SDK dart is resolved from the Flutter root two levels up from the
/// executable's `bin/` (`<flutter>/bin/dart`). Falls back to the `dart` on
/// the PATH.
String _resolveDartBinary() {
  final exe = Platform.resolvedExecutable;
  final exeDir = File(exe).parent.path; // .../bin/cache/artifacts/engine/<p>
  final flutterBin =
      '$exeDir${Platform.pathSeparator}'
      '${Platform.pathSeparator}'
      '..${Platform.pathSeparator}..'
      '${Platform.pathSeparator}..'
      '${Platform.pathSeparator}..'
      '${Platform.pathSeparator}..'
      '${Platform.pathSeparator}bin';
  final candidate = '$flutterBin${Platform.pathSeparator}dart';
  if (File(candidate).existsSync()) return candidate;
  return 'dart';
}

/// Reads the child's stdout until the ready line appears (or [timeout]
/// passes): the line the launcher scans for. Any other output (the boot log,
/// diagnostics) is skipped.
Future<String?> _awaitReadyLine(
  Stream<List<int>> stdout, {
  Duration timeout = _readyTimeout,
}) async {
  final completer = Completer<String?>();
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) completer.complete(null);
  });
  final lines = utf8.decoder.bind(stdout).transform(const LineSplitter());
  final sub = lines.listen(
    (line) {
      if (parseBridgeReadyLine(line) != null && !completer.isCompleted) {
        completer.complete(line);
      }
    },
    onError: (Object _) {
      if (!completer.isCompleted) completer.complete(null);
    },
    onDone: () {
      if (!completer.isCompleted) completer.complete(null);
    },
  );
  final line = await completer.future;
  timer.cancel();
  await sub.cancel();
  return line;
}

/// GETs [uri] and decodes the JSON body (the health report).
Future<Map<String, Object?>> _getJson(Uri uri) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(uri);
    final response = await request.close();
    final raw = await utf8.decodeStream(response);
    expect(response.statusCode, HttpStatus.ok, reason: 'the health GET');
    final decoded = jsonDecode(raw);
    return decoded is Map<String, Object?> ? decoded : <String, Object?>{};
  } finally {
    client.close(force: true);
  }
}

/// Asserts nothing listens on [port] anymore (the child is gone): a connect
/// must be refused.
Future<void> _expectPortFree(int port) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (true) {
    try {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
      socket.destroy();
      // Still bound: wait for the OS to release it.
    } on SocketException {
      return; // Refused: the port is free.
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('the port $port is still bound after the child exited');
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
}
