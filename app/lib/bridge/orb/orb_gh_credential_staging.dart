// The orb domain's gh-credential staging module (spec #698 candidate 2,
// ticket #701): the host token → container-local gh config concern, extracted
// from the orb god module (`orb_service.dart`) into its own module of the orb
// domain. The god module keeps the lifecycle; this module owns the credential
// staging ([OrbGhCredentialStaging.stage], the in-container proof
// [OrbGhCredentialStaging.verify], and the failure-marker recording behind the
// [OrbMarkerStore] seam), with its own interface to fake in tests.
//
// The staging is the host-authoritative bridge of issue #120 (spec §4): on a
// host whose gh keeps its token in the Secret-Service keyring, the read-only
// `~/.config/gh` mount carries only `hosts.yml` — no token — so every https
// push / `gh` call inside the orb dies. The bridge CAN reach the keyring, so
// it reads the host's token and stages a container-local gh config on the
// state-dir mount (`<stateRoot>/<id>/gh/hosts.yml` →
// `/root/.local/gh/hosts.yml`), which the entrypoint points `GH_CONFIG_DIR` at
// whenever it exists. One mechanism, no per-host branching: the mount stays
// mounted, the staged config simply wins (host-authoritative, re-staged at
// every create/wake/update — the token may have rotated).
//
// The gh CLI runner types ([GitCliResult], [GhRunner]) live here because the
// staging is the first module to consume them; `orb_service.dart` re-exports
// them so the domain's existing surface (and its tests) keep resolving them
// unchanged.
//
// No new seam: the module runs on the seams the service already owns — the
// host gh runner ([GhRunner], injected), the docker runner ([DockerRunner],
// injected), the marker store ([OrbMarkerStore], injected), and the event
// publisher ([EventPublisher], injected). The test surface scripts each.

import 'dart:convert';
import 'dart:io';

import '../../core/host/host_path_join.dart';
import '../../orbs/model/orb_state_machine.dart';
import '../docker/docker_repository_contract.dart';
import '../events/bridge_event.dart';
import '../events/event_publisher.dart';

/// The result of one short gh CLI invocation.
class GitCliResult {
  const GitCliResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

/// Runs one gh CLI argv and waits for it to exit (the short commands: the
/// PR-state read, issue #96; the credential reads, issue #120).
typedef GhRunner = Future<GitCliResult> Function(List<String> argv);

/// The host token → container-local gh config stager (spec #698 candidate 2,
/// ticket #701): the module the god service delegates its gh-credential
/// staging to. [stage] reads the host's active github.com token and writes the
/// container-local `hosts.yml` on the state-dir mount; [verify] proves a
/// staged config with one authenticated call INSIDE the orb; both record the
/// refusal behind the [OrbMarkerStore] seam (the `gh-auth-failed` marker and
/// the boot-log line, issues #120/#145).
class OrbGhCredentialStaging {
  const OrbGhCredentialStaging({
    required this.gh,
    required this.run,
    required this.stateRoot,
    required this.markers,
    this.emit,
  });

  /// The staged gh config dir inside the orb, as the entrypoint sets it
  /// (`$STATE_DIR/gh`, the state mount being `/root/.local`; `ORB_STATE_DIR`
  /// is never passed by the bridge). `docker exec` does not inherit the
  /// entrypoint's export, so the in-container probe passes it explicitly
  /// (issue #145).
  static const String inContainerGhConfigDir = '/root/.local/gh';

  /// The host gh CLI runner (the `auth status` / `auth token` reads); `null`
  /// when this machine has no `gh` on its PATH — nothing is staged and
  /// nothing is blamed on credentials (issue #145).
  final GhRunner? gh;

  /// The docker CLI runner (the in-container `gh api user` probe).
  final DockerRunner run;

  /// The orb state dirs' root (`<stateRoot>/<id>/` per orb, spec §2.7).
  final Directory stateRoot;

  /// The orb's host-side marker files, read and written behind the state
  /// machine's seam (issue #281, S11c): the staging's `gh-auth-failed` and
  /// `push-failed` verdicts live behind [OrbMarkerStore] alone.
  final OrbMarkerStore markers;

  /// Where the gh-auth failure lines go (the event hub's `emit`); `null` when
  /// this machine has no event hub, in which case the line is only recorded
  /// on the marker.
  final EventPublisher? emit;

  /// Stage the container-local gh credentials (issue #120, spec §4): on a
  /// host whose gh keeps its token in the Secret-Service keyring, the
  /// read-only `~/.config/gh` mount carries only `hosts.yml` — no token —
  /// so every https push/`gh` call inside the orb dies (`could not read
  /// Username`), silently killing the return channel (§3). The bridge CAN
  /// reach the keyring, so it reads the host's token and stages a
  /// container-local gh config on the state-dir mount
  /// (`<stateRoot>/<id>/gh/hosts.yml` → `/root/.local/gh/hosts.yml`),
  /// which the entrypoint points `GH_CONFIG_DIR` at whenever it exists.
  /// One mechanism, no per-host branching: the mount stays mounted, the
  /// staged config simply wins (host-authoritative, re-staged at every
  /// create/wake/update — the token may have rotated). No host gh, no
  /// active github.com login, or no token: nothing is staged and the
  /// mount stays the surface (ssh remotes are unaffected either way — the
  /// mounted `~/.ssh` carries the key). The staged file carries a secret,
  /// so it rides the state dir: mode 600, deleted with the orb (its dir,
  /// spec §2.7). A successful stage clears the orb's stale `push-failed`
  /// marker: the marker said "the push is broken"; with the credentials
  /// refreshed that verdict is no longer known, and the next push re-marks
  /// it if it still fails (a start without credentials keeps the marker —
  /// it fixed nothing).
  Future<bool> stage(String id) async {
    final runner = gh;
    // No host gh at all: the ssh mount carries the push; nothing to stage
    // and nothing to blame on credentials (issue #145).
    if (runner == null) return false;
    String? login;
    String? token;
    String? failure;
    try {
      // The active github.com login (hosts.yml needs the user key, and
      // `gh auth token` alone does not say whose token it is).
      final status = await runner(['auth', 'status', '--json', 'hosts']);
      if (status.exitCode != 0) {
        failure = _ghFailureLine((
          status.exitCode,
          status.stdout,
          status.stderr,
        ), 'gh auth status');
      } else {
        final decoded = jsonDecode(status.stdout);
        final hosts = decoded is Map<String, Object?> ? decoded['hosts'] : null;
        final entries = hosts is Map<String, Object?>
            ? hosts['github.com']
            : null;
        if (entries is! List) {
          // A logged-out host: nothing to stage, and the orb will fail its
          // own probe anyway if it needs gh — say why (issue #145).
          failure = 'no github.com login on the host';
        } else {
          for (final entry in entries) {
            if (entry is Map<String, Object?> &&
                entry['active'] == true &&
                entry['state'] == 'success' &&
                entry['login'] is String) {
              login = entry['login'] as String;
              break;
            }
          }
          if (login == null) failure = 'no active github.com login on the host';
        }
        if (failure == null) {
          // Scope the read to the very login verified above: on a
          // multi-credential host, the unscoped `(default)` account is not
          // necessarily that login, and its token may be a stale one
          // GitHub rejects (issue #145, token the keyring returns).
          final result = await runner(['auth', 'token', '--user', login!]);
          if (result.exitCode == 0) {
            token = result.stdout.trim();
          } else {
            failure = _ghFailureLine((
              result.exitCode,
              result.stdout,
              result.stderr,
            ), 'gh auth token');
          }
        }
      }
    } on Object catch (error) {
      // No gh on the PATH anymore, or unreadable output: the mount stays
      // the surface (the create proceeds — an ssh remote still pushes).
      final reason = '$error'.trim().replaceAll(RegExp(r'\s+'), ' ');
      failure = 'the host gh could not be read: $reason';
    }
    // A token/login that is not a plain scalar is not a GitHub token /
    // login: stage nothing (the staged file is YAML the container reads).
    if (failure == null &&
        (!RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(token!) ||
            !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(login!))) {
      failure = 'the host gh token read back is not a token';
    }
    if (failure != null) {
      await _markGhAuthFailed(id, failure);
      return false;
    }
    final dir = Directory(joinUnderHome(stateRoot.path, '$id/gh'))
      ..createSync(recursive: true);
    final hostsFile = File(joinUnderHome(dir.path, 'hosts.yml'));
    // The gh hosts.yml shape (4-space indent).
    hostsFile.writeAsStringSync(
      'github.com:\n'
      '    users:\n'
      '        $login:\n'
      '            oauth_token: $token\n'
      '    user: $login\n',
    );
    await markers.clearGhAuthFailed(id);
    try {
      Process.runSync('chmod', ['600', hostsFile.path]);
    } on ProcessException {
      // No chmod on the PATH: the file is written, permissions are best-
      // effort (same fallback as the Firebase service-account file).
    }
    // A passing stage clears the stale `push-failed` verdict too (the marker
    // says "the push is broken"; the refreshed credentials make that
    // unknown — the next push re-marks it if it still fails).
    await markers.clearPushFailed(id);
    return true;
  }

  /// The reason line of a failed host gh call (issue #145): its stderr's
  /// first non-empty line (gh writes the cause there, e.g. "The token in
  /// default is invalid."), else its stdout, else the step and the exit
  /// code — never an empty cause.
  static String _ghFailureLine(
    (int exitCode, String stdout, String stderr) result,
    String step,
  ) {
    for (final output in [result.$3, result.$2]) {
      for (final line in const LineSplitter().convert(output)) {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) return trimmed;
      }
    }
    return '$step exited ${result.$1}';
  }

  /// Record that the orb's gh credentials could not be staged (issue #145):
  /// the cause on the state mount (behind the marker seam, S11c), host-side
  /// readable like `push-failed` (#120) so the list composes the row's
  /// `ghAuthFailed` flag — before the boot, so the boot report says so.
  /// Written even when the boot fails: the marker describes the credentials,
  /// not the boot.
  Future<void> _markGhAuthFailed(String id, String reason) async {
    await markers.markGhAuthFailed(id, reason);
    final emitter = emit;
    if (emitter != null) {
      emitter.emit(
        bridgeEvent(
          type: BridgeEventType.orbBoot,
          data: {'id': id, 'line': '[orb] gh auth: $reason'},
        ),
      );
    }
  }

  /// The post-boot in-container gh check (issue #145, spec §4). A staged
  /// `hosts.yml` merely existing is not proof: gh INSIDE the orb may still
  /// refuse GitHub — the token GitHub revoked after the bridge read it, or a
  /// config the container's gh does not resolve the way the host's does
  /// (measured on `orb` v0.1: the same well-formed file was "not logged into
  /// any GitHub hosts" from `docker exec`). So the proof is one cheap
  /// AUTHENTICATED call, made in the container with the config the agent will
  /// actually use: `gh api user`.
  ///
  /// `GH_CONFIG_DIR` must be passed explicitly: `docker exec` is not a child
  /// of the entrypoint, so it does not inherit the entrypoint's `export`
  /// (`smoke120_manual.dart:154` — an unpassed exec reads the tokenless mount
  /// and fails for every keyring host). The staged dir is the entrypoint's
  /// fixed `$STATE_DIR/gh` (`ORB_STATE_DIR` is never set by the bridge).
  ///
  /// Never throws and never fails the boot — the orb is a working workspace
  /// regardless: a refusal is reported (`ok: false`) and recorded on the
  /// state dir for the list and the boot log.
  Future<({bool ok, String? cause})> verify(String id, String container) async {
    final staged = File(joinUnderHome(stateRoot.path, '$id/gh/hosts.yml'));
    if (!staged.existsSync()) {
      // Nothing staged: the tokenless mount is the surface (an ssh remote
      // still pushes), and gh may legitimately have no API work to do.
      return (ok: true, cause: null);
    }
    DockerCliResult result;
    try {
      result = await run([
        'exec',
        '-e',
        'GH_CONFIG_DIR=$inContainerGhConfigDir',
        container,
        'gh',
        'api',
        'user',
        '--jq',
        '.login',
      ]);
    } on Object catch (error) {
      // The docker CLI itself refused: a warning, never a failed boot.
      result = DockerCliResult(exitCode: -1, stdout: '', stderr: '$error');
    }
    if (result.exitCode == 0 && result.stdout.trim().isNotEmpty) {
      await markers.clearGhAuthFailed(id);
      return (ok: true, cause: null);
    }
    final cause = _ghFailureLine((
      result.exitCode,
      result.stdout,
      result.stderr,
    ), 'gh api user');
    await _markGhAuthFailed(id, cause);
    return (ok: false, cause: cause);
  }
}
