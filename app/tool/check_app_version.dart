#!/usr/bin/env dart

// The app-version sync check (CI): `app/lib/core/app/app_info.dart`'s
// `kDefaultAppVersion` — the fallback shown in Settings (the About section)
// and by the `/debug` command when the build carries no
// `--dart-define=opencodebridge.app.version=...` stamp — must stay in sync
// with the X.Y.Z of `app/pubspec.yaml`'s version. A release build stamps the
// real release version over the default (the tag, including its `-pre.N`
// suffix); a bump that skips the const would leave a dev build / test
// claiming a stale version, so the check fails it instead.
//
// Run from the `app/` directory (CI and the test suite both are):
//   dart tool/check_app_version.dart
// Exit 0 when in sync, 1 with a named diff otherwise. The check is
// self-contained (no dependencies): it reads the two files and compares the
// X.Y.Z halves, so it runs on a bare Dart SDK.

import 'dart:io';

void main() {
  void fail(String message) {
    stderr.writeln('FAIL: $message');
    exit(1);
  }

  final pubspec = File('pubspec.yaml');
  final appInfo = File('lib/core/app/app_info.dart');
  for (final f in [pubspec, appInfo]) {
    if (!f.existsSync()) {
      fail('${f.path} not found — run this from the app/ directory.');
    }
  }
  final pubspecVersion = _pubspecVersion(pubspec.readAsStringSync());
  final defaultVersion = _defaultAppVersion(appInfo.readAsStringSync());
  if (pubspecVersion == null || defaultVersion == null) {
    fail(
      'could not extract a version '
      '(pubspec: ${pubspecVersion ?? 'missing'}, '
      'kDefaultAppVersion: ${defaultVersion ?? 'missing'}).',
    );
  }
  if (pubspecVersion != defaultVersion) {
    fail(
      'app version out of sync: pubspec.yaml says "$pubspecVersion" but '
      'kDefaultAppVersion in lib/core/app/app_info.dart is '
      '"$defaultVersion". Bump both together (the release workflow stamps '
      'the release tag over kDefaultAppVersion with '
      '--dart-define=opencodebridge.app.version=...; only the X.Y.Z half '
      'must match the pubspec).',
    );
  }
  stdout.writeln(
    'app version in sync: $pubspecVersion '
    '(pubspec.yaml == kDefaultAppVersion).',
  );
}

/// The X.Y.Z of the pubspec's `version:` line (the build-number part after
/// the `+`, the Android versionCode, is not a displayable version and is
/// not compared).
String? _pubspecVersion(String content) {
  final match = RegExp(
    r'^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$',
    multiLine: true,
  ).firstMatch(content);
  return match?.group(1);
}

/// The X.Y.Z of the const `kDefaultAppVersion` in app_info.dart.
String? _defaultAppVersion(String content) {
  final match = RegExp(r"const String kDefaultAppVersion = '(\d+\.\d+\.\d+)'")
      .firstMatch(content);
  return match?.group(1);
}
