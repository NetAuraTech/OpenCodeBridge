/// The invitation's five-point tutorial (spec #846, issue #873): the
/// "What is an image preset?" sheet — the explainer the invitation
/// (issue #872's section) carries, so the human understands the model
/// before configuring one: the Catalogue's picks composed into a preset,
/// the shared mechanism base, the preset image built from the picks, the
/// per-project image default the invitation exists for, and the legacy
/// provenance the orb card names (GLOSSARY: Image preset, Catalogue,
/// Toolchain, Image default, Legacy image).
///
/// The sheet mirrors the create-orb sheet pattern (spec §9.3): a bottom
/// sheet, scrollable content capped at 70% of the screen, a close
/// control. The inline paragraph and the trigger live in the invitation
/// section; the sheet's content is static localized copy — no reads, no
/// state of its own.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';

/// Opens the tutorial sheet from the invitation's trigger (issue #873).
Future<void> showImagePresetTutorial(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const ImagePresetTutorialSheet(),
  );
}

/// The sheet's five points, in teaching order (issue #873): what a preset
/// is (the Catalogue's picks composed into it), the mechanism base every
/// image builds on, the preset image built from the picks, the per-
/// project image default the invitation exists for, and the legacy
/// provenance — why existing orbs update differently.
const _points = <(AppStringKey, AppStringKey)>[
  (AppStringKey.tutorialCatalogueTitle, AppStringKey.tutorialCatalogueBody),
  (AppStringKey.tutorialBaseTitle, AppStringKey.tutorialBaseBody),
  (AppStringKey.tutorialPresetImageTitle, AppStringKey.tutorialPresetImageBody),
  (
    AppStringKey.tutorialImageDefaultTitle,
    AppStringKey.tutorialImageDefaultBody,
  ),
  (AppStringKey.tutorialLegacyTitle, AppStringKey.tutorialLegacyBody),
];

class ImagePresetTutorialSheet extends ConsumerWidget {
  const ImagePresetTutorialSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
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
              key: const ValueKey('preset-tutorial-sheet'),
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.t(AppStringKey.whatIsImagePreset),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('preset-tutorial-close'),
                      icon: const Icon(Icons.close),
                      tooltip: l10n.t(AppStringKey.close),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < _points.length; i++)
                  _point(context, l10n, i + 1, _points[i]),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One tutorial point: its title over its body, keyed for the test seam.
  Widget _point(
    BuildContext context,
    AppLocalizations l10n,
    int number,
    (AppStringKey, AppStringKey) point,
  ) {
    return Padding(
      key: ValueKey('preset-tutorial-point-$number'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.t(point.$1),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            l10n.t(point.$2),
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
