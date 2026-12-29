import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/presentation/move_to_orb_dialog.dart';
import 'package:opencodebridge/sessions/presentation/session_row.dart';
import 'package:opencodebridge/sessions/presentation/home_list_state.dart';
import 'package:opencodebridge/sessions/presentation/structured/find_bar.dart';
import 'package:opencodebridge/sessions/presentation/structured/slash_commands.dart';

Session _row(String id) => Session(
  id: id,
  title: 'T-$id',
  project: const SessionProject(id: 'p1', name: 'app'),
  created: DateTime(2026, 12, 26, 9).millisecondsSinceEpoch,
  location: '/code',
  active: false,
);

void main() {
  group('sessions/orbs localizations (issue #785)', () {
    test('counts and labels follow the locale', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      expect(en.sessionCount(1), '1 session');
      expect(en.sessionCount(3), '3 sessions');
      expect(en.sessionCountActive(3, 1), '3 sessions (1 active)');
      expect(fr.sessionCount(1), '1 session');
      expect(fr.sessionCount(3), '3 sessions');
      expect(fr.sessionCountActive(3, 1), '3 sessions (1 actif)');
      expect(fr.t(AppStringKey.newOrb), 'Nouvel orb');
      expect(
        fr.t(AppStringKey.noSessionsYet),
        'Aucune session pour le moment.',
      );
      expect(fr.t(AppStringKey.searchSessions), 'Rechercher des sessions');
    });

    test('interpolated messages localize with placeholders', () {
      final fr = AppLocalizations(AppLocale.french);
      expect(
        fr.fmt(AppStringKey.deleteSessionBody, {'title': 'Ma session'}),
        '« Ma session » sera supprimée du service opencode. '
        'Cette action est irréversible.',
      );
      expect(fr.fmt(AppStringKey.orbUp, {'name': 'dev'}), 'dev est prêt');
    });

    test('slash catalog titles localize, names stay stable', () {
      final frCatalog = SlashCommands.catalogFor(AppLocale.french);
      expect(
        frCatalog.firstWhere((c) => c.name == 'models').title,
        'Changer de modèle',
      );
      expect(
        frCatalog.firstWhere((c) => c.name == 'stop').title,
        'Arrêter le tour en cours',
      );
      expect(
        SlashCommands.catalog.firstWhere((c) => c.name == 'models').title,
        'Switch model',
      );
    });
  });

  testWidgets('SessionRow renders French actions', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SessionRow(
            session: _row('s1'),
            deleting: false,
            archiving: false,
            moving: false,
            exporting: false,
            orb: null,
            dot: RowDot.none,
            onDelete: (_) {},
            l10n: const AppLocalizations(AppLocale.french),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('menu-s1')));
    await tester.pumpAndSettle();
    expect(find.text('Supprimer la session…'), findsOneWidget);
    expect(find.text('Déplacer vers un orb…'), findsOneWidget);
    expect(find.text('Archiver'), findsOneWidget);
  });

  testWidgets('MoveToOrbDialog renders French copy', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MoveToOrbDialog(
            sessionTitle: 'Ma session',
            l10n: const AppLocalizations(AppLocale.french),
          ),
        ),
      ),
    );
    expect(find.text('Déplacer vers un orb ?'), findsOneWidget);
    expect(find.text('Nom de l’orb'), findsOneWidget);
    expect(find.text('Déplacer'), findsOneWidget);
  });

  testWidgets('FindBar renders French hints', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FindBar(
            controller: TextEditingController(),
            focusNode: FocusNode(),
            countLabel: '1 sur 2',
            onChanged: (_) {},
            onNext: () {},
            onPrevious: () {},
            onClose: () {},
            l10n: const AppLocalizations(AppLocale.french),
          ),
        ),
      ),
    );
    expect(find.text('Rechercher dans les messages chargés'), findsOneWidget);
  });
}
