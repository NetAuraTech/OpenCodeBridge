/// The Orbs tab's **invitation section** (spec #846, issues #872, #873,
/// #892 and #917): the persistent migration invitation — the projects
/// **without** an image default (GLOSSARY: Image default, Invitation) —
/// carrying the five-point tutorial (issue #873): an inline paragraph and
/// the "What is an image preset?" sheet trigger, so the human understands
/// the model (catalogue presets, the mechanism base, the per-project
/// default) before configuring one. A project with a default is not
/// listed; when every project has one the section hides; it has no
/// dismiss button and no snooze (there is no "seen" flag anywhere): its
/// presence follows the data, so it re-appears whenever a project lacks a
/// default — the human dismisses it by configuring a default, not by
/// dismissing the section.
///
/// The section (issue #917) stands below the card grid as its own bordered
/// card: the invited projects wrap into mini-cards about three per row —
/// wide enough for the name and the canonical path to read (the #917
/// follow-up, the mockup), each carrying the GLOSSARY's promise
/// (Invitation) — the card's action opens the preset wizard over its
/// project (issue #892). The controls are the fold toggle, the tutorial
/// trigger and the mini-cards' actions: folding hides the mini-cards,
/// never the section.
///
/// The read (issue #872): one image-default fetch per project over the
/// sessions API's project list — the #855 store's client-side read answers
/// the stored preset name or `null`, and the absence **is** the invitation
/// state (a fact the UI renders, never an error).
///
/// Riverpod (ADR-0011): the section reads the tab-scoped autoDispose
/// [orbInvitationProvider] — the projects, the invited subset, the load
/// flag, the last error and the fold state — which the tab keeps alive with
/// a no-op listen and kicks off on its mount, its re-entry re-bind and its
/// refresh (the tab owns the load timing, as it does for the orb grid).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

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
    // the gap) and whenever no project lacks a default: the tab's own
    // content stands — no empty invitation shell, no zero-height
    // placeholder.
    if (state.loading) return const SizedBox.shrink();
    final projects = state.projects;
    if (projects == null) {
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
    final invited = state.invited;
    if (invited.isEmpty) return const SizedBox.shrink();
    // The section owns its padding, so hidden means zero footprint below
    // the grid (issue #917).
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        2 * mockupPadding,
        mockupSpacing,
        2 * mockupPadding,
        2 * mockupPadding,
      ),
      // The bordered card (issue #917): the invitation stands in its own
      // surface below the card grid.
      child: Container(
        key: const ValueKey('invitation-section'),
        padding: const EdgeInsets.all(1.5 * mockupPadding),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The fold toggle (no dismiss, no snooze: the invitation is
            // persistent, issue #872). Folding hides the mini-cards; the
            // header stays. The section's other controls are the tutorial
            // trigger and the mini-cards' wizard actions below (issues
            // #873 and #892).
            InkWell(
              key: const ValueKey('invitation-toggle'),
              onTap: () =>
                  ref.read(orbInvitationProvider.notifier).toggleCollapsed(),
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
                      l10n.t(AppStringKey.imageDefaultInvitation),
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
              // The invited projects as mini-cards (issue #917's follow-up,
              // the mockup): about three per row at most — wide enough for
              // the project name and its canonical path to read — flowing
              // below the section's explanation.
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
                      for (final project in invited)
                        SizedBox(
                          width: cardWidth,
                          child: _InvitationMiniCard(
                            project: project,
                            l10n: l10n,
                            onOpenWizard: () =>
                                _openWizard(context, ref, project.id),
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

  /// The mini-card's action (issue #892): the preset wizard (#868–#871)
  /// opens over the card's project through the create-orb gate's idiom
  /// (#874) — the same [PresetWizardSheet] surface, the same centered-dialog
  /// route (#901), the project the card acts on. The wizard may bind the
  /// project's image default (#871), so the invitation re-reads on the
  /// return: its presence follows the data (issue #872) — the configured
  /// card goes on the next read, and a declined wizard leaves it standing.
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

/// One invited project's mini-card (issue #917): the project's name and its
/// canonical path (the two-checkouts disambiguation — the same pair the
/// wizard's project picker shows), and the card's action (issue #892,
/// GLOSSARY: Invitation): the preset wizard opens over this project — the
/// image default is the project's, so the card carries its own entry point
/// (the create-orb gate's idiom, #874).
class _InvitationMiniCard extends StatelessWidget {
  const _InvitationMiniCard({
    required this.project,
    required this.l10n,
    required this.onOpenWizard,
  });

  final Project project;
  final AppLocalizations l10n;
  final VoidCallback onOpenWizard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: ValueKey('invitation-project-${project.id}'),
      padding: const EdgeInsets.all(1.5 * mockupPadding),
      decoration: BoxDecoration(
        // The same grey as the section card around it (the #917 follow-up,
        // the mockup): the border carries the card's outline, the fill
        // blends into the section's surface.
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant),
      ),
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
          const SizedBox(height: mockupSpacing),
          OutlinedButton(
            key: ValueKey('invitation-wizard-${project.id}'),
            onPressed: onOpenWizard,
            // The same small style as the panel's row buttons (issue
            // #917): the theme carries the shape, padding and compact
            // height, the widget the text size — the button reads like the
            // rest of the app's button family (the #917 follow-up).
            style: OutlinedButton.styleFrom(
              textStyle: const TextStyle(fontSize: 12),
            ),
            child: Text(l10n.t(AppStringKey.invitationOpenWizard)),
          ),
        ],
      ),
    );
  }
}
