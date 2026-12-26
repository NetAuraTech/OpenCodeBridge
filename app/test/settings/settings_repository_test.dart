import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
import 'package:opencodebridge/afk/model/afk_settings.dart' as afk;
import 'package:opencodebridge/settings/model/bridge_profile.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/notify/quiet_hours.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'defaults: no mode yet, no tunnel url, no push enabled, sounds on',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      expect(settings.lastMode, isNull);
      expect(settings.tunnelUrl, '');
      expect(settings.bridgeProfiles, isEmpty);
      expect(settings.lastUsedBridgeProfile, isNull);
      expect(settings.notifyPermissionAsked, isFalse);
      expect(settings.notifyTurnEnded, isFalse);
      expect(settings.notifyDockerContainer, isFalse);
      // The AFK run's own push toggle (spec #376, T5) defaults off, like the
      // other push kinds.
      expect(settings.notifyAfkRun, isFalse);
      // The desktop session-sound toggle (issue #246) defaults on: a fresh
      // install plays the sounds until the user turns them off.
      expect(settings.soundEvents, isTrue);
    },
  );

  test('the AFK run push toggle (spec #376, T5) defaults off and persists, '
      'distinct from the arming toggle', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    expect(settings.notifyAfkRun, isFalse);

    settings.notifyAfkRun = true;
    final reloaded = await SettingsRepository.load();
    expect(reloaded.notifyAfkRun, isTrue);

    // Armed-but-silenced is legitimate: the arming and the push are
    // independent.
    reloaded.afkArmedRepos = {'NetAuraTech/OpenCodeBridge'};
    reloaded.notifyAfkRun = false;
    final again = await SettingsRepository.load();
    expect(again.afkArmedRepos, {'NetAuraTech/OpenCodeBridge'});
    expect(again.notifyAfkRun, isFalse);
  });

  test(
    'the desktop sound toggle defaults on and persists (issue #246)',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      expect(settings.soundEvents, isTrue);

      settings.soundEvents = false;
      expect((await SettingsRepository.load()).soundEvents, isFalse);

      (await SettingsRepository.load()).soundEvents = true;
      expect((await SettingsRepository.load()).soundEvents, isTrue);
    },
  );

  test('persists the last mode for the next launch', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    settings.lastMode = AppMode.client;

    final reloaded = await SettingsRepository.load();
    expect(reloaded.lastMode, AppMode.client);
  });

  test('clears the last mode when set to null', () async {
    SharedPreferences.setMockInitialValues({
      SettingsRepository.keyLastMode: 'client',
    });
    final settings = await SettingsRepository.load();
    settings.lastMode = null;

    final reloaded = await SettingsRepository.load();
    expect(reloaded.lastMode, isNull);
  });

  test('persists the tunnel url', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    settings.tunnelUrl = 'https://bridge.example.com';

    final reloaded = await SettingsRepository.load();
    expect(reloaded.tunnelUrl, 'https://bridge.example.com');
  });

  group('bridge profiles (issue #774)', () {
    test('defaults: no profiles and no last-used profile', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      expect(settings.bridgeProfiles, isEmpty);
      expect(settings.lastUsedBridgeProfile, isNull);
    });

    test('creating profiles persists them across a reload, in order', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );

      final reloaded = await SettingsRepository.load();
      expect(reloaded.bridgeProfiles, [
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      ]);
      // Creating alone does not mark a profile as used.
      expect(reloaded.lastUsedBridgeProfile, isNull);
    });

    test('adding a profile with an existing name updates its url instead '
        'of duplicating it', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://old.ts.net'),
      );
      settings.addBridgeProfile(
        const BridgeProfile(name: ' Home ', url: 'https://new.ts.net'),
      );

      expect(settings.bridgeProfiles, [
        const BridgeProfile(name: 'Home', url: 'https://new.ts.net'),
      ]);
    });

    test('blank names or urls are ignored', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: ' ', url: 'https://home.ts.net'),
      );
      settings.addBridgeProfile(const BridgeProfile(name: 'Home', url: '  '));
      expect(settings.bridgeProfiles, isEmpty);
    });

    test('the last-used profile is remembered across a reload', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );
      settings.markBridgeProfileAsLastUsed('Work');

      final reloaded = await SettingsRepository.load();
      expect(
        reloaded.lastUsedBridgeProfile,
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );
      // The legacy single-URL view follows the last-used profile.
      expect(reloaded.tunnelUrl, 'https://work.ts.net');
    });

    test('marking an unknown profile as last-used is a no-op', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.markBridgeProfileAsLastUsed('Missing');
      expect(settings.lastUsedBridgeProfile, isNull);
    });

    test('renaming a profile persists and keeps its url', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
      settings.renameBridgeProfile('Home', 'House');

      final reloaded = await SettingsRepository.load();
      expect(reloaded.bridgeProfiles, [
        const BridgeProfile(name: 'House', url: 'https://home.ts.net'),
      ]);
    });

    test(
      'renaming the last-used profile moves the marker to the new name',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.addBridgeProfile(
          const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
        );
        settings.markBridgeProfileAsLastUsed('Home');
        settings.renameBridgeProfile('Home', 'House');

        final reloaded = await SettingsRepository.load();
        expect(
          reloaded.lastUsedBridgeProfile,
          const BridgeProfile(name: 'House', url: 'https://home.ts.net'),
        );
      },
    );

    test(
      'renaming to an existing name or a missing profile is a no-op',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.addBridgeProfile(
          const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
        );
        settings.addBridgeProfile(
          const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
        );
        settings.renameBridgeProfile('Home', 'Work');
        settings.renameBridgeProfile('Missing', 'Other');

        expect(settings.bridgeProfiles, [
          const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
          const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
        ]);
      },
    );

    test('deleting a profile removes it and clears the marker when it was '
        'the last-used one', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );
      settings.markBridgeProfileAsLastUsed('Home');
      settings.deleteBridgeProfile('Home');

      final reloaded = await SettingsRepository.load();
      expect(reloaded.bridgeProfiles, [
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      ]);
      expect(reloaded.lastUsedBridgeProfile, isNull);
      expect(reloaded.tunnelUrl, '');
    });

    test('deleting another profile keeps the last-used marker', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Work', url: 'https://work.ts.net'),
      );
      settings.markBridgeProfileAsLastUsed('Home');
      settings.deleteBridgeProfile('Work');

      expect(
        (await SettingsRepository.load()).lastUsedBridgeProfile,
        const BridgeProfile(name: 'Home', url: 'https://home.ts.net'),
      );
    });

    test(
      'a corrupt stored profile list degrades to empty (never a throw)',
      () async {
        SharedPreferences.setMockInitialValues({
          'client.bridgeProfiles': 'not json',
        });
        final settings = await SettingsRepository.load();
        expect(settings.bridgeProfiles, isEmpty);
        expect(settings.lastUsedBridgeProfile, isNull);
      },
    );

    test('a legacy single tunnel url migrates to a Default profile marked '
        'last-used', () async {
      SharedPreferences.setMockInitialValues({
        'host.tunnelUrl': 'https://bridge.example.com',
      });
      final settings = await SettingsRepository.load();
      expect(settings.bridgeProfiles, [
        const BridgeProfile(name: 'Default', url: 'https://bridge.example.com'),
      ]);
      expect(
        settings.lastUsedBridgeProfile,
        const BridgeProfile(name: 'Default', url: 'https://bridge.example.com'),
      );
      expect(settings.tunnelUrl, 'https://bridge.example.com');
    });

    test('setting tunnelUrl updates the last-used profile url', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.addBridgeProfile(
        const BridgeProfile(name: 'Home', url: 'https://old.ts.net'),
      );
      settings.markBridgeProfileAsLastUsed('Home');
      settings.tunnelUrl = 'https://new.ts.net';

      final reloaded = await SettingsRepository.load();
      expect(
        reloaded.lastUsedBridgeProfile,
        const BridgeProfile(name: 'Home', url: 'https://new.ts.net'),
      );
    });
  });

  test('persists the three notification toggles independently', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    settings.notifyPermissionAsked = true;
    settings.notifyTurnEnded = true;

    final reloaded = await SettingsRepository.load();
    expect(reloaded.notifyPermissionAsked, isTrue);
    expect(reloaded.notifyTurnEnded, isTrue);
    expect(reloaded.notifyDockerContainer, isFalse);

    reloaded.notifyDockerContainer = true;
    expect((await SettingsRepository.load()).notifyDockerContainer, isTrue);
  });

  group('quiet hours (issue #783)', () {
    test('defaults to disabled 22:00–07:00 UTC', () async {
      SharedPreferences.setMockInitialValues({});
      expect(
        (await SettingsRepository.load()).quietHours,
        QuietHours.defaultQuietHours,
      );
    });

    test('persists across launches', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.quietHours = const QuietHours(
        enabled: true,
        startMinutes: 1320,
        endMinutes: 420,
        timezone: 'Europe/Paris',
      );
      expect(
        (await SettingsRepository.load()).quietHours,
        const QuietHours(
          enabled: true,
          startMinutes: 1320,
          endMinutes: 420,
          timezone: 'Europe/Paris',
        ),
      );
    });

    test(
      'a corrupt stored value degrades to the default (never a throw)',
      () async {
        SharedPreferences.setMockInitialValues({
          SettingsRepository.keyQuietHours: 'not json',
        });
        expect(
          (await SettingsRepository.load()).quietHours,
          QuietHours.defaultQuietHours,
        );
      },
    );
  });

  group('locale (issue #784)', () {
    test(
      'defaults to English (the app was English until the choice existed)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        expect(settings.locale, AppLocale.english);
      },
    );

    test('persists the locale for the next launch, like the theme', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.locale = AppLocale.french;

      final reloaded = await SettingsRepository.load();
      expect(reloaded.locale, AppLocale.french);

      reloaded.locale = AppLocale.english;
      expect((await SettingsRepository.load()).locale, AppLocale.english);
    });

    test(
      'an unknown stored value falls back to English (never a throw)',
      () async {
        SharedPreferences.setMockInitialValues({
          SettingsRepository.keyLocale: 'de',
        });
        expect((await SettingsRepository.load()).locale, AppLocale.english);
      },
    );
  });

  test(
    'theme mode defaults to light (the app was light until the choice existed)',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      expect(settings.themeMode, ThemeMode.light);
    },
  );

  test('persists the theme mode for the next launch', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    settings.themeMode = ThemeMode.dark;

    final reloaded = await SettingsRepository.load();
    expect(reloaded.themeMode, ThemeMode.dark);

    reloaded.themeMode = ThemeMode.system;
    expect((await SettingsRepository.load()).themeMode, ThemeMode.system);
  });

  group('AFK agent settings (spec #407, T1: per-repo arming)', () {
    test('defaults: no armed repos, cap 5, model empty (a fresh install is '
        'inert)', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      expect(settings.afkArmedRepos, isEmpty);
      expect(settings.afkParallelOrbs, 5);
      expect(settings.afkModel, '');
      expect(settings.afk, const afk.AfkSettings(parallelOrbs: 5, model: ''));
    });

    test(
      'each AFK setting persists across an app restart (round-trip)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.afkArmedRepos = {'NetAuraTech/OpenCodeBridge', 'o/other'};
        settings.afkParallelOrbs = 7;
        settings.afkModel = 'zhipu/glm-4.7';

        final reloaded = await SettingsRepository.load();
        expect(reloaded.afkArmedRepos, {
          'NetAuraTech/OpenCodeBridge',
          'o/other',
        });
        expect(reloaded.afkParallelOrbs, 7);
        expect(reloaded.afkModel, 'zhipu/glm-4.7');
      },
    );

    test(
      'the armed repos persist as a JSON list under afk.armedRepos',
      () async {
        SharedPreferences.setMockInitialValues({});
        (await SettingsRepository.load()).afkArmedRepos = {'a/r', 'b/s'};
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('afk.armedRepos'), jsonEncode(['a/r', 'b/s']));
      },
    );

    test(
      'a corrupt afk.armedRepos degrades to the empty set (never a throw)',
      () async {
        SharedPreferences.setMockInitialValues({'afk.armedRepos': 'not json'});
        expect((await SettingsRepository.load()).afkArmedRepos, isEmpty);
      },
    );

    test(
      'an afk.armedRepos that is not a list of strings degrades to empty',
      () async {
        SharedPreferences.setMockInitialValues({
          'afk.armedRepos': jsonEncode([1, 2, 3]),
        });
        expect((await SettingsRepository.load()).afkArmedRepos, isEmpty);
      },
    );

    test('the cap persists at its bounds (1 and 10)', () async {
      SharedPreferences.setMockInitialValues({});
      (await SettingsRepository.load()).afkParallelOrbs = 1;
      expect((await SettingsRepository.load()).afkParallelOrbs, 1);

      (await SettingsRepository.load()).afkParallelOrbs = 10;
      expect((await SettingsRepository.load()).afkParallelOrbs, 10);
    });

    test(
      'a stored cap outside the bounds degrades to the default (5)',
      () async {
        SharedPreferences.setMockInitialValues({'afk.parallelOrbs': 0});
        expect((await SettingsRepository.load()).afkParallelOrbs, 5);

        SharedPreferences.setMockInitialValues({'afk.parallelOrbs': 11});
        expect((await SettingsRepository.load()).afkParallelOrbs, 5);
      },
    );

    test(
      'a blank model is stored as empty (inherit the service default)',
      () async {
        SharedPreferences.setMockInitialValues({});
        (await SettingsRepository.load()).afkModel = '   ';
        expect((await SettingsRepository.load()).afkModel, '');
      },
    );

    test('the afk value composes the bridge settings', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.afkArmedRepos = {'a/r'};
      settings.afkParallelOrbs = 3;
      settings.afkModel = 'a/b#v';
      expect(
        settings.afk,
        const afk.AfkSettings(
          armedRepos: {'a/r'},
          parallelOrbs: 3,
          model: 'a/b#v',
        ),
      );
    });
  });

  test('sessions sidebar starts expanded (issue #132)', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    expect(settings.sessionsSidebarCollapsed, isFalse);
  });

  test('persists the collapsed sessions sidebar for the next launch', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsRepository.load();
    settings.sessionsSidebarCollapsed = true;

    final reloaded = await SettingsRepository.load();
    expect(reloaded.sessionsSidebarCollapsed, isTrue);

    reloaded.sessionsSidebarCollapsed = false;
    expect((await SettingsRepository.load()).sessionsSidebarCollapsed, isFalse);
  });
}
