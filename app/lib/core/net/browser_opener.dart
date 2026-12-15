import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens a URL in the user's default browser.
typedef BrowserOpener = Future<void> Function(Uri url);

/// The [BrowserOpener] for the platform this app runs on: the device's
/// browser on Android, the shell's default opener on Windows (issue #538:
/// `url_launcher`'s external-application path, no `xdg-open` there), the
/// desktop's default opener elsewhere.
BrowserOpener defaultBrowserOpener() {
  return defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.windows
      ? openInDeviceBrowser
      : openInBrowser;
}

/// Opens [url] in the user's default browser on the device: Android has no
/// `xdg-open`, so the URL opens in the device's browser through the
/// platform channel.
Future<void> openInDeviceBrowser(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// Opens [url] in the user's default browser.
///
/// Desktop Linux: hands the URL to the desktop's default opener. The
/// process exits right after handing off; its streams are drained so a
/// full pipe cannot hold it up.
Future<void> openInBrowser(Uri url) async {
  final process = await Process.start('xdg-open', [url.toString()]);
  unawaited(process.stdout.drain<void>());
  unawaited(process.stderr.drain<void>());
  await process.exitCode;
}
