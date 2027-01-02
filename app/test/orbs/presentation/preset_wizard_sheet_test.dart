// The image-preset wizard's bottom sheet (spec #846, issues #868 and
// #869): the three-section scaffold (SOURCE → COMPOSITION → PREVIEW), the
// SOURCE section in full — the stored presets listed with their name and
// composition summary over the bridge's preset tier (`GET /api/orb/presets`,
// the same boundary the agent's `orb_presets` tool lists from), plus the
// "create a new one" option — and the COMPOSITION section (issue #869): the
// catalogue chips grouped toolchains / services pre-selected from the stack
// detection (`GET /api/orb/catalogue` + `GET /api/orb/stacks`, the client
// tier's reads), the free apt packages and sources as **repeated rows**
// (issue #902 — one field per entry with its remove button, the Add button
// appending rows; the submit drops the trim-empty rows), and the
// editable name with its slug validation surfaced as named errors — and the
// PREVIEW section (issue #870): the semantic composition summary (the
// Catalogue picks at their resolved pins, the apt rows' values) and the
// `.env` coherence alert when a declared service is absent from the
// **image** the composition builds — its picks alone (#910 / ADR-0017: the
// mechanism base installs no service unpicked, so a declared service the
// composition does not pick is always flagged) — and the CONFIRM (issue #871): the wizard's output, a named
// reusable preset bound as the project's image default (GLOSSARY: Image
// default) — "create the preset and set as default" for the new flow
// (create `POST /api/orb/presets`, then bind `POST /api/orb/image-defaults`),
// "set as default" for a picked existing preset (bind as-is), and the
// bound outcome's **Change** re-opening the wizard at the picker (there is
// no clear-default action, spec #846 story 11). The new flow's create
// carries the apt rows' values (issue #902 closes the gap: the wizard's
// apt text reaches the descriptor).
//
// Issue #901 gates the COMPOSITION and the PREVIEW on the SOURCE pick:
// they configure the **new** preset only — an existing pick binds as-is
// (#871), so the picked flow hides them — and opens the surface as a
// centered dialog (the PresetFormDialog's idiom) instead of a
// bottom-anchored sheet.
//
// Issue #907: an entry the Catalogue marks **unsatisfiable** — no install
// recipe carries it (#910 / ADR-0017: the base is mechanism-only) — renders
// as a **disabled chip** carrying the reason as its tooltip, and the
// detection pre-fill never pre-selects one: the surface never proposes a
// pick the bridge would refuse `preset_recipe_missing`.
//
// The surface is pumped through the `showDialog` route it will be opened
// in (#901, the orb_detail_sheet_test idiom): the entry points are separate
// tickets (#874's create-orb gate, the invitation's action, a later
// Change-default re-open), so this suite opens the surface itself — the
// route's modal barrier and the dialog inside it are part of what the tests
// pin, not a bare pump of the widget.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/orbs/model/orb_catalogue.dart';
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

/// The catalogue rows the composition read answers (issue #869's fake tier
/// over issue #847's wire shape): toolchains first, then services — the
/// catalogue's order.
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

/// The detected stacks the detection read answers (issue #867's detection
/// set — a root `package.json` manifest and a `.env` `PG_HOST` with a local
/// host): every detection proposes its catalogue pick pre-selected.
const _detectedStacks = [
  OrbStackRow(name: 'node', kind: OrbCatalogueKind.toolchain),
  OrbStackRow(name: 'postgres', kind: OrbCatalogueKind.service),
];

/// The unsatisfiable-chip hint copy (issue #907, copy narrowed by #910),
/// pinned inline — the locale key's EN answer the disabled chip carries as
/// its tooltip.
const _unsatisfiableHint =
    'The app cannot install this entry yet — no install recipe carries it.';

/// The catalogue rows the coherence-alert tests read (issue #870, narrowed
/// by #910 / ADR-0017): one toolchain plus **every** Catalogue service —
/// since the base is mechanism-only, every service the image carries rides
/// a composition pick, so a declared service the composition does not pick
/// is always legitimately flaggable. The pins are the catalogue's own (the
/// `_catalogueRows` fixture's idiom).
const _serviceCatalogueRows = [
  OrbCatalogueRow(
    name: 'node',
    kind: OrbCatalogueKind.toolchain,
    version: '22.14.0',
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
  OrbCatalogueRow(
    name: 'typesense',
    kind: OrbCatalogueKind.service,
    version: '28.0',
  ),
  OrbCatalogueRow(
    name: 'mailhog',
    kind: OrbCatalogueKind.service,
    version: '1.0.1',
  ),
  OrbCatalogueRow(
    name: 'mysql',
    kind: OrbCatalogueKind.service,
    version: '8.4.13',
  ),
];

/// The detected stacks the all-pruned case declares (issue #910): every
/// service with a local host — the detection's service set (issue #867),
/// in the catalogue's order.
const _allServicesStacks = [
  OrbStackRow(name: 'postgres', kind: OrbCatalogueKind.service),
  OrbStackRow(name: 'redis', kind: OrbCatalogueKind.service),
  OrbStackRow(name: 'typesense', kind: OrbCatalogueKind.service),
  OrbStackRow(name: 'mailhog', kind: OrbCatalogueKind.service),
];

/// The detected stacks the coherence-alert cases declare (issue #870):
/// node plus **mysql** — the declared services the alert tests prune.
const _mysqlStacks = [
  OrbStackRow(name: 'node', kind: OrbCatalogueKind.toolchain),
  OrbStackRow(name: 'mysql', kind: OrbCatalogueKind.service),
];

/// A scripted [OrbsRepository] for the wizard tests (no real bridge): the
/// preset tier's rows, the catalogue rows and the detected stacks the
/// composition reads answer (issue #869), the error each read throws, and
/// the gate that holds the preset fetch in flight. The confirm's writes
/// (issue #871) answer from the scripted errors too — the created presets
/// and the bound (project, preset) pairs are recorded for the assertions,
/// and the tier grows with each created preset (the confirm's reload
/// sees the new row). Anything else reaching the repository fails the
/// test loudly (the base class's real HTTP methods stand).
class _FakeOrbsRepository extends OrbsRepository {
  _FakeOrbsRepository({
    this.presets = const [],
    this.catalogue = const [],
    this.stacks = const [],
  }) : super(Uri.parse('http://bridge.test/'));

  List<OrbPresetRecord> presets;
  Object? presetsError;
  Completer<void>? presetsGate;
  var listPresetsCalls = 0;

  List<OrbCatalogueRow> catalogue;
  Object? catalogueError;
  List<OrbStackRow> stacks;
  Object? stacksError;
  var listStacksCalls = 0;
  final stackProjects = <String>[];

  // The confirm writes (issue #871): the created presets and the bound
  // (project, preset) pairs, plus the error each write throws.
  final createdPresets = <OrbPresetRecord>[];
  Object? createError;
  final binds = <(String, String)>[];
  Object? bindError;

  // The eager-build status rows (issue #935): what the confirm's
  // `_mutate(watchBuilds: true)` rides — empty by default (no build in
  // flight: the poll stops on its first read, and the notifier's load's
  // one read answers none).
  List<OrbPresetBuildStatus> presetBuilds = const [];

  @override
  Future<List<OrbPresetBuildStatus>> presetBuildStatus() async => presetBuilds;

  @override
  Future<List<OrbPresetRecord>> listPresets() async {
    listPresetsCalls++;
    final gate = presetsGate;
    if (gate != null) await gate.future;
    final error = presetsError;
    if (error is Object) throw error;
    return presets;
  }

  @override
  Future<OrbPresetRecord> createPreset({
    required String name,
    List<String> toolchains = const [],
    List<String> services = const [],
    List<String> packages = const [],
    List<String> sources = const [],
  }) async {
    final error = createError;
    if (error is Object) throw error;
    final record = OrbPresetRecord(
      name: name,
      toolchains: toolchains,
      services: services,
      packages: packages,
      sources: sources,
    );
    createdPresets.add(record);
    // The tier grows with the created preset (issue #871): the confirm's
    // reload sees the new row.
    presets = [...presets, record];
    return record;
  }

  @override
  Future<void> setImageDefault(String projectId, String preset) async {
    final error = bindError;
    if (error is Object) throw error;
    binds.add((projectId, preset));
  }

  @override
  Future<List<OrbCatalogueRow>> listCatalogue() async {
    final error = catalogueError;
    if (error is Object) throw error;
    return catalogue;
  }

  @override
  Future<List<OrbStackRow>> listStacks(String projectId) async {
    listStacksCalls++;
    stackProjects.add(projectId);
    final error = stacksError;
    if (error is Object) throw error;
    return stacks;
  }
}

/// Pumps the wizard through the centered-dialog route (#901) over
/// [orbsProvider] (and the settings locale, when seeded). The dialog opens
/// over the route's default 150 ms animation — the clock has to advance
/// past it — then the surface's deferred loads land on one more frame (the
/// fake's fetches are microtasks).
/// [projectId] is the sheet's detection subject (issue #869): `null` reads
/// no detection.
Future<_FakeOrbsRepository> _pumpWizard(
  WidgetTester tester, {
  List<OrbPresetRecord> presets = const [],
  Object? presetsError,
  Completer<void>? presetsGate,
  SettingsRepository? settings,
  String? projectId,
  List<OrbCatalogueRow> catalogue = const [],
  Object? catalogueError,
  List<OrbStackRow> stacks = const [],
  Object? stacksError,
  Object? createError,
  Object? bindError,
}) async {
  final repo = _FakeOrbsRepository(
    presets: presets,
    catalogue: catalogue,
    stacks: stacks,
  );
  repo.presetsError = presetsError;
  repo.presetsGate = presetsGate;
  repo.catalogueError = catalogueError;
  repo.stacksError = stacksError;
  repo.createError = createError;
  repo.bindError = bindError;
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
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => PresetWizardSheet(projectId: projectId),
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

/// Whether a catalogue chip renders selected (issue #869): the
/// FilterChip's selected state — the detection pre-fill and the human's
/// pruning both assert through it.
bool _chipSelected(WidgetTester tester, String name) => tester
    .widget<FilterChip>(find.byKey(ValueKey('preset-wizard-chip-$name')))
    .selected;

/// Types into the apt row at [index] of the list keyed [prefix] (issue
/// #902), scrolling it into view first (the chip tap idiom).
Future<void> _typeRow(
  WidgetTester tester,
  String prefix,
  int index,
  String text,
) async {
  final row = find.byKey(ValueKey('$prefix-row-$index'));
  await tester.ensureVisible(row);
  await tester.enterText(row, text);
}

/// Taps one of the list's row controls (issue #902) — the Add button
/// (`add`) or a row's remove button (`remove-<index>`) — scrolling it into
/// view first and settling the mutation.
Future<void> _tapRowControl(
  WidgetTester tester,
  String prefix,
  String name,
) async {
  final control = find.byKey(ValueKey('$prefix-$name'));
  await tester.ensureVisible(control);
  await tester.tap(control);
  await tester.pump();
}

void main() {
  group('PresetWizardSheet (issue #868)', () {
    testWidgets('the wizard is one scrollable centered dialog scaffolded in '
        'three sections', (tester) async {
      await _pumpWizard(tester, presets: [_webStackPreset]);

      // The centered-dialog route (#901): the dialog is a route's content
      // over a modal barrier.
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(ModalBarrier), findsWidgets);

      // One scrollable wraps the whole surface, and every section lives
      // inside it (the create-orb sheet's shape, spec #846).
      final scrollable = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(SingleChildScrollView),
      );
      expect(scrollable, findsOneWidget);

      // Nothing is picked yet (#901's gate): the SOURCE section stands,
      // the COMPOSITION and the PREVIEW — the new flow's inputs — are
      // hidden, and the confirm has no output to bind yet.
      expect(
        find.byKey(const ValueKey('preset-wizard-source-section')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-composition-section')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-preview-section')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('preset-wizard-confirm')), findsNothing);

      // Picking "create a new one" activates the new composition (#868's
      // handoff): the three-section scaffold stands — SOURCE, COMPOSITION
      // and PREVIEW (#869/#870) — each a keyed section container inside
      // the scrollable.
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();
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

    testWidgets('the composition and preview appear only for the new pick '
        '(#901)', (tester) async {
      await _pumpWizard(tester, presets: [_webStackPreset]);

      // No pick yet: the new flow's inputs are hidden — nothing is
      // configured until the human chooses.
      expect(
        find.byKey(const ValueKey('preset-wizard-composition-section')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-preview-section')),
        findsNothing,
      );

      // Picking the existing preset: it binds as-is at the confirm (#871)
      // — the composition configures nothing, so it stays hidden; the
      // confirm section stands (the bind flow renders in both modes).
      await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('preset-wizard-composition-section')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-preview-section')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-confirm-section')),
        findsOneWidget,
      );

      // Picking "create a new one": the composition and the preview —
      // the new flow's inputs — appear, and the confirm stands beside
      // them ("create the preset and set as default").
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('preset-wizard-composition-section')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-preview-section')),
        findsOneWidget,
      );
      expect(find.text('Create the preset and set as default'), findsOneWidget);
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
        // The row's summary says so — scoped to the SOURCE section (the
        // PREVIEW's empty state renders the same idiom, #870).
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('preset-wizard-source-section')),
            matching: find.text('(no picks)'),
          ),
          findsOneWidget,
        );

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
      // #901's gate: the COMPOSITION and the PREVIEW render for the new
      // pick — the FR copy asserts against the activated surface.
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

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

    testWidgets('the close button pops the dialog', (tester) async {
      await _pumpWizard(tester, presets: [_webStackPreset]);

      await tester.tap(find.byKey(const ValueKey('preset-wizard-close')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Image preset wizard'), findsNothing);
    });
  });

  group('PresetWizardSheet COMPOSITION (issue #869)', () {
    testWidgets('the catalogue chips render grouped toolchains / services, '
        'pre-selected from detection', (tester) async {
      final repo = await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _catalogueRows,
        stacks: _detectedStacks,
      );

      // The detection read is the sheet's project's, fresh at open
      // (issue #867: the read runs per open, no caching).
      expect(repo.listStacksCalls, greaterThanOrEqualTo(1));
      expect(repo.stackProjects, contains('p1'));

      // Picking "create a new one" activates the new composition — the
      // detection pre-fill case (#868's SOURCE handoff).
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The chips render grouped: the two GLOSSARY kinds, each its own
      // group carrying exactly the catalogue entries of that kind.
      expect(find.text('Toolchains'), findsOneWidget);
      expect(find.text('Services'), findsOneWidget);
      final toolchainsGroup = find.byKey(
        const ValueKey('preset-wizard-toolchains-group'),
      );
      expect(
        find.descendant(of: toolchainsGroup, matching: find.byType(FilterChip)),
        findsNWidgets(3),
      );
      for (final name in ['node', 'flutter', 'rust']) {
        expect(
          find.descendant(
            of: toolchainsGroup,
            matching: find.byKey(ValueKey('preset-wizard-chip-$name')),
          ),
          findsOneWidget,
        );
      }
      final servicesGroup = find.byKey(
        const ValueKey('preset-wizard-services-group'),
      );
      expect(
        find.descendant(of: servicesGroup, matching: find.byType(FilterChip)),
        findsNWidgets(2),
      );
      for (final name in ['postgres', 'redis']) {
        expect(
          find.descendant(
            of: servicesGroup,
            matching: find.byKey(ValueKey('preset-wizard-chip-$name')),
          ),
          findsOneWidget,
        );
      }

      // Pre-selected from detection: every detected stack is selected —
      // the proposal is a review, not a research task — and the
      // undetected entries are not.
      expect(_chipSelected(tester, 'node'), isTrue);
      expect(_chipSelected(tester, 'postgres'), isTrue);
      expect(_chipSelected(tester, 'flutter'), isFalse);
      expect(_chipSelected(tester, 'rust'), isFalse);
      expect(_chipSelected(tester, 'redis'), isFalse);
    });

    testWidgets('the human prunes a pre-selected chip and re-picks it', (
      tester,
    ) async {
      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _catalogueRows,
        stacks: _detectedStacks,
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The detection proposed postgres pre-selected; the human prunes it
      // (the chip toggles off) and re-picks it (toggles back on).
      final chip = find.byKey(const ValueKey('preset-wizard-chip-postgres'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
      expect(_chipSelected(tester, 'postgres'), isFalse);

      await tester.tap(chip);
      await tester.pump();
      expect(_chipSelected(tester, 'postgres'), isTrue);
    });

    testWidgets(
      'the detection pre-fill is the new flow\'s — an existing pick does '
      'not pre-select',
      (tester) async {
        await _pumpWizard(
          tester,
          presets: [_webStackPreset],
          projectId: 'p1',
          catalogue: _catalogueRows,
          stacks: _detectedStacks,
        );

        // Picking the existing preset binds it as-is at the confirm (#871)
        // — the composition is not the detection pre-fill case: #901 gates
        // it off the picked flow entirely.
        await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('preset-wizard-composition-section')),
          findsNothing,
        );

        // Picking "create a new one" activates the pre-fill (the read
        // already answered — the pick applies what landed): the
        // composition appears, every detection pre-selected.
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();
        expect(_chipSelected(tester, 'node'), isTrue);
        expect(_chipSelected(tester, 'postgres'), isTrue);
      },
    );

    testWidgets(
      'an unsatisfiable catalogue entry renders a disabled chip with the '
      'reason (issue #907)',
      (tester) async {
        await _pumpWizard(
          tester,
          catalogue: [
            ..._catalogueRows,
            const OrbCatalogueRow(
              name: 'future-db',
              kind: OrbCatalogueKind.service,
              version: '1.0',
              satisfiable: false,
            ),
          ],
        );
        // #901's gate: the composition fields render for the new pick.
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        // The entry the app cannot install yet — no install recipe carries
        // it (#910) — renders as a disabled chip: no tap callback
        // (`onSelected` null), the reason as its tooltip — the surface never
        // proposes a pick the bridge would refuse.
        final chip = find.byKey(const ValueKey('preset-wizard-chip-future-db'));
        expect(chip, findsOneWidget);
        expect(tester.widget<FilterChip>(chip).onSelected, isNull);
        expect(find.byTooltip(_unsatisfiableHint), findsOneWidget);
      },
    );

    testWidgets(
      'the detection pre-fill never pre-selects an unsatisfiable entry '
      '(issue #907)',
      (tester) async {
        await _pumpWizard(
          tester,
          catalogue: [
            ..._catalogueRows,
            const OrbCatalogueRow(
              name: 'future-tool',
              kind: OrbCatalogueKind.toolchain,
              version: '1.0',
              satisfiable: false,
            ),
          ],
          stacks: [
            ..._detectedStacks,
            const OrbStackRow(
              name: 'future-tool',
              kind: OrbCatalogueKind.toolchain,
            ),
          ],
          projectId: 'prj_1',
        );
        // Picking "create a new one" activates the pre-fill (the reads
        // already answered — the pick applies what landed).
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        // The satisfiable detections light up; the unsatisfiable one is
        // never pre-selected — the bridge would refuse the pick
        // (`preset_recipe_missing`).
        expect(_chipSelected(tester, 'node'), isTrue);
        expect(_chipSelected(tester, 'postgres'), isTrue);
        expect(_chipSelected(tester, 'future-tool'), isFalse);
      },
    );

    testWidgets('the free apt packages and sources are editable rows', (
      tester,
    ) async {
      await _pumpWizard(tester, catalogue: _catalogueRows);
      // #901's gate: the composition fields render for the new pick.
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The rows (issue #902): what the human types into a row is what the
      // row carries; the Add button appends a row, the remove button drops
      // it. The new composition starts with one empty row per list.
      expect(
        find.byKey(const ValueKey('preset-wizard-packages-row-0')),
        findsOneWidget,
      );
      await _typeRow(tester, 'preset-wizard-packages', 0, 'curl');
      await _tapRowControl(tester, 'preset-wizard-packages', 'add');
      expect(
        find.byKey(const ValueKey('preset-wizard-packages-row-1')),
        findsOneWidget,
      );
      await _typeRow(tester, 'preset-wizard-packages', 1, 'jq');
      await _typeRow(
        tester,
        'preset-wizard-sources',
        0,
        'deb https://packages.example.com/debian',
      );
      await tester.pump();

      expect(find.text('curl'), findsOneWidget);
      expect(find.text('jq'), findsOneWidget);
      expect(
        find.text('deb https://packages.example.com/debian'),
        findsOneWidget,
      );

      // The remove button drops its row — the rows re-index.
      await _tapRowControl(tester, 'preset-wizard-packages', 'remove-0');
      expect(
        find.byKey(const ValueKey('preset-wizard-packages-row-1')),
        findsNothing,
      );
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('preset-wizard-packages-row-0')),
            )
            .controller
            ?.text,
        'jq',
      );
    });

    testWidgets(
      'the name is editable and the slug validation surfaces as named '
      'errors',
      (tester) async {
        await _pumpWizard(tester, catalogue: _catalogueRows);
        // #901's gate: the name field renders for the new pick.
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        final name = find.byKey(const ValueKey('preset-wizard-name-field'));
        await tester.ensureVisible(name);

        // A name outside the slug alphabet surfaces the alphabet's named
        // error — the bridge's rule mirrored client-side (#850).
        await tester.enterText(name, 'Web Stack!');
        await tester.pump();
        const slugError =
            'The preset name must be a lowercase slug: a letter or digit '
            'first, then letters, digits or hyphens.';
        expect(find.text(slugError), findsOneWidget);

        // The reserved prefix surfaces its own named error — and the
        // alphabet's error yields to it.
        await tester.enterText(name, 'base-image');
        await tester.pump();
        expect(
          find.text('The "base" prefix is reserved for the base tag.'),
          findsOneWidget,
        );
        expect(find.text(slugError), findsNothing);

        // …and so does an over-long name.
        await tester.enterText(name, 'a' * 65);
        await tester.pump();
        expect(find.text('The preset name is too long.'), findsOneWidget);

        // A valid slug surfaces nothing.
        await tester.enterText(name, 'web-stack');
        await tester.pump();
        expect(find.text('The preset name is too long.'), findsNothing);
        expect(find.text(slugError), findsNothing);
        expect(
          find.text('The "base" prefix is reserved for the base tag.'),
          findsNothing,
        );
      },
    );

    testWidgets('the COMPOSITION renders in the chosen locale (FR)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.locale = AppLocale.french;

      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _catalogueRows,
        stacks: _detectedStacks,
        settings: settings,
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      expect(find.text('Nom du préréglage'), findsOneWidget);
      expect(find.text('Toolchains'), findsOneWidget);
      expect(find.text('Services'), findsOneWidget);
      expect(find.text('Paquets'), findsOneWidget);
      expect(find.text('Sources'), findsOneWidget);
      // The apt rows' headings stay the existing keys' words, and the rows'
      // Add button renders in FR (issue #902).
      expect(find.text('+ Ajouter'), findsNWidgets(2));

      // The slug validation surfaces in FR.
      final name = find.byKey(const ValueKey('preset-wizard-name-field'));
      await tester.ensureVisible(name);
      await tester.enterText(name, 'Web Stack!');
      await tester.pump();
      expect(
        find.text(
          'Le nom du préréglage doit être un slug minuscule : une lettre ou '
          'un chiffre d’abord, puis des lettres, des chiffres ou des '
          'tirets.',
        ),
        findsOneWidget,
      );
      // No English copy leaks into the FR render.
      expect(find.text('Preset name'), findsNothing);
      expect(find.text('Packages'), findsNothing);
      expect(find.text('+ Add'), findsNothing);
    });

    testWidgets('no project reads no detection — the composition starts '
        'empty', (tester) async {
      final repo = await _pumpWizard(tester, catalogue: _catalogueRows);
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The detection is the project's read (issue #867): without a
      // project there is nothing to detect — the chips render, none
      // pre-selected (stacks can be added manually).
      expect(repo.listStacksCalls, 0);
      expect(_chipSelected(tester, 'node'), isFalse);
      expect(_chipSelected(tester, 'postgres'), isFalse);
    });

    testWidgets(
      'a failed detection read leaves the composition un-pre-filled',
      (tester) async {
        await _pumpWizard(
          tester,
          projectId: 'p1',
          catalogue: _catalogueRows,
          stacksError: const OrbsRepositoryError(404, 'not_found'),
        );
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        // The proposal degrades to nothing: the chips render (the Catalogue
        // read stands on its own), none selected.
        expect(_chipSelected(tester, 'node'), isFalse);
        expect(_chipSelected(tester, 'postgres'), isFalse);
      },
    );
  });

  group('PresetWizardSheet PREVIEW (issue #870)', () {
    testWidgets('the semantic summary renders the full composition', (
      tester,
    ) async {
      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _catalogueRows,
        stacks: _detectedStacks,
      );
      // Picking "create a new one" activates the new composition — the
      // detection pre-fills node + postgres (#869).
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The free apt rows (issue #902 — one row per entry) and the
      // remaining chips, so the composition carries the full catalogue:
      // two toolchains, two services, packages, sources.
      await _typeRow(tester, 'preset-wizard-packages', 0, 'curl');
      await _tapRowControl(tester, 'preset-wizard-packages', 'add');
      await _typeRow(tester, 'preset-wizard-packages', 1, 'jq');
      await _typeRow(
        tester,
        'preset-wizard-sources',
        0,
        'deb https://packages.example.com/debian',
      );
      for (final name in ['flutter', 'redis']) {
        final chip = find.byKey(ValueKey('preset-wizard-chip-$name'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();
      }

      // The summary: the Catalogue picks at their resolved pins (the
      // descriptor never freezes a version — spec §5.1), the free apt
      // lists on top, in the descriptor's field order — one segment per
      // line, the Image presets section's row idiom (#865).
      expect(
        find.text('Toolchains: node 22.14.0, flutter 3.50.1'),
        findsOneWidget,
      );
      expect(find.text('Services: postgres 16, redis 7.4.0'), findsOneWidget);
      expect(find.text('Packages: curl, jq'), findsOneWidget);
      expect(
        find.text('Sources: deb https://packages.example.com/debian'),
        findsOneWidget,
      );

      // Every declared service is carried (the detection proposed postgres
      // pre-selected and the human adds redis): no coherence alert.
      expect(
        find.byKey(const ValueKey('preset-wizard-coherence-alert')),
        findsNothing,
      );
    });

    testWidgets(
      'the coherence alert appears when a declared service is absent from '
      'the composition',
      (tester) async {
        await _pumpWizard(
          tester,
          projectId: 'p1',
          catalogue: _serviceCatalogueRows,
          stacks: _mysqlStacks,
        );
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        // The detection proposed mysql pre-selected; the human prunes it —
        // and since #910 the image carries the composition's picks alone
        // (the base installs no service unpicked), so the image genuinely
        // lacks mysql: the incoherence #862 fails the boot on is real.
        final chip = find.byKey(const ValueKey('preset-wizard-chip-mysql'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();

        expect(
          find.byKey(const ValueKey('preset-wizard-coherence-alert')),
          findsOneWidget,
        );
        expect(
          find.text(
            'The project’s .env declares mysql, but this composition does '
            'not carry them — the orb would fail at boot. Pick them in the '
            'composition, or drop the declarations from the .env.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('the alert clears when the declared service is carried '
        'again', (tester) async {
      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _serviceCatalogueRows,
        stacks: _mysqlStacks,
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      final chip = find.byKey(const ValueKey('preset-wizard-chip-mysql'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('preset-wizard-coherence-alert')),
        findsOneWidget,
      );

      // Re-picking the service carries it again — the recipe layer lands in
      // the preset image: the alert clears.
      await tester.tap(chip);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('preset-wizard-coherence-alert')),
        findsNothing,
      );
    });

    testWidgets('a declared service the composition does not pick is '
        'flagged — the base-tier exemption is gone (issue #910)', (
      tester,
    ) async {
      // The `.env` declares all four services and the composition picks
      // none of them: since #910 the image carries the picks alone (the
      // mechanism base installs no service unpicked, ADR-0017), so every
      // declared service is legitimately flagged — the alert names all
      // four, in the detection's order.
      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _serviceCatalogueRows,
        stacks: _allServicesStacks,
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The detection pre-selected every declared service; the human prunes
      // all four — the composition carries no service pick at all.
      for (final name in ['postgres', 'redis', 'typesense', 'mailhog']) {
        final chip = find.byKey(ValueKey('preset-wizard-chip-$name'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();
        expect(_chipSelected(tester, name), isFalse);
      }

      expect(
        find.byKey(const ValueKey('preset-wizard-coherence-alert')),
        findsOneWidget,
      );
      expect(
        find.text(
          'The project’s .env declares postgres, redis, typesense, '
          'mailhog, but this composition does not carry them — the orb '
          'would fail at boot. Pick them in the composition, or drop the '
          'declarations from the .env.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the alert names the declared services the image lacks, in '
        'the detection\'s order — every unpicked one', (tester) async {
      // A `.env` declaring postgres, mysql and redis — in the detection's
      // order (the catalogue's enumeration, #847) — and the human prunes
      // all three: since #910 the image carries the picks alone, so the
      // alert names all three — the exact copy pins the named set.
      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _serviceCatalogueRows,
        stacks: const [
          OrbStackRow(name: 'postgres', kind: OrbCatalogueKind.service),
          OrbStackRow(name: 'mysql', kind: OrbCatalogueKind.service),
          OrbStackRow(name: 'redis', kind: OrbCatalogueKind.service),
        ],
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      for (final name in ['postgres', 'mysql', 'redis']) {
        final chip = find.byKey(ValueKey('preset-wizard-chip-$name'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();
      }

      expect(
        find.text(
          'The project’s .env declares postgres, mysql, redis, but this '
          'composition does not carry them — the orb would fail at boot. '
          'Pick them in the composition, or drop the declarations from '
          'the .env.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('an empty composition renders the no-picks line and no '
        'alert', (tester) async {
      // No project: no detection, nothing declared — the composition starts
      // empty (stacks can be added manually).
      await _pumpWizard(tester, catalogue: _catalogueRows);
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      expect(find.text('(no picks)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preset-wizard-coherence-alert')),
        findsNothing,
      );
    });

    testWidgets('the PREVIEW renders in the chosen locale (FR)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      settings.locale = AppLocale.french;

      await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _serviceCatalogueRows,
        stacks: _mysqlStacks,
        settings: settings,
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();

      // The summary renders in FR: the detection pre-fill (node, mysql)
      // and the typed apt rows (issue #902 — one row per entry).
      expect(find.text('Toolchains: node 22.14.0'), findsOneWidget);
      expect(find.text('Services: mysql 8.4.13'), findsOneWidget);
      await _typeRow(tester, 'preset-wizard-packages', 0, 'curl');
      await _tapRowControl(tester, 'preset-wizard-packages', 'add');
      await _typeRow(tester, 'preset-wizard-packages', 1, 'jq');
      await tester.pump();
      expect(find.text('Paquets: curl, jq'), findsOneWidget);

      // The coherence alert renders in FR when the declared service is
      // pruned — the image genuinely lacks mysql when the composition does
      // not pick it (#910: the picks alone carry the image).
      final chip = find.byKey(const ValueKey('preset-wizard-chip-mysql'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
      expect(
        find.text(
          'Le .env du projet déclare mysql, mais cette composition ne les '
          'porte pas — l’orb échouerait au démarrage. Sélectionnez-les dans '
          'la composition, ou retirez les déclarations du .env.',
        ),
        findsOneWidget,
      );

      // No English copy leaks into the FR render.
      expect(find.text('Packages: curl, jq'), findsNothing);
      expect(
        find.text(
          'The project’s .env declares mysql, but this composition does '
          'not carry them — the orb would fail at boot. Pick them in the '
          'composition, or drop the declarations from the .env.',
        ),
        findsNothing,
      );
    });
  });

  group('PresetWizardSheet CONFIRM (issue #871)', () {
    testWidgets('the confirm action is keyed off the pick', (tester) async {
      await _pumpWizard(
        tester,
        presets: [_webStackPreset],
        projectId: 'p1',
        catalogue: _catalogueRows,
      );

      // Nothing picked: no confirm action — the wizard has no output yet.
      expect(find.byKey(const ValueKey('preset-wizard-confirm')), findsNothing);

      // The new flow: the preset is created and then bound as the
      // project's image default.
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();
      expect(find.text('Create the preset and set as default'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('preset-wizard-confirm')),
            )
            .enabled,
        isTrue,
      );

      // The picked existing preset: bound as-is — no create.
      await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
      await tester.pump();
      expect(find.text('Set as default'), findsOneWidget);
      expect(find.text('Create the preset and set as default'), findsNothing);
    });

    testWidgets(
      'the new flow\'s confirm creates the preset and binds it as the '
      'project\'s image default',
      (tester) async {
        final repo = await _pumpWizard(
          tester,
          projectId: 'p1',
          catalogue: _catalogueRows,
          stacks: _detectedStacks,
        );
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        final name = find.byKey(const ValueKey('preset-wizard-name-field'));
        await tester.ensureVisible(name);
        await tester.enterText(name, 'web-new');
        await tester.pump();

        // The apt rows (issue #902): the create carries what the rows
        // collected — the wizard's apt text reaches the descriptor (the
        // gap #902 closes: the form dialog already passed all four lists).
        // One empty row stands behind the typed ones; the submit drops it.
        await _typeRow(tester, 'preset-wizard-packages', 0, 'curl');
        await _tapRowControl(tester, 'preset-wizard-packages', 'add');
        await _typeRow(tester, 'preset-wizard-packages', 1, 'jq');
        await _typeRow(
          tester,
          'preset-wizard-sources',
          0,
          'deb https://packages.example.com/debian',
        );
        await _tapRowControl(tester, 'preset-wizard-sources', 'add');

        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();

        // The create carries the composition's picks split by kind — the
        // detection pre-fill (node, postgres) in the pick's order — plus
        // the apt rows' values, the trim-empty rows dropped.
        expect(repo.createdPresets, [
          const OrbPresetRecord(
            name: 'web-new',
            toolchains: ['node'],
            services: ['postgres'],
            packages: ['curl', 'jq'],
            sources: ['deb https://packages.example.com/debian'],
          ),
        ]);
        // Then the bind: the project's image default names the created
        // preset (the same endpoints the section's CRUD rides, #866).
        expect(repo.binds, [('p1', 'web-new')]);
        expect(
          find.text(
            'Image preset "web-new" is now the project\'s image default.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('a picked existing preset binds as-is — no create', (
      tester,
    ) async {
      final repo = await _pumpWizard(
        tester,
        presets: [_webStackPreset],
        projectId: 'p1',
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
      await tester.pump();

      final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(repo.createdPresets, isEmpty);
      expect(repo.binds, [('p1', 'web-stack')]);
      expect(
        find.text(
          'Image preset "web-stack" is now the project\'s image default.',
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'the new flow\'s confirm with an empty name surfaces the name error '
      'and writes nothing',
      (tester) async {
        final repo = await _pumpWizard(
          tester,
          projectId: 'p1',
          catalogue: _catalogueRows,
        );
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();

        // "Give it a name" lands at the confirm (#869's note): the empty
        // name is the confirm's refusal, not the field's.
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pump();

        expect(find.text('Give the preset a name.'), findsOneWidget);
        expect(repo.createdPresets, isEmpty);
        expect(repo.binds, isEmpty);

        // Typing a name clears the error.
        final name = find.byKey(const ValueKey('preset-wizard-name-field'));
        await tester.ensureVisible(name);
        await tester.enterText(name, 'web-new');
        await tester.pump();
        expect(find.text('Give the preset a name.'), findsNothing);
      },
    );

    testWidgets(
      'the bound outcome\'s Change re-opens the wizard at the picker',
      (tester) async {
        await _pumpWizard(
          tester,
          presets: [_webStackPreset],
          projectId: 'p1',
          catalogue: _catalogueRows,
          stacks: _detectedStacks,
        );
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();
        final name = find.byKey(const ValueKey('preset-wizard-name-field'));
        await tester.ensureVisible(name);
        await tester.enterText(name, 'web-new');
        // The apt rows carry a value before the confirm (issue #902): the
        // reset check below proves the rows reset with the composition.
        // The deferred show-caret scroll settles before the confirm tap (the
        // form test's idiom): a pending show-on-screen animation from the
        // row's edit flips the dialog Scrollable's IgnorePointer to
        // ignoring, which would make the confirm tap miss.
        await _typeRow(tester, 'preset-wizard-packages', 0, 'curl');
        await tester.pumpAndSettle();
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();

        // The bound outcome replaced the three sections: the wizard's job
        // is done. Its only action is Change — there is no clear-default
        // action (spec #846 story 11: a set replaces the reference).
        final boundSection = find.byKey(
          const ValueKey('preset-wizard-bound-section'),
        );
        expect(boundSection, findsOneWidget);
        expect(
          find.descendant(of: boundSection, matching: find.byType(TextButton)),
          findsOneWidget,
        );
        expect(find.text('Change'), findsOneWidget);
        expect(find.text('Clear'), findsNothing);
        expect(
          find.byKey(const ValueKey('preset-wizard-source-section')),
          findsNothing,
        );

        // Change re-opens the wizard at the picker: nothing picked, the
        // composition empty again, and the tier reloaded by the confirm
        // carries the created preset's row.
        await tester.tap(find.byKey(const ValueKey('preset-wizard-change')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('preset-wizard-source-section')),
          findsOneWidget,
        );
        expect(_groupValue(tester), isNull);
        // #901's gate: at the picker nothing is picked, so the composition
        // and the preview are hidden again.
        expect(
          find.byKey(const ValueKey('preset-wizard-composition-section')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('preset-wizard-confirm')),
          findsNothing,
        );
        expect(
          find.text(
            'Image preset "web-new" is now the project\'s image default.',
          ),
          findsNothing,
        );
        // The composition is reset: re-activating the new pick (#901's
        // gate) surfaces the empty name field.
        await tester.tap(find.byKey(const ValueKey('preset-source-new')));
        await tester.pump();
        expect(tester.widget<TextFormField>(name).controller?.text, isEmpty);
        // The apt rows reset with the composition (issue #902): hiding the
        // section disposed the rows field, and the re-mount starts with one
        // empty row again — the typed 'curl' is gone.
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('preset-wizard-packages-row-0')),
              )
              .controller
              ?.text,
          isEmpty,
        );
        expect(
          find.byKey(const ValueKey('preset-source-web-new')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'the confirm and the bound outcome render in the chosen locale (FR)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final settings = await SettingsRepository.load();
        settings.locale = AppLocale.french;

        await _pumpWizard(
          tester,
          presets: [_webStackPreset],
          projectId: 'p1',
          settings: settings,
        );
        await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
        await tester.pump();

        expect(find.text('Définir par défaut'), findsOneWidget);
        expect(find.text('Set as default'), findsNothing);

        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Le préréglage d’image « web-stack » est désormais le défaut '
            'd’image du projet.',
          ),
          findsOneWidget,
        );
        expect(find.text('Changer'), findsOneWidget);
        // No English copy leaks into the FR render.
        expect(find.text('Change'), findsNothing);
        expect(
          find.text(
            'Image preset "web-stack" is now the project\'s image default.',
          ),
          findsNothing,
        );
      },
    );

    testWidgets('a create refusal surfaces its named cause and binds nothing', (
      tester,
    ) async {
      final repo = await _pumpWizard(
        tester,
        projectId: 'p1',
        catalogue: _catalogueRows,
        createError: const OrbPresetError(
          statusCode: 409,
          code: OrbPresetError.nameTaken,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-new')));
      await tester.pump();
      final name = find.byKey(const ValueKey('preset-wizard-name-field'));
      await tester.ensureVisible(name);
      await tester.enterText(name, 'web-new');
      final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(
        find.text('Could not create the image preset: preset_name_taken'),
        findsOneWidget,
      );
      expect(repo.binds, isEmpty);
      expect(
        find.byKey(const ValueKey('preset-wizard-bound-section')),
        findsNothing,
      );
      // The confirm stays: the refusal is the sheet's to surface, the
      // human retries or changes the pick.
      expect(
        find.byKey(const ValueKey('preset-wizard-confirm')),
        findsOneWidget,
      );
    });

    testWidgets('a bind refusal surfaces its named cause', (tester) async {
      await _pumpWizard(
        tester,
        presets: [_webStackPreset],
        projectId: 'p1',
        bindError: const OrbPresetError(
          statusCode: 404,
          code: OrbPresetError.notFound,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
      await tester.pump();

      final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(
        find.text('Could not set the image default: preset_not_found'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preset-wizard-bound-section')),
        findsNothing,
      );
    });

    testWidgets(
      'without a project the confirm action is disabled — the default is '
      'the project\'s',
      (tester) async {
        await _pumpWizard(tester, presets: [_webStackPreset]);
        await tester.tap(find.byKey(const ValueKey('preset-source-web-stack')));
        await tester.pump();

        // The section renders (the pick is the wizard's output), but the
        // bind needs the project the default belongs to.
        final confirm = find.byKey(const ValueKey('preset-wizard-confirm'));
        expect(confirm, findsOneWidget);
        expect(tester.widget<FilledButton>(confirm).enabled, isFalse);
      },
    );
  });
}
