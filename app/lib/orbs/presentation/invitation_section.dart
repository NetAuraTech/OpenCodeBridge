/// The Orbs tab's **project image defaults** section (spec #846, issues
/// #872, #873, #892, #917 and #931): the single per-project
/// image-defaults surface — **every project** carries a card, whatever its
/// default state (issue #931 shifted the section's identity from the
/// invitations to the project image defaults):
///
/// - a project **without** an image default (GLOSSARY: Image default,
///   Invitation) keeps its invitation mini-card — the #917 idiom: name +
///   canonical path + the wizard-open action (issue #892). The #872
///   persistence contract holds for that state: the invitation stands until
///   a default is set, never dismissable — the human dismisses it by
///   configuring a default, not by dismissing the section;
/// - a project **with** a default renders a card showing its current
///   default (the preset name) plus a **Change** action that re-opens
///   [PresetWizardSheet] over the project (issue #931) — the
///   change-default entry point. The wizard re-opens as-is, no change mode:
///   an existing pick binds and replaces (#871 bind-as-is) or a newly
///   created one binds (also a valid change); the bind path carries the
///   store's replacement semantics, and there is no clear-default action
///   (spec #846: a default changes by being set again). Running orbs keep
///   their image; the next spawn uses the new default.
///
/// The section is a standing surface while projects exist (issue #931): it
/// no longer disappears once every project is configured. It hides while
/// the first load is in flight (the tab's spinner covers the gap), on a
/// failed read, or when there are no projects at all — no empty shell, no
/// zero-height placeholder. It carries the five-point tutorial (issue
/// #873): an inline paragraph and the "What is an image preset?" sheet
/// trigger, so the human understands the model (catalogue presets, the
/// mechanism base, the per-project default) before configuring one. It has
/// no dismiss button and no snooze (there is no "seen" flag anywhere); the
/// fold hides the mini-cards, never the section.
///
/// The section (issue #917) stands below the card grid as its own bordered
/// card: the project cards wrap into mini-cards about three per row — wide
/// enough for the name and the canonical path to read (the #917
/// follow-up, the mockup), each carrying the GLOSSARY's promise
/// (Invitation). The controls are the fold toggle, the tutorial trigger and
/// the mini-cards' actions: folding hides the mini-cards, never the section.
///
/// The read (issue #872): one image-default fetch per project over the
/// sessions API's project list — the #855 store's client-side read answers
/// the stored preset name or `null`, and the absence **is** the invitation
/// state (a fact the UI renders, never an error). Every project is served
/// with its preset (issue #931).
///
/// Riverpod (ADR-0011): the section reads the tab-scoped autoDispose
/// [orbInvitationProvider] — the rows (every project with its image
/// default), the load flag, the last error and the fold state — which the
/// tab keeps alive with a no-op listen and kicks off on its mount, its
/// re-entry re-bind and its refresh (the tab owns the load timing, as it
/// does for the orb grid).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/components/action_button.dart';
import '../../core/ui/components/app_card.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../../settings/settings_providers.dart';
import '../model/project.dart';
import '../orbs_providers.dart';
import 'image_preset_tutorial.dart';
import 'preset_wizard_sheet.dart';

class InvitationSection extends ConsumerWidget {
  const InvitationSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final state = ref.watch(orbInvitationProvider);
    final scheme = Theme.of(context).colorScheme;
    // Hidden while the first load is in flight (the tab's spinner covers
    // the gap) and whenever there are no projects at all: the tab's own
    // content stands — no empty shell, no zero-height placeholder.
    if (state.loading) return const SizedBox.shrink();
    final rows = state.rows;
    if (rows == null) {
      // Nothing was fetched: the load failed, and the section says so (the
      // tab's own retry covers the grid; the refresh re-reads the
      // defaults).
      final error = state.error;
      return error == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.fromLTRB(
                2 * mockupPadding,
                mockupSpacing,
                2 * mockupPadding,
                0,
              ),
              child: Text(
                error,
                style: TextStyle(fontSize: 13, color: scheme.error),
              ),
            );
    }
    // The standing surface (issue #931): while projects exist the section
    // stands whatever their defaults — every project carries a card. It
    // hides only with no projects at all, and the section owns its padding,
    // so hidden means zero footprint below the grid (issue #917).
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        2 * mockupPadding,
        mockupSpacing,
        2 * mockupPadding,
        2 * mockupPadding,
      ),
      // The bordered card (issue #917): the section stands in its own
      // surface below the card grid.
      child: AppCard(
        key: const ValueKey('invitation-section'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The fold toggle (no dismiss, no snooze: the section's
            // presence follows the data — it stands while projects exist,
            // issues #872 and #931). Folding hides the mini-cards; the
            // header stays. The section's other controls are the tutorial
            // trigger and the mini-cards' actions below (issues #873, #892
            // and #931).
            InkWell(
              key: const ValueKey('invitation-toggle'),
              onTap: () =>
                  ref.read(orbInvitationProvider.notifier).toggleCollapsed(),
              // The section's tap ink stays off (issue #926's review): the
              // shell Material would paint the splash where the opaque
              // Container used to hide it.
              splashFactory: NoSplash.splashFactory,
              child: Row(
                children: [
                  Icon(
                    state.collapsed ? Icons.chevron_right : Icons.expand_more,
                    size: 20,
                    color: scheme.onSurface,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      l10n.t(AppStringKey.projectImageDefaults),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // The tutorial (issue #873): the inline paragraph and the sheet
            // trigger — the explainer the invitation carries. Both stay
            // visible while folded (the fold hides the mini-cards, never
            // the section's explanation).
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                key: const ValueKey('invitation-paragraph'),
                l10n.t(AppStringKey.imageDefaultInvitationParagraph),
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
            ),
            InkWell(
              key: const ValueKey('invitation-tutorial-trigger'),
              onTap: () => showImagePresetTutorial(context),
              // The section's tap ink stays off (issue #926's review), as
              // on the fold toggle above.
              splashFactory: NoSplash.splashFactory,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  l10n.t(AppStringKey.whatIsImagePreset),
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.primary,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
            if (!state.collapsed) ...[
              const SizedBox(height: mockupSpacing),
              // The project cards (issue #917's follow-up, the mockup):
              // about three per row at most — wide enough for the project
              // name and its canonical path to read — flowing below the
              // section's explanation. Every project carries one (issue
              // #931): the invitation mini-card for the projects without a
              // default, the configured card for the ones with.
              LayoutBuilder(
                builder: (context, constraints) {
                  const spacing = mockupSpacing;
                  final fitWidth = _miniCardWidth + spacing;
                  final fitted = (constraints.maxWidth + spacing) ~/ fitWidth;
                  final columns = fitted < 1 ? 1 : (fitted > 3 ? 3 : fitted);
                  final gaps = spacing * (columns - 1);
                  final cardWidth = (constraints.maxWidth - gaps) / columns;
                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: [
                      for (final row in rows)
                        SizedBox(
                          width: cardWidth,
                          child: _InvitationMiniCard(
                            project: row.project,
                            preset: row.preset,
                            l10n: l10n,
                            onOpenWizard: () =>
                                _openWizard(context, ref, row.project.id),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The mini-card's action (issues #892 and #931): the preset wizard
  /// (#868–#871) opens over the card's project through the create-orb
  /// gate's idiom (#874) — the same [PresetWizardSheet] surface, the same
  /// centered-dialog route (#901), the project the card acts on. The
  /// invitation card's action opens the wizard to configure the project's
  /// image default (#871); the configured card's **Change** re-opens the
  /// same wizard over the project to change it (#931) — the wizard re-opens
  /// as-is, no change mode: an existing pick binds and replaces (#871
  /// bind-as-is), a newly created one binds (also a valid change). The bind
  /// path carries the store's replacement semantics; the wizard may bind,
  /// so the invitation provider re-reads on the return either way: the
  /// cards follow the data — the configured card reflects the new default
  /// on the next read, and a declined wizard leaves the card standing.
  Future<void> _openWizard(
    BuildContext context,
    WidgetRef ref,
    String projectId,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => PresetWizardSheet(projectId: projectId),
    );
    if (context.mounted) {
      unawaited(ref.read(orbInvitationProvider.notifier).load());
    }
  }
}

/// The width an invitation mini-card reads best at (issue #917): the
/// three-per-row cap flows from it — the cards stretch to fill their row's
/// columns rather than sitting at a fixed width (the #917 follow-up, the
/// mockup's readable paths).
const double _miniCardWidth = 240;

/// One project's mini-card (issues #917 and #931): the project's name and
/// its canonical path (the two-checkouts disambiguation — the same pair the
/// wizard's project picker shows), then the card's action by the project's
/// default state.
///
/// A project **without** an image default keeps the invitation mini-card
/// (the #917 idiom, issue #892, GLOSSARY: Invitation): the preset wizard
/// opens over this project to configure one — the image default is the
/// project's, so the card carries its own entry point (the create-orb
/// gate's idiom, #874).
///
/// A project **with** a default renders its current default (the preset
/// name) plus a **Change** action (#931) that re-opens the same wizard over
/// the project — the change-default entry point; the wizard re-opens as-is
/// and the bind path carries the store's replacement semantics (spec #846:
/// no clear-default action — a default changes by being set again).
class _InvitationMiniCard extends StatelessWidget {
  const _InvitationMiniCard({
    required this.project,
    required this.preset,
    required this.l10n,
    required this.onOpenWizard,
  });

  final Project project;

  /// The project's image default (issue #931): the stored preset name, or
  /// `null` when the project has none — the invitation state (issue #872),
  /// which renders the invitation mini-card's wizard action.
  final String? preset;

  final AppLocalizations l10n;
  final VoidCallback onOpenWizard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      key: ValueKey(
        preset == null
            ? 'invitation-project-${project.id}'
            : 'image-default-project-${project.id}',
      ),
      // The same grey as the section card around it (the #917 follow-up,
      // the mockup): the border carries the card's outline, the fill
      // blends into the section's surface. The mini-card sits a step
      // tighter than the section card around it (radius 10 against 12).
      radius: 10,
      child: Column(
        // The children read left-aligned and size to their content (the
        // #917 follow-up): the name, the path and the action sit at the
        // card's left edge — the button keeps the family's content size
        // instead of stretching across the card, so the label's padding
        // reads exactly like every other button's.
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            project.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 2),
          Text(
            project.canonical,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: scheme.outline),
          ),
          // The configured card's current default (issue #931): the
          // preset name the project's image default references — the
          // GLOSSARY's word (Image default) carries the label.
          if (preset != null) ...[
            const SizedBox(height: 2),
            Text(
              key: ValueKey('image-default-${project.id}'),
              l10n.fmt(AppStringKey.currentImageDefault, {'preset': preset}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
          ],
          const SizedBox(height: mockupSpacing),
          ActionButton(
            // The invitation state keeps the #917 idiom's keys; the
            // configured card's Change action carries the feature's
            // (#931 — the change-default entry point).
            buttonKey: ValueKey(
              preset == null
                  ? 'invitation-wizard-${project.id}'
                  : 'image-default-change-${project.id}',
            ),
            variant: ActionButtonVariant.outlined,
            compact: true,
            onPressed: onOpenWizard,
            child: Text(
              // The Change label is the wizard's own (#871's
              // presetWizardChange): the same word, the same act —
              // changing the default is re-picking one (no duplication).
              l10n.t(
                preset == null
                    ? AppStringKey.invitationOpenWizard
                    : AppStringKey.presetWizardChange,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
