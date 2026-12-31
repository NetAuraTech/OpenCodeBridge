// The orb-list contract shared by the bridge (which serves it) and the app
// (which renders it as the Orbs tab's cards).

/// The open-PR state of one orb's branch (issue #96, spec §9.1). Fetched
/// from GitHub through the host `gh` CLI and carried on the orb list only
/// when the caller asks for it (`GET /api/orbs?pr=1`).
class OrbPr {
  const OrbPr({required this.state, required this.url});

  /// The PR state as GitHub reports it for the orb's head ref:
  /// `open`, `merged`, or `closed`.
  final String state;

  /// The PR's web URL (the badge links to it).
  final String url;

  /// Whether the PR is still open (the badge renders only then).
  bool get isOpen => state == 'open';

  Map<String, Object?> toJson() => {'state': state, 'url': url};

  factory OrbPr.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbPr(
      state: map['state'] as String? ?? '',
      url: map['url'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrbPr && other.state == state && other.url == url;

  @override
  int get hashCode => Object.hash(state, url);

  @override
  String toString() => 'OrbPr(state: $state, url: $url)';
}

/// One orb, a row of the orb list. The record is derived from the
/// `ocb.*` Docker labels (spec §2.1) — there is no registry file.
class OrbRecord {
  const OrbRecord({
    required this.id,
    required this.name,
    required this.project,
    required this.branch,
    required this.state,
    required this.created,
    this.url,
    this.pr,
    this.base,
    this.image,
    this.pushFailing = false,
    this.ghAuthFailed,
    this.bootReason,
  });

  /// The technical identifier (label `ocb.id`): names the volumes and the
  /// state dir, and is the fallback value of the orb's branch when the task
  /// names none (issue #353).
  final String id;

  /// The user-facing handle, unique within the project (label `ocb.name`).
  final String name;

  /// The project identifier as the bridge knows it (label `ocb.project`).
  final String project;

  /// The one-branch-per-orb branch (label `ocb.branch`, issue #353): the
  /// branch the task named, else the internal `orb/<id>` default — the
  /// branch the hook pushes and the report carries as its single artifact.
  final String branch;

  /// The composed state (spec §2.2): `running`, `stopped`,
  /// `cleanup_pending:<reason>` (a stopped orb the automated lifecycle
  /// pass surfaced as a guard-blocked auto-delete candidate, issue #101,
  /// spec §2.10.2/§9.4), `broken:workspace`, `broken:state`, `broken:shell`
  /// (the boot failed at the shell probe — the agent could not run a
  /// command, issue #149, spec §6.8), or `orphan`.
  final String state;

  /// Why the orb is broken, when its boot said so on the container log
  /// (issue #149): the boot's fatal line, verbatim — the refusal reason the
  /// `orb_spawn` result and the card carry ("spawned, works nowhere" is said
  /// with the cause). `null` for a healthy row and for a broken row whose
  /// boot never logged a reason (a missing volume/dir says itself).
  final String? bootReason;

  /// The creation timestamp, ISO 8601 (label `ocb.created`).
  final String created;

  /// The per-orb service URL (`http://127.0.0.1:<ephemeral-port>`); present
  /// only for a running orb (the host port is ephemeral, spec §2.9).
  final String? url;

  /// The PR of the orb's branch, when the list was fetched with `pr=1` and
  /// one exists (issue #96); `null` when not requested or none found.
  final OrbPr? pr;

  /// The branch the clone started from (label `ocb.base`, issue #100, spec
  /// §3.3): the seed's branch for a seeded orb — the PR stacks on it.
  /// `null` for an unseeded orb (its PR base is the remote's default).
  final String? base;

  /// The image tag the orb was created on (label `ocb.image`, issue #853,
  /// spec #846): the preset image's tag when the create named one — the
  /// card's provenance line (issue #875) resolves the preset name from the
  /// tag's slug. `null` for a legacy orb kept on the retired all-in-one
  /// image: its create named no image, so no label was recorded (the
  /// `ocb.base` pattern — GLOSSARY: Legacy image).
  final String? image;

  /// Whether the orb's post-commit push to the remote is failing (issue
  /// #120): the branch is not reaching GitHub, so the return channel
  /// (§3.1/§3.2 — seed, PR, the deletion guard's pushed side) silently
  /// degrades. Composed from the state dir's `push-failed` marker, written
  /// by the orb's post-commit hook.
  final bool pushFailing;

  /// The cause of the orb's gh authentication failure (issue #145), read
  /// from the state dir's `gh-auth-failed` marker the bridge writes when it
  /// cannot stage usable gh credentials for the start; `null` when the
  /// staging succeeded (or the host has no gh at all — the ssh mount then
  /// still pushes, nothing to blame on credentials). The agent's every API
  /// call would answer 401: the card says why instead.
  final String? ghAuthFailed;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'project': project,
    'branch': branch,
    'state': state,
    'created': created,
    if (url != null) 'url': url,
    if (pr != null) 'pr': pr!.toJson(),
    if (base != null) 'base': base,
    if (image != null) 'image': image,
    if (pushFailing) 'pushFailing': true,
    if (ghAuthFailed != null) 'ghAuthFailed': ghAuthFailed,
    if (bootReason != null) 'bootReason': bootReason,
  };

  factory OrbRecord.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbRecord(
      id: map['id'] as String? ?? '',
      name: map['name'] as String? ?? '',
      project: map['project'] as String? ?? '',
      branch: map['branch'] as String? ?? '',
      state: map['state'] as String? ?? '',
      created: map['created'] as String? ?? '',
      url: map['url'] as String?,
      pr: map['pr'] == null ? null : OrbPr.fromJson(map['pr']),
      base: map['base'] as String?,
      image: map['image'] as String?,
      pushFailing: map['pushFailing'] == true,
      ghAuthFailed: map['ghAuthFailed'] as String?,
      bootReason: map['bootReason'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrbRecord &&
      other.id == id &&
      other.name == name &&
      other.project == project &&
      other.branch == branch &&
      other.state == state &&
      other.created == created &&
      other.url == url &&
      other.pr == pr &&
      other.base == base &&
      other.image == image &&
      other.pushFailing == pushFailing &&
      other.ghAuthFailed == ghAuthFailed &&
      other.bootReason == bootReason;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    project,
    branch,
    state,
    created,
    url,
    pr,
    base,
    image,
    pushFailing,
    ghAuthFailed,
    bootReason,
  );

  @override
  String toString() =>
      'OrbRecord(id: $id, name: $name, state: $state'
      '${bootReason == null ? '' : ', reason: $bootReason'})';
}

/// One orb session row — the single shared contract of the bridge's two
/// orb-session reads, which both serve from [OrbSessionRow] (the client half
/// renders it, the bridge half serves it; the bridge never imports the
/// client, so the row lives in this shared model, not in the bridge):
///
/// - the **discovery read** (issue #726, `POST /api/orb/sessions`, behind the
///   `orb_sessions` tool): a session that lives on an orb, with the orb it
///   belongs to, whether its turn is active, and whether it is waiting — what
///   the tool renders so the orchestrator can target `orb_message` /
///   `orb_answer_question` at a session it can name;
/// - the **per-orb list** (issue #722, `GET /api/orbs/{id}/sessions`, the
///   Orbs tab's detail view): one orb's sessions, each with its health word,
///   turn count, and token usage.
///
/// The fields of the two reads unify on one row: the discovery fields
/// (`orb` / `orbName` / `active` / `waiting`) and the per-orb fields
/// (`state` / `turns` / `tokens`). A read carries only its own — the
/// discovery row leaves the per-orb fields at their defaults, the per-orb
/// row leaves the discovery fields `null` (the orb is the request's subject,
/// and the per-orb read has no waiting fact) — and [toJson] omits the
/// omitted ones, so each read keeps its pinned wire shape.
class OrbSessionRow {
  const OrbSessionRow({
    required this.session,
    this.orb,
    this.orbName,
    this.active = false,
    this.waiting = false,
    this.state = '',
    this.turns = 0,
    this.tokens = const OrbSessionTokens(input: 0, output: 0, reasoning: 0),
  });

  /// The session id (`ses_…`) — the `orb_session` the message and answer
  /// tools take, and the per-orb list's row key.
  final String session;

  /// The orb id the session lives on (`ocb.id`).
  final String? orb;

  /// The orb's user-facing name (the orb list read), `null` when the list was
  /// unreadable at read time (docker down) — the id still names the orb.
  final String? orbName;

  /// Whether the session's turn is active (the service's active list).
  final bool active;

  /// Whether the session is waiting (a pending question form or permission).
  final bool waiting;

  /// The session's health word on its orb (issue #722): `running` (the
  /// service lists it active), `idle` (listed, no outcome yet), `settled`
  /// (its last turn carries an outcome), `dead` (the orb's service no longer
  /// has the session). `''` on a discovery row (the read has no per-session
  /// health fact — only the `active` / `waiting` booleans).
  final String state;

  /// The session's turn count (issue #722) — the `idle` markers its history
  /// holds (each closes a turn), plus one while the history ends on an open
  /// turn. `0` on a discovery row, and when the per-orb history cannot be
  /// read.
  final int turns;

  /// The session's token usage (input / output / reasoning billed) (issue
  /// #722). Zeroed on a discovery row and when the per-orb detail cannot be
  /// read (a dead session has none to read).
  final OrbSessionTokens tokens;

  /// The wire row. The session id ([session]) is always the `session` key
  /// (the unified id the `orb_message` / `orb_answer_question` tools target
  /// and the per-orb list reads back). [state] is the discriminator between
  /// the two reads: a **discovery** row (issue #726 — no per-orb health,
  /// [state] is `''`) carries the orb it lives on plus its [active] /
  /// [waiting] facts; a **per-orb** row (issue #722) carries its [state]
  /// health word, [turns] count, and [tokens] usage. Each endpoint keeps its
  /// pinned wire shape.
  Map<String, Object?> toJson() => {
    'session': session,
    if (state.isEmpty) ...{
      if (orb != null) 'orb': orb,
      if (orbName != null) 'orbName': orbName,
      'active': active,
      'waiting': waiting,
    } else ...{
      'state': state,
      'turns': turns,
      'tokens': tokens.toJson(),
    },
  };

  factory OrbSessionRow.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbSessionRow(
      session: map['session'] as String? ?? '',
      orb: map['orb'] as String?,
      orbName: map['orbName'] as String?,
      active: map['active'] == true,
      waiting: map['waiting'] == true,
      state: map['state'] as String? ?? '',
      turns: (map['turns'] as num?)?.toInt() ?? 0,
      tokens: OrbSessionTokens.fromJson(map['tokens']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrbSessionRow &&
      other.session == session &&
      other.orb == orb &&
      other.orbName == orbName &&
      other.active == active &&
      other.waiting == waiting &&
      other.state == state &&
      other.turns == turns &&
      other.tokens == tokens;

  @override
  int get hashCode =>
      Object.hash(session, orb, orbName, active, waiting, state, turns, tokens);

  @override
  String toString() =>
      'OrbSessionRow(session: $session, orb: $orb, '
      'orbName: $orbName, active: $active, waiting: $waiting, '
      'state: $state, turns: $turns, tokens: $tokens)';
}

/// One orb session's token usage (issue #722): the three billed-token fields
/// the per-orb session row carries (the detail read's `TokenUsage`, trimmed
/// to what the detail view shows).
class OrbSessionTokens {
  const OrbSessionTokens({
    required this.input,
    required this.output,
    required this.reasoning,
  });

  /// Input tokens billed.
  final int input;

  /// Output tokens billed.
  final int output;

  /// Reasoning tokens billed.
  final int reasoning;

  Map<String, Object?> toJson() => {
    'input': input,
    'output': output,
    'reasoning': reasoning,
  };

  factory OrbSessionTokens.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    return OrbSessionTokens(
      input: (map['input'] as num?)?.toInt() ?? 0,
      output: (map['output'] as num?)?.toInt() ?? 0,
      reasoning: (map['reasoning'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrbSessionTokens &&
      other.input == input &&
      other.output == output &&
      other.reasoning == reasoning;

  @override
  int get hashCode => Object.hash(input, output, reasoning);

  @override
  String toString() =>
      'OrbSessionTokens(input: $input, output: $output, '
      'reasoning: $reasoning)';
}
