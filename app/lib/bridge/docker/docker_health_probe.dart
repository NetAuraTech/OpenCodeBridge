/// The docker domain's health probe (issue #759): the docker domain's side of
/// the bridge's default health report — one `docker info` run through the
/// domain's own CLI seams, translated into the health vocabulary.
///
/// The two failure states are the docker domain's contract vocabulary (ticket
/// #463): a missing docker CLI is [DockerNotFoundError]'s state (the health
/// report reads it as `not_configured`), a daemon that does not answer is
/// [DockerUnavailableError]'s state (read as `unreachable`); a CLI that
/// resolves and a daemon that answers is `ok`. The probe reuses the domain's
/// existing seams — the [DockerRunner] CLI seam it invokes (the same seam the
/// orb domain shells out through, resolved by the composition root through
/// `DockerRepository.hostCli`) — so it is a translation of the CLI outcome,
/// not a second resolution path.
///
/// The verdict is resolved **once** and cached (the health endpoint stays
/// cheap: never a shell-out per request): [status] keeps a single in-flight
/// probe (concurrent callers share it) and every later caller reads the
/// cached verdict. A failing probe never throws — a timeout, a spawn failure,
/// or a non-zero exit degrades to the unreachable/not_configured verdicts, so
/// the health read always answers with the degraded component.
library;

import 'dart:async';

import '../../core/host/host_platform_adapter.dart';
import '../health.dart';
import 'docker_repository.dart';

/// The docker health probe (issue #759): the default health report's docker
/// verdict, resolved once and cached.
///
/// [run] is the resolved docker CLI's run seam (`docker info` runs through
/// it), or `null` when this machine has no docker CLI — the probe then
/// answers [ComponentStatus.notConfigured] without ever shelling out (the
/// honest default the scaffold keeps). The composition root resolves the CLI
/// through `DockerRepository.hostCli` and hands the seam in here.
class DockerHealthProbe {
  DockerHealthProbe({this.run, this.timeout = probeTimeout});

  /// The resolved docker CLI's run seam (`docker info` runs through it);
  /// `null` when this machine has no docker CLI — the probe then answers
  /// [ComponentStatus.notConfigured] without ever shelling out (the honest
  /// default the scaffold keeps). The composition root resolves the CLI
  /// through `DockerRepository.hostCli` and hands the seam in here.
  final DockerRunner? run;

  /// How long the single `docker info` probe may run (tests shorten it to
  /// drive the timeout verdict). On timeout the verdict degrades to
  /// [ComponentStatus.unreachable] (the CLI resolved — the daemon simply did
  /// not answer in time); the bound keeps a stuck daemon from holding the
  /// probe open.
  final Duration timeout;

  /// The default probe bound: the CLI resolved, the daemon simply did not
  /// answer in time.
  static const Duration probeTimeout = Duration(seconds: 3);

  /// The single in-flight probe (the thread-safe lazy-once shape): concurrent
  /// [status] calls share it; the settled verdict is cached in [_cached].
  Future<ComponentStatus>? _inFlight;
  ComponentStatus? _cached;

  /// The docker component's verdict: `ok` when the CLI resolved and the
  /// daemon answered, `unreachable` when the CLI is present but the daemon
  /// does not answer, `not_configured` when there is no docker CLI.
  ///
  /// Resolved once: the first call runs the probe (a single in-flight future
  /// that concurrent callers share), every later call reads the cached
  /// verdict — the probe never re-runs. Never throws: any probe failure
  /// (timeout, spawn failure, non-zero exit) degrades the verdict.
  Future<ComponentStatus> status() => _inFlight ??= _runProbe();

  /// The cached verdict once [status] has settled; `null` while the probe is
  /// still in flight.
  ComponentStatus? get cached => _cached;

  Future<ComponentStatus> _runProbe() async {
    final run = this.run;
    if (run == null) {
      // No docker CLI on this machine: not_configured, no shell-out
      // (DockerNotFoundError's state, ticket #463's vocabulary).
      return _cached = ComponentStatus.notConfigured;
    }
    ComponentStatus verdict;
    try {
      final result = await run(const ['info']).timeout(timeout);
      if (result.exitCode != 0) {
        // The CLI is present but the daemon does not answer (down, a denied
        // socket) — DockerUnavailableError's state (ticket #463).
        verdict = ComponentStatus.unreachable;
      } else {
        verdict = ComponentStatus.ok;
      }
    } on TimeoutException {
      verdict = ComponentStatus.unreachable;
    } catch (_) {
      // Any other probe failure (a spawn failure, a vanished binary): the
      // degraded component, never a failed health read.
      verdict = ComponentStatus.unreachable;
    }
    return _cached = verdict;
  }
}

/// The host docker health probe (issue #759): the docker CLI resolved through
/// the domain's host seam ([DockerRepository.hostCli], the same resolution the
/// orb domain's shelling-out components ride), the verdict through one
/// `docker info` run. Returns `null` when this machine has no docker CLI —
/// the default (library) start with no docker wiring keeps answering
/// `not_configured` (the honest-resolution point is docker being present).
Future<DockerHealthProbe?> dockerHealthProbeFromHost({
  HostPlatformAdapter? host,
}) async {
  final cli = await DockerRepository.hostCli(adapter: host);
  if (cli == null) return null;
  return DockerHealthProbe(run: cli.run);
}
