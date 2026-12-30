/// The image-preset wizard's bottom sheet (spec #846, issue #868): one
/// scrollable sheet mirroring the create-orb sheet's shape (ADR-0011),
/// scaffolded in three sections — **SOURCE** (pick an existing preset or
/// create a new one) → **COMPOSITION** → **PREVIEW**. This ticket builds
/// the scaffold and the SOURCE section in full; COMPOSITION (#869) and
/// PREVIEW (#870–#871) are scaffold slots — their section containers
/// stand, their content does not.
///
/// SOURCE lists the stored presets over the tab-scoped autoDispose
/// [orbPresetsProvider] — the client half's tier over the bridge's preset
/// API (`GET /api/orb/presets`, the same boundary the agent's `orb_presets`
/// tool lists from): each row the preset's name and its composition summary
/// (the Image presets section's row idiom, #865), the empty and error
/// states as the section does, plus the "create a new one" option — the
/// wizard's own new-composition flow, whose handoff target is the
/// scaffold's COMPOSITION slot (#869 pre-fills it from stack detection;
/// the detection wiring is #869's, not this ticket's).
///
/// The SOURCE pick is one exclusive radio group (the settings' selection
/// idiom): the preset names and [newPresetSource] — nothing is picked until
/// the human chooses. The pick is the sheet's own state (sheet-scoped, like
/// the create-orb sheet's form fields); #869–#871 build the later sections'
/// state on it (the pick tells them whether the composition is new —
/// detection pre-fill — or an existing preset, bound as-is at the confirm).
///
/// Riverpod (ADR-0011): the sheet is a consumer widget — the locale from
/// the app settings, the presets from the tab-scoped provider it keeps
/// alive by watching it, and the load kicked off on mount, deferred out of
/// the widget lifecycle like the tab's kicks (the notifier guards a
/// re-issue, so a tab that already fetched makes the kick a no-op).
///
/// The entry points are separate tickets (#874's create-orb gate, the
/// invitation's action, #880's Change-default re-open): the sheet is opened
/// by its callers through `showModalBottomSheet` — the create-orb sheet's
/// route — and the widget-seam tests open it the same way.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../orbs_providers.dart';
import 'image_presets_section.dart';

/// The SOURCE radio group's value for the "create a new one" option (the
/// wizard's new-composition flow). A preset name is a path-safe lowercase
/// slug (`^[a-z0-9][a-z0-9-]*$` — the bridge's validation, spec #846), so
/// this value — outside that alphabet — can never collide with one: the
/// group's two kinds stay distinct whatever the tier holds.
const String newPresetSource = '#new';

class PresetWizardSheet extends ConsumerStatefulWidget {
  const PresetWizardSheet({super.key});

  @override
  ConsumerState<PresetWizardSheet> createState() => _PresetWizardSheetState();
}

class _PresetWizardSheetState extends ConsumerState<PresetWizardSheet> {
  /// The SOURCE pick (issue #868): the picked preset's name, or
  /// [newPresetSource] for the new-composition flow — `null` until the
  /// human picks.
  String? _source;

  @override
  void initState() {
    super.initState();
    // The presets load is deferred out of the widget lifecycle like the
    // tab's kicks (the tab's initState pattern): the notifier's load
    // writes to its state, which Riverpod forbids during the widget's
    // initState / build. The tab that opened the sheet has usually kicked
    // the load already — the notifier guards a re-issue, so the kick is a
    // no-op then; standalone, the sheet is self-sufficient.
    scheduleMicrotask(() {
      if (mounted) ref.read(orbPresetsProvider.notifier).load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final presets = ref.watch(orbPresetsProvider);
    // The create-orb sheet's shape (spec §9.3): the view-inset
    // padding, the 70% height cap, and one scrollable wrapping the whole
    // sheet — the three sections live inside it.
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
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
                _sourceSection(presets, l10n),
                const SizedBox(height: 16),
                _compositionSection(l10n),
                const SizedBox(height: 16),
                _previewSection(l10n),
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
            setState(() => _source = value);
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

  /// The **COMPOSITION** slot (spec #846): the scaffold's section
  /// container — #869 builds the content (the grouped catalogue toolchain
  /// and service chips, the free apt packages and sources, the editable
  /// name, the detection pre-fill). The container stands until then.
  Widget _compositionSection(AppLocalizations l10n) {
    return Column(
      key: const ValueKey('preset-wizard-composition-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [_sectionHeader(l10n, AppStringKey.presetWizardComposition)],
    );
  }

  /// The **PREVIEW** slot (spec #846): the scaffold's section container —
  /// #870–#871 build the content (the semantic summary, the `.env`
  /// coherence alert, the confirm: "create the preset and set as default"
  /// or "set as default"). The container stands until then.
  Widget _previewSection(AppLocalizations l10n) {
    return Column(
      key: const ValueKey('preset-wizard-preview-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [_sectionHeader(l10n, AppStringKey.presetWizardPreview)],
    );
  }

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
