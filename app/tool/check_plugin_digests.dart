#!/usr/bin/env dart

// The plugin-digest guard (CI, issue #624 / spec #625 finding H1): every
// `previousDigests` entry of the orb agent-tools plugin must equal the SHA-256
// of the plugin's **materialized runtime value** at the git reference its
// comment names — recomputed through the SAME transform `materialize`/
// `_digestOf` apply (tool/plugin_digests.dart, the single source of truth for
// the parse/newline rule), never a divergent re-implementation.
//
// The failure this guards is #598's: a hand-computed entry over the SOURCE
// SPAN (the literal with its leading newline) matches no install, so every
// pre-#588 install was frozen as a "user copy" for two weeks until #615/#616
// repaired it by forensics. The check re-derives each entry from its named
// reference and fails loudly on any mismatch — the digest map now has the
// guardrail #612 gave the app version (tool/check_app_version.dart).
//
// Run from the `app/` directory (CI and the test suite both are):
//   dart tool/check_plugin_digests.dart
// Exit 0 when every certifiable entry matches, 1 with a named reason
// otherwise. A named git reference absent from the local clone fails loudly
// with a named reason, never a silent pass (and never a fetch-on-the-quiet:
// the check reads the local clone as it stands, recovery is the operator's
// call, named here).
//
// The named git references are NOT duplicated here: the check parses each
// entry's reference out of the comment immediately preceding it in the map
// source (the comments are the single source — a renamed comment ref moves
// the check with it; an entry whose comment names no reference fails loudly).
// The #352-branch-point entry is the one named exception: its digest is
// kUnverifiableDigest below, skipped BY NAME (printed) because the bytes it
// describes were computed from a t352-branch state the squash merge (fd8d324)
// absorbed — no commit in the clone reproduces them, so no reference can
// certify them. The entry stays BARE in the runtime map (a marked entry would
// never match a real on-disk digest — the #352 install class the ticket
// guards); the "unverifiable" knowledge lives here, in the check.
//
// The existing invariant "the current embedded value's digest is not in the
// set" lives in the suite test (test/bridge/orb/orb_agent_tools_test.dart,
// the #141 convention test); this check adds the missing direction — each
// historical entry matches its named reference under the runtime convention.

import 'dart:io';

import 'package:opencodebridge/bridge/orb/orb_agent_tools.dart';

import 'plugin_digests.dart';

// `kUnverifiableDigest` (the one entry the check skips by name) lives in
// plugin_digests.dart — the module shared with the suite test.

void main() {
  void fail(String message) {
    stderr.writeln('FAIL: $message');
    exit(1);
  }

  final toolsFile = File('lib/bridge/orb/orb_agent_tools.dart');
  if (!toolsFile.existsSync()) {
    fail(
      'lib/bridge/orb/orb_agent_tools.dart not found — run this from the '
      'app/ directory.',
    );
  }
  // The git path is repo-relative (the check runs from app/, git from the
  // repo root): `git show <ref>:<path>` resolves against the repo root.
  const toolsGitPath = 'app/lib/bridge/orb/orb_agent_tools.dart';

  final source = toolsFile.readAsStringSync();

  // The digest -> git-reference map, PARSED FROM THE MAP'S OWN COMMENTS
  // (issue #625 review fix F6): the comment immediately preceding each entry
  // names the reference of the version it describes (e.g. `5c1e71a (#116)`,
  // `32b0e7f~1 (#615)`); the check re-derives that reference's plugin literal
  // through the shared transform and compares. The comments are the single
  // source — a hardcoded ref table here would drift silently when a comment
  // ref is renamed. The scan is confined to the `previousDigests` block, so
  // unrelated prose in the file cannot produce a false ref.
  final refs = _refsFromComments(source, fail);

  final digests =
      OrbAgentTools.previousDigests['opencodebridge_orbs.ts'] ?? const {};
  if (digests.isEmpty) {
    fail(
      'previousDigests carries no opencodebridge_orbs.ts entries — the '
      'refresh contract (issue #141) has nothing to recognize.',
    );
  }

  // The unverifiable entry is skipped BY NAME (printed), never silently: the
  // #352 branch point's digest was computed from a t352-branch state the
  // squash merge (fd8d324) absorbed, so no commit in the clone reproduces the
  // bytes and no reference can certify them. Keeping the entry (bare in the
  // runtime map, named here) is deliberate: deleting it could freeze a real
  // install that holds those bytes.
  final unverifiable = digests.where((d) => d == kUnverifiableDigest).toList();
  for (final d in unverifiable) {
    stdout.writeln(
      'SKIP (unverifiable): $d — no git reference in the clone certifies '
      'these bytes (the #352 branch point, absorbed by the squash merge '
      'fd8d324); kept so a real install holding them still refreshes.',
    );
  }
  if (unverifiable.isEmpty && source.contains(kUnverifiableDigest)) {
    fail(
      'the map source names $kUnverifiableDigest but the runtime set does '
      'not hold it — the bare-digest convention (issue #625 review fix F4) '
      'was broken: a marked or altered entry can never match a real '
      'install\'s on-disk digest.',
    );
  }

  // Every certifiable entry must name a git reference in its preceding
  // comment. A new entry added without one fails here (the guardrail's point:
  // the convention is enforced, not documented).
  for (final d in digests) {
    if (d == kUnverifiableDigest) continue;
    if (!refs.containsKey(d)) {
      fail(
        'previousDigests entry $d names no git reference in the comment '
        'immediately preceding it — the check parses each entry\'s ref out '
        'of that comment (the single source); name the reference there (the '
        'form the other entries follow, e.g. `<sha> (#<issue>)`).',
      );
    }
  }

  Future<String?> runtimeDigestAt(String ref) async {
    final result = await Process.run('git', ['show', '$ref:$toolsGitPath']);
    if (result.exitCode != 0) return null;
    return _digestOrFail(result.stdout as String, ref);
  }

  Future<void> check() async {
    var checked = 0;
    for (final entry in digests) {
      if (entry == kUnverifiableDigest) continue;
      final ref = refs[entry]!;
      final actual = await runtimeDigestAt(ref);
      if (actual == null) {
        fail(
          'the git reference "$ref" named by previousDigests entry $entry is '
          'absent from the local clone — the entry cannot be certified; '
          'fetch the reference (or its pull-ref head) or remove the entry. '
          'Never a silent pass.',
        );
      }
      if (actual != entry) {
        fail(
          'previousDigests entry $entry (named ref "$ref") does not match the '
          'plugin\'s runtime value at that reference (recomputed: $actual). '
          'The entry was computed over different bytes — the #598 failure '
          'class: a source-span digest (leading newline included) matches no '
          'install. Re-derive it through the shared transform '
          '(tool/plugin_digests.dart) or remove the entry.',
        );
      }
      checked++;
    }
    stdout.writeln(
      'plugin digests verified: $checked certifiable entries match their '
      'named git references under the runtime convention '
      '(${unverifiable.length} unverifiable skipped by name).',
    );
  }

  check();
}

/// Parses each `previousDigests` entry's named git reference out of the
/// comment immediately preceding it in the map source — the comments are the
/// single source of the refs (issue #625 review fix F6). Only the
/// `previousDigests = {` block is scanned (up to its closing `};`). The
/// reference is the convention's own form: `<sha>[(~N)] (#<issue>)` — a
/// bare sha-like token (`[0-9a-f]{7,40}`, optional `~N` suffix — `32b0e7f~1`,
/// `8d38ef4~1` forms) immediately followed by `(#` (the entry's issue
/// number). The `(#` anchor keeps the parse exact where a loose "first
/// sha-like token" would not: the #624 cleanup note above the a6f9578f
/// entry names the REMOVED #598 outlier (be9158c0…) and the entry's own
/// digest in prose — neither is followed by `(#`, so only the
/// `32b0e7f~1 (#615)` head is that entry's ref. A digest entry whose
/// preceding comment names no reference is absent from the map here and
/// fails loudly in [main] with a named reason — [fail] itself is never
/// called from the parse.
Map<String, String> _refsFromComments(
  String source,
  void Function(String) fail,
) {
  final lines = source.split('\n');
  final start = lines.indexWhere((l) => l.contains('previousDigests = {'));
  if (start == -1) {
    fail(
      'the previousDigests map was not found in the map source — the '
      'ref-per-comment convention cannot be parsed (has the shape changed?).',
    );
  }
  final refs = <String, String>{};
  final digestPattern = RegExp(r"'([0-9a-f]{64})'");
  final refPattern = RegExp(r'\b([0-9a-f]{7,40}(?:~\d+)?)\s*\(#');
  // Walk the block: a `//` line joins the entry's comment block, any other
  // line resets it — so each digest line is matched against ITS OWN
  // preceding comment only (the pending ref never leaks from an earlier
  // entry's comment).
  String? pendingRef;
  final comment = StringBuffer();
  for (var i = start; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line == '};') break; // The map's closing brace.
    if (line.startsWith('//')) {
      comment.writeln(line);
      final match = refPattern.firstMatch(comment.toString());
      if (match != null) pendingRef = match.group(1);
      continue;
    }
    final digest = digestPattern.firstMatch(line)?.group(1);
    if (digest != null && pendingRef != null) refs[digest] = pendingRef;
    pendingRef = null;
    comment.clear();
  }
  return refs;
}

/// The digest of the plugin's runtime value inside [source], failing loudly
/// when the source carries no `_spawnPlugin` literal (a wrong path or an
/// older file shape — never a silent pass over an empty digest).
String _digestOrFail(String source, String ref) {
  final value = pluginRuntimeValue(source);
  if (value == null) {
    stderr.writeln(
      'FAIL: the file at git reference "$ref" carries no _spawnPlugin '
      'literal — the transform cannot re-derive the entry.',
    );
    exit(1);
  }
  return digestOf(value);
}
