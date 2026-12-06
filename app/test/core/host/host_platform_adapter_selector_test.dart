import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/host/host_platform_adapter.dart';
import 'package:opencodebridge/core/host/host_platform_adapter_selector.dart';
import 'package:opencodebridge/core/host/linux_host_platform_adapter.dart';

/// The selector's tests (issue #537): the composition root's adapter seam —
/// the one place that maps the running host OS to its implementation.
void main() {
  group('hostPlatformAdapter (issue #537)', () {
    test('selects the Linux adapter on the Linux host', () {
      // The verification environment is Linux (the local sequence is
      // Linux-only); the selector maps it to the Linux adapter.
      final adapter = hostPlatformAdapter();
      expect(adapter, isA<LinuxHostPlatformAdapter>());
      expect(adapter, isA<HostPlatformAdapter>());
    });
  });
}
