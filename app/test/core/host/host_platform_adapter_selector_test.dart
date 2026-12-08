import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';
import 'package:opencodebridge/core/host/linux_host_platform_adapter.dart';
import 'package:opencodebridge/core/host/windows_host_platform_adapter.dart';

/// The selector's tests (issue #537): the composition root's adapter seam —
/// the one place that maps the running host OS to its implementation.
void main() {
  group('hostPlatformAdapter (issue #537)', () {
    test('selects the running host OS adapter', () {
      // The selector maps the host it runs on: the verification
      // environments are Linux (the local sequence and the CI ubuntu leg)
      // and Windows (the windows-latest job) — the assertion follows the
      // host OS, so the same test pins the mapping on both legs.
      final adapter = hostPlatformAdapter();
      if (Platform.isWindows) {
        expect(adapter, isA<WindowsHostPlatformAdapter>());
      } else {
        expect(adapter, isA<LinuxHostPlatformAdapter>());
      }
      expect(adapter, isA<HostPlatformAdapter>());
    });
  });
}
