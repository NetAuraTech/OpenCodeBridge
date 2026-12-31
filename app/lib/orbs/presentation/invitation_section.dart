/// The Orbs tab's **invitation section** (spec #846, issues #872, #873 and
/// #892): the persistent migration invitation — the projects **without**
/// an image default (GLOSSARY: Image default, Invitation) — carrying the
/// five-point tutorial (issue #873): an inline paragraph and the
/// "What is an image preset?" sheet trigger, so the human understands the
/// model (catalogue presets, the mechanism base, the per-project default)
/// before configuring one. A project with a default is not listed; when
/// every project has one the section hides; it has no dismiss button and
/// no snooze (there is no "seen" flag anywhere): its presence follows the
/// data, so it re-appears whenever a project lacks a default — the human
/// dismisses it by configuring a default, not by dismissing the section.
/// The controls are the fold toggle, the tutorial trigger and — the
/// GLOSSARY's promise (Invitation) — each row's action opening the preset
/// wizard over its project (issue #892): folding hides the rows, never
/// the section.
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
import '../../settings/settings_providers.dart';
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
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text(
                error,
                style: TextStyle(fontSize: 13, color: scheme.error),
              ),
            );
    }
    final invited = state.invited;
    if (invited.isEmpty) return const SizedBox.shrink();
    // The section owns its padding, so hidden means zero footprint above
    // the rebuild row.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        key: const ValueKey('invitation-section'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The fold toggle (no dismiss, no snooze: the invitation is
          // persistent, issue #872). Folding hides the rows; the header
          // stays. The section's other controls are the tutorial trigger
          // and the rows' wizard actions below (issues #873 and #892).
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
          // visible while folded (the fold hides the rows, never the
          // section's explanation).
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
          if (!state.collapsed)
            for (final project in invited)
              Padding(
                key: ValueKey('invitation-project-${project.id}'),
                padding: const EdgeInsets.only(top: 8),
                // The row indents under the header's chevron: the name and
                // its canonical path (the two-checkouts disambiguation —
                // the same pair the wizard's project picker shows), and
                // the row's action (issue #892, GLOSSARY: Invitation):
                // the preset wizard opens over this project — the image
                // default is the project's, so the row carries its own
                // entry point (the create-orb gate's idiom, #874).
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(width: 24),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            project.name,
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                          Text(
                            project.canonical,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.outline,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      key: ValueKey('invitation-wizard-${project.id}'),
                      onPressed: () => _openWizard(context, ref, project.id),
                      child: Text(l10n.t(AppStringKey.invitationOpenWizard)),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  /// The row's action (issue #892): the preset wizard (#868–#871) opens
  /// over the row's project through the create-orb gate's idiom (#874) —
  /// the same [PresetWizardSheet] surface, the same bottom-sheet route,
  /// the project the row acts on. The wizard may bind the project's image
  /// default (#871), so the invitation re-reads on the return: its
  /// presence follows the data (issue #872) — the configured row goes on
  /// the next read, and a declined wizard leaves it standing.
  Future<void> _openWizard(
    BuildContext context,
    WidgetRef ref,
    String projectId,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (wizardContext) => PresetWizardSheet(projectId: projectId),
    );
    if (context.mounted) {
      unawaited(ref.read(orbInvitationProvider.notifier).load());
    }
  }
}
