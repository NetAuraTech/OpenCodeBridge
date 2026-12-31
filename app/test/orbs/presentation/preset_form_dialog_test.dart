// The image-preset create/edit form dialog (spec #846, issue #866; the
// Catalogue pick chips, issue #900): the toolchains and services are
// **checkable chips driven by the Catalogue** — the wizard's idiom (#869):
// the Catalogue read (`GET /api/orb/catalogue`, issue #847 — the same read
// the wizard's COMPOSITION uses) renders one chip per entry, grouped by
// kind (toolchains, then services — the Catalogue's order), each labelled
// with the entry's name and its pinned version; tapping toggles the name
// in the descriptor's typed list. **Packages** and **sources** stay
// free-text (the user's apt additions outside the Catalogue, spec §5.1).
// The edit flow pre-checks the existing descriptor's picks; the create
// flow pre-fills nothing beyond the chips (the section is host-global — no
// project context, no detection). The submitted descriptor still carries
// the typed lists — the wire shape is unchanged, and typing can no longer
// produce a `toolchain_unknown`. A failed Catalogue read degrades
// gracefully — the chip area empty, like the wizard's — never a crash.
//
// The dialog is pumped through the `showDialog` route the Image presets
// section opens it in (the wizard sheet's test idiom): the route's modal
// barrier and the dialog inside it are part of what the tests pin, not a
// bare pump of the widget. The repository is the scripted fake the other
// orbs-tab tests use (no real bridge).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/orbs/model/orb_catalogue.dart';
import 'package:opencodebridge/orbs/model/orb_preset.dart';
import 'package:opencodebridge/orbs/orbs_providers.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/orbs/presentation/preset_form_dialog.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The stored preset the edit flow replaces (the #865/#866 fixture's row):
/// catalogue-composed — two toolchains, a service, a package, a source.
const _webStackPreset = OrbPresetRecord(
  name: 'web-stack',
  toolchains: ['node', 'flutter'],
  services: ['postgres'],
  packages: ['curl'],
  sources: ['deb https://packages.example.com/debian'],
);

/// The Catalogue rows the form's chips render from (issue #900): the
/// wizard test's fixture (issue #869's fake tier over issue #847's wire
/// shape) — toolchains first, then services, the Catalogue's order, each
/// at its pinned version.
const _catalogueRows = [
  OrbCatalogueRow(
    name: 'node',
    kind: OrbCatalogueKind.toolchain,
    version: '22.14.0',
  ),
  OrbCatalogueRow(
    name: 'flutter',
    kind: OrbCatalogueKind.toolchain,
    version: '3.50.1',
  ),
  OrbCatalogueRow(
    name: 'rust',
    kind: OrbCatalogueKind.toolchain,
    version: '1.100.1',
  ),
  OrbCatalogueRow(
    name: 'postgres',
    kind: OrbCatalogueKind.service,
    version: '16',
  ),
  OrbCatalogueRow(
    name: 'redis',
    kind: OrbCatalogueKind.service,
    version: '7.4.0',
  ),
];

/// A scripted [OrbsRepository] for the form tests (no real bridge): the
/// Catalogue rows the pick chips render from (issue #900 — the wizard's
/// read), the error the Catalogue read throws, and the preset tier the
/// submit path mutates through the notifier (the create/edit records are
/// recorded for the assertions; the tier grows/replaces with them so the
/// notifier's reload answers the changed tier). Anything else reaching the
/// repository fails the test loudly (the base class's real HTTP methods
/// stand).
class _FakeOrbsRepository extends OrbsRepository {
  _FakeOrbsRepository({this.catalogue = const []})
    : super(Uri.parse('http://bridge.test/'));

  List<OrbCatalogueRow> catalogue;
  Object? catalogueError;

  /// The preset tier (issue #865): the rows [listPresets] answers, grown or
  /// replaced by the recorded CRUD writes so the notifier's reload after a
  /// mutation answers the changed tier (the tab test's fake idiom).
  List<OrbPresetRecord> presets = <OrbPresetRecord>[];
  final List<OrbPresetRecord> createdPresets = [];
  final List<OrbPresetRecord> editedPresets = [];

  @override
  Future<List<OrbCatalogueRow>> listCatalogue() async {
    final error = catalogueError;
    if (error is Object) throw error;
    return catalogue;
  }

  @override
  Future<List<OrbPresetRecord>> listPresets() async => presets;

  @override
  Future<OrbPresetRecord> createPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    final record = OrbPresetRecord(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    createdPresets.add(record);
    presets.add(record);
    return record;
  }

  @override
  Future<OrbPresetRecord> editPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    final record = OrbPresetRecord(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    editedPresets.add(record);
    final index = presets.indexWhere((preset) => preset.name == name);
    if (index >= 0) {
      presets[index] = record;
    } else {
      presets.add(record);
    }
    return record;
  }
}

/// Pumps the form through the dialog route over [orbsProvider] (and the
/// settings locale, when seeded). The dialog slides in over its route
/// animation, then the deferred Catalogue read lands on one more frame
/// (the fake's fetch is a microtask — the wizard test's pump idiom).
Future<_FakeOrbsRepository> _pumpForm(
  WidgetTester tester, {
  OrbPresetRecord? existing,
  List<OrbCatalogueRow> catalogue = const [],
  Object? catalogueError,
  SettingsRepository? settings,
}) async {
  final repo = _FakeOrbsRepository(catalogue: catalogue);
  repo.catalogueError = catalogueError;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        orbsProvider.overrideWithValue(repo),
        // The locale the form renders in: the app root seeds the persisted
        // settings; a test seeds its own (the #865/#866/#872 idiom).
        if (settings != null) appSettingsProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open-form'),
              onPressed: () => showDialog<String>(
                context: context,
                builder: (_) => PresetFormDialog(existing: existing),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-form')));
  await tester.pumpAndSettle();
  return repo;
}

/// Whether a form pick chip renders selected (issue #900): the
/// FilterChip's selected state — the edit pre-check and the human's picks
/// both assert through it (the wizard test's `_chipSelected` idiom).
bool _chipSelected(WidgetTester tester, String name) => tester
    .widget<FilterChip>(find.byKey(ValueKey('preset-form-chip-$name')))
    .selected;

/// Taps a pick chip (scrolling it into view first, the wizard test's
/// tap idiom) and settles the toggle.
Future<void> _tapChip(WidgetTester tester, String name) async {
  final chip = find.byKey(ValueKey('preset-form-chip-$name'));
  await tester.ensureVisible(chip);
  await tester.tap(chip);
  await tester.pump();
}

void main() {
  group('PresetFormDialog (issue #900)', () {
    testWidgets(
      'the toolchains and services are checkable chips grouped from the '
      'Catalogue, each labelled with its pinned version',
      (tester) async {
        await _pumpForm(tester, catalogue: _catalogueRows);

        // The group headings: the existing keys stay as the group headings
        // (the wizard's chip-group idiom).
        expect(find.text('Toolchains'), findsOneWidget);
        expect(find.text('Services'), findsOneWidget);

        // The two groups, each carrying exactly the Catalogue entries of
        // its kind — toolchains first, then services (the Catalogue's
        // order; the earlier group sits above the later one).
        final toolchainsGroup = find.byKey(
          const ValueKey('preset-form-toolchains-group'),
        );
        final servicesGroup = find.byKey(
          const ValueKey('preset-form-services-group'),
        );
        expect(toolchainsGroup, findsOneWidget);
        expect(servicesGroup, findsOneWidget);
        expect(
          tester.getTopLeft(toolchainsGroup).dy,
          lessThan(tester.getTopLeft(servicesGroup).dy),
        );
        expect(
          find.descendant(
            of: toolchainsGroup,
            matching: find.byType(FilterChip),
          ),
          findsNWidgets(3),
        );
        expect(
          find.descendant(of: servicesGroup, matching: find.byType(FilterChip)),
          findsNWidgets(2),
        );
        for (final name in ['node', 'flutter', 'rust']) {
          expect(
            find.descendant(
              of: toolchainsGroup,
              matching: find.byKey(ValueKey('preset-form-chip-$name')),
            ),
            findsOneWidget,
          );
        }
        for (final name in ['postgres', 'redis']) {
          expect(
            find.descendant(
              of: servicesGroup,
              matching: find.byKey(ValueKey('preset-form-chip-$name')),
            ),
            findsOneWidget,
          );
        }

        // Each chip carries the entry's name and its pinned version (the
        // Catalogue row's `version`).
        expect(find.text('node 22.14.0'), findsOneWidget);
        expect(find.text('flutter 3.50.1'), findsOneWidget);
        expect(find.text('rust 1.100.1'), findsOneWidget);
        expect(find.text('postgres 16'), findsOneWidget);
        expect(find.text('redis 7.4.0'), findsOneWidget);

        // No free typing for the two Catalogue fields: the comma-separated
        // text fields are gone — the chips are the affordance.
        expect(
          find.byKey(const ValueKey('preset-toolchains-field')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('preset-services-field')),
          findsNothing,
        );

        // Packages and sources STAY free-text (spec §5.1: the user's apt
        // additions outside the Catalogue).
        expect(
          find.byKey(const ValueKey('preset-packages-field')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('preset-sources-field')),
          findsOneWidget,
        );

        // The create flow pre-fills nothing beyond the chips: every chip
        // renders unselected (the section is host-global — no detection).
        for (final row in _catalogueRows) {
          expect(_chipSelected(tester, row.name), isFalse);
        }
      },
    );

    testWidgets(
      'picking toggles the descriptor\'s lists — the submit carries the '
      'typed lists, the wire shape unchanged',
      (tester) async {
        final repo = await _pumpForm(tester, catalogue: _catalogueRows);

        await tester.enterText(
          find.byKey(const ValueKey('preset-name-field')),
          'web-stack',
        );
        // The deferred show-caret scroll must settle before the chip taps:
        // the text edit schedules a show-on-screen callback, and once the
        // chip taps scroll the (now clipped) name field out of view, that
        // callback animates the dialog's scroll — and during an animated
        // scroll the Scrollable's IgnorePointer ignores pointers, which
        // would make the chip taps miss (the tap lands on the scroll
        // machinery instead of the chip).
        await tester.pumpAndSettle();

        // Tapping a chip toggles the entry's name in: node and postgres
        // light up; rust toggles on then off again (the toggle drops it).
        await _tapChip(tester, 'node');
        expect(_chipSelected(tester, 'node'), isTrue);
        await _tapChip(tester, 'postgres');
        expect(_chipSelected(tester, 'postgres'), isTrue);
        await _tapChip(tester, 'rust');
        expect(_chipSelected(tester, 'rust'), isTrue);
        await _tapChip(tester, 'rust');
        expect(_chipSelected(tester, 'rust'), isFalse);

        // The free apt lists stay typed (comma-separated tokens).
        await tester.enterText(
          find.byKey(const ValueKey('preset-packages-field')),
          'curl, jq',
        );
        await tester.enterText(
          find.byKey(const ValueKey('preset-sources-field')),
          'deb https://packages.example.com/debian',
        );

        await tester.tap(find.byKey(const ValueKey('preset-form-submit')));
        await tester.pumpAndSettle();

        // The submitted descriptor carries the picked names in the pick's
        // order — the typed lists, the wire shape unchanged.
        expect(repo.createdPresets, [
          const OrbPresetRecord(
            name: 'web-stack',
            toolchains: ['node'],
            services: ['postgres'],
            packages: ['curl', 'jq'],
            sources: ['deb https://packages.example.com/debian'],
          ),
        ]);
        // The dialog popped with the action's outcome.
        expect(find.byType(Dialog), findsNothing);
      },
    );

    testWidgets(
      'the edit flow pre-checks the descriptor\'s picks and replaces them '
      'whole',
      (tester) async {
        final repo = await _pumpForm(
          tester,
          existing: _webStackPreset,
          catalogue: _catalogueRows,
        );

        // The pre-check (issue #900): the existing descriptor's picks light
        // up their chips — the two toolchains and the service selected, the
        // rest not.
        expect(_chipSelected(tester, 'node'), isTrue);
        expect(_chipSelected(tester, 'flutter'), isTrue);
        expect(_chipSelected(tester, 'postgres'), isTrue);
        expect(_chipSelected(tester, 'rust'), isFalse);
        expect(_chipSelected(tester, 'redis'), isFalse);

        // The name is the immutable reference key: pre-filled and read-only
        // in edit; the free lists pre-fill from the descriptor (unchanged).
        final name = find.byKey(const ValueKey('preset-name-field'));
        expect(
          tester.widget<TextFormField>(name).controller?.text,
          'web-stack',
        );
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('preset-packages-field')),
              )
              .controller
              ?.text,
          'curl',
        );
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('preset-sources-field')),
              )
              .controller
              ?.text,
          'deb https://packages.example.com/debian',
        );

        // A full replacement: the service goes (the chip toggles off), the
        // toolchains stand.
        await _tapChip(tester, 'postgres');
        expect(_chipSelected(tester, 'postgres'), isFalse);

        await tester.tap(find.byKey(const ValueKey('preset-form-submit')));
        await tester.pumpAndSettle();

        // The edit carries the descriptor's typed lists under the immutable
        // name — the wire shape unchanged (no rename, no merge).
        expect(repo.editedPresets, [
          const OrbPresetRecord(
            name: 'web-stack',
            toolchains: ['node', 'flutter'],
            packages: ['curl'],
            sources: ['deb https://packages.example.com/debian'],
          ),
        ]);
        expect(find.byType(Dialog), findsNothing);
      },
    );

    testWidgets(
      'a failed Catalogue read leaves the chip area empty — never a crash',
      (tester) async {
        final repo = await _pumpForm(
          tester,
          catalogueError: const OrbsRepositoryError(500, 'internal_error'),
        );

        // The graceful degradation (issue #900, the wizard's idiom): no
        // chips, no groups — and the form still works: the free lists and
        // the submit stand, the descriptor carrying empty typed lists.
        expect(find.byType(FilterChip), findsNothing);
        expect(
          find.byKey(const ValueKey('preset-form-toolchains-group')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('preset-form-services-group')),
          findsNothing,
        );

        await tester.enterText(
          find.byKey(const ValueKey('preset-name-field')),
          'bare',
        );
        await tester.tap(find.byKey(const ValueKey('preset-form-submit')));
        await tester.pumpAndSettle();

        expect(repo.createdPresets, [const OrbPresetRecord(name: 'bare')]);
        expect(find.byType(Dialog), findsNothing);
      },
    );

    testWidgets('the form renders in the chosen locale (FR)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.locale = AppLocale.french;

      await _pumpForm(tester, catalogue: _catalogueRows, settings: settings);

      // The headings keep the existing keys' words (Toolchains / Services
      // are the same in FR); the free lists' labels render in FR.
      expect(find.text('Nouveau préréglage'), findsOneWidget);
      expect(find.text('Nom du préréglage'), findsOneWidget);
      expect(find.text('Toolchains'), findsOneWidget);
      expect(find.text('Services'), findsOneWidget);
      expect(find.text('Paquets'), findsOneWidget);
      expect(find.text('Sources'), findsOneWidget);
      // No English copy leaks into the FR render.
      expect(find.text('New image preset'), findsNothing);
      expect(find.text('Packages'), findsNothing);
    });
  });
}
