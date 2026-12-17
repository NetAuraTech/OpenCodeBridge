import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The deletion test of the shared CenteredMessage/ErrorState module
/// (issue #714, spec #698's candidate 11): the two placeholder widgets have
/// ONE home — `lib/core/ui/centered_message.dart` — and no presentation file
/// re-declares them.
///
/// The demo the spec names: delete one copy → it reappears at three callers.
/// The four copies this module replaced were duplicates (the tab sites differing
/// only in the [Key] each pinned on the retry button); a re-declared copy is a
/// fork the deletion test exists to catch. The source-scanning convention
/// (cwd `app/`, the candidate-path `lib` locator) mirrors
/// `orbs/model/orb_state_machine_test.dart`'s contract group and
/// `steering/file_size_ceiling_test.dart`.
///
/// The files: the repo-root `lib` source tree. Tests run with cwd `app/`; the
/// locator tries a fixed list of candidate paths (relative to the cwd, so it
/// does not depend on the checkout's depth) and uses the first that exists.
Directory _libDir() {
  final candidates = ['lib', '../lib', '../../lib'];
  for (final c in candidates) {
    final d = Directory(c);
    if (d.existsSync()) return d;
  }
  fail('app/lib source tree not found (tried ${candidates.join(', ')})');
}

void main() {
  // The declaration shape a fork would carry: a class declaration of either
  // placeholder widget. The shared module itself is the one place allowed to
  // declare them.
  final declaration = RegExp(
    r'class\s+(CenteredMessage|ErrorState)\s+extends\s+StatelessWidget',
  );

  // The module's own path, relative to the lib root.
  const moduleRel = 'core/ui/centered_message.dart';

  // The sites that construct the widgets and must therefore import the shared
  // module (the four presentation sites the ticket names, plus the structured
  // panel that consumed the structured variant's namesake copy).
  const sites = [
    'docker/presentation/docker_tab.dart',
    'orbs/presentation/orbs_tab.dart',
    'sessions/presentation/sessions_tab.dart',
    'sessions/presentation/session_list.dart',
    'sessions/presentation/structured/structured_session_panel.dart',
  ];

  late Directory libDir;
  setUp(() {
    libDir = _libDir();
    expect(
      libDir.existsSync(),
      isTrue,
      reason: 'the contract reads lib/ from the package root',
    );
  });

  List<File> dartFiles() {
    final out = <File>[];
    for (final e in libDir.listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.dart')) out.add(e);
    }
    return out;
  }

  test('the shared module is the one home (no file re-declares the '
      'placeholders)', () {
    final module = File('${libDir.path}/$moduleRel').readAsStringSync();
    expect(
      declaration.hasMatch(module),
      isTrue,
      reason: 'the shared module declares CenteredMessage and ErrorState',
    );

    for (final file in dartFiles()) {
      final rel = file.path
          .substring(libDir.path.length)
          .replaceFirst(RegExp(r'^[\\/]+'), '')
          // listSync reports backslash-separated paths on Windows; the
          // module path is written with forward slashes — normalize before
          // comparing, or the exclusion misses and the module "re-declares"
          // its own placeholders.
          .replaceAll(r'\', '/');
      if (rel == moduleRel) continue; // the module is the one home
      final text = file.readAsStringSync();
      expect(
        declaration.hasMatch(text),
        isFalse,
        reason:
            '$rel re-declares a shared placeholder — the copies were '
            'deleted (issue #714); import the shared module instead',
      );
    }
  });

  test('the presentation sites import the shared module (the deletion demo: '
      'delete the module → the callers dangle)', () {
    // Each site reaches the module by a relative path; the depth differs (the
    // structured panel sits one level deeper), so match the tail of the path.
    for (final site in sites) {
      final text = File('${libDir.path}/$site').readAsStringSync();
      expect(
        text.contains("core/ui/centered_message.dart'),") ||
            text.contains("core/ui/centered_message.dart';"),
        isTrue,
        reason: '$site imports the shared module',
      );
    }
  });
}
