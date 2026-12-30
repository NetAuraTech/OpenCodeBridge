/// The standalone bridge child's entry point (issue #512, ADR-0013): the
/// app-owned bridge process the app root spawns through the launcher seam
/// ([`lib/core/app/bridge_launcher.dart`], the client half). This file is the
/// **bridge half** of that process — plain Dart, no UI framework, no Riverpod
/// (ADR-0011: the bridge stays plain Dart) — and wires today's server-mode
/// startup (the tunnel supervision, the automated lifecycle pass, and the
/// host opencode boot) exactly as the app root's old inline server block did,
/// then reports its health URI on stdout through the ready-line contract
/// ([`bridge_child_contract.dart`]).
///
/// The lifecycle (ADR-0002): on SIGTERM/SIGINT the server stops (the tunnel
/// and the host opencode service the child owns go down with it) and the
/// process exits 0. A start failure (the port is held, the binary is missing)
/// reports on stderr and exits 1 — no ready line, so the launcher's wait ends
/// in a [BridgeLaunchFailed] and the app's mode-choice screen surfaces it.
///
/// The entry is the bridge root's composition (the guard's bridge-root
/// exemption): it imports only root-level bridge files (`bridge_server.dart`,
/// the contract) and never a domain's implementation directly — the domains
/// are wired inside [BridgeServer.start].
library;

import 'dart:async';
import 'dart:io';

import '../core/host/host_platform_adapter_selector.dart';
import 'bridge_child_contract.dart';
import 'bridge_server.dart';

/// The default port the child listens on when no `--port` is given: the fixed
/// bridge port — the second-instance detection (the port conflict) is what
/// keeps a second server-mode instance from spawning a second tunnel.
const int kDefaultBridgeChildPort = BridgeServer.defaultPort;

/// The build marker the release packaging stamps into the compiled child
/// (issue #514): `dart compile exe --define=opencodebridge.version=<version>`
/// (see `scripts/build-bridge.sh`). The entry reads it as a compile-time
/// constant and stamps it into the health report, so a packaged bundle's
/// `GET /api/health` answers with the version of the code it runs — the
/// freshness check that a bridge source change flows into the packaged
/// behavior (a stale bundle would answer with the old version). Empty for an
/// unstamped build (a dev `dart run`, the tracer slice's smoke): the marker
/// is then absent from the health payload, exactly as before.
const String kBridgeChildVersion = String.fromEnvironment(
  'opencodebridge.version',
);

/// Runs the bridge child: starts the server on [port] (the fixed port by
/// default), announces its health URI on stdout through the ready-line
/// contract, and stops on SIGTERM/SIGINT. Returns the process exit code the
/// entry should exit with — `0` on a clean stop, `1` on a start failure (the
/// diagnostic went to stderr; no ready line was printed).
///
/// The body runs under the unhandled-error guard ([runBridgeChildGuarded],
/// issue #833): an error that reaches the zone unhandled — the task
/// watcher's escape shape — is logged and the child exits 1 instead of
/// dying as an unhandled isolate death.
///
/// [argv] is the child's argument list (the launcher's command after the
/// executable): `--port <n>` overrides the port, any other argument is
/// ignored. The function never returns while the server runs — it completes
/// only on a start failure or after the stop has been driven (the real
/// `main` exits with the returned code).
Future<int> runBridgeChild(List<String> argv) =>
    runBridgeChildGuarded(() => _runBridgeChild(argv));

/// The bridge child's unhandled-error guard (issue #833): the body (the
/// child's wiring — what [runBridgeChild] runs) executes in a guarded zone,
/// so an error that reaches the zone **unhandled** — the task watcher's
/// escape shape (#833: a per-task failure from an `unawaited` loop that no
/// per-call guard caught, the composite's ConcurrentModificationError
/// killing the isolate and with it the lifecycle pass and the host boot) —
/// is logged with its trace and the child exits 1: a clean, observable exit
/// (the trace lands where the app's stderr drain reads it) instead of an
/// unhandled isolate death (the #576 crash shape's last resort).
///
/// Thin by design: no behavior change beyond the logged trace and the exit
/// code. The exit rides the entry's existing contract — the guard answers
/// `1` through [runBridgeChild]'s returned code (the real `main` exits with
/// it), first against the body's own completion (the body completing is the
/// clean stop / start failure; the crash answering first is the crash).
///
/// [logError] is the test seam (the house style — see [armStopSignals]'s
/// injected watch): production logs to stderr ([_logUnhandledCrash]), the
/// test records.
Future<int> runBridgeChildGuarded(
  Future<int> Function() body, {
  void Function(Object error, StackTrace stackTrace)? logError,
}) {
  final log = logError ?? _logUnhandledCrash;
  final crashed = Completer<int>();
  // `runZonedGuarded` answers `R?`: a synchronous throw in the body whose
  // handler swallows it returns `null` — the fallback then is the crash
  // itself (the handler completed it with 1), so a sync-throwing body is
  // guarded the same way as an async escape.
  final guarded = runZonedGuarded<Future<int>>(
    () => Future.any<int>([body(), crashed.future]),
    (Object error, StackTrace stackTrace) {
      log(error, stackTrace);
      if (!crashed.isCompleted) crashed.complete(1);
    },
  );
  return guarded ?? crashed.future;
}

void _logUnhandledCrash(Object error, StackTrace stackTrace) {
  stderr.writeln('the bridge child hit an unhandled error: $error');
  stderr.writeln(stackTrace.toString());
}

Future<int> _runBridgeChild(List<String> argv) async {
  final port = _parsePort(argv) ?? kDefaultBridgeChildPort;
  // The host-platform adapter (issue #537): the per-OS implementation the
  // composition root injects — the domains read host facts through the
  // contract, never through inline Platform checks.
  final host = hostPlatformAdapter();

  final BridgeServer server;
  try {
    server = await BridgeServer.start(
      port: port,
      // The build marker (issue #514): stamped into the default health
      // report, so a packaged bundle answers its health with the version of
      // the code it runs. Empty when the binary was compiled without the
      // define (a dev run) — the marker stays absent from the payload.
      version: kBridgeChildVersion.isEmpty ? null : kBridgeChildVersion,
      // The host-platform adapter (issue #537): every host fact the defaults
      // below build (the opencode boot, the orb home) resolves through it.
      hostPlatform: host,
      // The automated lifecycle pass (issue #101, spec §2.10): server mode
      // is where the bridge owns orb automation.
      autoLifecyclePass: true,
      // The host opencode service boot (issue #153, ADR-0002/ADR-0008):
      // server mode is the on-switch. A failed boot degrades to
      // `opencode_unavailable` — the child still serves, with the orbs
      // unchanged (the booter never throws).
      bootstrapOpencode: BridgeServer.defaultOpencodeBooter(hostPlatform: host),
    );
  } catch (error, stackTrace) {
    // The port is held (a second instance), or the server could not start:
    // no ready line, a stderr diagnostic, exit 1. The launcher's wait ends
    // in a BridgeLaunchFailed and the app's mode-choice screen surfaces it.
    stderr.writeln('the bridge child could not start: $error');
    stderr.writeln(stackTrace.toString());
    return 1;
  }

  // The ready line: the one line the launcher scans stdout for (the contract
  // — the child does not pass its port back any other way). Printed after
  // the server is up (the port bound and the host opencode boot run), so a
  // ready line always means a serving child.
  stdout.writeln(bridgeReadyLine(server.healthUri));

  // The ADR-0002 stop: SIGTERM/SIGINT stop the server (the host opencode
  // service the child owns goes down with it) and exit 0. The first signal
  // wins; a second one is ignored (the server is already going down).
  //
  // Windows has no SIGTERM (issue #543): `ProcessSignal.sigterm.watch()`
  // is unavailable there — the watch is best-effort, and the stop is
  // driven by the signal that *is* available (SIGINT, CTRL-C) or by the
  // launcher's pid-based force-kill (the ADR-0002 escalation past the
  // child handle). A signal watch that fails to arm is not a start
  // failure: the child is up and serving, and the launcher stops it.
  final signaled = Completer<ProcessSignal>();
  void onSignal(ProcessSignal signal) {
    if (!signaled.isCompleted) signaled.complete(signal);
  }

  // The stop-signal arm (issue #589): a watch that cannot arm on this host
  // (Windows has no SIGTERM) degrades instead of taking the process down —
  // the stop is driven by whatever signal does arm (SIGINT) or the launcher's
  // pid-based force-kill.
  final subscriptions = armStopSignals(onSignal);

  await signaled.future;
  for (final subscription in subscriptions) {
    await subscription.cancel();
  }
  // The stop itself: the server (and everything it owns) goes down, then the
  // process exits 0.
  await server.stop();
  return 0;
}

/// Resolves the [Stream] to [listen] for [signal]: the real
/// `signal.watch()` by default, the injected one in the tests (the seam that
/// reproduces the host-specific watch failures the tests cannot otherwise
/// reach — see [armStopSignals]).
typedef SignalWatch = Stream<ProcessSignal> Function(ProcessSignal signal);

/// Arms the stop-signal watches (issue #589, root cause in #576): one
/// subscription per stop signal (SIGTERM and SIGINT — the ADR-0002 pair),
/// each delivering to [onSignal], returned so the caller cancels them after
/// the stop.
///
/// A signal that cannot be watched on this host (Windows has no SIGTERM)
/// degrades to "not available" instead of taking the process down. The
/// failure arrives in **two shapes**, and both are swallowed:
///
///  * a **sync throw** at the arm — guarded by the `try/catch` (a future SDK
///    may report it this way); and
///  * an **asynchronous stream error** on the `watch()` stream — the current
///    SDK's actual failure mode (the Windows SIGTERM watch, errno = 50 /
///    WSAEAFNOSUPPORT), caught by the subscription's `onError`. A sync
///    `try/catch` alone does not catch this one: it lands after the arm
///    returns, and unhandled it kills the process (the #576 crash — the child
///    exited 255 one millisecond after its ready line).
///
/// The stop is still driven by whatever signal *does* arm (SIGINT) or the
/// launcher's pid-based force-kill — a watch that fails to arm is not a start
/// failure: the child is up and serving, and the launcher stops it.
List<StreamSubscription<ProcessSignal>> armStopSignals(
  void Function(ProcessSignal signal) onSignal, {
  SignalWatch? watch,
}) {
  final resolve = watch ?? (ProcessSignal signal) => signal.watch();
  final subscriptions = <StreamSubscription<ProcessSignal>>[];
  for (final signal in const [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    try {
      subscriptions.add(
        resolve(signal).listen(
          onSignal,
          // The async failure mode (the current SDK's actual one on Windows):
          // the un-watchable signal reports itself as a stream error, not a
          // sync throw — this handler is what swallows it so it cannot take
          // the process down. Degradation is exactly the sync path's: the
          // stop is driven by the other signal or the launcher's kill.
          onError: (Object _) {},
        ),
      );
    } catch (_) {
      // The sync failure mode: a future SDK may throw at the arm. Same
      // degradation as the async path.
    }
  }
  return subscriptions;
}

/// Parses `--port <n>` out of [argv]: the port the child listens on, `null`
/// when the argument is absent (the fixed port is the default). Any other
/// argument is ignored — the launcher passes no other flags today. The flag
/// exists for the smoke test (a fresh port per run, no fixed-port collision);
/// the packaged launcher never passes it.
int? _parsePort(List<String> argv) {
  for (var i = 0; i < argv.length - 1; i++) {
    if (argv[i] == '--port') {
      return int.tryParse(argv[i + 1]);
    }
  }
  return null;
}
