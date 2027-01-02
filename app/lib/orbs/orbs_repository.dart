import 'dart:convert';
import 'dart:io';

import 'package:opencodebridge/core/net/authenticated_http.dart';
import 'package:opencodebridge/core/net/client_pool.dart';
import 'package:opencodebridge/orbs/model/orb.dart';
import 'package:opencodebridge/orbs/model/orb_catalogue.dart';
import 'package:opencodebridge/orbs/model/orb_preset.dart';
import 'package:opencodebridge/sessions/model/session.dart';

/// The app-side data layer of the bridge's orb endpoints (issue #93, #96):
/// the orb list (with the optional PR state), the creation (which blocks
/// for the whole boot), the image rebuild retargeted to every preset
/// (issues #92, #879), the orphaned orb images' read and confirmed cleanup
/// (issue #934), and the explicit
/// orphan cleanup. The app talks only to the bridge (ADR-0001): in server
/// mode that is loopback, in client mode the same API behind the tunnel.
///
/// The plain data layer behind the [orbsProvider] (ADR-0011): it knows how
/// to talk to the bridge, nothing about how it is provided or how long it
/// lives. The Orbs tab's presentation reads it through the provider.
class OrbsRepository {
  OrbsRepository(this._base);

  /// The bridge's base URI, e.g. `http://127.0.0.1:48201/`.
  final Uri _base;

  /// The base URI the repository points at. Exposed so the orbs tab can
  /// build (and re-point) its own sessions and event-stream clients at the
  /// same bridge the repository talks to.
  Uri get base => _base;

  /// Every orb (spec §2.2): the labeled containers — running with their
  /// ephemeral URL, stopped/broken, or `preparing` while their boot is in
  /// flight — plus the labeled volumes without a container (orphans,
  /// surfaced for explicit cleanup). [includePr] (the Orbs tab's badge)
  /// additionally asks for the PR of each branch; the cost is a `gh` call
  /// per row, so the Orbs tab is the only caller that sets it (and it
  /// refreshes on foreground-return, not on a poll).
  Future<List<OrbRecord>> list({bool includePr = false}) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/orbs', query: includePr ? 'pr=1' : null),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final list = decoded is List ? decoded : const <Object?>[];
      return [for (final item in list) OrbRecord.fromJson(item)];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The stored image presets (spec #846, issue #865): `GET
  /// /api/orb/presets` answers `{"presets": […]}` — the preset tier's
  /// descriptors by name, the same surface the agent's `orb_presets` tool
  /// lists from (the UI and the tool are clients of one boundary). The
  /// UI's read carries no session: the human is unrestricted (the #819
  /// host-only guard's null/empty rule). The Orbs tab's Image presets
  /// section renders the rows.
  Future<List<OrbPresetRecord>> listPresets() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/orb/presets'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final list = map['presets'];
      return [
        for (final item in list is List ? list : const <Object?>[])
          OrbPresetRecord.fromJson(item),
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The preset builds' status (issue #935): `GET /api/orb/preset-builds`
  /// answers `{"builds": […]}` — one row per preset whose image build is in
  /// flight (state `building` — the eager builds the create/edit kick, the
  /// spawns' lazy ensures and the rebuild sweep included) and one row per
  /// preset whose last eager build failed (state `failed`, its `reason`
  /// the badge's tap text). The Image presets section reads it once on
  /// load and polls it **only while a build is in flight** (the
  /// event-driven read — never a standing poll, the repo's anti-polling
  /// culture). Failures surface as [OrbsRepositoryError].
  Future<List<OrbPresetBuildStatus>> presetBuildStatus() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/orb/preset-builds'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final list = map['builds'];
      return [
        for (final item in list is List ? list : const <Object?>[])
          OrbPresetBuildStatus.fromJson(item),
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The app's Catalogue (spec #846, issue #847): `GET
  /// /api/orb/catalogue` answers `{"entries": […]}` — every catalogue entry
  /// with its name, its kind (toolchain or service) and its resolved pinned
  /// version. The catalogue grows with app releases, never a runtime edit;
  /// the preset wizard's COMPOSITION (#869) renders its chips grouped by
  /// kind from this read. The UI's read carries no session: the human is
  /// unrestricted (the #819 host-only guard's null/empty rule).
  Future<List<OrbCatalogueRow>> listCatalogue() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/orb/catalogue'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final list = map['entries'];
      return [
        for (final item in list is List ? list : const <Object?>[])
          OrbCatalogueRow.fromJson(item),
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The project's detected stacks (spec #846, issue #867): `GET /api/orb/stacks`
  /// with the `project=<id>` query answers `{"project": …, "stacks": […]}` — the
  /// stacks the project's checkout declares, read **fresh from the host working
  /// tree at every open** (no caching): the root-level manifests mapped to
  /// catalogue picks and the `.env` services with a local host. The preset
  /// wizard's COMPOSITION (#869) pre-selects its catalogue chips from them when
  /// the human creates a new preset. The UI's read carries no session: the
  /// human is unrestricted (the #819 host-only guard's null/empty rule).
  Future<List<OrbStackRow>> listStacks(String projectId) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(
          path: 'api/orb/stacks',
          query: 'project=${Uri.encodeComponent(projectId)}',
        ),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final list = map['stacks'];
      return [
        for (final item in list is List ? list : const <Object?>[])
          OrbStackRow.fromJson(item),
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The preset create (spec #846, issue #850's endpoint; the UI's create
  /// flow is #866): `POST /api/orb/presets` with the descriptor body — the
  /// name and the pick fields (an absent field is an empty list). The
  /// store validates the whole descriptor and answers 201 with the stored
  /// row. Failures surface as [OrbPresetError]: the 400 `invalid_body` /
  /// `invalid_preset` / `toolchain_unknown` refusals (the reason in
  /// `details`) and the 409 `preset_name_taken` conflict. The UI's write
  /// carries no session: the human is unrestricted (the #819 host-only
  /// guard's null/empty rule).
  Future<OrbPresetRecord> createPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orb/presets'),
        body: jsonEncode({
          'name': name,
          'toolchains': toolchains,
          'services': services,
          'packages': packages,
          'sources': sources,
        }),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.created) {
        return OrbPresetRecord.fromJson(jsonDecode(body));
      }
      throw _presetError(response.statusCode, body);
    } on OrbPresetError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The preset edit (spec #846, issue #864's endpoint; the UI's edit flow
  /// is #866): `PUT /api/orb/presets` with the same descriptor body — a
  /// **full replacement with no rename**: the name is the immutable
  /// reference key, an absent pick field is an empty list (no merge), the
  /// written row carries the key's name. Success is 200 with the replaced
  /// row. A 404 `preset_not_found` (edit never creates) or a descriptor
  /// refusal is an [OrbPresetError].
  Future<OrbPresetRecord> editPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'PUT',
        _base.replace(path: 'api/orb/presets'),
        body: jsonEncode({
          'name': name,
          'toolchains': toolchains,
          'services': services,
          'packages': packages,
          'sources': sources,
        }),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) {
        return OrbPresetRecord.fromJson(jsonDecode(body));
      }
      throw _presetError(response.statusCode, body);
    } on OrbPresetError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The preset delete (spec #846, issue #864's endpoint; the UI's delete
  /// flow is #866): `DELETE /api/orb/presets` with the `{"name": …}` body.
  /// The delete **succeeds while the preset is referenced** — the answer
  /// carries `usedBy` (the projects whose image default names it; the
  /// references stay stored, the consumer-side fallout is the referencing
  /// tickets'). Success is 200 with `{"name": …, "usedBy": […]}`; a 404
  /// `preset_not_found` is an [OrbPresetError].
  Future<OrbPresetDeleteResult> deletePreset(String name) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'DELETE',
        _base.replace(path: 'api/orb/presets'),
        body: jsonEncode({'name': name}),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) {
        final decoded = jsonDecode(body);
        final map = decoded is Map<String, Object?> ? decoded : const {};
        final usedBy = map['usedBy'];
        return OrbPresetDeleteResult(
          name: map['name'] is String ? map['name'] as String : name,
          usedBy: usedBy is List
              ? [
                  for (final item in usedBy)
                    if (item is String) item,
                ]
              : const [],
        );
      }
      throw _presetError(response.statusCode, body);
    } on OrbPresetError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// A project's image default (spec #846, issue #855's store; the
  /// invitation section's read is #872): `GET
  /// /api/orb/image-defaults?project=…` answers 200 with `{"project": …,
  /// "preset": …}` — the stored preset name, or `null` when the project has
  /// no default: the absence **is the invitation state** (GLOSSARY: Image
  /// default / Invitation — a project without a default shows the
  /// invitation), a fact the UI renders, never an error. The UI's read
  /// carries no session: the human is unrestricted (the #819 host-only
  /// guard's null/empty rule).
  Future<String?> imageDefault(String projectId) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(
          path: 'api/orb/image-defaults',
          query: 'project=${Uri.encodeComponent(projectId)}',
        ),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final preset = map['preset'];
      return preset is String ? preset : null;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// Bind a project's image default (spec #846, issue #855's store; the
  /// wizard's confirm action is #871): `POST /api/orb/image-defaults`
  /// with the `{"project": …, "preset": …}` body — the bridge resolves the
  /// reference against the preset tier before storing it (a name the tier
  /// does not carry is the family's named 404 `preset_not_found`, an
  /// [OrbPresetError]; a malformed body is a 400 `invalid_body`). Success
  /// is 200 with the stored pair — a set replaces the project's previous
  /// reference (there is no clear-default action, spec #846). The UI's
  /// write carries no session: the human is unrestricted (the #819
  /// host-only guard's null/empty rule).
  Future<void> setImageDefault(String projectId, String preset) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orb/image-defaults'),
        body: jsonEncode({'project': projectId, 'preset': preset}),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw _presetError(response.statusCode, body);
      }
    } on OrbPresetError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// Create the orb [name] in [project] (spec §2.3). The bridge blocks for
  /// the whole boot (up to its 10-minute wait) before answering 201 — the
  /// create wizard keeps its sheet open over that wait and streams the
  /// staged boot log from the events stream, so the POST is fire-and-track,
  /// not a spinner. Failures surface as [OrbCreateError] (the up-front
  /// refusals, the taken name, the failed boot with its log tail).
  Future<OrbRecord> create(String projectId, String name) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs'),
        body: jsonEncode({'project': projectId, 'name': name}),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.created) {
        return OrbRecord.fromJson(jsonDecode(body));
      }
      throw _createError(response.statusCode, body);
    } on OrbCreateError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The explicit image rebuild retargeted to every preset (spec §5.3,
  /// issues #92/#879): `POST /api/orb/image/rebuild` rebuilds **every
  /// preset's expected image** — the sweep iterates the preset tier and
  /// rebuilds each `orb:<slug>-<hash>` from its generated context (the
  /// mechanism base built once at the ensure chain's head, issue #849) —
  /// and answers `{"tags": […]}`, the rebuilt images' tags (the snackbar
  /// names them); the build logs stream as events. A 503
  /// `docker_unavailable` or a 502 failure (the named `docker_build_failed`
  /// of the first failed build) is an [OrbsRepositoryError].
  Future<List<String>> rebuildImage() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orb/image/rebuild'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final tags = decoded is Map<String, Object?> ? decoded['tags'] : null;
      return tags is List
          ? [
              for (final item in tags)
                if (item is String) item,
            ]
          : const <String>[];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The explicit orphan cleanup (spec §2.2 — never auto-deleted): removes
  /// the orphan's labeled volumes and its state dir. A 404 (no such orphan)
  /// or a 409 `orb_exists` (a container still exists) is an
  /// [OrbsRepositoryError] carrying the wire code.
  Future<void> deleteOrphan(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'DELETE',
        _base.replace(path: 'api/orbs/$id'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.noContent) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The orphaned orb images (issue #934): `GET /api/orb/image/orphans`
  /// answers `{"orphans": [{"tag": …, "sizeBytes": …}]}` — every `orb:*`
  /// image that is neither the current expected base tag, nor the expected
  /// tag of a stored preset, nor referenced by a stored orb record (running
  /// or stopped). The Orbs tab's cleanup confirmation lists them before
  /// anything is deleted. A 503 `docker_unavailable` or a 502
  /// `docker_unreachable` is an [OrbsRepositoryError].
  Future<List<OrbOrphanImage>> orphanImages() async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/orb/image/orphans'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, _detail(body));
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final list = map['orphans'];
      return [
        for (final item in list is List ? list : const <Object?>[])
          if (item is Map<String, Object?>) OrbOrphanImage.fromJson(item),
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The confirmed orphan-image cleanup (issue #934): `POST
  /// /api/orb/image/cleanup` with `{"tags": […]}` — the tags the
  /// confirmation dialog confirmed — deletes exactly them and answers
  /// `{"deleted": […]}`, the tags actually removed. The bridge
  /// re-validates each tag against the CURRENT orphan set (a tag that
  /// stopped being orphaned is skipped, never deleted). The first daemon
  /// refusal stops the sweep and surfaces as an [OrbsRepositoryError]
  /// carrying the wire `details` — docker's real reason (an image in use),
  /// never swallowed.
  Future<List<String>> cleanupOrphanImages(List<String> tags) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orb/image/cleanup'),
        body: jsonEncode({'tags': tags}),
        contentType: ContentType.json,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, _detail(body));
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final deleted = map['deleted'];
      return [
        for (final item in deleted is List ? deleted : const <Object?>[])
          if (item is String) item,
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The protected deletion (issue #98, spec §2.7): `DELETE /api/orbs/<id>`
  /// — the bridge evaluates the deletion guard (dirty tree, unpushed
  /// commits) and refuses with a 409 `deletion_refused` (an
  /// [OrbsRepositoryError] carrying the code) unless [force] overrides it (the
  /// explicit human force-delete — the card's confirm dialog). An `orphan`
  /// record goes through the orphan cleanup (its 404 surfaces here too); a
  /// 204 is the removal (container, volumes, state dir).
  Future<void> delete(String id, {bool force = false}) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'DELETE',
        _base.replace(path: 'api/orbs/$id'),
        body: force ? jsonEncode({'force': true}) : null,
        contentType: force ? ContentType.json : null,
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.noContent) {
        throw OrbsRepositoryError(response.statusCode, _detail(body));
      }
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The per-orb image update (issue #98, spec §2.8): the bridge recreates
  /// the container on the current image over the same volumes (the
  /// workspace preserved, the marker untouched — a stopped orb stays
  /// stopped, a running orb comes back running). The bridge blocks for the
  /// whole re-boot of a running orb; a failure surfaces as an
  /// [OrbCreateError] (the 400 `not_updatable` / `update_busy` refusals and
  /// the 502 `orb_boot_failed` with its log tail) or an [OrbsRepositoryError]
  /// (the 503 when the orb password cannot be read).
  Future<OrbRecord> update(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs/$id/update'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) {
        return OrbRecord.fromJson(jsonDecode(body));
      }
      throw _createError(response.statusCode, body);
    } on OrbCreateError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The `docker cp` export (issue #98, spec §3.4): the bridge writes a
  /// lossless tar.gz of the orb's whole workspace next to the project's
  /// local clone and answers 200 with its path. A failure surfaces as an
  /// [OrbCreateError] (the 400 `missing_checkout` / `missing_workspace`
  /// refusals) or an [OrbsRepositoryError].
  Future<String> export(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs/$id/export'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) {
        final decoded = jsonDecode(body);
        final path = decoded is Map<String, Object?> ? decoded['path'] : null;
        return path is String ? path : '';
      }
      throw _createError(response.statusCode, body);
    } on OrbCreateError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The orb stop (issue #97, spec §2.5): the single trigger for every orb
  /// death path — every session exported to the host checkout and deleted
  /// from the orb only after its import, the container stopped last, the
  /// `ocb.stopped` marker set. The bridge blocks until the move and the
  /// stop are done (the card keeps its "stopping" state open over the
  /// wait); a re-issue while stopped is a safe no-op 204. A failure
  /// surfaces as an [OrbsRepositoryError] (the 503 `opencode_unavailable` when
  /// the host CLI or service is missing, the 502 `session_move_failed`
  /// with its detail, the 502 `docker_unreachable`, or the 404 of an
  /// unknown id).
  Future<void> stop(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs/$id/stop'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.noContent) {
        throw OrbsRepositoryError(response.statusCode, _detail(body));
      }
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The orb wake (issue #97, spec §2.4): re-runs the full start path on
  /// the same container/volumes/state — the `.env*` re-injection, the
  /// config/auth re-copy, `docker start`, the boot wait — and removes the
  /// `ocb.stopped` marker only on success. The bridge blocks for the whole
  /// boot before answering 200 with the running record. A failure surfaces
  /// as an [OrbCreateError] (the 400 `not_wakeable` refusal and the 502
  /// `orb_boot_failed` with its log tail) or an [OrbsRepositoryError].
  Future<OrbRecord> wake(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs/$id/wake'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) {
        return OrbRecord.fromJson(jsonDecode(body));
      }
      throw _createError(response.statusCode, body);
    } on OrbCreateError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// Create a session on the running orb [id] (issue #97, spec §9.5): the
  /// new session's working directory is the orb's workspace
  /// (`/workspace`), and the returned row is stamped with the orb. A
  /// stopped orb refuses with the 400 `not_running` (an [OrbCreateError])
  /// — wake it first.
  Future<Session> createSessionOnOrb(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs/$id/sessions'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.created) {
        return Session.fromJson(jsonDecode(body));
      }
      throw _createError(response.statusCode, body);
    } on OrbCreateError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The orb's sessions (issue #722): every session the orb ran — the live
  /// ones the bridge's service still lists and the task records' ones that
  /// are gone — with each one's id, state (`running` / `idle` / `settled` /
  /// `dead`), turn count, and token usage (input / output / reasoning). The
  /// Orbs tab's detail sheet (the card's tap) reads it; the agent tooling
  /// consumes the same bridge endpoint.
  Future<List<OrbSessionRow>> sessionsForOrb(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'GET',
        _base.replace(path: 'api/orbs/$id/sessions'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw OrbsRepositoryError(response.statusCode, body);
      }
      final decoded = jsonDecode(body);
      final map = decoded is Map<String, Object?> ? decoded : const {};
      final list = map['sessions'];
      return [
        for (final item in list is List ? list : const <Object?>[])
          OrbSessionRow.fromJson(item),
      ];
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The broken orb's start-with-fresh-state (issue #102, spec §9.4): the
  /// full wake over a recreated state dir — keeps the workspace (the
  /// uncommitted work included), loses the in-orb sessions. Only a
  /// `broken:state` orb answers; anything else is the 400 refusal (an
  /// [OrbCreateError]), a failed boot the 502 `orb_boot_failed` with its
  /// log tail.
  Future<OrbRecord> startWithFreshState(String id) async {
    try {
      final response = await bridgeRequest(
        sharedClientPool.forBase(_base),
        'POST',
        _base.replace(path: 'api/orbs/$id/fresh-state'),
      );
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) {
        return OrbRecord.fromJson(jsonDecode(body));
      }
      throw _createError(response.statusCode, body);
    } on OrbCreateError {
      rethrow;
    } on OrbsRepositoryError {
      rethrow;
    } catch (error) {
      throw OrbsRepositoryError(0, '$error');
    }
  }

  /// The user-facing text of a wire error body: its `details` field, its
  /// `error` code when there are none, or the raw body.
  static String _detail(String body) {
    final decoded = const JsonDecoder().convert(body);
    final map = decoded is Map<String, Object?> ? decoded : const {};
    final details = map['details'] is String ? map['details'] as String : null;
    if (details != null) return details;
    final code = map['error'] is String ? map['error'] as String : null;
    return code ?? body;
  }

  /// The wire error of a failed preset write, decoded to [OrbPresetError]:
  /// the refusal's `details` when there is one, its `error` code when
  /// there are none — the family's 500 catch-all included.
  static OrbPresetError _presetError(int statusCode, String body) {
    final decoded = const JsonDecoder().convert(body);
    final map = decoded is Map<String, Object?> ? decoded : const {};
    final code = map['error'] is String ? map['error'] as String : '';
    final details = map['details'] is String ? map['details'] as String : null;
    return OrbPresetError(statusCode: statusCode, code: code, details: details);
  }

  /// The wire error of a failed create, decoded to [OrbCreateError]:
  /// `name_taken` (409), the up-front refusals (400, code + details), and
  /// the failed boot (502 `orb_boot_failed`, with its log tail).
  OrbCreateError _createError(int statusCode, String body) {
    final decoded = const JsonDecoder().convert(body);
    final map = decoded is Map<String, Object?> ? decoded : const {};
    final code = map['error'] is String ? map['error'] as String : '';
    final details = map['details'] is String ? map['details'] as String : null;
    final logTail = map['logTail'] is List
        ? [
            for (final line in (map['logTail'] as List))
              if (line is String) line,
          ]
        : const <String>[];
    return OrbCreateError(
      statusCode: statusCode,
      code: code,
      details: details,
      logTail: logTail,
    );
  }
}

/// A refusal or failure of the orb creation (spec §2.3), carrying the wire
/// `error` code, the clear [details], and the boot [logTail] when the boot
/// failed (the 502 `orb_boot_failed` path).
class OrbCreateError implements Exception {
  const OrbCreateError({
    required this.statusCode,
    required this.code,
    this.details,
    this.logTail = const [],
  });

  /// The `name_taken` conflict.
  static const String nameTaken = 'name_taken';

  /// The failed boot (the `orb_boot_failed` 502).
  static const String bootFailed = 'orb_boot_failed';

  /// The HTTP status (409 `name_taken`, 400 refusal, 502 boot failure).
  final int statusCode;

  /// The wire `error` code (`name_taken`, a refusal code such as
  /// `no_remote`, `orb_boot_failed`).
  final String code;

  /// The clear message for the user (the refusal's detail, the boot
  /// failure's reason).
  final String? details;

  /// The last container-log lines when the boot failed (most recent last).
  final List<String> logTail;

  @override
  String toString() => 'OrbCreateError($statusCode: $code)';
}

/// A failure of a bridge orb endpoint other than a named create refusal
/// (the bridge's status, 0 when the bridge could not be reached at all —
/// e.g. the 503 `docker_unavailable` of a host without docker, or the
/// 404/409 of the orphan cleanup).
class OrbsRepositoryError implements Exception {
  const OrbsRepositoryError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'OrbsRepositoryError($statusCode: $message)';
}

/// A refusal of an image preset write (spec #846, issue #866): the wire
/// `error` code and the clear [details] — the 400 `invalid_preset` /
/// `toolchain_unknown` descriptor refusals (the catalogue's reason), the
/// 409 `preset_name_taken` conflict (the name is the globally-unique
/// reference key), the 404 `preset_not_found` of an edit/delete against an
/// unknown name.
class OrbPresetError implements Exception {
  const OrbPresetError({
    required this.statusCode,
    required this.code,
    this.details,
  });

  /// The taken-name conflict (409).
  static const String nameTaken = 'preset_name_taken';

  /// The unknown-name 404 (the edit/delete surface's named refusal).
  static const String notFound = 'preset_not_found';

  /// The HTTP status (400 refusal, 404 unknown, 409 taken).
  final int statusCode;

  /// The wire `error` code (`preset_name_taken`, `preset_not_found`,
  /// `invalid_preset`, `toolchain_unknown`).
  final String code;

  /// The clear message for the user (the refusal's detail).
  final String? details;

  @override
  String toString() => 'OrbPresetError($statusCode: $code)';
}

/// The answer of a successful preset delete (issue #864's wire): the
/// deleted name and the projects whose image default still references it —
/// the delete succeeds while referenced; the references stay stored.
class OrbPresetDeleteResult {
  const OrbPresetDeleteResult({required this.name, this.usedBy = const []});

  /// The deleted preset's name.
  final String name;

  /// The projects whose image default names the deleted preset.
  final List<String> usedBy;

  @override
  String toString() => 'OrbPresetDeleteResult(name: $name, usedBy: $usedBy)';
}

/// One orphaned orb image (issue #934): the tag (`orb:<…>`) and its size on
/// disk in bytes — the orphan set's row, listed by the cleanup's
/// confirmation dialog before anything is deleted.
class OrbOrphanImage {
  const OrbOrphanImage({required this.tag, required this.sizeBytes});

  /// Decodes one wire row (`{"tag": …, "sizeBytes": …}`).
  factory OrbOrphanImage.fromJson(Map<String, Object?> json) {
    final tag = json['tag'];
    final size = json['sizeBytes'];
    return OrbOrphanImage(
      tag: tag is String ? tag : '',
      sizeBytes: size is int ? size : 0,
    );
  }

  /// The image tag (`orb:<…>`).
  final String tag;

  /// The image's size on disk, in bytes.
  final int sizeBytes;

  @override
  String toString() => 'OrbOrphanImage($tag, $sizeBytes B)';
}
