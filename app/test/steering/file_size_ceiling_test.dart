import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The repo-root `lib` source tree. Tests run with cwd `app/`; the locator
/// tries a fixed list of candidate paths (relative to the cwd, so it does not
/// depend on the checkout's depth) and uses the first that exists. Mirrors the
/// locator/section-scan convention in `verification_signature_test.dart`.
Directory _libDir() {
  final candidates = ['lib', '../lib', '../../lib'];
  for (final c in candidates) {
    final d = Directory(c);
    if (d.existsSync()) return d;
  }
  fail('app/lib source tree not found (tried ${candidates.join(', ')})');
}

/// File-size ceiling — ticket #502 (retro-hardening batch #495–502).
///
/// ENFORCES ADR-0010's consequence: "No source file is a several-thousand-line
/// monolith" (docs/adr/0010-v1-0-0-domain-architecture.md, `## Consequences`).
///
/// RULE — every non-generated `.dart` file under `app/lib` whose line count
/// exceeds `kThreshold` must be either (a) on `kAllowlist` (a documented
/// re-baseline) or (b) on `kFlaggedDebt` (named, documented as pending
/// decomposition). A file above the threshold that is on NEITHER list fails
/// the test with its path and line count in the message.
///
/// THRESHOLD = 2000. Rationale: the "several-thousand-line monolith" boundary
/// per ADR-0010, set just above the next-largest file on the clean base
/// (1909, `bridge/orb/orb_task_service.dart`) so the set the test computes
/// stays exactly the documented one (the re-baselined allowlist + the
/// flagged-debt list). It is not tuned to the current tree; a new
/// several-thousand-line file that crosses it will fail the test here.
///
/// ALLOWLIST (documented re-baseline; does not fail):
///   - `bridge/bridge_server.dart` (1297) — the bridge's thin composition root.
///     Its "few hundred lines" target was re-baselined by CONTENT, not a line
///     count, by ADR-0010 `## Amendment (post-#491 review)`; the re-baseline
///     record is `docs/execution/bridge-root-p8b-dag-audit.md:170-189`; the
///     source comment is at `bridge_server.dart:70-71`.
///
/// FLAGGED-DEBT (reported, does not fail on the clean base — the ticket
/// requires both "flagged" and "passes on the current clean base"):
///   - `bridge/orb/orb_service.dart` (3747) — the bridge orb domain service,
///     the exact disease ADR-0010 named ("a bridge domain service near four
///     thousand"). It has NO re-baseline; it is flagged as pending
///     decomposition, not fixed here. The test ASSERTS the computed
///     over-threshold-and-unallowlisted set is a subset of this list (so a NEW
///     monster file fails) but does NOT hard-assert the set equals the list:
///     if this file later decomposes under the threshold the set shrinks and
///     the test stays green.
///   - `bridge/orb/orb_task_service.dart` (2189) — the bridge orb task
///     domain service, the documented watch candidate the threshold was set
///     just above (1909 on the clean base). It crossed the 2000-line ceiling
///     with the #495/#496 retro-hardening features (batch of #491/#473
///     retro); flagged with the same mechanism as `orb_service.dart` (no
///     re-baseline), pending decomposition, out of batch scope. Full
///     rationale, recorded verbatim: `docs/execution/file-size-ceiling.md`.
///   - `core/ui/locale.dart` (2069) — the EN/FR string tables grew past the
///     ceiling with the #784–#788 i18n batches (2040 at #788; the #789–#791
///     presentation batches and this branch's lint fixes added the rest);
///     flagged with the same mechanism (no re-baseline), pending
///     decomposition of the tables.
///   - `bridge/orb/http/orb_http.dart` (2020) — the bridge orb domain's HTTP
///     surface; crossed the 2000-line ceiling with issue #867's stack
///     detection landing on top of its 1937-line state (the #846 preset /
///     image-default batches); flagged with the same mechanism as
///     `orb_task_service.dart` (no re-baseline), pending decomposition, out
///     of the #867 batch scope.
///
/// GENERATED: the 13 `*.g.dart` Riverpod codegen files are excluded by
/// EXTENSION, deliberately, not via the allowlist (see `kGeneratedSuffix`).
///
/// WATCH CANDIDATES (near the ceiling, documented but NOT failing):
///   - `bridge/core/opencode/opencode_http_service.dart` (1459)
///   - `bridge/sessions/http/sessions_http.dart` (1417)
///
/// Full rationale + re-baseline pointers: `docs/execution/file-size-ceiling.md`.
const int kThreshold = 2000;

/// Non-generated source files under `app/lib` that exceed `kThreshold` and
/// carry a documented re-baseline (pointer in the header comment above).
const Set<String> kAllowlist = {
  'bridge/bridge_server.dart', // 1297 — re-baselined composition root (#491)
};

/// Over-threshold files named and documented as pending decomposition
/// (no re-baseline). Reported by the test; not allowed to grow silently.
const Set<String> kFlaggedDebt = {
  'bridge/orb/orb_service.dart', // 3747 — no re-baseline; flagged by #502
  'bridge/orb/orb_task_service.dart', // 2189 — crossed the 2000-line ceiling with the #495/#496 retro-hardening features (batch of #491/#473 retro); pending decomposition, no re-baseline
  'core/ui/locale.dart', // 2069 — EN/FR tables crossed the 2000-line ceiling with the #784–#788 i18n batches (2040 at #788; #789–#791 and this branch's lint fixes added the rest); pending decomposition, no re-baseline
  'bridge/orb/http/orb_http.dart', // 2020 — orb HTTP surface crossed the 2000-line ceiling with issue #867's stack detection on top of its 1937-line state (#846 batches); pending decomposition, no re-baseline
};

/// Riverpod codegen output; excluded by extension (13 files), not the allowlist.
const String kGeneratedSuffix = '.g.dart';

/// Walks `dir` recursively, collecting every `.dart` file that is not a
/// generated `*.g.dart`, as a relative path from `dir` using forward slashes
/// (the repo path form).
List<String> _dartFilesUnder(Directory dir) {
  final out = <String>[];
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File &&
        entity.path.endsWith('.dart') &&
        !entity.path.endsWith(kGeneratedSuffix)) {
      final rel = entity.path
          .substring(dir.path.length)
          .replaceFirst(RegExp(r'^[/\\]+'), '');
      out.add(rel.replaceAll(RegExp(r'\\'), '/'));
    }
  }
  return out;
}

/// Reads the line count of `rel` (a path relative to `lib`), resolving it
/// against `lib` rather than the test cwd (`app/`).
int _lineCount(Directory lib, String rel) {
  final base = lib.path.endsWith('/') ? lib.path : '${lib.path}/';
  return File('$base$rel').readAsLinesSync().length;
}

void main() {
  group('file-size ceiling — no several-thousand-line monolith (#502)', () {
    late Directory lib;
    late Map<String, int> sizes;
    // Over the threshold AND not on the re-baseline allowlist: the union of
    // the flagged debt and any unflagged (failing) monster file.
    late List<String> overAndUnallowlisted;

    setUpAll(() {
      lib = _libDir();
      sizes = {for (final p in _dartFilesUnder(lib)) p: _lineCount(lib, p)};
      overAndUnallowlisted =
          sizes.entries
              .where((e) => e.value > kThreshold && !kAllowlist.contains(e.key))
              .map((e) => e.key)
              .toList()
            ..sort();
    });

    test('every over-threshold, unallowlisted file is documented as flagged '
        'debt (a new monster file fails here)', () {
      final unflagged =
          overAndUnallowlisted.where((p) => !kFlaggedDebt.contains(p)).toList()
            ..sort();
      expect(
        unflagged,
        isEmpty,
        reason:
            'files over $kThreshold lines that are neither allowlisted '
            'nor flagged as debt: ${unflagged.map((p) => '$p '
                '(${sizes[p]} lines)').join(', ')} — decompose it or document a '
            're-baseline (allowlist) or flag it as debt, per ADR-0010 and '
            'docs/execution/file-size-ceiling.md',
      );
    });

    test('every allowlisted file is a real non-generated source file (no '
        'stale allowlist entry)', () {
      final stale = kAllowlist.where((p) => sizes[p] == null).toList()..sort();
      expect(
        stale,
        isEmpty,
        reason:
            'allowlist entries that are not non-generated source files '
            'under app/lib: ${stale.join(', ')} — drop the stale entry',
      );
    });

    test('reports the flagged-debt set (the documented over-threshold, '
        'unallowlisted files) in the test output', () {
      // Deliberately not a hard assertion on the set's size: if the flagged
      // debt is decomposed under the threshold the set shrinks and the test
      // must stay green. It only PRINTS the computed set so the documented
      // debt stays visible on every run.
      final reported = overAndUnallowlisted.join(', ').isEmpty
          ? '(none)'
          : overAndUnallowlisted
                .map((p) => '$p (${sizes[p]} lines)')
                .join(', ');
      // ignore: avoid_print
      print(
        '[size-ceiling] flagged-debt (over $kThreshold, unallowlisted): '
        '$reported',
      );
    });
  });
}
