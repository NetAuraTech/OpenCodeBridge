import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SettingsRepository> _frenchSettings() async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsRepository.load();
  settings.locale = AppLocale.french;
  return settings;
}

Future<void> _pumpSettings(
  WidgetTester tester, {
  AppMode mode = AppMode.client,
  Uri? localBridgeUri,
  String? serviceAccountPath,
}) async {
  final settings = await _frenchSettings();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appSettingsProvider.overrideWithValue(settings),
        appModeProvider.overrideWithValue(
          AppModeEntry(mode: mode, localBridgeUri: localBridgeUri),
        ),
        appActionsProvider.overrideWithValue(const AppActionsBag()),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SettingsTab(serviceAccountPath: serviceAccountPath),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _openTab(WidgetTester tester, String key) async {
  final tab = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  await tester.tap(tab);
  await tester.pumpAndSettle();
}

Future<void> _scroll(WidgetTester tester, Finder target) async {
  await tester.dragUntilVisible(
    target,
    find.byType(ListView),
    const Offset(0, -200),
  );
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'SettingsTab French client mode: explainer, profiles, notify, Firebase',
    (tester) async {
      await _pumpSettings(tester, mode: AppMode.client);
      expect(
        find.text('Tailscale est requis pour l’accès distant'),
        findsOneWidget,
      );
      expect(find.text('Compris'), findsOneWidget);
      await _openTab(tester, 'settings-tab-connection');
      await _scroll(tester, find.byKey(const ValueKey('bridge-profile-add')));
      expect(find.text('Nom du profil'), findsOneWidget);
      expect(find.text('URL du tailnet'), findsOneWidget);
      expect(find.text('Ajouter un profil'), findsOneWidget);
      expect(find.text('Aucun profil de pont pour le moment.'), findsOneWidget);

      await _openTab(tester, 'settings-tab-notifications');
      await _scroll(
        tester,
        find.byKey(const ValueKey('notify-permission-asked')),
      );
      expect(find.text('Permission demandée'), findsOneWidget);
      expect(find.text('Tour terminé'), findsOneWidget);
      expect(find.text('Conteneur Docker arrêté ou en échec'), findsOneWidget);
      expect(find.text('AFK : PR ouverte ou échec'), findsOneWidget);
      expect(
        find.text('Heures de silence (supprimer les push)'),
        findsOneWidget,
      );
      expect(find.text('De (HH:mm)'), findsOneWidget);
      expect(find.text('À (HH:mm)'), findsOneWidget);
      expect(
        find.text('Son sur les événements de session (bureau)'),
        findsOneWidget,
      );

      await _scroll(tester, find.byKey(const ValueKey('push-project-status')));
      expect(find.text('Projet Firebase : non configuré.'), findsOneWidget);
    },
  );

  testWidgets('SettingsTab French server mode: AFK and service account', (
    tester,
  ) async {
    // Point at a nonexistent file so the test does not read the host's
    // real service-account.json (present on a configured machine).
    final tmp = Directory.systemTemp.createTempSync('ocb-i18n-');
    await _pumpSettings(
      tester,
      mode: AppMode.server,
      localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
      serviceAccountPath: '${tmp.path}/service-account.json',
    );
    await _openTab(tester, 'settings-tab-afk');
    await _scroll(tester, find.byKey(const ValueKey('afk-parallel-orbs')));
    expect(find.text('Orbs parallèles'), findsOneWidget);
    expect(find.text('Modèle'), findsOneWidget);
    expect(
      find.text('provider/model[#variant] (vide = hériter)'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('afk-parallel-orbs')),
      '11',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.textContaining('entre 1 et 10'), findsOneWidget);

    await _openTab(tester, 'settings-tab-notifications');
    await _scroll(tester, find.byKey(const ValueKey('service-account-status')));
    expect(find.text('Compte de service : non configuré.'), findsOneWidget);
  });
}
