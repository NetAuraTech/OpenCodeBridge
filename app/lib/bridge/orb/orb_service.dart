import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../core/host/host_binary_resolver.dart';
import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import '../../orbs/model/orb.dart';
import '../../sessions/model/session.dart';
import '../docker/docker_repository_contract.dart';
import '../events/event_publisher.dart';
import '../core/opencode/opencode_cli.dart';
import '../core/opencode/opencode_descriptor_bootstrap.dart';
import '../core/opencode/opencode_http_service.dart';
import '../core/opencode/opencode_service.dart';
import '../sessions/session_row.dart';
import '../../sessions/model/command.dart';
import 'orb_build_context.dart';
import 'orb_container_start.dart';
import 'orb_gh_credential_staging.dart';
import 'orb_image_builder.dart';
import 'orb_image_default_store.dart';
import 'orb_lifecycle_pass_cluster.dart';
import 'orb_marker_store.dart';
import 'orb_move_cluster.dart';
import 'orb_preset_store.dart';
import 'orb_record_composition.dart';
import 'orb_task_contract.dart';
import '../../orbs/model/orb_state_machine.dart';
import '../events/orb_upstream_source.dart';

// The move-to-orb seam and the orb domain's cross-domain error taxonomy now
// live in the contract (ticket #463, ADR-0010: the sessions domain depends on
// the contract, not this implementation). Re-export so the orb domain's own
// surface (and its tests) keep resolving them through this file.
export 'orb_move_contract.dart';

// The move/export/import cluster module (spec #732 candidate 6, ticket #739):
// the session move primitive, the staged export/import machinery, and the
// workspace export live in their own module of the orb domain; the service
// delegates the machinery to it. The module's endpoint type (`OpencodeEndpoint`)
// travels with it — this re-export keeps the domain's existing surface (and its
// tests, and the composition roots) resolving it unchanged. The cluster class
// itself is not re-exported (ticket #741): its consumers import the module
// directly.
export 'orb_move_cluster.dart' show OpencodeEndpoint;

// The task-service seam (spec #617 F1, issue #619): the task module depends
// on the contract, not on this implementation. Same re-export rationale as
// the move seam above.
export 'orb_task_contract.dart';

// The gh-credential staging module (spec #698 candidate 2, ticket #701): the
// host-token staging and the in-container gh proof live in their own module
// of the orb domain; the service delegates to it (the CLI result/runner types
// travel with the module — this re-export keeps the domain's existing surface
// and its tests resolving them unchanged). The staging class itself is not
// re-exported (ticket #741): its consumers import the module directly.
export 'orb_gh_credential_staging.dart' show GhRunner, GitCliResult;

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
/// found. The lookup names its binary on the one host-binary resolver
/// (spec #698 candidate 3, ticket #703): [resolveHostBinary] owns the
/// exec-bit PATH rule and the host-platform adapter's `findOnPath` branch
/// (issue #537's contract — the per-OS PATH shape), so this site — like the
/// gh/docker/opencode ones — names, never re-implements. [adapter] overrides
/// the ambient adapter (the composition roots thread their injected instance
/// through); [path] overrides `PATH` (tests): a non-null [path] keeps the
/// resolver's direct scan (the tests pin the Linux-adapter exec-bit internals
/// and must not depend on the ambient adapter). Mirrors [findHostDocker].
Future<String?> findHostGit({String? path, HostPlatformAdapter? adapter}) =>
    resolveHostBinary('git', path: path, adapter: adapter);

/// The host git CLI's [GitRunner] seam (like [DockerRepository.hostCli] is for
/// docker): the same host invocation the default [OrbService] uses.
GitRunner hostGitRunner(String binary) =>
    (argv, {workingDirectory}) =>
        _hostGitRun(binary, argv, workingDirectory: workingDirectory);

/// Resolves the gh CLI on this host's PATH, or `null` when it is not
/// found. The lookup names its binary on the one host-binary resolver
/// (spec #698 candidate 3, ticket #703 — [resolveHostBinary] owns the
/// exec-bit PATH rule), so this site never re-implements the host fact
/// inline. [adapter] overrides the ambient adapter (the composition roots
/// thread their injected instance through); [path] overrides `PATH` (tests):
/// a non-null [path] keeps the resolver's direct scan (the tests pin the
/// Linux-adapter exec-bit internals and must not depend on the ambient
/// adapter). Mirrors [findHostGit].
Future<String?> findHostGh({String? path, HostPlatformAdapter? adapter}) =>
    resolveHostBinary('gh', path: path, adapter: adapter);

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
    this.presets,
    this.imageDefaults,
    this.opencodeCli,
    this.checkoutFor,
    this.hostSessions,
    this.orbServiceFor,
    this.hostEndpoint,
    this.hostCredentials,
    this.bootTimeout = const Duration(minutes: 10),
    this.pollInterval = const Duration(milliseconds: 500),
    OrbMarkerStore? markers,
    OrbGhCredentialStaging? ghStaging,
    OrbContainerStart? startPath,
    OrbMoveCluster? moveCluster,
    OrbLifecyclePassCluster? lifecyclePass,
  }) : markers = markers ?? FileOrbMarkerStore(stateRoot) {
    // The gh staging module (ticket #701) is built ONCE here (ticket #741) —
    // the library's single default construction site: the start-path module
    // (ticket #702) and the lifecycle-pass cluster (ticket #740) below share
    // this one instance. The `this.` assignments are required because the
    // constructor parameters shadow the fields in the body (the
    // orb_task_service precedent).
    this.ghStaging =
        ghStaging ??
        OrbGhCredentialStaging(
          gh: gh,
          run: run,
          stateRoot: stateRoot,
          markers: this.markers,
          emit: emit,
        );
    // The start-path module (ticket #702) rides the service's own seams; the
    // raw container status read is the service's one implementation
    // (issue #496), passed as a closure over the runner.
    this.startPath =
        startPath ??
        OrbContainerStart(
          run: run,
          spawn: spawn,
          home: home,
          stateRoot: stateRoot,
          bridgePort: bridgePort,
          hostIp: hostIp ?? hostDockerHostIp,
          containerState: (String id) => _rawContainerState(run, id),
          ghStaging: this.ghStaging,
          emit: emit,
          checkoutFor: checkoutFor,
          hostCredentials: hostCredentials,
          bootTimeout: bootTimeout,
          pollInterval: pollInterval,
        );
    // The move cluster module (ticket #739) rides the service's own seams; the
    // raw container status read is the service's one implementation
    // (issue #496), passed as a closure over the runner.
    this.moveCluster =
        moveCluster ??
        OrbMoveCluster(
          run: run,
          imageBuilder: imageBuilder,
          containerState: (String id) => _rawContainerState(run, id),
        );
    // The lifecycle-pass cluster module (ticket #740) rides the service's
    // own seams: the marker store and the gh staging module (the fields built
    // above), plus tear-offs of the shared paths the pass drives (the list,
    // the stop, the unforced delete) and the thin read adapters (the busy
    // read, the PR-state read, the last exit). The `this.` is required: the
    // constructor parameter shadows the field in the body (the
    // orb_task_service precedent).
    this.lifecyclePass =
        lifecyclePass ??
        OrbLifecyclePassCluster(
          markers: this.markers,
          ghStaging: this.ghStaging,
          listOrbs: list,
          stopOrb: stop,
          deleteOrb: _deleteAutoCandidate,
          isBusy: _orbIsBusy,
          isPrMerged: _prIsMerged,
          lastExit: _lastExit,
        );
  }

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

  /// The image pipeline (the preset ensure/rebuild chain, spec §5.3;
  /// issue #881: the mechanism base is the chain's head only — never an
  /// orb's image, and the throwaway substrate resolves against it
  /// resolve-only).
  final OrbImageBuilder imageBuilder;

  /// The image-preset descriptor store (spec #846, issues #877/#878/
  /// #881): the per-orb update's legacy migration resolves the project's
  /// image default through it — a legacy orb (no `ocb.image` label)
  /// updates onto the default's preset image when the project carries one
  /// — a labeled orb's update resolves its OWN recorded tag's preset
  /// through it before recreating: a deleted descriptor (#864) is the
  /// family's named `OrbPresetNotFoundError`, and the orb keeps its image
  /// (issue #878) — and the create's bridge-side default resolution reads
  /// through it (issue #881, contract B: every orb is created on a
  /// preset image). The composition root wires it (the bridge's preset
  /// store, issue #850); a default configured with no store wired is the
  /// named `image_unavailable` refusal (the spawn's pattern, issue
  /// #853).
  final OrbPresetStore? presets;

  /// The per-project image-default store (spec #846, issues #877/#881):
  /// the image default (GLOSSARY: Image default) the per-orb update's
  /// legacy migration and the create's bridge-side resolution read — a
  /// legacy orb migrates onto the project's default when one is
  /// configured, and a create with no named image lands on the default's
  /// preset image; with none, the update recreates on the container's own
  /// image and the create is refused (issue #881, contract B — the
  /// retired all-in-one path builds nothing). The composition root wires
  /// it (the bridge's image-default store, issue #855).
  final OrbImageDefaultStore? imageDefaults;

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
  /// own seams when not injected (tests may fake the module itself) — once,
  /// in the constructor body, shared with the start path and the lifecycle
  /// pass (ticket #741).
  late final OrbGhCredentialStaging ghStaging;

  /// The container start path module (spec #698 candidate 2, ticket #702):
  /// the `docker create` argv, the re-injection order, and the boot wait
  /// live in their own module of the orb domain; the service delegates the
  /// whole start sequence of create/wake/update to it. Constructed from the
  /// constructor's own seams when not injected (tests may fake the module
  /// itself).
  late final OrbContainerStart startPath;

  /// The move/export/import cluster module (spec #732 candidate 6, ticket
  /// #739): the session move primitive, the staged export/import/delete
  /// machinery, the parent-first ordering, and the `docker cp` workspace
  /// export live in their own module of the orb domain; the service keeps
  /// the orchestration (the availability checks, the stop's per-session
  /// staging and marker, the move-to-orb resolution, the export's record +
  /// checkout resolution). Constructed from the constructor's own seams when
  /// not injected (tests may fake the module itself).
  late final OrbMoveCluster moveCluster;

  /// The lifecycle-pass cluster module (spec #732 candidate 6, ticket #740):
  /// the automated lifecycle pass — the 60-min idle auto-stop, the 24-h
  /// stopped-TTL auto-delete (merged-PR bypass, cleanup-pending surfacing),
  /// and the mid-run gh re-stage — lives in its own module of the orb
  /// domain; the service keeps the shared paths the pass drives (the list,
  /// the stop, the unforced delete) and the thin read adapters. Constructed
  /// from the constructor's own seams when not injected (tests may fake the
  /// module itself).
  late final OrbLifecyclePassCluster lifecyclePass;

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

  /// Resolves the host endpoint's CLI overlay (the `--server` url and the
  /// `OPENCODE_PASSWORD`) from the shared-service descriptor
  /// (`~/.local/state/opencode/service.json`) — the plain `serve` the bridge
  /// booted (ADR-0008), NOT the managed background service the CLI's
  /// default resolution would start on the already-used port (issue #792).
  /// `null` (no provider injected, or the descriptor unreadable): the host
  /// import/export then refuses with [OrbSessionsUnavailableError] rather
  /// than falling back to the CLI's default discovery. The composition
  /// root injects a descriptor read through the host adapter; tests inject
  /// a fake.
  final Future<OpencodeDescriptorCredentials?> Function()? hostEndpoint;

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

  /// The per-orb `server password` cache (issue #812): the password is
  /// stable for the life of the container, so [lastPassword] reads
  /// `docker logs` only on a miss — the reconcile path no longer re-runs
  /// the log read per orb per pass. Seeded from the boot result on every
  /// start ([create], [wake], a running [update]) and dropped wherever the
  /// container goes away ([stop], [delete], [deleteOrphan], an [update]'s
  /// recreate) — an entry never outlives the container that minted it.
  final Map<String, String> _passwords = {};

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
  ///
  /// [image] (issue #853, spec #846) is the resolved image tag the orb is
  /// created on: the task service hands the preset image's tag when the
  /// spawn named an `image` (its ensure chain built/reused the preset image
  /// before the create). `null` resolves the project's image default
  /// bridge-side (issue #881, contract B — the #856/#880 pattern,
  /// [_resolveCreateImage]): no default is the named [OrbImageRequiredError]
  /// carrying the tier's available names, a default resolves its descriptor
  /// and ensures the preset image through the two-tier chain. Every orb is
  /// created on a preset image — the all-in-one build path is retired — and
  /// the `ocb.image` label records the resolved tag, so no new legacy orb
  /// is born (the create stamps what it lands on).
  @override
  Future<OrbRecord> create({
    required String project,
    required String name,
    required String checkout,
    String? base,
    String? branch,
    String? image,
  }) async {
    // The up-front refusals (spec §2.3), in order.
    await _refuseIfNameTaken(project, name);
    final remote = await _remoteUrl(checkout);
    final gitIdentity = await _checkoutGitIdentity(checkout);

    // Issue #881 (contract B of spec #846): the resolved tag — the
    // caller's when one was handed (its ensure chain already ran), the
    // project's image default resolved bridge-side otherwise. There is no
    // base-image path anymore: every orb lands on a preset image, and a
    // project with no default is refused (the refusal settles no record).
    final tag = await _resolveCreateImage(project, image);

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
    //
    // The spawn atomicity (issue #757, part 1): everything between here and
    // the boot's verdict runs inside one guard — a failure there removes the
    // container this call created (best-effort), so a spawn that fails before
    // the orb is up never leaves an unrecorded container behind for a later
    // spawn to trip over. The failure is rethrown untouched: the caller's
    // answer keeps the original cause.
    bool unbooted = true;
    try {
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
        // Issue #881: the label records the resolved tag — every create
        // lands on a preset image, so every orb is born labeled (no new
        // legacy orb): the `ocb.image` provenance the update follows
        // (issues #876/#877).
        image: tag,
      );

      // The re-injection order (host-authoritative, §6.1/§6.2/§4): the
      // checkout's `.env*` (always before the start, so the first-start clone
      // runs over the injected files), the staged config, the auth, and the
      // gh credentials — the start-path module's one locality (ticket #702).
      await startPath.reinject(
        id: id,
        container: container,
        checkout: checkout,
      );

      // The start: the entrypoint's first-start path (clone, hook,
      // container-local gitconfig — spec §6.3) then `opencode serve`, and the
      // boot wait — the start-path module's one boot (ticket #702).
      final boot = await startPath.boot(id, container: container);
      _passwords[id] = boot.password;
      unbooted = false;
      return OrbRecord(
        id: id,
        name: name,
        project: project,
        branch: resolved,
        state: OrbState.runningWire,
        created: created,
        url: boot.url,
        base: base,
        image: tag,
      );
    } finally {
      if (unbooted) await _cleanupUnbooted(id);
    }
  }

  /// The create's resolved image tag (issue #881, contract B of spec #846):
  /// the caller's resolved tag when one was handed (its ensure chain built
  /// or reused the preset image before the create), otherwise the project's
  /// image default resolved bridge-side — the #856/#880 pattern: the
  /// descriptor resolved ([OrbPresetStore.require]; a default naming a
  /// deleted preset is the family's named `preset_not_found`, never a
  /// silent fallback), the preset image ensured through the two-tier chain
  /// ([OrbImageBuilder.ensurePresetImage]: the base first, then the preset
  /// — build-if-missing, issue #849). A project carrying no image default
  /// is the named [OrbImageRequiredError] with the tier's available names
  /// (the spawn's refusal shape, issue #880 — there is no implicit
  /// fallback image, and the retired all-in-one build path is never
  /// rebuilt); a default configured with no preset store wired is the
  /// named [OrbRefusalError.imageUnavailable] refusal (the family's
  /// pattern, issue #853).
  Future<String> _resolveCreateImage(String projectId, String? image) async {
    if (image != null && image.isNotEmpty) return image;
    final store = presets;
    final fallback = imageDefaults?.get(projectId);
    if (fallback == null || fallback.isEmpty) {
      // Issue #880's shape on the create side: the refusal carries the
      // tier's available names, so it needs the store; the unwired bridge
      // answers the pipeline family's named refusal instead (the list
      // would be unreadable there).
      if (store == null) {
        throw const OrbRefusalError(
          OrbRefusalError.imageUnavailable,
          'the bridge has no preset image pipeline wired — creating an '
          'orb needs the project\'s image default and the preset store',
        );
      }
      throw OrbImageRequiredError([
        for (final row in await store.list()) '${row['name']}',
      ]);
    }
    if (store == null) {
      throw const OrbRefusalError(
        OrbRefusalError.imageUnavailable,
        'the bridge has no preset image pipeline wired — the project\'s '
        'image default needs the preset store and the image builder',
      );
    }
    final descriptor = await store.require(fallback);
    return imageBuilder.ensurePresetImage(descriptor);
  }

  /// The `create` path's failure-window cleanup (issue #757, part 1):
  /// `docker rm -f orb-<id>`, every failure swallowed — a cleanup that
  /// throws would replace the original failure the caller is answering. A
  /// failed `docker create` leaves no container (the rm is then a no-op
  /// docker-side); a removal that fails degrades to nothing (the container
  /// stays for the list's own surfacing, and the adopting spawn repairs its
  /// record — issue #757, part 2).
  Future<void> _cleanupUnbooted(String id) async {
    try {
      await run(['rm', '-f', 'orb-$id']);
    } catch (_) {
      // Best-effort by construction (issue #757, part 1).
    }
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
    image: record.image,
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
    // Issue #881 (contract B of spec #846): the throwaway substrate is
    // resolve-only — the orphan's container is gone, so its image is
    // unreadable, and the mechanism base's tag rides when present;
    // nothing is built (the all-in-one build path is retired). Resolved
    // BEFORE the volumes go: the named refusal settles nothing — the
    // orphan waits for a human.
    final substrate = await _throwawayImage(null);
    _passwords.remove(id);
    for (final name in present) {
      await _runOrThrow(['volume', 'rm', name]);
    }
    // Same root-owned content as the guarded deletion (spec §2.7): the
    // throwaway clean runs on the resolved substrate.
    await _removeStateDir(id, substrate);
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

  /// The host endpoint's CLI overlay (`--server` url + `OPENCODE_PASSWORD`
  /// from the shared-service descriptor), or [OrbSessionsUnavailableError]
  /// when the descriptor cannot be read — the host import/export never
  /// falls back to the CLI's default (managed service) resolution
  /// (issue #792).
  Future<OpencodeDescriptorCredentials> _hostEndpointOrThrow() async {
    final provider = hostEndpoint;
    final credentials = provider == null ? null : await provider();
    if (credentials == null) {
      throw OrbSessionsUnavailableError(
        'the host endpoint is not available: the shared-service descriptor '
        'cannot be read on this bridge',
      );
    }
    return credentials;
  }

  /// The orb's service url: the descriptor's ephemeral url from the list,
  /// re-read from the container's port mapping when the list carried none
  /// (the start-path module's port read, ticket #702).
  Future<String> _orbUrl(String id, OrbRecord record) async {
    final url = record.url;
    if (url != null && url.isNotEmpty) return url;
    return 'http://127.0.0.1:${await startPath.hostPort(id, 'orb-$id')}';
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
    // Phase 1: export every session (top-level plus child/subagent), one
    // by one, into a temp file. The export is a full snapshot — a partial
    // turn becomes history, and the session is continuable from the host.
    // Staged in the system temp, never in the per-orb state dir (that dir
    // is bind-mounted into the container as /root/.local).
    final files = <String, File>{};
    final order = <String>[];
    try {
      final all = await service.listSessions();
      order.addAll([for (final session in all) session.id]);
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
            await moveCluster.exportStaged(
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
                OrbMoveCluster.exportDocumentId(extras[i]) ??
                '${session.id}-document-$i';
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
      // and the service list is newest-first — exactly backwards. The host
      // endpoint is explicit (`--server` + `OPENCODE_PASSWORD` from the
      // descriptor): the host service is a plain `serve` the bridge booted,
      // and the CLI's default resolution would try to start a managed
      // background service on the already-used port (issue #792).
      final ordered = OrbMoveCluster.parentsFirst(order, files);
      if (ordered.isNotEmpty) {
        final hostCredentials = await _hostEndpointOrThrow();
        for (final id in ordered) {
          await moveCluster.importStaged(
            cli,
            files[id]!,
            id,
            targetArgs: ['--directory', checkoutPath],
            server: hostCredentials.url,
            password: hostCredentials.password,
          );
        }
      }
      // Phase 3: delete from the orb only once every import has landed —
      // child-first, the reverse of the import order (issue #137): the
      // orb-side delete of a parent cascades to its children, so deleting
      // a parent mid-list could strand a not-yet-imported child with only
      // its temp file left. A session already gone (404 — a cascade from
      // an earlier run, a startup reconciliation) is the move's end state.
      for (final id in ordered.reversed) {
        await moveCluster.deleteMoved(
          service,
          id,
          'the session import succeeded but the deletion from the orb '
          'failed',
        );
      }
      // `docker stop` last — only after every session has moved to the
      // host.
      await _runOrThrow(['stop', 'orb-$id']);
      _passwords.remove(id);
      // The wake's gate (issue #97, spec §2.4), behind the marker seam.
      await markers.setStopped(id);
    } finally {
      for (final file in files.values) {
        if (file.existsSync()) await file.delete();
      }
      // The orb's service is closed here (issue #841): the stop builds one
      // per call and never keeps it — its pooled client would otherwise
      // leak a file descriptor per stop (and per failed stop).
      service.dispose();
    }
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
      } finally {
        // The per-orb service is closed here (issue #841): the reconcile
        // builds one per orb per startup and never keeps it.
        service.dispose();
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
  /// re-issue while running is a safe no-op. The wake never recreates the
  /// container: the orb keeps its own image — the `ocb.image` tag, the
  /// create-only pattern issue #853 established for `branch` (pinned by
  /// issue #876; only the update recreates, on that same provenance).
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
    // longer describes its idleness. The clocks live in the lifecycle-pass
    // cluster module (ticket #740).
    lifecyclePass.resetIdleClock(id);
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
    _passwords[id] = boot.password;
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
      image: record.image,
    );
  }

  /// The generic session move primitive (issue #97, spec §2.5): exports
  /// [session] from [source], imports it into [target] at [directory]
  /// (idempotent — a 409 is the session already there), and deletes it from
  /// [source] only after the import succeeded. Both directions (orb→host
  /// and host→orb) run through it; a host endpoint must carry the explicit
  /// `--server` + `OPENCODE_PASSWORD` overlay (issue #792) — the caller
  /// supplies it, never the CLI's default resolution. The target service must be running —
  /// the caller guarantees it (a wake or a create). The machinery (the
  /// staged export/import/delete and the temp file) lives in the move
  /// cluster module (ticket #739); the service keeps the CLI availability
  /// check.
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
    await moveCluster.moveSession(
      cli: cli,
      session: session,
      source: source,
      target: target,
      directory: directory,
    );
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
    // The host export is explicit (`--server` + `OPENCODE_PASSWORD` from
    // the descriptor): the host service is a plain `serve` the bridge
    // booted, and the CLI's default resolution would try to start a
    // managed background service on the already-used port (issue #792).
    final hostCredentials = await _hostEndpointOrThrow();
    // The target's service is closed after the move (issue #841): the move
    // builds one per call and never keeps it (the host service is shared —
    // never disposed here).
    final target = _orbService(url, password);
    try {
      await moveSession(
        session: session,
        source: OpencodeEndpoint(
          service: host,
          server: hostCredentials.url,
          password: hostCredentials.password,
        ),
        target: OpencodeEndpoint(
          service: target,
          server: url,
          password: password,
        ),
        directory: '/workspace',
      );
    } finally {
      target.dispose();
    }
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
    try {
      final model = await _defaultModel(service);
      final session = await service.createSessionInDirectory(
        '/workspace',
        model: model,
      );
      // The session id is captured before the post-creation reads (issue
      // #798): a failure there must never lose the created session — each read
      // is retried once, then falls back to empty, so the row still returns
      // with the session's id.
      await _applyDefaultModel(service, session.id, model);
      final names = await _readBestEffort<Map<String, String>>(
        service.projectNames,
        const {},
      );
      final active = await _readBestEffort<Set<String>>(
        service.activeSessionIds,
        const {},
      );
      // The row's flags are composed through the one home-list row composer
      // (W7b, issue #289): the orb's create no longer hand-builds its own
      // `Session`. The `orb` fact is stamped here because the raw orb service's
      // session carries no orb attribution (the composite stamps it in the
      // list, but a create bypasses the composite).
      return SessionRowComposer.composerFor(service)
          .row(session, names, active, orb: id);
    } finally {
      // The orb's service is closed here (issue #841): the create builds one
      // per call and never keeps it — one leaked client per spawn's session
      // create, on the spawn path's own fd budget.
      service.dispose();
    }
  }

  /// Best-effort read with one retry: a transient failure is retried once,
  /// then [fallback] answers — the read never loses the caller (issue #798).
  Future<T> _readBestEffort<T>(Future<T> Function() read, T fallback) async {
    try {
      return await read();
    } catch (_) {
      try {
        return await read();
      } catch (_) {
        return fallback;
      }
    }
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
    // cleaner may need a throwaway container (below). Issue #881
    // (contract B of spec #846): the substrate is resolve-only — the
    // orb's own image when readable, the mechanism base's tag when
    // present, never a build — and resolved BEFORE the removal, so the
    // named refusal settles nothing (the orb waits for a human).
    final substrate = await _throwawayImage(await _containerImage(id));
    await _runOrThrow(['rm', '-f', 'orb-$id']);
    _passwords.remove(id);
    // The state dir before the volumes: if its container-side clean fails,
    // the volumes still mark the orb and a retry re-enters through the
    // orphan cleanup — nothing left dangling.
    await _removeStateDir(id, substrate);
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

  /// The throwaway-container substrate for the state-dir clean (issues
  /// #96/#98, retargeted by #881 — contract B of spec #846): resolve-only,
  /// never a build. [own] — the orb's own image reference (`Config.Image`,
  /// readable while its container exists) — when present, otherwise the
  /// mechanism base's tag ([OrbImageBuilder.expectedTag]) when the image
  /// is present on the host ([OrbImageBuilder.imageExists]). The
  /// all-in-one build path is retired: when neither resolves, the named
  /// [OrbRefusalError.throwawayImageMissing] refusal — the retirement
  /// builds no fallback image and silently re-images nothing, so the
  /// clean waits for a human (the caller resolves the substrate before
  /// its destructive steps: the refusal settles nothing).
  Future<String> _throwawayImage(String? own) async {
    if (own != null && own.isNotEmpty) return own;
    final tag = imageBuilder.expectedTag;
    if (await imageBuilder.imageExists(tag)) return tag;
    throw const OrbRefusalError(
      OrbRefusalError.throwawayImageMissing,
      'no image is present on the host for the throwaway clean — the '
      'orb\'s own image is unreadable and the mechanism base image is '
      'missing; the retired all-in-one path builds nothing',
    );
  }

  /// Removes the orb's state dir. The dir itself is bridge-owned, but the
  /// container writes through its `/root/.local` bind mount **as root**:
  /// root-owned files the host user cannot unlink (the boot's config, the
  /// opencode data). When the host-side recursive delete hits them, a
  /// throwaway container over the same mount deletes the contents as root,
  /// and the host removes the now-empty dir. [image] is the throwaway's
  /// substrate — the caller resolves it resolve-only ([_throwawayImage],
  /// issue #881: never a build).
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

  /// The per-orb image update (issue #98, spec §2.8; issues #876/#877,
  /// spec #846 §2.8 amendment + reconciliation): the container is
  /// recreated on the orb's **own** image provenance — the `ocb.image`
  /// label the create recorded (issues #853/#856), read while the
  /// container still exists — over the same workspace and data volumes
  /// (the code lives in the volume and is preserved, the container is
  /// disposable); the label rides forward onto the recreated container, so
  /// the provenance survives the update. A **labeled** orb never consults
  /// the project's image default (it is a creation-only fact, issue
  /// #856). A **legacy** orb (no `ocb.image` label — kept on the retired
  /// all-in-one image) migrates onto the project's configured image
  /// default when one is set (issue #877, decision 6): the default's
  /// preset image is ensured through the two-tier chain (build-if-missing)
  /// and the recreate stamps the `ocb.image` label — the orb is no longer
  /// legacy; with no default configured it recreates on the container's
  /// OWN image (issue #881, contract B — the retired all-in-one image is
  /// never rebuilt, never replaced; the recreate stays legacy). The
  /// in-container rw layer (config, auth) is re-injected wake-style, and
  /// the `ocb.stopped` marker is untouched: a stopped orb is recreated
  /// (not started) and stays stopped. A running orb is only updatable
  /// while it is not busy — no active session and no pending permission
  /// (the update is never forced, and never automatic on wake) — and
  /// comes back running, with a fresh boot and a fresh ephemeral port.
  /// [OrbNotFoundError] for an unknown id; the named refusals are
  /// [OrbRefusalError.notUpdatable] (a state that is neither running nor
  /// stopped — `preparing`, `broken:*` — or a missing state dir),
  /// [OrbRefusalError.updateBusy], [OrbRefusalError.orbImageUnreadable] (a
  /// legacy orb with no image default whose own image reference cannot be
  /// read — issue #881), and — a legacy orb with a default but no preset
  /// store wired — [OrbRefusalError.imageUnavailable] (issue #877); a
  /// default naming a deleted preset propagates the family's
  /// named `OrbPresetNotFoundError`. A **labeled** orb whose own
  /// referenced preset was deleted (#864) refuses with the family's named
  /// `OrbPresetNotFoundError` before anything is touched (issue #878):
  /// the descriptor is gone — there is nothing to update onto — and the
  /// orb keeps its image, running or stopped, until the human acts.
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
      try {
        if (await _hasBusySessions(service)) {
          throw const OrbRefusalError(
            OrbRefusalError.updateBusy,
            'the orb has a busy session (active or awaiting a permission) — '
            'finish it or stop the orb before the update',
          );
        }
      } finally {
        // The busy-check's service is closed here (issue #841): the update
        // builds one per call and never keeps it.
        service.dispose();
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
    // Issue #877 (spec #846 §2.8 reconciliation, decision 6): the
    // recreate follows the orb's OWN image provenance — the `ocb.image`
    // label the create recorded (issues #853/#856), read here while the
    // container still exists — for a LABELED orb, never the project's
    // image default (the spawn fallback of #856 is a creation-only fact).
    // A LEGACY orb (no label — kept on the retired all-in-one image)
    // migrates onto the project's configured image default when one is
    // set: the default's preset image is ensured through the two-tier
    // chain (base, then preset — build-if-missing), and the recreate
    // stamps the `ocb.image` label (the orb is no longer legacy). With no
    // default configured the legacy update recreates on the container's
    // own image (issue #881, contract B — the retired all-in-one path
    // builds nothing), the recreate staying legacy (no label).
    // Issue #878 (spec #846 §2.8): a LABELED orb's own preset is resolved
    // against the tier first — deleted (#864), it is the family's named
    // `OrbPresetNotFoundError`, and the refusal settles nothing: the orb
    // keeps its image, running or stopped, untouched.
    final ownImage = await _orbImage(container);
    final (newTag, stampedImage) = ownImage == null
        ? await _legacyMigrationImage(record.project, id)
        : await _ownProvenanceImage(ownImage);
    // The recreate mints a fresh container — and a fresh log (a fresh
    // password on its next start): the cached password dies with the
    // container it was read from (issue #812). A stopped orb's recreate
    // never boots, so nothing re-seeds there — the drop is the cache's
    // whole lifecycle on that path.
    _passwords.remove(id);
    if (running) {
      await _runOrThrow(['stop', container]);
    }
    await _runOrThrow(['rm', container]);
    // The recreate: the start-path module's one argv builder (ticket #702),
    // the update variant carrying the old container's `ORB_*` env forward
    // (the repo and the commit identity it committed under are kept, spec
    // §3.1) — `ocb.base` rides as the label only (the env came forward with
    // the container env). Issues #876/#877/#881: the recreate stamps the
    // image tag it lands on — the orb's own `ocb.image` label rides
    // forward (a labeled orb), or the migration's preset tag (a legacy
    // orb with a default: the orb is no longer legacy); a legacy orb with
    // no default writes no label — the recreate stays legacy, landing on
    // the container's own image (issue #881: the retired all-in-one path
    // builds nothing).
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
      image: stampedImage,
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
    _passwords[id] = boot.password;
    return OrbRecord(
      id: id,
      name: record.name,
      project: record.project,
      branch: record.branch,
      state: OrbState.runningWire,
      created: record.created,
      url: boot.url,
      base: record.base,
      image: record.image,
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

  /// The orb's own image tag — the `ocb.image` label the create recorded
  /// (issue #853's `image` parameter, #856's default fallback), read while
  /// the container still exists: the update recreates on THIS tag, never
  /// on anything the project carries (spec #846 §2.8 amendment, issue
  /// #876). `null` for a legacy orb — no label, kept on the retired
  /// all-in-one image.
  Future<String?> _orbImage(String container) async {
    final result = await run([
      'inspect',
      '--format',
      '{{json .Config.Labels}}',
      container,
    ]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    final decoded = jsonDecode(result.stdout);
    if (decoded is! Map<String, Object?>) return null;
    final image = decoded['ocb.image'];
    return image is String && image.isNotEmpty ? image : null;
  }

  /// The recreate tag for a LEGACY orb's update (issue #877, spec #846
  /// §2.8 reconciliation, decision 6; issue #881 contract B): the
  /// project's image default (GLOSSARY: Image default, [imageDefaults])
  /// resolves to the preset's image when the project carries one — the
  /// descriptor resolved ([OrbPresetStore.require]; a default naming a
  /// deleted preset is the family's named `preset_not_found`, never a
  /// silent fallback), the image ensured through the two-tier chain
  /// ([OrbImageBuilder.ensurePresetImage]: the base first, then the
  /// preset — build-if-missing), and the tag stamped onto the recreate
  /// (the `ocb.image` label — the orb is no longer legacy). With no
  /// default configured, the recreate lands on the container's OWN image
  /// (issue #881: the retired all-in-one image is never rebuilt, never
  /// replaced — spec story 29, the recreate stays legacy, no stamp); an
  /// unreadable image reference is the named
  /// [OrbRefusalError.orbImageUnreadable] refusal, which settles nothing
  /// (the orb keeps its image until the fact reads again).
  ///
  /// Returns the recreate tag and the image to stamp (`null` — no
  /// stamp). A default configured with no preset store wired is the
  /// named `image_unavailable` refusal (the spawn's pattern, issue
  /// #853).
  Future<(String, String?)> _legacyMigrationImage(
    String projectId,
    String id,
  ) async {
    final fallback = imageDefaults?.get(projectId);
    if (fallback == null || fallback.isEmpty) {
      // No default configured (issue #881, contract B): the recreate
      // lands on the container's own image — the retired all-in-one
      // image is never rebuilt (the build path is retired) and never
      // replaced (spec story 29: the recreate stays legacy).
      final own = await _containerImage(id);
      if (own == null) {
        throw const OrbRefusalError(
          OrbRefusalError.orbImageUnreadable,
          'the orb\'s own image cannot be read — a legacy update with no '
          'image default recreates on the container\'s own image, and '
          'the image reference is unreadable',
        );
      }
      return (own, null);
    }
    final store = presets;
    if (store == null) {
      throw const OrbRefusalError(
        OrbRefusalError.imageUnavailable,
        'the bridge has no preset image pipeline wired — a legacy orb '
        "migrating onto the project's image default needs the preset "
        'store',
      );
    }
    final descriptor = await store.require(fallback);
    final tag = await imageBuilder.ensurePresetImage(descriptor);
    return (tag, tag);
  }

  /// The recreate tag and stamp for a LABELED orb's update (issue #878,
  /// spec #846 §2.8): the orb's own tag, as-is (issue #876 — its recorded
  /// provenance is the only image the update follows) — but when the tag
  /// names a preset ([OrbBuildContext.presetSlugOf]), the descriptor is
  /// resolved against the tier first ([OrbPresetStore.require]): deleted
  /// (#864) or otherwise gone, it is the family's named
  /// [OrbPresetNotFoundError] — there is nothing to update onto, and the
  /// refusal settles nothing: the orb keeps its image, running or stopped,
  /// untouched (spec #846: built orbs keep their image until the human
  /// acts). A tag naming no preset — the reserved base vocabulary (#849)
  /// or a shape outside the scheme — carries nothing to resolve: the
  /// recorded tag stands as-is. With no preset store wired the tier cannot
  /// be consulted either — the composition root always wires it; an
  /// unwired consumer keeps the recorded tag's behavior (issue #876).
  Future<(String, String)> _ownProvenanceImage(String tag) async {
    final store = presets;
    if (store != null) {
      final slug = OrbBuildContext.presetSlugOf(tag);
      if (slug != null) await store.require(slug);
    }
    return (tag, tag);
  }

  // ------------------------------------------------------------------------
  // The automated lifecycle pass (issue #101, spec §2.10): the pass itself
  // lives in the lifecycle-pass cluster module (spec #732 candidate 6,
  // ticket #740) — the 60-min idle auto-stop through the shared stop path,
  // the 24-h stopped-TTL auto-delete with the guard re-evaluated every pass
  // (never forced), the merged-PR bypass of the TTL, the "cleanup pending"
  // surfacing of guard-blocked candidates, and the mid-run gh re-stage on
  // `push-failed` (issue #167, spec §4). The service keeps what the pass
  // drives — the orb list, the shared stop, the unforced delete — and the
  // thin read adapters the seams ride on (the busy read, the PR-state read,
  // the container's last exit).

  /// The idle threshold before the pass auto-stops an orb (spec §2.10.1):
  /// no busy session for this long. A fixed constant, no knob (a future
  /// knob = config field + UI, zero logic change, §2.10.5). Owned by the
  /// lifecycle-pass cluster module (ticket #740); re-exposed here so the
  /// domain's existing surface keeps resolving it.
  static const Duration idleStopAfter = OrbLifecyclePassCluster.idleStopAfter;

  /// How long an orb stays stopped before it becomes an auto-delete
  /// candidate (spec §2.10.2), clocked from the container's last exit. A
  /// merged PR bypasses it (§2.10.3). A fixed constant, no knob. Owned by
  /// the lifecycle-pass cluster module (ticket #740); re-exposed here so
  /// the domain's existing surface keeps resolving it.
  static const Duration stoppedAutoDeleteAfter =
      OrbLifecyclePassCluster.stoppedAutoDeleteAfter;

  /// The pass's pace (spec §2.10): ~1 minute over all orbs. Owned by the
  /// lifecycle-pass cluster module (ticket #740); re-exposed here so the
  /// domain's existing surface keeps resolving it.
  static const Duration lifecyclePassInterval =
      OrbLifecyclePassCluster.lifecyclePassInterval;

  /// The mid-run gh re-stage's backoff (issue #167, spec §4): while the
  /// `push-failed` marker persists for one generation, the re-stage +
  /// in-container re-probe runs at most once per this window — a
  /// permanently broken host token must not hammer a `docker exec` probe
  /// every pass. A fixed constant, no knob. A fresh marker generation
  /// re-attempts promptly (the gate is per generation, not a global pace).
  /// Owned by the lifecycle-pass cluster module (ticket #740); re-exposed
  /// here so the domain's existing surface keeps resolving it.
  static const Duration ghRestageBackoff =
      OrbLifecyclePassCluster.ghRestageBackoff;

  /// Starts the periodic lifecycle pass (spec §2.10): [interval] overrides
  /// the ~1-min pace (tests). A re-issue replaces the running pass —
  /// delegated to the lifecycle-pass cluster module (ticket #740).
  void startLifecyclePass({Duration? interval}) =>
      lifecyclePass.start(interval: interval);

  /// Stops the periodic pass (the bridge's shutdown); the pass can still be
  /// driven manually through [runLifecyclePass] — delegated to the
  /// lifecycle-pass cluster module (ticket #740).
  void stopLifecyclePass() => lifecyclePass.stopPeriodic();

  /// Whether the periodic pass is armed (tests) — delegated to the
  /// lifecycle-pass cluster module (ticket #740).
  bool get lifecyclePassRunning => lifecyclePass.periodicRunning;

  /// One lifecycle pass over all orbs (spec §2.10) — delegated to the
  /// lifecycle-pass cluster module (ticket #740). [now] is the wall clock
  /// the idle and TTL comparisons run against (tests inject a scripted one;
  /// production uses `DateTime.now()`).
  Future<void> runLifecyclePass({DateTime? now}) => lifecyclePass.run(now: now);

  /// The pass's unforced-delete seam (spec §2.10.2): the shared [delete]
  /// without force — `null` when the orb is deleted, the guard's badge
  /// reason when the deletion guard refuses ([_autoCleanupReason] reads the
  /// guard). The automated path never forces (§2.10.2).
  Future<String?> _deleteAutoCandidate(String id) async {
    try {
      await delete(id);
      return null;
    } on OrbDeletionRefusedError catch (e) {
      return _autoCleanupReason(e.guard);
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
      final service = _orbService(upstream.url, upstream.password);
      try {
        return await _hasBusySessions(service);
      } finally {
        // The busy read's service is closed here (issue #841): the
        // lifecycle pass builds one per orb per pass and never keeps it —
        // the pass's own fd budget.
        service.dispose();
      }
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
  /// export file's path. The machinery lives in the move cluster module
  /// (ticket #739); the service keeps the record + checkout resolution.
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
    return moveCluster.exportWorkspace(record, checkout);
  }

  /// Whether the labeled volume `orb-<id>-workspace` exists (the filter is
  /// the id's prefix — the data volume may share it). The one implementation
  /// is the move cluster's helper (ticket #739); the delete cluster shares
  /// it through this delegating method.
  Future<bool> _workspaceVolumePresent(String id) =>
      OrbMoveCluster.workspaceVolumePresent(run, id);

  /// The image reference the orb's own container was created from (its
  /// `Config.Image`) — what a throwaway container (the guard's git, the
  /// export's tar) runs on; `null` when the container does not exist or the
  /// image cannot be read. The one implementation is the move cluster's
  /// helper (ticket #739), shared through this delegating method.
  Future<String?> _containerImage(String id) =>
      OrbMoveCluster.containerImage(run, id);

  /// The export file name (issue #98, spec §3.4):
  /// `<sanitized name>-<id>-<YYYYMMDD-HHMMSS>UTC.tar.gz` — deterministic
  /// for a given (name, id, instant), pure (the lifecycle's tests pin the
  /// format). [now] is converted to UTC. Owned by the move cluster module
  /// (ticket #739); re-exposed here so the domain's existing surface keeps
  /// resolving it.
  static String exportFileName(String name, String id, DateTime now) =>
      OrbMoveCluster.exportFileName(name, id, now);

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
  /// The read is cached per orb for the life of the container (issue
  /// #812): the password is stable until the next start, so the reconcile
  /// path's per-orb password read (LiveOrbUpstreams, the session
  /// creation) hits the cache instead of re-running `docker logs` every
  /// pass. Every start reseeds ([create], [wake], a running [update]) and
  /// every container removal drops the entry ([stop], [delete],
  /// [deleteOrphan], an [update]'s recreate) — the cache never outlives
  /// the container that minted the value. A `null` read (the log is
  /// unreadable — still booting, or docker down) is never cached: an
  /// unroutable orb stays retryable. Delegates to the start-path module
  /// (ticket #702), which owns the log read and the password parse.
  @override
  Future<String?> lastPassword(String id) async {
    final cached = _passwords[id];
    if (cached != null) return cached;
    final password = await startPath.lastPassword(id);
    if (password != null) _passwords[id] = password;
    return password;
  }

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
    image: record.image,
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
