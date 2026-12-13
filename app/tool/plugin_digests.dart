// The plugin-digest transform, shared by the check (tool/check_plugin_digests.dart)
// and its suite test (test/bridge/orb/orb_agent_tools_test.dart) — issue #624.
//
// The plugin refresh contract (issue #141) digests the plugin's **materialized
// runtime value**: the parsed string `OrbAgentTools.materialize` writes. Dart
// discards the single newline immediately after the opening `'''` delimiter of
// a multiline string, so the runtime value starts at the first import — never
// at a leading newline. A digest computed over the *source span* (the literal
// with its leading newline) matches no install: #598 recorded one (be9158c0…)
// and every pre-#588 install was frozen as a "user copy" until #615/#616
// repaired it by forensics. This file is the single source of truth for that
// parse/newline rule: the check re-derives each `previousDigests` entry from
// its named git reference through **this** transform, so the tool and the
// runtime provably share it — a re-implemented transform that drifts would be
// its own bug (the #598 class).
//
// The transform is pure string logic (no git, no I/O) so the suite test can
// pin it from the test side: a deliberately wrong (source-convention,
// leading-newline) digest is detected; the correct runtime-convention digest
// passes.

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// The one #352-branch-point digest whose bytes no git reference in the
/// clone can certify (issue #624 / #625 review fix F4): computed from a
/// t352-branch state the squash merge (fd8d324) absorbed — no commit in the
/// clone reproduces them, so the check skips the entry BY THIS CONST
/// (printed, never silently). The runtime `previousDigests` map carries the
/// digest BARE (a marked entry could never match a real install's on-disk
/// digest — the #352 freeze class the ticket guards); this const is where
/// the unverifiable knowledge lives, shared by the check
/// (tool/check_plugin_digests.dart) and its suite test.
const String kUnverifiableDigest =
    '61460da818441d5f866993f4fc7708967e5478d38c315ec54237e668ac524e70';

/// The SHA-256 hex digest of [content] as written — the same convention
/// `OrbAgentTools._digestOf` applies to the embedded sources (package:crypto
/// over the UTF-8 bytes of the full string).
String digestOf(String content) =>
    sha256.convert(utf8.encode(content)).toString();

/// The **runtime value** of the embedded plugin literal inside [source] (the
/// bytes of `app/lib/bridge/orb/orb_agent_tools.dart` at some git reference):
/// the body of the `_spawnPlugin` multiline string literal, with the single
/// newline Dart discards after the opening `'''` delimiter removed — exactly
/// the string `materialize` writes and `_digestOf` hashes.
///
/// Returns `null` when [source] holds no `_spawnPlugin` literal (an older
/// file shape, or a wrong path): the caller fails loudly, never silently.
String? pluginRuntimeValue(String source) {
  // Anchor on the assignment itself, never on a bare `'''` (doc comments in
  // the file carry triple quotes of their own).
  const anchors = ['_spawnPlugin = r\'\'\'', '_spawnPlugin = \'\'\''];
  for (final anchor in anchors) {
    final start = source.indexOf(anchor);
    if (start == -1) continue;
    final body = source.substring(start + anchor.length);
    final end = body.indexOf("'''");
    if (end == -1) continue;
    final span = body.substring(0, end);
    // Dart discards the single newline right after the opening delimiter —
    // the runtime value starts at the first code unit, not a newline.
    return span.startsWith('\n') ? span.substring(1) : span;
  }
  return null;
}

/// The SHA-256 hex digest of the plugin's runtime value inside [source] —
/// the digest a `previousDigests` entry must carry for the version [source]
/// holds (issue #141's convention: the materialized bytes, not the source
/// span).
String pluginRuntimeDigest(String source) =>
    digestOf(pluginRuntimeValue(source)!);
