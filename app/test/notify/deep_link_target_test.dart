import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/notify/deep_link.dart';
import 'package:opencodebridge/notify/deep_link_target.dart';

/// The one-shot deep-link target's lifecycle, tested flat (no widget) against
/// a [ProviderContainer] (issue #469): set → consume → cleared, replacement,
/// and the exclusivity of the two target kinds (issue #287).
void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer();
  });

  tearDown(() {
    container.dispose();
  });

  // The one-shot's state and its notifier, read from the container.
  DeepLinkTarget notifier() => container.read(deepLinkTargetProvider.notifier);

  DeepLink? target() => container.read(deepLinkTargetProvider);

  group('DeepLinkTarget', () {
    test('starts with no target', () {
      expect(target(), isNull);
    });

    test('set → consume → cleared', () {
      notifier().apply(DeepLink.session('ses_1'));
      expect(target(), DeepLink.session('ses_1'));

      // Consumed: the target is gone, so a later identical link is a new
      // event.
      notifier().consume();
      expect(target(), isNull);
    });

    test('a container target is consumed the same way', () {
      notifier().apply(DeepLink.container('postgres'));
      expect(target(), DeepLink.container('postgres'));

      notifier().consume();
      expect(target(), isNull);
    });

    test('consume with no target is a no-op (not an error)', () {
      expect(() => notifier().consume(), returnsNormally);
      expect(target(), isNull);
    });

    test('a new target replaces the previous one', () {
      notifier().apply(DeepLink.session('ses_1'));
      notifier().apply(DeepLink.session('ses_2'));
      expect(target(), DeepLink.session('ses_2'));
    });

    test('a new target of the other kind clears the first (exclusive)', () {
      notifier().apply(DeepLink.session('ses_1'));
      // A container link replaces the pending session target.
      notifier().apply(DeepLink.container('postgres'));
      expect(target(), DeepLink.container('postgres'));

      // And a session link replaces the pending container target.
      notifier().apply(DeepLink.session('ses_3'));
      expect(target(), DeepLink.session('ses_3'));
    });

    test('a null link is ignored', () {
      notifier().apply(null);
      expect(target(), isNull);
    });

    test('applying and consuming notify the listeners', () {
      var notifies = 0;
      final sub = container.listen(
        deepLinkTargetProvider,
        (previous, next) => notifies++,
      );

      notifier().apply(DeepLink.session('ses_1'));
      expect(notifies, 1);

      // consume clears and notifies (so the shell's tab switch settles).
      notifier().consume();
      expect(notifies, 2);
      expect(target(), isNull);

      // A consume with no target does not notify.
      notifier().consume();
      expect(notifies, 2);

      sub.close();
    });
  });
}
