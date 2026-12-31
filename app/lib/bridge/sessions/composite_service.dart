import '../../sessions/model/command.dart';
import '../../sessions/model/message.dart';
import '../../sessions/model/permission.dart';
import '../../sessions/model/question.dart';
import '../../sessions/model/session_detail.dart';
import '../core/opencode/opencode_http_service.dart';
import '../core/opencode/opencode_service.dart';
import '../events/orb_upstream_source.dart';

/// The aggregate [OpencodeService] over the shared host service and every
/// running orb (issue #95, spec §7.2): the app cannot tell an orb session
/// from a host session.
///
/// - The home-list reads ([listSessions], [activeSessionIds], [projectNames])
///   merge the host and every running orb into one stream; the composite
///   stamps each orb session with its [OpencodeSession.orb] id.
/// - The per-session operations route by an in-memory `sessionID -> orb`
///   table (session ids are globally unique). Every route first reconciles
///   the upstream set (a stopped or respawned orb is handled at once); a
///   table miss triggers one registration pass; still unknown falls back to
///   the host.
/// - The per-orb descriptor has no file (spec §7.1): the URL is the running
///   orb record's ephemeral URL and the password is the last `server
///   password` line of the orb's container log, both re-derived at every
///   refresh. The derivation and the reachability gate live in one place —
///   the live-orb-upstreams module ([OrbUpstreamSource], wired once by the
///   composition root, issue #278) — and the composite reads its live set
///   from there: a started orb that passes the gate gets an upstream,
///   everything else gets none.
///
/// Degradation: a host failure propagates (the host is primary); a per-orb
/// failure is swallowed (that orb's rows/routing degrade for this pass and
/// the next refresh re-tries). The readers snapshot the upstream set before
/// iterating across awaits, so a reconcile racing a read (a spawn burst)
/// degrades per-entry, never throws ConcurrentModificationError (issue #811).
class CompositeOpencodeService implements OpencodeService {
  CompositeOpencodeService({
    required this.host,
    required this.upstreams,
    this.upstreamFactory = _defaultUpstreamFactory,
  });

  /// The per-orb client: the same HTTP service as the host, pointed at the
  /// orb's ephemeral URL with the orb's derived password (Basic
  /// `opencode:<password>`, spec §7.1).
  static OpencodeService _defaultUpstreamFactory(
    Uri baseUrl,
    String password,
  ) => OpencodeHttpService(baseUrl: baseUrl, password: password);

  final OpencodeService host;

  /// The live upstream facts (issue #274, owned by the live-orb-upstreams
  /// module, issue #278: wired once by the composition root, read here —
  /// the descriptor derivation and the reachability gate are not re-encoded
  /// in the composite). The docker-down degradation is owned by the source:
  /// [OrbUpstreamSource.live] yields an empty set (host-only) and never
  /// throws.
  final OrbUpstreamSource upstreams;

  /// Builds the per-orb client from its ephemeral URL + derived password
  /// (injectable for tests; the default is the same HTTP client as the host).
  final OpencodeService Function(Uri baseUrl, String password) upstreamFactory;

  /// The live per-orb services, keyed by orb id.
  final Map<String, _OrbUpstream> _upstreams = {};

  /// The routing table: session id -> orb id (only orb sessions are
  /// registered; an unregistered id belongs to the host).
  final Map<String, String> _owner = {};

  Future<void>? _refreshing;

  /// Closes the composite's per-orb upstream clients (issue #841): the
  /// services the reconcile built for the live orbs. The host service is
  /// shared (injected) — never closed here. Idempotent: a second call is a
  /// no-op (the map is cleared).
  @override
  void dispose() {
    for (final upstream in _upstreams.values.toList()) {
      upstream.service.dispose();
    }
    _upstreams.clear();
  }

  @override
  Future<List<OpencodeSession>> listSessions() async {
    await _refresh();
    final all = <OpencodeSession>[];
    all.addAll(await host.listSessions()); // A host failure propagates.
    // Issue #811: the live map is snapshotted before the iteration crosses
    // awaits — a concurrent `_reconcileUpstreams` (a spawn burst's route)
    // mutates `_upstreams` mid-iteration, and the map iterator would throw
    // ConcurrentModificationError. The snapshot's entries are immutable
    // (_OrbUpstream is const): an orb dropped mid-read degrades per-entry
    // below (its rows skip this pass), a spawned one rides the next refresh.
    for (final entry in _upstreams.entries.toList()) {
      try {
        all.addAll([
          for (final session in await entry.value.service.listSessions())
            OpencodeSession(
              id: session.id,
              title: session.title,
              projectId: session.projectId,
              created: session.created,
              location: session.location,
              orb: entry.key,
              // The rebuild copies only the model's fields: the archived
              // fact must ride through or an archived orb session would
              // leak into the home list as unarchived (research Q4).
              archived: session.archived,
              model: session.model,
            ),
        ]);
      } catch (_) {
        // A degraded orb is absent from the home list for this pass.
      }
    }
    return all;
  }

  @override
  Future<Map<String, String>> projectNames() async {
    await _refresh();
    final names = <String, String>{};
    // Issue #811: snapshot before iterating across awaits (see listSessions).
    for (final entry in _upstreams.entries.toList()) {
      try {
        names.addAll(await entry.value.service.projectNames());
      } catch (_) {
        // A degraded orb contributes no names for this pass.
      }
    }
    names.addAll(await host.projectNames()); // The host wins on a shared id.
    return names;
  }

  @override
  Future<Set<String>> activeSessionIds() async {
    await _refresh();
    final active = <String>{...await host.activeSessionIds()};
    // Issue #811: snapshot before iterating across awaits (see listSessions).
    for (final entry in _upstreams.entries.toList()) {
      try {
        active.addAll(await entry.value.service.activeSessionIds());
      } catch (_) {
        // A degraded orb contributes no active ids for this pass.
      }
    }
    return active;
  }

  // The per-session operations: routed through the `sessionID -> orb` table.

  @override
  Future<SessionDetail> getDetail(String id) async =>
      (await _route(id)).getDetail(id);

  /// The light identity read (issue #272): routed through the `sessionID ->
  /// orb` table exactly as [getDetail] (the same degraded-orb posture as the
  /// other per-session ops) — a known orb session probes the orb, an unknown
  /// id falls back to the host, whose 404 for an id it does not have is the
  /// "the service no longer has this id" the pin write's existence check
  /// reads.
  @override
  Future<OpencodeSession> probe(String id) async =>
      (await _route(id)).probe(id);

  /// The session's per-session permission rules (spec #420): routed through
  /// the `sessionID -> orb` table exactly as the other per-session ops — the
  /// rules apply wherever the session lives, and a session no orb claims
  /// resolves to the host.
  @override
  Future<List<Map<String, Object?>>> sessionPermissions(String id) async =>
      (await _route(id)).sessionPermissions(id);

  @override
  Future<List<SessionMessage>> getMessages(String id) async =>
      (await _route(id)).getMessages(id);

  @override
  Future<MessagePage> getMessagesPage(
    String id, {
    int limit = 50,
    String? cursor,
  }) async =>
      (await _route(id)).getMessagesPage(id, limit: limit, cursor: cursor);

  @override
  Future<void> prompt(
    String id,
    String text, {
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  }) async => (await _route(id)).prompt(id, text, files: files, skills: skills);

  @override
  Future<bool> waitIdle(
    String id, {
    Duration timeout = const Duration(seconds: 25),
  }) async => (await _route(id)).waitIdle(id, timeout: timeout);

  @override
  Future<List<PermissionRequest>> pendingPermissions(String id) async =>
      (await _route(id)).pendingPermissions(id);

  @override
  Future<void> replyPermission(
    String id,
    String requestID,
    PermissionReply reply,
  ) async => (await _route(id)).replyPermission(id, requestID, reply);

  @override
  Future<List<QuestionForm>> pendingQuestions(String id) async =>
      (await _route(id)).pendingQuestions(id);

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) async => (await _route(id)).answerQuestion(id, formID, answers);

  @override
  Future<void> dismissQuestion(String id, String formID) async =>
      (await _route(id)).dismissQuestion(id, formID);

  @override
  Future<void> runCommand(String id, String name, String text) async =>
      (await _route(id)).runCommand(id, name, text);

  @override
  Future<ModelRef?> currentModel(String id) async =>
      (await _route(id)).currentModel(id);

  @override
  Future<void> setModel(String id, ModelRef model) async =>
      (await _route(id)).setModel(id, model);

  @override
  Future<void> setAgent(String id, String agentId) async =>
      (await _route(id)).setAgent(id, agentId);

  @override
  Future<void> activateSkill(String id, String skillId) async =>
      (await _route(id)).activateSkill(id, skillId);

  @override
  Future<void> compact(String id) async => (await _route(id)).compact(id);

  @override
  Future<void> undo(String id) async => (await _route(id)).undo(id);

  @override
  Future<void> redo(String id) async => (await _route(id)).redo(id);

  @override
  Future<void> cancelTurn(String id) async => (await _route(id)).cancelTurn(id);

  @override
  Future<bool> canCancelTurn(String id) async {
    // The interrupt capability is a per-*client* fact (issue #165/#251): the
    // service answers it statelessly from its remembered probe (the [OpencodeHttpService]
    // reads `_interruptRoute != false` — the id is ignored). So the composite
    // only needs to pick the right client, and it does so from the routing
    // table in memory (the `sessionID -> orb` lookup) — no full per-id routing
    // pass (no `_reconcileUpstreams`, no `_registerOwners`, no docker / orb
    // session-list round-trip) is spent for a stateless answer. An unregistered
    // id belongs to the host, exactly as the full `_route` would resolve it.
    // (The detail read that asks this refreshes the table first via
    // [activeSessionIds], so the owner is already known.)
    final upstream = _upstreamFor(_owner[id]);
    return (upstream?.service ?? host).canCancelTurn(id);
  }

  @override
  Future<String> fork(String id) async {
    final service = await _route(id);
    final newId = await service.fork(id);
    final parentOrb = _owner[id];
    if (parentOrb != null) _owner[newId] = parentOrb; // The child lives on
    // the parent's service.
    return newId;
  }

  @override
  Future<void> rename(String id, String title) async =>
      (await _route(id)).rename(id, title);

  /// The JSON-passthrough family (ticket #716): one member instead of the
  /// ten delegations it replaces. The per-session reads route through the
  /// `sessionID -> orb` table exactly as the other per-session ops did;
  /// the global reads go to the host (the registries are identical across
  /// orbs, spec §7.4).
  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async {
    if (!read.perSession) return host.read(read);
    return (await _route(sessionId!)).read(read, sessionId: sessionId);
  }

  @override
  Future<void> move(String id, String directory) async =>
      (await _route(id)).move(id, directory);

  @override
  Future<String> generate(String id, String prompt) async =>
      (await _route(id)).generate(id, prompt);

  @override
  Future<List<String>> findFiles(String id, String query) async =>
      (await _route(id)).findFiles(id, query);

  @override
  Future<void> deleteSession(String id) async {
    final service = await _route(id);
    await service.deleteSession(id);
    _owner.remove(id);
  }

  @override
  Future<void> archive(String id, bool archived) async =>
      (await _route(id)).archive(id, archived);

  // The host-only surface: the registries are identical across orbs (spec
  // §7.4) and creation happens on the host.

  @override
  Future<List<OpencodeProject>> projects() => host.projects();

  @override
  Future<OpencodeSession> createSession(
    String projectId, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) => host.createSession(
    projectId,
    model: model,
    agent: agent,
    permissions: permissions,
  );

  @override
  Future<OpencodeSession> createSessionInDirectory(
    String directory, {
    ModelRef? model,
    String? agent,
    List<Map<String, Object?>>? permissions,
  }) => host.createSessionInDirectory(
    directory,
    model: model,
    agent: agent,
    permissions: permissions,
  );

  /// The open session's project's custom commands (issue #610): routed by
  /// the session id like every other per-session op — an orb session's `/`
  /// menu must list its own orb project's commands, not the host's.
  @override
  Future<List<OpencodeCommand>> listCommands(String id) async =>
      (await _route(id)).listCommands(id);

  @override
  Future<List<ModelOption>> listModels() => host.listModels();

  @override
  Future<List<AgentOption>> listAgents() => host.listAgents();

  /// The open session's project's skills (issue #610): routed by the session
  /// id like every other per-session op — an orb session's `@` menu must
  /// list its own orb project's skills, not the host's.
  @override
  Future<List<SkillOption>> listSkills(String id) async =>
      (await _route(id)).listSkills(id);

  @override
  Future<String> connectIntegration(String integrationId, String methodId) =>
      host.connectIntegration(integrationId, methodId);

  @override
  Future<void> reload() => host.reload();

  // ------------------------------------------------------------------------
  // The orb set + routing table.

  /// The service a session id routes to: the owning orb's current upstream
  /// when the table knows it, else one registration pass (a late-discovered
  /// orb's sessions), and, if still unknown, the host. The upstream set is
  /// reconciled first, so a stopped or respawned orb is handled even while
  /// the table still points at its id.
  Future<OpencodeService> _route(String id) async {
    await _coalesced(_reconcileUpstreams);
    final upstream = _upstreamFor(_owner[id]);
    if (upstream != null) return upstream.service;
    await _coalesced(_registerOwners);
    final retried = _upstreamFor(_owner[id]);
    if (retried != null) return retried.service;
    return host;
  }

  _OrbUpstream? _upstreamFor(String? orbId) {
    if (orbId == null) return null;
    return _upstreams[orbId];
  }

  /// Coalesced step: concurrent callers share one in-flight pass.
  Future<void> _coalesced(Future<void> Function() step) {
    final inFlight = _refreshing;
    if (inFlight != null) return inFlight;
    final future = step();
    _refreshing = future;
    future.whenComplete(() {
      if (identical(_refreshing, future)) _refreshing = null;
    });
    return future;
  }

  /// The full pass the home-list reads take: reconcile the upstream set,
  /// then register the live orbs' sessions in the routing table.
  Future<void> _refresh() => _coalesced(() async {
    await _reconcileUpstreams();
    await _registerOwners();
  });

  /// Reconciles the live per-orb upstream set with the module's live set
  /// (a respawned orb has a new port/password, so its `(url, password)`
  /// key changes): a started orb that passes the gate gets an upstream, a
  /// stopped or gate-less one's is dropped (and its table entries
  /// cleared), a changed key's is replaced. The descriptor derivation and
  /// the reachability gate are the module's ([OrbUpstreamSource.live] →
  /// [OrbUpstream.reachable]) — read here, not re-encoded.
  Future<void> _reconcileUpstreams() async {
    final liveUpstreams = await upstreams.live();
    final live = <String>{};
    for (final upstream in liveUpstreams) {
      live.add(upstream.id);
      final existing = _upstreams[upstream.id];
      if (existing != null && existing.key == upstream.key) continue;
      // The new service is built first, then the replaced one is closed
      // (issue #841 — the same close-on-replace the events composite
      // already does): a respawned orb's wake mints a fresh password, so
      // the key changes and the old client would otherwise leak its pooled
      // connection (and its file descriptors) for the life of the bridge.
      // A factory failure leaves the old entry untouched.
      final service = upstreamFactory(
        Uri.parse(upstream.url),
        upstream.password,
      );
      existing?.service.dispose();
      _upstreams[upstream.id] = _OrbUpstream(
        key: upstream.key,
        service: service,
      );
    }
    for (final gone
        in _upstreams.keys.where((id) => !live.contains(id)).toList()) {
      final removed = _upstreams.remove(gone)!;
      // The dropped orb's service is closed too (issue #841): its upstream
      // is gone (stopped, gate-less) — the client must not outlive it.
      removed.service.dispose();
      for (final sessionId in _owner.keys.toList()) {
        if (_owner[sessionId] == gone) _owner.remove(sessionId);
      }
    }
  }

  /// Registers the live orbs' sessions in the routing table (an unregistered
  /// id belongs to the host). A degraded orb is simply absent for this pass;
  /// an earlier entry stands until its orb is dropped.
  Future<void> _registerOwners() async {
    // Issue #811: snapshot before iterating across awaits (see listSessions) —
    // the same live-map shape as the readers above; the snapshot keeps this
    // pass safe against a reconcile mutating `_upstreams` mid-iteration
    // however the coalesced passes interleave.
    for (final entry in _upstreams.entries.toList()) {
      try {
        final sessions = await entry.value.service.listSessions();
        for (final session in sessions) {
          _owner[session.id] = entry.key;
        }
      } catch (_) {
        // The orb is unreachable right now: any earlier table entry stands
        // (degraded), the next pass re-tries.
      }
    }
  }
}

/// One live per-orb service and the `(url, password)` key it was derived
/// from (a key change — a respawn's new port/password — replaces it).
class _OrbUpstream {
  const _OrbUpstream({required this.key, required this.service});

  final String key;
  final OpencodeService service;
}
