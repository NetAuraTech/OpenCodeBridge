// The spawn surface's task record (issue #99, spec §8.2/§8.3): one `orb_spawn`
// dispatches a task onto an orb's opencode session; the record is what the
// spawn answer carries and what the completion injection reports. It is the
// bridge's only durable state for the spawn surface — the file at
// `~/.config/opencodebridge/tasks.json` is what survives a bridge restart
// ("the result is persisted", spec §8.3).

/// One dispatched orb task.
class OrbTask {
  OrbTask({
    required this.id,
    required this.orb,
    required this.project,
    required this.orbName,
    required this.branch,
    required this.session,
    required this.task,
    required this.created,
    this.callerSession,
    this.callerDirectory,
    this.callerOrb,
    this.createdOrb = false,
    this.status = 'running',
    this.summary = '',
    this.pr,
    this.sha,
    this.completed,
    this.deliveryOwed = false,
    this.fallbackSent = false,
    this.textHash,
    this.dispatchId,
    this.toolchain,
    this.lastKnown,
    this.lastKnownAt,
    this.resumedByMessage = false,
    this.turnStartedAt,
  });

  /// The task's technical id (`task_<token>`): the record's reference key.
  final String id;

  /// The orb id the task runs on.
  final String orb;

  /// The host project id the orb belongs to (issue #143): a retried dispatch
  /// and the recent-tasks read both resolve a project, and the dedup is
  /// per project's orb.
  final String project;

  /// The orb's user-facing name (the injection message addresses it).
  final String orbName;

  /// The orb's branch (issue #353, the one branch contract): where the work
  /// lands — the branch the task named, else the internal `orb/<id>` default.
  /// This is the single branch artifact the completion report carries.
  final String branch;

  /// The orb session the task was dispatched to.
  final String session;

  /// The calling session id (the injection target), or `null` when the
  /// caller could not be identified as a session.
  final String? callerSession;

  /// The calling session's working directory as the tool reported it (the
  /// caller-lookup fallback), or `null`.
  final String? callerDirectory;

  /// The orb the calling session ran inside at dispatch (issue #100, spec
  /// §8.4's spawn-tree edge: a nested spawn's tree runs through the
  /// caller's orb, recorded here because a later session move changes the
  /// live row). `null` for a host-session caller.
  final String? callerOrb;

  /// Whether this spawn **created** the task's orb (issue #100, spec §8.4):
  /// the task record doubles as the spawn-tree edge — the orb named
  /// [orb] belongs to [callerSession]'s spawn tree from this task on.
  final bool createdOrb;

  /// The free-text task handed to the orb's agent (exactly the caller's text,
  /// issue #147).
  final String task;

  /// The dispatch identity of [task] (issue #147): a SHA-256 of the raw caller
  /// text, persisted instead of a normalized copy so the idempotent dispatch
  /// can match a retry without comparing instructions lossily.
  final String? textHash;

  /// The caller's own id for this dispatch (issue #147), when it sent one: a
  /// retry repeats it, and a new id is always a new task. `null` when the
  /// caller sent none — the identity is then the raw text + the caller.
  final String? dispatchId;

  /// Epoch millis of the dispatch.
  final int created;

  /// The orb image's toolchain (issue #354, acceptance #1): the pinned
  /// toolchains the sandbox image installs, stamped on the task at dispatch
  /// so the spawn answer carries them — a driver deciding whether a ticket
  /// can run in an orb reads them off the answer, no probe orb. The list is
  /// produced from the image definition (the Dockerfile ARGs,
  /// `OrbEmbedded.toolchain`), never hand-maintained here: a pin that moves
  /// in the image definition moves this list with it. `null` on a record
  /// written before the stamp existed.
  final List<String>? toolchain;

  /// The last-known **container** state of the task's orb (issue #496): the
  /// raw `docker inspect State.Status` (`running`, `created`, `exited`,
  /// `dead`, …) read at the task's death settle — the "last known state" the
  /// settle's summary carries so the coordinator can see *how* the orb died
  /// (a crash-exit vs a kill) instead of only that it did. `null` on a record
  /// that never died (or written before the stamp existed). Only a `died`
  /// settle stamps it: a live task's container state is read on demand by the
  /// fleet-health query and not persisted here.
  String? lastKnown;

  /// Epoch millis of the [lastKnown] read (issue #496): when the last-known
  /// container state was observed. `null` with [lastKnown].
  int? lastKnownAt;

  /// Whether this lifecycle was armed by an `orb_message` resume (issue
  /// #944): a message on a settled task (or on an idle session with no
  /// record) mints a fresh record beside whatever came before — but the
  /// **session** is not fresh: its detail keeps reporting the previous turn's
  /// outcome (and latest assistant message) until the new turn starts and
  /// overwrites them. The fact ties the settle to the lifecycle's **own**
  /// turn: the settle table's outcome path (window-less) refuses to settle a
  /// resumed record until [turnStartedAt] says the new turn was observed
  /// started, so the previous turn's stale outcome can never produce a stale
  /// re-delivery (and the real end keeps its single delivery). `false` on a
  /// fresh `orb_spawn` record — a fresh session carries no prior outcome.
  ///
  /// Deliberately **not** named `resumed` / `resumedAt`: those are the
  /// retired re-arm markers of issue #673's second gap, retired by issue
  /// #928 — the reader ignores them and a new record's JSON must never carry
  /// them (the #928 legacy-marker test pins their absence). This is a
  /// different fact: the turn-started gate's resume fact, not the retired
  /// re-arm's marker.
  final bool resumedByMessage;

  /// Epoch millis of the resumed turn's first observed start (issue #944's
  /// turn-started gate): stamped by the watcher on the first pass that
  /// observes the session **active** after the record was minted — the gate
  /// that opens the outcome path for a [resumedByMessage] record. `null`
  /// until stamped (the gate closed: the previous turn's outcome is the only
  /// one visible, and it must never settle). Persisted (only-when-present)
  /// so the gate survives a bridge restart; a historical fact the settle
  /// keeps (like [lastKnown]).
  int? turnStartedAt;

  /// `running` until the orb session's turn ends, then the service's
  /// outcome: `succeeded`, `failed`, or `interrupted` — or `push_unverified`
  /// (issue #352, acceptance #2) when a turn that reported `succeeded`
  /// settled after the harness could not verify the push: the branch is not
  /// on the remote, the remote probe failed, or the orb's push-failed marker
  /// says the tip is not this turn's work. The report's summary carries the
  /// `ls-remote` evidence and the positive path (re-dispatch). Or, before
  /// the turn ever runs: `refused` (the orb's boot proved its agent cannot
  /// execute — issue #149, the boot's own reason is the summary) or
  /// `model_unavailable` (ticket #495): the spawn's model `setModel` failed
  /// against the orb's service and the probe confirmed the model is not
  /// served (or could not be applied) — the task was never dispatched, and
  /// the summary carries the probe's cause and the recovery path
  /// (re-dispatch with a model the orb serves, or wake the orb and retry).
  ///
  /// Or, when the turn ended without an outcome (issue #673, the honest
  /// premature-end shapes): `ended_prematurely` — the session went idle and
  /// its step completed, but the agent stopped without finishing and no
  /// outcome was recorded (a genuine success reports an outcome; this shape
  /// must never read `succeeded`) — or `stalled` — the session's newest
  /// assistant step stayed incomplete past `settleStalledWindow` with no
  /// error persisted (an orphaned stream: the work stopped mid-step, no
  /// outcome ever arrived). Both carry the cause and the positive path
  /// (re-dispatch) in the summary, so the settle status distinguishes "the
  /// push failed" (`push_unverified`) from "the task ended prematurely"
  /// (these two) and from a turn that died with a persisted error (the
  /// `failed` shape, carrying the real error).
  ///
  /// Or `died` (issue #496): the task's orb container was observed
  /// `exited`/`dead` **before the task settled** and the orb carries no
  /// clean-stop marker — the container crashed, the in-orb session (and with
  /// it any uncommitted, unpushed work) is gone, and no turn outcome can
  /// ever arrive. It is distinct from `failed` (a turn that reported a
  /// failure) and from the session-404 settle (a session the service reports
  /// gone for a full missing window): a *gone container* is conclusive at
  /// once, so a crashed orb's task settles here instead of sitting
  /// `running` for the life of the bridge. The summary carries the
  /// [lastKnown] container state and the positive path (re-dispatch or
  /// report the lost work), and the record's [lastKnown]/[lastKnownAt] carry
  /// the observed state and when it was read.
  String status;

  /// The orb agent's final message (its summary of the work), captured at
  /// completion; empty when unavailable.
  String summary;

  /// The branch's PR URL once one exists (the return channel, spec §3.2),
  /// or `null` when the work has none yet.
  String? pr;

  /// The **remote-verified** tip sha of the branch (issue #352, acceptance
  /// #2): the sha the completion report carries, read by the harness itself
  /// from the remote (`git ls-remote <origin> refs/heads/<branch>` at settle)
  /// — not the agent's claim. Set only once the settle has verified the push,
  /// so `null` while running, and `null` when the verification found the
  /// branch absent (there is no remote sha to carry — the task then settles
  /// `push_unverified`, never `succeeded`).
  String? sha;

  /// Epoch millis of the completion, or `null` while running.
  int? completed;

  /// The persisted **"delivery owed / done"** fact (issue #212, #260,
  /// acceptance #1): whether a settled task's completion is still owed to its
  /// caller in-app. `true` only for a settled task that has a caller and whose
  /// in-app injection has not yet landed (the caller was unreachable when it
  /// settled — the bridge retries the injection on the next chance it is
  /// reachable, and the push went out once as the out-of-band fallback);
  /// `false` while running, once the injection has landed, or for a task with
  /// no caller (nothing to deliver). The settle path's delivery policy writes
  /// this from its resulting state, and a restored plan reads it — a
  /// restarted bridge resumes the retry from here and never re-sends the
  /// fallback.
  bool deliveryOwed;

  /// The persisted **"fallback sent"** fact (issue #212, #260, acceptance #1):
  /// whether the once-sent push fallback has already fired. `true` means the
  /// push went out and must **never** go out again — even after a restart.
  /// This is the push-exactly-once guarantee made into an explicit, readable
  /// fact on the record, not a side effect of the retry step happening not to
  /// call the push (issue #260).
  bool fallbackSent;

  /// Whether the completion has been delivered in-app (the old "notified"
  /// reading): a settled task's [deliveryOwed] is `false`. Derived — it is not
  /// persisted; the persisted truth is the explicit [deliveryOwed] /
  /// [fallbackSent] facts above.
  bool get notified => !deliveryOwed;

  /// Adopts the delivery policy's resulting state (issue #260): writes this
  /// record's explicit delivery facts from the state the plan reports. The
  /// record is the truth — the settle path persists these after each delivery
  /// step, and a restarted bridge restores the plan from them.
  void applyDeliveryState({required bool owed, required bool fallbackSent}) {
    deliveryOwed = owed;
    this.fallbackSent = fallbackSent;
  }

  /// Whether the task has reached its terminal status.
  bool get isDone => completed != null;

  /// The structured result's artifacts (spec §8.3's `results`): **exactly one
  /// branch** — the orb's branch, §3.1 (issue #353: the named one the task
  /// gave, or the internal `orb/<id>` default; never a second,
  /// separately-pushed branch) — always, its **remote-verified** sha once the
  /// settle verified the push (issue #352, acceptance #2), and the PR once it
  /// exists.
  List<String> get results => [
    'branch: $branch${sha == null ? '' : ' @ $sha'}',
    if (pr != null) 'PR: $pr',
  ];

  Map<String, Object?> toJson() => {
    'id': id,
    'orb': orb,
    'project': project,
    'orbName': orbName,
    'branch': branch,
    'session': session,
    if (callerSession != null) 'caller': callerSession,
    if (callerDirectory != null) 'callerDirectory': callerDirectory,
    if (callerOrb != null) 'callerOrb': callerOrb,
    if (createdOrb) 'createdOrb': true,
    'task': task,
    if (textHash != null) 'textHash': textHash,
    if (dispatchId != null) 'dispatchId': dispatchId,
    'created': created,
    // Only-when-present (issue #354): a record written before the stamp
    // exists carries no toolchain, and the reader sees `null` for it.
    if (toolchain != null) 'toolchain': toolchain,
    'status': status,
    'summary': summary,
    'results': results,
    if (pr != null) 'pr': pr,
    // The remote-verified sha (issue #352): only-when-present, like the
    // toolchain — a record settled before the verification existed carries
    // no sha, and the reader sees `null` for it.
    if (sha != null) 'sha': sha,
    if (completed != null) 'completed': completed,
    // Always written (issue #212, #260): the delivery's explicit facts. A
    // settled task that still owes its completion injection must reload as
    // still-owed, so the retry resumes — only-when-true would be
    // indistinguishable from a delivered one. And the fallback-sent fact is
    // what makes "push exactly once" survive a restart (a settled, still-owed
    // task whose push already went out must not be re-pushed).
    'deliveryOwed': deliveryOwed,
    'fallbackSent': fallbackSent,
    // Only-when-present (issue #496): the last-known container state a `died`
    // settle observed. A record that never died (or written before the stamp
    // existed) carries neither, and the reader sees `null` for both.
    if (lastKnown != null) 'lastKnown': lastKnown,
    if (lastKnownAt != null) 'lastKnownAt': lastKnownAt,
    // Only-when-present (issue #944): the resume fact and the turn-started
    // gate stamp. A fresh spawn record carries neither (only-when-true: the
    // false default is the absence); a resumed record carries the resume
    // fact from mint and the gate stamp from its first observed active turn
    // start — persisted so the gate survives a bridge restart.
    if (resumedByMessage) 'resumedByMessage': true,
    if (turnStartedAt != null) 'turnStartedAt': turnStartedAt,
  };

  factory OrbTask.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    final caller = map['caller'] as String?;
    final hasCaller = caller != null && caller.isNotEmpty;
    final settled = map['completed'] != null;
    return OrbTask(
      id: map['id'] as String? ?? '',
      orb: map['orb'] as String? ?? '',
      project: map['project'] as String? ?? '',
      orbName: map['orbName'] as String? ?? '',
      branch: map['branch'] as String? ?? '',
      session: map['session'] as String? ?? '',
      callerSession: caller,
      callerDirectory: map['callerDirectory'] as String?,
      callerOrb: map['callerOrb'] as String?,
      createdOrb: map['createdOrb'] == true,
      task: map['task'] as String? ?? '',
      textHash: map['textHash'] as String?,
      dispatchId: map['dispatchId'] as String?,
      created: (map['created'] as num?)?.toInt() ?? 0,
      status: map['status'] as String? ?? 'running',
      summary: map['summary'] as String? ?? '',
      pr: map['pr'] as String?,
      // The remote-verified sha (issue #352): read back on reload, `null` on
      // a record settled before the verification existed.
      sha: map['sha'] as String?,
      completed: (map['completed'] as num?)?.toInt(),
      // The image's toolchain (issue #354), stamped at dispatch: read back
      // on reload, `null` on a record that predates the stamp.
      toolchain: (map['toolchain'] as List<Object?>?)?.cast<String>(),
      // The last-known container state (issue #496): read back on reload,
      // `null` on a record that never died (or predates the stamp).
      lastKnown: map['lastKnown'] as String?,
      lastKnownAt: (map['lastKnownAt'] as num?)?.toInt(),
      // The resume fact and the turn-started gate stamp (issue #944): read
      // back on reload — a record that predates the gate (or a fresh
      // spawn's) reads `false` / `null`. Distinct from the retired markers
      // below: `resumedByMessage` is the gate's resume fact, never the
      // retired re-arm's `resumed`.
      resumedByMessage: map['resumedByMessage'] == true,
      turnStartedAt: (map['turnStartedAt'] as num?)?.toInt(),
      // The resume markers of the retired re-arm path (issue #673's second
      // gap, retired by issue #928: a new message is a new spawn lifecycle,
      // not a re-arm of the settled record) — a record written by the old
      // path may carry `resumed`/`resumedAt`; the reader ignores them (those
      // fields are gone: the retired path's re-arm needs no resume fact —
      // issue #944's gate is a different fact, read above under its own key).
      // The explicit delivery facts (issue #260); a new record carries them.
      // A record written before they existed carries only the old `notified`
      // fact (issue #212) — or neither (a pre-#212 one): a settled
      // not-yet-notified one already pushed once at its settle, so it reads
      // back still-owed (the retry re-injects) and fallback-sent (never
      // re-pushed); a notified one (and a pre-#212 settled one, already
      // delivered or dropped) reads not-owed. A running one reads not-owed
      // (harmless: it settles through the new path).
      deliveryOwed:
          map['deliveryOwed'] as bool? ??
          (settled && !((map['notified'] as bool?) ?? settled) && hasCaller),
      fallbackSent:
          map['fallbackSent'] as bool? ??
          (settled && !((map['notified'] as bool?) ?? settled) && hasCaller),
    );
  }
}
