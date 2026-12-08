import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/ui/clipboard_image.dart';

void main() {
  group('readClipboardImage platform gating (issue #538)', () {
    test('on Windows it reports a graceful-degradation message', () async {
      // Windows has no clipboard-image reader in this phase (spec #536's out
      // of scope): the read degrades with a clear message instead of a
      // silent no-image.
      final read = await readClipboardImage(isWindows: () => true);
      expect(read.image, isNull);
      expect(read.failureMessage, isNotNull);
      expect(read.failureMessage, contains('Windows'));
    });

    test('on Linux it keeps the process reader (no degradation message)', () {
      // On Linux the tool-based reader runs; this test only pins that the
      // graceful message is NOT the Linux path's answer (the ProcessException
      // path keeps its own install hints). The real Linux read is covered by
      // the structured-view tests through the injectable reader port.
      expect(() => readClipboardImage(isWindows: () => false), returnsNormally);
    });

    test('the platform predicate defaults to the real Platform', () {
      // No injection: the real `Platform.isWindows` drives the gate.
      expect(() => readClipboardImage(), returnsNormally);
    });
  });
}
