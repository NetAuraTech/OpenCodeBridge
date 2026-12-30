// The image-preset wizard's bottom sheet (spec #846, issue #868): the
// three-section scaffold (SOURCE → COMPOSITION → PREVIEW) and the SOURCE
// section in full — the stored presets listed with their name and
// composition summary over the bridge's preset tier (`GET /api/orb/presets`,
// the same boundary the agent's `orb_presets` tool lists from), plus the
// "create a new one" option. COMPOSITION and PREVIEW are scaffold slots
// here (#869–#871 build their content — the tests pin their containers, not
// their content).
//
// The sheet is pumped through the `showModalBottomSheet` route it will be
// opened in (the orb_detail_sheet_test idiom): the entry points are separate
// tickets (#874's create-orb gate, #880's Change-default re-open), so this
// suite opens the sheet itself — the route's modal barrier and the sheet
// inside it are part of what the tests pin, not a bare pump of the widget.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/orbs/model/orb_preset.dart';
import 'package:opencodebridge/orbs/orbs_providers.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/orbs/presentation/preset_wizard_sheet.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The catalogue-composed preset row (the #865 section tests' fixture):
/// toolchains, a service, a package and a source.
const _webStackPreset = OrbPresetRecord(
  name: 'web-stack',
  toolchains: ['node', 'flutter'],
  services: ['postgres'],
  packages: ['curl'],
  sources: ['deb https://packages.example.com/debian'],
);

/// The bare preset (no picks at all) — its row says so, as the section's
/// row idiom does.
const _barePreset = OrbPresetRecord(name: 'bare');

/// A scripted [OrbsRepository] for the wizard tests (no real bridge): the
/// preset tier's rows, the error [listPresets] throws, and the gate that
/// holds the fetch in flight. The wizard's only repository read is the
/// preset list — anything else reaching the repository fails the test
/// loudly (the base class's real HTTP methods stand).
class _FakeOrbsRepository extends OrbsRepository {
  _FakeOrbsRepository({this.presets = const []})
    : super(Uri.parse('http://bridge.test/'));

  List<OrbPresetRecord> presets;
  Object? presetsError;
  Completer<void>? presetsGate;
  var listPresetsCalls = 0;

  @override
  Future<List<OrbPresetRecord>> listPresets() async {
    listPresetsCalls++;
    final gate = presetsGate;
    if (gate != null) await gate.future;
    final error = presetsError;
    if (error is Object) throw error;
    return presets;
  }
}

/// Pumps the wizard through the bottom-sheet route over [orbsProvider]
/// (and the settings locale, when seeded). The sheet slides in over the
/// default 250 ms bottom-sheet animation — the clock has to advance past it
/// (the orbs-tab tests' `_openWizard` idiom) — then the sheet's deferred
/// presets load lands on one more frame (the fake's fetch is a microtask).
Future<_FakeOrbsRepository> _pumpWizard(
  WidgetTester tester, {
  List<OrbPresetRecord> presets = const [],
  Object? presetsError,
  Completer<void>? presetsGate,
  SettingsRepository? settings,
}) async {
  final repo = _FakeOrbsRepository(presets: presets);
  repo.presetsError = presetsError;
  repo.presetsGate = presetsGate;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        orbsProvider.overrideWithValue(repo),
        // The locale the sheet renders in: the app root seeds the persisted
        // settings; a test seeds its own (the #865/#866/#872 idiom).
        if (settings != null) appSettingsProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open-wizard'),
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const PresetWizardSheet(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-wizard')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
  return repo;
}

/// The SOURCE radio group's current pick (the mode-choice tests'
/// groupValue idiom): `null` until the human picks.
String? _groupValue(WidgetTester tester) => tester
    .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
    .groupValue;

void main() {
  group('PresetWizardSheet (issue #868)', () {
    testWidgets('the wizard is one scrollable bottom sheet scaffolded in three '
        'sections', (tester) async {
      await _pumpWizard(tester, presets: [_webStackPreset]);

      // The bottom-sheet route (the create-orb sheet's route): the sheet
      // is a route's content over a modal barrier.
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(ModalBarrier), findsWidgets);

      // One scrollable wraps the whole sheet, and every section lives
      // inside it — the create-orb sheet's shape (spec #846: "one
      // scrollable bottom sheet").
      final scrollable = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(SingleChildScrollView),
      );
      expect(scrollable, findsOneWidget);

      // The three-section scaffold: SOURCE, COMPOSITION, PREVIEW — each
      // a keyed section container inside the scrollable. COMPOSITION and
      // PREVIEW are scaffold slots (#869–#871): the containers stand,
      // the content does not.
      for (final section in [
        'preset-wizard-source-section',
        'preset-wizard-composition-section',
        'preset-wizard-preview-section',
      ]) {
        expect(find.byKey(ValueKey(section)), findsOneWidget);
        expect(
          find.descendant(
            of: scrollable,
            matching: find.byKey(ValueKey(section)),
          ),
          findsOneWidget,
        );
      }

      // The section headers name the scaffold.
      expect(find.text('Source'), findsOneWidget);
      expect(find.text('Composition'), findsOneWidget);
      expect(find.text('Preview'), findsOneWidget);

      // The wizard's title and its close control.
      expect(find.text('Image preset wizard'), findsOneWidget);
      expect(find.byKey(const ValueKey('preset-wizard-close')), findsOneWidget);
    });

    testWidgets(
      'SOURCE lists the existing presets with their name and composition '
      'summary',
      (tester) async {
        final repo = await _pumpWizard(
          tester,
          presets: [_webStackPreset, _barePreset],
        );

        // Each row: the preset's name and its composition summary — the
        // Image presets section's row idiom (#865).
        expect(
          find.byKey(const ValueKey('preset-source-web-stack')),
          findsOneWidget,
        );
        expect(find.text('web-stack'), findsOneWidget);
        expect(
          find.text(
            'Toolchains: node, flutter · Services: postgres · '
            'Packages: curl · Sources: deb https://packages.example.com/debian',
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('preset-source-bare')),
          findsOneWidget,
        );
        expect(find.text('bare'), findsOneWidget);
        expect(find.text('(no picks)'), findsOneWidget);

        // The list reads through the bridge tier the agent tool lists from
        // (the client half's access to GET /api/orb/presets).
        expect(repo.listPresetsCalls, greaterThanOrEqualTo(1));
      },
    );

    testWidgets('SOURCE offers "create a new one" and the pick is exclusive', (
      tester,
    ) async {
      await _pumpWizard(tester, presets: [_webStackPreset]);

      // The new-composition flow is offered — its handoff target is the
      // scaffold's COMPOSITION slot (#869 pre-fills it from detection;
      // the detection wiring is #869's, not this ticket's).
      expect(find.byKey(const ValueKey('preset-source-new')), findsOneWidget);
      expect(find.text('Create a new one'), findsOneWidget);

      // Nothing is picked before the human chooses.
      expect(_groupValue(tester), isNull);

      // Picking a preset selects it…
      await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
      await tester.pump();
      expect(_groupValue(tester), 'web-stack');

      // …and picking "create a new one" moves the pick to the new flow
      // (one exclusive group: the previous pick is dropped).
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();
      expect(_groupValue(tester), newPresetSource);
    });

    testWidgets(
      'an empty tier shows the empty state and still offers create a new '
      'one',
      (tester) async {
        await _pumpWizard(tester);

        // The section's empty-state idiom (#865), with the new flow beside
        // it: an empty tier is exactly when the human creates one.
        expect(find.text('No image presets yet.'), findsOneWidget);
        expect(find.byKey(const ValueKey('preset-source-new')), findsOneWidget);
        expect(find.text('Create a new one'), findsOneWidget);
      },
    );

    testWidgets(
      'a failed preset list surfaces the error and still offers create a '
      'new one',
      (tester) async {
        await _pumpWizard(
          tester,
          presetsError: const OrbsRepositoryError(500, 'internal_error'),
        );

        // The section's error-state idiom (#865) — the new flow stays
        // offered (creating does not depend on the list read).
        expect(find.text('Could not load the image presets.'), findsOneWidget);
        expect(find.byKey(const ValueKey('preset-source-new')), findsOneWidget);
      },
    );

    testWidgets('the sheet shows its own spinner while the presets load', (
      tester,
    ) async {
      // The fetch is held: the sheet is the visible surface (the tab's
      // spinner is behind the route), so it shows its own load state.
      final gate = Completer<void>();
      await _pumpWizard(tester, presetsGate: gate);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      gate.complete();
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('No image presets yet.'), findsOneWidget);
    });

    testWidgets('the wizard renders in the chosen locale (FR)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.locale = AppLocale.french;

      await _pumpWizard(tester, presets: [_webStackPreset], settings: settings);

      expect(find.text('Assistant de préréglage d’image'), findsOneWidget);
      expect(find.text('Source'), findsOneWidget);
      expect(find.text('Composition'), findsOneWidget);
      expect(find.text('Aperçu'), findsOneWidget);
      expect(find.text('En créer un nouveau'), findsOneWidget);
      expect(
        find.text(
          'Toolchains: node, flutter · Services: postgres · '
          'Paquets: curl · Sources: deb https://packages.example.com/debian',
        ),
        findsOneWidget,
      );
      // No English copy leaks into the FR render.
      expect(find.text('Image preset wizard'), findsNothing);
      expect(find.text('Preview'), findsNothing);
      expect(find.text('Create a new one'), findsNothing);
    });

    testWidgets('the close button pops the sheet', (tester) async {
      await _pumpWizard(tester, presets: [_webStackPreset]);

      await tester.tap(find.byKey(const ValueKey('preset-wizard-close')));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Image preset wizard'), findsNothing);
    });
  });
}
