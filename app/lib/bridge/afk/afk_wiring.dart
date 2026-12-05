/// The AFK subsystem's wiring helpers (v1.0.0, ticket #463, the bridge camp's
/// final ticket): the per-repo `gh` reader builder, the per-repo checkout-
/// directory resolution, the failure-push deep-link resolver, and the per-repo
/// liveness facts.
///
/// These are **AFK wiring glue**, not domain construction order or environment
/// defaults — the distinction that makes the composition root thin (issue
/// #446). They used to live as private statics on the composition root
/// (`BridgeServer`); they now live here, in the AFK domain, and the root calls
/// them. Keeping them in the domain also keeps the domain's cross-domain
/// surface narrow: where a fact is read from a sibling's live component (the
/// project list, the session-active set, the AFK orbs in flight), it is read
/// through the sibling's **contract** or a **closure the root supplies** —
/// never a sibling's implementation type. The root is the only place that
/// injects the concrete (the [SessionsRepositoryContract] the [sessions]
/// parameter is wired to, and the [orbsInFlight] closure over the live task
/// service).
library;

import 'dart:io';

import '../../afk/model/afk_settings.dart';
import '../../afk/model/repo_identity.dart';
import '../core/opencode/opencode_service.dart';
import '../sessions/sessions_repository_contract.dart';
import 'afk_component.dart';
import 'afk_ready_gate_poller.dart';
import 'afk_run_service.dart';
import 'github_reader.dart';

/// The per-repo `gh` reader builder the AFK consumers share (spec #407):
/// one [GhGitHubReader] per checkout [directory] — the reader runs every
/// `gh` call from the repo's own checkout directory (no more bridge-cwd
/// reads, the #405 incident's class of bug). The [repo] is the row's / the
/// pass's repo identity (named for the seam's shape); the real reader reads
/// the repo's tracker from its [directory]. Shared by the Ready-gate
/// poller and the run service (the two AFK consumers of the per-repo
/// reader wiring).
GitHubReader afkReaderFor(String repo, String directory) =>
    GhGitHubReader(workingDirectory: Directory(directory));

/// The per-repo checkout directories the AFK consumers read from (spec
/// #407, T2): the shared checkout resolution ([resolveRepoDirectories]) over
/// the given [repos] identities — for each, the **first list-order project**
/// whose checkout resolves to that identity (via [repoIdentityOf], the one
/// fact that also pins the session's home), mapped to its canonical
/// directory. A repo identity with no matching project (a closed checkout)
/// is simply absent from the map — the consumer then leaves that repo's work
/// inert for the tick, and the next pass picks it up again once the project
/// reappears. `sessions == null` (no shared opencode service) means no
/// project list, hence no resolvable directories (all repos inert); a failed
/// project-list read degrades to the same empty map (no resolvable
/// directories this tick, never a throw). The resolution is re-run on each
/// pass (the project list is cheap and a checkout can be closed/reopened at
/// runtime), so a closed checkout drops out until it returns.
///
/// The [sessions] parameter is the sessions domain's **contract** (the
/// composition root wires the concrete [SessionsRepository]); the helper only
/// reaches the project list through its [SessionsRepositoryContract.service]
/// seam — it never names the sessions implementation.
///
/// The call sites name their own repo set: the Ready-gate poller resolves
/// the armed repos (admission is new work), the run service resolves the
/// armed repos **plus** the repos that still hold rows in the store (a
/// disarm must not strand the in-flight runs' directories, spec #407).
Future<Map<String, String>> afkRepoDirectories(
  Set<String> repos,
  SessionsRepositoryContract? sessions,
) async {
  if (sessions == null || repos.isEmpty) return const {};
  final List<OpencodeProject> projects;
  try {
    projects = await sessions.service.projects();
  } catch (_) {
    return const {}; // No project list: no resolvable directories this tick.
  }
  return resolveRepoDirectories(repos, projects);
}

/// The failure push's deep-link resolver (spec #376, T5; per repo by
/// spec #407, T3): the closure hands [AfkComponent.sessionIdFor] the repo
/// identity carried by the `afk.failed` event's data, so the push
/// deep-links the **failed run's repo's** AFK session, read live (a
/// (re-)arming is picked up without a rebuild). `null` for the repo ⇒ no
/// stored session ⇒ the failure push is not sent (there is nowhere to go).
Future<String?> Function(String repo) afkSessionResolver(AfkComponent afk) =>
    (repo) => Future<String?>.value(afk.sessionIdFor(repo));

/// The AFK liveness facts **for [repo]** (spec #376, T6; reshaped by #407
/// T5, and **per repo** by #407 T4), read live at reconciliation time:
/// the **AFK-attributed orbs in flight** (the task service's persisted
/// fact — the creating task's caller session held against the store's
/// disarming-stable AFK session ids, the attribution set) plus **the
/// repo's AFK session's active state** (the repo's stored id in the
/// sessions repository's active set). The run service's startup
/// reconciliation ORs the two ([AfkLiveness.any]); a `dispatched` run is
/// live while either holds, non-live + no narration + no PR is lost.
///
/// The two facts have different scopes (spec #407, T4): the orbs-in-flight
/// counter is the **host total** across all repos (an AFK-attributed orb
/// from **any** repo keeps every row live — the attribution set is global,
/// T5), while the session-active fact is **per repo** (the row's repo's
/// session active, not any session): a row of repo A is live while A's
/// session is active even if B's is inactive, and vice-versa.
///
/// The two bridge-side facts are read live at reconciliation time. The
/// orbs-in-flight counter is read through [orbsInFlight] — a closure the
/// composition root supplies over the **live** task service (the task
/// service is re-armed as the backend resolves, issue #211, so the closure
/// reads the current service, and this helper never names the orb domain's
/// task-service type). The session-active fact is read through the sessions
/// domain's **contract** ([sessions.service.activeSessionIds], the [sessions]
/// parameter wired to the concrete [SessionsRepository]).
///
/// Not the service inbox (spec #376, T6): the two bridge-side facts only.
/// Inert on a failed read (no task service, no sessions repository, no stored
/// session id): the answer degrades to no-liveness (the reconciliation then
/// reads the run's narration/PR to decide lost vs. on-its-way), never a throw.
Future<AfkLiveness> afkLiveness(
  AfkComponent afk,
  int Function(Set<String> ids)? orbsInFlight,
  SessionsRepositoryContract? sessions,
  String repo,
) async {
  // The AFK session ids (the store's disarming-stable set, spec #407 T5:
  // a disarm never deletes a stored session id, so a disarmed repo's
  // in-flight orb still counts until it settles). The orbs-in-flight
  // counter is held against this global set (the host total — the
  // attribution set, T5), not against the single repo's id.
  final ids = afk.store.allSessionIds();
  if (ids.isEmpty) return const AfkLiveness.none();
  var afkOrbsInFlight = 0;
  if (orbsInFlight != null) {
    try {
      afkOrbsInFlight = orbsInFlight(ids);
    } catch (_) {
      afkOrbsInFlight = 0; // A failed read degrades to no orbs in flight.
    }
  }
  // The session-active fact is per repo: [repo]'s stored id in the
  // sessions repository's active set (a failed read, or no stored id for the
  // repo, degrades to inactive — the other repo's active session does not
  // count for this repo's rows, spec #407 T4).
  final repoId = afk.store.sessionIdFor(repo);
  var sessionActive = false;
  if (repoId != null && sessions != null) {
    try {
      sessionActive = (await sessions.service.activeSessionIds()).contains(
        repoId,
      );
    } catch (_) {
      sessionActive = false; // A failed read degrades to inactive.
    }
  }
  return AfkLiveness(
    afkOrbsInFlight: afkOrbsInFlight,
    sessionActive: sessionActive,
  );
}

/// The AFK subsystem's in-process settings handoff (spec #376, T1; per repo by
/// spec #407, T3): the runtime the app triggers at bridge startup and on every
/// AFK setting change. The bridge runs in the app's process in server mode, so
/// the app calls this in-process; the settings-sync HTTP endpoint (issue #511)
/// drives this same runtime. A changed
/// cap is effective from the next orb spawn and a changed model from the next
/// AFK session creation.
///
/// It holds the new [settings] live on [component] and arms the **newly
/// armed** repos — the diff of the old and new `armedRepos` sets — so each
/// repo that entered the set gets its session ensured (create or reuse,
/// idempotent) and its id stored, while the repos that leave it are left alone
/// (their session and stored id outlive a disarm — a re-arm reuses them, no
/// duplicate). The in-process handoff shape is unchanged (one call on startup
/// and on change).
///
/// [poller] (the Ready-gate admission poller) follows the arming live —
/// started when any repo is armed, stopped when none is (spec #376, T2;
/// per-repo arming by #407, T1). [runs] (the per-repo run service) does not
/// follow the arming live: its pass runs for the life of the bridge and its
/// new-work steps read the arming live — a disarm gates new feeds and
/// re-dispatches while the in-flight runs finish to their PR or failure (user
/// story #24); there is no destructive stop here. For each newly armed repo
/// whose session was **just created** — a wiped store's first arm of the repo,
/// or a session the service lost (a normal host-service restart reuses the
/// stored id, so `id == before` and no bootstrap) — [runs.bootstrap] sends
/// **that repo's** bootstrap feed (its in-flight runs from the store) so the
/// recreated agent reconciles with its own tracker.
///
/// Returns the ensured session ids, one per newly armed repo in the new set's
/// order (empty when nothing was newly armed, and `null` ids where a repo's
/// checkout could not be resolved yet).
Future<List<String?>> afkApplySettings(
  AfkComponent component,
  AfkSettings settings, {
  AfkReadyGatePoller? poller,
  AfkRunService? runs,
}) async {
  // The arming diff: the repos the new set adds over the old one, in the new
  // set's (persisted) order. Repos that leave the set are left alone — their
  // session and stored id outlive a disarm.
  final oldRepos = component.settings.armedRepos;
  final newlyArmed = settings.armedRepos
      .where((repo) => !oldRepos.contains(repo))
      .toList(growable: false);
  component.updateSettings(settings);
  // The Ready gate's admission poller follows the arming live (spec #376,
  // T2; per-repo arming by #407, T1): start when a repo is armed, stop when
  // none is.
  poller?.syncArmed(settings.armedRepos.isNotEmpty);
  // The run service does not follow the arming live (spec #376, user story
  // #24): its pass runs for the life of the bridge and its new-work steps
  // read the arming live through [AfkComponent.isArmed] — no destructive
  // stop here.
  final ids = <String?>[];
  for (final repo in newlyArmed) {
    // The fresh-agent handoff, per repo (spec #376, T6; scoped by spec #407,
    // T3): the arming ensures the repo's session (create or reuse,
    // idempotent). When it was **just created** — a wiped store's first arm
    // of the repo, or a session the service lost (a normal host-service
    // restart reuses the stored id: `id == before`) — the run service sends
    // **the repo's** bootstrap feed so the recreated agent reconciles with
    // its own tracker. A reused session sends no bootstrap (no recreation,
    // no re-bootstrap).
    final before = component.store.sessionIdFor(repo);
    final id = await component.ensureSession(repo);
    if (id != null && id != before && runs != null) {
      await runs.bootstrap(repo);
    }
    ids.add(id);
  }
  return ids;
}
