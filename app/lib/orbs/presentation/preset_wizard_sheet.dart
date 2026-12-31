/// The image-preset wizard's surface (spec #846, issues #868, #869,
/// #870 and #871): one scrollable surface mirroring the create-orb sheet's
/// shape (ADR-0011), scaffolded in three sections — **SOURCE** (pick an
/// existing preset or create a new one) → **COMPOSITION** → **PREVIEW** —
/// and the **CONFIRM** (#871), the wizard's output. #901 opens it as a
/// **centered dialog** (the PresetFormDialog's idiom) and gates the
/// COMPOSITION and the PREVIEW on the SOURCE pick: they configure the
/// **new** preset only — an existing pick binds as-is (#871), so those
/// inputs configure nothing in the picked flow and stay hidden there.
/// #868 built the
/// scaffold and the SOURCE section; #869 builds the COMPOSITION section
/// in full — the grouped catalogue toolchain and service chips
/// pre-selected from the stack detection, the free apt packages and
/// sources, and the editable name with its slug validation surfaced as
/// named errors; #870 builds the PREVIEW section in full — the semantic
/// composition summary and the `.env` coherence alert; #871 builds the
/// CONFIRM in full — the named reusable preset bound as the project's
/// image default.
///
/// SOURCE lists the stored presets over the tab-scoped autoDispose
/// [orbPresetsProvider] — the client half's tier over the bridge's preset
/// API (`GET /api/orb/presets`, the same boundary the agent's `orb_presets`
/// tool lists from): each row the preset's name and its composition summary
/// (the Image presets section's row idiom, #865), the empty and error
/// states as the section does, plus the "create a new one" option — the
/// wizard's own new-composition flow, which hands off to the COMPOSITION
/// slot (#869 pre-fills it from stack detection).
///
/// COMPOSITION (issue #869) is the new preset's composition, sheet-scoped
/// state like the SOURCE pick: the editable name (its slug validation —
/// the bridge's rule mirrored client-side, each violation its named
/// error), the Catalogue's chips grouped toolchains / services over
/// `GET /api/orb/catalogue` (issue #847's read, fresh at open), and the
/// free apt packages and sources as **repeated rows** (issue #902 — the
/// shared [PresetRowsField]: one field per entry with its remove button,
/// the Add button appending rows). The stack detection — `GET
/// /api/orb/stacks` for the sheet's [projectId] (issue #867's read, fresh
/// at open) — pre-selects every detected chip when the human creates a new
/// one: the proposal is a review, not a research task, the human prunes.
/// An entry the catalogue marks unsatisfiable (issue #907 — neither the
/// base image nor an install recipe carries it) is never pre-selected and
/// renders as a disabled chip with the reason. Without a project there is
/// no detection and the composition starts
/// empty (stacks can be added manually); an existing pick binds as-is at
/// the confirm (#871) — the COMPOSITION is the new flow's composition.
///
/// PREVIEW (issue #870) is the composition's semantic summary — the
/// Catalogue picks at their **resolved pins** (the descriptor never
/// freezes a version; the build installs the catalogue's current pin,
/// spec §5.1), the free apt packages and sources on top, in the
/// descriptor's field order — and the `.env` **coherence alert**: a
/// service the project's `.env` declares (issue #867's detection set —
/// the entrypoint's exact keys with the local-host rule) that the **image**
/// does not carry fails the boot at the services stage (issue #862's
/// coherence rule), so the alert surfaces it at creation time instead. What
/// the image carries is the composition's picks **plus the base tier**
/// (issue #893, spec §5.2): postgres, redis, typesense and mailhog ride the
/// mechanism base (#849), so a `.env` declaring one is never named — the
/// boot's own coherence rule judges against the same two sources. The
/// confirm (#871) acts on the previewed composition.
///
/// CONFIRM (issue #871) is the wizard's output — a named, reusable preset
/// bound as the project's **image default** (GLOSSARY: Image default): the
/// new flow creates the preset over the bridge's preset API (`POST
/// /api/orb/presets`, #850's endpoint) and then binds it over the
/// image-defaults API (`POST /api/orb/image-defaults`, #855's store); a
/// picked existing preset binds as-is (no create). The bound outcome
/// replaces the sections, and its **Change** re-opens the wizard at the
/// picker — there is no clear-default action (spec #846 story 11).
///
/// The SOURCE pick is one exclusive radio group (the settings' selection
/// idiom): the preset names and [newPresetSource] — nothing is picked until
/// the human chooses. The pick is the sheet's own state (sheet-scoped, like
/// the create-orb sheet's form fields); #870–#871 build the later sections'
/// state on it (the pick tells them whether the composition is new —
/// detection pre-fill — or an existing preset, bound as-is at the confirm).
///
/// Riverpod (ADR-0011): the sheet is a consumer widget — the locale from
/// the app settings, the presets from the tab-scoped provider it keeps
/// alive by watching it, and the loads kicked off on mount, deferred out of
/// the widget lifecycle like the tab's kicks (the notifier guards a
/// re-issue, so a tab that already fetched makes the kick a no-op).
///
/// The entry points are separate tickets (#874's create-orb gate, the
/// invitation's action, a later Change-default re-open): the surface is
/// opened by its callers through `showDialog` — the centered-dialog route
/// (#901, the PresetFormDialog's idiom) — and the widget-seam tests open
/// it the same way.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../model/orb_catalogue.dart';
import '../orbs_providers.dart';
import '../orbs_repository.dart';
import 'image_presets_section.dart';
import 'preset_rows_field.dart';

/// The SOURCE radio group's value for the "create a new one" option (the
/// wizard's new-composition flow). A preset name is a path-safe lowercase
/// slug (`^[a-z0-9][a-z0-9-]*$` — the bridge's validation, spec #846), so
/// this value — outside that alphabet — can never collide with one: the
/// group's two kinds stay distinct whatever the tier holds.
const String newPresetSource = '#new';

/// The preset-name slug (issue #850, mirrored client-side for the wizard's
/// live validation — the bridge's store stays the arbiter): a lowercase
/// letter or digit first, then lowercase letters, digits or hyphens — the
/// name is the descriptor's path-safe filename.
final RegExp _presetSlug = RegExp(r'^[a-z0-9][a-z0-9-]*$');

/// The name's maximum length (issue #850's rule, mirrored client-side):
/// the descriptor stays a sane path segment.
const int _presetNameMaxLength = 64;

/// The reserved prefix (spec #846, issue #850's rule, mirrored
/// client-side): the base tag's vocabulary — a preset slug starting with
/// `base` is refused, so a preset name can never be confused with the base
/// image's tag.
const String _presetReservedPrefix = 'base';

class PresetWizardSheet extends ConsumerStatefulWidget {
  const PresetWizardSheet({super.key, this.projectId});

  /// The project whose checkout the stack detection reads (issue #867) —
  /// the entry points (#874's create-orb gate, the invitation's action,
  /// a later Change-default re-open) pass the project they act on; `null`
  /// reads no detection: the composition starts empty and stacks are added
  /// manually. The confirm's bind (#871) needs it too — the image default
  /// is the project's.
  final String? projectId;

  @override
  ConsumerState<PresetWizardSheet> createState() => _PresetWizardSheetState();
}

class _PresetWizardSheetState extends ConsumerState<PresetWizardSheet> {
  /// The SOURCE pick (issue #868): the picked preset's name, or
  /// [newPresetSource] for the new-composition flow — `null` until the
  /// human picks.
  String? _source;

  // The COMPOSITION's state (issue #869), sheet-scoped like the SOURCE
  // pick: the editable name, the picked catalogue names, the apt rows'
  // keys (issue #902 — the shared PresetRowsField holds the rows; the
  // preview and the confirm read the raw rows through these keys), and
  // the two composition reads.
  late final TextEditingController _name;
  final GlobalKey<PresetRowsFieldState> _packageRowsKey =
      GlobalKey<PresetRowsFieldState>();
  final GlobalKey<PresetRowsFieldState> _sourceRowsKey =
      GlobalKey<PresetRowsFieldState>();
  final Set<String> _picked = <String>{};

  /// The Catalogue rows the chips render from (issue #847's read) — `null`
  /// until the first successful load; a failed read leaves the chip area
  /// empty (the confirm's bridge-side validation is the arbiter, #871).
  List<OrbCatalogueRow>? _catalogue;

  /// The detected stacks (issue #867's read, fresh at open) by name and
  /// their catalogue kind — `null` until the read answers; a failed read
  /// pre-selects nothing (the composition starts empty — stacks can be
  /// added manually). The kinds are the confirm's fallback (#871): a pick
  /// the Catalogue read does not carry splits by the detection's kind.
  Map<String, OrbCatalogueKind?>? _detected;

  /// The `.env`-declared services (issue #870's coherence alert): the
  /// detection's service-kind names — issue #867's detection set, the
  /// entrypoint's exact `.env` keys with the local-host rule (the set
  /// #862's boot check runs against), fresh at open. `null` until the read
  /// answers; a failed read declares nothing (no alert — the composition
  /// starts empty, stacks added manually).
  Set<String>? _declaredServices;

  // The CONFIRM's state (issue #871), sheet-scoped like the pick: the
  // write in flight, the last refusal's message, the empty-name attempt
  // flag ("give it a name" lands at the confirm), and the bound preset's
  // name once the confirm succeeded.
  bool _confirming = false;
  String? _confirmError;
  bool _confirmAttempted = false;
  String? _bound;

  AppLocalizations get _l10n => AppLocalizations(
    ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
  );

  @override
  void initState() {
    super.initState();
    _name = TextEditingController();
    // The presets load is deferred out of the widget lifecycle like the
    // tab's kicks (the tab's initState pattern): the notifier's load
    // writes to its state, which Riverpod forbids during the widget's
    // initState / build. The tab that opened the sheet has usually kicked
    // the load already — the notifier guards a re-issue, so the kick is a
    // no-op then; standalone, the sheet is self-sufficient.
    //
    // The composition reads (issue #869) ride the same deferral: the
    // Catalogue and — when the sheet knows its project — the stack
    // detection, both fresh at open.
    scheduleMicrotask(() {
      if (!mounted) return;
      ref.read(orbPresetsProvider.notifier).load();
      _loadComposition();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// The composition reads (issue #869): the Catalogue (the chips' source —
  /// issue #847's read) and, when the sheet knows its project, the stack
  /// detection (the pre-fill — issue #867's read, fresh at open). Each read
  /// degrades on its own: a failed Catalogue leaves the chip area empty; a
  /// failed detection pre-selects nothing — the composition starts empty
  /// and stacks can be added manually. The catalogue's `satisfiable`
  /// statement (issue #907) prunes the pre-selected picks it marks
  /// unsatisfiable — the detection landing before this read is not
  /// guaranteed, so the prune runs when the read lands. The confirm's
  /// bridge-side validation is the arbiter (#871).
  Future<void> _loadComposition() async {
    final repository = ref.read(orbsProvider);
    if (repository == null) return;
    try {
      final catalogue = await repository.listCatalogue();
      if (!mounted) return;
      setState(() {
        _catalogue = catalogue;
        // Issue #907: the catalogue's statement prunes any pre-selected
        // pick it marks unsatisfiable (the detection may have landed before
        // this read — the load order is not guaranteed): the pre-fill never
        // proposes a pick the bridge would refuse `preset_recipe_missing`.
        _picked.removeWhere((name) => !_isSatisfiable(name));
      });
    } catch (_) {
      // The chip area stays empty — the read failed (see above).
    }
    final projectId = widget.projectId;
    if (projectId == null) return;
    try {
      final stacks = await repository.listStacks(projectId);
      if (!mounted) return;
      setState(() {
        _detected = {for (final stack in stacks) stack.name: stack.kind};
        // The `.env`-declared services (issue #870): the detection's
        // service-kind names — the entrypoint's exact keys with the
        // local-host rule (#867), the set #862's coherence check runs
        // against.
        _declaredServices = {
          for (final stack in stacks)
            if (stack.kind == OrbCatalogueKind.service) stack.name,
        };
        _applyDetection();
      });
    } catch (_) {
      // No pre-selection — the read failed (see above).
    }
  }

  /// The detection pre-fill (issues #867/#868): every detected stack is
  /// proposed **pre-selected** — the proposal is a review, not a research
  /// task, and the human prunes in the wizard — **except** an entry the
  /// catalogue marks unsatisfiable (issue #907: neither the base image nor
  /// an install recipe carries it — the bridge would refuse the pick). It
  /// applies to the new-
  /// composition flow only (picking "create a new one" activates it — the
  /// existing pick binds as-is at the confirm, #871), whenever its trigger
  /// lands first: the pick or the read.
  void _applyDetection() {
    final detected = _detected;
    if (_source != newPresetSource || detected == null) return;
    _picked.addAll([
      for (final name in detected.keys)
        if (_isSatisfiable(name)) name,
    ]);
  }

  /// Whether a catalogue name resolves (issue #907): the row's statement —
  /// the base image carries its install or the app ships an install recipe.
  /// `true` when the catalogue read has not landed or the row is absent —
  /// the detection pre-fill degrades to proposing everything, and the
  /// bridge's validation is the arbiter.
  bool _isSatisfiable(String name) {
    for (final row in _catalogue ?? const <OrbCatalogueRow>[]) {
      if (row.name == name) return row.satisfiable;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final presets = ref.watch(orbPresetsProvider);
    final bound = _bound;
    // The centered-dialog surface (#901, the PresetFormDialog's idiom):
    // the Dialog root, the 70% height cap, a sane max width, and one
    // scrollable wrapping the whole surface — the sections live inside
    // it; the bound outcome (issue #871) replaces them once the confirm
    // succeeded. The view-inset bottom padding was the bottom sheet's
    // keyboard artifact — the centered route drops it.
    return Dialog(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.t(AppStringKey.presetWizard),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('preset-wizard-close'),
                      icon: const Icon(Icons.close),
                      tooltip: l10n.t(AppStringKey.close),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (bound != null)
                  _boundSection(l10n, bound)
                else ...[
                  _sourceSection(presets, l10n),
                  // The COMPOSITION and the PREVIEW configure the **new**
                  // preset only (#901): an existing pick binds as-is at
                  // the confirm (#871) — those inputs configure nothing
                  // in the picked flow — and nothing renders before the
                  // human picks.
                  if (_source == newPresetSource) ...[
                    const SizedBox(height: 16),
                    _compositionSection(l10n),
                    const SizedBox(height: 16),
                    _previewSection(l10n),
                  ],
                  if (_source != null) ...[
                    const SizedBox(height: 16),
                    _confirmSection(l10n),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The **SOURCE** section (issue #868): pick an existing preset (each row
  /// the name + composition summary, the Image presets section's row
  /// idiom) or create a new one. One exclusive radio group over both kinds;
  /// the new flow is offered whatever the tier's state (an empty tier is
  /// exactly when the human creates one, and a failed read does not take
  /// the creation away).
  Widget _sourceSection(OrbPresetsState state, AppLocalizations l10n) {
    final presets = state.presets;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const ValueKey('preset-wizard-source-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(l10n, AppStringKey.presetWizardSource),
        const SizedBox(height: 4),
        RadioGroup<String>(
          groupValue: _source,
          onChanged: (value) {
            if (value == null) return;
            setState(() {
              _source = value;
              // A new pick supersedes the confirm's state: the stale
              // refusal clears, the empty-name attempt resets (#871).
              _confirmError = null;
              _confirmAttempted = false;
              // Picking "create a new one" activates the new composition —
              // the detection pre-fill applies what already landed (#869).
              if (value == newPresetSource) _applyDetection();
            });
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (state.error != null && presets == null)
                // The tier could not be read and nothing was fetched: the
                // sheet says so (the section's idiom, #865/#866).
                Text(
                  state.error!,
                  style: TextStyle(fontSize: 13, color: scheme.error),
                )
              else if (presets == null)
                // The first load is in flight: the sheet is the visible
                // surface (the tab's spinner is behind the route), so it
                // shows its own (the create-orb sheet's picker idiom).
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (presets.isEmpty)
                Text(
                  l10n.t(AppStringKey.noImagePresets),
                  style: TextStyle(fontSize: 13, color: scheme.outline),
                )
              else
                for (final preset in presets)
                  RadioListTile<String>(
                    key: ValueKey('preset-source-${preset.name}'),
                    value: preset.name,
                    title: Text(preset.name),
                    subtitle: Text(
                      presetCompositionSummary(preset, l10n),
                      style: TextStyle(fontSize: 12, color: scheme.outline),
                    ),
                    contentPadding: EdgeInsets.zero,
                  ),
              RadioListTile<String>(
                key: const ValueKey('preset-source-new'),
                value: newPresetSource,
                title: Text(l10n.t(AppStringKey.presetSourceCreateNew)),
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The **COMPOSITION** section (spec #846, issue #869): the new preset's
  /// composition — the editable name (its slug validation surfaced as named
  /// errors, the bridge's rule mirrored client-side), the Catalogue's chips
  /// grouped toolchains / services (issue #847's read) pre-selected from
  /// the stack detection when the human creates a new one (issue #867's
  /// read — every detection pre-selected, the human prunes), and the free
  /// apt packages and sources as repeated rows (issue #902 — the shared
  /// [PresetRowsField], one row per entry). An existing pick binds as-is at
  /// the confirm (#871) — this section is the new flow's composition.
  Widget _compositionSection(AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    final catalogue = _catalogue;
    final nameError = _nameError(l10n);
    return Column(
      key: const ValueKey('preset-wizard-composition-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(l10n, AppStringKey.presetWizardComposition),
        const SizedBox(height: 8),
        TextFormField(
          key: const ValueKey('preset-wizard-name-field'),
          controller: _name,
          textCapitalization: TextCapitalization.none,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: l10n.t(AppStringKey.presetName),
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (nameError != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              key: const ValueKey('preset-wizard-name-error'),
              nameError,
              style: TextStyle(fontSize: 13, color: scheme.error),
            ),
          ),
        if (catalogue != null) ...[
          const SizedBox(height: 12),
          _chipGroup(
            key: 'preset-wizard-toolchains-group',
            label: l10n.t(AppStringKey.presetToolchains),
            l10n: l10n,
            entries: [
              for (final entry in catalogue)
                if (entry.kind == OrbCatalogueKind.toolchain) entry,
            ],
          ),
          const SizedBox(height: 8),
          _chipGroup(
            key: 'preset-wizard-services-group',
            label: l10n.t(AppStringKey.presetServices),
            l10n: l10n,
            entries: [
              for (final entry in catalogue)
                if (entry.kind == OrbCatalogueKind.service) entry,
            ],
          ),
        ],
        const SizedBox(height: 12),
        // The free apt lists as repeated rows (issue #902): one field per
        // entry with its remove button, the Add button appending rows —
        // the shared widget the form dialog carries too. The new
        // composition starts empty: one empty row per list.
        PresetRowsField(
          key: _packageRowsKey,
          l10n: l10n,
          heading: AppStringKey.presetPackages,
          initialValues: const [],
          rowKeyPrefix: 'preset-wizard-packages',
          // The PREVIEW (#870) summarizes the rows: every mutation
          // rebuilds the sheet so the summary keeps up (the name field's
          // idiom).
          onChanged: () => setState(() {}),
        ),
        const SizedBox(height: 12),
        PresetRowsField(
          key: _sourceRowsKey,
          l10n: l10n,
          heading: AppStringKey.presetSources,
          initialValues: const [],
          rowKeyPrefix: 'preset-wizard-sources',
          onChanged: () => setState(() {}),
        ),
      ],
    );
  }

  /// One catalogue chip group (issue #869): a GLOSSARY kind, labelled with
  /// its word (Toolchains / Services), carrying the catalogue entries of
  /// that kind as chips — multi-select (the project picker's chip idiom,
  /// the create-orb sheet): a selected chip is a pick the preset carries,
  /// and the human prunes. An **unsatisfiable** entry (issue #907 — the
  /// row's `satisfiable` is false: neither the base image nor an install
  /// recipe carries it) renders as a **disabled chip** (`onSelected: null`)
  /// with the reason as its tooltip — the surface never proposes a pick the
  /// bridge would refuse; the stored pick set cannot hold one (the
  /// validation refuses), so the disabled chip's `selected` stays honest
  /// either way.
  Widget _chipGroup({
    required String key,
    required String label,
    required AppLocalizations l10n,
    required List<OrbCatalogueRow> entries,
  }) {
    return Column(
      key: ValueKey(key),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in entries)
              if (entry.satisfiable)
                FilterChip(
                  key: ValueKey('preset-wizard-chip-${entry.name}'),
                  label: Text(entry.name),
                  selected: _picked.contains(entry.name),
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      _picked.add(entry.name);
                    } else {
                      _picked.remove(entry.name);
                    }
                  }),
                )
              else
                // Issue #907: the entry the app cannot install yet —
                // neither the base image nor an install recipe carries it
                // — is a disabled chip (no tap) carrying the reason as its
                // tooltip.
                Tooltip(
                  message: l10n.t(AppStringKey.presetChipUnsatisfiable),
                  child: FilterChip(
                    key: ValueKey('preset-wizard-chip-${entry.name}'),
                    label: Text(entry.name),
                    selected: _picked.contains(entry.name),
                    onSelected: null,
                  ),
                ),
          ],
        ),
      ],
    );
  }

  /// The name's slug validation surfaced (issue #869): the bridge's rule
  /// mirrored client-side — an over-long name, the `^[a-z0-9][a-z0-9-]*$`
  /// alphabet, the reserved `base` prefix — each violation its named error
  /// (the bridge's named-error idiom, not a generic string). An empty name
  /// is not yet a violation: the confirm (#871) is where "give it a name"
  /// lands.
  String? _nameError(AppLocalizations l10n) {
    final name = _name.text.trim();
    if (name.isEmpty) {
      // An empty name is not yet a violation — until the confirm asks
      // for it (#871): "give it a name" lands there.
      return _confirmAttempted ? l10n.t(AppStringKey.presetNameRequired) : null;
    }
    if (name.length > _presetNameMaxLength) {
      return l10n.t(AppStringKey.presetNameTooLong);
    }
    if (!_presetSlug.hasMatch(name)) {
      return l10n.t(AppStringKey.presetNameInvalidSlug);
    }
    if (name.startsWith(_presetReservedPrefix)) {
      return l10n.t(AppStringKey.presetNameReservedPrefix);
    }
    return null;
  }

  /// The **PREVIEW** section (spec #846, issue #870): the composition's
  /// semantic summary — the Catalogue picks at their **resolved pins**
  /// (the descriptor never freezes a version; the build installs the
  /// catalogue's current pin, spec §5.1), the free apt packages and
  /// sources on top, in the descriptor's field order — one segment per
  /// line (the Image presets section's row idiom, #865). Below it, the
  /// `.env` **coherence alert**: a service the project's `.env` declares
  /// (issue #867's detection set — the entrypoint's exact keys with the
  /// local-host rule) that the image does not carry fails the boot at the
  /// services stage (issue #862's coherence rule), so the alert surfaces it
  /// at creation time instead. The image carries the composition's picks
  /// **plus the base tier** (issue #893, spec §5.2 — the mechanism base
  /// installs postgres, redis, typesense and mailhog, #849), which is the
  /// entrypoint's own rule: a declared service's binaries ride "the base
  /// image or the preset's Catalogue recipe". The confirm (#871) acts on the
  /// previewed composition.
  Widget _previewSection(AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    final rows = _catalogue ?? const <OrbCatalogueRow>[];
    final toolchains = [
      for (final row in rows)
        if (row.kind == OrbCatalogueKind.toolchain &&
            _picked.contains(row.name))
          row,
    ];
    final services = [
      for (final row in rows)
        if (row.kind == OrbCatalogueKind.service && _picked.contains(row.name))
          row,
    ];
    // The apt rows (issue #902): the raw rows through the field's state,
    // trim-empty rows dropped — the state is null before the composition
    // section mounts, and the rows start empty either way.
    final packages = _entries(_packageRowsKey.currentState?.values);
    final sources = _entries(_sourceRowsKey.currentState?.values);
    final missing = _missingDeclaredServices();
    final lines = <Widget>[
      if (toolchains.isNotEmpty)
        _summaryLine(l10n, AppStringKey.presetToolchains, [
          for (final row in toolchains) _resolvedLabel(row),
        ]),
      if (services.isNotEmpty)
        _summaryLine(l10n, AppStringKey.presetServices, [
          for (final row in services) _resolvedLabel(row),
        ]),
      if (packages.isNotEmpty)
        _summaryLine(l10n, AppStringKey.presetPackages, packages),
      if (sources.isNotEmpty)
        _summaryLine(l10n, AppStringKey.presetSources, sources),
    ];
    return Column(
      key: const ValueKey('preset-wizard-preview-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(l10n, AppStringKey.presetWizardPreview),
        const SizedBox(height: 8),
        if (lines.isEmpty)
          // The composition carries nothing: the row idiom says so (#865).
          Text(
            l10n.t(AppStringKey.presetNoPicks),
            style: TextStyle(fontSize: 13, color: scheme.outline),
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < lines.length; i++) ...[
                if (i > 0) const SizedBox(height: 4),
                lines[i],
              ],
            ],
          ),
        if (missing.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline, size: 16, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  key: const ValueKey('preset-wizard-coherence-alert'),
                  l10n.fmt(AppStringKey.presetCoherenceAlert, {
                    'services': missing.join(', '),
                  }),
                  style: TextStyle(fontSize: 13, color: scheme.error),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// One summary line (issue #870): the segment's label and its values —
  /// the Image presets section's row idiom (#865), one segment per line.
  Widget _summaryLine(
    AppLocalizations l10n,
    AppStringKey label,
    List<String> values,
  ) {
    return Text(
      '${l10n.t(label)}: ${values.join(', ')}',
      style: const TextStyle(fontSize: 13),
    );
  }

  /// One catalogue pick rendered semantically (issue #870): its name and
  /// its **resolved pin** — the catalogue's explicit version (the
  /// descriptor never freezes one; the build installs the catalogue's
  /// current pin, spec §5.1). A row whose version degraded to empty
  /// renders by name alone.
  String _resolvedLabel(OrbCatalogueRow row) =>
      row.version.isEmpty ? row.name : '${row.name} ${row.version}';

  /// The rows back to the wire's flat list (issue #902): trimmed, empty
  /// rows dropped — today's trim/empty-drop rule, applied per row.
  static List<String> _entries(List<String>? rows) => [
    for (final row in rows ?? const <String>[])
      if (row.trim().isNotEmpty) row.trim(),
  ];

  /// The `.env`-declared services the **image** does not carry (issue #870's
  /// coherence alert, corrected by issue #893): the detection's service-kind
  /// names — issue #867's detection set, the entrypoint's exact `.env` keys
  /// with the local-host rule (the set #862's boot check runs against) —
  /// minus **what the image carries**, which is two sources and no more:
  ///
  /// - the **base tier** ([baseTierServices], spec §5.2): postgres, redis,
  ///   typesense and mailhog ride the mechanism base, so every orb image
  ///   carries them whether or not the composition picks them — a `.env`
  ///   declaring one is never incoherent with the image;
  /// - the composition's **service picks**: the Catalogue rows of kind service
  ///   the human picked, each one layer of the generated preset Dockerfile.
  ///
  /// Those are exactly the entrypoint's own coherence rule (#862): a declared
  /// service's binaries "ride the base image or the preset's Catalogue
  /// recipe" — so the alert and the boot judge against the same image and fail
  /// on the same incoherence (a declared **mysql** the composition does not
  /// pick: the alert names it here, the boot fails there). The boot rule stays
  /// the arbiter: it checks the binaries in the image actually built.
  ///
  /// Empty when there is no detection (no project, or the read failed) or
  /// every declared service is carried. The detection's order is kept: the
  /// alert names the missing services deterministically.
  List<String> _missingDeclaredServices() {
    final declared = _declaredServices;
    if (declared == null || declared.isEmpty) return const [];
    final carried = <String>{
      ...baseTierServices,
      for (final row in _catalogue ?? const <OrbCatalogueRow>[])
        if (row.kind == OrbCatalogueKind.service && _picked.contains(row.name))
          row.name,
    };
    // The detection's order (the catalogue's enumeration): the alert names
    // the missing services deterministically.
    return [
      for (final name in declared)
        if (!carried.contains(name)) name,
    ];
  }

  /// The **CONFIRM** section (spec #846, issue #871): the wizard's output —
  /// the picked composition bound as the project's image default. The new
  /// flow creates the preset and then binds it ("create the preset and set
  /// as default"); a picked existing preset binds as-is ("set as default").
  /// The action needs the project (the default is the project's) and is
  /// disabled while its write is in flight; the last refusal's message
  /// renders above it.
  Widget _confirmSection(AppLocalizations l10n) {
    final isNew = _source == newPresetSource;
    return Column(
      key: const ValueKey('preset-wizard-confirm-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_confirmError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              key: const ValueKey('preset-wizard-confirm-error'),
              _confirmError!,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('preset-wizard-confirm'),
            onPressed: _confirming || widget.projectId == null
                ? null
                : () => unawaited(_confirm()),
            child: Text(
              l10n.t(
                isNew
                    ? AppStringKey.presetWizardConfirmCreate
                    : AppStringKey.presetWizardConfirmBind,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The bound outcome (issue #871): the confirmation replaces the three
  /// sections — the preset is bound, the wizard's job is done. Its only
  /// action is **Change**: re-open the wizard at the picker. There is no
  /// clear-default action (spec #846 story 11): changing the default is
  /// setting another one.
  Widget _boundSection(AppLocalizations l10n, String bound) {
    return Column(
      key: const ValueKey('preset-wizard-bound-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.check_circle,
              size: 16,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                key: const ValueKey('preset-wizard-bound'),
                l10n.fmt(AppStringKey.presetBound, {'name': bound}),
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('preset-wizard-change'),
            onPressed: _resetToPicker,
            child: Text(l10n.t(AppStringKey.presetWizardChange)),
          ),
        ),
      ],
    );
  }

  /// The confirm action (spec #846, issue #871): the wizard's output — a
  /// named, reusable preset bound as the project's **image default**
  /// (GLOSSARY: Image default). The new flow creates the preset over the
  /// bridge's preset API (`POST /api/orb/presets`, #850's endpoint) and
  /// then binds it over the image-defaults API (`POST /api/orb/image-defaults`,
  /// #855's store); a picked existing preset binds as-is (no create). The
  /// writes ride the repository directly — the same idiom as the section's
  /// reads — and the tier reloads on completion (success or failure): the
  /// sheet's own state carries the outcome.
  Future<void> _confirm() async {
    final source = _source;
    final projectId = widget.projectId;
    if (source == null || projectId == null || _confirming) return;
    final l10n = _l10n;
    final isNew = source == newPresetSource;
    final name = _name.text.trim();
    if (isNew && name.isEmpty) {
      // "Give it a name" lands here, at the confirm (#869's note): the
      // empty name is the confirm's refusal, not the field's.
      setState(() => _confirmAttempted = true);
      return;
    }
    final repository = ref.read(orbsProvider);
    if (repository == null) {
      setState(() {
        _confirmError = _confirmFailure(
          l10n,
          // The refused write is the flow's first: the new flow's create,
          // the picked flow's bind.
          !isNew,
          l10n.t(AppStringKey.cannotReachBridge),
        );
      });
      return;
    }
    setState(() {
      _confirming = true;
      _confirmError = null;
    });
    String? failure;
    var boundName = source;
    var binding = false;
    try {
      if (isNew) {
        final record = await repository.createPreset(
          name: name,
          toolchains: _pickedOf(OrbCatalogueKind.toolchain),
          services: _pickedOf(OrbCatalogueKind.service),
          // The apt rows (issue #902): the create carries what the rows
          // collected — the wizard's apt text reaches the descriptor (the
          // gap #902 closes: the form dialog already passed all four
          // lists). Trim-empty rows dropped, the wire's flat lists.
          packages: _entries(_packageRowsKey.currentState?.values),
          sources: _entries(_sourceRowsKey.currentState?.values),
        );
        boundName = record.name;
      }
      // The refusing write from here is the bind: the create either
      // succeeded or never ran (the picked flow binds as-is) — a refusal
      // names the bind (#871).
      binding = true;
      await repository.setImageDefault(projectId, boundName);
    } on OrbPresetError catch (e) {
      failure = _confirmFailure(l10n, binding, e.details ?? e.code);
    } on OrbsRepositoryError catch (e) {
      failure = _confirmFailure(
        l10n,
        binding,
        e.statusCode == 0 ? l10n.t(AppStringKey.cannotReachBridge) : e.message,
      );
    } catch (e) {
      failure = _confirmFailure(l10n, binding, '$e');
    }
    if (!mounted) return;
    // The tier reloads on completion (success or failure) — the created
    // preset's row belongs to the SOURCE list whatever the outcome.
    unawaited(ref.read(orbPresetsProvider.notifier).load());
    setState(() {
      _confirming = false;
      _confirmError = failure;
      _bound = failure == null ? boundName : null;
    });
  }

  /// The bound outcome's **Change** (issue #871): re-open the wizard at
  /// the picker — the pick, the composition and the outcome state all
  /// reset; the tier stands as reloaded by the confirm. The apt rows reset
  /// with the composition section (issue #902): hiding it disposes the
  /// rows field, and re-picking the new flow mounts it with one empty row
  /// again.
  void _resetToPicker() {
    setState(() {
      _source = null;
      _bound = null;
      _confirmError = null;
      _confirmAttempted = false;
      _picked.clear();
      _name.clear();
    });
  }

  /// The confirm failure's message (issue #871): the create-side or the
  /// bind-side refusal's named cause — the same mapping the presets
  /// notifier's mutations use (#866): a preset refusal's `details ?? code`,
  /// the wire message otherwise (status 0 is the unreachable bridge).
  String _confirmFailure(AppLocalizations l10n, bool binding, String detail) =>
      l10n.fmt(
        binding
            ? AppStringKey.couldNotSetImageDefault
            : AppStringKey.couldNotCreatePreset,
        {'detail': detail},
      );

  /// The catalogue kind of a picked name (issue #871's create body): the
  /// Catalogue row first, the detection's kind as the fallback — `null`
  /// when neither carries it (the bridge's create validation is the
  /// arbiter).
  OrbCatalogueKind? _kindOf(String name) {
    for (final row in _catalogue ?? const <OrbCatalogueRow>[]) {
      if (row.name == name) return row.kind;
    }
    return _detected?[name];
  }

  /// The picked names of one kind, in the pick's order (issue #871's
  /// create body: the descriptor's typed lists).
  List<String> _pickedOf(OrbCatalogueKind kind) => [
    for (final name in _picked)
      if (_kindOf(name) == kind) name,
  ];

  /// The section header (the Image presets section's heading idiom, #865):
  /// the scaffold's three sections are named the same way.
  Widget _sectionHeader(AppLocalizations l10n, AppStringKey title) {
    return Text(
      l10n.t(title),
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }
}
