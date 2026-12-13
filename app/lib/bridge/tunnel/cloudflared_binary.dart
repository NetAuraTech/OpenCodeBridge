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
       dir = dir ?? CloudflaredBinary._hostDir(host),
       _resolveArch = resolveArch ?? (() => _hostArch(host)),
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

  /// The app's own data directory (per-user, owned by the app): the
  /// adapter's data-dir fact (issue #621 — the XDG data home on Linux, the
  /// `LOCALAPPDATA` profile fact on Windows, the raw reads living in the
  /// per-OS adapters) with the app's own suffix. When no adapter is
  /// injected, the ambient adapter (issue #605, the #596 pattern) — never a
  /// raw `Platform.environment` read in the resolver.
  static Directory _hostDir(HostPlatformAdapter? host) {
    final dataDirectory = (host ?? hostPlatformAdapter()).dataDirectory;
    return Directory(
      joinUnderHome(dataDirectory, 'opencodebridge/cloudflared'),
    );
  }

  /// The host CPU architecture as the release asset names it (issue #621):
  /// the adapter's arch fact (the Linux `uname -m` shell-out, the Windows
  /// `PROCESSOR_ARCHITECTURE` read — the raw reads live in the per-OS
  /// adapters), mapped to this resolver's asset vocabulary.
  static Future<String> _hostArch(HostPlatformAdapter? host) async =>
      assetArch((host ?? hostPlatformAdapter()).architecture);

  /// The [HostArchitecture] as the cloudflared release asset names it:
  /// `amd64` / `arm64` / `armhf` (issue #542's asset names — the x86_64
  /// spelling is the one place the two binary resolvers' vocabularies
  /// differ, so the mapping lives here, the fact lives in the adapter).
  /// Public for the tests.
  static String assetArch(HostArchitecture arch) => switch (arch) {
    HostArchitecture.amd64 => 'amd64',
    HostArchitecture.arm64 => 'arm64',
    HostArchitecture.armhf => 'armhf',
  };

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
