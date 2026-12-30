// The orb domain's session move / workspace export cluster (spec #732
// candidate 6, ticket #739): the move/export/import machinery extracted from
// the orb god module (`orb_service.dart`) into its own module of the orb
// domain. The god module keeps the orchestration (the availability checks,
// the stop's per-session file staging and the marker, the move-to-orb
// resolution, the export's record + checkout resolution); this module owns
// the machinery itself:
//
//   - [OrbMoveCluster.moveSession] — the generic session move primitive
//     (export → import → delete, issue #97);
//   - [OrbMoveCluster.exportStaged] / [OrbMoveCluster.importStaged] /
//     [OrbMoveCluster.deleteMoved] — the staged move's three steps, with the
//     document shapes the import schema parses (issues #137, #144) and the
//     issue #173 HTTP fallback;
//   - [OrbMoveCluster.parentsFirst] — the parent-first import order;
//   - [OrbMoveCluster.exportWorkspace] — the docker cp export (issue #98,
//     spec §3.4): the running orb's in-place tar + cp, the throwaway
//     container, the orphan on the resolve-only substrate (issue #881);
//   - [OrbMoveCluster.exportFileName] — the deterministic export name.
//
// The docker facts the export reads stay single-implementation: the raw
// container status rides the service's one implementation (issue #496)
// across the [OrbMoveCluster.containerState] seam (the
// `_rawContainerState`-over-run shape), and the workspace-volume and
// container-image reads are static helpers over the runner
// ([OrbMoveCluster.workspaceVolumePresent], [OrbMoveCluster.containerImage])
// — the service's delete cluster shares them through the same helpers.
//
// No new seam: the module runs on the seams the service already owns — the
// docker runner ([DockerRunner], injected), the image builder (injected),
// the container status read (injected closure) — and the opencode CLI
// runner is a parameter of the move methods (the availability check and its
// refusal stay the service's). The test surface scripts each.

import 'dart:convert';
import 'dart:io';

import '../../core/host/host_path_join.dart';
import '../../orbs/model/orb.dart';
import '../../orbs/model/orb_state_machine.dart';
import '../../sessions/model/command.dart';
import '../core/opencode/opencode_cli.dart';
import '../core/opencode/opencode_service.dart';
import '../docker/docker_repository_contract.dart';
import 'orb_image_builder.dart';

/// One endpoint the opencode CLI talks to during a session move (issue
/// #97): the service the session is deleted from, and the CLI's
/// `--server` / `OPENCODE_PASSWORD` overlay for reaching it. Both `null`
/// means no overlay — the CLI resolves its default, which is a managed
/// background service, NOT the host endpoint: the host's plain `serve`
/// (the bridge booted it, ADR-0008) is only reached with an explicit
/// `--server` + `OPENCODE_PASSWORD` from the descriptor (issue #792), so
/// every host endpoint carries both.
class OpencodeEndpoint {
  const OpencodeEndpoint({required this.service, this.server, this.password});

  final OpencodeService service;
  final String? server;
  final String? password;
}

/// The session move / workspace export cluster (spec #732 candidate 6,
/// ticket #739): the module the god service delegates its move/export/import
/// cluster to. Constructed from the service's own seams (the composition
/// root wires nothing new); tests may fake the module itself or script its
/// seams directly.
class OrbMoveCluster {
  OrbMoveCluster({
    required this.run,
    required this.imageBuilder,
    required this.containerState,
  });

  /// The docker CLI runner (the workspace export's short commands).
  final DockerRunner run;

  /// The image pipeline (the orphan export's resolve-only substrate,
  /// spec §5.3; issue #881: the mechanism base tag rides when present,
  /// never a build).
  final OrbImageBuilder imageBuilder;

  /// The raw container status read — the service's one implementation
  /// (issue #496), across the seam in the `_rawContainerState` shape.
  final Future<String?> Function(String id) containerState;

  /// The generic session move primitive (issue #97, spec §2.5): exports
  /// [session] from [source], imports it into [target] at [directory]
  /// (idempotent — a 409 is the session already there), and deletes it from
  /// [source] only after the import succeeded. Both directions (orb→host
  /// and host→orb) run through it; the target service must be running —
  /// the caller guarantees it (a wake or a create). [cli] is the host
  /// opencode CLI runner (the caller's availability check came first).
  Future<void> moveSession({
    required OpencodeCliRunner cli,
    required String session,
    required OpencodeEndpoint source,
    required OpencodeEndpoint target,
    required String directory,
  }) async {
    final file = File(
      joinUnderHome(
        Directory.systemTemp.path,
        'ocb-move-$session-${DateTime.now().millisecondsSinceEpoch}.json',
      ),
    );
    try {
      await exportStaged(
        cli,
        file,
        session,
        source: source.service,
        server: source.server,
        password: source.password,
      );
      await importStaged(
        cli,
        file,
        session,
        targetArgs: ['--directory', directory],
        server: target.server,
        password: target.password,
      );
      await deleteMoved(
        source.service,
        session,
        'the session import succeeded but the deletion from the source '
        'failed',
      );
    } finally {
      if (file.existsSync()) await file.delete();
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
  Future<List<String>> exportStaged(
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

  /// The staged [file] imported on the target CLI (issue #97: a 409 is the
  /// session already there — a move re-run). A failed import reports the
  /// staged file the CLI actually parsed (size, first and last bytes) next
  /// to the CLI's own output, not the bare `SchemaError` (issue #137).
  Future<void> importStaged(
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
  Future<void> deleteMoved(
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
  static List<String> parentsFirst(List<String> all, Map<String, File> files) {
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

  /// The session id the export [document] names (`info.id`), or `null` when
  /// it names none (issue #144): an extra document of an array payload is
  /// staged and ordered by the id it names.
  static String? exportDocumentId(String document) {
    final decoded = _tryDecode(document);
    if (decoded is! Map) return null;
    final info = decoded['info'];
    if (info is! Map) return null;
    final id = info['id'];
    return id is String && id.isNotEmpty ? id : null;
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
  /// entrypoint; the orphan runs on the current shared image). [record] is
  /// the orb's record and [checkout] its resolved host checkout (the
  /// caller's resolution came first). Returns the export file's path.
  Future<String> exportWorkspace(OrbRecord record, String checkout) async {
    final targetDir = File(checkout).parent.path;
    final fileName = exportFileName(
      record.name,
      record.id,
      DateTime.now().toUtc(),
    );
    final target = joinUnderHome(targetDir, fileName);
    if (!OrbState.parse(record.state).isOrphan) {
      final state = await containerState(record.id);
      if (state == null) {
        throw StateError('orb-${record.id} has no container (an orphan)');
      }
      if (state == 'running') {
        await _runOrThrow([
          'exec',
          'orb-${record.id}',
          'tar',
          'czf',
          '/tmp/$fileName',
          '-C',
          '/workspace',
          '.',
        ]);
        await _runOrThrow(['cp', 'orb-${record.id}:/tmp/$fileName', target]);
        // Best-effort cleanup inside the orb (the container is disposable).
        await run(['exec', 'orb-${record.id}', 'rm', '-f', '/tmp/$fileName']);
        return target;
      }
    }
    // A non-running container (or none at all — the orphan): a throwaway
    // container over the workspace volume, writing into the bind-mounted
    // out dir.
    if (!await workspaceVolumePresent(run, record.id)) {
      throw const OrbRefusalError(
        OrbRefusalError.missingWorkspace,
        'the orb workspace volume is missing — there is nothing to export',
      );
    }
    // Issue #881 (contract B of spec #846): the throwaway substrate is
    // resolve-only — a non-running orb's own image reference when
    // readable, the orphan's the mechanism base's tag when the image is
    // present ([_resolveOrphanSubstrate]); the retired all-in-one path
    // builds nothing, and a null falls into the named refusal below.
    final image = OrbState.parse(record.state).isOrphan
        ? await _resolveOrphanSubstrate()
        : await containerImage(run, record.id);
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
      'orb-${record.id}-workspace:/ws',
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

  /// Whether the labeled volume `orb-<id>-workspace` exists (the filter is
  /// the id's prefix — the data volume may share it). The one implementation
  /// the export and the deletion guard share (the service's delete cluster
  /// reaches it through its delegating method).
  static Future<bool> workspaceVolumePresent(
    DockerRunner run,
    String id,
  ) async {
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
    return const LineSplitter()
        .convert(result.stdout)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .contains('orb-$id-workspace');
  }

  /// The image reference the orb's own container was created from (its
  /// `Config.Image`) — what a throwaway container (the export's tar) runs
  /// on; `null` when the container does not exist or the image cannot be
  /// read. The one implementation the export and the deletion guard share.
  static Future<String?> containerImage(DockerRunner run, String id) async {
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

  /// The orphan export's throwaway substrate (issue #881, contract B of
  /// spec #846): resolve-only — an orphan has no container, so its image
  /// is unreadable, and the mechanism base's tag
  /// ([OrbImageBuilder.expectedTag]) rides when the image is present on
  /// the host ([OrbImageBuilder.imageExists]); `null` otherwise (the
  /// caller's named refusal — the retired all-in-one path builds
  /// nothing).
  Future<String?> _resolveOrphanSubstrate() async {
    final tag = imageBuilder.expectedTag;
    if (await imageBuilder.imageExists(tag)) return tag;
    return null;
  }

  /// The export file name (issue #98, spec §3.4):
  /// `<sanitized name>-<id>-<YYYYMMDD-HHMMSS>UTC.tar.gz` — deterministic
  /// for a given (name, id, instant), pure (the lifecycle's tests pin the
  /// format). [now] is converted to UTC. The god module re-exposes it as
  /// `OrbService.exportFileName` so the domain's existing surface keeps
  /// resolving it.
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

  /// The CLI's `--server <url>` args for [server] (none when no overlay is
  /// given — the CLI resolves its default, never the host endpoint).
  List<String> _serverArgs(String? server) =>
      server == null ? const <String>[] : ['--server', server];

  /// The CLI's environment overlay for [password] (none when no overlay is
  /// given — the CLI resolves its default, never the host endpoint).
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
  static Object? _tryDecode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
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

  Future<void> _runOrThrow(List<String> argv) async {
    final result = await run(argv);
    if (result.exitCode != 0) {
      throw DockerUnavailableError(result.stderr.trim());
    }
  }
}
