/// The sessions domain's repository contract (v1.0.0 domain-based
/// rearchitecture, ticket #458, ADR-0010): the narrow type sibling domains
/// depend on instead of the [SessionsRepository] implementation, so the
/// inter-domain dependency graph is acyclic and each domain is testable in
/// isolation. The composition root wires the concrete — today's only
/// implementation, [SessionsRepository] — and any future sessions backend is
/// a new implementation of this type, invisible to the consumers.
///
/// The contract is the data-access surface the sibling domains actually use:
/// the home-list rows, the detail read folded with its live Active fact, and
/// the underlying opencode service seam ([service]) they reach the per-session
/// operations through (the prompt the orb task and the AFK run feed, the
/// idle-wait, the project list the orb create and the AFK checkout
/// resolution read, …).
///
/// The sessions-repository methods that are **not** part of this contract —
/// the session create ([SessionsRepository.create] /
/// [SessionsRepository.createInDirectory]), the pin-write existence probe
/// ([SessionsRepository.exists]), and the order-store writes
/// ([SessionsRepository.setOrder] / [SessionsRepository.clearOrder]) — are
/// the sessions domain's own HTTP routes' surface, driven by the sessions
/// domain's [http module](http/sessions_http.dart), not by a sibling domain.
/// They are not data access a sibling depends on, so they stay on the
/// concrete (which the composition root wires into the sessions routes), the
/// way the docker phase (#455) kept its run/spawn CLI seams off the
/// [DockerRepositoryContract]. The bridge-internal [SessionOrderStore] is
/// likewise not on this contract: it is the sessions domain's own state,
/// read by the composition root (the order store's cleanup listener), never
/// by a sibling.
library;

import '../../sessions/model/session.dart';
import '../../sessions/model/session_detail.dart';
import '../core/opencode/opencode_service.dart';
import 'sessions_repository.dart';

/// The sessions domain's repository contract (v1.0.0, ticket #458, ADR-0010):
/// the type sibling domains (the orb task service, the AFK subsystem, the
/// docker routes' project read) depend on, not the [SessionsRepository]
/// implementation. Implemented by [SessionsRepository]; the composition root
/// injects the concrete.
abstract interface class SessionsRepositoryContract {
  /// The underlying opencode service (the aggregate over the host service and
  /// the running orbs). The sibling domains reach the per-session operations
  /// they need through this seam — the feed, the idle-wait, the project list —
  /// exactly as they do today.
  OpencodeService get service;

  /// The home-list rows (spec §5 endpoint 1, §6), pinned-first (issue #237):
  /// the pinned block in position ascending order, then the unpinned
  /// newest-created. Each row carries its waiting, active, and pinned facts.
  /// The completion check and the spawn-surface caller resolution read this.
  Future<List<Session>> list();

  /// The detail read folded with the service's live Active fact (issue #124,
  /// #169): settling an outcome-less orb task needs the Active fact — a
  /// session idle and outcome-less has ended its turn, an active one is merely
  /// between steps.
  Future<SessionDetail> detailWithActive(String id);
}
