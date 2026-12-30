// The shared orb task-contract fake (spec #617 finding F1, issue #619): the
// one scripted [OrbTaskContract] the six orb task-facing test files feed
// `OrbTaskService` with, replacing their per-file `_FakeOrbs` classes (each
// of which had to fake part of the 27-verb orb lifecycle surface — stop,
// delete, export, recover, the lifecycle pass — none of which the task
// module calls).
//
// Scriptable fields are the UNION of those fakes' field names, kept verbatim:
// a test keeps setting the exact field it sets today, and a test in one file
// can reach every other file's seam without a new fake. The dual-role tests
// (the ones that also feed `BridgeServer.start(orbs:)`, which stays typed on
// the `OrbService` concrete because the orb HTTP surface calls verbs outside
// the contract) subclass this fake and add the surface's own recording and
// stubs locally; the pure task-facing tests import this file as-is.
//
// Default behaviors satisfy every consumer without assertion changes. Two
// verbs carried divergent scripted behavior across the files and are unioned:
//
// - `wake`: the scripted [wakeResult] wins when set; otherwise the orb is
//   looked up in [listResult] (the lookup's answer, or a synthetic running
//   record for the id when the list carries none).
// - `remoteBranchTip`: the scripted [remoteBranchTipResult] (and, for the
//   push-verification file's `branchTip` name, [branchTip]) wins when set;
//   otherwise a verified sha is answered — the default a `succeeded` turn
//   settles through, which is what both shapes of consumer expected by
//   default.
//
// `lastPassword` answers [passwordTable] per-orb when a table is set (the
// #277 agreement scenarios drive the real `LiveOrbUpstreams` through it),
// else [passwordResult] — non-empty by default so a running, url-carrying
// orb passes the live-upstream gate.

import 'package:opencodebridge/bridge/orb/orb_task_contract.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/sessions/model/session.dart';

/// The remote tip a verified push answers by default: a 40-hex sha, so a
/// `succeeded` turn settles `succeeded` unless a test points the fake at
/// `null` (the branch not on the remote → `push_unverified`).
const String kDefaultRemoteTip = 'a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0';

/// The scripted [OrbTaskContract]: records its calls and returns the
/// scriptable fields' values. No `noSuchMethod` — every member is declared.
class OrbTaskContractFake implements OrbTaskContract {
  // --- list -------------------------------------------------------------

  List<OrbRecord> listResult = const [];
  Object? listError;
  bool? lastListIncludePr;

  /// The `includePr` flag the last `list` call carried (the endpoint fake's
  /// spelling of [lastListIncludePr] — both are recorded, both are read).
  bool? listIncludePr;

  /// The orb-side push-failed marker fed onto every listed row (the
  /// push-verification file's seam, fed the way the real composition adds
  /// it): `true` restamps each [listResult] row with `pushFailing`.
  bool pushFailing = false;

  // --- wake -------------------------------------------------------------

  /// The scripted wake answer (null = not scripted: the list lookup wins).
  OrbRecord? wakeResult;

  /// The id the last `wake` call ran for.
  String? wokenId;

  // --- create -----------------------------------------------------------

  OrbRecord? createResult;
  String? createProject;
  String? createName;
  String? createCheckout;
  String? createBase;
  String? createBranch;

  /// The image tag the last `create` call carried (issue #853): the preset
  /// image's tag when the spawn named an `image`, `null` on the default path.
  String? createImage;
  Object? createError;

  /// The scripted `create` result under the endpoint fake's spelling.
  OrbRecord? createRecord;

  // --- seedBranch -------------------------------------------------------

  String? seedBranchResult;
  Object? seedBranchError;
  (String, String, String)? seedBranchCall;

  /// The seed the last `seedBranch` call asked for (the spawn endpoint
  /// fake's spelling — [seedBranchCall].$2 carries the same fact).
  String? seedRequested;

  // --- createSessionOnOrb -----------------------------------------------

  Session? createSessionResult;
  String? createSessionOrbId;

  /// The orb id the last per-orb session create ran for, under the endpoint
  /// fake's spelling.
  String? sessionOrbId;

  int createSessionCalls = 0;

  /// A scripted session-create error (the endpoint fake's taxonomy
  /// scripting).
  Object? sessionError;

  // --- remoteBranchTip --------------------------------------------------

  /// The scripted tip when a test points the fake at one (issue #352's
  /// contract wording); `null` (the default) answers the verified-sha
  /// default — a test that wants the unverified case assigns `null`, which
  /// the scripted flag then honors over the default.
  String? get remoteBranchTipResult => _remoteBranchTipResult;
  String? _remoteBranchTipResult;
  set remoteBranchTipResult(String? value) {
    _remoteBranchTipResult = value;
    _remoteBranchTipScripted = true;
  }

  bool _remoteBranchTipScripted = false;

  /// The sha [remoteBranchTip] answers (the push-verification file's
  /// spelling of the same fact; assigning it scripts the answer — a
  /// scripted `null` wins over the verified default).
  String? get branchTip => _branchTip;
  String? _branchTip;
  set branchTip(String? value) {
    _branchTip = value;
    _branchTipScripted = true;
  }

  bool _branchTipScripted = false;

  /// Every `ls-remote` probe the settle made: (checkout, branch).
  final List<(String, String)> lsRemoteCalls = [];

  // --- containerState / stoppedMarker -----------------------------------

  String? containerStateResult = 'running';
  Object? containerStateError;
  Map<String, String?>? containerStateTable;

  /// The clean-stop marker the death gate reads (issue #496): `true` for a
  /// deliberate stop (work moved to the host, not a death). Default `false`.
  bool stoppedMarkerResult = false;
  Map<String, bool>? stoppedMarkerTable;

  // --- lastPassword -----------------------------------------------------

  /// The orb's current `server password` (spec §7.1): non-empty by default
  /// so a running, url-carrying orb passes the live-upstream gate (the
  /// missing-settle tests need a `reachable` orb — issue #276). A test can
  /// drop it to `null` to make the orb `unroutable`. [passwordTable] (set by
  /// the #277 contract scenarios) answers per-orb instead — an absent id has
  /// no password line yet.
  String? passwordResult = 'orb-secret';
  Map<String, String?>? passwordTable;

  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async {
    lastListIncludePr = includePr;
    listIncludePr = includePr;
    final error = listError;
    if (error != null) throw error;
    // The push-failed marker rides on the record (spec §2.7's badge), the
    // way the real composition adds it.
    return [
      for (final row in listResult)
        if (pushFailing && !row.pushFailing)
          OrbRecord(
            id: row.id,
            name: row.name,
            project: row.project,
            branch: row.branch,
            state: row.state,
            created: row.created,
            url: row.url,
            pr: row.pr,
            base: row.base,
            pushFailing: true,
            ghAuthFailed: row.ghAuthFailed,
            bootReason: row.bootReason,
          )
        else
          row,
    ];
  }

  @override
  Future<OrbRecord> wake(String id) async {
    wokenId = id;
    // Scripted result wins; else the list lookup (the union of the files'
    // two scripted behaviors — a test that scripts `wakeResult` keeps its
    // scripted answer, a test that presets only the list keeps its lookup).
    final scripted = wakeResult;
    if (scripted != null) return scripted;
    for (final row in listResult) {
      if (row.id == id) return row;
    }
    return _syntheticRunningOrb(id);
  }

  @override
  Future<OrbRecord> create({
    required String project,
    required String name,
    required String checkout,
    String? base,
    String? branch,
    String? image,
  }) async {
    createProject = project;
    createName = name;
    createCheckout = checkout;
    createBase = base;
    createBranch = branch;
    createImage = image;
    final error = createError;
    if (error != null) throw error;
    final scripted = createResult ?? createRecord;
    if (scripted == null) {
      throw StateError('OrbTaskContractFake.create: no createResult scripted');
    }
    return scripted;
  }

  @override
  Future<String?> seedBranch({
    required String project,
    required String seed,
    required String checkout,
  }) async {
    seedBranchCall = (project, seed, checkout);
    seedRequested = seed;
    final error = seedBranchError;
    if (error != null) throw error;
    return seedBranchResult;
  }

  @override
  Future<String?> remoteBranchTip(String checkout, String branch) async {
    lsRemoteCalls.add((checkout, branch));
    if (_branchTipScripted) return _branchTip;
    if (_remoteBranchTipScripted) return _remoteBranchTipResult;
    return kDefaultRemoteTip;
  }

  @override
  Future<Session> createSessionOnOrb(String id) async {
    createSessionCalls++;
    createSessionOrbId = id;
    sessionOrbId = id;
    final error = sessionError;
    if (error != null) throw error;
    final result = createSessionResult;
    if (result == null) {
      throw StateError(
        'OrbTaskContractFake.createSessionOnOrb: no createSessionResult '
        'scripted',
      );
    }
    // Every dispatch is a fresh session on the orb's service: the scripted
    // text/fields with a distinct id (issue #147's two-task tests).
    return Session(
      id: createSessionCalls == 1
          ? result.id
          : '${result.id}_$createSessionCalls',
      title: result.title,
      project: result.project,
      created: result.created,
      location: result.location,
      active: result.active,
      orb: result.orb,
    );
  }

  @override
  Future<String?> containerState(String id) async {
    final error = containerStateError;
    if (error != null) throw error;
    final table = containerStateTable;
    if (table != null) return table[id];
    return containerStateResult;
  }

  @override
  bool stoppedMarker(String id) {
    final table = stoppedMarkerTable;
    if (table != null) return table[id] ?? false;
    return stoppedMarkerResult;
  }

  @override
  Future<String?> lastPassword(String id) async =>
      passwordTable == null ? passwordResult : passwordTable![id];
}

/// A synthetic running record for an id the list does not carry — the wake
/// lookup's fallback (the answer-question fake's `orElse` shape), so a wake
/// of an unknown id still answers a running orb instead of throwing.
OrbRecord _syntheticRunningOrb(String id) => OrbRecord(
  id: id,
  name: 'worker',
  project: 'prj_1',
  branch: 'orb/$id',
  state: 'running',
  created: '2026-01-01T00:00:00.000Z',
  url: 'http://127.0.0.1:9999',
);
