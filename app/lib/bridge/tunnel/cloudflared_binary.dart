import 'dart:io';

import '../../../core/host/host_path_join.dart';
import '../../../core/host/host_platform_adapter.dart';
import '../../../core/host/host_platform_adapter_selector.dart';

/// The app-managed cloudflared binary (ADR-0002): a pinned version,
/// downloaded into the app's own directory, updated with the app.
///
/// Pinning is the update mechanism: bump [pinnedVersion] in the app source,
/// and the next app start re-downloads the binary. `--no-autoupdate` is
/// always passed at spawn (see `TunnelSupervisor`) — cloudflared's 24 h
/// self-update is incompatible with child supervision and pinning.
///
/// On a Windows host (issue #542, spec #536) the pinned **Windows** release
/// artifact installs instead of the Linux binary: `cloudflared-windows-<arch>.exe`
/// — a raw executable (no archive, no extractor) — into the app data
/// directory under the user profile, and making-executable is a no-op (the
/// Windows adapter's `makeExecutable`; Windows executables carry no
/// executable bit).
class CloudflaredBinary {
  CloudflaredBinary({
    Directory? dir,
    Future<String> Function()? resolveArch,
    Future<void> Function(Uri url, File target)? downloader,
    Future<void> Function(String path)? makeExecutable,
    HostPlatformAdapter? host,
    bool? windows,
  }) : _windows = windows ?? Platform.isWindows,
       dir =
           dir ??
           CloudflaredBinary._hostDir(host, windows ?? Platform.isWindows),
       _resolveArch = resolveArch ?? CloudflaredBinary._hostArch,
       _downloader = downloader ?? CloudflaredBinary._download,
       _makeExecutable = makeExecutable ?? _chmodWith(host);

  /// The executable-bit setter the adapter provides (issue #537): the
  /// per-OS making-executable (Linux `chmod 755`, Windows no-op). `null`
  /// keeps the historical `chmod` default.
  static Future<void> Function(String) _chmodWith(HostPlatformAdapter? host) =>
      host == null ? CloudflaredBinary._chmod : host.makeExecutable;

  /// The pinned cloudflared version, updated with the app.
  static const String pinnedVersion = '2026.10.7';

  static const String _fileName = 'cloudflared';
  static const String _versionFileName = 'version';

  /// Whether this install targets a Windows host: the running OS by default,
  /// the injected [windows] flag for the tests (Windows-shaped assertions on
  /// Linux, the spec's "developing on Linux is a first-class constraint").
  final bool _windows;

  /// Where the binary lives: the app's own data directory.
  final Directory dir;

  final Future<String> Function() _resolveArch;
  final Future<void> Function(Uri url, File target) _downloader;
  final Future<void> Function(String path) _makeExecutable;

  /// The installed binary, after making sure the pinned version is present
  /// (downloading it first when missing or outdated).
  Future<File> ensure() async {
    final binaryName = _binaryFileName;
    final binary = File(joinUnderHome(dir.path, binaryName));
    final versionFile = File(joinUnderHome(dir.path, _versionFileName));
    if (binary.existsSync() && await _readPinned(versionFile)) {
      return binary;
    }
    final arch = await _resolveArch();
    // The release tag carries no `v` prefix (cloudflared tags are the bare
    // calendar version, e.g. 2026.10.7). The Windows asset is the raw
    // `cloudflared-windows-<arch>.exe` (issue #542): no archive, no
    // extractor — the download is the install.
    final url = Uri.parse(releaseUrl(arch, windows: _windows));
    await dir.create(recursive: true);
    final tmp = File(joinUnderHome(dir.path, '$binaryName.download'));
    try {
      await _downloader(url, tmp);
      await _makeExecutable(tmp.path);
      await tmp.rename(binary.path);
      await versionFile.writeAsString(pinnedVersion);
    } catch (e) {
      try {
        await tmp.delete();
      } catch (_) {
        // The temp file already does not exist.
      }
      if (e is CloudflaredBinaryError) rethrow;
      throw CloudflaredBinaryError('the cloudflared download failed: $e');
    }
    return binary;
  }

  /// Whether the installed binary already carries [pinnedVersion].
  Future<bool> _readPinned(File versionFile) async {
    try {
      return await versionFile.readAsString() == pinnedVersion;
    } catch (_) {
      return false;
    }
  }

  /// The GitHub release asset URL for [arch]: the Linux raw binary
  /// (`cloudflared-linux-<arch>`), the Windows raw executable
  /// (`cloudflared-windows-<arch>.exe` — issue #542). The tag carries no
  /// `v` prefix (cloudflared tags are the bare calendar version).
  static String releaseUrl(String arch, {required bool windows}) =>
      'https://github.com/cloudflare/cloudflared/releases/download/'
      '$pinnedVersion/'
      '${windows ? 'cloudflared-windows-$arch.exe' : 'cloudflared-linux-$arch'}';

  /// The installed binary's file name, per host: `cloudflared.exe` on
  /// Windows (the executable suffix the process identity and the PATH
  /// lookup carry), `cloudflared` elsewhere.
  String get _binaryFileName => _windows ? '$_fileName.exe' : _fileName;

  /// The app's own data directory (per-user, owned by the app). [host] is
  /// the host-platform adapter (issue #537) the home resolves through; when
  /// absent, the ambient adapter (issue #605, the #596 pattern) — never the
  /// raw `$HOME` env read. On Windows the data root is the profile's
  /// `AppData\Local` (`%LOCALAPPDATA%`), not the XDG data home.
  static Directory _hostDir(HostPlatformAdapter? host, bool windows) {
    final home = (host ?? hostPlatformAdapter()).homeDirectory;
    if (windows) {
      // The injected adapter wins over the process environment (issue
      // #542): the fake-driven tests script the profile, and the
      // composition root injects the real adapter — reading the process
      // `LOCALAPPDATA` ahead of an injected home made the fake lose to
      // the runner's own profile. The ambient (no-adapter) resolution keeps
      // reading the process environment, as before.
      final base = host == null
          ? (Platform.environment['LOCALAPPDATA'] ??
                joinUnderHome(home, 'AppData/Local'))
          : joinUnderHome(home, 'AppData/Local');
      return Directory(joinUnderHome(base, 'opencodebridge/cloudflared'));
    }
    final dataHome =
        Platform.environment['XDG_DATA_HOME'] ??
        joinUnderHome(home, '.local/share');
    return Directory(joinUnderHome(dataHome, 'opencodebridge/cloudflared'));
  }

  /// The host CPU architecture, as the release asset names it (Linux:
  /// `amd64`/`arm64`/`armhf`; Windows: `amd64`/`arm64` via
  /// `PROCESSOR_ARCHITECTURE` — issue #542).
  static Future<String> _hostArch() async {
    if (Platform.isWindows) return resolveWindowsArch();
    try {
      final result = await Process.run('uname', ['-m']);
      if (result.exitCode == 0) {
        switch (result.stdout.toString().trim()) {
          case 'x86_64':
            return 'amd64';
          case 'aarch64':
            return 'arm64';
          case 'armv7l':
            return 'armhf';
        }
      }
    } catch (_) {
      // Fall through to the common default.
    }
    return 'amd64';
  }

  /// The Windows CPU architecture, as the cloudflared Windows release asset
  /// names it (`amd64` / `arm64`): `PROCESSOR_ARCHITECTURE` from the host
  /// environment (issue #542's seam — the Linux [_hostArch] shells out to
  /// `uname`, Windows has none).
  static Future<String> resolveWindowsArch() async {
    switch ((Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '')
        .toUpperCase()) {
      case 'ARM64':
        return 'arm64';
      default: // AMD64 / X64 and anything unknown: the common default.
        return 'amd64';
    }
  }

  /// The default executable-bit setter: `chmod 755` (the app-managed binary
  /// lives on Linux; Dart's `File` exposes no permissions API). On Windows
  /// the adapter's no-op replaces it (issue #542).
  static Future<void> _chmod(String path) async {
    final result = await Process.run('chmod', ['755', path]);
    if (result.exitCode != 0) {
      throw CloudflaredBinaryError('could not make the binary executable');
    }
  }

  /// The default downloader: stream the release asset to [target].
  static Future<void> _download(Uri url, File target) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(url);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw CloudflaredBinaryError(
          'download failed (HTTP ${response.statusCode})',
        );
      }
      final sink = File(target.path).openWrite();
      await response.pipe(sink);
      await sink.close();
    } finally {
      client.close(force: true);
    }
  }
}

/// The cloudflared binary could not be made available (download failure,
/// network down, …).
class CloudflaredBinaryError implements Exception {
  const CloudflaredBinaryError(this.message);

  final String message;

  @override
  String toString() => 'CloudflaredBinaryError: $message';
}
