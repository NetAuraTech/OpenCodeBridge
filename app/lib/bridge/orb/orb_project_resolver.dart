/// The orb domain's project→checkout / repo resolver (spec #617 finding F5,
/// issue #623, ADR-0010: the root holds construction order, environment
/// defaults, the route-table concatenation, and the deferred-backend recovery
/// — and nothing else): the two derivations the orb domain reads off the
/// project list, as one injectable module.
///
/// **Why this seam (F5).** The project→checkout rule lived in three places —
/// the composition root's default orb construction (`checkoutFor` /
/// `repoFor`), the orb HTTP surface's create handler (the project id → the
/// row lookup), and the orb task module's `_checkoutOf` — three copies of
/// "read the project list through the sessions contract, find the row". The
/// remote-url→repo derivation (the PR-badge's `owner/repo`) lived in the root
/// as a closure over the git runner. All of them are orb-domain knowledge
/// (the checkout is the orb creation's clone source; the repo is the PR
/// query's `--repo`), so they collapse into this module and every consumer
/// reads it from here — the copies are gone, the rule has one home.
///
/// The sessions reach is the sessions domain's **contract**
/// ([SessionsRepositoryContract]) — never the implementation — and the git
/// read is the orb domain's own [GitRunner] seam, so the module is
/// host-agnostic and testable in isolation. The composition root stays the
/// only concrete-injection site: it builds the default resolvers over the
/// live backend and the host git CLI and hands the closures to the orb
/// service and the orb HTTP surface.
///
/// **The two read shapes.** [projectListOf] degrades a failed read to the
/// empty list — the degrading consumers (the orb service's stop/move, the
/// task module's spawn, the PR-badge read) answer "no checkout / no repo" on
/// it, never a throw. [projectRow] is the raw read for the consumer that
/// maps the service error itself (the orb HTTP create: a 404 service error
/// is a 404, any other a 502 — a degraded empty list cannot tell the two
/// apart).
library;

import '../core/opencode/opencode_service.dart';
import '../sessions/sessions_repository_contract.dart';
import 'orb_service.dart';

/// The project list of [backend], read through its [OpencodeService] seam.
/// [backend] is a getter (the composition root builds the resolvers before
/// the backend exists — the orb service is built before the sessions
/// repository), so it is read per call.
///
/// A failed read (`OpencodeServiceError` or anything else the service
/// surfaces — a down host, an unreachable orb) degrades to the **empty list**:
/// no project resolves, every degrading consumer's "no checkout / no repo"
/// branch answers — never a throw (the task module maps the empty answer to
/// its own refusal, the orb service's stop and move to their
/// unavailability errors). The consumer that must map the service error
/// itself reads through [projectRow] instead.
Future<List<OpencodeProject>> projectListOf(
  SessionsRepositoryContract? Function() backend,
) async {
  final current = backend();
  if (current == null) return const [];
  try {
    return await current.service.projects();
  } catch (_) {
    return const [];
  }
}

/// The one copy of the project-list scan (spec #617 finding F5, issue #623):
/// the first row of [projects] carrying [projectId], or `null` when no row
/// does — exactly one raw scan (the doc's "the rule has one home"). The two
/// read policies are thin wrappers over this single scan, keeping their error
/// postures distinct: [projectById] feeds it the degrading [projectListOf]
/// (an unreadable list degrades to an empty scan → `null`), [projectRow] feeds
/// it the raw list (a failed read propagates before the scan is reached — the
/// 404/502 distinction and the task module's `OrbSpawnProjectError` mapping
/// depend on that raw-vs-degrading split).
OpencodeProject? _row(List<OpencodeProject> projects, String projectId) {
  for (final candidate in projects) {
    if (candidate.id == projectId) return candidate;
  }
  return null;
}

/// The project row the service lists for [projectId], or `null` when no
/// project carries that id (or the project list is unreadable — [projectListOf]
/// already degraded the read).
Future<OpencodeProject?> projectById(
  SessionsRepositoryContract? Function() backend,
  String projectId,
) async {
  return _row(await projectListOf(backend), projectId);
}

/// The project row the service lists for [projectId] — the **raw** read: the
/// project list is read through the sessions contract and a failed read
/// **propagates** ([OpencodeServiceError] and whatever the service surfaces),
/// so the caller can map it (the orb HTTP create answers a 404 service error
/// with 404 and any other with 502 — the degrading [projectListOf] cannot
/// tell the two apart). `null` only when the service is absent or lists no
/// project under [projectId].
Future<OpencodeProject?> projectRow(
  SessionsRepositoryContract? backend,
  String projectId,
) async {
  if (backend == null) return null;
  return _row(await backend.service.projects(), projectId);
}

/// The project→checkout rule (the orb domain's one copy): the project's
/// canonical directory — the orb creation's clone source, the `.env*` source,
/// and the git remote probe's working directory. `null` when the project is
/// unknown or the project list is unreadable (the consumers refuse: the
/// stop and the move-to-orb's create answer their unavailability errors, the
/// task module its `OrbSpawnProjectError`).
Future<String?> checkoutOf(
  SessionsRepositoryContract? Function() backend,
  String projectId,
) async {
  final project = await projectById(backend, projectId);
  return project?.canonical;
}

/// The orb service's [OrbService.checkoutFor] seam over [backend]: the
/// injectable closure the composition root hands the orb service (the task
/// module reads the same rule through [checkoutOf]).
Future<String?> Function(String projectId) checkoutResolver(
  SessionsRepositoryContract? Function() backend,
) =>
    (projectId) => checkoutOf(backend, projectId);

/// The `owner/repo` of [projectId]'s checkout remote — the PR-badge
/// derivation (issue #96): the project's `origin` remote read through [git]
/// from the project's canonical directory, parsed by [OrbService.githubRepo]
/// (the four GitHub remote forms). `null` when the project is unknown, the
/// project list is unreadable, the remote probe fails or exits non-zero, the
/// checkout is gone from the host, or the url is not a GitHub remote (the
/// PR state degrades to a missing badge — every absence is `null`, never a
/// throw).
Future<String?> githubRepoOf(
  SessionsRepositoryContract? Function() backend,
  GitRunner git,
  String projectId,
) async {
  final project = await projectById(backend, projectId);
  if (project == null) return null;
  try {
    final result = await git([
      'remote',
      'get-url',
      'origin',
    ], workingDirectory: project.canonical);
    if (result.exitCode != 0) return null;
    return OrbService.githubRepo(result.stdout.trim());
  } catch (_) {
    // The checkout is gone from the host, or the git CLI failed: no PR state.
    return null;
  }
}

/// The orb service's [OrbService.repoFor] seam over [backend] and [git]: the
/// injectable closure the composition root hands the orb service for the
/// PR-state read.
Future<String?> Function(String projectId) repoResolver(
  SessionsRepositoryContract? Function() backend,
  GitRunner git,
) =>
    (projectId) => githubRepoOf(backend, git, projectId);
