import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/descriptor_url.dart';

/// The descriptor-url normalization (issue #591): the CLI records a LISTEN
/// address (`0.0.0.0`), connecting to it is invalid on Windows — every
/// consumer aims at the loopback connect form instead.
void main() {
  group('connectableDescriptorUrl (issue #591)', () {
    test('the IPv4 wildcard becomes 127.0.0.1', () {
      expect(
        connectableDescriptorUrl('http://0.0.0.0:28894'),
        'http://127.0.0.1:28894',
      );
    });

    test('the IPv6 wildcard becomes [::1]', () {
      expect(connectableDescriptorUrl('http://[::]:4096'), 'http://[::1]:4096');
    });

    test('a concrete host is untouched', () {
      for (final url in [
        'http://127.0.0.1:4096',
        'http://localhost:4096',
        'http://192.168.1.5:4096',
        'http://opencode.local:4096',
      ]) {
        expect(connectableDescriptorUrl(url), url, reason: url);
      }
    });

    test('a malformed value passes through (the callers treat it as absent '
        'or unusable, as before)', () {
      expect(connectableDescriptorUrl('not a url'), 'not a url');
      expect(connectableDescriptorUrl(''), '');
    });
  });
}
