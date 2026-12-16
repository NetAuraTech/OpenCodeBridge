import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import '../../core/host/host_platform_adapter_selector.dart';
import '../../orbs/model/orb.dart';
import '../../sessions/model/session.dart';
import '../docker/docker_repository_contract.dart';
import '../events/event_publisher.dart';
import '../core/opencode/opencode_cli.dart';
import '../core/opencode/opencode_http_service.dart';
import '../core/opencode/opencode_service.dart';
import '../sessions/session_row.dart';
import '../../sessions/model/command.dart';
import 'orb_container_start.dart';
import 'orb_gh_credential_staging.dart';
import 'orb_image_builder.dart';
import 'orb_marker_store.dart';
import 'orb_record_composition.dart';
import 'orb_task_contract.dart';
import '../../orbs/model/orb_state_machine.dart';
import '../events/orb_upstream_source.dart';

// The move-to-orb seam and the orb domain's cross-domain error taxonomy now
// live in the contract (ticket #463, ADR-0010: the sessions domain depends on
// the contract, not this implementation). Re-export so the orb domain's own
// surface (and its tests) keep resolving them through this file.
export 'orb_move_contract.dart';

// The task-service seam (spec #617 F1, issue #619): the task module depends
// on the contract, not on this implementation. Same re-export rationale as
// the move seam above.
export 'orb_task_contract.dart';

// The gh-credential staging module (spec #698 candidate 2, ticket #701): the
// host-token staging and the in-container gh proof live in their own module
// of the orb domain; the service delegates to it (the CLI result/runner types
// travel with the module — this re-export keeps the domain's existing surface
// and its tests resolving them unchanged).
export 'orb_gh_credential_staging.dart'
    show GhRunner, GitCliResult, OrbGhCredentialStaging;

// The container start path module (spec #698 candidate 2, ticket #702): the
// `docker create` start path (create/wake/update), the re-injection order,
// and the boot wait live in their own module of the orb domain; the service
// delegates the whole start sequence to it. The module's host-side facts
// (`hostMountPath`, `OrbCredential`, the boot-log parsers) travel with it —
// these re-exports keep the domain's existing surface (and its tests, and
// `orb_upstreams.dart`) resolving them unchanged.
export 'orb_container_start.dart'
    show OrbContainerStart, OrbCredential, hostMountPath;

/// Runs one git CLI argv and waits for it to exit (the short commands: the
/// remote probe and the identity read). [workingDirectory] is the
/// child's working directory (the checkout-relative commands); `null`
/// inherits the bridge's.
typedef GitRunner = Future<GitCliResult> Function(
  List<String> argv, {
  String? workingDirectory,
});

/// Resolves the git CLI on this host's PATH, or `null` when it is not
/// found. The lookup goes through the host-platform adapter's `findOnPath`
/// (issue #537's contract — the per-OS PATH shape), so the domains never
/// re-implement the host fact inline. [adapter] overrides the ambient
/// adapter (the composition roots thread their injected instance through);
/// [path] overrides `PATH` (tests): a non-null [path] keeps the direct scan
/// (the tests pin the Linux-adapter exec-bit internals and must not depend
/// on the ambient adapter). Mirrors [findHostDocker].
Future<String?> findHostGit({
  String? path,
  HostPlatformAdapter? adapter,
}) async {
  if (path != null) {
    for (final dir in path.split(':')) {
      if (dir.isEmpty) continue;
      try {
        final candidate = File('$dir/git');
        final stat = candidate.statSync();
        if (stat.type != FileSystemEntityType.file) continue;
        if ((stat.mode & 0x49) == 0) continue; // No exec bit (u/g/o).
        return candidate.path;
      } on FileSystemException {
        // Missing file or broken symlink: not this entry.
        continue;
      }
    }
    return null;
  }
  final host = adapter ?? hostPlatformAdapter();
  return await host.findOnPath('git') ?? await host.findOnPath('git.exe');
}

/// The host git CLI's [GitRunner] seam (like [DockerRepository.hostCli] is for
/// docker): the same host invocation the default [OrbService] uses.
GitRunner hostGitRunner(String binary) =>
    (argv, {workingDirectory}) =>
        _hostGitRun(binary, argv, workingDirectory: workingDirectory);

/// Resolves the gh CLI on this host's PATH, or `null` when it is not
/// found. The lookup goes through the host-platform adapter's `findOnPath`
/// (issue #537's contract), so the domains never re-implement the host fact
/// inline. [adapter] overrides the ambient adapter (the composition roots
/// thread their injected instance through); [path] overrides `PATH` (tests):
/// a non-null [path] keeps the direct scan (the tests pin the Linux-adapter
/// exec-bit internals and must not depend on the ambient adapter). Mirrors
/// [findHostGit].
Future<String?> findHostGh({String? path, HostPlatformAdapter? adapter}) async {
  if (path != null) {
    for (final dir in path.split(':')) {
      if (dir.isEmpty) continue;
      try {
        final candidate = File('$dir/gh');
        final stat = candidate.statSync();
        if (stat.type != FileSystemEntityType.file) continue;
        if ((stat.mode & 0x49) == 0) continue; // No exec bit (u/g/o).
        return candidate.path;
      } on FileSystemException {
        // Missing file or broken symlink: not this entry.
        continue;
      }
    }
    return null;
  }
  final host = adapter ?? hostPlatformAdapter();
  return await host.findOnPath('gh') ?? await host.findOnPath('gh.exe');
}

/// The host gh CLI's [GhRunner] seam: the same host invocation the default
/// [OrbService] uses for the PR-state read.
GhRunner hostGhRunner(String binary) =>
    (argv) => _hostGhRun(binary, argv);

/// The host's docker-bridge address (spec §8.5): the `docker0` interface's
/// address — the host's endpoint of the default bridge network the orb
/// containers are created on (they get no `--network` flag), the one they
/// use to reach the host. Falls back to the conventional docker bridge
/// address when the interface or its address cannot be read.
Future<String> hostDockerHostIp() async {
  try {
    final result = await Process.run(
      'ip',
      const ['-4', 'addr', 'show', 'docker0'],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (result.exitCode == 0) {
      final inet = RegExp(r'inet\s+(\d{1,3}(?:\.\d{1,3}){3})/')
          .firstMatch(result.stdout as String);
      if (inet != null) return inet.group(1)!;
    }
  } on ProcessException {
    // No `ip` binary on PATH: fall through to the conventional default.
  }
  return '172.17.0.1';
}

/// There is nothing to clean for [id]: no orphan volumes exist (issue #96,
/// spec §2.2 — the explicit orphan cleanup found no orphan).
class OrbOrphanNotFoundError implements Exception {
  const OrbOrphanNotFoundError(this.id);

  final String id;

  @override
  String toString() => 'OrbOrphanNotFoundError($id)';
}

/// A container exists for [id]: a live (running, stopped, or broken) orb,
/// not an orphan (issue #96) — the orphan cleanup refuses to touch it; a
/// live orb's force-delete lands with the lifecycle actions.
class OrbExistsError implements Exception {
  const OrbExistsError(this.id);

  final String id;

  @override
  String toString() => 'OrbExistsError($id)';
}

/// The deletion guard's evaluation for one orb (issue #98, spec §2.7):
/// whether the workspace could be inspected at all, and — when it could —
/// the dirty-tree lines and the unpushed-commit count. The automated
/// lifecycle pass re-evaluates this as-is: a not-deletable orb is kept,
/// never force-deleted (spec §2.10.2).
class OrbDeletionGuard {
  const OrbDeletionGuard({
    required this.evaluable,
    this.dirty = const [],
    this.unpushedCount = 0,
  });

  /// Whether the workspace could be inspected (a container with a readable
  /// git state). `false` means the guard cannot prove the workspace is
  /// safe — deletion is refused without force (never delete the
  /// unverifiable).
  final bool evaluable;

  /// The `git status --porcelain` lines (untracked included, ignored
  /// excluded) — empty when the tree is clean.
  final List<String> dirty;

  /// The commits not on any remote (`git rev-list --count HEAD --not
  /// --remotes`).
  final int unpushedCount;

  /// The guard's verdict: deletable when it was evaluable and nothing
  /// needs protecting (clean tree + everything pushed).
  bool get canDelete => evaluable && dirty.isEmpty && unpushedCount == 0;

  /// The machine-readable refusal words (spec §2.7): `workspace_missing`
  /// (no inspectable workspace — no container, or an unreadable git
  /// state), `dirty_tree`, `unpushed_commits` — empty when [canDelete].
  List<String> get reasons {
    if (canDelete) return const [];
    if (!evaluable) return const ['workspace_missing'];
    return [
      if (dirty.isNotEmpty) 'dirty_tree',
      if (unpushedCount > 0) 'unpushed_commits',
    ];
  }
}

/// The deletion guard refused the deletion of [id] (issue #98, spec
/// §2.7): the bridge answers 409 with [guard]'s reasons. An explicit
/// force overrides the guard (`force: true` — a human UI action, or an
/// agent within its spawn tree, §8.4; the automated path never forces).
class OrbDeletionRefusedError implements Exception {
  const OrbDeletionRefusedError(this.id, this.guard);

  /// The orb id the deletion was refused for.
  final String id;

  /// The guard's evaluation (its `reasons` are the refusal words).
  final OrbDeletionGuard guard;

  @override
  String toString() => 'OrbDeletionRefusedError($id: ${guard.reasons})';
}

/// One endpoint the opencode CLI talks to during a session move (issue
/// #97): the service the session is deleted from, and the CLI's
/// `--server` / `OPENCODE_PASSWORD` overlay for reaching it. Both `null`
/// is the host endpoint — no `--server` flag, no password environment (the
/// host CLI finds the shared opencode service by default).
class OpencodeEndpoint {
  const OpencodeEndpoint({required this.service, this.server, this.password});

  final OpencodeService service;
  final String? server;
  final String? password;
}

/// The bridge-side orb creation and list (issue #93, spec §2.3/§2.2):
/// [create] is the full bridge-owned creation sequence (refusals up front,
/// image ensure, labeled volumes + state dir, `docker create` with all the
/// flags, `.env*` + config/auth injection, `docker start`, the boot wait
/// with the descriptor read back and verified); [list] composes the orb
/// list from the `ocb.*` labels (no registry file).
///
/// It implements two of the orb domain's contracts: the move-to-orb seam
/// ([OrbMoveContract], ticket #463) and the task-service seam
/// ([OrbTaskContract], spec #617 F1, issue #619) — the task module depends
/// on the narrow contracts, never on this concrete; the composition root
/// stays the only concrete-injection site.
class OrbService implements OrbMoveContract, OrbTaskContract {
  OrbService({
    required this.imageBuilder,
    required this.run,
    required this.spawn,
    required this.git,
    required this.home,
    required this.stateRoot,
    required this.bridgePort,
    this.emit,
    this.hostIp,
    this.gh,
    this.repoFor,
    this.opencodeCli,
    this.checkoutFor,
    this.hostSessions,
    this.orbServiceFor,
    this.hostCredentials,
    this.bootTimeout = const Duration(minutes: 10),
    this.pollInterval = const Duration(milliseconds: 500),
    OrbMarkerStore? markers,
    OrbGhCredentialStaging? ghStaging,
    OrbContainerStart? startPath,
  }) : markers = markers ?? FileOrbMarkerStore(stateRoot),
       ghStaging =
           ghStaging ??
           OrbGhCredentialStaging(
             gh: gh,
             run: run,
             stateRoot: stateRoot,
             markers: markers ?? FileOrbMarkerStore(stateRoot),
             emit: emit,
           ),
       // The start-path module (ticket #702) rides the service's own seams;
       // the raw container status read is the service's one implementation
       // (issue #496), passed as a closure so the initializer never touches
       // `this`.
       startPath =
           startPath ??
           OrbContainerStart(
             run: run,
             spawn: spawn,
             home: home,
             stateRoot: stateRoot,
             bridgePort: bridgePort,
             hostIp: hostIp ?? hostDockerHostIp,
             containerState: (String id) => _rawContainerState(run, id),
             ghStaging:
                 ghStaging ??
                 OrbGhCredentialStaging(
                   gh: gh,
                   run: run,
                   stateRoot: stateRoot,
                   markers: markers ?? FileOrbMarkerStore(stateRoot),
                   emit: emit,
                 ),
             emit: emit,
             checkoutFor: checkoutFor,
             hostCredentials: hostCredentials,
             bootTimeout: bootTimeout,
             pollInterval: pollInterval,
           );

  /// The in-container port opencode serves on (spec §2.9): the single
  /// constant shared by the entrypoint and the `-p` mapping. The host port
  /// is ephemeral (`-p 127.0.0.1:0:<port>`); only this one is fixed. Owned
  /// by the start-path module (ticket #702); re-exposed here so the
  /// domain's existing surface keeps resolving it.
  static const int inContainerPort = OrbContainerStart.inContainerPort;

  /// The staged gh config dir inside the orb, as the entrypoint sets it
  /// (`$STATE_DIR/gh`, the state mount being `/root/.local`; `ORB_STATE_DIR`
  /// is never passed by the bridge). `docker exec` does not inherit the
  /// entrypoint's export, so the in-container probe passes it explicitly
  /// (issue #145).
  static const String inContainerGhConfigDir =
      OrbGhCredentialStaging.inContainerGhConfigDir;

  /// The max container-log lines kept as the boot-failure tail. Owned by the
  /// start-path module (ticket #702); re-exposed here so the domain's
  /// existing surface keeps resolving it.
  static const int maxTailLines = OrbContainerStart.maxTailLines;

  /// The image pipeline (the first step of creation, spec §5.3).
  final OrbImageBuilder imageBuilder;

  /// The docker CLI runner (the short commands).
  final DockerRunner run;

  /// The docker CLI spawner (`docker logs --follow`, the boot stream).
  final DockerSpawner spawn;

  /// The host git CLI runner (the remote probe and the identity read).
  final GitRunner git;

  /// The host user's home (the mounted auth dirs, the opencode config/auth,
  /// the state root's sibling paths).
  final String home;

  /// The orb state dirs' root (`<stateRoot>/<id>/` per orb, spec §2.7).
  final Directory stateRoot;

  /// The orb's host-side marker files, read and written behind the state
  /// machine's seam (issue #281, S11c): the `stopped` gate, the
  /// `cleanup-pending` badge, `push-failed`, `no-shell`, and
  /// `gh-auth-failed` are no longer read or written by this service
  /// directly — the marker files live behind [OrbMarkerStore] alone.
  final OrbMarkerStore markers;

  /// The gh-credential staging module (spec #698 candidate 2, ticket #701):
  /// the host-token staging and the in-container gh proof live in their own
  /// module of the orb domain; the service delegates to it at every
  /// create/wake/update/lifecycle pass. Constructed from the constructor's
  /// own seams when not injected (tests may fake the module itself).
  final OrbGhCredentialStaging ghStaging;

  /// The container start path module (spec #698 candidate 2, ticket #702):
  /// the `docker create` argv, the re-injection order, and the boot wait
  /// live in their own module of the orb domain; the service delegates the
  /// whole start sequence of create/wake/update to it. Constructed from the
  /// constructor's own seams when not injected (tests may fake the module
  /// itself).
  final OrbContainerStart startPath;

  /// The post-boot in-container gh check (issue #145, spec §4): delegates to
  /// the [OrbGhCredentialStaging.verify] module (ticket #701).
  Future<({bool ok, String? cause})> verifyGhAuth(
    String id,
    String container,
  ) => ghStaging.verify(id, container);

  /// The bridge's host port: the `bridgeUrl` written into the container-
  /// local config (`http://host.docker.internal:<port>`, spec §6.2/§8.5).
  final int bridgePort;

  /// Where the boot-log events go (the event hub's `emit`); `null` when
  /// this machine has no event hub, in which case the boot output is only
  /// drained.
  final EventPublisher? emit;

  /// The host's docker-bridge address for `--add-host=host.docker.internal`
  /// (spec §8.5); the default reads the default route's gateway.
  final Future<String> Function()? hostIp;

  /// The host gh CLI runner (the PR-state read, issue #96); `null` when this
  /// machine has no `gh` on its PATH, in which case `list` never carries the
  /// PR state even when asked for it.
  final GhRunner? gh;

  /// Resolves the `owner/repo` of a project id for the PR query (issue #96):
  /// the project's `origin` remote, parsed to `owner/repo`. `null` when the
  /// bridge cannot resolve projects (no PR state then either).
  final Future<String?> Function(String projectId)? repoFor;

  /// The host opencode CLI runner (the stop/wake session export and import,
  /// issue #97). `null` when this machine has no opencode CLI on its PATH —
  /// the stop and the moves then refuse with [OrbSessionsUnavailableError].
  final OpencodeCliRunner? opencodeCli;

  /// Resolves a project id to its host checkout (the stop's import
  /// `--directory` and the wake's `.env*` source, issue #97). `null` when
  /// the bridge cannot resolve projects — the stop then refuses with
  /// [OrbSessionsUnavailableError] and the move-to-orb's create with
  /// [OrbRefusalError.missingCheckout].
  final Future<String?> Function(String projectId)? checkoutFor;

  /// The host's shared opencode service (the stop's import target, the
  /// move-to-orb's source, issue #97). `null` when this machine has no
  /// shared service — the stop and the moves then refuse with
  /// [OrbSessionsUnavailableError].
  final OpencodeService? hostSessions;

  /// Builds the per-orb opencode service (the move's orb side and the
  /// per-orb session create, issue #97). The default is a plain
  /// [OpencodeHttpService] for the given url and password (tests inject a
  /// fake).
  final OpencodeService Function(String url, String password)? orbServiceFor;

  /// Reads the host's provider credentials for the post-boot credential sync
  /// (issue #138, spec §6.7): the host service's stored integration
  /// credentials, secret values included (`GET /api/credential` — the only
  /// supported read of the whole store). The default reads the shared-service
  /// descriptor (`~/.local/state/opencode/service.json`); a missing or
  /// unreadable descriptor yields the empty list — the orb then boots with
  /// whatever credentials its state dir already holds (tests inject a fake).
  final Future<List<OrbCredential>> Function()? hostCredentials;

  /// How long the boot wait runs before it fails the create.
  final Duration bootTimeout;

  /// The boot wait's poll pace.
  final Duration pollInterval;

  /// Create the orb [name] in [project] (the project's canonical checkout is
  /// [checkout]) and wait for its boot (spec §2.3). The password is derived
  /// and verified internally (ADR-0001: it is never exposed through the
  /// bridge); the returned record carries the ephemeral-URL descriptor.
  /// [base] (issue #100, spec §3.3) is the branch the clone starts from —
  /// the seed's branch, whose tip the entrypoint's first-start clone checks
  /// out (`ORB_BASE_BRANCH`) instead of the remote's default; the record
  /// carries it as the PR base of the orb's work.
  ///
  /// [branch] (issue #353, the one branch contract) is the named branch the
  /// orb's git state lives on: it is the single branch the post-commit hook
  /// pushes (the entrypoint reads it as `ORB_BRANCH`) and the single branch
  /// the completion report carries. `null` (the default) keeps the internal
  /// `orb/<id>` fallback — the value that never appears as a named artifact.
  @override
  Future<OrbRecord> create({
    required String project,
    required String name,
    required String checkout,
    String? base,
    String? branch,
  }) async {
    // The up-front refusals (spec §2.3), in order.
    await _refuseIfNameTaken(project, name);
    final remote = await _remoteUrl(checkout);
    final gitIdentity = await _checkoutGitIdentity(checkout);

    final tag = await imageBuilder.ensureImage();

    final id = _mintId();
    final container = 'orb-$id';
    final created = DateTime.now().toUtc().toIso8601String();
    // The one branch contract (issue #353): the named branch when the
    // caller gave one, else the internal `orb/<id>` fallback.
    final named = branch?.trim() ?? '';
    final resolved = named.isEmpty ? 'orb/$id' : named;

    // The workspace + data volumes (labeled, §2.1) and the state dir.
    await _createVolume(
      'orb-$id-workspace',
      id,
      name,
      project,
      resolved,
      created,
      base,
    );
    await _createVolume(
      'orb-$id-data',
      id,
      name,
      project,
      resolved,
      created,
      base,
    );
    final stateDir = Directory(joinUnderHome(stateRoot.path, id))
      ..createSync(recursive: true);

    // `docker create` first, with every flag (spec §2.3 step 5): the orb is
    // fully described before any file moves into it — the start-path
    // module's one argv builder (ticket #702), the create variant baking the
    // repo/identity/branch env.
    await startPath.createContainer(
      id: id,
      container: container,
      tag: tag,
      name: name,
      project: project,
      branch: resolved,
      created: created,
      stateDirPath: stateDir.path,
      repoUrl: remote,
      gitIdentity: gitIdentity,
      base: base,
    );

    // The re-injection order (host-authoritative, §6.1/§6.2/§4): the
    // checkout's `.env*` (always before the start, so the first-start clone
    // runs over the injected files), the staged config, the auth, and the
    // gh credentials — the start-path module's one locality (ticket #702).
    await startPath.reinject(id: id, container: container, checkout: checkout);

    // The start: the entrypoint's first-start path (clone, hook,
    // container-local gitconfig — spec §6.3) then `opencode serve`, and the
    // boot wait — the start-path module's one boot (ticket #702).
    final boot = await startPath.boot(id, container: container);
    return OrbRecord(
      id: id,
      name: name,
      project: project,
      branch: resolved,
      state: OrbState.runningWire,
      created: created,
      url: boot.url,
      base: base,
    );
  }

  /// Resolve the `seed` of a new orb's clone (issue #100, spec §3.3): the
  /// [project]'s orb named [seed] (a stopped one is fine — the seed reads
  /// the branch tip **from the remote**, never the parent's volume or
  /// working tree), verified pushed: a branch never pushed cannot be
  /// seeded (its state is the default branch anyway). Returns the seed's
  /// branch — the new orb's base — or `null` when no such orb exists in
  /// the project (the caller's message lists what does).
  /// [OrbRefusalError.seedNotPushed] when the branch is absent from the
  /// remote.
  @override
  Future<String?> seedBranch({
    required String project,
    required String seed,
    required String checkout,
  }) async {
    OrbRecord? seedOrb;
    for (final row in await list()) {
      if (row.project == project &&
          !OrbState.parse(row.state).isOrphan &&
          row.name == seed) {
        seedOrb = row;
        break;
      }
    }
    if (seedOrb == null) return null;
    // The remote probe doubles as the seed read: ls-remote asks the remote
    // directly, so a stopped parent still answers.
    await _remoteUrl(checkout);
    final probe = await git([
      'ls-remote',
      '--heads',
      'origin',
      seedOrb.branch,
    ], workingDirectory: checkout);
    if (probe.exitCode != 0 || probe.stdout.trim().isEmpty) {
      throw OrbRefusalError(
        OrbRefusalError.seedNotPushed,
        'the orb $seed has no pushed branch — its work is not on the '
        'remote, so there is nothing to seed from (spec §3.3)',
      );
    }
    return seedOrb.branch;
  }

  /// The remote's tip of [branch] (issue #352): `git ls-remote origin
  /// refs/heads/branch` run at [checkout], so the completion
  /// report carries the **remote-verified** sha, not the agent's claim. The
  /// read is from the remote, never the orb's volume (the bridge cannot read
  /// it) — a stopped orb's branch still answers. The 40-hex sha when the
  /// branch is on the remote; `null` when it is not (the probe's empty
  /// answer); throws when the remote cannot be probed at all (no GitHub
  /// origin, or the CLI fails — a genuine "cannot verify", which the caller
  /// degrades to `push_unverified`, never `succeeded`).
  @override
  Future<String?> remoteBranchTip(String checkout, String branch) async {
    await _remoteUrl(checkout);
    final probe = await git([
      'ls-remote',
      '--heads',
      'origin',
      branch,
    ], workingDirectory: checkout);
    if (probe.exitCode != 0) {
      throw const OrbRefusalError(
        OrbRefusalError.noRemote,
        'the remote probe failed — the push could not be verified',
      );
    }
    final line = probe.stdout
        .trim()
        .split('\n')
        .where((l) => l.isNotEmpty)
        .cast<String?>()
        .firstWhere((l) => l != null, orElse: () => null);
    if (line == null) return null;
    // `ls-remote --heads` answers "<sha>\t<ref>": the tip is the first field.
    final sha = line.split('\t').first.trim();
    return sha.isEmpty ? null : sha;
  }

  /// The orb list composed from the labels (spec §2.2): the labeled
  /// containers (running with their ephemeral URL, or stopped/broken) plus
  /// the labeled volumes without a container (orphans, surfaced for
  /// explicit cleanup — never auto-deleted). A container whose boot has not
  /// completed is `preparing`, with the current boot stage as sub-state
  /// (issue #96, spec §9.3); [includePr] enriches each row with the PR of
  /// its branch, resolved through the host `gh` CLI (off by default — the
  /// composite services' hot path pays nothing, and the Orbs tab refreshes
  /// on foreground-return, not on a poll).
  @override
  Future<List<OrbRecord>> list({bool includePr = false}) async {
    final ps = await run([
      'ps',
      '-a',
      '--filter',
      'label=ocb.orb=true',
      '--format',
      '{{.Names}}',
    ]);
    if (ps.exitCode != 0) {
      throw DockerUnavailableError(ps.stderr.trim());
    }
    final containerNames = _lines(ps.stdout);

    // The labeled volumes (read before the per-row composition, whose broken
    // check reads the workspace volume's presence off this list): the
    // orphans (no container) and the broken checks' workspace side.
    final volumes = await run([
      'volume',
      'ls',
      '--filter',
      'label=ocb.orb=true',
      '--format',
      '{{.Name}}',
    ]);
    if (volumes.exitCode != 0) {
      throw DockerUnavailableError(volumes.stderr.trim());
    }
    final volumeNames = _lines(volumes.stdout);
    final volumeLabels = <String, Map<String, Object?>>{};
    if (volumeNames.isNotEmpty) {
      final result = await run([
        'volume',
        'inspect',
        ...volumeNames,
        '--format',
        '{{json .Labels}}',
      ]);
      if (result.exitCode != 0) {
        throw DockerUnavailableError(result.stderr.trim());
      }
      final lines = _lines(result.stdout);
      for (var i = 0; i < volumeNames.length; i++) {
        if (i < lines.length) {
          final decoded = jsonDecode(lines[i]);
          if (decoded is Map<String, Object?>) {
            volumeLabels[volumeNames[i]] = decoded;
          }
        }
      }
    }

    final rows = <OrbRecord>[];
    final ids = <String>{};
    if (containerNames.isNotEmpty) {
      final labels = await run([
        'inspect',
        ...containerNames,
        '--format',
        '{{json .Config.Labels}}',
      ]);
      if (labels.exitCode != 0) {
        throw DockerUnavailableError(labels.stderr.trim());
      }
      final statuses = await run([
        'inspect',
        ...containerNames,
        '--format',
        '{{.State.Status}}',
      ]);
      if (statuses.exitCode != 0) {
        throw DockerUnavailableError(statuses.stderr.trim());
      }
      final ports = await run([
        'inspect',
        ...containerNames,
        '--format',
        '{{json .NetworkSettings.Ports}}',
      ]);
      if (ports.exitCode != 0) {
        throw DockerUnavailableError(ports.stderr.trim());
      }
      final labelLines = _lines(labels.stdout);
      final statusLines = _lines(statuses.stdout);
      final portLines = _lines(ports.stdout);
      for (var i = 0; i < containerNames.length; i++) {
        final status = statusLines[i].trim();
        // The preparing facts (spec §9.3) are the container log's stage word
        // and password line — read only for the state that consults them
        // (a `created` container's log has no stage to carry yet).
        var log = '';
        if (status == 'running') {
          log = await startPath.fullLog(containerNames[i]);
        }
        final decoded = jsonDecode(labelLines[i]);
        if (decoded is! Map<String, Object?>) continue;
        final id = decoded['ocb.id'];
        if (id is! String || id.isEmpty) continue;
        // The per-row composition (the state-composition concern, issue
        // #291): the same home the per-orb read (record) composes through.
        final record = composeOrbRow(
          labels: decoded,
          dockerStatus: status,
          portsJson: i < portLines.length ? portLines[i] : '',
          bootStage: lastStage(log),
          bootPasswordSeen: OrbContainerStart.lastServerPassword(log) != null,
          workspaceVolumePresent: volumeNames.contains('orb-$id-workspace'),
          stateDirPresent: Directory(joinUnderHome(stateRoot.path, id))
              .existsSync(),
          markers: markers,
          inContainerPort: inContainerPort,
        );
        if (record == null) continue;
        rows.add(record);
        ids.add(record.id);
      }
    }

    // The labeled volumes without a container (orphans, spec §2.2 —
    // surfaced for explicit cleanup, never auto-deleted). The per-row
    // composition above already composed the broken / shell /
    // cleanup-pending / push-failed / gh-auth facts off the same volume
    // list and the marker seam.
    for (final volumeName in volumeNames) {
      final id = orbVolumeId(volumeName);
      if (id == null || ids.contains(id)) continue;
      final labels = volumeLabels[volumeName];
      if (labels == null) continue;
      rows.add(orphanOrbRow(id, labels));
      ids.add(id);
    }

    // The PR enrichment (issue #96, spec §9.1): one `gh pr view` per row,
    // in parallel (the list is a cold path; the badge shows when the PR is
    // open). A failure of any kind — no `gh`, no repo, no PR — leaves the
    // row without PR state.
    if (includePr) {
      final prs = await Future.wait([for (final row in rows) _prFor(row)]);
      rows.setAll(0, [
        for (var i = 0; i < rows.length; i++) _withPr(rows[i], prs[i]),
      ]);
    }
    return rows;
  }

  /// The PR of [record]'s branch (issue #96): `gh pr view` for the head ref
  /// `orb/<id>` (positional — `gh pr view` has no `--head` flag; that flag
  /// belongs to `gh pr list`) in the project's repo. Every absence — no `gh`
  /// runner, no
  /// repo resolver, no resolvable repo, no PR, a failed call — is `null`
  /// (the badge simply does not render).
  Future<OrbPr?> _prFor(OrbRecord record) async {
    final runner = gh;
    final resolver = repoFor;
    if (runner == null || resolver == null) return null;
    String? repo;
    try {
      repo = await resolver(record.project);
    } catch (_) {
      // The project list is unreachable (opencode down, project gone):
      // no PR state.
      return null;
    }
    if (repo == null) return null;
    try {
      final result = await runner([
        'pr',
        'view',
        record.branch,
        '--repo',
        repo,
        '--json',
        'state,url',
      ]);
      if (result.exitCode != 0) return null; // No PR for the head ref.
      final decoded = jsonDecode(result.stdout);
      if (decoded is! Map<String, Object?>) return null;
      final state = (decoded['state'] as String? ?? '').toLowerCase();
      final url = decoded['url'] as String? ?? '';
      if (state.isEmpty || url.isEmpty) return null;
      return OrbPr(state: state, url: url);
    } on FormatException {
      return null; // Malformed output: treat as no PR.
    } catch (_) {
      return null; // A gh failure (auth, network) degrades to no PR.
    }
  }

  OrbRecord _withPr(OrbRecord record, OrbPr? pr) => OrbRecord(
    id: record.id,
    name: record.name,
    project: record.project,
    branch: record.branch,
    state: record.state,
    created: record.created,
    url: record.url,
    pr: pr,
    base: record.base,
    pushFailing: record.pushFailing,
    ghAuthFailed: record.ghAuthFailed,
    bootReason: record.bootReason,
  );

  /// The explicit orphan cleanup (spec §2.2 — surfaced in the Orbs tab,
  /// never auto-deleted; issue #96): removes the orphan's labeled volumes
  /// (`orb-<id>-workspace`, `orb-<id>-data` — either or both) and its state
  /// dir. [OrbExistsError] when a container still exists for the id (a live
  /// orb is not an orphan — its force-delete lands with the lifecycle
  /// actions, #98); [OrbOrphanNotFoundError] when neither volume exists.
  Future<void> deleteOrphan(String id) async {
    final container = await run(['inspect', 'orb-$id', '--format', '{{.Id}}']);
    if (container.exitCode == 0) {
      throw OrbExistsError(id);
    }
    if (container.exitCode != 1) {
      // `docker inspect` exits 1 for a missing container; anything else is
      // a daemon failure.
      throw DockerUnavailableError(container.stderr.trim());
    }
    final volumes = await run([
      'volume',
      'ls',
      '--filter',
      'name=orb-$id-',
      '--format',
      '{{.Name}}',
    ]);
    if (volumes.exitCode != 0) {
      throw DockerUnavailableError(volumes.stderr.trim());
    }
    final present = [
      for (final name in _lines(volumes.stdout))
        if (name == 'orb-$id-workspace' || name == 'orb-$id-data') name,
    ];
    if (present.isEmpty) throw OrbOrphanNotFoundError(id);
    for (final name in present) {
      await _runOrThrow(['volume', 'rm', name]);
    }
    // Same root-owned content as the guarded deletion (spec §2.7): the
    // orphan's container is gone, so the throwaway clean runs on the
    // current shared image.
    await _removeStateDir(id, await imageBuilder.ensureImage());
    _removeStagedConfig(id);
  }

  // ------------------------------------------------------------------------
  // The orb lifecycle: stop (move to host), wake, session moves
  // (issue #97, spec §2.4/§2.5).

  /// The record of the orb [id], composed from that ONE container's facts
  /// (issue #291) — the per-orb read. A single-orb operation (stop, wake,
  /// export, update, delete, the guard, a session move) needs one row, not
  /// the whole fleet: it used to loop the label-composed [list], paying the
  /// full-fleet enumeration (the `ps`, the batched `inspect`, the fleet
  /// `volume ls`) to find one row. The per-orb read pays for the one row —
  /// the one container's labels/status/ports, its log (the preparing facts,
  /// spec §9.3), the one workspace volume's presence (spec §2.2/§9.4), the
  /// marker reads — composed by the same [composeOrbRow] the [list] composes
  /// a row through, so the record is the list's matching row.
  ///
  /// `null` when the id has no labeled container and no labeled volumes (an
  /// unknown orb). The orphan's row (labeled volumes, no container) is
  /// returned, as the [list] composes it (spec §2.2).
  Future<OrbRecord?> _record(String id) async {
    final container = 'orb-$id';
    // The container's presence (the orphan's discriminator): `docker inspect
    // --format {{.Id}}` exits 1 for a missing container; anything else is a
    // daemon failure (not a "no such container").
    final present = await run(['inspect', container, '--format', '{{.Id}}']);
    if (present.exitCode != 0) {
      if (present.exitCode == 1) return _orphanRecord(id);
      throw DockerUnavailableError(present.stderr.trim());
    }
    final labels = await run([
      'inspect',
      container,
      '--format',
      '{{json .Config.Labels}}',
    ]);
    if (labels.exitCode != 0) {
      throw DockerUnavailableError(labels.stderr.trim());
    }
    final statuses = await run([
      'inspect',
      container,
      '--format',
      '{{.State.Status}}',
    ]);
    if (statuses.exitCode != 0) {
      throw DockerUnavailableError(statuses.stderr.trim());
    }
    final ports = await run([
      'inspect',
      container,
      '--format',
      '{{json .NetworkSettings.Ports}}',
    ]);
    if (ports.exitCode != 0) {
      throw DockerUnavailableError(ports.stderr.trim());
    }
    final decoded = jsonDecode(labels.stdout);
    if (decoded is! Map<String, Object?>) return null;
    final rowId = decoded['ocb.id'];
    if (rowId is! String || rowId.isEmpty) return null;
    final status = _lines(statuses.stdout).first;
    // The preparing facts (spec §9.3): the log's stage word and password
    // line, read only for the state that consults them (a `created`
    // container's log has no stage to carry yet) — the same read the list
    // makes for a running row.
    var log = '';
    if (status == 'running') log = await startPath.fullLog(container);
    // The one workspace volume's presence (spec §2.2/§9.4): the broken
    // checks' workspace side, the one named volume — not the fleet list.
    final volumes = await run([
      'volume',
      'ls',
      '--filter',
      'name=orb-$id-workspace',
      '--format',
      '{{.Name}}',
    ]);
    if (volumes.exitCode != 0) {
      throw DockerUnavailableError(volumes.stderr.trim());
    }
    final portLines = _lines(ports.stdout);
    return composeOrbRow(
      labels: decoded,
      dockerStatus: status,
      portsJson: portLines.isEmpty ? '' : portLines.first,
      bootStage: lastStage(log),
      bootPasswordSeen: OrbContainerStart.lastServerPassword(log) != null,
      workspaceVolumePresent: _lines(volumes.stdout)
          .contains('orb-$id-workspace'),
      stateDirPresent: Directory(joinUnderHome(stateRoot.path, id))
          .existsSync(),
      markers: markers,
      inContainerPort: inContainerPort,
    );
  }

  /// The orphan's row (spec §2.2 — labeled volumes without a container,
  /// surfaced for explicit cleanup): read off the ONE id's labeled volumes
  /// (`orb-<id>-workspace` / `orb-<id>-data`), not the fleet list, and
  /// composed by the same [orphanOrbRow] the [list] composes an orphan
  /// through. `null` when neither labeled volume exists for the id (an
  /// unknown orb, not an orphan).
  Future<OrbRecord?> _orphanRecord(String id) async {
    final volumes = await run([
      'volume',
      'ls',
      '--filter',
      'name=orb-$id-',
      '--format',
      '{{.Name}}',
    ]);
    if (volumes.exitCode != 0) {
      throw DockerUnavailableError(volumes.stderr.trim());
    }
    final present = [
      for (final name in _lines(volumes.stdout))
        if (name == 'orb-$id-workspace' || name == 'orb-$id-data') name,
    ];
    if (present.isEmpty) return null;
    final result = await run([
      'volume',
      'inspect',
      ...present,
      '--format',
      '{{json .Labels}}',
    ]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    for (final line in _lines(result.stdout)) {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) {
        final orphanId = decoded['ocb.id'];
        if (orphanId is String && orphanId == id) {
          return orphanOrbRow(id, decoded);
        }
      }
    }
    return null;
  }

  /// The per-orb opencode service for [url]/[password]: the injected
  /// factory's build, or a plain [OpencodeHttpService].
  OpencodeService _orbService(String url, String password) {
    final factory = orbServiceFor;
    if (factory != null) return factory(url, password);
    return OpencodeHttpService(baseUrl: Uri.parse(url), password: password);
  }

  /// The orb's service url: the descriptor's ephemeral url from the list,
  /// re-read from the container's port mapping when the list carried none
  /// (the start-path module's port read, ticket #702).
  Future<String> _orbUrl(String id, OrbRecord record) async {
    final url = record.url;
    if (url != null && url.isNotEmpty) return url;
    return 'http://127.0.0.1:${await startPath.hostPort(id, 'orb-$id')}';
  }

  /// The CLI's `--server <url>` args for [server] (none for the host).
  List<String> _serverArgs(String? server) =>
      server == null ? const <String>[] : ['--server', server];

  /// The CLI's environment overlay for [password] (none for the host).
  Map<String, String>? _passwordEnv(String? password) =>
      password == null ? null : {'OPENCODE_PASSWORD': password};

  /// The detail to surface from a failed CLI call: the stderr (the CLI's
  /// error channel), or the stdout when the stderr is empty.
  String _cliDetail(OpencodeCliResult result) {
    final detail = result.stderr.trim();
    if (detail.isNotEmpty) return detail;
    return result.stdout.trim();
  }

  /// The CLI's full output (both channels) for a failure report (issue
  /// #137): [_cliDetail] alone hides the stdout half of a CLI that errors
  /// on both channels.
  String _cliOutput(OpencodeCliResult result) {
    final out = result.stdout.trim();
    final err = result.stderr.trim();
    if (out.isEmpty && err.isEmpty) return '(no output)';
    final parts = <String>[
      if (err.isNotEmpty) 'stderr: $err',
      if (out.isNotEmpty) 'stdout: $out',
    ];
    return parts.join('\n');
  }

  /// A bounded excerpt of [payload] for an error report (issue #137): the
  /// first and last bytes with the size between them — the shape that
  /// distinguishes an empty export from banner noise around the document.
  String _payloadExcerpt(String payload) {
    const edge = 192;
    if (payload.length <= edge * 2) {
      return '${payload.length} bytes: ${_flatText(payload)}';
    }
    final middle = payload.length - edge * 2;
    return '${payload.length} bytes: first [${_flatText(payload.substring(0, edge))}] '
        '… $middle elided … '
        'last [${_flatText(payload.substring(payload.length - edge))}]';
  }

  /// Escapes control characters so a payload excerpt reads on one line.
  static String _flatText(String s) =>
      s.replaceAll('\r', r'\r').replaceAll('\n', r'\n').replaceAll('\t', r'\t');

  /// The bare JSON documents the CLI's `session import` accepts: the
  /// export stdout reduced to every document it carries (issues #137,
  /// #144). The import schema parses its file argument as one JSON document,
  /// and every other shape (an empty file, banner or log lines around the
  /// document, ANSI codes, the document wrapped as one JSON string) aborts
  /// it with a bare `SchemaError: Expected a valid JSON string`. The CLI
  /// also emits a JSON array (the session document plus more elements):
  /// each object element is a document of its own, the single-element array
  /// unwrapping to the bare document. `null` when the payload carries no
  /// document: the caller reports the payload instead of staging a file the
  /// import can only reject.
  List<String>? _exportDocuments(String exportStdout) {
    final trimmed = exportStdout.trim();
    if (trimmed.isEmpty) return null;
    final whole = _documentsOf(_tryDecode(trimmed));
    if (whole != null) return whole;
    // Noise around the document (banner or log lines, ANSI included): the
    // widest outermost `{...}` slice, or `[...]` array, that parses as the
    // document or the array of them. A payload of several bare documents
    // never parses as one and stays refused: which document to move is not
    // the bridge's guess.
    for (final (open, close) in const [('{', '}'), ('[', ']')]) {
      final first = trimmed.indexOf(open);
      final last = trimmed.lastIndexOf(close);
      if (first == -1 || last <= first) continue;
      final sliced = _documentsOf(
        _tryDecode(trimmed.substring(first, last + 1)),
      );
      if (sliced != null) return sliced;
    }
    return null;
  }

  /// [decoded], a parsed export payload, reduced to the bare document texts
  /// it carries (issue #144): a JSON object is one document; a JSON array is
  /// one document per object element, its nested arrays and wrapped strings
  /// flattened (so a nested array and a wrapped element stage their
  /// documents too); a JSON string is the wrapped text of either. `null` for
  /// anything else: no document to move.
  List<String>? _documentsOf(Object? decoded) {
    if (decoded is Map) return [jsonEncode(decoded)];
    if (decoded is String) {
      final inner = decoded;
      if (inner.trim().isEmpty) return null;
      final parsed = _tryDecode(inner);
      if (parsed is Map) return [inner];
      if (parsed is List) return _documentsOf(parsed);
      return null;
    }

    if (decoded is! List) return null;
    final documents = <String>[];
    for (final element in decoded) {
      if (element is Map) {
        documents.add(jsonEncode(element));
        continue;
      }
      final nested = _documentsOf(element);
      if (nested != null) documents.addAll(nested);
    }
    return documents.isEmpty ? null : documents;
  }

  /// [text] parsed as JSON, or `null` when it does not parse.
  Object? _tryDecode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// The session id the export [document] names (`info.id`), or `null` when
  /// it names none (issue #144): an extra document of an array payload is
  /// staged and ordered by the id it names.
  String? _exportDocumentId(String document) {
    final decoded = _tryDecode(document);
    if (decoded is! Map) return null;
    final info = decoded['info'];
    if (info is! Map) return null;
    final id = info['id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  /// The staged export file's shape for a failed import (issue #137): the
  /// size and the first and last bytes, read from the file the import
  /// actually parsed (a large export never reaches the error whole).
  String _stagedFileSummary(File file) {
    try {
      final length = file.lengthSync();
      const edge = 192;
      final random = file.openSync();
      try {
        if (length <= edge * 2) {
          final all = utf8.decode(
            random.readSync(length),
            allowMalformed: true,
          );
          return 'staged file ${file.path}: ${_payloadExcerpt(all)}';
        }
        final head = utf8.decode(random.readSync(edge), allowMalformed: true);
        random.setPositionSync(length - edge);
        final tail = utf8.decode(random.readSync(edge), allowMalformed: true);
        return 'staged file ${file.path}: $length bytes: '
            'first [${_flatText(head)}] '
            '… ${length - edge * 2} elided … '
            'last [${_flatText(tail)}]';
      } finally {
        random.closeSync();
      }
    } on FileSystemException {
      return 'staged file ${file.path} is no longer readable';
    }
  }

  /// Whether a failed session import is the idempotent 409 (the session
  /// already exists on the target — a move re-run, issue #97).
  bool _isImport409(OpencodeCliResult result) {
    if (result.exitCode == 0) return false;
    return RegExp(
      r'409|conflict',
      caseSensitive: false,
    ).hasMatch('${result.stdout}\n${result.stderr}');
  }

  /// The orb stop (issue #97, spec §2.5): the single trigger for every orb
  /// death path. It is unguarded (lossless — the guard exists only on
  /// delete): it exports every session on the orb (top-level plus
  /// child/subagent, one by one — an in-flight session as its history up to
  /// now) into a bare JSON document the host CLI's import accepts (issue
  /// #137), imports each into the host checkout parent-first (idempotent —
  /// a 409 is the session already there), deletes them from the orb
  /// child-first once every import has landed, then `docker stop`s the
  /// container last and sets the `ocb.stopped` marker (the wake's gate). A
  /// re-issue while stopped is a safe no-op.
  Future<void> stop(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    // A re-issue in any other state is a safe no-op, not a refusal.
    if (!OrbState.parse(record.state).isStopable) return;
    final cli = opencodeCli;
    final host = hostSessions;
    final resolve = checkoutFor;
    if (cli == null || host == null || resolve == null) {
      throw OrbSessionsUnavailableError(
        'the host opencode CLI, the host sessions service, or the project '
        'checkout lookup is not available on this bridge',
      );
    }
    final password = await lastPassword(id);
    if (password == null) {
      throw OrbSessionsUnavailableError(
        'the orb service password cannot be read from the orb logs',
      );
    }
    // Every session on the orb shares its project: the host checkout they
    // move into, resolved up front so a missing checkout fails before any
    // export.
    final checkoutPath = await resolve(record.project);
    if (checkoutPath == null || checkoutPath.trim().isEmpty) {
      throw OrbSessionsUnavailableError(
        'the project checkout is not available on the host',
      );
    }
    final url = await _orbUrl(id, record);
    final service = _orbService(url, password);
    final all = await service.listSessions();
    // Phase 1: export every session (top-level plus child/subagent), one
    // by one, into a temp file. The export is a full snapshot — a partial
    // turn becomes history, and the session is continuable from the host.
    // Staged in the system temp, never in the per-orb state dir (that dir
    // is bind-mounted into the container as /root/.local).
    final files = <String, File>{};
    final order = <String>[for (final session in all) session.id];
    try {
      for (final session in all) {
        final file = File(
          joinUnderHome(
            Directory.systemTemp.path,
            'ocb-stop-$id-${session.id}.json',
          ),
        );
        final extras = <String>[];
        try {
          extras.addAll(
            await _exportStaged(
              cli,
              file,
              session.id,
              source: service,
              server: url,
              password: password,
            ),
          );
          files[session.id] = file;
          for (var i = 0; i < extras.length; i++) {
            final documentId =
                _exportDocumentId(extras[i]) ?? '${session.id}-document-$i';
            if (files.containsKey(documentId)) continue;
            final documentFile = File(
              joinUnderHome(
                Directory.systemTemp.path,
                'ocb-stop-$id-$documentId-$i.json',
              ),
            );
            await documentFile.writeAsString(extras[i]);
            files[documentId] = documentFile;
            order.add(documentId);
          }
        } catch (_) {
          for (final staged in files.values) {
            if (staged.existsSync()) await staged.delete();
          }
          rethrow;
        }
      }
      // Phase 2: import every session into the host checkout (a 409 is the
      // session already there — a re-run), parent-first (issue #137): the
      // CLI rejects a child session whose parent is not yet on the target,
      // and the service list is newest-first — exactly backwards.
      final ordered = _parentsFirst(order, files);
      for (final id in ordered) {
        await _importStaged(
          cli,
          files[id]!,
          id,
          targetArgs: ['--directory', checkoutPath],
        );
      }
      // Phase 3: delete from the orb only once every import has landed —
      // child-first, the reverse of the import order (issue #137): the
      // orb-side delete of a parent cascades to its children, so deleting
      // a parent mid-list could strand a not-yet-imported child with only
      // its temp file left. A session already gone (404 — a cascade from
      // an earlier run, a startup reconciliation) is the move's end state.
      for (final id in ordered.reversed) {
        await _deleteMoved(
          service,
          id,
          'the session import succeeded but the deletion from the orb '
          'failed',
        );
      }
      // `docker stop` last — only after every session has moved to the
      // host.
      await _runOrThrow(['stop', 'orb-$id']);
      // The wake's gate (issue #97, spec §2.4), behind the marker seam.
      await markers.setStopped(id);
    } finally {
      for (final file in files.values) {
        if (file.existsSync()) await file.delete();
      }
    }
  }

  /// The export of [session] staged into [file] for a later `session
  /// import` (issue #137): the CLI's stdout reduced to the bare JSON
  /// documents the import schema parses (banner noise stripped, a wrapped
  /// payload unwrapped, a JSON array split per element of which the first
  /// is [file] — issues #137, #144). The further documents are returned.
  ///
  /// When the CLI's stdout carries no document at all, the export is
  /// recovered through [source]'s HTTP `exportSession` (issue #173): an
  /// old host CLI (v2.1.4) loses data in its own stdout write once the
  /// document exceeds a pipe buffer — it exits 0 with a stream cut
  /// mid-document — while the service's HTTP answer of the same document
  /// is never capped. An export neither path can read fails here, with
  /// the payload excerpt in the error — an empty or noisy staged file
  /// would only reach the import as a bare `SchemaError`.
  Future<List<String>> _exportStaged(
    OpencodeCliRunner cli,
    File file,
    String session, {
    required OpencodeService source,
    String? server,
    String? password,
  }) async {
    final export = await cli([
      'session',
      'export',
      session,
      ..._serverArgs(server),
    ], env: _passwordEnv(password));
    if (export.exitCode != 0) {
      throw OrbSessionMoveError(session, _cliDetail(export));
    }
    var documents = _exportDocuments(export.stdout);
    Object? httpFailure;
    if (documents == null) {
      try {
        documents = _exportDocuments(
          await source.read(OpencodeRead.exportTranscript, sessionId: session),
        );
        if (documents == null) {
          httpFailure = 'answered without a readable document';
        }
      } catch (error) {
        httpFailure = '$error';
      }
    }
    if (documents == null) {
      throw OrbSessionMoveError(
        session,
        'the session export exited 0 without a bare JSON document the '
        'import can read${_truncationNote(export.stdout)}; the service '
        'HTTP export could not recover it ($httpFailure) — '
        '${_payloadExcerpt(export.stdout)}\n'
        '${_cliOutput(export)}',
      );
    }
    await file.writeAsString(documents.first);
    return documents.sublist(1);
  }

  /// The error note naming the issue #173 shape: a payload that starts a
  /// JSON document (`{` or `[`) and closes it nowhere — the CLI's stdout
  /// cut mid-document, not noise around a document the slicer would have
  /// found.
  String _truncationNote(String payload) {
    final trimmed = payload.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.startsWith('{') || trimmed.startsWith('[')
        ? ' — the export stream looks truncated: it starts a JSON '
              'document that never closes (a CLI stdout write cut '
              'mid-document, issue #173)'
        : '';
  }

  /// The staged [file] imported on the target CLI (issue #97: a 409 is the
  /// session already there — a move re-run). A failed import reports the
  /// staged file the CLI actually parsed (size, first and last bytes) next
  /// to the CLI's own output, not the bare `SchemaError` (issue #137).
  Future<void> _importStaged(
    OpencodeCliRunner cli,
    File file,
    String session, {
    required List<String> targetArgs,
    String? server,
    String? password,
  }) async {
    final import = await cli([
      'session',
      'import',
      file.path,
      ...targetArgs,
      ..._serverArgs(server),
    ], env: _passwordEnv(password));
    if (import.exitCode != 0 && !_isImport409(import)) {
      throw OrbSessionMoveError(
        session,
        '${_cliOutput(import)}\n${_stagedFileSummary(file)}',
      );
    }
  }

  /// The source-side delete after a successful import: the moved session is
  /// removed from [source]. A 404 is tolerated — the session is already
  /// gone there (the parent's delete cascades to children on the orb, or a
  /// startup reconciliation removed it first; issue #137): the move's end
  /// state either way.
  Future<void> _deleteMoved(
    OpencodeService source,
    String session,
    String failure,
  ) async {
    try {
      await source.deleteSession(session);
    } on OpencodeServiceError catch (error) {
      if (error.statusCode != HttpStatus.notFound) {
        throw OrbSessionMoveError(session, '$failure: $error');
      }
    } catch (error) {
      throw OrbSessionMoveError(session, '$failure: $error');
    }
  }

  /// Every staged id in parent-first import order (issue #137): a child
  /// session's export document names its parent (`info.parentID`), and the
  /// CLI's import rejects a child whose parent is not yet on the target —
  /// while the service's session list is newest-first. All parents import
  /// before all children, in the service's own order; a cycle (impossible in
  /// the service's tree, cheap to defend) keeps the remaining order. Issue
  /// #144: the ids are read from every staged file, so round-robin or grand-
  /// child lists order correctly; a document naming no id is imported last.
  List<String> _parentsFirst(List<String> all, Map<String, File> files) {
    final parents = <String, String?>{};
    for (final entry in files.entries) {
      String? parent;
      try {
        final info =
            (jsonDecode(entry.value.readAsStringSync()) as Map)['info'];
        if (info is Map) parent = info['parentID'] as String?;
      } on Object {
        // Unreadable (it was staged from a parsed document, so this is not
        // expected): no ordering constraint on it.
      }
      parents[entry.key] = parent;
    }
    final ids = all.toSet();
    final ordered = <String>[];
    final done = <String>{};
    while (done.length < all.length) {
      final ready =
          [
            for (final id in all)
              if (!done.contains(id)) id,
          ].where((id) {
            final parent = parents[id];
            return parent == null ||
                !ids.contains(parent) ||
                done.contains(parent);
          }).toList();
      if (ready.isEmpty) {
        for (final id in all) {
          if (!done.contains(id)) {
            ordered.add(id);
            done.add(id);
          }
        }
        break;
      }
      for (final id in ready) {
        ordered.add(id);
        done.add(id);
      }
    }
    return ordered;
  }

  /// The startup auto-wake (issue #102, spec §2.11): the bridge owns every
  /// start — no Docker restart policy. After the label-composed enumeration
  /// ([list]), every stopped orb without the `ocb.stopped` marker was
  /// running at crash/reboot time and is auto-woken through the full start
  /// path ([wake]); a marked orb had its move-to-host complete and stays
  /// stopped. The in-orb sessions of an auto-woken orb stay in the orb
  /// (re-attached by the composite services) — no move at recovery.
  /// Then the startup reconciliation ([_reconcileSessions]).
  Future<void> recover() async {
    for (final record in await list()) {
      if (!OrbState.parse(record.state).isStopped) continue;
      if (markers.stopped(record.id)) continue;
      try {
        await wake(record.id);
      } catch (_) {
        // Boot failure of an auto-wake = the existing boot-failure state
        // (spec §2.11): the orb stays as it is (unmarked — the next
        // startup re-tries) and the rest of the fleet recovers.
      }
    }
    await _reconcileSessions();
  }

  /// The startup reconciliation (issue #102, spec §2.11): for every session
  /// id present on **both** the host and a running orb, the in-orb copy is
  /// deleted (the host is canonical — the import is 409-idempotent, so the
  /// surviving copy is always the host's). This completes a stop the crash
  /// interrupted between the import and the orb-side delete (every session
  /// ends up exactly once, no direction recorded) and reverts a host→orb
  /// move the crash interrupted after the import (the session stays on the
  /// host; the user re-issues the move). A host or per-orb read failure
  /// skips it — never a silent delete on uncertain ground.
  Future<void> _reconcileSessions() async {
    final host = hostSessions;
    if (host == null) return;
    List<OpencodeSession> hostRows;
    try {
      hostRows = await host.listSessions();
    } catch (_) {
      return; // The host is unreachable: nothing is reconciled this pass.
    }
    final hostIds = {for (final session in hostRows) session.id};
    if (hostIds.isEmpty) return;
    for (final record in await list()) {
      final url = record.url;
      if (!OrbState.parse(record.state).isRunning || url == null) continue;
      final password = await lastPassword(record.id);
      if (password == null) continue; // Still booting: nothing to reconcile.
      final service = _orbService(url, password);
      try {
        final orbSessions = await service.listSessions();
        for (final session in orbSessions) {
          if (!hostIds.contains(session.id)) continue;
          await service.deleteSession(session.id);
        }
      } catch (_) {
        // A degraded orb is skipped for this pass; the next bridge
        // startup re-tries.
      }
    }
  }

  /// The broken orb's start-with-fresh-state (issue #102, spec §9.4): a
  /// normal [wake] over a recreated state dir — a fresh `opencode.db` —
  /// which keeps the workspace volume (uncommitted work included) and
  /// loses the in-orb sessions (the app's confirmation states it). Only a
  /// `broken:state` orb (workspace present, state dir missing) is
  /// wakeable this way; anything else refuses — never a silent repair.
  Future<OrbRecord> startWithFreshState(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    if (!OrbState.parse(record.state).isFreshStateStartable) {
      throw const OrbRefusalError(
        OrbRefusalError.notWakeable,
        'only a broken orb whose state dir is missing can start with fresh '
        'state',
      );
    }
    // The fresh state dir: what `_withBrokenState` found missing; the wake
    // then runs its full start path over it (and `_stageConfig` finds the
    // per-orb dir it needs).
    Directory(joinUnderHome(stateRoot.path, id)).createSync(recursive: true);
    return wake(id);
  }

  /// The orb wake (issue #97, spec §2.4): re-runs the full start path on
  /// the same container/volumes/state — the `.env*` re-injection and the
  /// config/auth re-copy (host-authoritative, §6), `docker start`, the boot
  /// wait (entrypoint services + health gate — the first-start path is
  /// skipped, the clone exists), the ephemeral port re-read and the
  /// password re-read (the descriptor read back and verified, §7.1) — and
  /// removes the `ocb.stopped` marker only on success. It is lossless by
  /// construction: after a clean stop the orb holds no sessions, and after
  /// a crash its own are re-attached by the composite services. A
  /// re-issue while running is a safe no-op.
  @override
  Future<OrbRecord> wake(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    final s = OrbState.parse(record.state);
    if (s.isRunning) return record; // safe no-op
    if (!s.isWakeable) {
      throw const OrbRefusalError(
        OrbRefusalError.notWakeable,
        'only a stopped orb can be woken',
      );
    }
    // The wake resets the idle clock (issue #101, spec §2.10.1): a freshly
    // woken orb starts its idle window from now — the pre-stop clock no
    // longer describes its idleness.
    _idleSince.remove(id);
    final container = 'orb-$id';
    // The re-injection order (host-authoritative, §6.1/§6.2/§4): the
    // checkout's `.env*` (through the `checkoutFor` seam — a missing
    // checkout is non-fatal, the orb keeps the env files of its last
    // start), the config/auth re-copy (`docker cp` works on the stopped
    // container, as on the create), and the gh credentials re-stage (issue
    // #120: the current host token — it rotates — and a stale push marker
    // from before the stop is not carried into the new boot when the
    // credentials were refreshed). The start-path module's one locality
    // (ticket #702).
    await startPath.reinject(
      id: id,
      container: container,
      project: record.project,
    );
    // The start: `docker start` and the boot wait — the start-path
    // module's one boot (ticket #702). The in-container service mints a
    // fresh `server password` on every start (spec §7.1) and the container
    // log keeps the lines of every previous boot: the boot counts them
    // before the start so the wait skips them and verifies only against
    // the password this start mints (a first poll racing the new line
    // would otherwise pin the stale one and fail verification for the
    // whole boot timeout).
    final boot = await startPath.boot(
      id,
      container: container,
      skipStalePasswords: true,
    );
    // The wake's last steps, behind the marker seam (issue #281, S11c).
    await markers.clearStopped(id);
    await markers.clearCleanupPending(id);
    return OrbRecord(
      id: id,
      name: record.name,
      project: record.project,
      branch: record.branch,
      state: OrbState.runningWire,
      created: record.created,
      url: boot.url,
      base: record.base,
    );
  }

  /// The generic session move primitive (issue #97, spec §2.5): exports
  /// [session] from [source], imports it into [target] at [directory]
  /// (idempotent — a 409 is the session already there), and deletes it from
  /// [source] only after the import succeeded. Both directions (orb→host
  /// and host→orb) run through it; the target service must be running —
  /// the caller guarantees it (a wake or a create).
  Future<void> moveSession({
    required String session,
    required OpencodeEndpoint source,
    required OpencodeEndpoint target,
    required String directory,
  }) async {
    final cli = opencodeCli;
    if (cli == null) {
      throw OrbSessionsUnavailableError(
        'the host opencode CLI is not available on this bridge',
      );
    }
    final file = File(
      joinUnderHome(
        Directory.systemTemp.path,
        'ocb-move-$session-${DateTime.now().millisecondsSinceEpoch}.json',
      ),
    );
    try {
      await _exportStaged(
        cli,
        file,
        session,
        source: source.service,
        server: source.server,
        password: source.password,
      );
      await _importStaged(
        cli,
        file,
        session,
        targetArgs: ['--directory', directory],
        server: target.server,
        password: target.password,
      );
      await _deleteMoved(
        source.service,
        session,
        'the session import succeeded but the deletion from the source '
        'failed',
      );
    } finally {
      if (file.existsSync()) await file.delete();
    }
  }

  /// The host→orb move (issue #97, spec §2.5): one action, entirely through
  /// the bridge. [session] must live on the host service; the target orb is
  /// resolved by [orbName] within the session's project — woken when
  /// stopped, created (the full spec §2.3 sequence) when absent (its
  /// checkout resolved through [checkoutFor]), otherwise refused. The
  /// import's `--directory` is the orb's workspace (`/workspace`).
  @override
  Future<void> moveSessionToOrb({
    required String session,
    required String orbName,
  }) async {
    final cli = opencodeCli;
    final host = hostSessions;
    if (cli == null || host == null) {
      throw OrbSessionsUnavailableError(
        'the host opencode CLI and the host sessions service are not '
        'available on this bridge',
      );
    }
    OpencodeSession? source;
    for (final candidate in await host.listSessions()) {
      if (candidate.id == session) {
        source = candidate;
        break;
      }
    }
    if (source == null) {
      throw OrbSessionMoveError(
        session,
        'the session is not on the host service — it cannot be moved to an '
        'orb',
      );
    }
    OrbRecord? orb;
    for (final record in await list()) {
      if (record.project == source.projectId && record.name == orbName) {
        orb = record;
        break;
      }
    }
    if (orb == null) {
      // No such orb in the project: create it (spec §2.3) — the checkout
      // is the create's `.env*` source and the remote probe.
      final resolve = checkoutFor;
      final checkoutPath = resolve == null
          ? null
          : await resolve(source.projectId);
      if (checkoutPath == null || checkoutPath.trim().isEmpty) {
        throw const OrbRefusalError(
          OrbRefusalError.missingCheckout,
          'the project checkout is not available on the host — the orb '
          'cannot be created',
        );
      }
      orb = await create(
        project: source.projectId,
        name: orbName,
        checkout: checkoutPath,
      );
    } else if (OrbState.parse(orb.state).isStoppedLike) {
      orb = await wake(orb.id);
    } else if (!OrbState.parse(orb.state).isRunning) {
      throw const OrbRefusalError(
        OrbRefusalError.notWakeable,
        'the orb is not running and cannot be woken',
      );
    }
    final password = await lastPassword(orb.id);
    if (password == null) {
      throw OrbSessionsUnavailableError(
        'the orb service password cannot be read from the orb logs',
      );
    }
    final url = await _orbUrl(orb.id, orb);
    await moveSession(
      session: session,
      source: OpencodeEndpoint(service: host),
      target: OpencodeEndpoint(
        service: _orbService(url, password),
        server: url,
        password: password,
      ),
      directory: '/workspace',
    );
  }

  /// Create a session on the running orb [id] (issue #97, spec §9.5): the
  /// orb's workspace (`/workspace`) is the new session's working directory.
  /// The bridge applies the current/default model (including its thinking
  /// level / variant) so the new session shows its model like one created
  /// directly in opencode. The agent is not passed — the orb service picks
  /// its default (a fresh session starts on the default agent, not the
  /// previous session's, which may be a restricted subagent). The returned
  /// row is the home-list row as the orb service reports it — its `orb` is
  /// the orb id. A stopped orb refuses with
  /// [OrbRefusalError.notRunning] (wake it first).
  @override
  Future<Session> createSessionOnOrb(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    if (!OrbState.parse(record.state).isRunning) {
      throw const OrbRefusalError(
        OrbRefusalError.notRunning,
        'only a running orb can create a session',
      );
    }
    final password = await lastPassword(id);
    if (password == null) {
      throw OrbSessionsUnavailableError(
        'the orb service password cannot be read from the orb logs',
      );
    }
    final url = await _orbUrl(id, record);
    final service = _orbService(url, password);
    final model = await _defaultModel(service);
    final session = await service.createSessionInDirectory(
      '/workspace',
      model: model,
    );
    await _applyDefaultModel(service, session.id, model);
    final names = await service.projectNames();
    final active = await service.activeSessionIds();
    // The row's flags are composed through the one home-list row composer
    // (W7b, issue #289): the orb's create no longer hand-builds its own
    // `Session`. The `orb` fact is stamped here because the raw orb service's
    // session carries no orb attribution (the composite stamps it in the
    // list, but a create bypasses the composite).
    return SessionRowComposer.composerFor(service)
        .row(session, names, active, orb: id);
  }

  /// The model (with its thinking level / variant) to apply to a new orb
  /// session: copied from the orb's most recent session that has a model,
  /// which mirrors opencode's "current model" behavior. The agent is
  /// deliberately not carried over — it is a per-session explicit choice,
  /// and inheriting the previous session's (which may be a restricted
  /// subagent) is exactly what a fresh session in opencode does not do;
  /// the orb service picks its default agent. Best-effort.
  Future<ModelRef?> _defaultModel(OpencodeService service) async {
    try {
      final sessions = await service.listSessions();
      sessions.sort((a, b) => b.created.compareTo(a.created));
      for (final candidate in sessions.take(8)) {
        try {
          final detail = await service.getDetail(candidate.id);
          if (detail.model != null) {
            return detail.model;
          }
        } catch (_) {
          // Try the next candidate.
        }
      }
    } catch (_) {
      // No default available.
    }
    return null;
  }

  Future<void> _applyDefaultModel(
    OpencodeService service,
    String id,
    ModelRef? model,
  ) async {
    if (model == null) return;
    try {
      await service.setModel(id, model);
    } catch (_) {
      // Best-effort.
    }
  }

  // ------------------------------------------------------------------------
  // The exit paths: protected deletion, per-orb image update, the
  // `docker cp` export (issue #98, spec §2.7/§2.8/§3.4).

  /// The deletion guard's evaluation for [id] (issue #98, spec §2.7): the
  /// pure, reusable read the automated lifecycle pass re-evaluates on every
  /// pass (it never forces — a blocked orb is kept and surfaced).
  /// [OrbNotFoundError] when the id has no record. The checks run against
  /// the actual container state: a running container is probed with
  /// `docker exec git`; any other existing container is probed with a
  /// throwaway container over the same workspace volume (the image carries
  /// an entrypoint — `--entrypoint git` overrides it). Any git failure, a
  /// missing workspace volume, or an orphan (no container) is
  /// `evaluable: false` — the guard refuses without force (never delete the
  /// unverifiable; the orphan's removal is the explicit orphan cleanup).
  Future<OrbDeletionGuard> deleteGuard(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    if (OrbState.parse(record.state).isOrphan) {
      return const OrbDeletionGuard(evaluable: false);
    }
    final container = 'orb-$id';
    final state = await _inspectState(container);
    if (state == 'running') {
      // The running container is probed in place.
      return _guardProbe(['exec', container, 'git', '-C', '/workspace']);
    }
    // The container exists but is not running: a throwaway container over
    // the same workspace volume.
    if (!await _workspaceVolumePresent(id)) {
      return const OrbDeletionGuard(evaluable: false);
    }
    final image = await _containerImage(id);
    if (image == null) {
      return const OrbDeletionGuard(evaluable: false);
    }
    return _guardProbe([
      'run',
      '--rm',
      '--entrypoint',
      'git',
      '-v',
      'orb-$id-workspace:/ws',
      image,
      '-C',
      '/ws',
    ]);
  }

  /// The guard's git probe under [git] (the docker argv prefix that runs
  /// git in the orb's clone, spec §2.7): the dirty tree and the unpushed
  /// count; any git failure is unevaluable. When the count is not zero the
  /// probe fetches `origin` once and re-counts (issue #137): a branch the
  /// host pushed leaves the orb's clone without a
  /// `refs/remotes/origin/<branch>`, and `rev-list --not --remotes` then
  /// counts those pushed commits as unpushed — a false refusal. A failed
  /// fetch (no network, no credentials in the throwaway container) keeps
  /// the first count: the guard fails closed, never delete the unverifiable.
  Future<OrbDeletionGuard> _guardProbe(List<String> git) async {
    final status = await run([...git, 'status', '--porcelain']);
    if (status.exitCode != 0) {
      return const OrbDeletionGuard(evaluable: false);
    }
    Future<int?> count() async {
      final out = await run([
        ...git,
        'rev-list',
        '--count',
        'HEAD',
        '--not',
        '--remotes',
      ]);
      if (out.exitCode != 0) return null;
      return int.tryParse(out.stdout.trim());
    }

    var unpushed = await count();
    if (unpushed == null) {
      return const OrbDeletionGuard(evaluable: false);
    }
    if (unpushed > 0) {
      final fetched = await run([...git, 'fetch', 'origin']);
      if (fetched.exitCode == 0) {
        // After a successful fetch the re-count is authoritative — an
        // unreadable one leaves the state unverifiable.
        final recounted = await count();
        if (recounted == null) {
          return const OrbDeletionGuard(evaluable: false);
        }
        unpushed = recounted;
      }
    }
    return OrbDeletionGuard(
      evaluable: true,
      dirty: _lines(status.stdout),
      unpushedCount: unpushed,
    );
  }

  /// The protected deletion (issue #98, spec §2.7): [OrbNotFoundError] when
  /// the id has no record; an `orphan` record goes through the explicit
  /// orphan cleanup ([deleteOrphan] — its semantics are unchanged).
  /// Otherwise the guard ([deleteGuard]) is evaluated first: when it
  /// refuses and [force] is false, [OrbDeletionRefusedError] carries its
  /// reasons. A guard pass or [force] removes the container, the workspace
  /// and data volumes, and the state dir (nothing port-wise to release —
  /// the port is ephemeral; the service data volume is wiped with it — the
  /// accepted consequence, the guard protects the git work, not the
  /// database content).
  Future<void> delete(String id, {bool force = false}) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    if (OrbState.parse(record.state).isOrphan) {
      await deleteOrphan(id);
      return;
    }
    final guard = await deleteGuard(id);
    if (!force && !guard.canDelete) {
      throw OrbDeletionRefusedError(id, guard);
    }
    // The container's image, read before the removal: the state dir's
    // cleaner may need a throwaway container (below).
    final image = await _containerImage(id);
    await _runOrThrow(['rm', '-f', 'orb-$id']);
    // The state dir before the volumes: if its container-side clean fails,
    // the volumes still mark the orb and a retry re-enters through the
    // orphan cleanup — nothing left dangling.
    await _removeStateDir(id, image ?? await imageBuilder.ensureImage());
    _removeStagedConfig(id);
    await _removeVolume('orb-$id-workspace');
    await _removeVolume('orb-$id-data');
  }

  /// The last create/update/wake's config staging copy (`staged-<id>` in
  /// the state root, bridge-owned): a throwaway of the injection, gone with
  /// the deletion (nothing orb-related remains, spec §2.7).
  void _removeStagedConfig(String id) {
    final staged = Directory(joinUnderHome(stateRoot.path, 'staged-$id'));
    if (staged.existsSync()) staged.deleteSync(recursive: true);
  }

  /// Removes the orb's state dir. The dir itself is bridge-owned, but the
  /// container writes through its `/root/.local` bind mount **as root**:
  /// root-owned files the host user cannot unlink (the boot's config, the
  /// opencode data). When the host-side recursive delete hits them, a
  /// throwaway container over the same mount deletes the contents as root,
  /// and the host removes the now-empty dir. [image] is any image present
  /// on the host for the throwaway run.
  Future<void> _removeStateDir(String id, String image) async {
    final stateDir = Directory(joinUnderHome(stateRoot.path, id));
    if (!stateDir.existsSync()) return;
    try {
      stateDir.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      // Root-owned content (the container wrote it): clean through docker.
      // A partial host-side delete may have taken some entries already —
      // the container-side clean is idempotent over the rest.
    }
    await _runOrThrow([
      'run',
      '--rm',
      '--entrypoint',
      'sh',
      '-v',
      '${stateDir.path}:/ocb-state',
      image,
      '-c',
      'find /ocb-state -mindepth 1 -delete',
    ]);
    stateDir.deleteSync();
  }

  /// Removes the volume [name], tolerating an already-absent volume
  /// (idempotent — a broken orb may be missing its workspace volume).
  Future<void> _removeVolume(String name) async {
    final result = await run(['volume', 'rm', name]);
    if (result.exitCode == 0) return;
    final stderr = result.stderr.toLowerCase();
    if (stderr.contains('no such volume') || stderr.contains('not found')) {
      return;
    }
    throw DockerUnavailableError(result.stderr.trim());
  }

  /// The per-orb image update (issue #98, spec §2.8): the container is
  /// recreated on the current shared image over the same workspace and data
  /// volumes — the code lives in the volume and is preserved, the
  /// container is disposable, the in-container rw layer (config, auth) is
  /// re-injected wake-style, and the `ocb.stopped` marker is untouched: a
  /// stopped orb is recreated (not started) and stays stopped. A running
  /// orb is only updatable while it is not busy — no active session and no
  /// pending permission (the update is never forced, and never automatic
  /// on wake) — and comes back running, with a fresh boot and a fresh
  /// ephemeral port. [OrbNotFoundError] for an unknown id; the named
  /// refusals are [OrbRefusalError.notUpdatable] (a state that is neither
  /// running nor stopped — `preparing`, `broken:*` — or a missing state
  /// dir) and [OrbRefusalError.updateBusy].
  Future<OrbRecord> update(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    final s = OrbState.parse(record.state);
    final running = s.isRunning;
    if (!s.isUpdatable) {
      throw const OrbRefusalError(
        OrbRefusalError.notUpdatable,
        'only a running or a stopped orb can be updated',
      );
    }
    final container = 'orb-$id';
    if (running) {
      final password = await lastPassword(id);
      if (password == null) {
        throw OrbSessionsUnavailableError(
          'the orb service password cannot be read from the orb logs',
        );
      }
      final service = _orbService(await _orbUrl(id, record), password);
      if (await _hasBusySessions(service)) {
        throw const OrbRefusalError(
          OrbRefusalError.updateBusy,
          'the orb has a busy session (active or awaiting a permission) — '
          'finish it or stop the orb before the update',
        );
      }
    }
    final stateDir = Directory(joinUnderHome(stateRoot.path, id));
    if (!stateDir.existsSync()) {
      throw const OrbRefusalError(
        OrbRefusalError.notUpdatable,
        'the orb state dir is missing — the orb cannot be updated',
      );
    }
    // The orb's own env, read while the container still exists (the
    // recreate re-applies it — the repo and the commit identity it
    // committed under are kept, spec §3.1).
    final env = await _orbEnv(container);
    final newTag = await imageBuilder.ensureImage();
    if (running) {
      await _runOrThrow(['stop', container]);
    }
    await _runOrThrow(['rm', container]);
    // The recreate: the start-path module's one argv builder (ticket #702),
    // the update variant carrying the old container's `ORB_*` env forward
    // (the repo and the commit identity it committed under are kept, spec
    // §3.1) — `ocb.base` rides as the label only (the env came forward with
    // the container env).
    await startPath.createContainer(
      id: id,
      container: container,
      tag: newTag,
      name: record.name,
      project: record.project,
      branch: record.branch,
      created: record.created,
      stateDirPath: stateDir.path,
      base: record.base,
      env: env,
    );
    // The wake-style re-injection (host-authoritative, §6): the checkout's
    // `.env*` (non-fatal — a missing checkout keeps the last boot's files),
    // then the staged config and the auth into the fresh rw layer, then the
    // gh credentials re-stage (issue #120) — the start-path module's one
    // locality (ticket #702).
    await startPath.reinject(
      id: id,
      container: container,
      project: record.project,
    );
    if (!running) {
      // A stopped orb stays stopped: the container is recreated (created,
      // not started) and the marker is untouched.
      return _replacedState(record, OrbState.stoppedWire);
    }
    // A fresh container holds a fresh log: no stale password lines to
    // skip. The start-path module's one boot (ticket #702).
    final boot = await startPath.boot(id, container: container);
    return OrbRecord(
      id: id,
      name: record.name,
      project: record.project,
      branch: record.branch,
      state: OrbState.runningWire,
      created: record.created,
      url: boot.url,
      base: record.base,
    );
  }

  /// Whether the orb's service is busy (spec §2.10.1): an active session
  /// (TUI-attached, agent working) or a session with a pending permission
  /// request — a mid-turn state, the most fragile thing to carry through a
  /// recreation.
  Future<bool> _hasBusySessions(OpencodeService service) async {
    final active = await service.activeSessionIds();
    if (active.isNotEmpty) return true;
    for (final session in await service.listSessions()) {
      final pending = await service.pendingPermissions(session.id);
      if (pending.isNotEmpty) return true;
    }
    return false;
  }

  /// The container's own `ORB_*` env entries (`Key=Value` strings from its
  /// `Config.Env`), re-applied by the recreate (minus `ORB_ID`, which the
  /// recreate sets explicitly) — the recreate keeps the orb's repo and the
  /// commit identity it committed under (spec §3.1).
  Future<List<String>> _orbEnv(String container) async {
    final result = await run([
      'inspect',
      '--format',
      '{{json .Config.Env}}',
      container,
    ]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    final decoded = jsonDecode(result.stdout);
    if (decoded is! List) return const [];
    return [
      for (final entry in decoded)
        if (entry is String &&
            entry.startsWith('ORB_') &&
            !entry.startsWith('ORB_ID='))
          entry,
    ];
  }

  // ------------------------------------------------------------------------
  // The automated lifecycle pass (issue #101, spec §2.10): the single actor
  // of orb automation — 60-min idle auto-stop through the shared stop path,
  // the 24-h stopped-TTL auto-delete with the guard re-evaluated every pass
  // (never forced), the merged-PR bypass of the TTL, the "cleanup pending"
  // surfacing of guard-blocked candidates, and the mid-run gh re-stage on
  // `push-failed` (issue #167, spec §4).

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

  Timer? _lifecycleTimer;
  bool _lifecycleRunning = false;

  /// The single per-orb exemption point (spec §2.10.5): "is this orb exempt
  /// from auto-cleanup?" — always no today. A future pin answers yes (stored
  /// as a Docker label); the pass consults nothing else.
  bool _isExemptFromAutoCleanup(String id) => false;

  /// Starts the periodic lifecycle pass (spec §2.10): [interval] overrides
  /// the ~1-min pace (tests). A re-issue replaces the running pass.
  void startLifecyclePass({Duration? interval}) {
    _lifecycleTimer?.cancel();
    _lifecycleTimer = Timer.periodic(
      interval ?? lifecyclePassInterval,
      (_) => unawaited(runLifecyclePass()),
    );
  }

  /// Stops the periodic pass (the bridge's shutdown); the pass can still be
  /// driven manually through [runLifecyclePass].
  void stopLifecyclePass() {
    _lifecycleTimer?.cancel();
    _lifecycleTimer = null;
  }

  /// Whether the periodic pass is armed (tests).
  bool get lifecyclePassRunning => _lifecycleTimer != null;

  /// One lifecycle pass over all orbs (spec §2.10) — the single actor:
  ///
  /// 1. a **running** orb with no busy session (active session or pending
  ///    permission) for [idleStopAfter] is auto-stopped through exactly the
  ///    shared [stop] path (all sessions, in-flight included, move to the
  ///    host; unguarded by construction);
  /// 2. a **stopped** orb is an auto-delete candidate once the container's
  ///    last exit is older than [stoppedAutoDeleteAfter] — or immediately,
  ///    on the pass following its stop, when its PR is merged (§2.10.3); the
  ///    deletion [deleteGuard] is re-evaluated on every pass and the
  ///    candidate is deleted **without force** when it passes, kept and
  ///    surfaced as cleanup-pending with the guard's reason when it blocks;
  /// 3. orphans, broken orbs, and preparing orbs are left alone (no
  ///    auto-reaping, no auto-force — §2.10.4); [delete]'s guard is the
  ///    leak backstop: a leaked orphan's gone-from-the-remote commits read
  ///    as unpushed and keep it alive behind the badge;
  /// 4. a **running** orb whose `push-failed` marker is set gets a
  ///    best-effort mid-run gh re-stage + in-container re-probe
  ///    ([_lifecycleGhRestage], issue #167, spec §4) — the list itself stays
  ///    probe-free, this pass is where the container probe lives.
  ///
  /// Every per-orb failure is swallowed (the next pass retries): one orb's
  /// docker hiccup never cancels the pass, and the pass never throws.
  /// [now] is the wall clock the idle and TTL comparisons run against
  /// (tests inject a scripted one; production uses `DateTime.now()`).
  Future<void> runLifecyclePass({DateTime? now}) async {
    if (_lifecycleRunning) return;
    _lifecycleRunning = true;
    try {
      final clock = now ?? DateTime.now();
      final List<OrbRecord> records;
      try {
        records = await list();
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
          await _lifecycleOrb(record, clock);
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
      _lifecycleRunning = false;
    }
  }

  /// The pass's per-orb step (see [runLifecyclePass]).
  Future<void> _lifecycleOrb(OrbRecord record, DateTime now) async {
    final s = OrbState.parse(record.state);
    if (s.isRunning) {
      var autoStopped = false;
      final busy = await _orbIsBusy(record);
      if (busy == null || busy) {
        // Busy — or its busy state could not be read (degraded service,
        // unreadable password): never stop an orb you cannot prove idle.
        _idleSince.remove(record.id);
      } else {
        final idle = _idleSince.putIfAbsent(record.id, () => now);
        if (now.difference(idle) >= idleStopAfter) {
          // Auto-stop is exactly the shared stop path (§2.10.1). A failed
          // stop leaves the clock set: the next pass retries.
          await stop(record.id);
          _idleSince.remove(record.id);
          autoStopped = true;
        }
      }
      if (!autoStopped) {
        // The mid-run gh re-stage (issue #167, spec §4): only a
        // still-running orb — an orb this pass is stopping gets its
        // re-stage + re-probe on the wake's shared start path instead.
        await _lifecycleGhRestage(record, now);
      }
      return;
    }
    // A plain `stopped` or `cleanup_pending:<reason>` orb is the same
    // container stopped with the pass's own badge (the list already
    // composed it): re-run the candidate rule. Anything else
    // (preparing, broken:*, orphan) is left alone.
    if (s.isStoppedLike) {
      await _lifecycleStopped(record, now);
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
  /// Runs only here, never in [list] (the hot path stays probe-free,
  /// §2.2/§2.9). Gated per marker generation (the marker's mtime): while
  /// the marker persists, at most one re-stage + probe per
  /// [ghRestageBackoff]; a fresh failure after a clearing re-attempts
  /// promptly. The marker re-read is host-side (the file the hook writes);
  /// every failure swallows to the next pass, like the rest of the per-orb
  /// step (the pass never throws).
  Future<void> _lifecycleGhRestage(OrbRecord record, DateTime now) async {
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
  Future<void> _lifecycleStopped(OrbRecord record, DateTime now) async {
    _idleSince.remove(record.id);
    final merged = await _prIsMerged(record);
    if (!merged) {
      final exit = await _lastExit(record.id);
      if (exit == null || now.difference(exit) < stoppedAutoDeleteAfter) {
        // Not yet a candidate: no badge before candidacy (§9.4 — the badge
        // marks guard-blocked *candidates*).
        await markers.clearCleanupPending(record.id);
        return;
      }
    }
    try {
      // Never force — the automated path (§2.10.2): [delete] re-evaluates
      // the deletion guard on this very pass and a blocked candidate is
      // kept.
      await delete(record.id);
    } on OrbDeletionRefusedError catch (e) {
      await markers.markCleanupPending(record.id, _autoCleanupReason(e.guard));
    }
  }

  /// Whether the orb's service is busy, or `null` when it cannot be read
  /// (a degraded orb, an unroutable descriptor, a service error): the
  /// caller treats both as "keep the orb alive" — the pass never stops an
  /// orb it cannot prove idle.
  ///
  /// The descriptor's reachability is the module's single gate
  /// ([OrbUpstream.reachable], issue #275 — read here, not re-encoded): an
  /// unroutable orb (not running, url-less, no `server password` line yet)
  /// has no descriptor and its busy state is unreadable → `null` (keep
  /// alive). The url keeps [_orbUrl]'s `_hostPort` fallback, so an orb the
  /// list cannot give a url for still gets a descriptor when it is running
  /// with a password — "busy unreadable" = keep alive, as before.
  Future<bool?> _orbIsBusy(OrbRecord record) async {
    try {
      final password = await lastPassword(record.id);
      final url = await _orbUrl(record.id, record);
      final upstream = OrbUpstream.reachable(
        id: record.id,
        state: record.state,
        url: url,
        password: password,
      );
      if (upstream == null) return null;
      return await _hasBusySessions(
        _orbService(upstream.url, upstream.password),
      );
    } catch (_) {
      return null;
    }
  }

  /// Whether the orb's branch PR reports `merged` (the TTL bypass,
  /// §2.10.3). Any absence — no `gh`, no repo, no PR, a failed call — is
  /// false (the TTL applies). A merged PR never stops a live orb here: this
  /// is consulted only for an orb that is already stopped.
  Future<bool> _prIsMerged(OrbRecord record) async =>
      (await _prFor(record))?.state == 'merged';

  /// The container's last exit (the stopped clock, spec §2.10: read from
  /// `docker inspect` — no new state), or `null` when it cannot be read or
  /// the container has never exited (`0001-01-01T00:00:00Z`). A `null`
  /// leaves the orb out of the TTL rule until the clock is readable.
  Future<DateTime?> _lastExit(String id) async {
    final result = await run([
      'inspect',
      '--format',
      '{{.State.FinishedAt}}',
      'orb-$id',
    ]);
    if (result.exitCode != 0) return null;
    final exit = DateTime.tryParse(result.stdout.trim());
    // Docker's never-exited zero value (`0001-01-01T00:00:00Z`): no clock.
    if (exit == null || exit.year <= 1) return null;
    return exit;
  }

  /// The cleanup-pending badge's reason from the guard's evaluation (spec
  /// §2.10.2: "uncommitted / unpushed work"; an unreadable workspace names
  /// itself — the leaked-variant backstop, §2.10.4).
  static String _autoCleanupReason(OrbDeletionGuard guard) {
    if (!guard.evaluable) return 'workspace unreadable';
    final parts = [
      if (guard.dirty.isNotEmpty) 'uncommitted work',
      if (guard.unpushedCount > 0) 'unpushed work',
    ];
    return parts.isEmpty ? 'work needs protecting' : parts.join(' and ');
  }

  /// The `docker cp` export (issue #98, spec §3.4): a lossless tar.gz of
  /// the whole orb workspace (untracked files and `.git` included) written
  /// next to the project's local clone (the checkout's parent dir) with the
  /// deterministic [exportFileName] name — the user extracts and resumes
  /// exactly where the agent stopped. A running orb tars in place
  /// (`docker exec tar`, then `docker cp` out — a binary cannot flow
  /// through the string runner seam); a stopped or broken orb and an
  /// orphan use a throwaway container over the workspace volume with the
  /// target dir bind-mounted (`--entrypoint tar` overrides the image's
  /// entrypoint; the orphan runs on the current shared image). Returns the
  /// export file's path.
  Future<String> export(String id) async {
    final record = await _record(id);
    if (record == null) throw OrbNotFoundError(id);
    final resolve = checkoutFor;
    final checkout = resolve == null ? null : await resolve(record.project);
    if (checkout == null || checkout.trim().isEmpty) {
      throw const OrbRefusalError(
        OrbRefusalError.missingCheckout,
        'the project checkout is not available on the host — the workspace '
        'cannot be exported',
      );
    }
    final targetDir = File(checkout).parent.path;
    final fileName = exportFileName(
      record.name,
      record.id,
      DateTime.now().toUtc(),
    );
    final target = joinUnderHome(targetDir, fileName);
    if (!OrbState.parse(record.state).isOrphan) {
      final state = await _inspectState('orb-$id');
      if (state == 'running') {
        await _runOrThrow([
          'exec',
          'orb-$id',
          'tar',
          'czf',
          '/tmp/$fileName',
          '-C',
          '/workspace',
          '.',
        ]);
        await _runOrThrow(['cp', 'orb-$id:/tmp/$fileName', target]);
        // Best-effort cleanup inside the orb (the container is disposable).
        await run(['exec', 'orb-$id', 'rm', '-f', '/tmp/$fileName']);
        return target;
      }
    }
    // A non-running container (or none at all — the orphan): a throwaway
    // container over the workspace volume, writing into the bind-mounted
    // out dir.
    await _requireWorkspaceVolume(id);
    final image = OrbState.parse(record.state).isOrphan
        ? await imageBuilder.ensureImage()
        : await _containerImage(id);
    if (image == null) {
      throw const OrbRefusalError(
        OrbRefusalError.missingWorkspace,
        'the orb container image cannot be read — the workspace cannot be '
        'exported',
      );
    }
    await _runOrThrow([
      'run',
      '--rm',
      '--entrypoint',
      'tar',
      '-v',
      'orb-$id-workspace:/ws',
      '-v',
      '$targetDir:/out',
      image,
      '-czf',
      '/out/$fileName',
      '-C',
      '/ws',
      '.',
    ]);
    return target;
  }

  /// Refuses when the orb's workspace volume is missing (issue #98, spec
  /// §3.4 — [OrbRefusalError.missingWorkspace]: there is nothing to
  /// export).
  Future<void> _requireWorkspaceVolume(String id) async {
    if (await _workspaceVolumePresent(id)) return;
    throw const OrbRefusalError(
      OrbRefusalError.missingWorkspace,
      'the orb workspace volume is missing — there is nothing to export',
    );
  }

  /// Whether the labeled volume `orb-<id>-workspace` exists (the filter is
  /// the id's prefix — the data volume may share it).
  Future<bool> _workspaceVolumePresent(String id) async {
    final result = await run([
      'volume',
      'ls',
      '--filter',
      'name=orb-$id-',
      '--format',
      '{{.Name}}',
    ]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    return _lines(result.stdout).contains('orb-$id-workspace');
  }

  /// The image reference the orb's own container was created from (its
  /// `Config.Image`) — what a throwaway container (the guard's git, the
  /// export's tar) runs on; `null` when the container does not exist or the
  /// image cannot be read.
  Future<String?> _containerImage(String id) async {
    final result = await run([
      'inspect',
      '--format',
      '{{.Config.Image}}',
      'orb-$id',
    ]);
    if (result.exitCode != 0) return null;
    final image = result.stdout.trim();
    return image.isEmpty ? null : image;
  }

  /// The export file name (issue #98, spec §3.4):
  /// `<sanitized name>-<id>-<YYYYMMDD-HHMMSS>UTC.tar.gz` — deterministic
  /// for a given (name, id, instant), pure (the lifecycle's tests pin the
  /// format). [now] is converted to UTC.
  static String exportFileName(String name, String id, DateTime now) {
    final utc = now.toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${utc.year}${two(utc.month)}${two(utc.day)}-'
        '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}UTC';
    return '${_exportNamePart(name)}-$id-$stamp.tar.gz';
  }

  /// The name part of the export file name: lowercased, every run of
  /// characters outside `[a-z0-9._-]` collapsed to one `-`, leading and
  /// trailing separators trimmed, `orb` when nothing is left.
  static String _exportNamePart(String name) {
    final cleaned = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'^[.-]+|[.-]+$'), '');
    return cleaned.isEmpty ? 'orb' : cleaned;
  }

  /// Whether [url] is a GitHub remote url — `https://`, `http://`, the
  /// scp-like `git@github.com:`, or `ssh://` form (spec §2.3: the push
  /// channel is gh-backed, GitHub only).
  static bool isGitHubRemote(String url) {
    final u = url.trim();
    return u.startsWith('https://github.com/') ||
        u.startsWith('http://github.com/') ||
        u.startsWith('git@github.com:') ||
        u.startsWith('ssh://git@github.com/');
  }

  /// The current `server password` of orb [id]: the last `server password`
  /// line of its container log (spec §7.1: the password is re-derived at
  /// every start — the last line wins on a respawn). `null` when the
  /// container log cannot be read (the orb is gone or docker is down).
  /// Delegates to the start-path module (ticket #702), which owns the log
  /// read and the password parse.
  @override
  Future<String?> lastPassword(String id) => startPath.lastPassword(id);

  /// The last boot stage word of [log] (the entrypoint's
  /// `[orb] stage: <word>` lines — spec §9.3), or `null` when the log has
  /// none (a boot that has not reached its first stage yet).
  static String? lastStage(String log) {
    String? stage;
    const prefix = '[orb] stage: ';
    for (final line in const LineSplitter().convert(log)) {
      if (line.startsWith(prefix)) {
        final word = line.substring(prefix.length).trim();
        if (word.isNotEmpty) stage = word;
      }
    }
    return stage;
  }

  /// The `owner/repo` a GitHub remote url encodes — the four forms
  /// [isGitHubRemote] accepts (https, http, scp-like, ssh://), with or
  /// without the `.git` suffix — or `null` when the url is not one of them
  /// (issue #96: the repo for the PR query).
  static String? githubRepo(String url) {
    final u = url.trim();
    String? rest;
    if (u.startsWith('https://github.com/')) {
      rest = u.substring('https://github.com/'.length);
    } else if (u.startsWith('http://github.com/')) {
      rest = u.substring('http://github.com/'.length);
    } else if (u.startsWith('git@github.com:')) {
      rest = u.substring('git@github.com:'.length);
    } else if (u.startsWith('ssh://git@github.com/')) {
      rest = u.substring('ssh://git@github.com/'.length);
    } else {
      return null;
    }
    if (rest.endsWith('.git')) {
      rest = rest.substring(0, rest.length - '.git'.length);
    }
    final parts = rest.split('/');
    if (parts.length != 2 || parts.any((p) => p.isEmpty)) return null;
    return '${parts[0]}/${parts[1]}';
  }

  // ------------------------------------------------------------------------
  // The creation steps.

  Future<void> _refuseIfNameTaken(String project, String name) async {
    final result = await run([
      'ps',
      '-a',
      '--filter',
      'label=ocb.orb=true',
      '--filter',
      'label=ocb.project=$project',
      '--format',
      '{{.Label "ocb.name"}}',
    ]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    for (final line in _lines(result.stdout)) {
      if (line == name) throw OrbNameTakenError(project, name);
    }
  }

  Future<String> _remoteUrl(String checkout) async {
    final result = await git([
      'remote',
      'get-url',
      'origin',
    ], workingDirectory: checkout);
    if (result.exitCode != 0) {
      throw const OrbRefusalError(
        OrbRefusalError.noRemote,
        'the project has no git remote to push the orb branch to',
      );
    }
    final url = result.stdout.trim();
    if (!OrbService.isGitHubRemote(url)) {
      throw OrbRefusalError(
        OrbRefusalError.nonGithubRemote,
        'the project remote is not a GitHub remote: $url',
      );
    }
    return url;
  }

  Future<(String, String)> _checkoutGitIdentity(String checkout) async {
    // Resolved the way `git commit` resolves it inside the repo (issue #240):
    // `git config` run at the checkout reads the repo-local config first and
    // falls back to the global config on its own — no two-layer read here.
    // Refuse only when both layers lack the value.
    final name = await _gitConfigValue('user.name', checkout);
    final email = await _gitConfigValue('user.email', checkout);
    if (name.isEmpty || email.isEmpty) {
      throw const OrbRefusalError(
        OrbRefusalError.missingGitIdentity,
        'no git identity in the project checkout or the global git config '
        '(user.name / user.email) — the orb commits as the checkout identity '
        '(spec §3.1); set it and retry',
      );
    }
    return (name, email);
  }

  Future<String> _gitConfigValue(String key, String checkout) async {
    final result = await git(['config', key], workingDirectory: checkout);
    if (result.exitCode != 0) return '';
    return result.stdout.trim();
  }

  Future<void> _createVolume(
    String name,
    String id,
    String orbName,
    String project,
    String branch,
    String created, [
    String? base,
  ]) async {
    await _runOrThrow([
      'volume',
      'create',
      '--name',
      name,
      '--label',
      'ocb.orb=true',
      '--label',
      'ocb.id=$id',
      '--label',
      'ocb.name=$orbName',
      '--label',
      'ocb.project=$project',
      '--label',
      'ocb.branch=$branch',
      if (base != null) ...['--label', 'ocb.base=$base'],
      '--label',
      'ocb.created=$created',
    ]);
  }

  /// The raw `docker inspect State.Status` of the named [container] (the
  /// one implementation is [containerState], issue #496 — this is the same
  /// read under the container-name contract the lifecycle call sites hold:
  /// `deleteGuard`, `export`, the boot wait). A missing container is a torn
  /// read for these callers — they refuse orphans before reaching this
  /// point — so it fails closed here instead of surfacing a `null` state.
  /// Throws [DockerUnavailableError] when the daemon cannot be read.
  Future<String> _inspectState(String container) async {
    final id = container.startsWith('orb-')
        ? container.substring(4)
        : throw ArgumentError.value(
            container,
            'container',
            'not an orb container (orb-<id>)',
          );
    final state = await containerState(id);
    if (state == null) {
      throw StateError('$container has no container (an orphan)');
    }
    return state;
  }

  /// The raw container status of the orb [id] (`running`, `created`, `exited`,
  /// `dead`, …) — the one docker fact the task service's fleet-health read and
  /// dead-before-completion settle need (issue #496). It is the **raw**
  /// `docker inspect State.Status`, not the list's composed [OrbState] string
  /// (`OrbState.compose` collapses `exited`/`dead` to `stopped`, so the
  /// composed state cannot tell a dead-before-completion crash from a clean
  /// stop). `null` when the orb has no container (an orphan — labeled volumes
  /// without a container), the only "gone" that is not an `exited`/`dead`
  /// status. Throws [DockerUnavailableError] when the daemon cannot be read.
  ///
  /// One `docker inspect` (the status format doubles as the presence probe:
  /// `inspect` exits 1 for a missing container, as [_record] relies on) —
  /// the one implementation of the raw status read. The start-path module's
  /// boot wait rides it through the constructor's closure seam (ticket
  /// #702); [ _rawContainerState] is the same read over a bare runner, the
  /// shape the initializer passes (an initializer cannot touch `this`).
  @override
  Future<String?> containerState(String id) => _rawContainerState(run, id);

  /// The raw status read over an arbitrary docker [run]ner (the one
  /// implementation, issue #496 — see [containerState]).
  static Future<String?> _rawContainerState(DockerRunner run, String id) async {
    final result = await run([
      'inspect',
      'orb-$id',
      '--format',
      '{{.State.Status}}',
    ]);
    if (result.exitCode != 0) {
      if (result.exitCode == 1) return null; // No such container: orphan.
      throw DockerUnavailableError(result.stderr.trim());
    }
    return result.stdout.trim();
  }

  /// Whether the orb [id] carries the clean-stop marker (the stop's `stopped`
  /// gate, spec §2.4/§2.5): `true` for a deliberate, session-moved stop,
  /// `false` for a crash (the container died without the stop running) and for
  /// a never-stopped orb. The task service's dead-before-completion settle
  /// reads this (issue #496) so a clean stop — whose work was moved to the
  /// host, not lost — is never reported as a death.
  @override
  bool stoppedMarker(String id) => markers.stopped(id);

  Future<void> _runOrThrow(List<String> argv) async {
    final result = await run(argv);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
  }

  String _mintId() {
    final random = Random.secure();
    return List.generate(8, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  // ------------------------------------------------------------------------
  // The list composition.

  /// [record] with its [state] (the wire string), its url cleared — every
  /// other field a copy. The record's state string is replaced wholesale
  /// (the update's stopped recreation, the stop's result).
  OrbRecord _replacedState(OrbRecord record, String state) => OrbRecord(
    id: record.id,
    name: record.name,
    project: record.project,
    branch: record.branch,
    state: state,
    created: record.created,
    url: null,
    pr: record.pr,
    base: record.base,
    pushFailing: record.pushFailing,
    ghAuthFailed: record.ghAuthFailed,
    bootReason: record.bootReason,
  );

  List<String> _lines(String output) => [
    for (final line in const LineSplitter().convert(output))
      if (line.trim().isNotEmpty) line.trim(),
  ];
}

Future<GitCliResult> _hostGitRun(
  String binary,
  List<String> argv, {
  String? workingDirectory,
}) async {
  final result = await Process.run(
    binary,
    argv,
    workingDirectory: workingDirectory,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return GitCliResult(
    exitCode: result.exitCode,
    stdout: result.stdout as String,
    stderr: result.stderr as String,
  );
}

Future<GitCliResult> _hostGhRun(String binary, List<String> argv) async {
  final result = await Process.run(
    binary,
    argv,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return GitCliResult(
    exitCode: result.exitCode,
    stdout: result.stdout as String,
    stderr: result.stderr as String,
  );
}
