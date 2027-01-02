import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/bridge/events/bridge_event.dart';
import 'package:opencodebridge/core/app/app_providers.dart';
import 'package:opencodebridge/core/ui/components/app_card.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/orbs/orbs_providers.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/orbs/model/orb_catalogue.dart';
import 'package:opencodebridge/orbs/model/orb_preset.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/orbs/model/project.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/orbs/presentation/orb_card.dart';
import 'package:opencodebridge/orbs/presentation/orbs_tab.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _project = Project(id: 'p1', name: 'app', canonical: '/code/app');

/// The project **without** an image default the invitation lists (issue
/// #872): its default preset name is unset — the invitation state (the
/// bridge answers `preset: null` for it).
const _projectNoDefault = Project(
  id: 'p2',
  name: 'docs',
  canonical: '/code/docs',
);

/// The project **with** an image default (issue #872): not listed by the
/// invitation — the invitation only names projects lacking one.
const _projectWithDefault = Project(
  id: 'p3',
  name: 'site',
  canonical: '/code/site',
);

const _running = OrbRecord(
  id: 'orb_1',
  name: 'api',
  project: 'p1',
  branch: 'orb/orb_1',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
);

const _preparing = OrbRecord(
  id: 'orb_2',
  name: 'worker',
  project: 'p1',
  branch: 'orb/orb_2',
  state: 'preparing:cloning',
  created: '2025-01-01T00:00:00Z',
);

const _stopped = OrbRecord(
  id: 'orb_3',
  name: 'stalled',
  project: 'p1',
  branch: 'orb/orb_3',
  state: 'stopped',
  created: '2025-01-01T00:00:00Z',
);

const _brokenWorkspace = OrbRecord(
  id: 'orb_4',
  name: 'wrecked',
  project: 'p1',
  branch: 'orb/orb_4',
  state: 'broken:workspace',
  created: '2025-01-01T00:00:00Z',
);

const _brokenState = OrbRecord(
  id: 'orb_5',
  name: 'hollowed',
  project: 'p1',
  branch: 'orb/orb_5',
  state: 'broken:state',
  created: '2025-01-01T00:00:00Z',
);

const _brokenShell = OrbRecord(
  id: 'orb_8',
  name: 'mute',
  project: 'p1',
  branch: 'orb/orb_8',
  state: 'broken:shell',
  created: '2025-01-01T00:00:00Z',
  bootReason:
      'FATAL: no usable shell — the agent could not run a command — '
      'shell: tried sh -c \'printf ok\' — shell: exit 127',
);

const _orphan = OrbRecord(
  id: 'orb_6',
  name: 'ghost',
  project: 'p1',
  branch: 'orb/orb_6',
  state: 'orphan',
  created: '2025-01-01T00:00:00Z',
);

const _cleanupPending = OrbRecord(
  id: 'orb_7',
  name: 'dirty',
  project: 'p1',
  branch: 'orb/orb_7',
  state: 'cleanup_pending:uncommitted work',
  created: '2025-01-01T00:00:00Z',
);

const _prOpen = OrbRecord(
  id: 'orb_8',
  name: 'proposed',
  project: 'p1',
  branch: 'orb/orb_8',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
  pr: OrbPr(state: 'open', url: 'https://github.com/o/r/pull/7'),
);

const _prMerged = OrbRecord(
  id: 'orb_9',
  name: 'landed',
  project: 'p1',
  branch: 'orb/orb_9',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
  pr: OrbPr(state: 'merged', url: 'https://github.com/o/r/pull/8'),
);

/// The record the wizard's create produces (the id the bridge mints).
const _workerRecord = OrbRecord(
  id: 'orb_new',
  name: 'worker',
  project: 'p1',
  branch: 'orb/orb_new',
  state: 'running',
  created: '2025-01-03T00:00:00Z',
);

/// A running orb whose post-commit push to the remote fails (issue #120):
/// the branch never reaches the remote, and the card surfaces it.
const _pushFailing = OrbRecord(
  id: 'orb_12',
  name: 'drifting',
  project: 'p1',
  branch: 'orb/orb_12',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
  pushFailing: true,
);

/// A running orb whose gh credentials could not be staged (issue #145): the
/// agent's every `gh` API call would answer 401 — the card says why.
const _ghAuthFailing = OrbRecord(
  id: 'orb_13',
  name: 'unauthenticated',
  project: 'p1',
  branch: 'orb/orb_13',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
  ghAuthFailed: 'The token in default is invalid.',
);

/// A running orb created from the `web-stack` image preset (spec #846,
/// issue #853): the bridge recorded the preset image's tag as the
/// `ocb.image` label at create — the card's provenance line reads it and
/// shows the preset name the tag carries.
const _presetImageOrb = OrbRecord(
  id: 'orb_20',
  name: 'built',
  project: 'p1',
  branch: 'orb/orb_20',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
  image: 'orb:web-stack-abc123def456',
);

/// A legacy orb kept on the retired all-in-one image (GLOSSARY: Legacy
/// image, spec #846): its create named no image, so no `ocb.image` label
/// was recorded — the card's provenance line says `legacy image`.
const _legacyOrb = OrbRecord(
  id: 'orb_21',
  name: 'kept',
  project: 'p1',
  branch: 'orb/orb_21',
  state: 'running',
  created: '2025-01-01T00:00:00Z',
);

const _sessionA = Session(
  id: 'ses_1',
  title: 'a',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 100,
  location: '/code/app',
  active: false,
  orb: 'orb_1',
);

const _sessionB = Session(
  id: 'ses_2',
  title: 'b',
  project: SessionProject(id: 'p1', name: 'app'),
  created: 200,
  location: '/code/app',
  active: false,
  orb: 'orb_1',
);

/// The stored image presets the section lists (issue #865): a
/// catalogue-composed row (toolchains, services, packages, sources) and a
/// bare one (no picks at all).
const _webStackPreset = OrbPresetRecord(
  name: 'web-stack',
  toolchains: ['node', 'flutter'],
  services: ['postgres'],
  packages: ['curl'],
  sources: ['deb https://packages.example.com/debian'],
);

const _barePreset = OrbPresetRecord(name: 'bare');

/// A preset an image default references (issue #864/#866): the row carries
/// its usedBy — the delete surface's warning and the section's reference
/// line read it.
const _referencedPreset = OrbPresetRecord(
  name: 'web-stack',
  toolchains: ['node'],
  usedBy: ['p1', 'p2'],
);

/// The Catalogue rows the form's pick chips render from (issue #900): the
/// names the CRUD tests pick (node, flutter, python, postgres) at the
/// catalogue's pins (the #869 fixture's idiom) — toolchains first, then
/// services, the catalogue's order.
const _formCatalogueRows = [
  OrbCatalogueRow(
    name: 'node',
    kind: OrbCatalogueKind.toolchain,
    version: '22.14.0',
  ),
  OrbCatalogueRow(
    name: 'flutter',
    kind: OrbCatalogueKind.toolchain,
    version: '3.50.1',
  ),
  OrbCatalogueRow(
    name: 'python',
    kind: OrbCatalogueKind.toolchain,
    version: '3.13.18+20261215',
  ),
  OrbCatalogueRow(
    name: 'postgres',
    kind: OrbCatalogueKind.service,
    version: '16',
  ),
];

/// A scripted [OrbsRepository] for the tab tests (no real bridge).
class _FakeOrbsRepository extends OrbsRepository {
  _FakeOrbsRepository({this.orbs = const []})
    : super(Uri.parse('http://bridge.test/'));

  final List<OrbRecord> orbs;

  Object? listError;

  /// The record [create] answers with (a sensible default otherwise).
  OrbRecord? created;

  Object? createError;

  /// When set, [create] waits for it before answering — the "close the
  /// sheet mid-boot" tests keep the boot in flight.
  Completer<void>? createGate;

  Object? rebuildError;

  /// The (issue #879) rebuild script: the tags [rebuildImage] answers —
  /// every preset's expected image, rebuilt on demand.
  List<String> rebuildTags = const ['orb:abc123'];

  /// The (issue #934) orphan-image scripts: the orphan set [orphanImages]
  /// answers, the deleted tags [cleanupOrphanImages] answers, the errors
  /// the two throw, and the calls they record (the confirmed tag lists).
  List<OrbOrphanImage> orphanImagesResult = const [];
  List<String> cleanupDeletedResult = const [];
  Object? orphanScanError;
  Object? orphanCleanupError;
  var orphanScanCalls = 0;
  final List<List<String>> cleanupCalls = [];
  Object? deleteError;

  /// The (issue #97) lifecycle scripts: errors, gates, and the wake/session
  /// records.
  Object? stopError;
  Completer<void>? stopGate;
  Object? wakeError;
  Completer<void>? wakeGate;
  OrbRecord? wakeRecord;
  Object? newSessionError;
  Completer<void>? newSessionGate;
  Session? newSessionRecord;

  /// The (issue #722) session-list script: the rows [sessionsForOrb] answers,
  /// the error it throws, and the orb ids it was called with.
  List<OrbSessionRow> sessionRows = const [];
  Object? sessionsError;
  final List<String> sessionIds = [];

  /// The (issue #98) exit-path scripts: the per-orb update and the
  /// force delete.
  Object? updateError;
  Completer<void>? updateGate;
  OrbRecord? updateRecord;
  Object? forceDeleteError;
  Completer<void>? forceDeleteGate;

  /// The broken-orb fresh-state script (issue #102).
  Object? freshStateError;
  OrbRecord? freshStateRecord;

  /// The (issue #865) preset-list script: the rows [listPresets] answers,
  /// the error it throws, and the call count. Growable: the (issue #866)
  /// CRUD scripts mutate it so the reload answers the changed tier.
  List<OrbPresetRecord> presets = <OrbPresetRecord>[];
  Object? presetsError;
  var listPresetsCalls = 0;

  /// The (issue #866) preset CRUD scripts: the errors the write methods
  /// throw and the calls they record. The fakes mutate [presets] so the
  /// reload after a mutation answers the changed tier.
  Object? createPresetError;
  Object? editPresetError;
  Object? deletePresetError;
  final List<OrbPresetRecord> createdPresets = [];
  final List<OrbPresetRecord> editedPresets = [];
  final List<String> deletedPresets = [];

  /// The (issue #935) eager-build scripts: the status rows
  /// [presetBuildStatus] answers (the surface's `{"builds": […]}`), the
  /// error it throws, and the read count. [buildsOnMutation] makes
  /// [createPreset]/[editPreset] flip the tier to a **building** row for
  /// the mutated preset — the bridge's fire-and-forget kick the real
  /// surface answers — and [kickedBuilds] records the names they kicked.
  /// A test flips [presetBuilds] back (empty, or a settled row) to settle
  /// the poll.
  List<OrbPresetBuildStatus> presetBuilds = <OrbPresetBuildStatus>[];
  Object? presetBuildStatusError;
  var presetBuildStatusCalls = 0;
  bool buildsOnMutation = false;
  final List<String> kickedBuilds = [];

  /// The (issue #872) image-default script: the stored defaults the
  /// invitation section reads — a project the map names has a default; a
  /// project absent from it has none (the bridge answers `preset: null`,
  /// the invitation state). Mutable in place: a test that configures a
  /// default and reloads sees the changed tier.
  Map<String, String> imageDefaults = {};
  Object? imageDefaultError;
  final List<String> imageDefaultIds = [];

  /// The (issue #874) bind script: the (project, preset) pairs the gate's
  /// wizard confirms over ([setImageDefault] records them). The bind
  /// mutates [imageDefaults] in place — the gate's next read answers the
  /// configured default, exactly as the bridge's store does.
  final List<(String, String)> binds = [];

  /// The (issue #874) wizard's composition reads and the (issue #900)
  /// preset form's pick chips: the catalogue rows and the detected stacks
  /// they answer — empty by default (both degrade to an empty composition /
  /// chip area), scripted per test so no test reaches a real bridge.
  List<OrbCatalogueRow> catalogue = const [];
  List<OrbStackRow> stacks = const [];

  /// The (issue #892) wizard's detection project: the ids [listStacks]
  /// was called with — the create-orb gate passes the create's pick
  /// (#874), the invitation's row action passes its row's project (#892).
  final List<String> stackProjectIds = [];

  var listCalls = 0;
  final List<bool> listIncludePr = [];
  final List<(String, String)> createdRequests = [];
  var rebuildCalls = 0;
  final List<String> deleted = [];
  final List<String> stopped = [];
  final List<String> woken = [];
  final List<String> newSessions = [];
  final List<String> updated = [];
  final List<(String, bool)> forceDeleted = [];
  final List<String> freshStarted = [];

  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async {
    listCalls++;
    listIncludePr.add(includePr);
    final error = listError;
    if (error is Object) throw error;
    return orbs;
  }

  @override
  Future<OrbRecord> create(String projectId, String name) async {
    createdRequests.add((projectId, name));
    final gate = createGate;
    if (gate != null) await gate.future;
    final error = createError;
    if (error is Object) throw error;
    final record = created;
    if (record != null) return record;
    return OrbRecord(
      id: 'orb_new',
      name: name,
      project: projectId,
      branch: 'orb/orb_new',
      state: 'running',
      created: '2025-01-03T00:00:00Z',
    );
  }

  @override
  Future<List<String>> rebuildImage() async {
    rebuildCalls++;
    final error = rebuildError;
    if (error is Object) throw error;
    return rebuildTags;
  }

  @override
  Future<List<OrbOrphanImage>> orphanImages() async {
    orphanScanCalls++;
    final error = orphanScanError;
    if (error is Object) throw error;
    return orphanImagesResult;
  }

  @override
  Future<List<String>> cleanupOrphanImages(List<String> tags) async {
    cleanupCalls.add(List.of(tags));
    final error = orphanCleanupError;
    if (error is Object) throw error;
    return cleanupDeletedResult;
  }

  @override
  Future<void> deleteOrphan(String id) async {
    final error = deleteError;
    if (error is Object) throw error;
    deleted.add(id);
  }

  @override
  Future<void> delete(String id, {bool force = false}) async {
    final gate = forceDeleteGate;
    if (gate != null) await gate.future;
    final error = forceDeleteError;
    if (error is Object) throw error;
    forceDeleted.add((id, force));
  }

  @override
  Future<OrbRecord> update(String id) async {
    final gate = updateGate;
    if (gate != null) await gate.future;
    final error = updateError;
    if (error is Object) throw error;
    updated.add(id);
    final record = updateRecord;
    if (record != null) return record;
    return OrbRecord(
      id: id,
      name: 'updated',
      project: 'p1',
      branch: 'orb/$id',
      state: 'running',
      created: '2025-01-03T00:00:00Z',
    );
  }

  @override
  Future<void> stop(String id) async {
    final gate = stopGate;
    if (gate != null) await gate.future;
    final error = stopError;
    if (error is Object) throw error;
    stopped.add(id);
  }

  @override
  Future<OrbRecord> wake(String id) async {
    final gate = wakeGate;
    if (gate != null) await gate.future;
    final error = wakeError;
    if (error is Object) throw error;
    woken.add(id);
    final record = wakeRecord;
    if (record != null) return record;
    return OrbRecord(
      id: id,
      name: 'woken',
      project: 'p1',
      branch: 'orb/$id',
      state: 'running',
      created: '2025-01-03T00:00:00Z',
    );
  }

  @override
  Future<Session> createSessionOnOrb(String id) async {
    final gate = newSessionGate;
    if (gate != null) await gate.future;
    final error = newSessionError;
    if (error is Object) throw error;
    newSessions.add(id);
    final record = newSessionRecord;
    if (record != null) return record;
    return const Session(
      id: 'ses_orb_new',
      title: 'new on orb',
      project: SessionProject(id: 'p1', name: 'app'),
      created: 300,
      location: '/workspace',
      active: false,
    );
  }

  @override
  Future<OrbRecord> startWithFreshState(String id) async {
    final error = freshStateError;
    if (error is Object) throw error;
    freshStarted.add(id);
    final record = freshStateRecord;
    if (record != null) return record;
    return OrbRecord(
      id: id,
      name: 'fresh',
      project: 'p1',
      branch: 'orb/$id',
      state: 'running',
      created: '2025-01-04T00:00:00Z',
    );
  }

  @override
  Future<List<OrbSessionRow>> sessionsForOrb(String id) async {
    sessionIds.add(id);
    final error = sessionsError;
    if (error is Object) throw error;
    return sessionRows;
  }

  @override
  Future<List<OrbPresetRecord>> listPresets() async {
    listPresetsCalls++;
    final error = presetsError;
    if (error is Object) throw error;
    return presets;
  }

  @override
  Future<List<OrbPresetBuildStatus>> presetBuildStatus() async {
    presetBuildStatusCalls++;
    final error = presetBuildStatusError;
    if (error is Object) throw error;
    return presetBuilds;
  }

  @override
  Future<OrbPresetRecord> createPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    final error = createPresetError;
    if (error is Object) throw error;
    final record = OrbPresetRecord(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    createdPresets.add(record);
    presets.add(record);
    if (buildsOnMutation) {
      // The bridge's kick (issue #935): the create started the preset's
      // eager image build — the surface answers it in flight until it
      // settles.
      kickedBuilds.add(name);
      presetBuilds = [
        OrbPresetBuildStatus(
          preset: name,
          state: OrbPresetBuildStatus.building,
        ),
      ];
    }
    return record;
  }

  @override
  Future<OrbPresetRecord> editPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    final error = editPresetError;
    if (error is Object) throw error;
    final record = OrbPresetRecord(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    editedPresets.add(record);
    final index = presets.indexWhere((preset) => preset.name == name);
    if (index >= 0) {
      presets[index] = record;
    } else {
      presets.add(record);
    }
    if (buildsOnMutation) {
      // The bridge's kick (issue #935): the edit replaced the descriptor,
      // so the moved tag's build is in flight from the kick.
      kickedBuilds.add(name);
      presetBuilds = [
        OrbPresetBuildStatus(
          preset: name,
          state: OrbPresetBuildStatus.building,
        ),
      ];
    }
    return record;
  }

  @override
  Future<OrbPresetDeleteResult> deletePreset(String name) async {
    final error = deletePresetError;
    if (error is Object) throw error;
    deletedPresets.add(name);
    presets.removeWhere((preset) => preset.name == name);
    return OrbPresetDeleteResult(name: name);
  }

  @override
  Future<String?> imageDefault(String projectId) async {
    imageDefaultIds.add(projectId);
    final error = imageDefaultError;
    if (error is Object) throw error;
    return imageDefaults[projectId];
  }

  @override
  Future<void> setImageDefault(String projectId, String preset) async {
    binds.add((projectId, preset));
    imageDefaults[projectId] = preset;
  }

  @override
  Future<List<OrbCatalogueRow>> listCatalogue() async {
    return catalogue;
  }

  @override
  Future<List<OrbStackRow>> listStacks(String projectId) async {
    stackProjectIds.add(projectId);
    return stacks;
  }
}

/// A scripted [SessionsRepository] for the tab tests (no real bridge): the
/// per-card session count and the wizard's project picker.
class _FakeSessionsRepository extends SessionsRepository {
  _FakeSessionsRepository({
    this.rows = const [],
    this.projectsResult = const [],
  }) : super(Uri.parse('http://bridge.test/'));

  final List<Session> rows;
  final List<Project> projectsResult;

  Object? listError;
  Object? projectsError;
  var listCalls = 0;

  @override
  Future<List<Session>> list() async {
    listCalls++;
    final error = listError;
    if (error is Object) throw error;
    return rows;
  }

  @override
  Future<List<Project>> projects() async {
    final error = projectsError;
    if (error is Object) throw error;
    return projectsResult;
  }

  // The endpoints the opened structured view fetches (issue #97's New
  // session): not scripted here — the view's error state stands in for them,
  // no real bridge is reached.
  @override
  Future<SessionDetail> getDetail(String id) async {
    throw const SessionsRepositoryError(502, 'not scripted');
  }

  @override
  Future<List<SessionMessage>> getMessages(String id) async {
    throw const SessionsRepositoryError(502, 'not scripted');
  }

  @override
  Future<List<PermissionRequest>> getPermissions(String id) async {
    throw const SessionsRepositoryError(502, 'not scripted');
  }

  @override
  Future<List<QuestionForm>> getQuestions(String id) async {
    throw const SessionsRepositoryError(502, 'not scripted');
  }
}

/// A scripted [EventSource] for the tab tests (no real SSE connection).
class _FakeEventsSource implements EventSource {
  final _controller = StreamController<BridgeEvent>.broadcast();
  final _gaps = StreamController<SessionGap>.broadcast();

  @override
  Stream<BridgeEvent> get events => _controller.stream;

  @override
  Stream<SessionGap> get gaps => _gaps.stream;

  @override
  Stream<void> get reconnected => const Stream.empty();

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {
    await _controller.close();
    await _gaps.close();
  }

  @override
  Future<void> reconnect() async {}

  /// One line of an orb's boot log onto the stream (spec §8).
  void emitOrbBoot(String id, String line) {
    _controller.add(
      BridgeEvent(
        id: 'evt',
        created: 0,
        type: BridgeEventType.orbBoot,
        data: {'id': id, 'line': line},
      ),
    );
  }
}

Future<
  ({
    _FakeOrbsRepository orbs,
    _FakeSessionsRepository sessions,
    _FakeEventsSource events,
  })
>
_pumpTab(
  WidgetTester tester, {
  List<OrbRecord> orbs = const [],
  List<Session> sessionRows = const [],
  List<Project> projects = const [],
  List<OrbPresetRecord> presets = const [],
  List<OrbPresetBuildStatus> presetBuilds = const [],
  List<OrbCatalogueRow> catalogue = const [],
  Map<String, String> imageDefaults = const {},
  Object? imageDefaultError,
  _FakeEventsSource? events,
  Object? listError,
  Object? projectsError,
  Object? presetsError,
  SettingsRepository? settings,
}) async {
  final orbsClient = _FakeOrbsRepository(orbs: List<OrbRecord>.of(orbs));
  orbsClient.listError = listError;
  orbsClient.presets = List<OrbPresetRecord>.of(presets);
  orbsClient.presetsError = presetsError;
  // The (issue #935) eager-build script: the status rows the surface
  // answers on load (empty by default — no indicator), seeded per test.
  orbsClient.presetBuilds = List<OrbPresetBuildStatus>.of(presetBuilds);
  // The (issue #900) form's pick chips read the Catalogue through the same
  // fake tier: seeded per test, empty by default (the chip area degrades).
  orbsClient.catalogue = List<OrbCatalogueRow>.of(catalogue);
  // The (issue #872) image-default script: the stored defaults the
  // invitation section reads (a project absent from the map has none).
  orbsClient.imageDefaults = Map<String, String>.of(imageDefaults);
  orbsClient.imageDefaultError = imageDefaultError;
  final sessionsClient = _FakeSessionsRepository(
    rows: List<Session>.of(sessionRows),
    projectsResult: List<Project>.of(projects),
  );
  sessionsClient.projectsError = projectsError;
  final eventsSource = events ?? _FakeEventsSource();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        orbsProvider.overrideWithValue(orbsClient),
        eventsSourceProvider.overrideWithValue(eventsSource),
        // The structured view the tab opens reads its repository through the
        // app-level [sessionsProvider] (ADR-0011: the old `client:` constructor
        // arg of the panel is gone); seed it with the same fake the tab uses,
        // the way the app root seeds it at the bridge base.
        sessionsProvider.overrideWithValue(sessionsClient),
        // The locale the section renders in (issue #865): the app root seeds
        // the persisted settings; a test seeds its own.
        if (settings != null) appSettingsProvider.overrideWithValue(settings),
      ],
      child: const MaterialApp(home: Scaffold(body: OrbsTab())),
    ),
  );
  await tester.pump();
  return (orbs: orbsClient, sessions: sessionsClient, events: eventsSource);
}

/// Whether a form pick chip renders selected (issue #900): the FilterChip's
/// selected state — the edit pre-check and the human's picks both assert
/// through it (the wizard tests' `_chipSelected` idiom).
bool _chipSelected(WidgetTester tester, String name) => tester
    .widget<FilterChip>(find.byKey(ValueKey('preset-form-chip-$name')))
    .selected;

/// The FAB opens the wizard's sheet: the sheet slides in over the default
/// 250 ms bottom-sheet animation, so the clock has to advance past it
/// (plain pumps keep `animationValue` at 0 and the sheet stays below the
/// viewport). The project list then lands on one more frame — the fake's
/// fetch is a microtask.
Future<void> _openWizard(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('orbs-fab')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// The invitation's tutorial trigger (issue #873) opens the surface: the
/// centered dialog (#901) opens over the route's default 150 ms animation,
/// so the clock has to advance past it — the same pattern as [_openWizard].
Future<void> _openTutorial(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('invitation-tutorial-trigger')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// The invitation row's wizard action (issue #892) opens the preset
/// wizard over the row's project: the row stands below the grid (issue
/// #917 moved the invitation under it), so it can sit below the fold —
/// re-center it in the scrollable first (`alignment: 0.5`; the default
/// 0.0 pins the leading edge while the tap aims at the center), pump the
/// new layout, then tap. The centered dialog (#901) opens over the
/// route's default 150 ms animation — the same pattern as [_openWizard].
Future<void> _openInvitationWizard(
  WidgetTester tester,
  String projectId,
) async {
  final wizard = find.byKey(ValueKey('invitation-wizard-$projectId'));
  await Scrollable.ensureVisible(tester.element(wizard), alignment: 0.5);
  await tester.pump();
  await tester.tap(wizard);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// The configured card's Change action (issue #931) re-opens the preset
/// wizard over the card's project: the same fold handling as
/// [_openInvitationWizard] — the card stands below the grid (issue #917)
/// and can sit below the fold. The centered dialog (#901) opens over the
/// route's default 150 ms animation — the same pattern as [_openWizard].
Future<void> _openChangeDefault(WidgetTester tester, String projectId) async {
  final change = find.byKey(ValueKey('image-default-change-$projectId'));
  await Scrollable.ensureVisible(tester.element(change), alignment: 0.5);
  await tester.pump();
  await tester.tap(change);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// Pull-to-refresh on the tab (the RefreshIndicator's gesture, issue
/// #865/#872's refresh contract): the grid, the presets section and the
/// invitation section all re-read over the (mutable) fakes.
Future<void> _refresh(WidgetTester tester) async {
  await tester.fling(find.byType(CustomScrollView), const Offset(0, 300), 600);
  await tester.pumpAndSettle();
}

/// Picks the project, types the name, and submits the wizard's form.
Future<void> _submitWizard(WidgetTester tester, String name) async {
  await tester.tap(find.byKey(const ValueKey('orb-project-p1')));
  await tester.pump();
  await tester.enterText(find.byKey(const ValueKey('orb-name')), name);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('create-orb')));
  await tester.pump();
}

/// The card shell's rendered border side (issue #926's review): the AppCard
/// paints its border through the shell Material's shape — the highlight
/// swaps it for the amber hairline at twice the width, the look the
/// Container's BoxDecoration border used to carry, so the rendered border
/// stays pinned here as it was.
BorderSide _shellBorder(WidgetTester tester) {
  final shell = tester.widget<Material>(
    find
        .descendant(
          of: find.byKey(const ValueKey('orb-orb_1')),
          matching: find.byType(Material),
        )
        .first,
  );
  return (shell.shape! as RoundedRectangleBorder).side;
}

/// How many action buttons the card of [orbId] carries.
int _actionsOf(WidgetTester tester, String orbId) => find
    .byWidgetPredicate(
      (w) =>
          w.key is ValueKey &&
          (w.key as ValueKey).value is String &&
          ((w.key as ValueKey).value as String).startsWith(
            'orb-action-$orbId-',
          ),
    )
    .evaluate()
    .length;

/// Whether the card action of [orbId] labelled [label] is wired: the
/// action's button type follows its place in the hierarchy (issue #917 —
/// filled primary, outlined secondary, danger text button), so the check
/// reads whichever button the style renders.
bool _actionEnabled(WidgetTester tester, String orbId, String label) {
  final widget = find
      .byKey(ValueKey('orb-action-$orbId-$label'))
      .evaluate()
      .single
      .widget;
  final VoidCallback? onPressed;
  if (widget is FilledButton) {
    onPressed = widget.onPressed;
  } else if (widget is OutlinedButton) {
    onPressed = widget.onPressed;
  } else if (widget is TextButton) {
    onPressed = widget.onPressed;
  } else {
    throw StateError(
      'orb-action-$orbId-$label renders as ${widget.runtimeType}, '
      'not an action button',
    );
  }
  return onPressed != null;
}

void main() {
  group('OrbsTab', () {
    group('card grid', () {
      testWidgets(
        'a running card shows the name, status pill, session id, provenance '
        'and sessions',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            orbs: [_running],
            sessionRows: [_sessionA, _sessionB],
          );

          expect(find.byKey(const ValueKey('orb-orb_1')), findsOneWidget);
          expect(find.text('api'), findsOneWidget);
          expect(find.text('running'), findsOneWidget);
          // The session-id line names the orb's latest session (issue
          // #917): ses_2 (created 200) outranks ses_1 (created 100).
          expect(find.text('ses_2'), findsOneWidget);
          // The provenance and the count share one outline line (issue
          // #917) — the orb carries no image label, so it is legacy.
          expect(find.text('legacy image · 2 sessions'), findsOneWidget);
          // The Orbs tab is the only caller that asks for the PR enrichment.
          expect(tab.orbs.listIncludePr, [true]);
        },
      );

      testWidgets('a single session is singular', (tester) async {
        await _pumpTab(tester, orbs: [_running], sessionRows: [_sessionA]);
        expect(find.text('legacy image · 1 session'), findsOneWidget);
      });

      testWidgets('a preparing card shows the current boot stage', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_preparing]);
        expect(find.text('preparing'), findsOneWidget);
        expect(find.text('stage: cloning'), findsOneWidget);
      });

      testWidgets('broken cards name the missing part', (tester) async {
        await _pumpTab(tester, orbs: [_brokenWorkspace, _brokenState]);
        expect(find.text('broken'), findsNWidgets(2));
        expect(find.text('workspace volume missing'), findsOneWidget);
        expect(find.text('state directory missing'), findsOneWidget);
      });

      testWidgets('a cleanup-pending card shows the reason', (tester) async {
        await _pumpTab(tester, orbs: [_cleanupPending]);
        expect(find.text('cleanup pending'), findsOneWidget);
        expect(find.text('uncommitted work'), findsOneWidget);
      });

      testWidgets('a push-failing card surfaces the broken push (issue '
          '#120)', (tester) async {
        await _pumpTab(tester, orbs: [_pushFailing]);
        // The orb stays what it is (running) — the push failure is a
        // detail line, not a state change.
        expect(find.text('running'), findsOneWidget);
        expect(find.text('push to the remote is failing'), findsOneWidget);
      });

      testWidgets('a gh-auth-failing card names the cause (issue #145)', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_ghAuthFailing]);
        // The orb still runs; the dead gh is a detail line that says WHY,
        // so the user does not discover it through 401s.
        expect(find.text('running'), findsOneWidget);
        expect(
          find.text(
            'gh authentication failed: The token in default is invalid.',
          ),
          findsOneWidget,
        );
      });

      testWidgets('a dead gh outranks the push it breaks (issue #145)', (
        tester,
      ) async {
        // A dead gh fails the post-commit push too: the card must name the
        // CAUSE, not the symptom.
        await _pumpTab(
          tester,
          orbs: [
            OrbRecord(
              id: 'orb_14',
              name: 'both',
              project: 'p1',
              branch: 'orb/orb_14',
              state: 'running',
              created: '2025-01-01T00:00:00Z',
              pushFailing: true,
              ghAuthFailed: 'HTTP 401: Bad credentials',
            ),
          ],
        );
        expect(
          find.text('gh authentication failed: HTTP 401: Bad credentials'),
          findsOneWidget,
        );
        expect(find.text('push to the remote is failing'), findsNothing);
      });

      testWidgets('an orphan card wears the orphaned state', (tester) async {
        await _pumpTab(tester, orbs: [_orphan]);
        expect(find.text('orphaned'), findsOneWidget);
        expect(find.text('volumes without a container'), findsOneWidget);
      });

      testWidgets('the PR badge renders only for an open PR', (tester) async {
        await _pumpTab(tester, orbs: [_prOpen, _prMerged]);
        expect(find.byKey(const ValueKey('pr-orb_8')), findsOneWidget);
        expect(find.byKey(const ValueKey('pr-orb_9')), findsNothing);
      });
    });

    group('card actions (gated by state, tickets as tooltips)', () {
      testWidgets(
        'a running card carries New session, Update, Stop and Force delete',
        (tester) async {
          await _pumpTab(tester, orbs: [_running]);
          expect(_actionsOf(tester, 'orb_1'), 4);
          expect(
            find.byKey(const ValueKey('orb-action-orb_1-New session')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('orb-action-orb_1-Update')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('orb-action-orb_1-Stop')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('orb-action-orb_1-Force delete')),
            findsOneWidget,
          );
          // The mockup's reading order (the #917 follow-up): New session
          // before Update before Stop, left to right on the action row.
          double dxOf(String label) => tester
              .getTopLeft(find.byKey(ValueKey('orb-action-orb_1-$label')))
              .dx;
          expect(dxOf('New session'), lessThan(dxOf('Update')));
          expect(dxOf('Update'), lessThan(dxOf('Stop')));
          // All four are wired (issues #97 and #98).
          for (final label in const [
            'Stop',
            'New session',
            'Update',
            'Force delete',
          ]) {
            expect(_actionEnabled(tester, 'orb_1', label), isTrue);
          }
        },
      );

      testWidgets('a stopped card carries Wake, Update and Force delete', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_stopped]);
        expect(_actionsOf(tester, 'orb_3'), 3);
        expect(
          find.byKey(const ValueKey('orb-action-orb_3-Wake')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orb-action-orb_3-Update')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orb-action-orb_3-Force delete')),
          findsOneWidget,
        );
        // All three are wired (issues #97 and #98).
        for (final label in const ['Wake', 'Update', 'Force delete']) {
          expect(_actionEnabled(tester, 'orb_3', label), isTrue);
        }
      });

      testWidgets('a broken:workspace card carries Force delete', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_brokenWorkspace]);
        expect(_actionsOf(tester, 'orb_4'), 1);
        expect(
          find.byKey(const ValueKey('orb-action-orb_4-Force delete')),
          findsOneWidget,
        );
      });

      testWidgets('a broken:state card carries Force delete and Fresh state', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_brokenState]);
        expect(_actionsOf(tester, 'orb_5'), 2);
        expect(
          find.byKey(const ValueKey('orb-action-orb_5-Force delete')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orb-action-orb_5-Fresh state')),
          findsOneWidget,
        );
      });

      testWidgets('a broken:shell card shows the boot reason (issue #149)', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_brokenShell]);
        // The word is "broken" like the other broken orbs: the orb exists
        // but is not usable — and the detail line is the boot's own reason,
        // so the human reads why no code task can land.
        expect(find.text('broken'), findsOneWidget);
        expect(
          find.textContaining('no usable shell'),
          findsOneWidget,
          reason: 'the card says what the boot said',
        );
      });

      testWidgets(
        'a broken:shell card carries no Wake or New session (issue #149)',
        (tester) async {
          await _pumpTab(tester, orbs: [_brokenShell]);
          expect(
            find.byKey(const ValueKey('orb-action-orb_8-Wake')),
            findsNothing,
            reason: 'waking a shell-less orb just fails its probe again',
          );
          expect(
            find.byKey(const ValueKey('orb-action-orb_8-New session')),
            findsNothing,
            reason: 'a session there cannot do the work it is opened for',
          );
          expect(
            find.byKey(const ValueKey('orb-action-orb_8-Force delete')),
            findsOneWidget,
            reason: 'the human can always discard it',
          );
        },
      );

      testWidgets('a preparing card carries no actions', (tester) async {
        await _pumpTab(tester, orbs: [_preparing]);
        expect(_actionsOf(tester, 'orb_2'), 0);
      });

      testWidgets('a cleanup-pending card carries the stopped actions '
          '(issue #101: the human Force delete is the documented exit)', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_cleanupPending]);
        expect(_actionsOf(tester, 'orb_7'), 3);
        expect(
          find.byKey(const ValueKey('orb-action-orb_7-Wake')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orb-action-orb_7-Force delete')),
          findsOneWidget,
        );
      });

      testWidgets('an orphan card carries an enabled Clean up', (tester) async {
        await _pumpTab(tester, orbs: [_orphan]);
        expect(_actionEnabled(tester, 'orb_6', 'Clean up'), isTrue);
      });
    });

    group('orphan cleanup', () {
      testWidgets('Clean up confirms, then deletes, reloads and reports', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_orphan]);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_6-Clean up')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Clean up the orphan?'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('orb-clean-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.deleted, ['orb_6']);
        expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
        expect(find.text('Orphan cleaned up.'), findsOneWidget);
      });

      testWidgets('cancelling the confirm keeps the orphan', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_orphan]);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_6-Clean up')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(tab.orbs.deleted, isEmpty);
        expect(find.byKey(const ValueKey('orb-orb_6')), findsOneWidget);
      });

      testWidgets('a failed cleanup reports the failure', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_orphan]);
        tab.orbs.deleteError = const OrbsRepositoryError(409, 'orb_exists');

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_6-Clean up')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('orb-clean-confirm')));
        await tester.pumpAndSettle();

        expect(find.text('Could not clean up the orphan.'), findsOneWidget);
      });
    });

    group('lifecycle (issue #97)', () {
      testWidgets('Stop confirms, then stops, reloads and reports', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_1-Stop')));
        await tester.pumpAndSettle();
        expect(find.text('Stop this orb?'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('orb-stop-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.stopped, ['orb_1']);
        expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
        expect(find.text('Orb stopped.'), findsOneWidget);
      });

      testWidgets('cancelling the stop confirm keeps the orb', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_1-Stop')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(tab.orbs.stopped, isEmpty);
        expect(find.byKey(const ValueKey('orb-orb_1')), findsOneWidget);
      });

      testWidgets('a failed stop reports the decoded wire error', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.stopError = const OrbsRepositoryError(
          503,
          'opencode_unavailable',
        );

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_1-Stop')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('orb-stop-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.stopped, isEmpty);
        expect(
          find.text('Could not stop the orb: opencode_unavailable'),
          findsOneWidget,
        );
      });

      testWidgets('the Stop button carries its busy label over the move', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        final gate = Completer<void>();
        tab.orbs.stopGate = gate;

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_1-Stop')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('orb-stop-confirm')));
        await tester.pump();

        expect(find.text('Stopping…'), findsOneWidget);
        expect(tab.orbs.stopped, isEmpty);

        gate.complete();
        await tester.pumpAndSettle();

        expect(tab.orbs.stopped, ['orb_1']);
        expect(find.text('Stopping…'), findsNothing);
      });

      testWidgets('Wake wakes without confirming, then reloads and reports', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_stopped]);

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_3-Wake')));
        await tester.pumpAndSettle();

        expect(tab.orbs.woken, ['orb_3']);
        expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
        expect(find.text('Orb woken.'), findsOneWidget);
      });

      testWidgets('a failed wake reports the decoded error', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_stopped]);
        tab.orbs.wakeError = const OrbCreateError(
          statusCode: 502,
          code: 'orb_boot_failed',
          details: 'the orb did not come up in time',
          logTail: ['fatal: no go'],
        );

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_3-Wake')));
        await tester.pumpAndSettle();

        expect(tab.orbs.woken, isEmpty);
        expect(
          find.text('Could not wake the orb: the orb did not come up in time'),
          findsOneWidget,
        );
      });

      testWidgets('the Wake button carries its busy label over the boot', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_stopped]);
        final gate = Completer<void>();
        tab.orbs.wakeGate = gate;

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_3-Wake')));
        await tester.pump();

        expect(find.text('Waking…'), findsOneWidget);
        expect(tab.orbs.woken, isEmpty);

        gate.complete();
        await tester.pumpAndSettle();

        expect(tab.orbs.woken, ['orb_3']);
        expect(find.text('Waking…'), findsNothing);
      });

      testWidgets(
        'New session creates on the orb and opens the structured view',
        (tester) async {
          final tab = await _pumpTab(tester, orbs: [_running]);

          await tester.tap(
            find.byKey(const ValueKey('orb-action-orb_1-New session')),
          );
          await tester.pumpAndSettle();

          expect(tab.orbs.newSessions, ['orb_1']);
          expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
          // The new session's structured view is on top…
          expect(find.byType(StructuredSessionScreen), findsOneWidget);
          expect(find.text('new on orb'), findsOneWidget);
        },
      );

      testWidgets('a failed New session reports the decoded error', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.newSessionError = const OrbCreateError(
          statusCode: 400,
          code: 'not_running',
          details: 'the orb is stopped',
        );

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_1-New session')),
        );
        await tester.pumpAndSettle();

        expect(tab.orbs.newSessions, isEmpty);
        expect(
          find.text('Could not create the session: the orb is stopped'),
          findsOneWidget,
        );
        expect(find.byType(StructuredSessionScreen), findsNothing);
      });
    });

    group('exit paths (issue #98)', () {
      testWidgets(
        'Update updates without confirming, then reloads and reports',
        (tester) async {
          final tab = await _pumpTab(tester, orbs: [_running]);

          await tester.tap(
            find.byKey(const ValueKey('orb-action-orb_1-Update')),
          );
          await tester.pumpAndSettle();

          // No confirm dialog — the update is lossless.
          expect(tab.orbs.updated, ['orb_1']);
          expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
          expect(find.text('Orb updated.'), findsOneWidget);
        },
      );

      testWidgets('a stopped orb can be updated too', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_stopped]);

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_3-Update')));
        await tester.pumpAndSettle();

        expect(tab.orbs.updated, ['orb_3']);
        expect(find.text('Orb updated.'), findsOneWidget);
      });

      testWidgets('the Update button carries its busy label over the reboot', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        final gate = Completer<void>();
        tab.orbs.updateGate = gate;

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_1-Update')));
        await tester.pump();

        expect(find.text('Updating…'), findsOneWidget);
        expect(tab.orbs.updated, isEmpty);

        gate.complete();
        await tester.pumpAndSettle();

        expect(tab.orbs.updated, ['orb_1']);
        expect(find.text('Updating…'), findsNothing);
      });

      testWidgets('a failed update reports the decoded wire error', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.updateError = const OrbCreateError(
          statusCode: 400,
          code: 'update_busy',
          details: 'a session is running',
        );

        await tester.tap(find.byKey(const ValueKey('orb-action-orb_1-Update')));
        await tester.pumpAndSettle();

        expect(tab.orbs.updated, isEmpty);
        expect(
          find.text('Could not update the orb: a session is running'),
          findsOneWidget,
        );
      });

      testWidgets('Force delete confirms, then deletes, reloads and reports', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_1-Force delete')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Force delete this orb?'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('orb-force-delete-confirm')),
        );
        await tester.pumpAndSettle();

        // The protected deletion with the human override.
        expect(tab.orbs.forceDeleted, [('orb_1', true)]);
        expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
        expect(find.text('Orb deleted.'), findsOneWidget);
      });

      testWidgets('cancelling the force-delete confirm keeps the orb', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_1-Force delete')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(tab.orbs.forceDeleted, isEmpty);
        expect(find.byKey(const ValueKey('orb-orb_1')), findsOneWidget);
      });

      testWidgets('a failed force delete reports the decoded wire error', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.forceDeleteError = const OrbsRepositoryError(
          409,
          'deletion_refused',
        );

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_1-Force delete')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('orb-force-delete-confirm')),
        );
        await tester.pumpAndSettle();

        expect(tab.orbs.forceDeleted, isEmpty);
        expect(
          find.text('Could not delete the orb: deletion_refused'),
          findsOneWidget,
        );
      });

      testWidgets('the Force delete button carries its busy label', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        final gate = Completer<void>();
        tab.orbs.forceDeleteGate = gate;

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_1-Force delete')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('orb-force-delete-confirm')),
        );
        await tester.pump();

        expect(find.text('Deleting…'), findsOneWidget);
        expect(tab.orbs.forceDeleted, isEmpty);

        gate.complete();
        await tester.pumpAndSettle();

        expect(tab.orbs.forceDeleted, [('orb_1', true)]);
        expect(find.text('Deleting…'), findsNothing);
      });

      testWidgets('a broken:workspace card force-deletes through the dialog', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_brokenWorkspace]);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_4-Force delete')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('orb-force-delete-confirm')),
        );
        await tester.pumpAndSettle();

        expect(tab.orbs.forceDeleted, [('orb_4', true)]);
        expect(find.text('Orb deleted.'), findsOneWidget);
      });
    });

    group('broken-orb actions (issue #102)', () {
      testWidgets('the Fresh state confirm states what is kept and what is '
          'lost, then starts with fresh state', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_brokenState]);

        expect(_actionEnabled(tester, 'orb_5', 'Fresh state'), isTrue);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_5-Fresh state')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Start with fresh state?'), findsOneWidget);
        // The stated confirmation (spec §9.4): the workspace is kept, the
        // in-orb sessions are lost.
        expect(find.textContaining('workspace'), findsWidgets);
        expect(find.textContaining('sessions'), findsWidgets);

        await tester.tap(find.byKey(const ValueKey('orb-fresh-state-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.freshStarted, ['orb_5']);
        expect(find.text('Orb started with fresh state.'), findsOneWidget);
      });

      testWidgets('cancelling the Fresh state confirm starts nothing', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_brokenState]);

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_5-Fresh state')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(tab.orbs.freshStarted, isEmpty);
      });

      testWidgets('a failed fresh-state start reports the failure', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_brokenState]);
        tab.orbs.freshStateError = const OrbsRepositoryError(
          400,
          'not_wakeable',
        );

        await tester.tap(
          find.byKey(const ValueKey('orb-action-orb_5-Fresh state')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('orb-fresh-state-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.freshStarted, isEmpty);
        expect(
          find.textContaining('Could not start with fresh state'),
          findsOneWidget,
        );
      });
    });

    group('image rebuild', () {
      testWidgets('Rebuild images reports the built tag', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        // The button speaks plural (issue #933): the sweep rebuilds every
        // preset's image, not one.
        expect(find.text('Rebuild images'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('orbs-rebuild')));
        await tester.pumpAndSettle();

        expect(tab.orbs.rebuildCalls, 1);
        expect(find.text('Images rebuilt: orb:abc123'), findsOneWidget);
      });

      testWidgets('a failed rebuild reports the failure', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.rebuildError = const OrbsRepositoryError(
          503,
          'docker_unavailable',
        );

        await tester.tap(find.byKey(const ValueKey('orbs-rebuild')));
        await tester.pumpAndSettle();

        expect(find.text('Could not rebuild the images.'), findsOneWidget);
      });

      testWidgets('the shared-base-image label is retired (issue #879)', (
        tester,
      ) async {
        // The label named the retired all-in-one image: the rebuild
        // retargeted to every preset's expected image, and the label is
        // gone from the UI — no replacement copy takes its place.
        await _pumpTab(tester, orbs: [_running]);

        expect(find.text('Shared base image'), findsNothing);
        // The rebuild control itself stays — retargeted, not removed.
        expect(find.byKey(const ValueKey('orbs-rebuild')), findsOneWidget);
      });
    });

    group('orphan image cleanup (issue #934)', () {
      testWidgets('the cleanup button sits beside the rebuild control', (
        tester,
      ) async {
        await _pumpTab(tester, orbs: [_running]);

        expect(find.text('Clean orphan images'), findsOneWidget);
        expect(find.byKey(const ValueKey('orbs-cleanup')), findsOneWidget);
        expect(find.byKey(const ValueKey('orbs-rebuild')), findsOneWidget);
      });

      testWidgets('a failed scan reports the failure detail', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.orphanScanError = const OrbsRepositoryError(
          502,
          'Cannot connect to the Docker daemon',
        );

        await tester.tap(find.byKey(const ValueKey('orbs-cleanup')));
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Could not list the orphaned images: '
            'Cannot connect to the Docker daemon',
          ),
          findsOneWidget,
        );
        expect(tab.orbs.cleanupCalls, isEmpty);
      });

      testWidgets('an empty orphan set says so and opens no dialog', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.orphanImagesResult = const [];

        await tester.tap(find.byKey(const ValueKey('orbs-cleanup')));
        await tester.pumpAndSettle();

        expect(find.text('No orphaned images.'), findsOneWidget);
        expect(find.text('Delete orphaned images?'), findsNothing);
        expect(tab.orbs.cleanupCalls, isEmpty);
      });

      testWidgets('the confirm lists the orphans, then deletes and reports', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.orphanImagesResult = const [
          OrbOrphanImage(tag: 'orb:gone-aaa111bbb222', sizeBytes: 2048),
          OrbOrphanImage(tag: 'orb:stale-bbb222ccc333', sizeBytes: 1024),
        ];
        tab.orbs.cleanupDeletedResult = const [
          'orb:gone-aaa111bbb222',
          'orb:stale-bbb222ccc333',
        ];

        await tester.tap(find.byKey(const ValueKey('orbs-cleanup')));
        await tester.pumpAndSettle();

        // The dialog names the count and the total size (2048 + 1024 = 3
        // KiB), and lists exactly what will go.
        expect(find.text('Delete orphaned images?'), findsOneWidget);
        expect(
          find.textContaining('Delete 2 orphaned images (3 KiB)?'),
          findsOneWidget,
        );
        expect(find.text('orb:gone-aaa111bbb222'), findsOneWidget);
        expect(find.text('orb:stale-bbb222ccc333'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('orbs-orphan-cleanup-confirm')),
        );
        await tester.pumpAndSettle();

        // The confirmed tags go to the bridge, and the answer names them.
        expect(tab.orbs.cleanupCalls, [
          ['orb:gone-aaa111bbb222', 'orb:stale-bbb222ccc333'],
        ]);
        expect(
          find.text(
            'Orphaned images deleted: '
            'orb:gone-aaa111bbb222, orb:stale-bbb222ccc333',
          ),
          findsOneWidget,
        );
      });

      testWidgets('cancelling the confirm deletes nothing', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.orphanImagesResult = const [
          OrbOrphanImage(tag: 'orb:gone-aaa111bbb222', sizeBytes: 2048),
        ];

        await tester.tap(find.byKey(const ValueKey('orbs-cleanup')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(tab.orbs.cleanupCalls, isEmpty);
        expect(find.text('Delete orphaned images?'), findsNothing);
      });

      testWidgets('a refused cleanup surfaces the daemon\'s real reason', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, orbs: [_running]);
        tab.orbs.orphanImagesResult = const [
          OrbOrphanImage(tag: 'orb:gone-aaa111bbb222', sizeBytes: 2048),
        ];
        tab.orbs.orphanCleanupError = const OrbsRepositoryError(
          409,
          'image is being used by a container',
        );

        await tester.tap(find.byKey(const ValueKey('orbs-cleanup')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('orbs-orphan-cleanup-confirm')),
        );
        await tester.pumpAndSettle();

        // The 409's wire detail — docker's real reason — is the snackbar,
        // never swallowed.
        expect(
          find.text(
            'Could not delete the orphaned images: '
            'image is being used by a container',
          ),
          findsOneWidget,
        );
      });
    });

    group('Image presets section (issue #865)', () {
      testWidgets(
        'the section lists the presets with their composition summary',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            orbs: [_running],
            presets: [_webStackPreset],
          );

          expect(
            find.byKey(const ValueKey('image-presets-section')),
            findsOneWidget,
          );
          expect(find.text('Image presets'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('image-preset-web-stack')),
            findsOneWidget,
          );
          expect(find.text('web-stack'), findsOneWidget);
          expect(
            find.text(
              'Toolchains: node, flutter · Services: postgres · '
              'Packages: curl · Sources: deb https://packages.example.com/debian',
            ),
            findsOneWidget,
          );
          // The section lists over the bridge API the agent tool uses —
          // the UI and the tool are clients of one boundary.
          expect(tab.orbs.listPresetsCalls, greaterThanOrEqualTo(1));
        },
      );

      testWidgets('an empty tier shows the empty state', (tester) async {
        await _pumpTab(tester, orbs: [_running]);
        expect(
          find.byKey(const ValueKey('image-presets-section')),
          findsOneWidget,
        );
        expect(find.text('No image presets yet.'), findsOneWidget);
      });

      testWidgets('a preset without picks says so', (tester) async {
        await _pumpTab(tester, presets: [_barePreset]);
        expect(find.text('bare'), findsOneWidget);
        expect(find.text('(no picks)'), findsOneWidget);
      });

      testWidgets('a failed preset list surfaces the error', (tester) async {
        await _pumpTab(
          tester,
          orbs: [_running],
          presetsError: const OrbsRepositoryError(500, 'internal_error'),
        );
        expect(find.text('Could not load the image presets.'), findsOneWidget);
      });

      testWidgets('the section renders in the chosen locale (FR)', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;
        // No orb card here: the section is host-global and renders
        // whatever the orb list holds — the FR card layout is not this
        // ticket's surface (the card's own FR labels overflow its fixed
        // height, a pre-existing card issue).
        await _pumpTab(tester, presets: [_webStackPreset], settings: settings);
        expect(find.text('Préréglages d’images'), findsOneWidget);
        expect(
          find.text(
            'Toolchains: node, flutter · Services: postgres · '
            'Paquets: curl · Sources: deb https://packages.example.com/debian',
          ),
          findsOneWidget,
        );
      });
    });

    group('image preset CRUD (issue #866)', () {
      testWidgets(
        'New preset opens the creation flow and creates over the API',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            orbs: [_running],
            catalogue: _formCatalogueRows,
          );

          await tester.tap(find.byKey(const ValueKey('new-preset')));
          await tester.pumpAndSettle();
          // The creation flow opens: the form's fields are there.
          expect(
            find.byKey(const ValueKey('preset-name-field')),
            findsOneWidget,
          );
          // The toolchains pick from the Catalogue as checkable chips
          // (issue #900): the free-text field is gone — the chips are the
          // affordance, and typing can no longer produce a
          // `toolchain_unknown`.
          expect(
            find.byKey(const ValueKey('preset-toolchains-field')),
            findsNothing,
          );

          await tester.enterText(
            find.byKey(const ValueKey('preset-name-field')),
            'mobile',
          );
          // Settle the deferred show-caret scroll before the chip tap (the
          // form test's idiom): a pending show-on-screen animation from the
          // text edit flips the dialog Scrollable's IgnorePointer to
          // ignoring, which would make the chip tap miss.
          await tester.pumpAndSettle();
          // The pick: the flutter chip toggles on.
          final chip = find.byKey(const ValueKey('preset-form-chip-flutter'));
          await tester.ensureVisible(chip);
          await tester.tap(chip);
          await tester.pump();
          expect(_chipSelected(tester, 'flutter'), isTrue);
          // The dialog grew taller with the repeated rows (issue #902): the
          // submit button can sit below the fold — scroll it into view first
          // or the tap misses.
          final submit = find.byKey(const ValueKey('preset-form-submit'));
          await tester.ensureVisible(submit);
          await tester.tap(submit);
          await tester.pumpAndSettle();

          // The submitted descriptor carries the picked name — the typed
          // list, the wire shape unchanged (issue #900).
          expect(tab.orbs.createdPresets, [
            const OrbPresetRecord(name: 'mobile', toolchains: ['flutter']),
          ]);
          expect(tab.orbs.listPresetsCalls, greaterThanOrEqualTo(2));
          expect(find.text('Image preset "mobile" created.'), findsOneWidget);
          // The reload shows the new row.
          expect(find.text('mobile'), findsOneWidget);
        },
      );

      testWidgets('Edit pre-fills the composition and replaces it whole', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_webStackPreset],
          catalogue: _formCatalogueRows,
        );

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Edit')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Edit image preset'), findsOneWidget);

        // The name is the immutable reference key: read-only in edit, and
        // the composition pre-fills from the row (the #865 summary shape).
        // The form field hands readOnly to its EditableText — that is the
        // surface that carries the gate.
        expect(
          tester
              .widget<EditableText>(
                find.descendant(
                  of: find.byKey(const ValueKey('preset-name-field')),
                  matching: find.byType(EditableText),
                ),
              )
              .readOnly,
          isTrue,
        );
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('preset-name-field')),
              )
              .controller
              ?.text,
          'web-stack',
        );
        // The Catalogue picks pre-check (issue #900): the descriptor's
        // toolchains and services light up their chips — the two fields
        // are checkable chips from the Catalogue, not free text.
        expect(_chipSelected(tester, 'node'), isTrue);
        expect(_chipSelected(tester, 'flutter'), isTrue);
        expect(_chipSelected(tester, 'postgres'), isTrue);
        expect(_chipSelected(tester, 'python'), isFalse);

        // A full replacement: the toolchains change, the services go — by
        // picking chips (the Catalogue's known set, issue #900).
        for (final name in ['node', 'flutter', 'postgres']) {
          final chip = find.byKey(ValueKey('preset-form-chip-$name'));
          await tester.ensureVisible(chip);
          await tester.tap(chip);
          await tester.pump();
        }
        final python = find.byKey(const ValueKey('preset-form-chip-python'));
        await tester.ensureVisible(python);
        await tester.tap(python);
        await tester.pump();
        final submit = find.byKey(const ValueKey('preset-form-submit'));
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();

        expect(tab.orbs.editedPresets, [
          const OrbPresetRecord(
            name: 'web-stack',
            toolchains: ['python'],
            packages: ['curl'],
            sources: ['deb https://packages.example.com/debian'],
          ),
        ]);
        expect(find.text('Image preset "web-stack" edited.'), findsOneWidget);
        // The reload shows the replaced composition.
        expect(
          find.text(
            'Toolchains: python · Packages: curl · '
            'Sources: deb https://packages.example.com/debian',
          ),
          findsOneWidget,
        );
      });

      testWidgets('Delete confirms, then deletes, reloads and reports', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_webStackPreset],
        );

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Delete')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Delete this preset?'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('preset-delete-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.deletedPresets, ['web-stack']);
        expect(tab.orbs.listPresetsCalls, greaterThanOrEqualTo(2));
        expect(find.text('Image preset "web-stack" deleted.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('image-preset-web-stack')),
          findsNothing,
        );
      });

      testWidgets('deleting a referenced preset warns it stays referenced', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_referencedPreset],
        );

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Delete')),
        );
        await tester.pumpAndSettle();
        // The delete succeeds while referenced, but the confirm names the
        // projects whose image default still references it.
        expect(
          find.textContaining(
            'still referenced as the image default by: p1, p2',
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('preset-delete-confirm')));
        await tester.pumpAndSettle();

        expect(tab.orbs.deletedPresets, ['web-stack']);
        expect(find.text('Image preset "web-stack" deleted.'), findsOneWidget);
      });

      testWidgets('a taken name on create surfaces the named refusal', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_webStackPreset],
        );
        tab.orbs.createPresetError = const OrbPresetError(
          statusCode: 409,
          code: OrbPresetError.nameTaken,
        );

        await tester.tap(find.byKey(const ValueKey('new-preset')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('preset-name-field')),
          'web-stack',
        );
        final submit = find.byKey(const ValueKey('preset-form-submit'));
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();

        expect(
          find.text('Could not create the image preset: preset_name_taken'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('preset-name-field')), findsNothing);
      });

      testWidgets('a vanished preset on edit surfaces the named refusal', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_webStackPreset],
        );
        tab.orbs.editPresetError = const OrbPresetError(
          statusCode: 404,
          code: OrbPresetError.notFound,
        );

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Edit')),
        );
        await tester.pumpAndSettle();
        final submit = find.byKey(const ValueKey('preset-form-submit'));
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();

        expect(
          find.text('Could not edit the image preset: preset_not_found'),
          findsOneWidget,
        );
      });

      testWidgets('a vanished preset on delete surfaces the named refusal', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_webStackPreset],
        );
        tab.orbs.deletePresetError = const OrbPresetError(
          statusCode: 404,
          code: OrbPresetError.notFound,
        );

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Delete')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-delete-confirm')));
        await tester.pumpAndSettle();

        expect(
          find.text('Could not delete the image preset: preset_not_found'),
          findsOneWidget,
        );
      });

      testWidgets('cancelling the create flow creates nothing', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        await tester.tap(find.byKey(const ValueKey('new-preset')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-form-close')));
        await tester.pumpAndSettle();

        expect(tab.orbs.createdPresets, isEmpty);
        expect(find.byKey(const ValueKey('preset-name-field')), findsNothing);
      });

      testWidgets('cancelling the delete confirm deletes nothing', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          presets: [_webStackPreset],
        );

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Delete')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(tab.orbs.deletedPresets, isEmpty);
        expect(
          find.byKey(const ValueKey('image-preset-web-stack')),
          findsOneWidget,
        );
      });

      testWidgets('an empty name is refused by the form', (tester) async {
        final tab = await _pumpTab(tester, orbs: [_running]);

        await tester.tap(find.byKey(const ValueKey('new-preset')));
        await tester.pumpAndSettle();
        final submit = find.byKey(const ValueKey('preset-form-submit'));
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();

        expect(find.text('Give the preset a name.'), findsOneWidget);
        expect(tab.orbs.createdPresets, isEmpty);
      });

      testWidgets('a referenced preset shows its references', (tester) async {
        await _pumpTab(tester, orbs: [_running], presets: [_referencedPreset]);
        expect(find.text('Used by: p1, p2'), findsOneWidget);
      });

      testWidgets('the CRUD surface renders in the chosen locale (FR)', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;
        // No orb card here (the FR card labels overflow the card's fixed
        // height, a pre-existing card issue — the #865 FR test's note):
        // the section is host-global and renders whatever the list holds.
        await _pumpTab(
          tester,
          presets: [_referencedPreset],
          settings: settings,
        );

        expect(find.text('Nouveau préréglage'), findsOneWidget);
        expect(find.text('Modifier'), findsOneWidget);
        expect(find.text('Supprimer'), findsOneWidget);
        expect(find.text('Utilisé par: p1, p2'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('preset-action-web-stack-Delete')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Supprimer ce préréglage ?'), findsOneWidget);
      });
    });

    group('preset build indicator (issue #935)', () {
      testWidgets(
        'a building row renders the infinite loader beside its name',
        (tester) async {
          await _pumpTab(
            tester,
            presets: [_webStackPreset],
            presetBuilds: [
              const OrbPresetBuildStatus(
                preset: 'web-stack',
                state: OrbPresetBuildStatus.building,
              ),
            ],
          );
          expect(
            find.byKey(const ValueKey('preset-build-loader-web-stack')),
            findsOneWidget,
          );
          // The failure badge is not there while the build runs.
          expect(
            find.byKey(const ValueKey('preset-build-failed-web-stack')),
            findsNothing,
          );
        },
      );

      testWidgets(
        'a preset the surface carries nothing about shows no indicator',
        (tester) async {
          await _pumpTab(
            tester,
            presets: [_webStackPreset, _barePreset],
            presetBuilds: [
              // An unknown state degrades to nothing — the row is data,
              // never a validation point.
              const OrbPresetBuildStatus(preset: 'web-stack', state: 'weird'),
            ],
          );
          expect(
            find.byKey(const ValueKey('preset-build-loader-web-stack')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('preset-build-failed-web-stack')),
            findsNothing,
          );
          // The preset with no row at all: likewise nothing.
          expect(
            find.byKey(const ValueKey('preset-build-loader-bare')),
            findsNothing,
          );
        },
      );

      testWidgets('the failed badge carries its reason on tap', (tester) async {
        await _pumpTab(
          tester,
          presets: [_webStackPreset],
          presetBuilds: [
            const OrbPresetBuildStatus(
              preset: 'web-stack',
              state: OrbPresetBuildStatus.failed,
              reason:
                  'the image build for orb:web-stack-222222222222 '
                  'failed (docker build exited 1)',
            ),
          ],
        );
        final badge = find.byKey(
          const ValueKey('preset-build-failed-web-stack'),
        );
        expect(badge, findsOneWidget);
        // No loader while the failure is settled.
        expect(
          find.byKey(const ValueKey('preset-build-loader-web-stack')),
          findsNothing,
        );
        await tester.tap(badge);
        await tester.pump();
        // The snackbar's entrance animation (never pumpAndSettle around a
        // loader's infinite animation — the paced pumps carry it here).
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.text(
            'Image build failed: the image build for '
            'orb:web-stack-222222222222 failed (docker build exited 1)',
          ),
          findsOneWidget,
        );
      });

      testWidgets(
        'create kicks the build: the loader shows, the poll watches until '
        'the settle, then stops (no standing poll)',
        (tester) async {
          final tab = await _pumpTab(tester, orbs: [_running]);
          tab.orbs.buildsOnMutation = true;

          await tester.tap(find.byKey(const ValueKey('new-preset')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('preset-name-field')),
            'mobile',
          );
          await tester.pumpAndSettle();
          final submit = find.byKey(const ValueKey('preset-form-submit'));
          await tester.ensureVisible(submit);
          await tester.tap(submit);
          // Never pumpAndSettle from here on: the loader's infinite
          // animation never settles — the paced pumps carry the dialog's
          // close and the poll's ticks.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          // The kick: the fake's create flipped the tier to a building row
          // (the bridge's fire-and-forget kick), and the notifier's
          // event-driven poll is watching it — the loader renders.
          expect(tab.orbs.kickedBuilds, ['mobile']);
          expect(
            find.byKey(const ValueKey('preset-build-loader-mobile')),
            findsOneWidget,
          );

          // The poll's next tick (2s): still building — the loader stands
          // and the read ran again.
          final callsWhileBuilding = tab.orbs.presetBuildStatusCalls;
          await tester.pump(const Duration(seconds: 2));
          expect(
            find.byKey(const ValueKey('preset-build-loader-mobile')),
            findsOneWidget,
          );
          expect(
            tab.orbs.presetBuildStatusCalls,
            greaterThan(callsWhileBuilding),
          );

          // The settle: the surface answers none in flight — the next
          // tick's read empties the rows, the poll stops, and the loader
          // goes with it.
          tab.orbs.presetBuilds = [];
          await tester.pump(const Duration(seconds: 2));
          await tester.pump();
          expect(
            find.byKey(const ValueKey('preset-build-loader-mobile')),
            findsNothing,
          );

          // No standing poll (the repo's anti-polling culture): the loop
          // is stopped — five more seconds read nothing.
          final callsAfterSettle = tab.orbs.presetBuildStatusCalls;
          await tester.pump(const Duration(seconds: 5));
          expect(tab.orbs.presetBuildStatusCalls, callsAfterSettle);
        },
      );
    });

    group('image provenance line (issue #875)', () {
      testWidgets(
        "a preset orb's card shows the preset name its image tag carries",
        (tester) async {
          await _pumpTab(tester, orbs: [_presetImageOrb]);

          // The recorded `ocb.image` tag (`orb:<slug>-<hash>`) resolves to
          // the preset name — the slug IS the preset's immutable name. The
          // provenance shares its line with the session count (issue
          // #917); no session is seeded, so the count reads 0.
          expect(find.text('web-stack · 0 sessions'), findsOneWidget);
          expect(find.text('legacy image'), findsNothing);
        },
      );

      testWidgets('a legacy orb\'s card shows "legacy image"', (tester) async {
        await _pumpTab(tester, orbs: [_legacyOrb]);

        // No `ocb.image` label was recorded at the create: the retired
        // all-in-one image (GLOSSARY: Legacy image) is named as such, on
        // the merged provenance · sessions line (issue #917).
        expect(find.text('legacy image · 0 sessions'), findsOneWidget);
      });

      testWidgets('the provenance line renders in French (FR)', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;
        // The card renders here directly, not through the grid: a fixed
        // cell height used to overflow the FR card labels (a pre-existing
        // card issue — the #865/#866 FR tests' note; the grid now sizes
        // cells from the card's content), and the FR card layout is the
        // FR audit's surface. The cell is sized to the card's FR content,
        // which is what lets the line render here.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appSettingsProvider.overrideWithValue(settings)],
            child: MaterialApp(
              home: Scaffold(
                body: Row(
                  children: [
                    for (final orb in [_presetImageOrb, _legacyOrb])
                      SizedBox(
                        width: cardWidth,
                        height: 340,
                        child: OrbCard(orb: orb, onNewSession: (_) {}),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );

        // The preset name is data (the tag's slug): it renders the same in
        // every locale. The legacy word is the localized string — the EN
        // one must not leak into the FR card. Both sit on the merged
        // provenance · sessions line (issue #917; the count word stays
        // English — the pre-existing `sessionCount` quirk).
        expect(find.text('web-stack · 0 sessions'), findsOneWidget);
        expect(find.text('image héritée · 0 sessions'), findsOneWidget);
        expect(find.text('legacy image'), findsNothing);
      });
    });

    group('invitation section (issue #872)', () {
      testWidgets('the section lists every project with its image default', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          projects: [_project, _projectNoDefault, _projectWithDefault],
          imageDefaults: {'p1': 'web-stack', 'p3': 'web-stack'},
        );

        expect(
          find.byKey(const ValueKey('invitation-section')),
          findsOneWidget,
        );
        expect(find.text('Project image defaults'), findsOneWidget);
        // The project without a default keeps its invitation mini-card
        // (the #917 idiom)…
        expect(
          find.byKey(const ValueKey('invitation-project-p2')),
          findsOneWidget,
        );
        expect(find.text('docs'), findsOneWidget);
        expect(find.text('/code/docs'), findsOneWidget);
        // …and the projects with a default render their configured cards
        // (issue #931): the current default + the Change action, on the
        // same name + path idiom.
        expect(
          find.byKey(const ValueKey('image-default-project-p1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('image-default-project-p3')),
          findsOneWidget,
        );
        expect(find.text('site'), findsOneWidget);
        expect(find.text('Image default: web-stack'), findsNWidgets(2));
        expect(find.text('Change'), findsNWidgets(2));
        // No invitation card for a configured project — the invitation
        // idiom stands for the projects without a default.
        expect(
          find.byKey(const ValueKey('invitation-project-p1')),
          findsNothing,
        );
        // The read goes through the bridge's image-defaults endpoint,
        // one read per project (the client-side read of #855's store).
        expect(tab.orbs.imageDefaultIds, ['p1', 'p2', 'p3']);
      });

      testWidgets('the section is collapsible — the fold is not a dismissal', (
        tester,
      ) async {
        await _pumpTab(tester, projects: [_projectNoDefault]);

        // Expanded by default: the row is there.
        expect(
          find.byKey(const ValueKey('invitation-project-p2')),
          findsOneWidget,
        );

        // Folding keeps the section (the header stays — the invitation
        // is persistent); the rows go.
        await tester.tap(find.byKey(const ValueKey('invitation-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('invitation-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('invitation-project-p2')),
          findsNothing,
        );

        // Unfolding brings the rows back.
        await tester.tap(find.byKey(const ValueKey('invitation-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('invitation-project-p2')),
          findsOneWidget,
        );
      });

      testWidgets(
        'the invitation is persistent: no dismiss, no snooze — its presence '
        'follows the data',
        (tester) async {
          final tab = await _pumpTab(tester, projects: [_projectNoDefault]);

          // The section's controls are its fold toggle, the tutorial
          // trigger (issue #873) and the listed project's mini-card
          // wizard action (issue #892, issue #917's mini-cards): no
          // dismiss button, no snooze control — the invitation IS the
          // migration UX (there is no "seen" state anywhere). The
          // controls are pinned by count: the one listed project carries
          // exactly one button (the wizard action — an outlined button on
          // its mini-card; a dismiss or a snooze would add another) and
          // three InkWells (the fold toggle, the tutorial trigger and the
          // wizard action's tap target inside its button).
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('invitation-section')),
              matching: find.byType(OutlinedButton),
            ),
            findsNWidgets(1),
            reason:
                'the mini-card carries its wizard action (issue #892) — '
                'the section carries no dismiss or snooze button',
          );
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('invitation-section')),
              matching: find.byType(InkWell),
            ),
            findsNWidgets(3),
            reason:
                'the fold toggle, the tutorial trigger and the mini-card '
                'wizard action are the section\'s controls',
          );

          // Persistence (#872's contract, the section extended by #931):
          // giving the project a default swaps its invitation card for the
          // configured card — the invitation card is what follows the data;
          // the section itself is the standing surface while projects exist
          // (it no longer disappears once the default is set).
          tab.orbs.imageDefaults['p2'] = 'web-stack';
          await _refresh(tester);
          expect(
            find.byKey(const ValueKey('invitation-section')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('invitation-project-p2')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('image-default-project-p2')),
            findsOneWidget,
          );

          // …and taking the default away brings the invitation card back —
          // it stands whenever a project lacks one, never snoozed and
          // never a one-time announcement.
          tab.orbs.imageDefaults.remove('p2');
          await _refresh(tester);
          expect(
            find.byKey(const ValueKey('invitation-project-p2')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('image-default-project-p2')),
            findsNothing,
          );
        },
      );

      testWidgets('the section stands while projects exist — every project '
          'configured renders its configured card', (tester) async {
        await _pumpTab(
          tester,
          projects: [_project, _projectWithDefault],
          imageDefaults: {'p1': 'web-stack', 'p3': 'web-stack'},
        );
        // The standing surface (issue #931): the section no longer hides
        // once every project is configured — it is the single
        // per-project image-defaults surface, and each configured card
        // carries its current default and its Change action.
        expect(
          find.byKey(const ValueKey('invitation-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('image-default-project-p1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('image-default-project-p3')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('invitation-project-p1')),
          findsNothing,
        );
      });

      testWidgets('the section hides when there are no projects at all', (
        tester,
      ) async {
        // The standing surface stands while projects exist (issue #931):
        // with no projects there is nothing to name — no empty shell, the
        // tab's own content stands.
        await _pumpTab(tester);
        expect(find.byKey(const ValueKey('invitation-section')), findsNothing);
      });

      testWidgets('a failed image-default read surfaces the error', (
        tester,
      ) async {
        await _pumpTab(
          tester,
          projects: [_projectNoDefault],
          imageDefaultError: const OrbsRepositoryError(500, 'internal_error'),
        );
        expect(find.text('Could not load the image defaults.'), findsOneWidget);
      });

      testWidgets(
        'the image defaults section renders in the chosen locale (FR)',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final settings = await SettingsRepository.load();
          settings.locale = AppLocale.french;
          // No orb card here (the FR card labels overflow the card's fixed
          // height, a pre-existing card issue — the #865/#866 FR tests'
          // note): the section lists the projects, whatever the orb list
          // holds.
          await _pumpTab(
            tester,
            projects: [_projectNoDefault, _projectWithDefault],
            imageDefaults: {'p3': 'web-stack'},
            settings: settings,
          );
          expect(find.text('Défauts d’image des projets'), findsOneWidget);
          expect(find.text('Project image defaults'), findsNothing);
          // The invitation card's wizard action (issue #892) renders in
          // French too.
          expect(
            find.text('Ouvrir l’assistant de préréglage d’image'),
            findsOneWidget,
          );
          // The configured card renders in French too (issue #931): the
          // current-default label and the Change action (#871's word).
          expect(find.text('Défaut d’image : web-stack'), findsOneWidget);
          expect(find.text('Changer'), findsOneWidget);
        },
      );
    });

    group('invitation wizard action (issue #892)', () {
      testWidgets(
        'the row action opens the preset wizard over the row’s project',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            projects: [_projectNoDefault],
            presets: [_webStackPreset],
          );

          // The action stands on the row (issue #892, GLOSSARY:
          // Invitation — the invitation's action opening the preset
          // wizard), alongside the tutorial trigger…
          expect(
            find.byKey(const ValueKey('invitation-wizard-p2')),
            findsOneWidget,
          );
          expect(find.text('Open the preset wizard'), findsOneWidget);

          await _openInvitationWizard(tester, 'p2');
          await tester.pumpAndSettle();

          // …and it opens the SAME wizard surface (#868–#871) through
          // the create-orb gate's idiom (#874): the sheet stands, and
          // the detection read names the row's project — the wizard acts
          // on it (the image default is the project's).
          expect(
            find.byKey(const ValueKey('preset-wizard-source-section')),
            findsOneWidget,
          );
          expect(tab.orbs.stackProjectIds, contains('p2'));
          // The invitation's action configures, it does not create: no
          // orb was fired.
          expect(tab.orbs.createdRequests, isEmpty);
        },
      );

      testWidgets('configuring through the row action takes the row — the '
          'invitation follows the data', (tester) async {
        final tab = await _pumpTab(
          tester,
          projects: [_projectNoDefault],
          presets: [_webStackPreset],
        );

        await _openInvitationWizard(tester, 'p2');
        await tester.pumpAndSettle();

        // The wizard confirms over the row's project (#871's output):
        // the pick binds as the project's image default.
        await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
        await tester.pump();
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(tab.orbs.binds, [('p2', 'web-stack')]);
        expect(
          find.byKey(const ValueKey('preset-wizard-bound')),
          findsOneWidget,
        );

        // Closing the wizard: the invitation re-reads on the return
        // (issue #872's contract — the cards follow the data): the
        // project now carries a default, so its invitation card goes and
        // its configured card stands (issue #931 — the section itself is
        // the standing surface while projects exist).
        await tester.tap(find.byKey(const ValueKey('preset-wizard-close')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('invitation-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('invitation-project-p2')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('image-default-project-p2')),
          findsOneWidget,
        );
      });

      testWidgets('declining the row action leaves the invitation standing', (
        tester,
      ) async {
        final tab = await _pumpTab(tester, projects: [_projectNoDefault]);

        await _openInvitationWizard(tester, 'p2');
        await tester.pumpAndSettle();

        // The human closes the wizard without configuring: nothing was
        // bound, and the re-read keeps the row — the invitation is
        // persistent (issue #872), the action is an entry point, not
        // a dismissal.
        expect(tab.orbs.binds, isEmpty);
        expect(
          find.byKey(const ValueKey('invitation-project-p2')),
          findsOneWidget,
        );
      });
    });

    group('change the image default (issue #931)', () {
      testWidgets(
        'the configured card renders the current default and re-opens the '
        'wizard through its Change action',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            projects: [_projectWithDefault],
            imageDefaults: {'p3': 'web-stack'},
            presets: [_webStackPreset, _barePreset],
          );

          // The configured card stands where the invitation card used to
          // hide (issue #931): the project's current default (the preset
          // name) and the Change action — the change-default entry point.
          expect(
            find.byKey(const ValueKey('image-default-project-p3')),
            findsOneWidget,
          );
          expect(find.text('Image default: web-stack'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('image-default-change-p3')),
            findsOneWidget,
          );
          // A configured project carries no invitation card — the #917
          // idiom stands for the projects without a default.
          expect(
            find.byKey(const ValueKey('invitation-project-p3')),
            findsNothing,
          );

          // The Change action re-opens the SAME wizard surface (#868–#871)
          // over the card's project — the wizard re-opens as-is, no change
          // mode: the pick stands, and the detection read names the
          // project (the issue #892 idiom).
          await _openChangeDefault(tester, 'p3');
          expect(
            find.byKey(const ValueKey('preset-wizard-source-section')),
            findsOneWidget,
          );
          expect(tab.orbs.stackProjectIds, contains('p3'));
          // The action configures, it does not create: no orb was fired.
          expect(tab.orbs.createdRequests, isEmpty);
        },
      );

      testWidgets('the change-default action binds a picked existing preset', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          projects: [_projectWithDefault],
          imageDefaults: {'p3': 'web-stack'},
          presets: [_webStackPreset, _barePreset],
        );

        await _openChangeDefault(tester, 'p3');

        // The human re-picks an existing preset and confirms: the bind
        // rides the existing path (#871 bind-as-is — POST
        // /api/orb/image-defaults), and the store's replacement semantics
        // carry the change (spec #846: a default changes by being set
        // again — there is no clear-default action).
        await tester.tap(find.byKey(const ValueKey('preset-source-bare')));
        await tester.pump();
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(tab.orbs.binds, [('p3', 'bare')]);
        expect(tab.orbs.imageDefaults['p3'], 'bare');
        expect(
          find.byKey(const ValueKey('preset-wizard-bound')),
          findsOneWidget,
        );
      });

      testWidgets('the surfaces refresh after the bind', (tester) async {
        final tab = await _pumpTab(
          tester,
          projects: [_projectWithDefault],
          imageDefaults: {'p3': 'web-stack'},
          presets: [_webStackPreset, _barePreset],
        );

        await _openChangeDefault(tester, 'p3');
        await tester.tap(find.byKey(const ValueKey('preset-source-bare')));
        await tester.pump();
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();

        // Closing the wizard: the invitation provider re-reads on the
        // return (the existing _openWizard pattern) — the changed card
        // reflects the new default, and the configured card stands (the
        // project exists: the section is the standing surface, #931).
        await tester.tap(find.byKey(const ValueKey('preset-wizard-close')));
        await tester.pumpAndSettle();
        expect(find.text('Image default: bare'), findsOneWidget);
        expect(find.text('Image default: web-stack'), findsNothing);
        expect(
          find.byKey(const ValueKey('image-default-project-p3')),
          findsOneWidget,
        );
        // The refresh went through the bridge's image-defaults endpoint:
        // the mount's read and the return's re-read each named the
        // project (the re-read is the changed card's source).
        expect(tab.orbs.imageDefaultIds, ['p3', 'p3']);
      });
    });

    group('image preset tutorial (issue #873)', () {
      testWidgets(
        'the invitation carries the inline paragraph and the tutorial '
        'trigger',
        (tester) async {
          await _pumpTab(tester, projects: [_projectNoDefault]);

          // The inline paragraph explains the model in the section
          // itself…
          expect(
            find.byKey(const ValueKey('invitation-paragraph')),
            findsOneWidget,
          );
          expect(
            find.text(
              'These projects have no image default — the image preset a '
              'project uses when a spawn names none. The invitation stays '
              'until a default is set; configuring one completes the '
              'migration. The tutorial explains the model before you '
              'configure one.',
            ),
            findsOneWidget,
          );
          // …and the trigger opens the sheet: nothing is open before it.
          expect(
            find.byKey(const ValueKey('invitation-tutorial-trigger')),
            findsOneWidget,
          );
          expect(find.text('What is an image preset?'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('preset-tutorial-sheet')),
            findsNothing,
          );
        },
      );

      testWidgets(
        'the trigger opens the "What is an image preset?" sheet with the '
        'five points',
        (tester) async {
          await _pumpTab(tester, projects: [_projectNoDefault]);

          await _openTutorial(tester);

          expect(
            find.byKey(const ValueKey('preset-tutorial-sheet')),
            findsOneWidget,
          );
          // The sheet's title is the trigger's question…
          expect(find.text('What is an image preset?'), findsWidgets);
          // …and it carries the five points, in teaching order.
          for (var i = 1; i <= 5; i++) {
            expect(
              find.byKey(ValueKey('preset-tutorial-point-$i')),
              findsOneWidget,
            );
          }
          expect(find.text('Catalogue picks'), findsOneWidget);
          expect(find.text('The mechanism base'), findsOneWidget);
          expect(find.text('The preset image'), findsOneWidget);
          expect(find.text('The image default'), findsOneWidget);
          expect(find.text('Legacy or preset'), findsOneWidget);
          // The mechanism base point carries the base image's tag.
          expect(
            find.text(
              'Every orb image builds on one shared mechanism base — '
              'orb:base-<hash> — the mandatory set every orb carries: git, '
              'gh, the opencode CLI, ssh, the boot entrypoint. It builds '
              'once, and every preset image builds on it.',
            ),
            findsOneWidget,
          );

          // The close control pops the sheet.
          await tester.tap(find.byKey(const ValueKey('preset-tutorial-close')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('preset-tutorial-sheet')),
            findsNothing,
          );
        },
      );

      testWidgets('the tutorial renders in the chosen locale (FR)', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;
        await _pumpTab(
          tester,
          projects: [_projectNoDefault],
          settings: settings,
        );

        // The paragraph and the trigger render in French…
        expect(
          find.text(
            'Ces projets n’ont pas de défaut d’image — le préréglage '
            'd’image qu’un projet utilise lorsqu’un spawn n’en nomme '
            'aucun. L’invitation reste jusqu’à ce qu’un défaut soit '
            'défini ; le configurer achève la migration. Le tutoriel '
            'explique le modèle avant que vous en configuriez un.',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Qu’est-ce qu’un préréglage d’image ?'),
          findsOneWidget,
        );

        await _openTutorial(tester);

        expect(
          find.byKey(const ValueKey('preset-tutorial-sheet')),
          findsOneWidget,
        );
        expect(find.text('Qu’est-ce qu’un préréglage d’image ?'), findsWidgets);
        for (var i = 1; i <= 5; i++) {
          expect(
            find.byKey(ValueKey('preset-tutorial-point-$i')),
            findsOneWidget,
          );
        }
        expect(find.text('Choix du Catalogue'), findsOneWidget);
        expect(find.text('La base du mécanisme'), findsOneWidget);
        expect(find.text('L’image de préréglage'), findsOneWidget);
        expect(find.text('Le défaut d’image'), findsOneWidget);
        expect(find.text('Image héritée ou préréglage'), findsOneWidget);
        expect(
          find.text(
            'Toute image d’orb repose sur une base commune du mécanisme — '
            'orb:base-<hash> — l’ensemble obligatoire que tout orb porte : '
            'git, gh, la CLI opencode, ssh, l’entrypoint de boot. Elle se '
            'construit une fois, et toute image de préréglage se construit '
            'dessus.',
          ),
          findsOneWidget,
        );
      });
    });

    group('states', () {
      testWidgets('without a bridge the tab points at Settings', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [orbsProvider.overrideWithValue(null)],
            child: const MaterialApp(home: OrbsTab()),
          ),
        );
        await tester.pump();

        expect(
          find.text('No bridge configured. Set the tunnel URL in Settings.'),
          findsOneWidget,
        );
      });

      testWidgets(
        'a bridge that cannot list orbs shows the error with a retry',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            listError: const OrbsRepositoryError(503, 'docker_unavailable'),
          );

          expect(
            find.text('The bridge could not list orbs (status 503).'),
            findsOneWidget,
          );

          // The bridge is back: the retry reloads the (empty) list.
          tab.orbs.listError = null;
          await tester.tap(find.byKey(const ValueKey('orbs-retry')));
          await tester.pump();

          expect(find.text('No orbs yet.'), findsOneWidget);
        },
      );

      testWidgets('an empty list shows the empty state', (tester) async {
        await _pumpTab(tester);
        expect(find.text('No orbs yet.'), findsOneWidget);
      });
    });

    group('create-orb wizard (spec §9.3)', () {
      testWidgets('the FAB opens the form with the project chips', (
        tester,
      ) async {
        // p1 carries an image default (issue #931): the standing
        // image-defaults surface names the project on its configured card
        // behind the sheet, so the name stands twice — the assertion
        // below reads the sheet's chip alone.
        await _pumpTab(
          tester,
          projects: [_project],
          imageDefaults: {'p1': 'web-stack'},
        );

        await _openWizard(tester);

        expect(find.text('New orb'), findsOneWidget);
        expect(find.byKey(const ValueKey('orb-project-p1')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orb-project-p1')),
            matching: find.text('app'),
          ),
          findsOneWidget,
        );
        // The submit is disabled before a project is picked.
        expect(
          tester
              .widget<FilledButton>(find.byKey(const ValueKey('create-orb')))
              .onPressed,
          isNull,
        );
      });

      testWidgets('the form validates the name and submits the pick', (
        tester,
      ) async {
        // p1 carries an image default (issue #874's gate): the create
        // goes straight through, the wizard never routes here.
        final tab = await _pumpTab(
          tester,
          projects: [_project],
          imageDefaults: {'p1': 'web-stack'},
        );
        tab.orbs.createGate = Completer<void>();

        await _openWizard(tester);

        // An empty name refuses the submit.
        await tester.tap(find.byKey(const ValueKey('orb-project-p1')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('create-orb')));
        await tester.pump();
        expect(find.text('Give the orb a name.'), findsOneWidget);
        expect(tab.orbs.createdRequests, isEmpty);

        // A name over 40 characters refuses it too.
        await tester.enterText(
          find.byKey(const ValueKey('orb-name')),
          'x' * 41,
        );
        await tester.tap(find.byKey(const ValueKey('create-orb')));
        await tester.pump();
        expect(find.text('Keep the name under 40 characters.'), findsOneWidget);
        expect(tab.orbs.createdRequests, isEmpty);

        // A valid name fires the POST and the sheet stays on the boot.
        await tester.enterText(
          find.byKey(const ValueKey('orb-name')),
          'worker',
        );
        await tester.tap(find.byKey(const ValueKey('create-orb')));
        await tester.pump();
        expect(tab.orbs.createdRequests, [('p1', 'worker')]);
        expect(find.byKey(const ValueKey('boot-log')), findsOneWidget);
        expect(find.text('Waiting for the boot to start…'), findsOneWidget);
      });

      testWidgets(
        'boot lines of the new orb stream into the sheet, not the known orbs',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            orbs: [_running],
            projects: [_project],
            // The gate (issue #874): p1 carries a default, the create
            // goes straight through.
            imageDefaults: {'p1': 'web-stack'},
          );
          tab.orbs.createGate = Completer<void>();

          await _openWizard(tester);
          await _submitWizard(tester, 'worker');

          // The known orb's stage line does not leak into the sheet…
          tab.events.emitOrbBoot('orb_1', '[orb] stage: ready');
          await tester.pump();
          expect(find.text('[orb] stage: ready'), findsNothing);

          // …but the new orb's lines do (its id is minted by the bridge).
          tab.events.emitOrbBoot('orb_new', '[orb] stage: cloning');
          await tester.pump();
          expect(find.text('[orb] stage: cloning'), findsOneWidget);
        },
      );

      testWidgets(
        'a stage line re-fetches the list: the card appears behind the sheet',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            orbs: [_running],
            projects: [_project],
            // The gate (issue #874): p1 carries a default, the create
            // goes straight through.
            imageDefaults: {'p1': 'web-stack'},
          );
          tab.orbs.createGate = Completer<void>();

          await _openWizard(tester);
          await _submitWizard(tester, 'worker');

          // The bridge answers the list with the new orb from now on.
          tab.orbs.orbs.add(_workerRecord);
          tab.events.emitOrbBoot('orb_new', '[orb] stage: services');
          await tester.pump();

          expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
          expect(find.byKey(const ValueKey('orb-orb_new')), findsOneWidget);
        },
      );

      testWidgets('the ready phase lands on the created record', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          projects: [_project],
          // The gate (issue #874): p1 carries a default, the create
          // goes straight through.
          imageDefaults: {'p1': 'web-stack'},
        );
        final gate = Completer<void>();
        tab.orbs.createGate = gate;
        tab.orbs.created = _workerRecord;

        await _openWizard(tester);
        await _submitWizard(tester, 'worker');

        gate.complete();
        await tester.pumpAndSettle();

        expect(find.text('worker is up'), findsOneWidget);
        expect(find.byKey(const ValueKey('orb-ready-close')), findsOneWidget);
        // The grid was reloaded behind the sheet.
        expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
      });

      testWidgets('a name refusal lands on the failed phase with its details', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          projects: [_project],
          // The gate (issue #874): p1 carries a default, the create
          // goes straight through.
          imageDefaults: {'p1': 'web-stack'},
        );
        final gate = Completer<void>();
        tab.orbs.createGate = gate;
        tab.orbs.createError = const OrbCreateError(
          statusCode: 409,
          code: OrbCreateError.nameTaken,
          details: 'An orb named "worker" already exists.',
        );

        await _openWizard(tester);
        await _submitWizard(tester, 'worker');

        gate.complete();
        await tester.pumpAndSettle();

        expect(find.text('The orb could not be created.'), findsOneWidget);
        expect(
          find.text('An orb named "worker" already exists.'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('orb-failed-close')), findsOneWidget);
      });

      testWidgets('a failed boot lands on the failed phase with its log tail', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          projects: [_project],
          // The gate (issue #874): p1 carries a default, the create
          // goes straight through.
          imageDefaults: {'p1': 'web-stack'},
        );
        final gate = Completer<void>();
        tab.orbs.createGate = gate;
        tab.orbs.createError = const OrbCreateError(
          statusCode: 502,
          code: OrbCreateError.bootFailed,
          details: 'the container exited',
          logTail: ['[orb] stage: cloning', 'fatal: bad url'],
        );

        await _openWizard(tester);
        await _submitWizard(tester, 'worker');

        gate.complete();
        await tester.pumpAndSettle();

        expect(find.text('The orb could not be created.'), findsOneWidget);
        expect(find.text('the container exited'), findsOneWidget);
        expect(find.text('fatal: bad url'), findsOneWidget);
      });

      testWidgets('closing the sheet mid-boot lets the boot finish', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          orbs: [_running],
          projects: [_project],
          // The gate (issue #874): p1 carries a default, the create
          // goes straight through.
          imageDefaults: {'p1': 'web-stack'},
        );
        final gate = Completer<void>();
        tab.orbs.createGate = gate;
        tab.orbs.created = _workerRecord;

        await _openWizard(tester);
        await _submitWizard(tester, 'worker');

        // The sheet closes; the POST keeps running at the tab level.
        await tester.tap(find.byKey(const ValueKey('orb-sheet-close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('boot-log')), findsNothing);

        gate.complete();
        await tester.pumpAndSettle();

        expect(tab.orbs.createdRequests, [('p1', 'worker')]);
        // The finished create reloaded the grid.
        expect(tab.orbs.listCalls, greaterThanOrEqualTo(2));
      });

      testWidgets('a failed project list degrades the picker', (tester) async {
        await _pumpTab(
          tester,
          projects: [_project],
          projectsError: const SessionsRepositoryError(
            503,
            'docker_unavailable',
          ),
        );

        await _openWizard(tester);

        expect(find.text('Could not load the projects.'), findsOneWidget);
      });
    });

    group('create-orb gate (issue #874)', () {
      testWidgets(
        'the gate routes a create for a project without a default through '
        'the wizard',
        (tester) async {
          final tab = await _pumpTab(tester, projects: [_projectNoDefault]);

          await _openWizard(tester);

          // The hint names the routing while the invited project is the
          // pick — the create flow says it before the submit…
          await tester.tap(find.byKey(const ValueKey('orb-project-p2')));
          await tester.pump();
          expect(
            find.byKey(const ValueKey('create-orb-gate-hint')),
            findsOneWidget,
          );
          await tester.enterText(
            find.byKey(const ValueKey('orb-name')),
            'worker',
          );
          await tester.pump();

          // …and the submit routes through the wizard instead of creating:
          // the POST never goes out, the wizard stands in its place.
          await tester.tap(find.byKey(const ValueKey('create-orb')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          expect(tab.orbs.createdRequests, isEmpty);
          expect(
            find.byKey(const ValueKey('preset-wizard-source-section')),
            findsOneWidget,
          );
          // The gate read the project's default over the client tier —
          // the #855 store's read, the invitation's own read.
          expect(tab.orbs.imageDefaultIds, contains('p2'));
        },
      );

      testWidgets('after configuring through the wizard, the human returns '
          'continuously to the create flow', (tester) async {
        final tab = await _pumpTab(
          tester,
          projects: [_projectNoDefault],
          presets: [_webStackPreset],
        );

        await _openWizard(tester);
        await tester.tap(find.byKey(const ValueKey('orb-project-p2')));
        await tester.pump();
        await tester.enterText(
          find.byKey(const ValueKey('orb-name')),
          'worker',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('create-orb')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        // The gate routed here: the wizard stands, the create held.
        expect(tab.orbs.createdRequests, isEmpty);
        await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
        await tester.pump();
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();

        // The confirm bound the preset as the project's image default
        // (#871's output — the default the gate asked for).
        expect(tab.orbs.binds, [('p2', 'web-stack')]);
        expect(
          find.byKey(const ValueKey('preset-wizard-bound')),
          findsOneWidget,
        );

        // The human closes the wizard — and the create flow is right
        // there: the same sheet, the pick and the name intact (the
        // thread between configuring and creating is never lost).
        await tester.tap(find.byKey(const ValueKey('preset-wizard-close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('preset-wizard-bound')), findsNothing);
        expect(find.text('New orb'), findsOneWidget);
        expect(
          tester
              .widget<ChoiceChip>(find.byKey(const ValueKey('orb-project-p2')))
              .selected,
          isTrue,
        );
        expect(find.text('worker'), findsOneWidget);
        // The invitation followed the data: the project now carries a
        // default, so the hint is gone (issue #872's persistence).
        expect(
          find.byKey(const ValueKey('create-orb-gate-hint')),
          findsNothing,
        );

        // Submitting creates: the gate passes over the configured
        // default, the POST fires, the sheet boots it.
        tab.orbs.createGate = Completer<void>();
        await tester.tap(find.byKey(const ValueKey('create-orb')));
        await tester.pump();
        await tester.pump();
        expect(tab.orbs.createdRequests, [('p2', 'worker')]);
        expect(find.byKey(const ValueKey('boot-log')), findsOneWidget);
      });

      testWidgets(
        'declining the gate returns to the create flow with the thread '
        'intact — nothing is created',
        (tester) async {
          final tab = await _pumpTab(tester, projects: [_projectNoDefault]);

          await _openWizard(tester);
          await tester.tap(find.byKey(const ValueKey('orb-project-p2')));
          await tester.pump();
          await tester.enterText(
            find.byKey(const ValueKey('orb-name')),
            'worker',
          );
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('create-orb')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();

          // The gate routed through the wizard…
          expect(
            find.byKey(const ValueKey('preset-wizard-source-section')),
            findsOneWidget,
          );

          // …and the human declines: closes it without configuring.
          await tester.tap(find.byKey(const ValueKey('preset-wizard-close')));
          await tester.pumpAndSettle();

          // The create flow stands — the thread intact, nothing created.
          expect(find.text('New orb'), findsOneWidget);
          expect(find.text('worker'), findsOneWidget);
          expect(tab.orbs.createdRequests, isEmpty);
          expect(tab.orbs.binds, isEmpty);
          // The invitation still names the project (no default was set):
          // the hint stands, and the section behind it too (#872).
          expect(
            find.byKey(const ValueKey('create-orb-gate-hint')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('invitation-section')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'a project with a default creates straight through the gate',
        (tester) async {
          final tab = await _pumpTab(
            tester,
            projects: [_projectWithDefault],
            imageDefaults: {'p3': 'web-stack'},
          );

          await _openWizard(tester);
          await tester.tap(find.byKey(const ValueKey('orb-project-p3')));
          await tester.pump();
          await tester.enterText(
            find.byKey(const ValueKey('orb-name')),
            'worker',
          );
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('create-orb')));
          await tester.pump();

          // The gate passes: the POST fires straight, no wizard, no hint.
          expect(tab.orbs.createdRequests, [('p3', 'worker')]);
          expect(
            find.byKey(const ValueKey('preset-wizard-source-section')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('create-orb-gate-hint')),
            findsNothing,
          );
        },
      );

      testWidgets('the gate renders in the chosen locale (FR)', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;
        await _pumpTab(
          tester,
          projects: [_projectNoDefault],
          settings: settings,
        );

        await _openWizard(tester);
        await tester.tap(find.byKey(const ValueKey('orb-project-p2')));
        await tester.pump();
        expect(
          find.text(
            'Ce projet n’a pas de défaut d’image — créer son orb ouvre '
            'd’abord l’assistant de préréglage d’image ; vous revenez ici '
            'même pour terminer la création.',
          ),
          findsOneWidget,
        );

        // The wizard the gate opens renders in French too.
        await tester.enterText(
          find.byKey(const ValueKey('orb-name')),
          'worker',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('create-orb')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('Assistant de préréglage d’image'), findsOneWidget);
      });
    });

    group('highlight (spec §9.2)', () {
      testWidgets('an initial highlight borders the card', (tester) async {
        // The tab alone (no shell): the one-shot highlight lives on the
        // app-level navigation provider (issue #469 — no shell callback).
        // The chip's tap already landed there, so the tab is mounted with
        // the one-shot on it and applies it on the load microtask.
        final container = ProviderContainer(
          overrides: [
            orbsProvider.overrideWithValue(
              _FakeOrbsRepository(orbs: [_running]),
            ),
            eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
            sessionsProvider.overrideWithValue(_FakeSessionsRepository()),
          ],
        );
        addTearDown(container.dispose);
        container.read(homeNavigationProvider.notifier).orbChipTapped('orb_1');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: Scaffold(body: OrbsTab())),
          ),
        );
        // Elapse real time: the pre-mount chip tap scheduled the autoDispose
        // check on a Timer (no flutter vsync existed yet), and a zero-duration
        // pump never fires it (it would trip the pending-timer invariant).
        // By now the tab listens, so the check keeps the provider alive.
        await tester.pumpAndSettle();

        final card = tester.widget<AppCard>(
          find.byKey(const ValueKey('orb-orb_1')),
        );
        expect(card.highlighted, isTrue);
        // The rendered look stays pinned: the amber border at twice the
        // width (the BoxDecoration border the Container shell used to
        // carry).
        final border = _shellBorder(tester);
        expect(border.color, Colors.amber);
        expect(border.width, 2);
      });

      testWidgets(
        'a highlight update borders the card, consumes the one-shot, and a tap clears it',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
              orbsProvider.overrideWithValue(
                _FakeOrbsRepository(orbs: [_running]),
              ),
              eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
              sessionsProvider.overrideWithValue(_FakeSessionsRepository()),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: Scaffold(body: OrbsTab())),
            ),
          );
          await tester.pump();
          expect(container.read(homeNavigationProvider).orbHighlight, isNull);

          // The chip tap arrives as a provider change (the tab is already
          // mounted in the shell's IndexedStack).
          container
              .read(homeNavigationProvider.notifier)
              .orbChipTapped('orb_1');
          await tester.pump();

          final card = tester.widget<AppCard>(
            find.byKey(const ValueKey('orb-orb_1')),
          );
          expect(card.highlighted, isTrue);
          // The rendered look stays pinned: the amber border at twice the
          // width.
          final border = _shellBorder(tester);
          expect(border.color, Colors.amber);
          expect(border.width, 2);
          // The one-shot is consumed after the frame (the tab reported the
          // highlight applied).
          expect(container.read(homeNavigationProvider).orbHighlight, isNull);

          // Tapping the highlighted card clears it locally (the tap lands
          // on the card's title row — the action buttons absorb their own
          // taps).
          await tester.tapAt(
            tester.getTopLeft(find.byKey(const ValueKey('orb-orb_1'))) +
                const Offset(24, 24),
          );
          await tester.pump();
          final cleared = tester.widget<AppCard>(
            find.byKey(const ValueKey('orb-orb_1')),
          );
          // At rest the card is not highlighted (issue #917) — the highlight
          // only swaps the shell's border for the amber one, and the rest
          // border stays pinned as not-amber (the rendered look).
          expect(cleared.highlighted, isFalse);
          expect(_shellBorder(tester).color, isNot(Colors.amber));
        },
      );
    });
  });
}
