/// The Orbs tab's **Image presets** section (spec #846, issue #865): the
/// list of the stored image presets — each row the preset's name and its
/// composition summary (the Catalogue toolchains and services it picks, the
/// free apt packages and sources on top; GLOSSARY: Image preset, Catalogue,
/// Toolchain) — over the same bridge API the agent's `orb_presets` tool
/// lists from (`GET /api/orb/presets`): the UI and the tool are clients of
/// one boundary, and the UI's read carries no session (the human is
/// unrestricted — the #819 host-only guard's null/empty rule).
///
/// Riverpod (ADR-0011): the section reads the tab-scoped autoDispose
/// [orbPresetsProvider] — the fetched presets, the load flag and the last
/// error — which the tab keeps alive with a no-op listen and kicks off on
/// its mount, its re-entry re-bind and its refresh (the tab owns the load
/// timing, as it does for the orb grid). The create/edit/delete flows
/// (#866), the invitation (#872) and the wizard (#868–#871) build on this
/// same state; this ticket is the list.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../model/orb_preset.dart';
import '../orbs_providers.dart';

class ImagePresetsSection extends ConsumerWidget {
  const ImagePresetsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final state = ref.watch(orbPresetsProvider);
    final presets = state.presets;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const ValueKey('image-presets-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.t(AppStringKey.imagePresets),
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 6),
        if (state.error != null && presets == null)
          // The tier could not be read and nothing was fetched: the
          // section says so (the tab's own retry covers the list; the
          // refresh re-fetches the presets).
          Text(
            state.error!,
            style: TextStyle(fontSize: 13, color: scheme.error),
          )
        else if (presets == null)
          // The first load is in flight: the tab's spinner covers the gap,
          // the section shows its heading only.
          const SizedBox.shrink()
        else if (presets.isEmpty)
          Text(
            l10n.t(AppStringKey.noImagePresets),
            style: TextStyle(fontSize: 13, color: scheme.outline),
          )
        else
          for (final preset in presets)
            Padding(
              key: ValueKey('image-preset-${preset.name}'),
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    preset.name,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                  Text(
                    _composition(preset, l10n),
                    style: TextStyle(fontSize: 12, color: scheme.outline),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  /// The row's composition summary (issue #865): the Catalogue toolchains
  /// and services the preset picks, the free apt packages and sources on
  /// top — the non-empty segments only, in the descriptor's field order. A
  /// preset without picks says so (the agent tool renders the same fact):
  /// the row never renders bare.
  static String _composition(OrbPresetRecord preset, AppLocalizations l10n) {
    final parts = <String>[
      if (preset.toolchains.isNotEmpty)
        '${l10n.t(AppStringKey.presetToolchains)}: '
            '${preset.toolchains.join(', ')}',
      if (preset.services.isNotEmpty)
        '${l10n.t(AppStringKey.presetServices)}: '
            '${preset.services.join(', ')}',
      if (preset.packages.isNotEmpty)
        '${l10n.t(AppStringKey.presetPackages)}: '
            '${preset.packages.join(', ')}',
      if (preset.sources.isNotEmpty)
        '${l10n.t(AppStringKey.presetSources)}: '
            '${preset.sources.join(', ')}',
    ];
    return parts.isEmpty
        ? l10n.t(AppStringKey.presetNoPicks)
        : parts.join(' · ');
  }
}
