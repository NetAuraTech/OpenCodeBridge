import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/sessions/presentation/cost_aggregates_panel.dart';
import 'package:opencodebridge/sessions/presentation/move_to_orb_dialog.dart';
import 'package:opencodebridge/sessions/presentation/session_row.dart';
import 'package:opencodebridge/sessions/presentation/home_list_state.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/sessions/presentation/structured/find_bar.dart';
import 'package:opencodebridge/sessions/presentation/structured/slash_commands.dart';

class _Fake extends SessionsRepository {
  _Fake(this.details) : super(Uri.parse('http://bridge.test/'));
  final Map<String, SessionDetail> details;
  @override
  Future<SessionDetail> getDetail(String id) async => details[id]!;
}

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
    test('counts and token lines follow the locale', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      expect(en.sessionCount(1), '1 session');
      expect(en.sessionCount(3), '3 sessions');
      expect(en.sessionCountActive(3, 1), '3 sessions (1 active)');
      expect(fr.sessionCount(1), '1 session');
      expect(fr.sessionCount(3), '3 sessions');
      expect(fr.sessionCountActive(3, 1), '3 sessions (1 actif)');
      expect(
        en.tokensLine(14, 12, 1, 2, 3),
        '14 in · 12 out · 1 reasoning · 2 cache read · 3 cache write',
      );
      expect(
        fr.tokensLine(14, 12, 1, 2, 3),
        '14 entrées · 12 sorties · 1 raisonnement · 2 cache lu · 3 cache écrit',
      );
      expect(fr.t(AppStringKey.costs), 'Coûts');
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

  testWidgets('CostAggregatesPanel renders French total', (tester) async {
    final client = _Fake({
      'ses_1': SessionDetail(
        id: 'ses_1',
        title: 'ses_1',
        location: '/code',
        cost: 2.0,
        tokens: const TokenUsage(
          input: 14,
          output: 12,
          reasoning: 1,
          cacheRead: 2,
          cacheWrite: 3,
        ),
        model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
      ),
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CostAggregatesPanel(
            client: client,
            rows: [_row('ses_1')],
            l10n: const AppLocalizations(AppLocale.french),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Total'), findsOneWidget);
    expect(
      find.text(
        'Total \$2,0000 · 1 session · 14 entrées · 12 sorties · '
        '1 raisonnement · 2 cache lu · 3 cache écrit',
      ),
      findsOneWidget,
    );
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
