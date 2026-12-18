/// The structural guard for the v1.0.0 two-halves / one-boundary architecture
/// (ticket #501, ADR-0010): an automated check that the two halves stay
/// separated and that bridge inter-domain dependencies stay on sanitized
/// contracts. The route-shape test (router_test.dart, "the table has a pinned
/// shape") pins route dispatch order only; this guard catches the other drift
/// it does not cover — a client file importing the bridge half, or a bridge
/// domain importing a sibling's implementation. It walks the real `app/lib`
/// tree (it resolves *relative* imports against the importing file's path —
/// there are zero `package:opencodebridge/bridge/...` URIs outside `lib/bridge`,
/// so a guard keyed on the package URI prefix alone would pass vacuously) and
/// fails on any violation with `file:line -> target`. Runs in the standard
/// verification suite (no special tag; there is no `dart_test.yaml` in `app/`,
/// so `flutter test --exclude-tags docker` picks this file up with nothing to
/// wire).
///
/// ## Invariant 1 — the client half must not import the bridge half
///
/// The boundary is HTTP routes + contracts (ADR-0010). No client-half file
/// (anything under `app/lib` except `app/lib/bridge/**`) may import a
/// bridge-half file, with exactly three documented exceptions:
///
/// 1. **The composition root** (`lib/core/app/app.dart`) is allowed to wire
///    the bridge. It is the documented gray zone — the one place the two
///    halves meet. Since issue #512 (ADR-0013) the bridge runs as an
///    app-owned child process the root starts and reaches over HTTP, so its
///    one remaining in-process edge is `bridge/core/http/health_http.dart`
///    (the health path constant).
/// 2. **Shared model/contract files**: the serialized contracts both halves
///    read, ADR-0010's "both halves import the same physical model types".
///    A *narrow named* set (not the whole `core/` layer, which also holds
///    services/HTTP — see the legacy-debt note below): the events domain's
///    shared event model `lib/bridge/events/bridge_event.dart`, the bridge
///    shared helper `lib/bridge/core/host_paths.dart` (its `homeDirectory()`),
///    the root-level health wire contract `lib/bridge/health.dart`, and the
///    named shared-contract list `_namedContractFiles` (#738): the five
///    `*_contract.dart` files the client half imports, each verified pure.
///    The exemption is that list, not the `*_contract.dart` suffix — a future
///    behavior-bearing contract file fails instead of slipping through (the
///    #737 runner left `cli_run_contract.dart`). Today that covers the
///    clean-base six edges to `bridge_event.dart` and the five client ->
///    contract edges.
/// 3. **Named legacy debt** — one entry, carried (not hidden) so the debt is
///    visible in this file:
///    - `lib/afk/model/repo_identity.dart` ->
///      `lib/bridge/core/opencode/opencode_service.dart` — the AFK model file
///      takes only the `OpencodeProject` *model* class, but it still rides in
///      the service's interface file, so the edge is a *service* import that
///      the shared-model rule above does not cover. It is allowed only as this
///      named pair until `OpencodeProject` moves to its own contract file.
///      Refactoring it out is out of scope for this ticket (the guard must not
///      change production code); the entry is the tracking point for that move.
///
/// Any *other* client -> bridge import — a core service/HTTP file not in the
/// named set, a domain implementation, or a *new* edge to any named file from
/// any other client file — fails the test.
///
/// ## Invariant 2 — bridge inter-domain: contracts or the shared layer, never
/// a sibling's implementation
///
/// An import from `lib/bridge/<domainA>/` into `lib/bridge/<domainB>/` must
/// target the sibling's contract, the shared layer, or a root-level shared
/// file — never its implementation. The actual cross-domain graph on the
/// clean base (126 import edges, derived by walking `lib/bridge`):
///
/// - 51 edges out of the bridge root composition (`bridge_server.dart` — the
///   only root-level importer into a domain; `bridge_child_entry.dart`, the
///   child's entry point (#512), imports only root-level files) into a domain
///   — exempt: the root is the one
///   place concrete domain pieces are constructed and wired (ADR-0010's
///   composition root; the root's size is ticket #502's audit, not this
///   guard's). (The root also imports the other root-level shared file,
///   `health.dart` — intra-root, not a domain edge.)
/// - 38 edges into the shared layer `lib/bridge/core/**` — legal by rule;
/// - 13 edges into `*_contract.dart` files — legal by rule (the sanitized
///   inter-domain seam);
/// - 22 edges into the four named shared type/contract files that do not use
///   the `*_contract.dart` suffix: `lib/bridge/events/bridge_event.dart`
///   (the shared event model), `lib/bridge/events/event_publisher.dart`
///   (the publisher contract), `lib/bridge/events/orb_upstream_source.dart`
///   (the orb-upstream contract) and `lib/bridge/afk/afk_spawn_gate.dart`
///   (the AFK spawn-gate contract) — legal by name;
/// - 1 edge into the root-level shared wire file `lib/bridge/health.dart`
///   (the `ComponentStatus` / `HealthReport` contract) — legal by name;
/// - 2 **named legacy debt** edges — carried (not hidden) so the debt is
///   visible in this file:
///   - `lib/bridge/orb/orb_service.dart` ->
///     `lib/bridge/sessions/session_row.dart` — `SessionRowComposer` is a
///     behavior-bearing composer (it fetches per-row facts through the
///     sessions service), not a type-only seam; it was built with the
///     documented one-way `orb/ -> sessions/` dependency and is allowed by
///     its own doc comment — allowed as this named pair (importer, target)
///     until it is extracted behind a contract;
///   - `lib/bridge/orb/orb_task_service.dart` ->
///     `lib/bridge/notify/delivery_policy.dart` — `DeliveryPlan` is a
///     stateful policy engine, not a type-only seam; the orb settle path
///     drives it directly (issue #259/#260) — allowed as this named pair
///     (importer, target) until it is extracted behind a contract.
///
/// Zero inter-domain edges escape these categories on the clean base; a new
/// one fails the test. (The mirror direction — a bridge file importing a
/// client-half *model* — is expected and ADR-legal: ADR-0010 dissolves the
/// shared-model root into the client domain model layers, and both halves
/// import the same physical model types.)
///
/// ## Shared rules
///
/// - **Generated `*.g.dart` files are excluded by extension, on both sides of
///   an edge** — the 13 Riverpod codegen files (build_runner) carry their own
///   import lists; walking them would audit generated output.
/// - **`part` / `part of`** directives are read as edges like imports, but a
///   `part` target is by language construction a file in the same directory
///   as its library (a `part` directive never crosses a directory), so a
///   same-directory part can never cross a domain boundary or the half
///   boundary — it is resolved, classified, and allowed to pass, the same as
///   an import. (The `part of` side needs no handling: it carries no target
///   and is invisible to any import-scan of the part file.)
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// One resolved edge: an importing [file] at [line] (either half, or a
/// bridge root-level file) pointing at [target].
class ImportEdge {
  const ImportEdge(this.file, this.line, this.target, this.raw);

  /// The importing file, `lib/...` relative with `/` separators.
  final String file;

  /// 1-based line number of the directive.
  final int line;

  /// The resolved target, `lib/...` relative with `/` separators (unresolved
  /// when the URI names a foreign package).
  final String target;

  /// The raw directive URI, for failure messages.
  final String raw;
}

/// The bridge root composition: `lib/core/app/app.dart`. The one allowed
/// client-half importer of the bridge half — the documented gray zone
/// (ADR-0010's client root composition owns the app's boot; since issue
/// #512/ADR-0013 the bridge half is an app-owned child process the root
/// starts and reaches over HTTP, the one in-process edge being the health
/// path constant).
const String _compositionRoot = 'lib/core/app/app.dart';

/// Named legacy debt for invariant 1: `lib/afk/model/repo_identity.dart`
/// imports the core shared layer's `opencode_service.dart` for the
/// `OpencodeProject` *model* class, which still rides in the service's
/// interface file. One-line reason, per the ticket's debt convention: the
/// model has not been extracted to its own contract file yet.
const String _debtRepoIdentity =
    'lib/bridge/core/opencode/opencode_service.dart';

/// Named legacy debt for invariant 2: `lib/bridge/sessions/session_row.dart`
/// — `SessionRowComposer` is a behavior-bearing composer (it fetches per-row
/// facts), not a type-only seam; the orb domain is allowed to depend on it
/// by its own documented one-way `orb/ -> sessions/` dependency until it is
/// extracted behind a contract.
const String _debtSessionRow = 'lib/bridge/sessions/session_row.dart';

/// Named legacy debt for invariant 2: `lib/bridge/notify/delivery_policy.dart`
/// — `DeliveryPlan` is a stateful policy engine, not a type-only seam; the
/// orb settle path drives it directly (issue #259/#260) until it is extracted
/// behind a contract.
const String _debtDeliveryPolicy = 'lib/bridge/notify/delivery_policy.dart';

/// The named shared-contract files (invariant 1's named list, #738): the
/// `*_contract.dart` files the client half legitimately imports — each
/// verified pure (types, constants, pure helpers; no behavior, the #737
/// runner having left `cli_run_contract.dart`). The exemption is this list,
/// not the `*_contract.dart` suffix: a contract file outside it — a future
/// behavior-bearing one — fails the guard instead of riding the suffix.
const Set<String> _namedContractFiles = {
  'lib/bridge/bridge_child_contract.dart',
  'lib/bridge/tunnel/cli_run_contract.dart',
  'lib/bridge/tunnel/operator_denial_contract.dart',
  'lib/bridge/tunnel/root_elevation_contract.dart',
  'lib/bridge/tunnel/tunnel_cli_contract.dart',
};

/// The four named shared type/contract files that do not use the
/// `*_contract.dart` suffix (invariant 2's named seam): the events domain's
/// shared event model, the publisher contract, the orb-upstream contract, and
/// the AFK spawn-gate contract.
const Set<String> _namedShared = {
  'lib/bridge/events/bridge_event.dart',
  'lib/bridge/events/event_publisher.dart',
  'lib/bridge/events/orb_upstream_source.dart',
  'lib/bridge/afk/afk_spawn_gate.dart',
};

/// The bridge root-level shared wire file (invariant 2's named seam): the
/// `ComponentStatus` / `HealthReport` contract of `GET /api/health`.
const String _rootShared = 'lib/bridge/health.dart';

/// The directive line: an import/export/part of a quoted URI.
final RegExp _directive = RegExp(
  r'''^\s*(import|export|part)\s+['"]([^'"]+)['"]''',
);

/// Resolves a directive URI against the importing file: relative paths against
/// the importing file's directory, `package:opencodebridge/...` against
/// `lib/`, and any other `package:` URI to `null` (a foreign package, never a
/// violation). The resolution is the guard's heart — every client->bridge
/// import on the clean base is relative, so keying on the package prefix
/// alone would pass vacuously.
String? _resolve(String importingRel, String uri) {
  if (uri.startsWith('dart:')) return null;
  const self = 'package:opencodebridge/';
  if (uri.startsWith('package:')) {
    return uri.startsWith(self) ? 'lib/${uri.substring(self.length)}' : null;
  }
  final parts = importingRel.split('/');
  parts.removeLast();
  parts.addAll(uri.split('/'));
  final out = <String>[];
  for (final p in parts) {
    if (p == '..') {
      if (out.isEmpty) return null; // above the package root: not a lib target
      out.removeLast();
    } else if (p == '.' || p.isEmpty) {
      // nothing
    } else {
      out.add(p);
    }
  }
  return out.isEmpty ? null : out.join('/');
}

/// The bridge domain of a `lib/bridge/...` file: the first subdirectory
/// (`afk`, `core`, `docker`, ...), or the bridge root itself for the two
/// root-level bridge files (`bridge_server.dart`, `health.dart`). `null` for
/// client-half files.
String? _bridgeDomain(String libRel) {
  if (!libRel.startsWith('lib/bridge/')) return null;
  final parts = libRel.split('/');
  return parts.length < 4 ? 'bridge-root' : parts[2];
}

/// All `import` / `export` / `part` edges of every non-generated Dart file
/// under `lib/`, with relative URIs resolved against the importing file's
/// path. Every path (importer and target) is normalized to the canonical
/// `lib/...` form the classifiers key on, no matter which candidate root
/// located the tree.
List<ImportEdge> _edgesUnder(Directory libDir) {
  final edges = <ImportEdge>[];
  final base = libDir.path.endsWith('/') ? libDir.path : '${libDir.path}/';
  for (final f in libDir.listSync(recursive: true)) {
    if (f is! File || !f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) {
      continue;
    }
    final rel = 'lib/${f.path.substring(base.length)}';
    final lines = f.readAsLinesSync();
    for (var i = 0; i < lines.length; i++) {
      final m = _directive.firstMatch(lines[i]);
      if (m == null) continue;
      final target = _resolve(rel, m.group(2)!);
      if (target == null) continue;
      edges.add(ImportEdge(rel, i + 1, target, m.group(2)!));
    }
  }
  return edges;
}

/// Invariant 1 — the client half must not import the bridge half. Returns
/// the violating edges (empty when the invariant holds).
List<ImportEdge> _clientBridgeViolations(List<ImportEdge> edges) {
  return edges
      .where(
        (e) =>
            !e.file.startsWith('lib/bridge/') &&
            e.target.startsWith('lib/bridge/') &&
            // The composition root wires the two halves in-process: the
            // documented gray zone (ADR-0010's client root composition owns
            // the boot and starts the embedded bridge).
            e.file != _compositionRoot &&
            // Shared model/contract exemption (narrow, named — not the whole
            // `core/` layer, which also holds services/HTTP): the events
            // domain's shared event model, the bridge shared helper, the
            // root-level health wire contract, and the named shared-contract
            // list — no `*_contract.dart` suffix match (#738): a contract
            // file outside the list fails. ADR-0010: both halves import the
            // same physical model types.
            !(e.target == 'lib/bridge/events/bridge_event.dart' ||
                e.target == 'lib/bridge/core/host_paths.dart' ||
                e.target == _rootShared ||
                _namedContractFiles.contains(e.target)) &&
            // Named legacy debt (invariant 1): the one service import that
            // exists only because a model has not been extracted yet —
            // load-bearing: delete it and the clean base goes red.
            !(e.file == 'lib/afk/model/repo_identity.dart' &&
                e.target == _debtRepoIdentity),
      )
      .toList();
}

/// Invariant 2 — a bridge domain must not import a sibling's implementation.
/// Returns the violating edges (empty when the invariant holds).
List<ImportEdge> _interDomainViolations(List<ImportEdge> edges) {
  return edges.where((e) {
    final from = _bridgeDomain(e.file);
    if (from == null || from == 'bridge-root') return false;
    if (!e.target.startsWith('lib/bridge/')) return false;
    final to = _bridgeDomain(e.target)!;
    if (to == from) return false; // same domain: always fine
    if (to == 'core') return false; // the shared layer: always fine
    // The sanitized seam: a sibling's contract file.
    if (e.target.endsWith('_contract.dart')) return false;
    // The named shared type/contract files (no `*_contract.dart` suffix).
    if (_namedShared.contains(e.target) || e.target == _rootShared) {
      return false;
    }
    // Named legacy debt (invariant 2): the two behavior-bearing seams the
    // clean base carries, each allowed as a *named pair* (importer, target)
    // until it is extracted behind a contract — a different importer reaching
    // the same target is a new violation.
    final debt =
        e.target == _debtSessionRow &&
            e.file == 'lib/bridge/orb/orb_service.dart' ||
        e.target == _debtDeliveryPolicy &&
            e.file == 'lib/bridge/orb/orb_task_service.dart';
    if (debt) return false;
    return true;
  }).toList();
}

/// Formats one violation as `file:line -> target (raw URI)`.
String _fmt(ImportEdge e) => '${e.file}:${e.line} -> ${e.target} (${e.raw})';

/// The `app/lib` directory, located by the same candidate-path convention the
/// other steering tests use for the repo root (tests run with cwd `app/`; try
/// the depth-0, -1 and -2 ancestors and use the first that holds a `lib`):
/// so the guard does not depend on the checkout's depth.
Directory _libDir() {
  for (final c in ['lib', '../lib', '../../lib']) {
    final f = Directory(c);
    if (f.existsSync()) return f;
  }
  fail('app/lib not found (tried lib, ../lib, ../../lib)');
}

void main() {
  group('the two-halves / one-boundary structural guard (#501, ADR-0010)', () {
    late List<ImportEdge> edges;

    setUpAll(() {
      edges = _edgesUnder(_libDir());
    });

    test('a client-half file must not import the bridge half (relative '
        'imports resolved)', () {
      expect(
        _clientBridgeViolations(edges),
        isEmpty,
        reason:
            'client -> bridge import(s) outside the composition root, '
            'the shared model/contract files, and the named legacy debt:\n'
            '${_clientBridgeViolations(edges).map(_fmt).join('\n')}',
      );
    });

    test('a bridge domain must not import a sibling domain\'s implementation '
        '(contracts or the shared layer only)', () {
      expect(
        _interDomainViolations(edges),
        isEmpty,
        reason:
            'inter-domain implementation import(s):\n'
            '${_interDomainViolations(edges).map(_fmt).join('\n')}',
      );
    });
  });

  group('negative case — the guard detects a planted bad import (TDD proof)', () {
    test(
      'a relative client -> bridge implementation import is a violation',
      () {
        // A client-half file in a scratch dir that reaches the bridge half the
        // way every real edge does — a relative URI, not a package URI. The
        // file sits three levels deep so `../../bridge/...` lands inside
        // `lib/bridge/...` (the shape of every real client -> bridge edge).
        const file = 'lib/sessions/presentation/x.dart';
        const raw = '../../bridge/sessions/sessions_repository.dart';
        final target = _resolve(file, raw)!;
        final edge = ImportEdge(file, 1, target, raw);
        expect(_clientBridgeViolations([edge]), [
          edge,
        ], reason: 'the relative violation must be detected and reported');
      },
    );

    test('a package-URI client -> bridge import is a violation (no vacuous '
        'pass)', () {
      const file = 'lib/notify/x.dart';
      const raw = 'package:opencodebridge/bridge/notify/notify_service.dart';
      final edge = ImportEdge(file, 1, _resolve(file, raw)!, raw);
      expect(
        _clientBridgeViolations([edge]),
        [edge],
        reason:
            'the package-URI violation must be detected, not passed vacuously',
      );
    });

    test('the composition root and the shared model files stay exempt', () {
      final root = ImportEdge(
        _compositionRoot,
        1,
        'lib/bridge/bridge_server.dart',
        '../../bridge/bridge_server.dart',
      );
      final model = ImportEdge(
        'lib/sessions/x.dart',
        1,
        'lib/bridge/events/bridge_event.dart',
        '../../bridge/events/bridge_event.dart',
      );
      final core = ImportEdge(
        'lib/notify/x.dart',
        1,
        'lib/bridge/core/host_paths.dart',
        '../../bridge/core/host_paths.dart',
      );
      expect(
        _clientBridgeViolations([root, model, core]),
        isEmpty,
        reason: 'the documented exemptions must stay legal',
      );
    });

    test('the shared-contract exemption is the named list, not the '
        '`*_contract.dart` suffix (#738)', () {
      // The membership, pinned: exactly the five `*_contract.dart` files the
      // client half imports, each verified pure — types, constants, pure
      // helpers, no behavior (the #737 runner left `cli_run_contract.dart`).
      // Adding or removing an entry is a deliberate guard change.
      expect(_namedContractFiles, {
        'lib/bridge/bridge_child_contract.dart',
        'lib/bridge/tunnel/cli_run_contract.dart',
        'lib/bridge/tunnel/operator_denial_contract.dart',
        'lib/bridge/tunnel/root_elevation_contract.dart',
        'lib/bridge/tunnel/tunnel_cli_contract.dart',
      }, reason: 'the named list is the five verified shared-contract files');

      // Each named file stays exempt from any client file.
      for (final target in _namedContractFiles) {
        final named = ImportEdge(
          'lib/tunnel/presentation/x.dart',
          1,
          target,
          target.replaceFirst('lib/', '../../'),
        );
        expect(
          _clientBridgeViolations([named]),
          isEmpty,
          reason: 'a named contract file must stay exempt: $target',
        );
      }

      // A `*_contract.dart` file outside the named list — the shape of a
      // future behavior-bearing contract file — fails instead of riding the
      // suffix: the exemption is the list, nothing else.
      const file = 'lib/tunnel/presentation/y.dart';
      const raw = '../../bridge/tunnel/x_contract.dart';
      final unnamed = ImportEdge(file, 1, _resolve(file, raw)!, raw);
      expect(
        _clientBridgeViolations([unnamed]),
        [unnamed],
        reason:
            'a contract file outside the named list must fail the guard, '
            'not slip through the `*_contract.dart` suffix',
      );
    });

    test('the named legacy debt is load-bearing: scope-precise, not a core '
        'blanket exemption', () {
      // The named debt pair is allowed exactly as written — repo_identity ->
      // opencode_service. This is what makes the debt a *named* entry rather
      // than a core/** exemption.
      final debt = ImportEdge(
        'lib/afk/model/repo_identity.dart',
        1,
        _debtRepoIdentity,
        '../../bridge/core/opencode/opencode_service.dart',
      );
      expect(
        _clientBridgeViolations([debt]),
        isEmpty,
        reason: 'the named legacy-debt edge must stay legal',
      );

      // But the same core *service* file reached from any other client file is
      // a violation — proving the exemption is not a blanket `core/` pass.
      final other = ImportEdge(
        'lib/sessions/y.dart',
        1,
        _debtRepoIdentity,
        '../../bridge/core/opencode/opencode_service.dart',
      );
      expect(
        _clientBridgeViolations([other]),
        [other],
        reason:
            'core/** must not be blanket-exempted: a different client file '
            'importing the same service is a violation',
      );

      // And a core service/HTTP file with no named entry at all is a
      // violation from any client file.
      final service = ImportEdge(
        'lib/afk/model/repo_identity.dart',
        1,
        'lib/bridge/core/http/router.dart',
        '../../bridge/core/http/router.dart',
      );
      expect(
        _clientBridgeViolations([service]),
        [service],
        reason:
            'a core service/HTTP file outside the named shared-model set is '
            'a violation',
      );
    });

    test('a sibling-domain implementation import is a violation', () {
      final bad = ImportEdge(
        'lib/bridge/orb/x.dart',
        1,
        'lib/bridge/sessions/sessions_repository.dart',
        '../sessions/sessions_repository.dart',
      );
      expect(_interDomainViolations([bad]), [
        bad,
      ], reason: 'the inter-domain implementation violation must be detected');
    });

    test('the inter-domain seams stay legal (contracts, the shared layer, '
        'named shared files, and the named legacy debt)', () {
      final contract = ImportEdge(
        'lib/bridge/orb/x.dart',
        1,
        'lib/bridge/sessions/sessions_repository_contract.dart',
        '../sessions/sessions_repository_contract.dart',
      );
      final core = ImportEdge(
        'lib/bridge/orb/x.dart',
        2,
        'lib/bridge/core/host_paths.dart',
        '../core/host_paths.dart',
      );
      final named = ImportEdge(
        'lib/bridge/orb/x.dart',
        3,
        'lib/bridge/events/bridge_event.dart',
        '../events/bridge_event.dart',
      );
      // The named legacy debt is a *pair*: the real importer and target.
      final debt = ImportEdge(
        'lib/bridge/orb/orb_service.dart',
        4,
        _debtSessionRow,
        '../sessions/session_row.dart',
      );
      final same = ImportEdge(
        'lib/bridge/orb/x.dart',
        5,
        'lib/bridge/orb/orb_service.dart',
        'orb_service.dart',
      );
      expect(
        _interDomainViolations([contract, core, named, debt, same]),
        isEmpty,
        reason: 'the documented seams and debt must stay legal',
      );
    });

    test('the inter-domain legacy debt is scope-precise: the same target from '
        'another domain is a violation', () {
      // session_row.dart is allowed only for the documented orb -> sessions
      // composer dependency (the debt pair); a different importer reaching the
      // same implementation file is a new violation.
      final other = ImportEdge(
        'lib/bridge/docker/x.dart',
        1,
        _debtSessionRow,
        '../sessions/session_row.dart',
      );
      expect(
        _interDomainViolations([other]),
        [other],
        reason:
            'the named debt is a pair (importer, target), not a target pass',
      );
    });
  });
}
