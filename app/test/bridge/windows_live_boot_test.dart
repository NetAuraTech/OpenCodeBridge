@Tags(['windows-live'])
library;

// The `windows-live` tagged integration leg (issue #628, spec #625 finding
// H4): the app's server-mode production composition on a real host — the
// REAL bridge child (the dev-built binary, no fake) against the RESIDENT
// opencode service — the live Windows-host proof the Windows-scoped tickets
// (#589/#590/#591/#592/#596) converged only against.
//
// Opt-in: `scripts/windows-live-test.sh` (the host command — the artifact
// the AGENTS.md `## Verification` acceptance gate names), which checks the
// dev-build precondition first and runs `flutter test --tags windows-live`.
// Excluded from the repo's single local verification sequence by the tag,
// exactly as the `docker` tag is (issue #149 prior art).
//
// The leg self-skips by NAMED reason wherever the live prerequisites are
// absent (no resident opencode service descriptor / no dev-built app) — the
// Linux clean base, the root sandbox, and the CI `windows-latest` runner all
// skip there (a runner has no resident service). The guard is
// `test/support/windows_live_skip.dart` (the `posix_skip.dart` idiom), pinned
// by its own test.
//
// The boot shape only (the ticket's first leg): the bridge child's ready
// line, `/api/health` 200 with the opencode attach, and `GET /api/sessions`
// 200 (the home list, through the wildcard-descriptor loopback connect form
// — issue #591's `0.0.0.0` → `127.0.0.1` rewrite, read back off the
// descriptor). Further probes (PATH resolution, cloudflared) are follow-up
// legs appended to this same group.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_contract.dart';

import '../support/windows_live_skip.dart';

const _readyTimeout = Duration(seconds: 90);

/// The dev-built app's runner output (the release workflow's layout):
/// `app/build/windows/x64/runner/Release`. [appDir] is the `app/` package
/// dir (the tests' cwd).
Directory devBuildDir([String? appDir]) => Directory(
  '${(appDir ?? Directory.current.path)}${Platform.pathSeparator}'
  'build${Platform.pathSeparator}windows${Platform.pathSeparator}'
  'x64${Platform.pathSeparator}runner${Platform.pathSeparator}Release',
);

/// The dev-built bridge child inside the release output (the executable
/// suffix on Windows — the contract's `kBridgeChildBinaryName` with the
/// platform suffix the launcher's resolution appends).
String devBridgeChildPath([String? appDir]) =>
    '${devBuildDir(appDir).path}${Platform.pathSeparator}'
    '$kBridgeChildBinaryName${Platform.isWindows ? '.exe' : ''}';

void main() {
  windowsLiveSkipGroup(
    'the windows-live leg: the server-mode production composition on a '
    'real host (issue #628)',
    () {
      test('the bridge child boots, serves health, and the sessions list '
          'answers 200 against the resident opencode service', () async {
        // The production composition: the dev-built child, the REAL
        // bridge entry (no fake bridge, no fake opencode), the host's
        // resident opencode service. A free port (the smoke #512/#514
        // idiom): bind :0, read the port, close — the child re-binds it.
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = probe.port;
        await probe.close();

        // The child: the dev-built bridge binary — the same executable
        // the app's launcher resolves (resolveBridgeChildCommand), run
        // directly so the leg drives the real server-mode boot (the
        // ready line, the host opencode attach) against the real host.
        final child = await Process.start(devBridgeChildPath(), <String>[
          '--port',
          '$port',
        ]);
        try {
          // 1. The ready line: the child prints it once its server is up
          //    (the port bound, the tunnel and the host opencode boot
          //    run) — the one line the launcher scans stdout for (the
          //    contract, issue #512).
          final ready = await _awaitReadyLine(child.stdout);
          expect(
            ready,
            isNotNull,
            reason:
                'the dev-built child must announce its health URI '
                '(ready line)',
          );
          final healthUri = parseBridgeReadyLine(ready!);
          expect(healthUri, isNotNull, reason: 'the ready line must parse');
          expect(healthUri!.port, port);
          expect(healthUri.path, endsWith('/api/health'));

          // 2. `GET /api/health` 200 with the bridge ok and the opencode
          //    component ok — the attach proof: the booter reached the
          //    resident service (or booted it) through the descriptor's
          //    loopback connect form (issue #591's wildcard rewrite).
          final health = await _getJson(healthUri);
          expect(health['bridge'], 'ok', reason: 'the bridge must report ok');
          expect(
            health['opencode'],
            'ok',
            reason:
                'the opencode attach must report ok against the '
                'resident service (the wildcard-descriptor loopback '
                'connect form, issue #591)',
          );

          // 3. `GET /api/sessions` 200: the home list — the sessions
          //    repository built over the resident service (the
          //    `opencode_unavailable` 503 would mean the attach never
          //    landed).
          final sessions = await _get(healthUri.replace(path: '/api/sessions'));
          expect(
            sessions.statusCode,
            HttpStatus.ok,
            reason:
                'the sessions list must answer 200 against the '
                'resident service',
          );
          expect(
            sessions.body,
            startsWith('['),
            reason: 'the sessions list must answer with the JSON rows',
          );
        } finally {
          // Never leave the child (or its tree) behind: the same
          // terminate-then-force shape the launcher's stop drives.
          child.kill(ProcessSignal.sigterm);
          await child.exitCode
              .timeout(
                const Duration(seconds: 30),
                onTimeout: () {
                  child.kill(ProcessSignal.sigkill);
                  return -1;
                },
              )
              .catchError((Object _) => -1);
        }
      }, timeout: const Timeout(Duration(minutes: 5)));
    },
  );
}

/// Reads the child's stdout until the ready line appears (or [timeout]
/// passes): the line the launcher scans for. Any other output (the boot log,
/// diagnostics) is skipped (the smoke #512/#514 idiom).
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

/// The JSON body of a GET against [uri], decoded to a map (the health
/// report's shape); asserts the 200.
Future<Map<String, Object?>> _getJson(Uri uri) async {
  final response = await _get(uri);
  final decoded = jsonDecode(response.body);
  return decoded is Map<String, Object?> ? decoded : <String, Object?>{};
}

/// A GET with its status code and raw body (the sessions leg asserts the
/// 200 itself — the 503 `opencode_unavailable` shape is the failure the
/// reason names).
Future<({int statusCode, String body})> _get(Uri uri) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(uri);
    final response = await request.close();
    final raw = await utf8.decodeStream(response);
    expect(
      response.statusCode,
      HttpStatus.ok,
      reason: 'the GET $uri must answer 200',
    );
    return (statusCode: response.statusCode, body: raw);
  } finally {
    client.close(force: true);
  }
}
