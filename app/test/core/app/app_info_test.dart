import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/app/app_info.dart';

void main() {
  // The tests run from app/ (flutter test's working directory), so the
  // pubspec sits next to the test.
  final pubspec = File('pubspec.yaml');

  /// The X.Y.Z of the pubspec's `version:` line (the build-number part, the
  /// Android versionCode, is not a displayable version and is not compared).
  String pubspecXyz() => RegExp(
    r'^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$',
    multiLine: true,
  ).firstMatch(pubspec.readAsStringSync())!.group(1)!;

  test('kDefaultAppVersion tracks the pubspec version (X.Y.Z)', () {
    // The const is the fallback for unstamped builds (dev runs, this suite):
    // a version bump that skips it would leave Settings and /debug showing
    // a stale version. CI enforces the same rule with
    // tool/check_app_version.dart; this test keeps it in the local suite.
    expect(
      kDefaultAppVersion,
      pubspecXyz(),
      reason:
          'bump lib/core/app/app_info.dart (kDefaultAppVersion) '
          'together with app/pubspec.yaml — or run '
          'dart tool/check_app_version.dart for the diff.',
    );
  });

  test('kAppVersion falls back to the default on an unstamped build', () {
    // The test build carries no --dart-define=opencodebridge.app.version,
    // so kAppVersion must be the const default (the release build stamps
    // the tag over it).
    expect(kAppVersion, kDefaultAppVersion);
  });

  test('appDebugVersionLine renders the version and the OS label', () {
    // The /debug command's "App:" line (issue #285): one home for the
    // format, read by both the command and its widget test.
    expect(
      appDebugVersionLine('fake-os'),
      'App: OpenCode Bridge $kAppVersion\nOS: fake-os',
    );
  });
}
