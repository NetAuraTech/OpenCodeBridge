/// The app version, shown in Settings and by the `/debug` command —
/// [kAppVersion] in both places (the About section and the debug dialog's
/// "App:" line).
///
/// Sourced from `pubspec.yaml`'s version at build time: the release workflow
/// stamps every platform's build with
/// `--dart-define=opencodebridge.app.version=<release version>` (the tag's
/// name, e.g. `0.11.0-pre.2`), so the displayed version is the release's,
/// including its pre-release suffix — no second constant to keep in sync
/// (the `0.1.0` era, when the About label was a hand-kept const that
/// drifted from the pubspec).
///
/// [kDefaultAppVersion] is the fallback for builds without the define
/// (dev runs, tests): it must stay in sync with `pubspec.yaml`'s version —
/// `app/tool/check_app_version.dart` (CI) and
/// `app/test/core/app/app_info_test.dart` (the test suite) both enforce it
/// against the pubspec, so a bump that skips the const fails verification.
/// The build-number part (`+N`, the Android versionCode) is deliberately not
/// shown: it is a build counter, not a displayable version.
const String kDefaultAppVersion = '0.12.0';

const String kAppVersion = String.fromEnvironment(
  'opencodebridge.app.version',
  defaultValue: kDefaultAppVersion,
);

/// The version reported on `/debug` (issue #285): the app version over the
/// OS the app runs on. `kAppVersion` is a compile-time constant, so the
/// string is built here, once — both the debug dialog and its test read the
/// same home.
String appDebugVersionLine(String os) =>
    'App: OpenCode Bridge $kAppVersion'
    '\nOS: $os';
