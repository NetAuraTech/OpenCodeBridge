/// The orb domain's contract surface for the task-service seam (spec #617
/// finding F1, issue #619, ADR-0010 "Inter-domain dependencies are sanitized
/// into contracts"): the narrow type the **task module** (`orb_task_service.dart`
/// — the `orb_spawn`/`orb_wait`/`orb_stop`/`orb_delete`/`orb_export` surface's
/// service) depends on to reach the orb lifecycle, instead of the
/// [OrbService] concrete behind its 27 verbs.
///
/// **Why this seam (F1).** [OrbTaskService] called eight verbs of the orb
/// service directly — `list`, `wake`, `create`, `seedBranch`,
/// `remoteBranchTip`, `createSessionOnOrb`, `containerState`,
/// `stoppedMarker` — plus one more in its default live-upstreams construction
/// (`lastPassword`). Typed on the 27-verb concrete, every task-module test had
/// to fake (or partially fake) the whole orb lifecycle surface — stop,
/// delete, export, recover, the lifecycle pass — none of which the task
/// module ever calls. Depending on this contract instead leaves the task
/// module's orb edge exactly as wide as its real call set, and the six
/// per-file `_FakeOrbs` fakes collapse to one shared fake plus, where a test
/// also feeds `BridgeServer.start(orbs:)` (the orb HTTP surface, which does
/// call the verbs outside the contract), a thin local subclass.
///
/// The composition root ([BridgeServer.start]) stays the only concrete-
/// injection site: [OrbService] implements this type and the root passes the
/// concrete into the task service — the same wiring shape the move seam
/// ([OrbMoveContract], ticket #463) established for the sessions domain. This
/// is an **intra-domain** seam (the task module and the orb service live in
/// the same `orb/` domain): no sibling domain imports it, and no sibling
/// domain needs to.
///
/// The set is pinned: **the eight verbs the task module calls, plus
/// `lastPassword` — the one member its default live-upstreams construction
/// reads** (`LiveOrbUpstreams`, `orb_upstreams.dart` — the task service's
/// `upstreams = upstreams ?? LiveOrbUpstreams(orbList: orbs.list, orbPassword:
/// orbs.lastPassword)`). It grows by explicit review decision, not by
/// default.
library;

import '../../../orbs/model/orb.dart';
import '../../../sessions/model/session.dart';

/// The orb lifecycle verbs the task module depends on (spec #617 F1):
/// [OrbService] implements it; the composition root wires the concrete into
/// the task service. The eight verbs are the task module's measured direct
/// call set; [lastPassword] is the measured default live-upstreams
/// dependency.
abstract interface class OrbTaskContract {
  /// The orb list composed from the labels (spec §2.2) — the same list the
  /// task module's wake-or-create targeting and its PR read consume.
  Future<List<OrbRecord>> list({bool includePr = false});

  /// The orb wake (issue #97, spec §2.4): re-runs the start path on the same
  /// container/volumes/state, a safe no-op while running.
  Future<OrbRecord> wake(String id);

  /// Create the orb [name] in [project] (spec §2.3) and wait for its boot —
  /// the full bridge-owned creation sequence.
  ///
  /// [image] (issue #853, spec #846) is the resolved image tag the orb is
  /// created on: the task service hands the preset image's tag when the
  /// spawn named an `image` (it resolves the descriptor and ensures the
  /// image first), `null` on the default path — the orb service resolves
  /// the project's image default bridge-side (issue #881, contract B:
  /// every orb is created on a preset image; no default is the named
  /// refusal carrying the preset list).
  Future<OrbRecord> create({
    required String project,
    required String name,
    required String checkout,
    String? base,
    String? branch,
    String? image,
  });

  /// Resolve the `seed` of a new orb's clone (issue #100, spec §3.3): the
  /// seed orb's branch, or `null` when no such orb exists in the project.
  Future<String?> seedBranch({
    required String project,
    required String seed,
    required String checkout,
  });

  /// The remote's tip of [branch] (issue #352) — the remote-verified sha the
  /// completion report carries, `null` when the branch is not on the remote.
  Future<String?> remoteBranchTip(String checkout, String branch);

  /// Create a session on the running orb [id] (issue #97, spec §9.5): the
  /// orb's workspace is the new session's working directory — one session
  /// per dispatched task.
  Future<Session> createSessionOnOrb(String id);

  /// The raw container status of the orb [id] (issue #496) — the one docker
  /// fact the task service's fleet-health read and its dead-before-completion
  /// settle need.
  Future<String?> containerState(String id);

  /// Whether the orb [id] carries the clean-stop marker (issue #496): `true`
  /// for a deliberate, session-moved stop — never reported as a death.
  bool stoppedMarker(String id);

  /// The orb's current `server password` (spec §7.1): the last `server
  /// password` line of its container log, `null` when it cannot be read —
  /// the live-upstreams gate's password fact, and the one member beyond the
  /// eight the task module's default `LiveOrbUpstreams` construction reads.
  Future<String?> lastPassword(String id);
}
