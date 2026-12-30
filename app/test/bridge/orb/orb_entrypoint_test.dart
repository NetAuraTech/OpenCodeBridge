import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/orb/orb_embedded.dart';

import '../../support/posix_skip.dart';

/// One run of the entrypoint against the fake toolchain (see [_Harness]).
class _Run {
  _Run(this.exitCode, this.output, this.calls);

  /// The entrypoint's exit code.
  final int exitCode;

  /// The entrypoint's stdout + stderr lines (the boot log the bridge
  /// streams as `orb.boot` events).
  final List<String> output;

  /// The fake toolchain's call log (one line per tool invocation, in call
  /// order — the harness is fresh per test, so this is this run's calls).
  final List<String> calls;

  /// The entrypoint's output as a single string (for `contains`).
  String get stdout => output.join('\n');

  /// The call log lines starting with [prefix] (in call order).
  List<String> callsTo(String prefix) =>
      calls.where((c) => c.startsWith(prefix)).toList();

  /// Whether any call starts with [prefix].
  bool called(String prefix) => callsTo(prefix).isNotEmpty;

  /// The last call starting with [prefix], or `null`.
  String? lastCallTo(String prefix) {
    final matching = callsTo(prefix);
    return matching.isEmpty ? null : matching.last;
  }

  /// The boot-stage words, in the order they streamed (spec §9.4: the
  /// preparing state shows the stage word).
  List<String> get stages => [
    for (final line in output)
      if (line.startsWith('[orb] stage: '))
        line.substring('[orb] stage: '.length),
  ];
}

/// Runs the EMBEDDED entrypoint (exactly the bytes the image bakes, spec
/// §6.6) under /bin/sh against a scripted fake toolchain: the PATH is
/// seeded with stand-ins for opencode, git, ssh-keyscan, the installers,
/// the service binaries, curl, chown and the user switch. Every fake
/// records its invocation in a call log and simulates the bits of state
/// the entrypoint polls (the health checks). The container paths are
/// pointed at temp dirs through the script's `ORB_*` env overrides.
///
/// A run models one container start: the in-container services are dead
/// (the fake health state resets), the data volume ([data]) and the
/// workspace persist (they are Docker volumes), and the call log
/// accumulates across the runs of one harness (one orb's life).
class _Harness {
  _Harness() : root = Directory.systemTemp.createTempSync('oc-orb-entry-') {
    for (final name in const [
      'bin',
      'workspace',
      'data',
      'home',
      'ssh',
      'state',
      'pgbin',
      'fake-state',
    ]) {
      Directory('${root.path}/$name').createSync();
    }
    _writeFakes();
  }

  final Directory root;
  Directory get bin => Directory('${root.path}/bin');
  Directory get workspace => Directory('${root.path}/workspace');
  Directory get data => Directory('${root.path}/data');
  Directory get ssh => Directory('${root.path}/ssh');
  Directory get state => Directory('${root.path}/state');
  Directory get pgbin => Directory('${root.path}/pgbin');
  Directory get fakeState => Directory('${root.path}/fake-state');
  File get callLog => File('${root.path}/call.log');

  /// Runs one container start. [workspaceFiles] are the files present in
  /// the workspace (the clone's content plus the bridge-injected `.env*`);
  /// [firstStart] leaves the workspace without `.git` so the entrypoint's
  /// first-start clone path runs; [script] overrides the embedded
  /// entrypoint (the gate-timeout tests shorten the named constant);
  /// [stateFiles] pre-seed the fake health state (services already up);
  /// [env] adds env for the fakes (e.g. `FAKE_NPM_EXIT`);
  /// [absentBinaries] are the fake binaries the image does not carry
  /// (issue #862's coherence rule): removed from the harness's bins, and
  /// PATH shrinks to the fake bins + the coreutils — the sandbox's own
  /// toolchain (this dev container ships redis-server etc. under
  /// /usr/local/bin) must not answer `command -v` for a service the image
  /// lacks.
  Future<_Run> run({
    Map<String, String> workspaceFiles = const {},
    bool firstStart = false,
    bool knownHosts = true,
    String? script,
    Map<String, String> stateFiles = const {},
    Map<String, String> env = const {},
    Set<String> absentBinaries = const {},
  }) async {
    for (final entry in workspaceFiles.entries) {
      File('${workspace.path}/${entry.key}').writeAsStringSync(entry.value);
    }
    if (firstStart) {
      final git = Directory('${workspace.path}/.git');
      if (git.existsSync()) git.deleteSync(recursive: true);
    } else {
      Directory('${workspace.path}/.git').createSync(recursive: true);
    }
    final knownHostsFile = File('${ssh.path}/known_hosts');
    if (knownHosts) {
      knownHostsFile.writeAsStringSync('github.com ssh-rsa FAKE\n');
    } else {
      if (knownHostsFile.existsSync()) knownHostsFile.deleteSync();
    }
    // A new container start: the in-container services are dead — reset
    // the fake health state (the data volume persists).
    for (final file in fakeState.listSync()) {
      file.deleteSync();
    }
    for (final entry in stateFiles.entries) {
      File('${fakeState.path}/${entry.key}').writeAsStringSync(entry.value);
    }
    // The image does not carry these binaries (issue #862's coherence
    // rule): remove the fakes, and shrink PATH to the fake bins + the
    // coreutils the entrypoint itself needs (/usr/bin, /bin) — the
    // sandbox's own toolchain must not answer `command -v` for a service
    // the image lacks (see [run]'s [absentBinaries]).
    for (final name in absentBinaries) {
      for (final dir in [bin, pgbin]) {
        final fake = File('${dir.path}/$name');
        if (fake.existsSync()) fake.deleteSync();
      }
    }

    final entrypoint = File('${root.path}/entrypoint.sh')
      ..writeAsStringSync(script ?? OrbEmbedded.files['orb-entrypoint.sh']!);
    final environment = <String, String>{
      'PATH': absentBinaries.isEmpty
          ? '${bin.path}:${Platform.environment['PATH']!}'
          : '${bin.path}:/usr/bin:/bin',
      'HOME': '${root.path}/home',
      'ORB_WORKSPACE': workspace.path,
      'ORB_DATA_DIR': data.path,
      'ORB_SSH_DIR': ssh.path,
      'ORB_STATE_DIR': state.path,
      'FAKE_LOG': callLog.path,
      'FAKE_STATE': fakeState.path,
      'FAKE_PG_BINDIR': pgbin.path,
      'ORB_ID': 'testorb1',
      'ORB_REPO_URL': 'git@github.com:acme/project.git',
      'ORB_GIT_NAME': 'Orb Test',
      'ORB_GIT_EMAIL': 'orb@test.local',
      ...env,
    };
    final process = await Process.start('/bin/sh', [
      entrypoint.path,
    ], environment: environment);
    final out = <String>[];
    final err = <String>[];
    final outDone = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(out.add)
        .asFuture<void>();
    final errDone = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(err.add)
        .asFuture<void>();
    final code = await process.exitCode;
    await outDone;
    await errDone;
    // The backgrounded fake services (nohup) may still be appending to the
    // call log; let them settle before reading it.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final calls = callLog.existsSync()
        ? callLog
              .readAsStringSync()
              .split('\n')
              .where((l) => l.isNotEmpty)
              .toList()
        : <String>[];
    return _Run(code, [...out, ...err], calls);
  }

  /// The cumulative call count (across this harness's runs) of calls
  /// starting with [prefix].
  int callCount(String prefix) {
    if (!callLog.existsSync()) return 0;
    return callLog
        .readAsStringSync()
        .split('\n')
        .where((l) => l.startsWith(prefix))
        .length;
  }

  /// The SQL captured by the fake psql (the postgres provisioning).
  String psqlSql() => File('${fakeState.path}/psql-sql').existsSync()
      ? File('${fakeState.path}/psql-sql').readAsStringSync()
      : '';

  /// What the fake mysqld recorded it listens on (issue #860): the port +
  /// the bind address — the app-facing contract of the service, observed
  /// through the state the server simulation leaves behind.
  String mysqlBound() => File('${fakeState.path}/mysql-bound').existsSync()
      ? File('${fakeState.path}/mysql-bound').readAsStringSync()
      : '';

  /// The SQL the fake mysql client received (issue #861): the provisioning
  /// heredoc the entrypoint feeds it. The fake state resets at every start,
  /// so this is the last start's SQL.
  String mysqlSql() => File('${fakeState.path}/mysql-sql').existsSync()
      ? File('${fakeState.path}/mysql-sql').readAsStringSync()
      : '';

  void dispose() {
    root.deleteSync(recursive: true);
  }

  // ------------------------------------------------------------------------
  // The fake toolchain.

  void _writeFakes() {
    const fakes = <String, String>{
      'opencode': r'''
echo "opencode $* ghconfig=${GH_CONFIG_DIR:-unset}" >> "$FAKE_LOG"
exit 0
''',
      'git': r'''
echo "git $*" >> "$FAKE_LOG"
if [ "$1" = "init" ]; then
    mkdir -p "$2/.git/hooks"
    exit 0
fi
is_push=0
is_symref=0
last=""
for a in "$@"; do
    last="$a"
    if [ "$a" = "push" ]; then
        is_push=1
    fi
    if [ "$a" = "symbolic-ref" ]; then
        is_symref=1
    fi
done
if [ "$is_push" = "1" ]; then
    exit "${FAKE_GIT_PUSH_EXIT:-0}"
fi
if [ "$is_symref" = "1" ]; then
    # Two lookups, two answers (issue #497): the entrypoint's default-branch
    # lookup (`symbolic-ref --short refs/remotes/origin/HEAD`) returns the fake
    # default branch; the hook's checked-out-branch lookup (`symbolic-ref
    # --short HEAD`) returns the fake checked-out branch (FAKE_GIT_BRANCH), or
    # fails like a real detached HEAD when FAKE_GIT_HEAD=detached — so the
    # hook's detached-HEAD env fallback runs.
    case "$last" in
        refs/remotes/origin/HEAD)
            echo "origin/main"
            ;;
        HEAD)
            if [ "${FAKE_GIT_HEAD:-}" = "detached" ]; then
                echo "fatal: HEAD is not a symbolic ref" >&2
                exit 128
            fi
            echo "${FAKE_GIT_BRANCH:-main}"
            ;;
        *)
            echo "origin/main"
            ;;
    esac
    exit 0
fi
exit 0
''',
      'ssh-keyscan': r'''
echo "ssh-keyscan $*" >> "$FAKE_LOG"
echo "github.com ssh-rsa FAKE"
exit 0
''',
      'npm': r'''
echo "npm $*" >> "$FAKE_LOG"
exit "${FAKE_NPM_EXIT:-0}"
''',
      'composer': r'''
echo "composer $*" >> "$FAKE_LOG"
exit 0
''',
      'flutter': r'''
echo "flutter $*" >> "$FAKE_LOG"
exit 0
''',
      'chown': r'''
echo "chown $*" >> "$FAKE_LOG"
exit 0
''',
      'runuser': r'''
echo "runuser $*" >> "$FAKE_LOG"
[ "$1" = "-u" ] || exit 1
shift
shift
[ "$1" = "--" ] || exit 1
shift
exec "$@"
''',
      'pg_config': r'''
case "$1" in
    --bindir)
        echo "$FAKE_PG_BINDIR"
        ;;
    --version)
        echo "PostgreSQL 16.0 (fake)"
        ;;
esac
exit 0
''',
      'redis-server': r'''
echo "redis-server $*" >> "$FAKE_LOG"
touch "$FAKE_STATE/redis-up"
exit 0
''',
      'redis-cli': r'''
echo "redis-cli $*" >> "$FAKE_LOG"
# The command is the first non-option argument (-h/-p take a value; the real
# redis-cli parses them only before the command, so the entrypoint uses that
# form).
cmd=""
skip=0
for a in "$@"; do
    if [ "$skip" = "1" ]; then skip=0; continue; fi
    case "$a" in
        -h | -p) skip=1 ;;
        -*) ;;
        *) cmd="$a"; break ;;
    esac
done
if [ "$cmd" = "ping" ] && [ -f "$FAKE_STATE/redis-up" ]; then
    echo "PONG"
    exit 0
fi
exit 1
''',
      'typesense-server': r'''
echo "typesense-server $*" >> "$FAKE_LOG"
touch "$FAKE_STATE/typesense-up"
exit 0
''',
      'mailhog': r'''
echo "mailhog $*" >> "$FAKE_LOG"
touch "$FAKE_STATE/mailhog-up"
exit 0
''',
      // The mysql server (issue #860): the #859 recipe puts it on PATH. The
      // fake models the behavior verified against the pinned 8.4.13
      // tarball: --initialize aborts on a datadir that has files in it (the
      // entrypoint's guard must keep it to the first start, or the wake dies
      // here), an uninitialized datadir cannot be served, and a served
      // instance records the port + bind address it listens on — the state
      // the fake mysqladmin answers against.
      'mysqld': r'''
echo "mysqld $*" >> "$FAKE_LOG"
datadir=""
init=0
port=""
bind=""
prev=""
for a in "$@"; do
    # The entrypoint passes the = form (--datadir=..., the typesense idiom);
    # the separate form (--datadir ...) is accepted too.
    case "$a" in
        --datadir=*) datadir="${a#--datadir=}" ;;
        --port=*) port="${a#--port=}" ;;
        --bind-address=*) bind="${a#--bind-address=}" ;;
    esac
    if [ "$prev" = "--datadir" ]; then datadir="$a"; fi
    if [ "$prev" = "--port" ]; then port="$a"; fi
    if [ "$prev" = "--bind-address" ]; then bind="$a"; fi
    if [ "$a" = "--initialize-insecure" ]; then init=1; fi
    prev="$a"
done
if [ "$init" = "1" ]; then
    if [ -z "$datadir" ]; then
        echo "mysqld: --initialize called without --datadir" >&2
        exit 1
    fi
    # The real mysqld aborts --initialize on a datadir that has files in it.
    if [ -n "$(ls -A "$datadir" 2>/dev/null)" ]; then
        echo "mysqld: --initialize specified but the data directory has files in it" >&2
        exit 1
    fi
    mkdir -p "$datadir/mysql"
    exit 0
fi
# Serve: the real server cannot serve an uninitialized datadir.
if [ -z "$datadir" ] || [ ! -d "$datadir/mysql" ]; then
    echo "mysqld: the data directory is not initialized" >&2
    exit 1
fi
printf 'port=%s\nbind=%s\n' "$port" "$bind" > "$FAKE_STATE/mysql-bound"
touch "$FAKE_STATE/mysql-up"
exit 0
''',
      // The mysql admin client (issue #860): the gate command. The fake
      // answers `ping` only when the fake server is up AND the ping targets
      // the port the server bound to — the real mysqladmin answers the same
      // way (verified against 8.4.13: alive on the bound port, failure with
      // nothing listening). mysql-never scripts the timeout case.
      'mysqladmin': r'''
echo "mysqladmin $*" >> "$FAKE_LOG"
if [ -f "$FAKE_STATE/mysql-never" ]; then
    exit 1
fi
cmd=""
pport=""
skipval=""
for a in "$@"; do
    if [ -n "$skipval" ]; then
        [ "$skipval" = "P" ] && pport="$a"
        skipval=""
        continue
    fi
    case "$a" in
        -h) skipval="h" ;;
        -P) skipval="P" ;;
        -*) ;;
        *) [ -z "$cmd" ] && cmd="$a" ;;
    esac
done
[ "$cmd" = "ping" ] || exit 1
[ -f "$FAKE_STATE/mysql-up" ] || exit 1
bound=""
if [ -f "$FAKE_STATE/mysql-bound" ]; then
    bound=$(sed -n 's/^port=//p' "$FAKE_STATE/mysql-bound" | tail -n 1)
fi
[ -n "$bound" ] && [ "$bound" = "$pport" ] || exit 1
exit 0
''',
      // The mysql client (issue #861): the provisioning client — the #859
      // recipe puts it on PATH next to the server. The fake models the
      // connectability contract: it answers only when the fake server is up
      // (the real client cannot connect to a server that is not listening —
      // which is why the entrypoint provisions after the health gate), and
      // records the SQL the heredoc feeds it.
      'mysql': r'''
echo "mysql $*" >> "$FAKE_LOG"
if [ ! -f "$FAKE_STATE/mysql-up" ]; then
    echo "mysql: Can't connect to local MySQL server" >&2
    exit 1
fi
cat >> "$FAKE_STATE/mysql-sql"
exit 0
''',
      'curl': r'''
echo "curl $*" >> "$FAKE_LOG"
url=""
for a in "$@"; do
    case "$a" in
        -*) ;;
        *) url="$a"; break ;;
    esac
done
case "$url" in
    */health)
        [ -f "$FAKE_STATE/typesense-up" ] && exit 0 || exit 1
        ;;
    */api/v2/messages)
        [ -f "$FAKE_STATE/mailhog-up" ] && exit 0 || exit 1
        ;;
esac
exit 0
''',
      // The shell the agent's commands run in (issue #149): the probe runs
      // `<shell> -c 'printf ok'`, which must exit 0 and print ok. FAKE_SH_EXIT
      // scripts a shell that cannot execute (the defect this guards).
      'sh': r'''
echo "sh $*" >> "$FAKE_LOG"
if [ -n "${FAKE_SH_EXIT:-}" ] && [ "${FAKE_SH_EXIT}" != "0" ]; then
    echo "sh: unable to execute" >&2
    exit "$FAKE_SH_EXIT"
fi
for a in "$@"; do
    if [ "$a" = "printf ok" ]; then
        printf 'ok'
        exit 0
    fi
done
exec /bin/sh "$@"
''',
    };
    const pgTools = <String, String>{
      // The fake pg_isready becomes healthy after FAKE_PG_HEALTHY_AFTER
      // probes (default 2 — one poll of the gate), or never when the
      // postgres-never marker is present.
      'pg_isready': r'''
echo "pg_isready $*" >> "$FAKE_LOG"
if [ -f "$FAKE_STATE/postgres-never" ]; then
    exit 2
fi
n=0
if [ -f "$FAKE_STATE/pg-probes" ]; then
    n=$(cat "$FAKE_STATE/pg-probes")
fi
n=$((n + 1))
echo "$n" > "$FAKE_STATE/pg-probes"
if [ "$n" -ge "${FAKE_PG_HEALTHY_AFTER:-2}" ]; then
    exit 0
fi
exit 2
''',
      'initdb': r'''
echo "initdb $*" >> "$FAKE_LOG"
dir=""
prev=""
for a in "$@"; do
    if [ "$prev" = "-D" ]; then dir="$a"; fi
    prev="$a"
done
if [ -n "$dir" ]; then
    echo "16" > "$dir/PG_VERSION"
fi
exit 0
''',
      'pg_ctl': r'''
echo "pg_ctl $*" >> "$FAKE_LOG"
exit 0
''',
      'psql': r'''
echo "psql $*" >> "$FAKE_LOG"
cat >> "$FAKE_STATE/psql-sql"
exit 0
''',
    };
    fakes.forEach((name, body) => _writeExecutable(bin.path, name, body));
    pgTools.forEach((name, body) => _writeExecutable(pgbin.path, name, body));
  }

  void _writeExecutable(String dir, String name, String body) {
    final file = File('$dir/$name')..writeAsStringSync('#!/bin/sh\n$body');
    Process.runSync('chmod', ['+x', file.path]);
  }
}

/// Runs the installed hook the way git would: `sh <hook>` with the
/// fake toolchain on PATH. [pushExit] scripts the fake `git push`;
/// [hookEnv] adds env for the fakes (issue #497: `FAKE_GIT_BRANCH`
/// scripts the checked-out branch the hook's `git symbolic-ref --short
/// HEAD` lookup returns, `FAKE_GIT_HEAD=detached` scripts a detached
/// HEAD so the hook's env fallback runs). The hook's push target is
/// derived from git state at commit time, so a test that asserts a
/// specific branch must set these explicitly — never rely on the
/// parent environment leaking (it would invert the assertion).
Future<int> _runHook(
  _Harness h, {
  String pushExit = '0',
  Map<String, String> hookEnv = const {},
}) async {
  final result = await Process.run(
    '/bin/sh',
    ['${h.workspace.path}/.git/hooks/post-commit'],
    environment: {
      'PATH': '${h.bin.path}:${Platform.environment['PATH']!}',
      'HOME': '${h.root.path}/home',
      'FAKE_LOG': h.callLog.path,
      'FAKE_GIT_PUSH_EXIT': pushExit,
      ...hookEnv,
    },
  );
  return result.exitCode;
}

void main() {
  late _Harness h;

  // The whole file runs the embedded entrypoint under /bin/sh against the
  // `sh` fake toolchain (the container-side scripts, the chmod fixtures,
  // the `:` PATH) — the Linux-implementation internals the skip family
  // names (issue #539). The entrypoint itself is container-side Linux and
  // unchanged; only its test harness is POSIX. The whole body rides in a
  // [posixSkipGroup]: on a non-POSIX host the group is skipped outright
  // (a group-level skip never runs the body — the per-test
  // `markTestSkipped` in a setUp only marks the result, the body still
  // executes and crashes on `/bin/sh`).
  posixSkipGroup('the entrypoint under the sh fake toolchain', () {
    setUp(() {
      h = _Harness();
    });

    tearDown(() {
      h.dispose();
    });

    group('the installers (issue #94, spec §6.3)', () {
      test('npm ci when package-lock.json is present (first start)', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'package.json': '{}', 'package-lock.json': '{}'},
        );
        expect(r.exitCode, 0);
        expect(r.called('npm ci'), isTrue);
        expect(r.called('npm install'), isFalse);
      });

      test('npm install when there is no lockfile', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'package.json': '{}'},
        );
        expect(r.exitCode, 0);
        expect(r.called('npm ci'), isFalse);
        expect(r.called('npm install'), isTrue);
      });

      test('no package.json: no npm', () async {
        final r = await h.run(firstStart: true);
        expect(r.exitCode, 0);
        expect(r.called('npm'), isFalse);
      });

      test('composer install when composer.json is present', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'composer.json': '{}'},
        );
        expect(r.exitCode, 0);
        expect(r.called('composer install'), isTrue);
      });

      test('flutter pub get when pubspec.yaml is present', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'pubspec.yaml': 'name: x'},
        );
        expect(r.exitCode, 0);
        expect(r.called('flutter pub get'), isTrue);
      });

      test('an installer failure is non-fatal: log and continue', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'package.json': '{}', 'package-lock.json': '{}'},
          env: {'FAKE_NPM_EXIT': '1'},
        );
        expect(r.exitCode, 0, reason: 'a missing dep does not brick the orb');
        expect(r.stdout, contains('npm ci failed'));
        expect(r.called('opencode'), isTrue, reason: 'opencode still starts');
      });

      test(
        'the installers run once, at create: a wake does not re-run them',
        () async {
          final r = await h.run(
            firstStart: false,
            workspaceFiles: {'package.json': '{}', 'package-lock.json': '{}'},
          );
          expect(r.exitCode, 0);
          expect(r.called('npm'), isFalse);
          expect(r.called('composer'), isFalse);
          expect(r.called('flutter'), isFalse);
        },
      );
    });

    group('the local services (issue #94, spec §6.4)', () {
      test(
        'a declared local service starts on every start (create AND wake)',
        () async {
          final create = await h.run(
            firstStart: true,
            workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\n'},
          );
          expect(create.exitCode, 0);
          expect(
            create.called('pg_ctl'),
            isTrue,
            reason: 'postgres starts at create',
          );

          // The wake: the container restarts, the services are dead again, the
          // data volume persists.
          final wake = await h.run();
          expect(wake.exitCode, 0);
          expect(
            wake.called('pg_ctl'),
            isTrue,
            reason: 'postgres starts again on wake',
          );
          expect(
            h.callCount('initdb'),
            1,
            reason: 'initdb runs once: the data volume persists across starts',
          );
        },
      );

      test(
        'the service binds to 127.0.0.1 on the port the .env names',
        () async {
          final r = await h.run(
            firstStart: true,
            workspaceFiles: {
              '.env': 'PG_HOST=localhost\nPG_PORT=5543\nREDIS_HOST=127.0.0.1\nREDIS_PORT=6380\n',
            },
          );
          expect(r.exitCode, 0);
          expect(r.lastCallTo('pg_ctl'), contains("-p 5543"));
          expect(
            r.lastCallTo('pg_ctl'),
            contains("listen_addresses='127.0.0.1'"),
          );
          expect(r.lastCallTo('redis-server'), contains('--port 6380'));
          expect(r.lastCallTo('redis-server'), contains('--bind 127.0.0.1'));
        },
      );

      test('the conventional default port when the .env names none', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env': 'PG_HOST=127.0.0.1\nREDIS_HOST=::1\nTYPESENSE_HOST=localhost\nMAILHOG_HOST=127.0.0.1\n',
          },
        );
        expect(r.exitCode, 0);
        expect(r.lastCallTo('pg_ctl'), contains('-p 5432'));
        expect(r.lastCallTo('redis-server'), contains('--port 6379'));
        expect(r.lastCallTo('typesense-server'), contains('--api-port=8108'));
        expect(
          r.lastCallTo('typesense-server'),
          contains('--api-address=127.0.0.1'),
        );
        expect(
          r.lastCallTo('mailhog'),
          contains('--api-bind-addr 127.0.0.1:8025'),
        );
        expect(
          r.lastCallTo('mailhog'),
          contains('--ui-bind-addr 127.0.0.1:8025'),
        );
        expect(
          r.lastCallTo('mailhog'),
          contains('--smtp-bind-addr 127.0.0.1:1025'),
        );
      });

      test('a non-local host is logged and ignored', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'PG_HOST=db.internal.example.com\n'},
        );
        expect(r.exitCode, 0);
        expect(r.called('pg_ctl'), isFalse);
        expect(r.called('initdb'), isFalse);
        expect(r.stdout, contains('postgres: host'));
        expect(r.stdout, contains('not local'));
        expect(r.called('opencode'), isTrue, reason: 'the orb still boots');
      });

      test('an undeclared service is not started', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\n'},
        );
        expect(r.called('redis-server'), isFalse);
        expect(r.called('typesense-server'), isFalse);
        expect(r.called('mailhog'), isFalse);
      });

      test('.env.example files are never a declaration', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env.example': 'PG_HOST=127.0.0.1\nREDIS_HOST=localhost\n',
          },
        );
        expect(r.exitCode, 0);
        expect(r.called('pg_ctl'), isFalse);
        expect(r.called('redis-server'), isFalse);
        expect(r.stdout, isNot(contains('stage: health')));
      });

      test('a later .env file overrides an earlier one', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env': 'PG_HOST=127.0.0.1\n',
            '.env.local': 'PG_HOST=remote.example.com\n',
          },
        );
        expect(
          r.called('pg_ctl'),
          isFalse,
          reason: '.env.local wins: the host is not local',
        );
        expect(r.stdout, contains('not local'));
      });

      test(
        'service data lives on the data volume, not the workspace',
        () async {
          final r = await h.run(
            firstStart: true,
            workspaceFiles: {
              '.env': 'PG_HOST=127.0.0.1\nREDIS_HOST=localhost\n',
            },
          );
          expect(
            r.lastCallTo('initdb'),
            contains('-D ${h.data.path}/postgres'),
          );
          expect(
            r.lastCallTo('pg_ctl'),
            contains('-D ${h.data.path}/postgres'),
          );
          expect(
            r.lastCallTo('redis-server'),
            contains('--dir ${h.data.path}/redis'),
          );
        },
      );

      test('postgres is provisioned from the .env (role + database)', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env': 'PG_HOST=127.0.0.1\nPG_USER=appuser\nPG_PASSWORD=apppass\nPG_DB_NAME=appdb\n',
          },
        );
        expect(r.exitCode, 0);
        expect(r.called('psql'), isTrue);
        expect(h.psqlSql(), contains('CREATE ROLE "appuser" LOGIN'));
        expect(h.psqlSql(), contains("PASSWORD 'apppass'"));
        expect(
          h.psqlSql(),
          contains('CREATE DATABASE "appdb" OWNER "appuser"'),
        );
      });

      test('no PG_USER / PG_DB_NAME: no provisioning', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\n'},
        );
        expect(r.called('psql'), isFalse);
      });

      test('typesense is provisioned with the .env API key', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env': 'TYPESENSE_HOST=127.0.0.1\nTYPESENSE_API_KEY=tskey\n',
          },
        );
        expect(r.exitCode, 0);
        expect(r.lastCallTo('typesense-server'), contains('--api-key=tskey'));
        expect(
          r.lastCallTo('typesense-server'),
          contains('--data-dir=${h.data.path}/typesense'),
        );
      });

      test('an already-healthy service is not (re)started '
          '(health-check before start)', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\nREDIS_HOST=localhost\n'},
          env: {'FAKE_PG_HEALTHY_AFTER': '1'},
          stateFiles: {'redis-up': ''},
        );
        expect(r.exitCode, 0);
        expect(
          r.called('pg_ctl'),
          isFalse,
          reason: 'postgres was already healthy',
        );
        expect(r.called('initdb'), isFalse);
        expect(
          r.called('redis-server'),
          isFalse,
          reason: 'redis was already healthy',
        );
        expect(r.stdout, contains('postgres: already healthy'));
        expect(r.stdout, contains('redis: already healthy'));
      });
    });

    group('mysql, a container-local service (issue #860, spec §6.4)', () {
      // The mysql binaries ride the image (the #859 recipe puts the server +
      // clients on PATH, the /usr/local/mysql symlink and the mysql service
      // user in place); the entrypoint's job is the §6.4 service behavior:
      // declared by MYSQL_HOST (the port from MYSQL_PORT, else 3306), bound
      // to 127.0.0.1 in-container, data on the data volume, initialized once
      // across wakes, `mysqladmin ping` as the gate before opencode serves.

      test(
        'a declared local mysql starts on boot and passes the health gate',
        () async {
          final r = await h.run(
            firstStart: true,
            workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
          );
          expect(r.exitCode, 0);
          expect(r.stdout, contains('mysql: healthy'));
          expect(r.stdout, contains('[orb] stage: ready'));
          expect(r.called('opencode'), isTrue);
          // The gate ran before serving: a mysqladmin ping precedes the first
          // opencode call.
          final gateAt = r.calls.indexWhere((c) => c.startsWith('mysqladmin'));
          final serveAt = r.calls.indexWhere((c) => c.startsWith('opencode'));
          expect(gateAt, isNot(-1), reason: 'the gate command ran');
          expect(
            gateAt,
            lessThan(serveAt),
            reason: 'the gate precedes serving',
          );
        },
      );

      test(
        'the port comes from MYSQL_PORT, else the conventional 3306',
        () async {
          final declared = await h.run(
            firstStart: true,
            workspaceFiles: {'.env': 'MYSQL_HOST=localhost\nMYSQL_PORT=3399\n'},
          );
          expect(declared.exitCode, 0);
          // The server listens where the .env says — loopback in-container.
          expect(h.mysqlBound(), contains('port=3399'));
          expect(h.mysqlBound(), contains('bind=127.0.0.1'));

          // A wake whose .env names no port falls back to the default.
          final woken = await h.run(
            workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
          );
          expect(woken.exitCode, 0);
          expect(h.mysqlBound(), contains('port=3306'));
        },
      );

      test('a non-local host is logged and ignored', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'MYSQL_HOST=db.internal.example.com\n'},
        );
        expect(r.exitCode, 0);
        expect(r.called('mysqld'), isFalse);
        expect(
          r.called('mysqladmin'),
          isFalse,
          reason: 'not declared, not gated',
        );
        expect(r.stdout, contains('mysql: host'));
        expect(r.stdout, contains('not local'));
        expect(r.called('opencode'), isTrue, reason: 'the orb still boots');
      });

      test('a health-gate timeout fails the boot with the reason', () async {
        // The gate timeout is a named constant in the boot script (spec
        // §6.5); the test-local copy shortens it (the embedded file keeps
        // the ~30 s default).
        final script = OrbEmbedded.files['orb-entrypoint.sh']!.replaceFirst(
          'SERVICE_HEALTH_TIMEOUT_SECONDS=30',
          'SERVICE_HEALTH_TIMEOUT_SECONDS=1',
        );
        expect(script, contains('SERVICE_HEALTH_TIMEOUT_SECONDS=1'));
        final r = await h.run(
          firstStart: true,
          script: script,
          workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
          stateFiles: {'mysql-never': ''},
        );
        expect(
          r.exitCode,
          isNot(0),
          reason: 'the entrypoint exits non-zero: the boot fails',
        );
        expect(r.called('mysqld'), isTrue, reason: 'the start was attempted');
        expect(
          r.called('opencode'),
          isFalse,
          reason: 'opencode never starts behind an unhealthy service',
        );
        expect(r.stdout, contains('FATAL'));
        expect(r.stdout, contains('mysql'));
      });

      test(
        'data lives on the data volume; init is idempotent across wakes',
        () async {
          final create = await h.run(
            firstStart: true,
            workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
          );
          expect(create.exitCode, 0);
          // The datadir the initialization left is on the data volume...
          expect(
            Directory('${h.data.path}/mysql/mysql').existsSync(),
            isTrue,
            reason: 'the initialized datadir lives on the data volume',
          );
          // ...never the workspace.
          expect(
            Directory('${h.workspace.path}/mysql').existsSync(),
            isFalse,
            reason: 'the workspace carries no service data',
          );

          // The wake: the services are dead again, the data volume persists.
          // The real mysqld aborts --initialize on a datadir with files in it
          // (verified against 8.4.13), so a re-run of the initialization would
          // fail this boot — exit 0 proves the guard skipped it.
          final wake = await h.run();
          expect(wake.exitCode, 0);
          expect(wake.stdout, contains('mysql: healthy'));
          expect(
            h.callCount('mysqld --initialize-insecure'),
            1,
            reason: 'init runs once: the data volume persists across starts',
          );
        },
      );

      test('an already-healthy mysql is not (re)started '
          '(health-check before start)', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
          stateFiles: {'mysql-up': '', 'mysql-bound': 'port=3306\n'},
        );
        expect(r.exitCode, 0);
        expect(r.stdout, contains('mysql: already healthy'));
        expect(
          r.called('mysqld'),
          isFalse,
          reason: 'mysql was already healthy',
        );
      });
    });

    group('mysql provisioning from the .env (issue #861, spec §6.4)', () {
      // The #861 shape as the postgres family: the role + database the `.env`
      // names are provisioned — created only when missing, the password
      // re-asserted — after the health gate (the gate is the proof the
      // listener answers: the fake mysql client connects only to an up
      // server, as the real one does). The #860 init-only-if-empty guard
      // keeps the wake idempotent.

      test('mysql is provisioned from the .env (role + database)', () async {
        // The postgres heredoc's shape: CREATE ... IF NOT EXISTS creates
        // only when missing, the password is re-asserted, the role is
        // granted the database.
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env':
                'MYSQL_HOST=127.0.0.1\nMYSQL_USER=appuser\n'
                'MYSQL_PASSWORD=apppass\nMYSQL_DB_NAME=appdb\n',
          },
        );
        expect(r.exitCode, 0);
        expect(
          r.called('mysql '),
          isTrue,
          reason: 'the provisioning client ran',
        );
        expect(
          h.mysqlSql(),
          contains(
            "CREATE USER IF NOT EXISTS 'appuser'@'localhost' "
            "IDENTIFIED BY 'apppass'",
          ),
        );
        expect(h.mysqlSql(), contains('CREATE DATABASE IF NOT EXISTS `appdb`'));
        expect(
          h.mysqlSql(),
          contains(
            "GRANT ALL PRIVILEGES ON `appdb`.* "
            "TO 'appuser'@'localhost'",
          ),
        );
        expect(
          h.mysqlSql(),
          contains(
            "ALTER USER 'appuser'@'localhost' "
            "IDENTIFIED BY 'apppass'",
          ),
        );
      });

      test('no MYSQL_USER / MYSQL_DB_NAME: no provisioning', () async {
        // The postgres family's guard, mirrored: a declared service with no
        // role/database named is started as-is, nothing is provisioned.
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
        );
        expect(r.exitCode, 0);
        expect(r.called('mysql '), isFalse);
      });

      test(
        'the provisioning runs after the health gate, before serving',
        () async {
          // The gate is the proof the listener answers: mysqld's nohup
          // launch has no wait flag (the postgres family's pg_ctl -w start
          // does), so the provisioning client connects only after the gate —
          // the fake client refuses an un-up server, as the real one does.
          final r = await h.run(
            firstStart: true,
            workspaceFiles: {
              '.env':
                  'MYSQL_HOST=127.0.0.1\nMYSQL_USER=appuser\n'
                  'MYSQL_PASSWORD=apppass\nMYSQL_DB_NAME=appdb\n',
            },
          );
          expect(r.exitCode, 0);
          final gateAt = r.calls.indexWhere((c) => c.startsWith('mysqladmin'));
          final provisionAt = r.calls.indexWhere((c) => c.startsWith('mysql '));
          final serveAt = r.calls.indexWhere((c) => c.startsWith('opencode'));
          expect(gateAt, isNot(-1), reason: 'the gate ran');
          expect(provisionAt, isNot(-1), reason: 'the provisioning ran');
          expect(
            gateAt,
            lessThan(provisionAt),
            reason: 'the gate precedes the provisioning',
          );
          expect(
            provisionAt,
            lessThan(serveAt),
            reason: 'the provisioning precedes serving',
          );
        },
      );

      test(
        'the password is re-asserted on every start: the wake re-provisions, '
        'the init stays once',
        () async {
          final create = await h.run(
            firstStart: true,
            workspaceFiles: {
              '.env':
                  'MYSQL_HOST=127.0.0.1\nMYSQL_USER=appuser\n'
                  'MYSQL_PASSWORD=apppass\nMYSQL_DB_NAME=appdb\n',
            },
          );
          expect(create.exitCode, 0);
          expect(
            create.called('mysql '),
            isTrue,
            reason: 'the create provisioned',
          );

          // The wake: the services are dead again, the data volume persists.
          // The #860 init guard keeps the initialization to the empty datadir
          // (the fake mysqld aborts a re-run, so exit 0 proves the skip), and
          // the provisioning re-runs: re-asserting the same password is a
          // no-op, not an error — the wake stays idempotent.
          final wake = await h.run();
          expect(wake.exitCode, 0);
          expect(wake.stdout, contains('mysql: healthy'));
          expect(
            h.mysqlSql(),
            contains(
              "ALTER USER 'appuser'@'localhost' IDENTIFIED BY 'apppass'",
            ),
            reason:
                'the wake re-asserted the password — the fake state '
                'resets at every start, so this is the SQL of the wake',
          );
          expect(
            h.callCount('mysql '),
            2,
            reason: 'one provisioning per start: the create and the wake',
          );
          expect(
            h.callCount('mysqld --initialize-insecure'),
            1,
            reason: 'the init ran once: the data volume persists across starts',
          );
        },
      );

      test('a non-local mysql is not provisioned', () async {
        // The §6.4 local-host rule covers the provisioning too: a declared
        // service the orb does not serve in-container gets nothing created.
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {
            '.env':
                'MYSQL_HOST=db.internal.example.com\nMYSQL_USER=appuser\n'
                'MYSQL_PASSWORD=apppass\nMYSQL_DB_NAME=appdb\n',
          },
        );
        expect(r.exitCode, 0);
        expect(r.called('mysql '), isFalse);
        expect(r.stdout, contains('mysql: host'));
        expect(r.stdout, contains('not local'));
      });
    });

    group('the coherence rule (issue #862, spec #846)', () {
      // The image the orb was built from carries a service through the base
      // image (postgres, redis, typesense, mailhog) or the preset's
      // Catalogue recipe (mysql — #859's tarball): an image built without
      // the recipe does not carry it. An `.env` declaring a local service
      // the image lacks is incoherent with the image — the boot fails at
      // the services stage with the reason naming the service, before any
      // start attempt or the health gate (the health-gate philosophy: the
      // misconfiguration strikes at boot with the reason, never silently
      // at runtime). The harness's `absentBinaries` models the image that
      // does not carry the service (the fakes removed, the sandbox's own
      // toolchain off PATH); the assertions observe the boot's output only.

      test('a .env-declared mysql the image does not carry fails the boot with '
          'the reason named', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
          absentBinaries: {'mysqld', 'mysqladmin', 'mysql'},
        );
        expect(
          r.exitCode,
          isNot(0),
          reason: 'the entrypoint exits non-zero: the boot fails',
        );
        expect(
          r.stdout,
          contains(
            "FATAL: mysql is declared in the project's .env "
            'but the image does not carry it',
          ),
        );
        expect(r.stdout, contains('the image has no mysqld'));
        expect(r.called('mysqld'), isFalse, reason: 'no start was attempted');
        expect(r.called('mysqladmin'), isFalse, reason: 'the gate never ran');
        expect(r.called('opencode'), isFalse, reason: 'the orb never comes up');
        expect(
          r.stages,
          isNot(contains('health')),
          reason: 'the health gate is never reached',
        );
        expect(r.stages, isNot(contains('ready')));

        // Every start: a wake of the same incoherent orb fails the same
        // way — the rule is not create-only, so a wake can never come up
        // ready behind an incoherent `.env`.
        final wake = await h.run(
          absentBinaries: {'mysqld', 'mysqladmin', 'mysql'},
        );
        expect(wake.exitCode, isNot(0));
        expect(wake.stdout, contains('FATAL: mysql is declared'));
      });

      test(
        'the coherence failure is distinct from a service-start failure',
        () async {
          // The start-failure shape: the service IS in the image, the start
          // is attempted, the service never becomes healthy — the boot dies
          // at the gate with the gate's own reason.
          final h2 = _Harness();
          addTearDown(h2.dispose);
          final startScript = OrbEmbedded.files['orb-entrypoint.sh']!
              .replaceFirst(
                'SERVICE_HEALTH_TIMEOUT_SECONDS=30',
                'SERVICE_HEALTH_TIMEOUT_SECONDS=1',
              );
          final startFailure = await h2.run(
            firstStart: true,
            script: startScript,
            workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
            stateFiles: {'mysql-never': ''},
          );
          expect(startFailure.exitCode, isNot(0));
          expect(
            startFailure.called('mysqld'),
            isTrue,
            reason: 'the start was attempted',
          );
          expect(startFailure.stdout, contains('not healthy after'));

          // The coherence shape: the service is NOT in the image — no start
          // is attempted, the gate is never reached, and the reason is the
          // coherence's own, never the gate's.
          final absent = await h.run(
            firstStart: true,
            workspaceFiles: {'.env': 'MYSQL_HOST=127.0.0.1\n'},
            absentBinaries: {'mysqld', 'mysqladmin', 'mysql'},
          );
          expect(absent.exitCode, isNot(0));
          expect(
            absent.called('mysqld'),
            isFalse,
            reason: 'no start was attempted',
          );
          expect(
            absent.stdout,
            isNot(contains('mysql: starting')),
            reason: 'the start was never announced',
          );
          expect(absent.stdout, contains('FATAL: mysql is declared'));
          expect(
            absent.stdout,
            isNot(contains('not healthy after')),
            reason: "the reason is not the health gate's",
          );
        },
      );

      test('a .env-declared postgres the image does not carry fails the boot '
          'the same way', () async {
        // The rule covers every family, not only the preset services: the
        // postgres binaries live under the bindir pg_config resolves (the
        // family's own resolution), so an image whose bindir carries none
        // of them fails the boot with postgres named.
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\n'},
          absentBinaries: {'pg_isready', 'initdb', 'pg_ctl', 'psql'},
        );
        expect(r.exitCode, isNot(0));
        expect(
          r.stdout,
          contains(
            "FATAL: postgres is declared in the project's .env "
            'but the image does not carry it',
          ),
        );
        expect(r.called('initdb'), isFalse, reason: 'no start was attempted');
        expect(r.called('pg_ctl'), isFalse);
        expect(r.called('opencode'), isFalse);
      });

      test('a non-local declaration is not coherence-checked: the orb still '
          'boots', () async {
        // The rule binds the service the entrypoint would serve
        // in-container: a non-local host is logged and ignored (§6.4)
        // whatever the image carries — the remote database is the
        // project's own, never the orb's.
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'.env': 'MYSQL_HOST=db.internal.example.com\n'},
          absentBinaries: {'mysqld', 'mysqladmin', 'mysql'},
        );
        expect(r.exitCode, 0);
        expect(r.stdout, contains('mysql: host'));
        expect(r.stdout, contains('not local'));
        expect(r.stdout, isNot(contains('FATAL')));
        expect(r.called('opencode'), isTrue, reason: 'the orb still boots');
      });
    });

    group('the health gate (issue #94, spec §6.5)', () {
      test(
        'opencode starts only after every declared service is healthy',
        () async {
          final r = await h.run(
            firstStart: true,
            workspaceFiles: {
              '.env':
                  'PG_HOST=127.0.0.1\nPG_PORT=5543\nPG_USER=u\nPG_PASSWORD=p\nPG_DB_NAME=d\n'
                  'REDIS_HOST=localhost\nREDIS_PORT=6380\n'
                  'TYPESENSE_HOST=::1\nTYPESENSE_API_KEY=tskey\n'
                  'MAILHOG_HOST=127.0.0.1\n'
                  'MYSQL_HOST=127.0.0.1\n',
            },
          );
          expect(r.exitCode, 0);
          // The gate waited for every declared service...
          for (final service in [
            'postgres',
            'redis',
            'typesense',
            'mailhog',
            'mysql',
          ]) {
            expect(r.stdout, contains('$service: healthy'));
          }
          // ...and only then opencode started (after every service start).
          final opencodeAt = r.calls.indexOf(
            r.calls.firstWhere((c) => c.startsWith('opencode')),
          );
          for (final prefix in [
            'pg_ctl',
            'redis-server',
            'typesense-server',
            'mailhog',
            'mysqld',
          ]) {
            final at = r.calls.indexOf(
              r.calls.firstWhere((c) => c.startsWith(prefix)),
            );
            expect(
              at,
              lessThan(opencodeAt),
              reason: '$prefix must precede opencode',
            );
          }
          expect(r.lastCallTo('opencode'), contains('--port 4096'));
          expect(r.stdout, contains('[orb] stage: ready'));
        },
      );

      test(
        'a declared service that never becomes healthy fails the boot',
        () async {
          // The gate timeout is a named constant in the boot script (spec
          // §6.5); the test-local copy shortens it (the embedded file keeps
          // the ~30 s default).
          final script = OrbEmbedded.files['orb-entrypoint.sh']!.replaceFirst(
            'SERVICE_HEALTH_TIMEOUT_SECONDS=30',
            'SERVICE_HEALTH_TIMEOUT_SECONDS=1',
          );
          expect(script, contains('SERVICE_HEALTH_TIMEOUT_SECONDS=1'));
          final r = await h.run(
            firstStart: true,
            script: script,
            workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\n'},
            stateFiles: {'postgres-never': ''},
          );
          expect(
            r.exitCode,
            isNot(0),
            reason: 'the entrypoint exits non-zero: the boot fails',
          );
          expect(r.called('pg_ctl'), isTrue, reason: 'the start was attempted');
          expect(
            r.called('opencode'),
            isFalse,
            reason: 'opencode never starts behind an unhealthy service',
          );
          expect(r.stdout, contains('FATAL'));
          expect(r.stdout, contains('postgres'));
        },
      );

      test(
        'no declared services: no gate, opencode starts immediately',
        () async {
          final r = await h.run(
            firstStart: true,
            workspaceFiles: {'.env': 'APP_DEBUG=1\n'},
          );
          expect(r.exitCode, 0);
          expect(r.stdout, isNot(contains('stage: health')));
          expect(r.called('pg_isready'), isFalse);
          expect(r.called('opencode'), isTrue);
        },
      );
    });

    group('the boot stages (issue #94, spec §9.3/§9.4)', () {
      test('a first start streams the stages in order', () async {
        final r = await h.run(
          firstStart: true,
          workspaceFiles: {'package.json': '{}', '.env': 'PG_HOST=127.0.0.1\n'},
        );
        expect(r.stages, [
          'cloning',
          'installing',
          'services',
          'health',
          'shell',
          'ready',
        ]);
      });

      test('a wake streams no clone/install stages', () async {
        final r = await h.run(
          firstStart: false,
          workspaceFiles: {'.env': 'PG_HOST=127.0.0.1\n'},
        );
        expect(r.stages, ['services', 'health', 'shell', 'ready']);
      });

      test('a wake with no declared services skips the health stage', () async {
        final r = await h.run(firstStart: false);
        expect(r.stages, ['services', 'shell', 'ready']);
      });
    });

    group('the first-start path (issue #93, kept intact)', () {
      test('a first start clones, installs the hook, then boots', () async {
        // Since #497 the push branch is derived at commit time, so the
        // install-time hook body carries the derivation — `PUSH_BRANCH=` from
        // `git symbolic-ref --short HEAD`, with the `${ORB_BRANCH:-orb/${ORB_ID}}`
        // detached-HEAD fallback left literal — not a baked branch; the
        // resolved-branch behavior is asserted by the issue-#497 branch-contract
        // group. The derivation text is static, so a leaked ORB_BRANCH in the
        // parent environment cannot invert this assertion (it would only change
        // the fallback's value at commit time, which this test never observes):
        // the former ORB_BRANCH self-skip guard went away with the baked-shape
        // assertion it protected.
        final r = await h.run(firstStart: true);
        expect(r.exitCode, 0);
        expect(r.callsTo('git init').first, endsWith(h.workspace.path));
        final hook = File('${h.workspace.path}/.git/hooks/post-commit');
        final hookBody = hook.readAsStringSync();
        expect(hookBody, contains('PUSH_BRANCH='));
        expect(hookBody, contains('git symbolic-ref --short HEAD'));
        expect(r.called('opencode'), isTrue);
      });

      test(
        'a first start without a base checks out the remote default',
        () async {
          // The harness spawns the entrypoint with includeParentEnvironment
          // (default), so an ORB_BASE_BRANCH already exported in the parent
          // environment leaks into the fake container and steers the clone to
          // the seed branch instead of the remote default. That is a property
          // of the sandbox, not of the entrypoint: skip it there.
          if (Platform.environment.containsKey('ORB_BASE_BRANCH')) {
            markTestSkipped(
              'ORB_BASE_BRANCH is set in the parent environment and leaks '
              'into the fake container',
            );
            return;
          }
          // The fake git answers `symbolic-ref` with `origin/main` (the fake
          // default branch).
          final r = await h.run(firstStart: true);
          expect(r.exitCode, 0);
          expect(
            r.lastCallTo('git -C ${h.workspace.path} checkout'),
            contains('origin/main'),
          );
        },
      );

      test(
        'a seeded first start checks out the seed branch (ORB_BASE_BRANCH)',
        () async {
          // The seed (spec §3.3): the bridge passes the seed's branch; the
          // clone checks out the remote's branch tip, never the default.
          final r = await h.run(
            firstStart: true,
            env: {'ORB_BASE_BRANCH': 'orb/seedid'},
          );
          expect(r.exitCode, 0);
          expect(
            r.lastCallTo('git -C ${h.workspace.path} checkout'),
            contains('origin/orb/seedid'),
          );
        },
      );

      test(
        'the ssh known-hosts fallback seeds a container-local copy',
        () async {
          final r = await h.run(firstStart: false, knownHosts: false);
          expect(r.exitCode, 0);
          expect(r.called('ssh-keyscan'), isTrue);
          expect(
            File('${h.state.path}/orb-ssh/known_hosts').readAsStringSync(),
            contains('github.com'),
          );
        },
      );
    });

    group('the branch contract (issue #353, hardened by issue #497)', () {
      // The one branch per orb: the task names the branch (the bridge passes
      // ORB_BRANCH at `docker create`), and the post-commit hook pushes HEAD
      // to it — derived from git state at commit time (the checked-out
      // branch), using ORB_BRANCH (else `orb/<id>`) only as the detached-HEAD
      // fallback, so a stale ORB_BRANCH can no longer redirect a fresh orb's
      // first push to a stray branch. Every relevant variable is set
      // EXPLICITLY in the fake env (FAKE_GIT_BRANCH / FAKE_GIT_HEAD /
      // ORB_BRANCH / ORB_ID — both the entrypoint's env and the hook's: the
      // hook inherits the container's env in reality, and the harness
      // replaces the hook's env wholesale, so an explicit map is the only
      // faithful model), never left to the parent environment: the sandbox
      // leaks ORB_BRANCH into the fake container, and these tests assert the
      // checked-out branch wins, so an unset var would invert the assertion
      // rather than the sandbox skip saving it.

      test('a checked-out branch wins over a stale ORB_BRANCH env', () async {
        // The v1.0.0 #473 regression: a stale ORB_BRANCH/ORB_ID env redirected
        // a fresh orb's first push to a stray branch. The clone lands on the
        // checked-out branch (here 'v1/t497-post-commit-hook'); the hook must
        // push to THAT, not the stale env — the stale env is present in the
        // hook's env (the container's, as in reality), and the git-state
        // derivation must still win.
        const checkedOut = 'v1/t497-post-commit-hook';
        const stale = 'stale-branch-497';
        final r = await h.run(
          firstStart: true,
          env: {'ORB_BRANCH': stale, 'ORB_ID': 'testorb1'},
        );
        expect(r.exitCode, 0);
        final exit = await _runHook(
          h,
          hookEnv: {
            'FAKE_GIT_BRANCH': checkedOut,
            'ORB_BRANCH': stale,
            'ORB_ID': 'testorb1',
          },
        );
        expect(exit, 0);
        expect(
          h.callCount('git push origin HEAD:refs/heads/$checkedOut'),
          1,
          reason: 'the checked-out branch is the push target',
        );
        expect(
          h.callCount('git push origin HEAD:refs/heads/$stale'),
          0,
          reason: 'the stale env can no longer redirect the push',
        );
        expect(
          h.callCount('git push origin HEAD:refs/heads/orb/testorb1'),
          0,
          reason: 'nor the internal orb/<id> default',
        );
      });

      test(
        'a detached HEAD falls back to the env branch (ORB_BRANCH)',
        () async {
          // Detached HEAD (e.g. a fresh clone right after `checkout -f`, before
          // any commit): `git symbolic-ref --short HEAD` fails, so the hook
          // falls back to the env branch. This is the legitimate use of
          // ORB_BRANCH — as the detached-HEAD fallback, never as the primary
          // source.
          const envBranch = 't353-branch-contract';
          final r = await h.run(
            firstStart: true,
            env: {'ORB_BRANCH': envBranch, 'ORB_ID': 'testorb1'},
          );
          expect(r.exitCode, 0);
          final exit = await _runHook(
            h,
            hookEnv: {
              'FAKE_GIT_HEAD': 'detached',
              'ORB_BRANCH': envBranch,
              'ORB_ID': 'testorb1',
            },
          );
          expect(exit, 0);
          expect(
            h.callCount('git push origin HEAD:refs/heads/$envBranch'),
            1,
            reason: 'the detached-HEAD fallback pushes to the env branch',
          );
        },
      );

      test(
        'a detached HEAD with no ORB_BRANCH falls back to the orb/<id> default',
        () async {
          // The deepest fallback: detached HEAD and no env branch — the
          // internal `orb/<id>` default. Both env vars are set explicitly
          // (the container's env, as in reality): ORB_ID so the parent leak
          // (the sandbox leaks ORB_ID too) cannot change the target, and
          // ORB_BRANCH EMPTY to model "no ORB_BRANCH" — the runtime merges
          // the parent's environment into an explicit `environment:` map, so
          // an omitted var would leak the sandbox's ORB_BRANCH in and invert
          // the assertion; the hook's `:-` treats the empty value as unset,
          // exactly the state under test.
          final r = await h.run(firstStart: true, env: {'ORB_ID': 'testorb1'});
          expect(r.exitCode, 0);
          final exit = await _runHook(
            h,
            hookEnv: {
              'FAKE_GIT_HEAD': 'detached',
              'ORB_ID': 'testorb1',
              'ORB_BRANCH': '',
            },
          );
          expect(exit, 0);
          expect(
            h.callCount('git push origin HEAD:refs/heads/orb/testorb1'),
            1,
            reason: 'the internal orb/<id> default is the last fallback',
          );
        },
      );

      test(
        'a fresh first commit pushes to the task-named branch, verified',
        () async {
          // The AC's "no stray branch, push verified": on a fresh orb the
          // first commit lands on the task-named branch on the remote. The
          // clone checks out the remote's default branch (the entrypoint's
          // first-start checkout — the seed/default-branch logic the
          // first-start group tests); the first commit fires the hook, which
          // pushes HEAD to the checked-out branch (derived from git state).
          // The hook's env carries the container's ORB_BRANCH/ORB_ID, as in
          // reality — but the derivation must not need them. A passing push
          // clears any push-failed marker, so the push is verified.
          const taskBranch = 'v1/t497-post-commit-hook';
          final r = await h.run(
            firstStart: true,
            env: {'ORB_BRANCH': taskBranch, 'ORB_ID': 'testorb1'},
          );
          expect(r.exitCode, 0);
          // The clone checked out the remote's default branch (the fake git
          // answers the default-branch lookup with `origin/main`).
          expect(
            r.lastCallTo('git -C ${h.workspace.path} checkout'),
            contains('origin/main'),
            reason: 'the clone checks out the default branch',
          );
          // No push-failed marker before the first commit.
          final marker = File('${h.state.path}/push-failed');
          expect(marker.existsSync(), isFalse);
          // The first commit fires the hook (the fake git is on PATH when the
          // hook runs); the push lands on the checked-out branch.
          final exit = await _runHook(
            h,
            hookEnv: {
              'FAKE_GIT_BRANCH': taskBranch,
              'ORB_BRANCH': taskBranch,
              'ORB_ID': 'testorb1',
            },
          );
          expect(exit, 0, reason: 'a verified push exits 0');
          expect(
            h.callCount('git push origin HEAD:refs/heads/$taskBranch'),
            1,
            reason: 'the first commit pushes to the checked-out branch',
          );
          // The push verified: the marker is (still) absent.
          expect(marker.existsSync(), isFalse, reason: 'the push verified');
        },
      );
    });

    group('the staged gh credentials (issue #120)', () {
      test('a staged gh config redirects gh: GH_CONFIG_DIR is exported and '
          'baked into the hook', () async {
        // The bridge staged the container-local gh credentials before the
        // start (the state dir mount carries them, host-authoritative).
        Directory('${h.state.path}/gh').createSync(recursive: true);
        File('${h.state.path}/gh/hosts.yml').writeAsStringSync(
          'github.com:\n    users:\n        u:\n            oauth_token: t\n'
          '    user: u\n',
        );
        final r = await h.run(firstStart: true);
        expect(r.exitCode, 0);
        // opencode (and every shell it spawns — the hook, the agent's gh)
        // inherits the config dir pointing at the staged credentials.
        expect(
          r.lastCallTo('opencode'),
          contains('ghconfig=${h.state.path}/gh'),
        );
        // The hook carries it too: a hook run outside opencode's shell
        // still finds the credentials.
        final hook = File('${h.workspace.path}/.git/hooks/post-commit');
        expect(hook.readAsStringSync(), contains('GH_CONFIG_DIR'));
        expect(hook.readAsStringSync(), contains('${h.state.path}/gh'));
      });

      test(
        'no staged gh config: gh keeps the default (mounted) config',
        () async {
          // The harness spawns the entrypoint with includeParentEnvironment
          // (default), so a GH_CONFIG_DIR already exported in the parent
          // environment leaks into the fake container and is picked up as the
          // "staged" config — the default-config assertion then fails. That is
          // a property of the sandbox, not of the entrypoint: skip it there.
          if (Platform.environment.containsKey('GH_CONFIG_DIR')) {
            markTestSkipped(
              'GH_CONFIG_DIR is set in the parent environment and leaks into '
              'the fake container',
            );
            return;
          }
          // A host whose gh config is self-sufficient (or has no token at
          // all): nothing is staged, nothing is redirected — the §4 mount
          // stays the surface.
          final r = await h.run(firstStart: true);
          expect(r.exitCode, 0);
          expect(r.lastCallTo('opencode'), contains('ghconfig=unset'));
          final hook = File('${h.workspace.path}/.git/hooks/post-commit');
          expect(hook.readAsStringSync(), isNot(contains('GH_CONFIG_DIR')));
        },
      );
    });

    group('the shell probe (issue #149, spec §6.8)', () {
      /// The probe records through the shell it runs (the image's `sh`, on the
      /// PATH — the harness's fake): the call log line is
      /// `sh -c printf ok` (the fake logs its whole argv, joined).
      const probe = 'sh -c printf ok';

      test('the probe runs a smoke command before opening opencode', () async {
        final r = await h.run(firstStart: true);
        expect(r.exitCode, 0);
        expect(r.called(probe), isTrue, reason: 'the probe ran');
        // It precedes the serve: an orb whose agent has no shell is never
        // offered as a workspace.
        final probeAt = r.calls.indexWhere((c) => c.startsWith(probe));
        final serveAt = r.calls.indexWhere((c) => c.startsWith('opencode'));
        expect(probeAt, lessThan(serveAt));
        expect(r.stdout, contains('shell: usable'));
        // The stage streams so the card can show it while preparing.
        expect(r.stages, contains('shell'));
        expect(r.stages.last, 'ready');
      });

      test('no usable shell: the boot fails with the reason, opencode never '
          'serves', () async {
        // A shell that exists but cannot execute the command: exactly the
        // silent shell-less orb the ticket reported.
        final r = await h.run(firstStart: true, env: {'FAKE_SH_EXIT': '127'});
        expect(r.exitCode, isNot(0));
        expect(
          r.called('opencode'),
          isFalse,
          reason: 'a shell-less orb must not come up ready',
        );
        expect(r.stdout, contains('FATAL: no usable shell'));
        expect(r.stdout, contains("sh -c 'printf ok'"));
        expect(r.stages, isNot(contains('ready')));
      });

      test('a failed probe leaves the no-shell marker on the state mount, a '
          'passing one clears it', () async {
        final failed = await h.run(
          firstStart: true,
          env: {'FAKE_SH_EXIT': '127'},
        );
        expect(failed.exitCode, isNot(0));
        final marker = File('${h.state.path}/no-shell');
        expect(marker.existsSync(), isTrue);
        expect(marker.readAsStringSync(), contains("sh -c 'printf ok'"));

        // The next boot passes: the marker is gone (it describes this boot,
        // like push-failed).
        final passed = await h.run(firstStart: false);
        expect(passed.exitCode, 0);
        expect(marker.existsSync(), isFalse);
      });

      test('a missing shell binary fails the boot the same way', () async {
        final r = await h.run(
          firstStart: true,
          env: {'ORB_PROBE_SHELL': '/bin/nosuchshell'},
        );
        expect(r.exitCode, isNot(0));
        expect(r.called('opencode'), isFalse);
        expect(r.stdout, contains('FATAL: no usable shell'));
        expect(r.stdout, contains('/bin/nosuchshell'));
      });

      test('the probe runs on every start (create AND wake)', () async {
        final create = await h.run(firstStart: true);
        expect(create.called(probe), isTrue, reason: 'the create');
        final wake = await h.run(firstStart: false);
        expect(wake.called(probe), isTrue, reason: 'the wake');
      });
    });

    group('the post-commit push marker (issue #120)', () {
      test(
        'a failed push marks the state dir and still fails the hook',
        () async {
          // Since #497 the marker names the push target through the literal
          // `${PUSH_BRANCH}` placeholder (the hook evaluates it at commit
          // time), not a baked branch name — and the only consumer of the
          // marker is its EXISTENCE (`orb_state_machine.pushFailed`), which
          // this test keeps asserting. The placeholder text is static, so a
          // leaked ORB_BRANCH in the parent environment cannot invert this
          // assertion: the former ORB_BRANCH self-skip guard went away with
          // the baked-shape assertion it protected.
          final r = await h.run(firstStart: true);
          expect(r.exitCode, 0);
          final marker = File('${h.state.path}/push-failed');
          expect(marker.existsSync(), isFalse);

          final exit = await _runHook(h, pushExit: '1');
          // The hook still reports the failure to the committing agent.
          expect(exit, isNot(0));
          // And the bridge-readable marker exists and names the push-target
          // placeholder (the resolved branch is the hook's own output). The
          // raw string keeps `${...}` literal (no Dart interpolation).
          expect(marker.existsSync(), isTrue);
          expect(marker.readAsStringSync(), contains(r'${PUSH_BRANCH}'));
        },
      );

      test('a successful push after a failure clears the marker', () async {
        final r = await h.run(firstStart: true);
        expect(r.exitCode, 0);
        final marker = File('${h.state.path}/push-failed');
        await _runHook(h, pushExit: '1');
        expect(marker.existsSync(), isTrue);

        expect(await _runHook(h, pushExit: '0'), 0);
        expect(marker.existsSync(), isFalse);
      });
    });
  }); // posixSkipGroup
}
