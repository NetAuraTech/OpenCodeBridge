/// The image preset create/edit form dialog (spec #846, issue #866; the
/// Catalogue pick chips, issue #900): the composition fields over the same
/// wire shape the agent's `orb_presets` tool writes — the name (the
/// globally-unique reference key, read-only in edit: the edit is a full
/// replacement with no rename), the **Catalogue picks as checkable chips**,
/// and the **free apt lists as repeated rows** (issue #902 — one field per
/// entry with its remove button, the Add button appending rows; GLOSSARY:
/// Image preset, Catalogue, Toolchain).
///
/// The toolchains and services are **not free text** (issue #900): the
/// Catalogue (#847) is a fixed, known set and a name it does not carry is
/// refused `toolchain_unknown` at the bridge (spec §5.2), so the form picks
/// from it — the wizard's chip idiom (#869): the Catalogue read
/// (`GET /api/orb/catalogue`, issue #847 — the same read the wizard's
/// COMPOSITION uses, fresh at open) renders one checkable chip per entry,
/// **grouped by kind** (toolchains, then services — the Catalogue's order),
/// each chip labelled with the entry's **name and its pinned version** (the
/// Catalogue row's `version`); tapping toggles the entry's name in the
/// descriptor's list. The read failing degrades gracefully — the chip area
/// stays empty, like the wizard's — never a crash. **Packages** and
/// **sources** stay free text: they are the user's apt additions *outside*
/// the Catalogue (spec §5.1) — carried as the shared [PresetRowsField]'s
/// repeated rows (issue #902), with the existing content rules (#850's
/// contract, consumed by the build per #891).
///
/// The section is host-global: no project context, no stack detection, no
/// pre-fill beyond the chips — the chips showing the whole Catalogue **are**
/// the affordance. The edit flow pre-checks the existing descriptor's picks
/// (its toolchains/services names light up their chips). The submitted
/// descriptor still carries the typed lists (the picked names) — the wire
/// shape is unchanged (`createPreset` / `editPreset` signatures untouched),
/// and typing can no longer produce a `toolchain_unknown`.
///
/// The dialog submits through the tab-scoped [orbPresetsProvider]'s
/// notifier — the repository behind it is the app-level [orbsProvider], the
/// same bridge API the tool writes from — and pops with the action's
/// snackbar message (the success names the preset, a refusal its named
/// cause); the section shows it. The bridge half stays plain Dart and
/// validates the descriptor authoritatively: the refusals
/// (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
/// `preset_recipe_missing`, `preset_not_found`) arrive as the notifier's
/// message — and the catalogue row carries the `satisfiable` statement
/// (issue #907, narrowed by #910): an entry the app carries no install
/// recipe for renders as a disabled chip with the reason, so the form
/// cannot even propose a pick the bridge would refuse.
///
/// Riverpod (ADR-0011): the client half's form — the locale comes from the
/// app settings, the mutation from the tab-scoped notifier, the Catalogue
/// read from the app-level repository.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/presentation/settings_card.dart';
import '../../settings/settings_providers.dart';
import '../model/orb_catalogue.dart';
import '../model/orb_preset.dart';
import '../orbs_providers.dart';
import 'preset_rows_field.dart';

class PresetFormDialog extends ConsumerStatefulWidget {
  const PresetFormDialog({super.key, this.existing});

  /// The preset being edited; `null` is the create flow. Edit replaces the
  /// descriptor whole under the immutable name (the name is the reference
  /// key — no rename).
  final OrbPresetRecord? existing;

  @override
  ConsumerState<PresetFormDialog> createState() => _PresetFormDialogState();
}

class _PresetFormDialogState extends ConsumerState<PresetFormDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;

  /// The apt lists' rows (issue #902): the shared [PresetRowsField] holds
  /// one row per entry — the submit reads the raw rows through these keys
  /// and drops the trim-empty ones (the wire's flat lists, unchanged). The
  /// create flow starts with one empty row; the edit pre-fills one row per
  /// existing entry (`existing.packages` / `existing.sources`).
  final GlobalKey<PresetRowsFieldState> _packageRowsKey =
      GlobalKey<PresetRowsFieldState>();
  final GlobalKey<PresetRowsFieldState> _sourceRowsKey =
      GlobalKey<PresetRowsFieldState>();

  /// The Catalogue picks by kind (issue #900): the checked chips toggle the
  /// entry's name in the descriptor's typed list — the wire's flat lists,
  /// carried unchanged at submit. The edit pre-check seeds them from the
  /// existing descriptor; the create flow starts empty (the chips showing
  /// the whole Catalogue are the affordance).
  final Set<String> _pickedToolchains = <String>{};
  final Set<String> _pickedServices = <String>{};

  /// The Catalogue rows the chips render from (issue #900): the wizard's
  /// read (issue #847's `GET /api/orb/catalogue`, fresh at open) — `null`
  /// until the first successful load; a failed read leaves the chip area
  /// empty (the wizard's graceful degradation — never a crash).
  List<OrbCatalogueRow>? _catalogue;

  /// True while the write is in flight: submit and close are disabled and
  /// the submit carries the busy label.
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    // The edit pre-check (issue #900): the existing descriptor's picks
    // light up their chips. The create flow pre-fills nothing beyond the
    // chips — the section is host-global (no project, no detection).
    if (existing != null) {
      _pickedToolchains.addAll(existing.toolchains);
      _pickedServices.addAll(existing.services);
    }
    // The Catalogue read is deferred out of the widget lifecycle like the
    // wizard's composition reads (preset_wizard_sheet's initState): fresh
    // at open, and a failure leaves the chip area empty.
    scheduleMicrotask(() {
      if (!mounted) return;
      _loadCatalogue();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// The Catalogue read (issue #900): the wizard's read — issue #847's
  /// `GET /api/orb/catalogue` through the app-level repository. A failed
  /// read leaves the chip area empty (the wizard's graceful degradation);
  /// the submit stands without the two Catalogue lists, and the bridge's
  /// validation stays the arbiter.
  Future<void> _loadCatalogue() async {
    final repository = ref.read(orbsProvider);
    if (repository == null) return;
    try {
      final catalogue = await repository.listCatalogue();
      if (!mounted) return;
      setState(() => _catalogue = catalogue);
    } catch (_) {
      // The chip area stays empty — the read failed (see above).
    }
  }

  /// The rows back to the wire's flat list (issue #902): trimmed, empty
  /// rows dropped — today's trim/empty-drop rule, applied per row.
  static List<String> _entries(List<String>? rows) => [
    for (final row in rows ?? const <String>[])
      if (row.trim().isNotEmpty) row.trim(),
  ];

  Future<void> _submit() async {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    setState(() => _busy = true);
    final existing = widget.existing;
    final name = _name.text.trim();
    // The picked Catalogue names (issue #900) in the pick's order — the
    // descriptor's typed lists: the wire shape is unchanged.
    final toolchains = _pickedToolchains.toList();
    final services = _pickedServices.toList();
    // The apt rows (issue #902): the raw rows through the field's state,
    // trim-empty rows dropped — the wire's flat lists, unchanged.
    final packages = _entries(_packageRowsKey.currentState?.values);
    final sources = _entries(_sourceRowsKey.currentState?.values);
    final notifier = ref.read(orbPresetsProvider.notifier);
    final result = existing == null
        ? await notifier.createPreset(
            name: name,
            toolchains: toolchains,
            services: services,
            packages: packages,
            sources: sources,
          )
        : await notifier.editPreset(
            name: name,
            toolchains: toolchains,
            services: services,
            packages: packages,
            sources: sources,
          );
    if (!mounted) return;
    Navigator.of(context).pop(result.message);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final editing = widget.existing != null;
    final catalogue = _catalogue;
    return Dialog(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    editing
                        ? l10n.t(AppStringKey.editPresetTitle)
                        : l10n.t(AppStringKey.newImagePreset),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 16),
                  SettingsField(
                    label: l10n.t(AppStringKey.presetName),
                    child: TextFormField(
                      key: const ValueKey('preset-name-field'),
                      controller: _name,
                      readOnly: editing,
                      textCapitalization: TextCapitalization.none,
                      autocorrect: false,
                      validator: (value) => (value ?? '').trim().isEmpty
                          ? l10n.t(AppStringKey.presetNameRequired)
                          : null,
                    ),
                  ),
                  const SizedBox(height: 12),
                  // The Catalogue picks as checkable chips (issue #900):
                  // grouped by kind — toolchains, then services, the
                  // Catalogue's order — the chip area empty until the read
                  // answers (a failed read degrades like the wizard's).
                  if (catalogue != null) ...[
                    _chipGroup(
                      key: 'preset-form-toolchains-group',
                      label: l10n.t(AppStringKey.presetToolchains),
                      l10n: l10n,
                      entries: [
                        for (final entry in catalogue)
                          if (entry.kind == OrbCatalogueKind.toolchain) entry,
                      ],
                      picked: _pickedToolchains,
                    ),
                    _chipGroup(
                      key: 'preset-form-services-group',
                      label: l10n.t(AppStringKey.presetServices),
                      l10n: l10n,
                      entries: [
                        for (final entry in catalogue)
                          if (entry.kind == OrbCatalogueKind.service) entry,
                      ],
                      picked: _pickedServices,
                    ),
                  ],
                  // The apt lists as repeated rows (issue #902): one field
                  // per entry with its remove button, the Add button
                  // appending rows — the shared widget both preset surfaces
                  // carry. The create flow starts with one empty row; the
                  // edit pre-fills one row per existing entry.
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: PresetRowsField(
                      key: _packageRowsKey,
                      l10n: l10n,
                      heading: AppStringKey.presetPackages,
                      initialValues: widget.existing?.packages ?? const [],
                      rowKeyPrefix: 'preset-form-packages',
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: PresetRowsField(
                      key: _sourceRowsKey,
                      l10n: l10n,
                      heading: AppStringKey.presetSources,
                      initialValues: widget.existing?.sources ?? const [],
                      rowKeyPrefix: 'preset-form-sources',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        key: const ValueKey('preset-form-close'),
                        onPressed: _busy
                            ? null
                            : () => Navigator.of(context).pop(),
                        child: Text(l10n.t(AppStringKey.cancel)),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const ValueKey('preset-form-submit'),
                        onPressed: _busy ? null : _submit,
                        child: Text(
                          _busy
                              ? l10n.t(
                                  editing
                                      ? AppStringKey.presetSaving
                                      : AppStringKey.creating,
                                )
                              : l10n.t(
                                  editing
                                      ? AppStringKey.save
                                      : AppStringKey.create,
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One Catalogue chip group (issue #900): the wizard's chip idiom
  /// (preset_wizard_sheet's `_chipGroup`, #869) — a GLOSSARY kind, labelled
  /// with its word (the existing `presetToolchains` / `presetServices` keys
  /// stay as the group headings), carrying the Catalogue entries of that
  /// kind as checkable chips: each chip the entry's **name and its pinned
  /// version** (the Catalogue row's `version` — the descriptor never
  /// freezes one; the build installs the Catalogue's current pin, spec
  /// §5.1), and tapping toggles the entry's name in the descriptor's typed
  /// list. No free typing for these two fields: the `toolchain_unknown`
  /// refusal is unreachable by typing here. An **unsatisfiable** entry
  /// (issue #907, narrowed by #910 — the row's `satisfiable` is false: the
  /// app carries no install recipe for it) renders as a **disabled chip**
  /// (`onSelected: null`) with the reason as its tooltip — the surface's
  /// statement of what the bridge would refuse; the stored pick set cannot
  /// hold one (the validation refuses), so the disabled chip's `selected`
  /// stays honest either way. The idiom is mirrored, not
  /// extracted: the wizard's chips label by name alone and carry one shared
  /// pick set (the detection pre-fill, #869), the form's by name + version
  /// over two typed sets — the surfaces stay visually consistent without
  /// refactoring the wizard.
  Widget _chipGroup({
    required String key,
    required String label,
    required AppLocalizations l10n,
    required List<OrbCatalogueRow> entries,
    required Set<String> picked,
  }) {
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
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
                    key: ValueKey('preset-form-chip-${entry.name}'),
                    label: Text(_chipLabel(entry)),
                    selected: picked.contains(entry.name),
                    onSelected: (selected) => setState(() {
                      if (selected) {
                        picked.add(entry.name);
                      } else {
                        picked.remove(entry.name);
                      }
                    }),
                  )
                else
                  // Issue #907 (narrowed by #910): the entry the app
                  // cannot install yet — no install recipe carries it — is
                  // a disabled chip (no tap) carrying the reason as its
                  // tooltip: the surface never proposes a pick the bridge
                  // would refuse `preset_recipe_missing`.
                  Tooltip(
                    message: l10n.t(AppStringKey.presetChipUnsatisfiable),
                    child: FilterChip(
                      key: ValueKey('preset-form-chip-${entry.name}'),
                      label: Text(_chipLabel(entry)),
                      selected: picked.contains(entry.name),
                      onSelected: null,
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  /// The chip's label (issue #900): the entry's name and its **pinned
  /// version** — the Catalogue row's `version` (the wizard's resolved-label
  /// idiom, #870: a row whose version degraded to empty renders by name
  /// alone).
  static String _chipLabel(OrbCatalogueRow entry) =>
      entry.version.isEmpty ? entry.name : '${entry.name} ${entry.version}';
}
