// The orb domain's container start path module (spec #698 candidate 2,
// ticket #702): the `docker create` start path built in three places — the
// create, the wake, and the update — extracted from the orb god module
// (`orb_service.dart`) into its own module of the orb domain. The god module
// keeps the lifecycle orchestration (the up-front refusals, the image ensure,
// the labeled volumes, the state dir, the id mint, the markers, the records);
// this module owns the start path itself, with one owner for the pieces that
// used to be near-identical copies:
//
//   - [OrbContainerStart.createArgv] — the single `docker create` argv
//     builder (the create variant bakes the repo/identity/branch env; the
//     update variant carries the old container's `ORB_*` env forward);
//   - [OrbContainerStart.reinject] — the wake-style re-injection order
//     (the checkout's `.env*`, the staged opencode config, the auth, the gh
//     credentials), in one locality;
//   - [OrbContainerStart.boot] — `docker start`, the follow stream, the boot
//     wait (descriptor read back and verified), the in-container gh proof,
//     and the post-boot credential sync.
//
// The boot-log parsers (`lastServerPassword*`, `countServerPasswords`,
// `noShellReason`) and the host-mount path join (`hostMountPath`) live here
// too — they are the start path's own facts; `orb_service.dart` re-exports
// the module so the domain's existing surface (and its tests) keep resolving
// them unchanged. The marker readers and the fleet badge still reach the
// start path across the seam: the markers stay the service's, and the gh
// staging module ([OrbGhCredentialStaging], ticket #701) is injected — the
// re-injection stages through it and the boot proves through it.
//
// No new seam: the module runs on the seams the service already owns — the
// docker runner/spawner ([DockerRunner]/[DockerSpawner], injected), the
// event publisher ([EventPublisher], injected), the gh staging module
// (injected), the checkout resolver and the host-credential reader
// (injected), and the raw container status read ([OrbContainerStart
// .containerState] — the service's one implementation, issue #496). The test
// surface scripts each.

import 'dart:convert';
import 'dart:io';

import '../../core/host/host_path_join.dart';
import '../core/opencode/descriptor_url.dart';
import '../docker/docker_repository_contract.dart';
import '../events/bridge_event.dart';
import '../events/event_publisher.dart';
import 'orb_gh_credential_staging.dart';
import 'orb_move_contract.dart';

/// Joins the host user's home with a sub-path for the docker CLI's mount
/// source (issue #547): the host-side mounts resolve through the
/// host-platform adapter's home, and the joined path is handed to the
/// docker CLI **verbatim in the host's own path shape** — a Windows home
/// (`C:\Users\…`, the adapter's `homeDirectory` on Windows) joins with
/// backslashes (Docker Desktop translates them; the docker CLI invocation
/// itself is unchanged), a POSIX home joins with `/` as today. The
/// container side of every mount is a Linux path and never changes.
String hostMountPath(String home, String subPath) {
  final windows = _isWindowsPath(home);
  final separator = windows ? r'\' : '/';
  // The sub-path's own separators normalize to the host's shape (the
  // caller may pass either form: `.config/gh` is the Linux-shaped spelling
  // of the same path).
  final normalized = subPath
      .replaceAll('/', separator)
      .replaceAll(r'\', separator);
  final trimmed = normalized.startsWith(separator)
      ? normalized.substring(1)
      : normalized;
  return '$home$separator$trimmed';
}

/// Whether [path] is a Windows-shaped path (a drive-letter root, the
/// adapter's `homeDirectory` on Windows — `C:\Users\…`): the mount-shape
/// decision of [hostMountPath], read off the path itself so the service
/// needs no platform flag (the fake-driven tests drive the Windows shape
/// on Linux, the spec's "developing on Linux is a first-class constraint").
bool _isWindowsPath(String path) => RegExp(r'^[A-Za-z]:[\\\/]').hasMatch(path);

/// One host provider credential for the post-boot credential sync (issue
/// #138, spec §6.7): the integration the orb's opencode stores its key
/// under, and the credential value as the host service's `GET
/// /api/credential` reports it (an opencode `Credential.Value` JSON object,
/// e.g. `{"type":"key","key":"…"}`). The secret crosses only from the
/// bridge to the orb's own server — never through the bridge's API surface
/// (ADR-0001).
class OrbCredential {
  const OrbCredential({
    required this.integrationId,
    required this.value,
    this.label,
  });

  /// The integration id (the credential's provider key).
  final String integrationId;

  /// The stored credential value, verbatim from the host service.
  final Map<String, Object?> value;

  /// The display label, when the host carries one.
  final String? label;
}

/// The container start path (spec #698 candidate 2, ticket #702): the module
/// the god service delegates its create/wake/update start sequence to. One
/// owner for the `docker create` argv ([OrbContainerStart.createArgv]), the
/// re-injection order ([OrbContainerStart.reinject]), and the boot
/// ([OrbContainerStart.boot]). Constructed from the service's own seams (the
/// composition root wires nothing new); tests may fake the module itself or
/// script its seams directly.
class OrbContainerStart {
  OrbContainerStart({
    required this.run,
    required this.spawn,
    required this.home,
    required this.stateRoot,
    required this.bridgePort,
    required this.hostIp,
    required this.containerState,
    required this.ghStaging,
    this.emit,
    this.checkoutFor,
    this.hostCredentials,
    this.bootTimeout = const Duration(minutes: 10),
    this.pollInterval = const Duration(milliseconds: 500),
  });

  /// The in-container port opencode serves on (spec §2.9): the single
  /// constant shared by the entrypoint and the `-p` mapping. The host port
  /// is ephemeral (`-p 127.0.0.1:0:<port>`); only this one is fixed. The
  /// god module re-exposes it as `OrbService.inContainerPort`.
  static const int inContainerPort = 4096;

  /// The max container-log lines kept as the boot-failure tail.
  static const int maxTailLines = 20;

  /// The docker CLI runner (the short commands).
  final DockerRunner run;

  /// The docker CLI spawner (`docker logs --follow`, the boot stream).
  final DockerSpawner spawn;

  /// The host user's home (the mounted auth dirs, the opencode config/auth,
  /// the state root's sibling paths).
  final String home;

  /// The orb state dirs' root (`<stateRoot>/<id>/` per orb, spec §2.7).
  final Directory stateRoot;

  /// The bridge's host port: the `bridgeUrl` written into the container-
  /// local config (`http://host.docker.internal:<port>`, spec §6.2/§8.5).
  final int bridgePort;

  /// The host's docker-bridge address for `--add-host=host.docker.internal`
  /// (spec §8.5); the service wires its `hostIp` seam or the default
  /// `docker0` probe.
  final Future<String> Function() hostIp;

  /// The raw container status read (`docker inspect State.Status`, `null`
  /// for a missing container): the service's one implementation (issue
  /// #496, [OrbTaskContract.containerState]) — the boot wait's state probe
  /// rides it instead of re-implementing the inspect.
  final Future<String?> Function(String id) containerState;

  /// The gh-credential staging module (ticket #701): the re-injection stages
  /// the host token through it, and the boot proves the staged config with
  /// its in-container check (issues #120/#145).
  final OrbGhCredentialStaging ghStaging;

  /// Where the boot-log events go (the event hub's `emit`); `null` when
  /// this machine has no event hub, in which case the boot output is only
  /// drained.
  final EventPublisher? emit;

  /// Resolves a project id to its host checkout (the re-injection's `.env*`
  /// source, issue #97). `null` when the bridge cannot resolve projects —
  /// the re-injection then skips the `.env*` (a missing checkout is
  /// non-fatal; the orb keeps the env files of its last start).
  final Future<String?> Function(String projectId)? checkoutFor;

  /// Reads the host's provider credentials for the post-boot credential sync
  /// (issue #138, spec §6.7). `null` reads the shared-service descriptor.
  final Future<List<OrbCredential>> Function()? hostCredentials;

  /// How long the boot wait runs before it fails the start.
  final Duration bootTimeout;

  /// The boot wait's poll pace.
  final Duration pollInterval;

  // ----------------------------------------------------------------------
  // The docker create argv — the one builder (ticket #702).

  /// The `docker create` argv (spec §2.3 step 5): the orb is fully
  /// described before any file moves into it. The one builder both the
  /// create and the update flows invoke (the near-identical copies this
  /// ticket collapses):
  ///
  /// - the **create variant** passes [repoUrl] + [gitIdentity] (the env the
  ///   entrypoint's first-start clone and commit need) and [base] (the
  ///   seed branch, issue #100 — an `ORB_BASE_BRANCH` env and an `ocb.base`
  ///   label); [image] (issue #853, spec #846) is the resolved image tag,
  ///   recorded as the `ocb.image` label when given — since #881 every
  ///   create names one (the resolved preset tag), so every orb is born
  ///   labeled (no new legacy orb);
  /// - the **update variant** (issue #98, spec §2.8) passes no repo env —
  ///   the recreated container carries the old one's `ORB_*` entries
  ///   forward through [env] (the repo and the commit identity it committed
  ///   under are kept, spec §3.1) — and [base] rides as the label only
  ///   (the env came forward with [env]); the orb's own [image] rides
  ///   forward as the `ocb.image` label when it has one (issue #876 — the
  ///   provenance survives the recreate; a legacy orb passes nothing, and
  ///   the default path writes no label, the `ocb.base` pattern);
  ///
  /// The mounts (ssh, gh config read-only; the labeled workspace/data
  /// volumes; the state dir at `/root/.local`), the ephemeral `-p` mapping,
  /// the `--add-host` entry, and the `ocb.*` labels are the same in both
  /// variants. Pure: the caller resolves the host address and runs it.
  static List<String> createArgv({
    required String id,
    required String container,
    required String tag,
    required String name,
    required String project,
    required String branch,
    required String created,
    required String host,
    required String home,
    required String stateDirPath,
    required int inContainerPort,
    String? repoUrl,
    (String, String)? gitIdentity,
    String? base,
    String? image,
    List<String> env = const [],
  }) => [
    'create',
    '--name',
    container,
    '-p',
    '127.0.0.1:0:$inContainerPort',
    '--add-host',
    'host.docker.internal:$host',
    '-v',
    '${hostMountPath(home, '.ssh')}:/root/.ssh:ro',
    '-v',
    '${hostMountPath(home, '.config/gh')}:/root/.config/gh:ro',
    '-v',
    'orb-$id-workspace:/workspace',
    '-v',
    'orb-$id-data:/var/lib/orb-data',
    '-v',
    '$stateDirPath:/root/.local',
    '-e',
    'ORB_ID=$id',
    if (repoUrl != null) ...[
      '-e',
      'ORB_REPO_URL=$repoUrl',
      '-e',
      'ORB_GIT_NAME=${gitIdentity!.$1}',
      '-e',
      'ORB_GIT_EMAIL=${gitIdentity.$2}',
      '-e',
      'ORB_BRANCH=$branch',
      if (base != null) ...['-e', 'ORB_BASE_BRANCH=$base'],
    ],
    for (final entry in env) ...['-e', entry],
    '-l',
    'ocb.orb=true',
    '-l',
    'ocb.id=$id',
    '-l',
    'ocb.name=$name',
    '-l',
    'ocb.project=$project',
    '-l',
    'ocb.branch=$branch',
    if (base != null) ...['-l', 'ocb.base=$base'],
    // Issues #853/#881: the orb's image tag — every create names one (the
    // resolved preset tag), so every orb is born labeled; the legacy
    // update's recreate passes nothing and writes no label.
    if (image != null) ...['-l', 'ocb.image=$image'],
    '-l',
    'ocb.created=$created',
    tag,
  ];

  /// Runs the `docker create` (spec §2.3 step 5) through [createArgv]: the
  /// host address is resolved through the injected [hostIp] seam, and a
  /// non-zero exit fails with [DockerUnavailableError].
  Future<void> createContainer({
    required String id,
    required String container,
    required String tag,
    required String name,
    required String project,
    required String branch,
    required String created,
    required String stateDirPath,
    String? repoUrl,
    (String, String)? gitIdentity,
    String? base,
    String? image,
    List<String> env = const [],
  }) async {
    final host = await hostIp();
    await _runOrThrow(
      createArgv(
        id: id,
        container: container,
        tag: tag,
        name: name,
        project: project,
        branch: branch,
        created: created,
        host: host,
        home: home,
        stateDirPath: stateDirPath,
        inContainerPort: inContainerPort,
        repoUrl: repoUrl,
        gitIdentity: gitIdentity,
        base: base,
        image: image,
        env: env,
      ),
    );
  }

  // ----------------------------------------------------------------------
  // The re-injection order (create/wake/update, host-authoritative §6).

  /// The wake-style re-injection (host-authoritative, spec §6.1/§6.2/§4):
  /// the host checkout's `.env*` files, the staged opencode config, the
  /// auth, and the gh credentials — in this order, the one locality the
  /// create, the wake, and the update all share.
  ///
  /// The `.env*` source: [checkout] is the direct source (the create flow's
  /// own checkout); when it is `null`, [project] resolves through the
  /// [checkoutFor] seam (the wake and the update flows). A missing or
  /// unresolvable checkout is non-fatal — the orb keeps the env files of
  /// its last start. The config staging reads the host's
  /// `$home/.config/opencode` (the bridge URL injected, the loopback URLs
  /// rewritten — #117), and copies land in the created, not-started
  /// container with `docker cp` (no `docker exec`). The gh credentials
  /// re-stage through the staging module (issue #120: the token may have
  /// rotated since the last start).
  Future<void> reinject({
    required String id,
    required String container,
    String? checkout,
    String? project,
  }) async {
    // The host checkout's `.env*` (host-authoritative, §6.1): always before
    // the start, so the first-start clone runs over the injected files (the
    // create) and the wake/update re-apply them.
    final source =
        checkout ?? (project == null ? null : await checkoutFor?.call(project));
    if (source != null && source.isNotEmpty) {
      for (final file in _envFiles(source)) {
        await _runOrThrow([
          'cp',
          file.path,
          '$container:/workspace/${hostPathBasename(file.path)}',
        ]);
      }
    }
    // The host's opencode config+auth (host-authoritative, §6.2): staged on
    // the host (the container is created, not started — no `docker exec`),
    // the bridge URL injected, then copied in.
    final staged = await _stageConfig(id);
    await _copyStagedConfig(container, staged);
    await _copyAuth(container);
    // The container-local gh credentials (issue #120): the host's gh token
    // read bridge-side (the bridge reaches the keyring the read-only mount
    // cannot), staged on the state dir mount the entrypoint points gh at
    // (the staging module, ticket #701). The boot then proves them
    // in-container (issue #145).
    await ghStaging.stage(id);
  }

  // ----------------------------------------------------------------------
  // The boot: docker start, the follow stream, the wait, the proofs.

  /// The boot (spec §2.3 step 6/§7.1): `docker start`, the follow stream
  /// (the live `orb.boot` events + the failure tail), the poll loop that
  /// reads back and verifies the descriptor (the ephemeral port, the fresh
  /// `server password`, the `GET /api/session` with the Basic auth), then
  /// the in-container gh proof (issue #145 — never fails the boot) and the
  /// post-boot credential sync (issue #138). Returns the verified
  /// `(url, password)`.
  ///
  /// [skipStalePasswords] (the wake, spec §7.1): the container log keeps
  /// the `server password` lines of every previous boot — count them before
  /// the start so the wait verifies only against the password this start
  /// mints (a first poll racing the new line would otherwise pin the stale
  /// one and fail verification for the whole boot timeout). The create and
  /// the update run on a fresh container (a fresh log): `false`.
  Future<({String url, String password})> boot(
    String id, {
    required String container,
    bool skipStalePasswords = false,
  }) async {
    var skipPasswords = 0;
    if (skipStalePasswords) {
      skipPasswords = countServerPasswords(await fullLog(container));
    }
    await _runOrThrow(['start', container]);
    // The boot wait: the follow stream (live events + the failure tail) and
    // the poll loop that reads back and verifies the descriptor (§7.1).
    final logProcess = await spawn(['logs', '--follow', container]);
    final tail = <String>[];
    _streamBootLines(id, logProcess, tail);
    try {
      final (url, password) = await _waitForBoot(
        id,
        container,
        tail,
        skipPasswords: skipPasswords,
      );
      // ... and the in-container gh check (issue #145, spec §4): a staged
      // file is not proof, the running orb's own gh is. It never fails the
      // boot — the orb is a working workspace — but a refusal leaves the
      // `gh-auth-failed` cause for the list and the boot report (the 401s
      // are then named at boot, not discovered mid-task).
      await ghStaging.verify(id, container);
      await _syncHostCredentials(id, url, password);
      return (url: url, password: password);
    } finally {
      await logProcess.kill();
    }
  }

  /// The full container log (`docker logs <container>`; throws
  /// [DockerUnavailableError] when the daemon cannot be read). The god
  /// module's list composition and the service's `lastPassword` read
  /// through it — the one implementation of the log read.
  Future<String> fullLog(String container) async {
    final result = await run(['logs', container]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    return result.stdout;
  }

  /// The current `server password` of orb [id]: the last `server password`
  /// line of its container log (spec §7.1: the password is re-derived at
  /// every start — the last line wins on a respawn). `null` when the
  /// container log cannot be read (the orb is gone or docker is down).
  Future<String?> lastPassword(String id) async {
    try {
      return lastServerPassword(await fullLog('orb-$id'));
    } on DockerUnavailableError {
      return null;
    }
  }

  /// The container's ephemeral host port for [OrbContainerStart
  /// .inContainerPort] (spec §2.9): the port mapping read back once the
  /// service is up (`http://127.0.0.1:<port>`). Throws [OrbBootError] when
  /// the mapping is not there yet (the boot's own failure shape). The god
  /// module's `_orbUrl` re-reads through it when the record carried no url.
  Future<int> hostPort(String id, String container) async {
    final result = await run([
      'inspect',
      '--format',
      '{{json .NetworkSettings.Ports}}',
      container,
    ]);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
    final decoded = jsonDecode(result.stdout);
    final ports = decoded is Map<String, Object?> ? decoded : const {};
    final bindings = ports['$inContainerPort/tcp'];
    if (bindings is List) {
      for (final entry in bindings) {
        if (entry is Map<String, Object?>) {
          final hostPort = entry['HostPort'];
          if (hostPort is String && hostPort.isNotEmpty) {
            return int.parse(hostPort);
          }
        }
      }
    }
    throw OrbBootError(
      id,
      'the container has no host port for $inContainerPort',
      const [],
    );
  }

  // ----------------------------------------------------------------------
  // The boot-log parsers (the start path's own facts).

  /// The password of the last `server password <pw>` line of [log] (spec
  /// §7.1: every start/respawn generates a new password — the last line
  /// wins), or `null` when the log has none.
  static String? lastServerPassword(String log) =>
      lastServerPasswordAfter(log, 0);

  /// The password of the last `server password <pw>` line of [log] after
  /// skipping the first [skip] password lines (spec §7.1: every start
  /// mints a fresh password — a wake re-reads a log that already holds
  /// the passwords of every previous boot, so the wait for the new boot
  /// takes only the lines after them), or `null` when none remain.
  static String? lastServerPasswordAfter(String log, int skip) {
    String? password;
    var seen = 0;
    for (final line in const LineSplitter().convert(log)) {
      const prefix = 'server password ';
      if (line.startsWith(prefix)) {
        seen++;
        if (seen <= skip) continue;
        final pw = line.substring(prefix.length).trim();
        if (pw.isNotEmpty) password = pw;
      }
    }
    return password;
  }

  /// The number of `server password` lines in [log] (the boots already
  /// recorded in a container log — the wake skips them).
  static int countServerPasswords(String log) {
    var count = 0;
    for (final line in const LineSplitter().convert(log)) {
      if (line.startsWith('server password ')) count++;
    }
    return count;
  }

  /// The reason a boot died at the entrypoint's shell probe (issue #149,
  /// spec §6.8): the `[orb] FATAL: no usable shell …` line and the `[orb]
  /// shell: …` detail lines right after it, joined — `null` when [log] holds
  /// no such failure (a healthy boot, or a boot that failed elsewhere).
  ///
  /// The log is the ground truth, not an assumption: a boot that reached
  /// `[orb] stage: ready` has its shell, whatever else the log says.
  static String? noShellReason(String log) {
    final lines = const LineSplitter().convert(log);
    var ready = false;
    for (final line in lines) {
      if (line.startsWith('[orb] stage: ready')) ready = true;
    }
    if (ready) return null;
    final reason = <String>[];
    for (final line in lines) {
      if (!line.startsWith('[orb] ')) {
        // The FATAL and its details are one contiguous block (a log line
        // each); any foreign line ends it.
        if (reason.isNotEmpty) break;
        continue;
      }
      final body = line.substring('[orb] '.length).trim();
      if (body.startsWith('FATAL: no usable shell')) {
        reason.add(body);
      } else if (body.startsWith('shell:') && reason.isNotEmpty) {
        reason.add(body);
      } else if (reason.isNotEmpty) {
        break;
      }
    }
    return reason.isEmpty ? null : reason.join(' — ');
  }

  /// The textual rewrite behind the staged config's loopback URLs (#117):
  /// every `http(s)://<loopback>` URL becomes `http(s)://
  /// host.docker.internal`, port and path kept.
  static String rewriteLoopbackUrls(String text) => text.replaceAllMapped(
    RegExp(r'(https?://)(?:localhost|127\.0\.0\.1|0\.0\.0\.0)(?=["/:]|$)'),
    (match) => '${match[1]}host.docker.internal',
  );

  // ----------------------------------------------------------------------
  // The config/auth staging (the re-injection's host-side facts).

  Future<Directory> _stageConfig(String id) async {
    // Outside the per-orb state dir: that dir is bind-mounted into the
    // container as /root/.local, so anything staged there would leak into
    // the orb's home (and survive there after the start).
    final staged = Directory(joinUnderHome(stateRoot.path, 'staged-$id'));
    if (staged.existsSync()) staged.deleteSync(recursive: true);
    staged.createSync(recursive: true);
    final source = Directory(hostMountPath(home, '.config/opencode'));
    if (source.existsSync()) {
      _copyTree(source, staged);
    }
    _stageCompatSkillRoots(staged);
    _injectBridgeUrl(staged);
    _rewriteLoopbackUrls(staged);
    return staged;
  }

  /// The global compatibility skill roots opencode v2 discovers in addition to
  /// `~/.config/opencode/skills` (docs → Discovery): `~/.agents/skills` and
  /// `~/.claude/skills`. The §6.2 config copy carries only `~/.config/opencode`,
  /// so a skill installed under one of these roots is invisible in the orb
  /// (issue #350) — the host's `tdd`/`pr` live in `~/.agents/skills`. Stage
  /// **only each root's `skills/`** (never the rest of `~/.claude`, which can
  /// hold the host's Claude project state and credentials) under the root's
  /// native name, so [_copyStagedConfig] rides them to `/root/.agents/` and
  /// `/root/.claude/` — opencode in the orb then applies the same discovery and
  /// precedence as on the host. Copy-if-exists (host-authoritative): a root
  /// absent on the host stages nothing, and the orb is unchanged.
  void _stageCompatSkillRoots(Directory staged) {
    for (final name in const ['.agents', '.claude']) {
      final sourceSkills = Directory(hostMountPath(home, '$name/skills'));
      if (!sourceSkills.existsSync()) continue;
      final dest = Directory(joinUnderHome(staged.path, '$name/skills'))
        ..createSync(recursive: true);
      _copyTree(sourceSkills, dest);
    }
  }

  /// Recursively copies [from] into [to] (host-authoritative, §6.2),
  /// skipping the per-service descriptors (`service.json` — spec §7.1: an
  /// orb derives its own descriptor, never inherits the host service's).
  void _copyTree(Directory from, Directory to) {
    for (final entity in from.listSync(followLinks: false)) {
      final name = hostPathBasename(entity.path);
      if (name == 'service.json') continue;
      if (entity is File) {
        entity.copySync(joinUnderHome(to.path, name));
      } else if (entity is Directory) {
        final sub = Directory(joinUnderHome(to.path, name))
          ..createSync(recursive: true);
        _copyTree(entity, sub);
      }
    }
  }

  /// Writes the bridge URL (spec §6.2: `host.docker.internal`, §8.5) into
  /// the staged opencode config's top level, textually (the config is
  /// JSONC — `//` comments make parsing unsafe) — replacing the key when
  /// present, inserting it after the first `{` otherwise.
  void _injectBridgeUrl(Directory staged) {
    final url = 'http://host.docker.internal:$bridgePort';
    String? configPath;
    for (final name in const ['opencode.jsonc', 'opencode.json']) {
      final file = File(joinUnderHome(staged.path, name));
      if (file.existsSync()) {
        configPath = file.path;
        break;
      }
    }
    if (configPath == null) {
      // No host opencode config: a minimal one, so the bridge URL still has
      // a home (the orb's tool reads it from the config, spec §6.2).
      configPath = joinUnderHome(staged.path, 'opencode.json');
      File(configPath).writeAsStringSync('{}\n');
    }
    final file = File(configPath);
    final text = file.readAsStringSync();
    final updated = RegExp(r'"bridgeUrl"\s*:\s*"[^"]*"').hasMatch(text)
        ? text.replaceFirst(
            RegExp(r'"bridgeUrl"\s*:\s*"[^"]*"'),
            '"bridgeUrl": "$url"',
          )
        : text.replaceFirst(RegExp(r'\{'), '{\n  "bridgeUrl": "$url",');
    file.writeAsStringSync(updated);
  }

  /// Rewrites host-loopback URLs to `host.docker.internal` in the staged
  /// config (#117): a provider `baseURL` (or MCP server URL) pointing at
  /// `localhost` / `127.0.0.1` / `0.0.0.0` addresses the container itself
  /// inside an orb — nothing listens there, so the provider is dead. The
  /// containers already carry `--add-host=host.docker.internal:<host IP>`
  /// (§8.5), so swapping the host part — port and path kept — makes the
  /// host service reachable. Textual like [_injectBridgeUrl] (the config is
  /// JSONC — `//` comments make parsing unsafe); remote URLs and the rest of
  /// the config pass through untouched, and the host config file is never
  /// modified (host-authoritative, §6.2).
  void _rewriteLoopbackUrls(Directory staged) {
    for (final name in const ['opencode.jsonc', 'opencode.json']) {
      final file = File(joinUnderHome(staged.path, name));
      if (!file.existsSync()) continue;
      final text = file.readAsStringSync();
      final updated = rewriteLoopbackUrls(text);
      if (updated != text) file.writeAsStringSync(updated);
    }
  }

  Future<void> _copyStagedConfig(String container, Directory staged) async {
    // Per TOP-LEVEL entry, never per file: the container is created, not
    // started (no `docker exec`), and `docker cp` of a file into a
    // destination whose parent directory does not exist there fails, while a
    // directory copy creates its whole subtree in one call. A destination
    // that already exists (the wake re-copy, §6.2) makes a plain
    // `cp <src-dir> <dest>` LAND INSIDE it (`plugins/plugins/…`, verified
    // against docker 29.x) instead of merging — so directories ride as
    // `cp <src-dir>/. <dest>/`: the merge form, which also creates a
    // missing destination (the create path). Files copy plain (overwrite).
    for (final entry in staged.listSync(followLinks: false)) {
      final name = hostPathBasename(entry.path);
      final isDir = entry is Directory;
      // The two compatibility skill roots ride to their NATIVE paths (the
      // orb's `~/.agents` / `~/.claude`), not into the opencode config dir —
      // opencode discovers skills at both, so the orb sees the same roots
      // with the same precedence as the host (issue #350). A top-level dir
      // merge-cp (`<src>/.` → `<dest>/`) into the existing `/root` parent
      // creates the single missing leaf; a deeper `…/skills` dest would fail
      // (its parent is absent) in the created, not-started container.
      final inContainerBase = name == '.agents' || name == '.claude'
          ? '/root'
          : '/root/.config/opencode';
      await _runOrThrow([
        'cp',
        isDir ? joinUnderHome(entry.path, '.') : entry.path,
        '$container:$inContainerBase/$name${isDir ? '/' : ''}',
      ]);
    }
  }

  Future<void> _copyAuth(String container) async {
    final auth = File(hostMountPath(home, '.local/share/opencode/auth.json'));
    if (!auth.existsSync()) return; // Copy-if-exists (host-authoritative).
    await _runOrThrow([
      'cp',
      auth.path,
      '$container:/root/.local/share/opencode/auth.json',
    ]);
  }

  /// The host checkout's `.env*` files, host-authoritative (spec §6.1):
  /// `.env` + `.env.*`, excluding `*.example`, in name order.
  List<File> _envFiles(String checkout) {
    final dir = Directory(checkout);
    if (!dir.existsSync()) return const [];
    final files = dir.listSync(followLinks: false).whereType<File>().where((f) {
      final name = hostPathBasename(f.path);
      if (name == '.env') return true;
      return name.startsWith('.env.') && !name.endsWith('.example');
    }).toList()..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  // ----------------------------------------------------------------------
  // The boot wait and the post-boot sync.

  void _streamBootLines(String id, DockerProcess process, List<String> tail) {
    void line(String l) {
      tail.add(l);
      if (tail.length > maxTailLines) tail.removeAt(0);
      final emitter = emit;
      if (emitter != null) {
        emitter.emit(
          bridgeEvent(
            type: BridgeEventType.orbBoot,
            data: {'id': id, 'line': l},
          ),
        );
      }
    }

    // Drained unconditionally (a full pipe would stall the container's
    // logging); the lines become events only when there is a hub.
    process.stdout.listen(line, onError: (Object _) {});
    process.stderr.listen(line, onError: (Object _) {});
  }

  /// [skipPasswords] is the number of `server password` lines the log
  /// already held before this boot (a wake re-starts a container whose
  /// log keeps every previous boot's password — only the line this start
  /// mints is the one to verify with).
  Future<(String url, String password)> _waitForBoot(
    String id,
    String container,
    List<String> tail, {
    int skipPasswords = 0,
  }) async {
    final deadline = DateTime.now().add(bootTimeout);
    String? password;
    int? port;
    while (true) {
      if (DateTime.now().isAfter(deadline)) {
        throw OrbBootError(
          id,
          'the orb did not come up within $bootTimeout',
          List.of(tail),
        );
      }
      final state = await _stateOf(id);
      if (state == 'exited' || state == 'dead') {
        final log = await fullLog(container);
        // The shell probe's failure is the boot's own reason (issue #149,
        // spec §6.8): a generic "exited during boot" would leave the caller
        // guessing why the orb it spawned can never do a code task.
        throw OrbBootError(
          id,
          noShellReason(log) ?? 'the orb container exited during boot',
          _logTail(log),
        );
      }
      if (state == 'running') {
        password ??= lastServerPasswordAfter(
          await fullLog(container),
          skipPasswords,
        );
        if (password != null && port == null) {
          port = await hostPort(id, container);
        }
        if (password != null && port != null) {
          final url = 'http://127.0.0.1:$port';
          if (await _verifyDescriptor(url, password)) {
            return (url, password);
          }
          // Not accepting connections yet (or the auth did not verify):
          // the next poll retries.
        }
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  /// The raw container status of [id] through the injected [containerState]
  /// seam (the service's one implementation, issue #496): a missing
  /// container is a torn read for the boot wait — the container exists (it
  /// was just created or started) — so it fails closed here instead of
  /// surfacing a `null` state.
  Future<String> _stateOf(String id) async {
    final state = await containerState(id);
    if (state == null) {
      throw StateError('orb-$id has no container (an orphan)');
    }
    return state;
  }

  /// The post-boot provider-credential sync (issue #138, spec §6.7): the
  /// host's stored integration credentials are pushed into the orb's own
  /// opencode server (`POST /api/credential`), so an orb agent can reach
  /// the host's providers (the legacy `auth.json` copy no longer covers a
  /// v2 host, whose credentials live in the service's DB). Host-authoritative
  /// like §6.2 and §4 (re-synced on every create/wake/update; the host's
  /// value replaces the orb's after a stop/wake — the orb state dir's copy
  /// only survives an update re-create). An integration the orb already
  /// holds with the same value is skipped (idempotent). Every failure
  /// degrades to a boot-log warning: a credential-less orb is a degraded
  /// orb, not a failed boot (the host may simply have no shared service).
  Future<void> _syncHostCredentials(
    String id,
    String url,
    String password,
  ) async {
    final read = hostCredentials ?? _hostCredentialsFromDescriptor;
    List<OrbCredential> credentials;
    try {
      credentials = await read();
    } on Object catch (error) {
      _bootWarn(id, 'the host credentials could not be read ($error)');
      return;
    }
    if (credentials.isEmpty) return;
    final auth = 'Basic ${base64.encode(utf8.encode('opencode:$password'))}';
    try {
      final client = HttpClient();
      try {
        final existing = await _orbCredentials(client, url, auth);
        for (final credential in credentials) {
          if (existing[credential.integrationId] ==
              _credentialKey(credential.value)) {
            continue;
          }
          await _postOrbCredential(client, url, auth, credential);
        }
      } finally {
        client.close(force: true);
      }
    } on Object catch (error) {
      _bootWarn(id, 'the host credentials could not be synced ($error)');
    }
  }

  /// The orb's stored credentials as `integrationId -> canonical value key`
  /// (`GET /api/credential`, the same key-space the create payloads compare
  /// against). A failed read yields the empty map: every host credential is
  /// then (re-)posted.
  Future<Map<String, String>> _orbCredentials(
    HttpClient client,
    String url,
    String auth,
  ) async {
    try {
      final request = await client.getUrl(Uri.parse('$url/api/credential'));
      request.headers.set('Authorization', auth);
      final response = await request.close();
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) return {};
      final decoded = jsonDecode(body);
      final data = decoded is Map<String, Object?> ? decoded['data'] : null;
      if (data is! List) return {};
      return {
        for (final entry in data)
          if (entry is Map<String, Object?> &&
              entry['integrationID'] is String &&
              entry['value'] != null)
            entry['integrationID'] as String: _credentialKey(entry['value']),
      };
    } on Object {
      return {};
    }
  }

  /// Stores one credential in the orb (`POST /api/credential`, activated:
  /// a rotated host token replaces the orb's active credential, host-
  /// authoritative). A conflict (the id already exists) is the credential
  /// already there — accepted.
  Future<void> _postOrbCredential(
    HttpClient client,
    String url,
    String auth,
    OrbCredential credential,
  ) async {
    final request = await client.postUrl(Uri.parse('$url/api/credential'));
    request.headers.set('Authorization', auth);
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'integrationID': credential.integrationId,
        'value': credential.value,
        'activate': true,
        if (credential.label != null) 'label': credential.label,
      }),
    );
    final response = await request.close();
    await response.drain<void>();
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.conflict) {
      throw Exception(
        'POST /api/credential for ${credential.integrationId} answered '
        '${response.statusCode}',
      );
    }
  }

  /// The canonical key of a credential value JSON: a stable
  /// whitespace-free rendering, so the host's `GET` body and the payload the
  /// bridge posts back (and the orb re-serves) compare equal whatever
  /// spacing the server used.
  static String _credentialKey(Object? value) => _compactJson(value);

  /// A stable whitespace-free JSON rendering of a decoded value (map and
  /// list orders preserved as the server sent them).
  static String _compactJson(Object? value) {
    if (value is Map) {
      final entries = value.entries
          .map((e) => '${jsonEncode(e.key)}:${_compactJson(e.value)}')
          .join(',');
      return '{$entries}';
    }
    if (value is List) {
      return '[${value.map(_compactJson).join(',')}]';
    }
    return jsonEncode(value);
  }

  /// Reads the host's credentials through the shared-service descriptor
  /// (`~/.local/state/opencode/service.json`, the same source the sessions
  /// backend uses); no descriptor — no credentials (the orb boots as before
  /// the sync existed). The [hostCredentials] seam overrides it.
  ///
  /// The descriptor's url is a **listen** address (issue #591): the connect
  /// must aim at its loopback form (`0.0.0.0` → `127.0.0.1`, `[::]` →
  /// `[::1]`) on every OS — connecting *to* the wildcard is invalid on
  /// Windows (WSAENOTCONN, errno 10057) and the failure would be swallowed
  /// by the sync's degrading catch, no-op'ing the credential sync.
  Future<List<OrbCredential>> _hostCredentialsFromDescriptor() async {
    final file = File(
      hostMountPath(home, '.local/state/opencode/service.json'),
    );
    if (!file.existsSync()) return const [];
    final raw = jsonDecode(await file.readAsString());
    if (raw is! Map<String, Object?>) return const [];
    final url = raw['url'];
    final password = raw['password'];
    if (url is! String || password is! String) return const [];
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse('${connectableDescriptorUrl(url)}/api/credential'),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64.encode(utf8.encode('opencode:$password'))}',
      );
      final response = await request.close();
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode != HttpStatus.ok) {
        throw Exception('GET /api/credential answered ${response.statusCode}');
      }
      final decoded = jsonDecode(body);
      final data = decoded is Map<String, Object?> ? decoded['data'] : null;
      if (data is! List) return const [];
      return [
        for (final entry in data)
          if (entry is Map<String, Object?> &&
              entry['integrationID'] is String &&
              entry['value'] is Map<String, Object?>)
            OrbCredential(
              integrationId: entry['integrationID'] as String,
              value: entry['value'] as Map<String, Object?>,
              label: entry['label'] is String ? entry['label'] as String : null,
            ),
      ];
    } finally {
      client.close(force: true);
    }
  }

  /// A sync failure as a boot-log warning (the start path's own line, not a
  /// container log line — the event shape `orb.boot` already carries).
  void _bootWarn(String id, String message) => emit?.emit(
    bridgeEvent(
      type: BridgeEventType.orbBoot,
      data: {'id': id, 'line': '[orb] credential sync: $message'},
    ),
  );

  /// The descriptor verification (issue #93): the orb's `/api/session`
  /// with the Basic `opencode:<password>` auth (spec §7.1) — `true` on the
  /// 200. A refused connection is the server not up yet, not a failure.
  Future<bool> _verifyDescriptor(String url, String password) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse('$url/api/session'));
      request.headers.set(
        'Authorization',
        'Basic ${base64.encode(utf8.encode('opencode:$password'))}',
      );
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == HttpStatus.ok;
    } on SocketException {
      return false;
    } on HttpException {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _runOrThrow(List<String> argv) async {
    final result = await run(argv);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
  }

  static List<String> _logTail(String log) {
    final lines = const LineSplitter()
        .convert(log)
        .where((l) => l.isNotEmpty)
        .toList();
    final n = lines.length > maxTailLines ? maxTailLines : lines.length;
    return lines.sublist(lines.length - n);
  }
}
