// SMOKE (issue #514, manual — not part of the suite): the release bundle's
// packaging — the bridge executable ships INSIDE the bundle, next to the app
// executable, where the app's resolution (resolveBridgeChildCommand) finds it,
// and the packaged child is never stale: a bridge source change flows into the
// packaged behavior, observable through the version marker the release build
// stamps (GET /api/health answers with it). Proves end to end:
//
//  1. `scripts/build-bridge.sh --release-bundle --version <marker> --bundle-dir <tmp>`
//     compiles the standalone entry into the bundle directory next to the app
//     executable, stamped with the marker — the documented build step;
//  2. the app's resolution (resolveBridgeChildCommand, no override) finds the
//     binary next to a stand-in app executable — the bundle layout the release
//     build produces (the tarball takes the whole bundle directory);
//  3. the resolved command launches the child: it announces its health URI on
//     stdout through the ready-line contract (the line the app's launcher scans
//     for), and its `GET /api/health` answers with the stamped `version` —
//     the freshness marker, proving the packaged child was compiled with the
//     marker (a stale bundle would answer with the old version);
//  4. SIGTERM stops the child cleanly (the ADR-0002 lifecycle).
//
// Run: flutter test test/manual/smoke514_manual.dart
// Needs: the Dart SDK on PATH (the script compiles with it) and the app's
// packages resolved (the script runs `dart pub get` when they are not).
// Isolation: a throwaway bundle dir under the system temp and a throwaway HOME
// (no host opencode descriptor/marker), so the child's host opencode boot runs
// its own spawn path (or degrades when no CLI is reachable) — the child still
// serves either way; only the child's own process is signalled.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_contract.dart';
import 'package:opencodebridge/core/app/bridge_launcher.dart';

const _readyTimeout = Duration(seconds: 60);

// A marker no release ever carries: the freshness proof is that the health
// answer echoes exactly this, so a stale bundle (an older compile) cannot pass.
const _marker = '514.0.0-smoke';

void main() {
  test('smoke #514: the release bundle carries the bridge child, resolvable '
      'next to the app executable, with the freshness marker', () async {
    final repoRoot = _repoRoot();
    final script =
        '$repoRoot${Platform.pathSeparator}scripts${Platform.pathSeparator}build-bridge.sh';
    if (!File(script).existsSync()) {
      fail('the packaging build script is missing: $script');
    }

    // The throwaway bundle: a stand-in app executable (the resolution only
    // checks its presence to locate the sibling binary — the real one is the
    // Flutter-built `opencodebridge`, and this smoke proves the layout, not
    // the app build) plus whatever the compile step writes next to it.
    final bundle = await Directory.systemTemp.createTemp('oc-smoke514-bundle');
    final appExe = File('${bundle.path}${Platform.pathSeparator}opencodebridge')
      ..writeAsStringSync('#!/bin/sh\nexit 0\n');
    // The real bundle's app executable carries the exec bit (the packaging
    // script checks it); the stand-in must look the same.
    Process.runSync('chmod', <String>['+x', appExe.path]);
    addTearDown(() {
      try {
        bundle.deleteSync(recursive: true);
      } on FileSystemException {
        // Root-owned remnants: the OS reaps the temp dir.
      }
    });

    // The throwaway HOME: the child's host opencode boot runs its own path
    // (case 4) or degrades — either way the child still serves.
    final home = await Directory.systemTemp.createTemp('oc-smoke514-home');
    addTearDown(() {
      try {
        home.deleteSync(recursive: true);
      } on FileSystemException {
        // Root-owned remnants (the opencode child wrote through the mount).
      }
    });

    // 1. The documented build step: compile the bridge into the bundle, next
    //    to the app executable, stamped with the marker.
    final build = await Process.run(
      'bash',
      <String>[
        script,
        '--release-bundle',
        '--version',
        _marker,
        '--bundle-dir',
        bundle.path,
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(
      build.exitCode,
      0,
      reason:
          'the packaging build step must succeed\n'
          'stdout:\n${build.stdout}\nstderr:\n${build.stderr}',
    );
    final childBinary = File(
      '${bundle.path}${Platform.pathSeparator}$kBridgeChildBinaryName',
    );
    expect(
      childBinary.existsSync(),
      isTrue,
      reason:
          'the bundle must carry the bridge child next to the app '
          'executable (the contract\'s kBridgeChildBinaryName)',
    );

    // 2. The app's resolution finds it: no override, the executable is the
    //    stand-in app executable — the sibling binary is what resolves.
    final command = resolveBridgeChildCommand(
      environment: const <String, String>{},
      executablePath: appExe.path,
    );
    expect(
      command,
      <String>[childBinary.path],
      reason: 'the resolution must pick the binary next to the app executable',
    );

    // 3. The resolved command launches the child: the ready line, then the
    //    health answer carrying the stamped marker (the freshness proof).
    final child = await Process.start(
      command.first,
      command.skip(1).toList(),
      environment: <String, String>{
        'HOME': home.path,
        'XDG_DATA_HOME':
            '${home.path}${Platform.pathSeparator}.local'
            '${Platform.pathSeparator}share',
      },
    );
    try {
      final ready = await _awaitReadyLine(child.stdout);
      expect(
        ready,
        isNotNull,
        reason: 'the packaged child must announce its health URI (ready line)',
      );
      final healthUri = parseBridgeReadyLine(ready!);
      expect(healthUri, isNotNull, reason: 'the ready line must parse');

      final health = await _getJson(healthUri!);
      expect(health['bridge'], 'ok', reason: 'the bridge must report ok');
      expect(
        health['version'],
        _marker,
        reason:
            'the health answer must carry the stamped version — the '
            'freshness marker proving the packaged child was compiled with '
            'this build (a stale bundle would answer with the old version)',
      );

      // 4. SIGTERM: the ADR-0002 stop — the child exits cleanly.
      child.kill(ProcessSignal.sigterm);
      final exitCode = await child.exitCode.timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('the child did not exit after SIGTERM'),
      );
      expect(exitCode, 0, reason: 'a clean stop exits 0');
    } finally {
      // Never leave the child (or its tree) behind.
      child.kill(ProcessSignal.sigkill);
      await child.exitCode.catchError((Object _) => -1);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// The repo root (the `app/` package dir): the tests run with cwd `app/`, so
/// the packaging script resolves from the repo root one level up.
String _repoRoot() {
  final cwd = Directory.current.path;
  // The tests run with cwd `app/` (the package dir); the script sits in the
  // repo root's `scripts/`. Walk up until the script is found.
  var dir = Directory(cwd);
  for (var i = 0; i < 4; i++) {
    if (File(
      '${dir.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}build-bridge.sh',
    ).existsSync()) {
      return dir.path;
    }
    dir = dir.parent;
  }
  fail('the repo root (with scripts/build-bridge.sh) not found above $cwd');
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
