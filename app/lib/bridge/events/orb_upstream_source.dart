/// The events domain's view of the orb upstream facts (v1.0.0 domain-based
/// rearchitecture, ticket #456, ADR-0010): the **contract** the events
/// composite (and the sessions composite) read the running-orb descriptors
/// and reachability verdicts through, so the events domain depends on the orb
/// domain's *contract* — not the orb domain's implementation — and the
/// inter-domain dependency graph stays acyclic.
///
/// This file holds the shared contract types only. The contract's producer —
/// the source over the real host, the reachability gate, and the
/// composition-root wiring — is the orb domain's (issue #274/§7.1/§7.2/§7.3),
/// owned by `../orb/orb_upstreams.dart` and implemented there; the orb
/// domain's phase (#460) keeps that implementation. The events composite
/// takes an [OrbUpstreamSource] (injected by the composition root) and never
/// reaches into the orb domain's [LiveOrbUpstreams].
library;

import '../../orbs/model/orb.dart';
import '../../orbs/model/orb_state_machine.dart';

/// One reachable orb's descriptor (spec §7.1): the per-orb service URL
/// with the password its current boot logged.
///
/// The URL is the running record's ephemeral url — the list derives it
/// from the port mapping (spec §2.9), and this value reads it off the
/// record; it does not re-derive the mapping. The password is the last
/// `server password` line of the orb's container log (spec §7.1: every
/// start/respawn mints a fresh one — the last line wins).
///
/// The value is the gate's **answer**: it is only constructed through the
/// [OrbUpstream.reachable] predicate (running + non-empty url + a password
/// line in the log). A record that does not pass the gate has no
/// descriptor at all — there is no "upstream without a password" value.
class OrbUpstream {
  const OrbUpstream._({
    required this.id,
    required this.url,
    required this.password,
  });

  /// The single reachability gate (spec §7.1/§7.2/§7.3 — one predicate,
  /// read by every consumer): a descriptor exists only for a **running**
  /// orb whose record carries a **non-empty** ephemeral url and whose
  /// container log already carries a `server password` line ([password]
  /// non-`null` and non-empty). Everything else — stopped, booting, broken,
  /// url-less, no password line yet — has no upstream.
  ///
  /// [state] is the composed record string: only the `running` base passes
  /// — a `preparing`/`stopped`/`cleanup_pending`/`broken:*`/`orphan`
  /// record has no upstream whatever else it carries.
  static OrbUpstream? reachable({
    required String id,
    required String? state,
    required String? url,
    required String? password,
  }) {
    if (state == null || !OrbState.parse(state).isRunning) return null;
    if (url == null || url.isEmpty) return null;
    if (password == null || password.isEmpty) return null;
    return OrbUpstream._(id: id, url: url, password: password);
  }

  /// The orb id (the label `ocb.id`; the routing table's key).
  final String id;

  /// The service URL (`http://127.0.0.1:<ephemeral-port>`, spec §7.1).
  final String url;

  /// The service password: the last `server password` line of the orb's
  /// container log (spec §7.1).
  final String password;

  /// The `(url, password)` key the composites reconcile on (spec §7.2/§7.3):
  /// a respawn's new port/password changes it, which is what replaces a
  /// stale upstream client.
  String get key => '$url|$password';

  @override
  bool operator ==(Object other) =>
      other is OrbUpstream &&
      other.id == id &&
      other.url == url &&
      other.password == password;

  @override
  int get hashCode => Object.hash(OrbUpstream, id, url, password);

  @override
  String toString() => 'OrbUpstream($id, $url)';
}

/// The per-orb reachability verdict the composites' 404 handling and the
/// task service's missing-read window read (issue #211/#276): for one orb,
/// what does a composite 404 mean **right now**?
///
/// - [reachable]: the orb passes the gate — the composite has an upstream
///   for it, so a session it 404s is a gone one (a meaningful 404).
/// - [unroutable]: the orb is in a readable list but has no upstream —
///   booting (its `server password` line has not landed yet), stopped,
///   broken, or url-less. The composite has no upstream for it and the
///   read fell back to the host, which cannot know the orb session — the
///   404 is "not routable yet", not "session gone".
/// - [gone]: the list is readable and the orb is absent from it (deleted
///   out from under the reader): its in-orb sessions are lost with it —
///   the 404 is the truth.
/// - [unknown]: the list itself cannot be read (docker down): the composite
///   degrades host-only and nothing may be concluded — neither "upstream
///   exists" nor "session gone". A degraded read must never settle.
///
/// The two consumers' answers for a verdict are ONE shared derivation,
/// owned here ([UpstreamVerdictAgreement]): the sessions composite's
/// routing answer ("does the composite have a live upstream for the
/// orb?") and the task service's 404-conclusiveness answer ("is a 404
/// from the composite conclusive for the orb?"). Both are consequences of
/// the single [OrbUpstream.reachable] gate this verdict is computed from,
/// and they are deliberately **not** identical: [gone] is conclusive for
/// the task (the orb was deleted out from under it — its sessions are
/// lost with it) even though the composite has no live upstream for it,
/// and [reachable] is the only verdict with a live upstream. The
/// structural contract (issue #277, `orb_upstream_contract.dart`)
/// asserts both consumers' answers equal this derivation for every
/// scenario, so a change to the gate moves every consumer's answer
/// together, not independently.
enum UpstreamVerdict {
  /// The orb passes the reachability gate: an upstream exists, and a 404
  /// for one of its sessions is conclusive.
  reachable,

  /// The orb is in the readable list but has no upstream (not running, no
  /// url, or no password line yet): a 404 is the host fallback, not proof
  /// of a lost session — inconclusive.
  unroutable,

  /// The orb is absent from a readable list: its sessions are gone with it
  /// — the 404 is conclusive.
  gone,

  /// The orb list cannot be read (docker down): no conclusion of any kind
  /// — the degraded host-only answer is inconclusive.
  unknown,
}

/// The agreement (issue #277): the ONE shared derivation from a
/// [UpstreamVerdict] to the two consumers' answers — the sessions
/// composite's routing answer (spec §7.2) and the task service's
/// 404-conclusiveness answer (issue #211/#276).
///
/// Both answers are consequences of the single [OrbUpstream.reachable]
/// gate the verdict is computed from, never independently re-derived:
/// each consumer *asks* the module ([OrbUpstreamSource.live] /
/// [OrbUpstreamSource.verdict]) and reads its answer off this derivation.
/// A consumer that re-derived either answer from its own comparison would
/// drift from the other the moment the gate changed — the per-consumer
/// drift issue #274 deleted. The structural contract
/// (`test/bridge/orb/orb_upstream_contract.dart`, issue #277) drives both
/// consumers through every [UpstreamVerdict] scenario and asserts their
/// answers equal this derivation, so the agreement is pinned, not
/// assumed.
///
/// The two answers are deliberately **not** identical:
/// [UpstreamVerdict.gone] is conclusive for the task (the orb was deleted
/// out from under it — its in-orb sessions are lost with it) even though
/// the composite has no live upstream for it; and
/// [UpstreamVerdict.reachable] is the only verdict with a live upstream.
extension UpstreamVerdictAgreement on UpstreamVerdict {
  /// The sessions composite's routing answer for this verdict (spec §7.2):
  /// does the composite have a live upstream for the orb? Only
  /// [UpstreamVerdict.reachable] — the gate's sole in row — has one:
  /// [UpstreamVerdict.unroutable] (in a readable list, no upstream),
  /// [UpstreamVerdict.gone] (absent from a readable list), and
  /// [UpstreamVerdict.unknown] (the list unreadable — a degraded read must
  /// never claim an upstream exists) all have none.
  bool get hasLiveUpstream => this == UpstreamVerdict.reachable;

  /// The task service's 404-conclusiveness answer for this verdict
  /// (issue #211/#276): is a 404 from the composite conclusive for the
  /// orb — is its missing session actually gone?
  ///
  /// - [UpstreamVerdict.reachable] — the composite has an upstream for the
  ///   orb, so a session it 404s is a gone one: **conclusive**.
  /// - [UpstreamVerdict.gone] — the orb is absent from a readable list
  ///   (deleted out from under the reader): its in-orb sessions are lost
  ///   with it, the 404 is the truth: **conclusive**.
  /// - [UpstreamVerdict.unroutable] — the orb is in the readable list but
  ///   has no upstream (still booting, stopped, broken, url-less, no
  ///   password line yet): the read fell back to a host that cannot know
  ///   the orb session — the 404 is "not routable yet," not "session
  ///   gone": **inconclusive**.
  /// - [UpstreamVerdict.unknown] — the list cannot be read (docker down):
  ///   the composite degrades host-only and nothing may be concluded:
  ///   **inconclusive** (one fact, one conclusion — a degraded read must
  ///   never settle a mid-flight task `failed`).
  bool get missingReadConclusive => switch (this) {
    UpstreamVerdict.reachable || UpstreamVerdict.gone => true,
    UpstreamVerdict.unroutable || UpstreamVerdict.unknown => false,
  };
}

/// The live-upstream facts (issue #274: one producer, read by every
/// consumer): where the running orb list and each orb's current password
/// come from.
///
/// - [live] — the live upstream set with credentials: every running orb
///   that passes the single gate, with its url and password.
/// - [verdict] — the per-orb conclusiveness fact: "is a 404 from the
///   composite meaningful for [orbId] right now?" / "do you have an
///   upstream for it right now?", answered by the same gate.
/// - [records] — the raw running-orb list, un-gated: for a consumer that
///   needs the list itself (the events composite's boot-retry check,
///   issue #278), not the gate's answer for it.
///
/// The list read may throw when docker is down (the composites' own
/// degradation contract, spec §7.2): the source translates that into an
/// empty [live] set, [UpstreamVerdict.unknown], and a `null` [records] —
/// the failure never escapes a read through this module, and a degraded
/// read never claims an upstream exists or a session is gone.
///
/// This is the **contract** the events and sessions composites take
/// (injected by the composition root); the orb domain's
/// `LiveOrbUpstreams` is the implementation (issue #274/#278).
abstract class OrbUpstreamSource {
  /// Every reachable orb right now, with its descriptor (url + password).
  /// Empty — never throwing — when the list cannot be read.
  Future<List<OrbUpstream>> live();

  /// The per-orb reachability verdict for [orbId] (see [UpstreamVerdict]).
  /// [UpstreamVerdict.unknown] — never a throw — when the list cannot be
  /// read.
  Future<UpstreamVerdict> verdict(String orbId);

  /// The raw running-orb list (labels; `url` only for a running orb),
  /// un-gated — `null` when it cannot be read (docker down). The
  /// degradation is a value here, not an escape.
  Future<List<OrbRecord>?> records();
}
