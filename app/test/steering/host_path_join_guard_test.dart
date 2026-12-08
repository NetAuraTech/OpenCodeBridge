import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The static guard for the host-path join class (spec #536, issues
/// #545/#546/#547): every HOST-side path join in production code goes
/// through the shared helpers (`joinUnderHome`/`hostPathBasename` in
/// `core/host/host_path_join.dart`, `hostMountPath` in `orb_service.dart`)
/// — never a fixed `/` interpolated onto a host path. The Windows CI leg
/// cannot be reproduced locally (containers share the host kernel), so this
/// guard is the fast local tripwire: it walks the real `app/lib` tree in the
/// standard verification suite and fails on any regression in seconds, on
/// Linux, instead of paying a 10-minute CI round-trip per instance.
///
/// ## What counts as a violation
///
/// A single-quoted literal whose `${expr.path}` interpolation (the shape of
/// a `Directory`/`File` path being joined) is followed by a fixed `/`:
/// `'${dir.path}/$name'`. The container side of every mount/cp stays a
/// Linux path by contract and never matches (it is a `'…:/root/…'` spec
/// tail or a leading-`/` literal, not a `.path}` join); the POSIX-only
/// probes (`/proc` scans) build theirs from `procPath`, not from a
/// `.path}` interpolation, so they never match either — no allowlist, no
/// named debt, the signature itself is the invariant.
///
/// Only `lib/` is scanned: production code is the actual source of the
/// mixed-separator bug; test fixtures that use temp dirs with fixed slashes
/// don't affect behavior (they're throwaway paths, not user-visible output).
void main() {
  group('the host-path join guard (spec #536)', () {
    test('no lib/ file joins a host path with a fixed slash', () {
      final violations = _fixedSlashJoins(_treeDir('lib'));
      expect(
        violations,
        isEmpty,
        reason:
            'fixed-slash host path join(s) — join with joinUnderHome()/ '
            'hostMountPath() (core/host/host_path_join.dart); the '
            'container side of every mount stays a Linux path:\n'
            '${violations.join('\n')}',
      );
    });

    test('the guard detects the planted shape (no vacuous pass)', () {
      // The exact shape that caused the cascade, checked against the
      // scanner so the guard cannot pass vacuously.
      const planted = r"final f = File('${dir.path}/$name');";
      expect(_scanLine(planted), isNotNull);
      // The legal shapes stay legal: the joinUnderHome form, the mount-spec
      // tail, the container-side leading slash, and a non-path interpolation.
      const legal = [
        r"final f = File(joinUnderHome(dir.path, name));",
        r"final m = '$container:/root/.local';",
        r"final p = '/out/$name';",
        r"final key = '$owner/$repo';",
      ];
      for (final line in legal) {
        expect(_scanLine(line), isNull, reason: 'legal shape: $line');
      }
    });
  });
}

/// The `${…path}`-then-`/` signature: an interpolation ending in `path`
/// (or `.path`) followed by a fixed slash inside the same literal.
final RegExp _signature = RegExp(r"""\$\{[^}]*\bpath\}/""");

/// Every fixed-slash host join under [root] (recursively, `.dart` files
/// only), as `path:line -> text` strings.
List<String> _fixedSlashJoins(Directory root) {
  final out = <String>[];
  for (final f in root.listSync(recursive: true)) {
    if (f is! File || !f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) {
      continue;
    }
    final lines = f.readAsLinesSync();
    for (var i = 0; i < lines.length; i++) {
      if (_scanLine(lines[i]) != null) {
        out.add('${f.path}:${i + 1} -> ${lines[i].trim()}');
      }
    }
  }
  return out;
}

/// One line's violation, or `null` when clean.
String? _scanLine(String line) => _signature.hasMatch(line) ? line : null;

/// The `lib`/`test` tree under the test cwd (tests run with cwd `app/`; the
/// locator tries the depth-0/-1/-2 candidates like the other steering
/// guards, so the test does not depend on the checkout's depth).
Directory _treeDir(String name) {
  for (final c in [name, '../$name', '../../$name']) {
    final f = Directory(c);
    if (f.existsSync()) return f;
  }
  fail('app/$name not found (tried $name, ../$name, ../../$name)');
}
