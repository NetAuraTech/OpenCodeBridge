import 'dart:io';

import '../../../core/host/host_path_join.dart';
import '../../../core/host/host_platform_adapter.dart';
import '../../../core/host/host_platform_adapter_selector.dart';

/// The app-managed opencode binary (issue #153, the ADR-0002 app-owned
/// binary pattern): a pinned version, downloaded into the app's own data
/// directory, updated with the app.
///
/// It is the **last** resolution step of the opencode CLI (issue #153): the
/// `OPENCODE_CLI` environment override, then `opencode` on the PATH (the
/// host install), then this app-managed pinned install. A host with no
/// opencode at all still gets one: the bridge boots the service from the
/// binary it manages itself.
///
/// Pinning is the update mechanism: bump [pinnedVersion] in the app source,
/// and the next app start re-downloads the binary.
///
/// On a Windows host (issue #542, spec #536) the pinned **Windows** release
/// artifact installs instead of the Linux tarball: `opencode-windows-<arch>.zip`
/// — a zip holding `opencode.exe`, extracted through the host's zip tool —
/// into the app data directory under the user profile, and
/// making-executable is a no-op (the Windows adapter's `makeExecutable`;
/// Windows executables carry no executable bit).
class OpencodeBinary {
  OpencodeBinary({
    Directory? dir,
    Future<String> Function()? resolveArch,
    Future<void> Function(Uri url, File target)? downloader,
    Future<void> Function(String archive, File target)? extractor,
    Future<void> Function(String path)? makeExecutable,
    HostPlatformAdapter? host,
    bool? windows,
  }) : _windows = windows ?? Platform.isWindows,
       dir =
           dir ?? OpencodeBinary._hostDir(host, windows ?? Platform.isWindows),
       _resolveArch = resolveArch ?? OpencodeBinary._hostArch,
       _downloader = downloader ?? OpencodeBinary._download,
       _makeExecutable =
           makeExecutable ?? (host?.makeExecutable ?? OpencodeBinary._chmod) {
    _extractor =
        extractor ??
        (_windows
            ? (String archive, File target) =>
                  extractWindowsArchiveMember(archive, '$_fileName.exe', target)
            : _extract);
  }

  /// The pinned opencode version, kept in step with the orb base image's
  /// `OPENCODE_VERSION` (the client/service mix must not drift, issue #173).
  static const String pinnedVersion = '2.2.7';

  static const String _fileName = 'opencode';
  static const String _versionFileName = 'version';

  /// Whether this install targets a Windows host: the running OS by default,
  /// the injected [windows] flag for the tests (Windows-shaped assertions on
  /// Linux, the spec's "developing on Linux is a first-class constraint").
  final bool _windows;

  /// Where the binary lives: the app's own data directory.
  final Directory dir;

  final Future<String> Function() _resolveArch;
  final Future<void> Function(Uri url, File target) _downloader;
  late final Future<void> Function(String archive, File target) _extractor;
  final Future<void> Function(String path) _makeExecutable;

  /// The installed binary, after making sure the pinned version is present
  /// (downloading and extracting it first when missing or outdated).
  ///
  /// The download is staged in a temp file and renamed onto the installed
  /// binary only on success (the `CloudflaredBinary` pattern): a failed
  /// re-download of an outdated binary keeps the previously installed one.
  Future<File> ensure() async {
    final binaryName = _binaryFileName;
    final binary = File(joinUnderHome(dir.path, binaryName));
    final versionFile = File(joinUnderHome(dir.path, _versionFileName));
    if (binary.existsSync() && await _readPinned(versionFile)) {
      return binary;
    }
    final arch = await _resolveArch();
    final url = Uri.parse(releaseUrl(arch, windows: _windows));
    await dir.create(recursive: true);
    final archive = File(
      joinUnderHome(dir.path, '$binaryName.download.tar.gz'),
    );
    final staged = File(joinUnderHome(dir.path, '$binaryName.download'));
    try {
      await _downloader(url, archive);
      // The release asset is an archive holding a single top-level member
      // (the bare `opencode` on Linux, `opencode.exe` on Windows); extract
      // just that to the staging file, then promote it.
      await _extractor(archive.path, staged);
      await _makeExecutable(staged.path);
      await staged.rename(binary.path);
      await versionFile.writeAsString(pinnedVersion);
    } catch (e) {
      for (final cleanup in [archive, staged]) {
        try {
          await cleanup.delete();
        } catch (_) {
          // The file already does not exist.
        }
      }
      if (e is OpencodeBinaryError) rethrow;
      throw OpencodeBinaryError('the opencode download failed: $e');
    }
    try {
      await archive.delete();
    } catch (_) {
      // The archive already does not exist.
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

  /// The GitHub release asset URL for [arch]: the Linux tarball
  /// (`opencode-linux-<arch>.tar.gz`), the Windows zip
  /// (`opencode-windows-<arch>.zip`, holding `opencode.exe` — issue #542),
  /// the tag carrying the `v` prefix.
  static String releaseUrl(String arch, {required bool windows}) =>
      'https://github.com/anomalyco/opencode/releases/download/'
      'v$pinnedVersion/'
      '${windows ? 'opencode-windows-$arch.zip' : 'opencode-linux-$arch.tar.gz'}';

  /// The installed binary's file name, per host: `opencode.exe` on Windows
  /// (the executable suffix the process identity and the PATH lookup carry),
  /// `opencode` elsewhere.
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
      return Directory(joinUnderHome(base, 'opencodebridge/opencode'));
    }
    final dataHome =
        Platform.environment['XDG_DATA_HOME'] ??
        joinUnderHome(home, '.local/share');
    return Directory(joinUnderHome(dataHome, 'opencodebridge/opencode'));
  }

  /// The host CPU architecture, as the release asset names it (`x64` /
  /// `arm64`). Linux shells out to `uname -m`; Windows reads
  /// `PROCESSOR_ARCHITECTURE` (issue #542 — Windows has no `uname`).
  static Future<String> _hostArch() async {
    if (Platform.isWindows) return resolveWindowsArch();
    try {
      final result = await Process.run('uname', ['-m']);
      if (result.exitCode == 0) {
        switch (result.stdout.toString().trim()) {
          case 'x86_64':
            return 'x64';
          case 'aarch64':
          case 'arm64':
            return 'arm64';
        }
      }
    } catch (_) {
      // Fall through to the common default.
    }
    return 'x64';
  }

  /// The Windows CPU architecture, as the opencode Windows release asset
  /// names it (`x64` / `arm64`): `PROCESSOR_ARCHITECTURE` from the host
  /// environment (issue #542's seam — the Linux [_hostArch] shells out to
  /// `uname`, Windows has none). Public for the tests.
  static Future<String> resolveWindowsArch() async {
    switch ((Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '')
        .toUpperCase()) {
      case 'ARM64':
        return 'arm64';
      default: // AMD64 / X64 and anything unknown: the common default.
        return 'x64';
    }
  }

  /// The default executable-bit setter: `chmod 755` (the app-managed binary
  /// lives on Linux; Dart's `File` exposes no permissions API). On Windows
  /// the adapter's no-op replaces it (issue #542).
  static Future<void> _chmod(String path) async {
    final result = await Process.run('chmod', ['755', path]);
    if (result.exitCode != 0) {
      throw OpencodeBinaryError('could not make the binary executable');
    }
  }

  /// The default extractor: pull the single member of the archive to
  /// [target] (`tar -xOf` streams the member's contents; the member is a
  /// top-level file).
  static Future<void> _extract(String archive, File target) async {
    final result = await Process.run('tar', ['-xOf', archive, _fileName]);
    if (result.exitCode != 0) {
      throw OpencodeBinaryError(
        'the opencode archive could not be extracted: '
        '${result.stderr.toString().trim()}',
      );
    }
    await target.writeAsBytes(result.stdout as List<int>);
  }

  /// The Windows extractor (issue #542): pull the single member of the
  /// **zip** asset to [target]. The Windows host's `tar` (bsdtar, on
  /// `windows-latest`) reads zip archives, so the same `-xOf` shape works;
  /// the member is `opencode.exe`, not the bare name. Public for the tests.
  static Future<void> extractWindowsArchiveMember(
    String archive,
    String member,
    File target,
  ) async {
    final result = await Process.run(
      'tar',
      ['-xOf', archive, member],
      stdoutEncoding: null, // The member is binary: raw bytes.
    );
    if (result.exitCode != 0) {
      throw OpencodeBinaryError(
        'the opencode archive could not be extracted: '
        '${result.stderr.toString().trim()}',
      );
    }
    final stdout = result.stdout;
    await target.writeAsBytes(
      stdout is List<int> ? stdout : (stdout as String).codeUnits,
    );
  }

  /// The default downloader: stream the release asset to [target].
  static Future<void> _download(Uri url, File target) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(url);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw OpencodeBinaryError(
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

/// The opencode binary could not be made available (download failure,
/// network down, …).
class OpencodeBinaryError implements Exception {
  const OpencodeBinaryError(this.message);

  final String message;

  @override
  String toString() => 'OpencodeBinaryError: $message';
}
