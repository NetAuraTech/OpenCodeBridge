import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/settings/bridge_profile_switcher.dart';
import 'package:opencodebridge/settings/model/bridge_profile.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('BridgeProfileSwitcher (issue #775)', () {
    Future<SettingsRepository> seed() async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );
      settings.markBridgeProfileAsLastUsed('Home');
      return settings;
    }

    test('failed test: no switch, last-used unchanged', () async {
      final settings = await seed();
      final probed = <Uri>[];
      final switched = <BridgeProfile>[];
      final switcher = BridgeProfileSwitcher(
        settings: settings,
        probe: (uri) async {
          probed.add(uri);
          return false;
        },
        onSwitched: switched.add,
      );

      final ok = await switcher.switchTo(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );

      expect(ok, isFalse);
      expect(probed, [Uri.parse('https://work.ts.net/api/health')]);
      expect(switched, isEmpty);
      expect(settings.lastUsedBridgeProfile?.name, 'Home');
      expect(settings.tunnelUrl, 'https://home.ts.net');
    });

    test(
      'successful switch: tests first, then marks last-used and rebinds',
      () async {
        final settings = await seed();
        final probed = <Uri>[];
        final switched = <BridgeProfile>[];
        final switcher = BridgeProfileSwitcher(
          settings: settings,
          probe: (uri) async {
            probed.add(uri);
            return true;
          },
          onSwitched: switched.add,
        );

        final ok = await switcher.switchTo(
          const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
        );

        expect(ok, isTrue);
        expect(probed, [Uri.parse('https://work.ts.net/api/health')]);
        expect(switched, [
          const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
        ]);
        expect(settings.lastUsedBridgeProfile?.name, 'Work');
        expect(settings.tunnelUrl, 'https://work.ts.net');
      },
    );

    test('probe throwing counts as a failed test: no switch', () async {
      final settings = await seed();
      final switched = <BridgeProfile>[];
      final switcher = BridgeProfileSwitcher(
        settings: settings,
        probe: (uri) async => throw Exception('unreachable'),
        onSwitched: switched.add,
      );

      final ok = await switcher.switchTo(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );

      expect(ok, isFalse);
      expect(switched, isEmpty);
      expect(settings.lastUsedBridgeProfile?.name, 'Home');
    });

    test('unknown profile is not probed and not switched', () async {
      final settings = await seed();
      var probes = 0;
      final switched = <BridgeProfile>[];
      final switcher = BridgeProfileSwitcher(
        settings: settings,
        probe: (uri) async {
          probes++;
          return true;
        },
        onSwitched: switched.add,
      );

      final ok = await switcher.switchTo(
        const BridgeProfile(name: 'Missing', url: 'https://missing.ts.net'),
      );

      expect(ok, isFalse);
      expect(probes, 0);
      expect(switched, isEmpty);
      expect(settings.lastUsedBridgeProfile?.name, 'Home');
    });
  });
}
