import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
import 'package:opencodebridge/afk/model/afk_settings.dart' as afk;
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
