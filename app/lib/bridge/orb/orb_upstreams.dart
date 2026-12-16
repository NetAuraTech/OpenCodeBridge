// The live orb upstreams (issue #274, spec §7.1/§7.2/§7.3): the per-orb
// service descriptor — the ephemeral service URL (the running orb record's
// port mapping, spec §2.9/§7.1) plus the password (the last `server
// password` line of the orb's container log, spec §7.1) — with one home.
//
// The descriptor has no file to read (spec §7.1: a directly-invoked
// `opencode serve` writes no `service.json`): it is re-derived at every
// refresh from the running orb list and the container log. This module owns
// the **implementation** over the real host: the live upstream set with
// credentials ([LiveOrbUpstreams.live]), the per-orb reachability verdict
// ([LiveOrbUpstreams.verdict]), and the raw running-orb list
// ([LiveOrbUpstreams.records]).
//
// The **contract** the composites (events, sessions) and the task service
// depend on — [OrbUpstreamSource], the [OrbUpstream] value, the
// [UpstreamVerdict] enum, and the [UpstreamVerdictAgreement] derivation —
// lives in the events domain (v1.0.0, ticket #456, ADR-0010):
// `../events/orb_upstream_source.dart`. This module implements that
// contract over the host's orb service, and the composition root wires ONE
// [LiveOrbUpstreams] (degrading to an empty list and a `null` password when
// this machine has no orbs service) that every consumer takes. A new
// consumer reads the contract without a new bridge closure, and the
// reachability gate exists once, in this module (the [OrbUpstream.reachable]
// predicate, imported from the contract).
//
// The gate is ONE predicate, owned here: [OrbUpstream.reachable] — a
// running orb whose record carries a non-empty ephemeral url and whose
// container log already carries a `server password` line. The [OrbUpstream]
// value and every verdict the source derives are computed from this single
// predicate, so a change to it changes every consumer's answer together,
// not independently within a single pass (the composites' per-consumer
// drift, issue #274's reason for the module).
//
// Degradation is owned here, the way the composites own it today: a list
// the source cannot read (docker down) yields an empty live set, an
// [UpstreamVerdict.unknown] per orb, and a `null` raw list — the host-only,
// inconclusive answer. A degraded read must never claim an upstream exists,
// nor that a session is gone.
//
// The module is the bridge's orb↔composite seam (issue #278): the
// composition root wires ONE [LiveOrbUpstreams] (over the bridge's orb
// service, degrading to empty list / null password when this machine has no
// orbs service) and every consumer takes it — the sessions composite, the
// events composite, the task service, and the backend-resolution re-arm. A
// new consumer reads the module without a new bridge closure, and the
// reachability gate exists once, in this module. The call sites read the
// module: #275 wired the composites and the lifecycle pass (the sessions
// and events composites reconcile on [LiveOrbUpstreams.live]), #276 wired
// the task service (it asks [OrbUpstreamSource.verdict] and reads the
// answer off [UpstreamVerdictAgreement.missingReadConclusive]), #277 pins
// the agreement structurally (the shared contract
// `test/bridge/orb/orb_upstream_contract.dart` asserts both consumers'
// answers equal the module's derivation for every scenario), and #278
// (this change) makes the bridge seam the module — no ad-hoc derivation
// remains.

import '../../orbs/model/orb.dart';
import '../events/orb_upstream_source.dart';
import 'orb_service.dart';

/// The source over the real host (issue #274's concrete implementation):
/// the running orb list from [orbService] and the password from the orb's
/// container log — the last `server password` line, parsed by the orb
/// service's own pure parser.
///
/// The password path reuses [OrbService.lastPassword] (which delegates to
/// the start-path module's [OrbContainerStart.lastPassword], and behind it
/// the pure [OrbContainerStart.lastServerPassword] static): no parser
/// duplication, no caller change — the boot/wake logic keeps reading the
/// same statics off the domain. The module method already owns the
/// `docker logs` read and the docker-down → `null` translation, so a single
/// unreadable log is a legitimate gate input (still booting, or docker down
/// for this one read), never an error.
///
/// The list and password are injectable seams — the same two facts the
/// host derives from [orbService] — so the module is unit-testable without
/// docker (mirroring the marker-store seam of the state-machine module: one
/// abstract fact source, one concrete host implementation). When not
/// injected, the seams resolve from [orbService] ([OrbService.list] /
/// [OrbService.lastPassword]); when [orbService] is `null` (a machine with
/// no orbs service) they default to an empty list and a `null` password —
/// the host-only degradation the bridge used for those machines.
class LiveOrbUpstreams implements OrbUpstreamSource {
  LiveOrbUpstreams({
    OrbService? orbService,
    Future<List<OrbRecord>> Function()? orbList,
    Future<String?> Function(String)? orbPassword,
  }) : orbList =
           orbList ??
           (orbService == null
               ? () async => const <OrbRecord>[]
               : orbService.list),
       orbPassword =
           orbPassword ??
           (orbService == null
               ? (String _) async => null
               : orbService.lastPassword);

  /// The running orb list (labels; `url` only for a running orb). May
  /// throw when docker is down (the source degrades: empty [live],
  /// [UpstreamVerdict.unknown], [records] `null`).
  final Future<List<OrbRecord>> Function() orbList;

  /// The orb's current `server password` (the last log line wins on a
  /// respawn, spec §7.1), `null` when it cannot be derived.
  final Future<String?> Function(String orbId) orbPassword;

  @override
  Future<List<OrbUpstream>> live() async {
    final list = await records();
    if (list == null) return const []; // Docker down: host-only, empty.
    final live = <OrbUpstream>[];
    for (final record in list) {
      final upstream = OrbUpstream.reachable(
        id: record.id,
        state: record.state,
        // The url is read off the running record (the list's port-mapping
        // derivation, spec §2.9) — never re-derived here.
        url: record.url,
        password: await orbPassword(record.id),
      );
      if (upstream != null) live.add(upstream);
    }
    return live;
  }

  @override
  Future<UpstreamVerdict> verdict(String orbId) async {
    final list = await records();
    if (list == null) return UpstreamVerdict.unknown;
    for (final record in list) {
      if (record.id != orbId) continue;
      final reachable =
          OrbUpstream.reachable(
            id: record.id,
            state: record.state,
            url: record.url,
            password: await orbPassword(record.id),
          ) !=
          null;
      return reachable ? UpstreamVerdict.reachable : UpstreamVerdict.unroutable;
    }
    return UpstreamVerdict.gone;
  }

  @override
  Future<List<OrbRecord>?> records() async {
    try {
      return await orbList();
    } catch (_) {
      // Docker down (or a torn label pass): the degradation is a value here,
      // not an escape.
      return null;
    }
  }
}
