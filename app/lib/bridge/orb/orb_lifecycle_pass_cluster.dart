// The orb domain's automated lifecycle pass (spec #732 candidate 6, ticket
// #740): the pass extracted from the orb god module (`orb_service.dart`)
// into its own module of the orb domain. The god module keeps the shared
// paths the pass drives — the orb list, the stop, the unforced delete — and
// the thin read adapters the seams ride on (the busy read over the orb's
// descriptor, the PR-state read, the container's last exit); this module
// owns the automation itself:
//
//   - [OrbLifecyclePassCluster.run] — one pass over all orbs (issue #101,
//     spec §2.10): the 60-min idle auto-stop through the shared stop path,
//     the 24-h stopped-TTL auto-delete with the guard re-evaluated every
//     pass (never forced), the merged-PR bypass of the TTL (§2.10.3), the
//     cleanup-pending surfacing of guard-blocked candidates (§2.10.2), and
//     the mid-run gh re-stage on `push-failed` (issue #167, spec §4);
//   - [OrbLifecyclePassCluster.start] / [OrbLifecyclePassCluster.stopPeriodic]
//     — the ~1-min periodic pace the bridge arms at startup (spec §2.10);
//   - the per-orb exemption point (spec §2.10.5) and the bridge-memory
//     clocks: the idle clocks and the gh re-stage gates.
//
// No new seam: the module runs on the interfaces the service already owns —
// the marker store and the gh staging modules (injected), plus closures over
// the shared paths. The test surface scripts each (the module's own test,
// `orb_lifecycle_pass_cluster_test.dart`); the behavior behind the
// service's public surface stays pinned by `orb_lifecycle_pass_test.dart`.

import 'dart:async';

import '../../orbs/model/orb.dart';
import '../../orbs/model/orb_state_machine.dart';
import 'orb_gh_credential_staging.dart';

/// The automated lifecycle pass cluster (spec #732 candidate 6, ticket
/// #740): the module the god service delegates its lifecycle-pass cluster
/// to. Constructed from the service's own seams (the composition root wires
/// nothing new); tests may fake the module itself or script its seams
/// directly.
class OrbLifecyclePassCluster {
  OrbLifecyclePassCluster({
    required this.markers,
    required this.ghStaging,
    required this.listOrbs,
    required this.stopOrb,
    required this.deleteOrb,
    required this.isBusy,
    required this.isPrMerged,
    required this.lastExit,
  });

  /// The orb's host-side marker files (issue #281): the pass reads the
  /// push-failed generation and writes the cleanup-pending badge behind it.
  final OrbMarkerStore markers;

  /// The gh-credential staging module (ticket #701): the mid-run re-stage
  /// re-stages the host token and re-probes the orb through it.
  final OrbGhCredentialStaging ghStaging;

  /// The orb list the pass walks (the service's `list`).
  final Future<List<OrbRecord>> Function() listOrbs;

  /// The shared stop path (the service's `stop`): the idle auto-stop runs
  /// through it exactly (spec §2.10.1) — every session moves to the host,
  /// unguarded by construction.
  final Future<void> Function(String id) stopOrb;

  /// The unforced delete of a candidate (the service's `delete`, spec
  /// §2.10.2): `null` when the orb is deleted, the guard-blocked badge
  /// reason when the deletion guard refuses (the service's guard read).
  final Future<String?> Function(String id) deleteOrb;

  /// Whether the orb's service is busy, or `null` when it cannot be read —
  /// both keep the orb alive (the pass never stops an orb it cannot prove
  /// idle; spec §2.10.1).
  final Future<bool?> Function(OrbRecord record) isBusy;

  /// Whether the orb's branch PR reports `merged` (the TTL bypass, §2.10.3):
  /// any absence — no `gh`, no repo, no PR, a failed call — is false.
  final Future<bool> Function(OrbRecord record) isPrMerged;

  /// The container's last exit (the stopped clock, §2.10), or `null` when
  /// it cannot be read or the container has never exited — a `null` leaves
  /// the orb out of the TTL rule until the clock is readable.
  final Future<DateTime?> Function(String id) lastExit;

  /// The idle threshold before the pass auto-stops an orb (spec §2.10.1):
  /// no busy session for this long. A fixed constant, no knob (a future
  /// knob = config field + UI, zero logic change, §2.10.5).
  static const Duration idleStopAfter = Duration(minutes: 60);

  /// How long an orb stays stopped before it becomes an auto-delete
  /// candidate (spec §2.10.2), clocked from the container's last exit. A
  /// merged PR bypasses it (§2.10.3). A fixed constant, no knob.
  static const Duration stoppedAutoDeleteAfter = Duration(hours: 24);

  /// The pass's pace (spec §2.10): ~1 minute over all orbs.
  static const Duration lifecyclePassInterval = Duration(minutes: 1);

  /// The mid-run gh re-stage's backoff (issue #167, spec §4): while the
  /// `push-failed` marker persists for one generation, the re-stage +
  /// in-container re-probe runs at most once per this window — a
  /// permanently broken host token must not hammer a `docker exec` probe
  /// every pass. A fixed constant, no knob. A fresh marker generation
  /// re-attempts promptly (the gate is per generation, not a global pace).
  static const Duration ghRestageBackoff = Duration(minutes: 5);

  /// The idle clocks (bridge memory only, spec §2.10): orb id → the instant
  /// the pass first saw it idle after its last busy observation. A busy orb
  /// has no entry (the clock resets); a bridge restart resets them all —
  /// harmless, the stop is lossless.
  final Map<String, DateTime> _idleSince = {};

  /// The gh re-stage gates (bridge memory only, issue #167, spec §4): orb
  /// id → (the `push-failed` marker's mtime at the last attempt, the
  /// attempt's wall clock). The mtime is the marker's generation: the hook
  /// rewrites the file on every failed push, so a fresh failure after a
  /// clearing moves the generation and re-attempts promptly, while a
  /// persisting marker stays within the backoff. A bridge restart resets
  /// the gates — at most one redundant probe (like the idle clocks).
  final Map<String, (DateTime, DateTime)> _ghRestage = {};

  Timer? _timer;
  bool _running = false;

  /// The single per-orb exemption point (spec §2.10.5): "is this orb exempt
  /// from auto-cleanup?" — always no today. A future pin answers yes (stored
  /// as a Docker label); the pass consults nothing else.
  bool _isExemptFromAutoCleanup(String id) => false;

  /// Starts the periodic lifecycle pass (spec §2.10): [interval] overrides
  /// the ~1-min pace (tests). A re-issue replaces the running pass.
  void start({Duration? interval}) {
    _timer?.cancel();
    _timer = Timer.periodic(
      interval ?? lifecyclePassInterval,
      (_) => unawaited(run()),
    );
  }

  /// Stops the periodic pass (the bridge's shutdown); the pass can still be
  /// driven manually through [run].
  void stopPeriodic() {
    _timer?.cancel();
    _timer = null;
  }

  /// Whether the periodic pass is armed (tests).
  bool get periodicRunning => _timer != null;

  /// The wake's idle-clock reset (issue #101, spec §2.10.1): a freshly
  /// woken orb starts its idle window from now — the pre-stop clock no
  /// longer describes its idleness.
  void resetIdleClock(String id) => _idleSince.remove(id);

  /// One lifecycle pass over all orbs (spec §2.10) — the single actor:
  ///
  /// 1. a **running** orb with no busy session (active session or pending
  ///    permission) for [idleStopAfter] is auto-stopped through exactly the
  ///    shared stop path (all sessions, in-flight included, move to the
  ///    host; unguarded by construction);
  /// 2. a **stopped** orb is an auto-delete candidate once the container's
  ///    last exit is older than [stoppedAutoDeleteAfter] — or immediately,
  ///    on the pass following its stop, when its PR is merged (§2.10.3); the
  ///    deletion guard is re-evaluated on every pass and the candidate is
  ///    deleted **without force** when it passes, kept and surfaced as
  ///    cleanup-pending with the guard's reason when it blocks;
  /// 3. orphans, broken orbs, and preparing orbs are left alone (no
  ///    auto-reaping, no auto-force — §2.10.4); the deletion guard is the
  ///    leak backstop: a leaked orphan's gone-from-the-remote commits read
  ///    as unpushed and keep it alive behind the badge;
  /// 4. a **running** orb whose `push-failed` marker is set gets a
  ///    best-effort mid-run gh re-stage + in-container re-probe
  ///    ([_ghRestageOrb], issue #167, spec §4) — the list itself stays
  ///    probe-free, this pass is where the container probe lives.
  ///
  /// Every per-orb failure is swallowed (the next pass retries): one orb's
  /// docker hiccup never cancels the pass, and the pass never throws.
  /// [now] is the wall clock the idle and TTL comparisons run against
  /// (tests inject a scripted one; production uses `DateTime.now()`).
  Future<void> run({DateTime? now}) async {
    if (_running) return;
    _running = true;
    try {
      final clock = now ?? DateTime.now();
      final List<OrbRecord> records;
      try {
        records = await listOrbs();
      } catch (_) {
        return; // docker unreachable: no automation this pass.
      }
      final live = <String>{};
      for (final record in records) {
        live.add(record.id);
        if (_isExemptFromAutoCleanup(record.id)) {
          _idleSince.remove(record.id);
          continue;
        }
        try {
          await _orb(record, clock);
        } catch (_) {
          // A per-orb failure (docker hiccup, a failed move, a failed
          // deletion): kept for the next pass — the pass never throws and
          // one orb never blocks the others.
        }
      }
      // Idle clocks and gh re-stage gates of orbs that are gone (deleted).
      _idleSince.removeWhere((id, _) => !live.contains(id));
      _ghRestage.removeWhere((id, _) => !live.contains(id));
    } finally {
      _running = false;
    }
  }

  /// The pass's per-orb step (see [run]).
  Future<void> _orb(OrbRecord record, DateTime now) async {
    final s = OrbState.parse(record.state);
    if (s.isRunning) {
      var autoStopped = false;
      final busy = await isBusy(record);
      if (busy == null || busy) {
        // Busy — or its busy state could not be read (degraded service,
        // unreadable password): never stop an orb you cannot prove idle.
        _idleSince.remove(record.id);
      } else {
        final idle = _idleSince.putIfAbsent(record.id, () => now);
        if (now.difference(idle) >= idleStopAfter) {
          // Auto-stop is exactly the shared stop path (§2.10.1). A failed
          // stop leaves the clock set: the next pass retries.
          await stopOrb(record.id);
          _idleSince.remove(record.id);
          autoStopped = true;
        }
      }
      if (!autoStopped) {
        // The mid-run gh re-stage (issue #167, spec §4): only a
        // still-running orb — an orb this pass is stopping gets its
        // re-stage + re-probe on the wake's shared start path instead.
        await _ghRestageOrb(record, now);
      }
      return;
    }
    // A plain `stopped` or `cleanup_pending:<reason>` orb is the same
    // container stopped with the pass's own badge (the list already
    // composed it): re-run the candidate rule. Anything else
    // (preparing, broken:*, orphan) is left alone.
    if (s.isStoppedLike) {
      await _stoppedOrb(record, now);
    }
  }

  /// The mid-run gh re-stage (issue #167, spec §4): a running orb whose
  /// post-commit push is failing (§3.1) may be pushing with a gh token that
  /// died after staging — revoked, rotated, or an app-OAuth expiry; the boot
  /// validation ran once, at the start (#166). The staged file lives on the
  /// state-dir mount, which is the running container's own `GH_CONFIG_DIR`
  /// (`/root/.local/gh`, §4), so re-writing it updates the running orb's gh
  /// with no `docker cp` and no restart — gh re-reads `hosts.yml` on every
  /// call. Hence: re-stage the host's current token (fixes "the token
  /// rotated, the host has the new one"; a passing stage clears
  /// `push-failed`), then re-run the authoritative in-container probe —
  /// the host's token may be dead too (a full revocation, a logged-out
  /// host), in which case the probe (or the stage's own refusal) writes the
  /// `gh-auth-failed` cause and the card shows the real reason — no wake.
  ///
  /// Runs only here, never in the list (the hot path stays probe-free,
  /// §2.2/§2.9). Gated per marker generation (the marker's mtime): while
  /// the marker persists, at most one re-stage + probe per
  /// [ghRestageBackoff]; a fresh failure after a clearing re-attempts
  /// promptly. The marker re-read is host-side (the file the hook writes);
  /// every failure swallows to the next pass, like the rest of the per-orb
  /// step (the pass never throws).
  Future<void> _ghRestageOrb(OrbRecord record, DateTime now) async {
    final generation = markers.pushFailedGeneration(record.id);
    if (generation == null) {
      // No failed push: the boot-time staging stands (or the hook's last
      // push cleared the marker — a new failure is a new generation).
      _ghRestage.remove(record.id);
      return;
    }
    final gate = _ghRestage[record.id];
    if (gate != null &&
        gate.$1 == generation &&
        now.difference(gate.$2) < ghRestageBackoff) {
      return; // The same generation, still inside the backoff.
    }
    _ghRestage[record.id] = (generation, now);
    // Best effort, in this order: the re-stage (a passing one clears
    // `push-failed` and `gh-auth-failed`), then the probe — which
    // early-returns when nothing is staged, so a dead host token costs
    // exactly the host-side stage, no container probe.
    await ghStaging.stage(record.id);
    await ghStaging.verify(record.id, 'orb-${record.id}');
  }

  /// The stopped-orb candidate rule: merged-PR bypass first (a merged orb
  /// dies without waiting the TTL — the pass following its stop deletes it),
  /// then the 24-h clock from the container's last exit. A candidate whose
  /// guard passes is deleted without force; a guard-blocked candidate is
  /// kept and surfaced as cleanup-pending with the reason; a kept candidate
  /// whose guard passes again later (the work got pushed) drops the badge.
  Future<void> _stoppedOrb(OrbRecord record, DateTime now) async {
    _idleSince.remove(record.id);
    final merged = await isPrMerged(record);
    if (!merged) {
      final exit = await lastExit(record.id);
      if (exit == null || now.difference(exit) < stoppedAutoDeleteAfter) {
        // Not yet a candidate: no badge before candidacy (§9.4 — the badge
        // marks guard-blocked *candidates*).
        await markers.clearCleanupPending(record.id);
        return;
      }
    }
    // Never force — the automated path (§2.10.2): the unforced delete
    // re-evaluates the deletion guard on this very pass and a blocked
    // candidate is kept (the seam answers the badge reason).
    final reason = await deleteOrb(record.id);
    if (reason != null) {
      await markers.markCleanupPending(record.id, reason);
    }
  }
}
