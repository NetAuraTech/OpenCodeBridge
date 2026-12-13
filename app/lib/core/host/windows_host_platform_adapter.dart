/// The Windows host-platform adapter (issue #537, spec #536): the basic
/// Windows implementation of the [HostPlatformAdapter] contract. Windows has
/// no signals, so the lifecycle is expressed as terminate-then-force through
/// [Process.killPid] semantics (the signal argument is ignored; the call
/// force-terminates); the home directory is the user profile; the PATH
/// lookup is `where`; the browser opener hands the URL to the shell; and
/// making-executable is a no-op (Windows executables carry no executable
/// bit — the existing "no chmod on PATH" fallback pattern is the precedent).
///
/// The port-holder resolution and the archive handling are the phase-2
/// surfaces (ticket #543 and the sibling Windows-binary ticket own their
/// Windows implementations); the contract members exist so the domains depend
/// on the seam, not on the platform.
library;

import 'dart:io';

import 'host_platform_adapter.dart';

/// The Windows implementation of the [HostPlatformAdapter] contract: the
/// basic Windows host (ticket #537's scope) — user-profile home,
/// terminate-then-force termination, `where` lookup, shell browser opener,
/// no-op chmod.
class WindowsHostPlatformAdapter implements HostPlatformAdapter {
  /// The Windows adapter for the real host. [profile] overrides the user
  /// profile directory (tests inject a fake; production reads
  /// `USERPROFILE`). [path] overrides the PATH the lookup searches (issue
  /// #592: the fixture-driven tests script the npm-shaped PATH the real
  /// `where` then resolves). [environment] overrides the process environment
  /// (issue #621: the tests script `LOCALAPPDATA` /
  /// `PROCESSOR_ARCHITECTURE` without one).
  // The parameters are public (`profile`, `path`, `environment`), the fields
  // private, so an initializing formal would rename the public parameters —
  // the lint's suggestion does not apply.
  WindowsHostPlatformAdapter({
    String? profile,
    String? path,
    Map<String, String>? environment,
  })
    // ignore: prefer_initializing_formals
    : _profile = profile,
       // ignore: prefer_initializing_formals
       _path = path,
       // ignore: prefer_initializing_formals
       _environment = environment;

  final String? _profile;

  @override
  String get homeDirectory =>
      _profile ?? _env['USERPROFILE'] ?? _profileFallback();

  /// The process environment the facts read (the injected map in the tests,
  /// the real one otherwise).
  Map<String, String> get _env => _environment ?? Platform.environment;

  final Map<String, String>? _environment;

  @override
  String get dataDirectory {
    // The LOCALAPPDATA fact with its existing fallback (issue #621): the
    // `%LOCALAPPDATA%` env var, else the profile's `AppData\Local` join.
    final localAppData = _env['LOCALAPPDATA'];
    if (localAppData != null) return localAppData;
    return '$homeDirectory\\AppData\\Local';
  }

  @override
  HostArchitecture get architecture {
    // The existing per-OS resolution (issue #542's `PROCESSOR_ARCHITECTURE`
    // read — Windows has no `uname`): the common default wins over anything
    // unknown.
    switch ((_env['PROCESSOR_ARCHITECTURE'] ?? '').toUpperCase()) {
      case 'ARM64':
        return HostArchitecture.arm64;
      default: // AMD64 / X64 and anything unknown: the common default.
        return HostArchitecture.amd64;
    }
  }

  /// The profile fallback when `USERPROFILE` is unset: the drive-root
  /// convention today's Linux adapter uses for a missing `HOME`.
  String _profileFallback() {
    final drive = Platform.environment['SystemDrive'];
    return drive == null ? '\\' : '$drive\\';
  }

  @override
  Future<bool> terminatePid(int pid) => _killPid(pid);

  @override
  Future<bool> forceKillPid(int pid) => _killPid(pid);

  /// Windows has no signals: [Process.killPid] ignores the signal argument
  /// and force-terminates the pid. The terminate step and the force step are
  /// the same call — the lifecycle's graceful attempt is the child handle's
  /// own `kill()` (the supervisor's `TunnelProcess.kill()` /
  /// `OpencodeChild.kill()`), and the pid-based escalation lands here.
  Future<bool> _killPid(int pid) async {
    try {
      return Process.killPid(pid);
    } catch (_) {
      return false;
    }
  }

  @override
  bool isPidAlive(int pid) {
    // The Windows liveness check: `tasklist` filters on the pid and prints
    // an information line ("No tasks are running…") when no task matches.
    // The CSV data row is `"Image Name","PID","Session Name","Session#",
    // "Mem Usage"` (issue #599's Windows leg: reading the row's LAST cell
    // read the memory column — a live process reported dead on every real
    // Windows host). The pid cell is compared exactly, not as a substring
    // (a `contains` would match pid 12 inside "2123").
    try {
      final result = Process.runSync('tasklist', [
        '/FI',
        'PID eq $pid',
        '/NH',
        '/FO',
        'CSV',
      ]);
      if (result.exitCode != 0) return false;
      final out = result.stdout.toString();
      if (out.contains('No tasks are running')) return false;
      final rowPid = _firstDataRowPid(out);
      return rowPid == '$pid';
    } catch (_) {
      return false;
    }
  }

  /// The pid cell of the first data row of the `tasklist` CSV output — the
  /// row's **second** cell (Image Name, PID, Session Name, Session#, Mem
  /// Usage), `null` when there is no data row. Pinned on its own so the
  /// column position is a tested fact, not a guess about the row's tail.
  String? _firstDataRowPid(String csv) {
    for (final cells in _firstDataRowCells(csv)) {
      return cells.length >= 2 ? cells[1] : null;
    }
    return null;
  }

  /// The cells of the first data row (the header row — the one whose first
  /// cell is `Image Name` — is skipped), `null`-yielding when there is none.
  Iterable<List<String>> _firstDataRowCells(String csv) => csv
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .map(
        (row) =>
            row.split(',').map((c) => c.replaceAll('"', '').trim()).toList(),
      )
      .where((cells) {
        final first = cells.firstOrNull;
        return first != null && first.isNotEmpty && first != 'Image Name';
      });

  @override
  bool processHasIdentity(int pid, HostProcessIdentity identity) {
    // The basic Windows classification (ticket #543 refines it on the
    // Windows CI job): the process image name from `tasklist`'s CSV output.
    try {
      final result = Process.runSync('tasklist', [
        '/FI',
        'PID eq $pid',
        '/NH',
        '/FO',
        'CSV',
      ]);
      if (result.exitCode != 0) return false;
      final image = _firstCsvCell(result.stdout.toString(), skipHeader: true);
      if (image == null) return false;
      final base = image.replaceAll('.exe', '').toLowerCase();
      return switch (identity) {
        HostProcessIdentity.cloudflared =>
          base == 'cloudflared' || base.startsWith('cloudflared-'),
        HostProcessIdentity.opencode =>
          base == 'opencode' || base.startsWith('opencode-'),
        HostProcessIdentity.other => false,
      };
    } catch (_) {
      return false;
    }
  }

  /// The first non-empty cell of the first data row of [csv] (the `tasklist`
  /// CSV shape: a header row, then one row per task).
  String? _firstCsvCell(String csv, {required bool skipHeader}) {
    final rows = csv
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty);
    for (final row in rows) {
      final cells = row.split(',').map((c) => c.replaceAll('"', '').trim());
      final first = cells.firstOrNull;
      if (first == null || first.isEmpty) continue;
      if (skipHeader && first == 'Image Name') continue;
      return first;
    }
    return null;
  }

  @override
  bool isCloudflaredProcess(int pid) =>
      processHasIdentity(pid, HostProcessIdentity.cloudflared);

  @override
  Future<PortHolder?> resolvePortHolder(int port) async {
    // The basic Windows resolution (ticket #543 owns the full
    // `Get-NetTCPConnection` surface on the Windows CI job): the listening
    // pid through the OS, classified through [processHasIdentity].
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        '(Get-NetTCPConnection -LocalPort $port -State Listen '
            '-ErrorAction SilentlyContinue | '
            'Select-Object -First 1 -ExpandProperty OwningProcess)',
      ]);
      if (result.exitCode != 0) return null;
      final pid = int.tryParse(result.stdout.toString().trim());
      if (pid == null || pid <= 0) return null;
      return PortHolder(
        pid: pid,
        isCloudflared: processHasIdentity(pid, HostProcessIdentity.cloudflared),
      );
    } catch (_) {
      return null;
    }
  }

  /// The PATH the lookup searches: [path] when the tests inject a fixture,
  /// the process PATH otherwise (the seam mirrors
  /// `resolveHostOpencodeCli`'s `environment:`, issue #592).
  final String? _path;

  @override
  Future<String?> findOnPath(String executable) async {
    // The ticket's Windows PATH lookup: `where` (the sound module's inline
    // `where`/`which` branch folds into this seam).
    try {
      final result = await Process.run(
        'where',
        [executable],
        // The injected fixture PATH rides the child's environment (the
        // merge keeps the rest of the process environment — passing a map
        // to Process.run replaces it).
        environment: _path == null
            ? null
            : {...Platform.environment, 'PATH': _path},
      );
      if (result.exitCode != 0) return null;
      return spawnablePathHit(
        result.stdout
            .toString()
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> makeExecutable(String path) async {
    // No-op: Windows executables carry no executable bit (the existing
    // "no chmod on PATH" fallback pattern is the precedent).
  }

  @override
  Future<void> extractArchiveMember(
    String archive,
    String member,
    File target,
  ) async {
    // The Windows release artifacts are plain executables (ticket #542's
    // surface); the tar.gz extraction is the Linux path. The contract member
    // exists so the domains depend on the seam, not the platform.
    throw UnsupportedError(
      'archive extraction is not supported on the Windows host adapter',
    );
  }

  @override
  Future<void> openBrowser(Uri url) async {
    // The shell's default opener: `cmd /c start` hands the URL to the
    // registered handler (the url_launcher external-application path also
    // supports Windows; the adapter owns the desktop-opener fact).
    final process = await Process.start('cmd', browserOpenArgv(url));
    await process.exitCode;
  }
}

/// The extensions `CreateProcess` can actually run — the ones a PATH hit is
/// worth returning (issue #592). `.ps1` is deliberately absent: npm ships one
/// next to the `.cmd`, and a direct spawn of it fails the same way the
/// extension-less shim does.
const List<String> _spawnableExtensions = ['.exe', '.cmd', '.bat'];

/// Picks the **spawnable** candidate from `where`'s multi-line output
/// (issue #592). An npm-installed CLI puts the extension-less POSIX shim
/// (`<npm>\opencode`) first, and `dart:io` cannot run it — CreateProcess
/// refuses it with "%1 is not a valid Win32 application" — so taking `where`'s
/// first line picked the broken candidate on every npm-installed CLI (the
/// case-4 opencode boot died on it). The rule keeps `where`'s own order and
/// only drops the unspawnable hits: the first line carrying an executable
/// extension (`.exe`/`.cmd`/`.bat`) wins, and the bare first line stays the
/// fallback when none does. Keeping the host's order is what preserves the
/// lookups that already resolve a real binary first (`git` → `git.exe`,
/// `docker` → `docker.exe`) while the npm-shaped PATH — shim, then `.cmd`,
/// then a stale `.exe` — resolves npm's wrapper.
/// A pure string decision over the recorded `where` output, so the shape is
/// pinned on any host; the real spawn runs on the `windows-latest` leg.
String? spawnablePathHit(Iterable<String> lines) {
  for (final line in lines) {
    final lower = line.toLowerCase();
    if (_spawnableExtensions.any(lower.endsWith)) return line;
  }
  return lines.firstOrNull;
}

/// The `cmd /c start` argv that opens [url] in the default browser, with the
/// URL quoted for the shell: an unquoted URL would hand `&`, `|`, `>` — which
/// legal URLs carry (query strings, fragments) — to cmd as metacharacters.
/// The empty title argument is the `start` command's window-title slot; the
/// quoted URL survives Dart's own argument quoting to cmd, which strips the
/// outer quotes and passes the URL to the registered handler. Public for the
/// tests (the argv shape is assertable on any host).
List<String> browserOpenArgv(Uri url) => [
  '/c',
  'start',
  '',
  '"${url.toString()}"',
];
