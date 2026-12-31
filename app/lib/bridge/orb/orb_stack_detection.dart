/// Stack detection (spec #846, issue #867): the stacks a project's checkout
/// declares, read fresh from the host **working tree** — the bridge knows the
/// checkout (the project's canonical directory, resolved through the sessions
/// contract like the orb create reads it).
///
/// Two detection sets, each mirroring a source of truth (never a
/// hand-maintained copy):
///
/// - **Root-level manifests** map to catalogue picks: `pubspec.yaml` →
///   flutter, `package.json` → node, `composer.json` → php, `go.mod` → go,
///   `Cargo.toml` → rust, `src-tauri/` → rust (the catalogue's rust entry
///   carries the Tauri deps), `requirements.txt` / `pyproject.toml` → python.
///   The scan is **root only** — no subdirectory walk (the monorepo gap is
///   accepted: stacks can be added manually in the wizard).
/// - **`.env` services** mirror the entrypoint's exact detection set (spec
///   §6.4, [OrbEmbedded]'s entrypoint): the host keys `PG_HOST` (else
///   `PGHOST`), `REDIS_HOST`, `TYPESENSE_HOST`, `MAILHOG_HOST`, `MYSQL_HOST`,
///   merged across the `.env*` files in name order (later files win,
///   `*.example` skipped — the files the injection copies, spec §6.1), parsed
///   like the entrypoint's `env_value` (export prefix, quotes, trailing
///   whitespace, the last matching line wins). The **local-host rule**
///   applies: only a host in {127.0.0.1, localhost, ::1} is proposed — a
///   non-local host is never proposed (the entrypoint logs and ignores it).
///
/// Every detection answers **pre-selected** — the proposal is a review, not a
/// research task: the human prunes in the wizard. Detection is **fresh at
/// every open** (no caching): the read runs per request, so a manifest added
/// between two opens is detected by the second.
library;

import 'dart:io';

import '../../core/host/host_path_join.dart';
import 'orb_catalogue.dart';

/// One detected stack (issue #867): a catalogue entry the detection proposes
/// for the project — the wire row the endpoint answers.
class OrbStack {
  const OrbStack({required this.name, required this.kind});

  /// The catalogue entry's name — the pick the detection proposes (the
  /// catalogue's vocabulary: `flutter`, `node`, …; no pick the Catalogue
  /// ([OrbCatalogue]) does not carry is ever proposed).
  final String name;

  /// The entry's catalogue kind (toolchain or service) — the wizard groups
  /// the chips by it (GLOSSARY: Catalogue).
  final OrbCatalogueKind kind;

  /// The wire row: the name, the kind, and the pre-selection — every
  /// detection is proposed **pre-selected** (the human prunes in the wizard,
  /// issue #867).
  Map<String, Object?> toJson() => {
    'name': name,
    'kind': kind.wire,
    'selected': true,
  };
}

/// The stack detection (spec #846, issue #867): the detected stacks of a
/// project's checkout — fresh at every open, root only, all pre-selected.
abstract class OrbStackDetection {
  /// The root-level manifests and the catalogue pick each signals (issue
  /// #867): the mapping resolves to catalogue entries — every value is a
  /// name [OrbCatalogue] carries, so a detection never proposes a pick the
  /// catalogue does not know.
  static const Map<String, String> _manifestPicks = {
    'pubspec.yaml': 'flutter',
    'package.json': 'node',
    'composer.json': 'php',
    'go.mod': 'go',
    'Cargo.toml': 'rust',
    'requirements.txt': 'python',
    'pyproject.toml': 'python',
  };

  /// The Tauri marker directory: `src-tauri/` signals the rust stack (the
  /// catalogue's rust entry carries the Tauri deps — issue #867).
  static const String _tauriDir = 'src-tauri';

  /// The `.env` service-declaration keys, mirroring the entrypoint's exact
  /// detection set (spec §6.4): the host keys that declare each service —
  /// `PG_HOST` with the `PGHOST` fallback (the entrypoint's fallback), the
  /// rest single-key families.
  static const Map<String, String> _serviceHostKeys = {
    'PG_HOST': 'postgres',
    'PGHOST': 'postgres',
    'REDIS_HOST': 'redis',
    'TYPESENSE_HOST': 'typesense',
    'MAILHOG_HOST': 'mailhog',
    'MYSQL_HOST': 'mysql',
  };

  /// The assignment-line pattern of one key, the entrypoint's `env_value`
  /// grep verbatim: an optional `export` prefix, the key, then `=` (leading
  /// whitespace tolerated).
  static final Map<String, RegExp> _keyPatterns = {
    for (final key in _serviceHostKeys.keys)
      key: RegExp(r'^\s*(?:export\s+)?' + key + r'\s*='),
  };

  /// The local hosts the entrypoint serves in-container (spec §6.4): a
  /// declared service whose host is one of them is proposed; a non-local
  /// host is never proposed (the entrypoint logs and ignores it).
  static const Set<String> _localHosts = {'127.0.0.1', 'localhost', '::1'};

  /// The detected stacks of [checkout] — the working tree read fresh (no
  /// caching, issue #867), root only, every detection pre-selected. A
  /// checkout that is gone from the host answers an empty list (nothing is
  /// detected; the wizard's composition starts empty — stacks can be added
  /// manually).
  static List<OrbStack> detect(String checkout) {
    final dir = Directory(checkout);
    if (!dir.existsSync()) return const [];
    // One root-level listing feeds both detection sets: the manifests and
    // the `.env*` files are read from it, and the scan never descends —
    // root only (the monorepo gap is accepted, issue #867).
    final rootFiles = <String, File>{};
    final rootNames = <String>{};
    for (final entity in dir.listSync(followLinks: false)) {
      final name = hostPathBasename(entity.path);
      rootNames.add(name);
      if (entity is File) rootFiles[name] = entity;
    }
    final picked = <String>{};
    // The root-level manifests: a file's presence at the root signals its
    // catalogue pick (the entrypoint's installers check the same files with
    // `[ -f ]`, spec §6.3).
    for (final entry in _manifestPicks.entries) {
      if (rootFiles.containsKey(entry.key)) picked.add(entry.value);
    }
    if (rootNames.contains(_tauriDir)) picked.add('rust');
    // The `.env` services: the entrypoint's detection set + the local-host
    // rule (spec §6.4) — a declared service is proposed only when its host
    // is local to the orb.
    final values = _envValues(_envFiles(rootFiles));
    final postgres = _hostOf(values, 'PG_HOST', 'PGHOST');
    if (postgres != null && _localHosts.contains(postgres)) {
      picked.add('postgres');
    }
    final redis = _hostOf(values, 'REDIS_HOST', null);
    if (redis != null && _localHosts.contains(redis)) picked.add('redis');
    final typesense = _hostOf(values, 'TYPESENSE_HOST', null);
    if (typesense != null && _localHosts.contains(typesense)) {
      picked.add('typesense');
    }
    final mailhog = _hostOf(values, 'MAILHOG_HOST', null);
    if (mailhog != null && _localHosts.contains(mailhog)) {
      picked.add('mailhog');
    }
    final mysql = _hostOf(values, 'MYSQL_HOST', null);
    if (mysql != null && _localHosts.contains(mysql)) picked.add('mysql');
    // The catalogue's order (the enumeration #847 pinned): the toolchains
    // first, then the services — the deterministic answer, and the kind
    // comes from the catalogue entry itself (never a hand-maintained copy).
    return [
      for (final entry in OrbCatalogue.entries)
        if (picked.contains(entry.name))
          OrbStack(name: entry.name, kind: entry.kind),
    ];
  }

  /// The checkout's `.env*` files in name order — `.env` + `.env.*`,
  /// excluding `*.example` (documentation, never a declaration): the same
  /// file rule the injection copies into the orb (spec §6.1), so detection
  /// reads exactly what the entrypoint will read in-container.
  static List<File> _envFiles(Map<String, File> rootFiles) {
    final files =
        rootFiles.entries
            .where((entry) => _isEnvFile(entry.key))
            .map((entry) => entry.value)
            .toList()
          ..sort(
            (a, b) =>
                hostPathBasename(a.path).compareTo(hostPathBasename(b.path)),
          );
    return files;
  }

  /// Whether [name] is one of the `.env*` files the entrypoint reads
  /// (spec §6.1/§6.4).
  static bool _isEnvFile(String name) {
    if (name == '.env') return true;
    return name.startsWith('.env.') && !name.endsWith('.example');
  }

  /// The merged `.env` values, mirroring the entrypoint's `env_value`
  /// (issue #867): the files in name order (later files win), within a file
  /// the **last** matching line wins, the value is everything after the
  /// first `=` with trailing whitespace trimmed and one layer of surrounding
  /// quotes stripped. A file that cannot be read declares nothing (the
  /// entrypoint's grep skips it the same way).
  static Map<String, String> _envValues(List<File> files) {
    final values = <String, String>{};
    for (final file in files) {
      String raw;
      try {
        raw = file.readAsStringSync();
      } catch (_) {
        continue;
      }
      for (final line in raw.split('\n')) {
        for (final key in _serviceHostKeys.keys) {
          if (_keyPatterns[key]!.firstMatch(line) == null) continue;
          values[key] = _parseValue(line.substring(line.indexOf('=') + 1));
        }
      }
    }
    return values;
  }

  /// The value of an assignment line, parsed like the entrypoint's
  /// `env_value` (issue #867): trailing whitespace trimmed, then one layer
  /// of surrounding quotes (`"…"` or `'…'`) stripped.
  static String _parseValue(String raw) {
    var value = raw.trimRight();
    if (value.length >= 2) {
      final first = value[0];
      final last = value[value.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        value = value.substring(1, value.length - 1);
      }
    }
    return value;
  }

  /// The declared host of a service family: the primary key's value, else
  /// the fallback's (the entrypoint's `PG_HOST`-else-`PGHOST` shape) —
  /// `null` when neither declares a non-empty host.
  static String? _hostOf(
    Map<String, String> values,
    String primary,
    String? fallback,
  ) {
    final host = values[primary];
    if (host != null && host.isNotEmpty) return host;
    if (fallback == null) return null;
    final alt = values[fallback];
    return (alt != null && alt.isNotEmpty) ? alt : null;
  }
}
