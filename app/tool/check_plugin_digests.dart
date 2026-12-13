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
// too (the check recovers the clone once — unshallow + the pull refs — and
// retries; a reference still absent after that is a named failure, never a
// silent pass). Entries prefixed `unverifiable:` are skipped BY NAME (printed)
// — the #352 branch point's bytes exist in no commit of the clone (the squash
// merge fd8d324 absorbed the t352 branch state), so no reference can certify
// them; deleting the entry instead could freeze a real install.
//
// The existing invariant "the current embedded value's digest is not in the
// set" lives in the suite test (test/bridge/orb/orb_agent_tools_test.dart,
// the #141 convention test); this check adds the missing direction — each
// historical entry matches its named reference under the runtime convention.

import 'dart:io';

import 'package:opencodebridge/bridge/orb/orb_agent_tools.dart';

import 'plugin_digests.dart';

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

  // The named git references, in the order the map's comments name them.
  // Each entry's comment carries the reference of the version it describes
  // (e.g. `32b0e7f~1 (#615)`); the check re-derives that reference's plugin
  // literal through the shared transform and compares.
  const namedRefs = <String, String>{
    'bf90b21445ed3fb7620f4ab0415fb34eb3647652acf9716a601a0496c7a6d3bd':
        '5c1e71a',
    'c15fe3b8cf7f13c6a732db5eb9fac81598f3b2162b9fb8e403b1e4a076bca4f8':
        'b5816f9',
    '11e7ed02129156d42fe69cd3c4dd4d03bbd81d4ec64e2f73a0c73a51431319dc':
        '32ba4bd',
    '2ae304dec4069537e38e58c9e878514d0cd5596e2699af2e19dd38a7835977e9':
        '8fb5c3f',
    'badb87680f080459dfeffc3839128c3334883859ac059ff12a7c7d0aade2ec26':
        '1d0629e',
    '6f6f7f6c1b62fc3d083eb1e5fe840f5646393a2cd9f6590d16d402dbed1af2e0':
        'acbc8d7',
    '58872b1d3aaeda688746c42dc583b9bb1ad6c2ba07969358c727ec93f9878281':
        '5bdd8c5',
    'bcfda267b5fc28455e7942aaef34ec764fb19d6575571b31175d19e80c54b218':
        '8a29af6',
    '8ff9503b181fd649f05ca88a246f774499b24631af0948d877d014ffd22d2235':
        'c795196',
    '8d5dc90a80a2892592bd70fa8ed1559fc0c34321fc407977c29851f8661557d2':
        '72b22e1~1',
    'a6f9578f432c58ebd5862b87e9784fae265f842de069bcd9ff9cae972ba63182':
        '32b0e7f~1',
    '4ed6830d0f42765de2e41d602fc89e817eb19329e3d75846d29080809c3b47b5':
        '8d38ef4~1',
  };

  final digests =
      OrbAgentTools.previousDigests['opencodebridge_orbs.ts'] ?? const {};
  if (digests.isEmpty) {
    fail(
      'previousDigests carries no opencodebridge_orbs.ts entries — the '
      'refresh contract (issue #141) has nothing to recognize.',
    );
  }

  // The unverifiable entries are skipped BY NAME (printed), never silently:
  // the #352 branch point's digest was computed from a t352-branch state the
  // squash merge (fd8d324) absorbed, so no commit in the clone reproduces the
  // bytes. Keeping the entry (marked) is deliberate: deleting it could freeze
  // a real install that holds those bytes.
  final unverifiable = digests
      .where((d) => d.startsWith(kUnverifiableDigestPrefix))
      .toList();
  for (final d in unverifiable) {
    stdout.writeln(
      'SKIP (unverifiable): $d — no git reference in the clone certifies '
      'these bytes (the #352 branch point, absorbed by the squash merge '
      'fd8d324); kept so a real install holding them still refreshes.',
    );
  }

  // Every certifiable entry must be named by a reference in the map above.
  // A new entry added without a named ref fails here (the guardrail's point:
  // the convention is enforced, not documented).
  for (final d in digests) {
    if (d.startsWith(kUnverifiableDigestPrefix)) continue;
    if (!namedRefs.containsKey(d)) {
      fail(
        'previousDigests entry $d names no git reference — add its ref to '
        'the check\'s namedRefs map (the comment above the entry names it).',
      );
    }
  }

  // Recover the clone once when a named ref is absent: the feature branches
  // (#354, #351) were deleted after their squash merges, so a shallow or
  // branch-only clone lacks them; the pull refs carry them. A ref still
  // absent after the recovery is a named failure, never a silent pass.
  var recovered = false;
  Future<String?> runtimeDigestAt(String ref) async {
    final source = await _gitShow(toolsGitPath, ref);
    if (source == null) {
      if (!recovered) {
        recovered = true;
        await _recoverClone();
        final retry = await _gitShow(toolsGitPath, ref);
        if (retry != null) return _digestOrFail(retry, ref);
      }
      return null;
    }
    return _digestOrFail(source, ref);
  }

  Future<void> check() async {
    var checked = 0;
    for (final entry in digests) {
      if (entry.startsWith(kUnverifiableDigestPrefix)) continue;
      final ref = namedRefs[entry]!;
      final actual = await runtimeDigestAt(ref);
      if (actual == null) {
        fail(
          'the git reference "$ref" named by previousDigests entry $entry is '
          'absent from the local clone (even after the pull-refs recovery) — '
          'the entry cannot be certified; fetch the reference or remove the '
          'entry.',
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

/// `git show <ref>:<path>` — the file's content at [ref], or null when the
/// reference is absent from the clone (or git is unavailable).
Future<String?> _gitShow(String path, String ref) async {
  final result = await Process.run('git', ['show', '$ref:$path']);
  if (result.exitCode != 0) return null;
  return result.stdout as String;
}

/// One recovery attempt for a shallow or branch-only clone: unshallow (fetch
/// the full history) and fetch the pull refs (the deleted feature branches'
/// commits live under `refs/pull/<n>/head`). Best-effort — a failure here
/// just means the named-ref check below fails loudly.
Future<void> _recoverClone() async {
  await Process.run('git', ['fetch', '--unshallow', 'origin']);
  await Process.run('git', [
    'fetch',
    'origin',
    '+refs/pull/*/head:refs/remotes/origin/pr/*',
  ]);
}
