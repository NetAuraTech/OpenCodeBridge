/// The Orbs tab's **Image presets** section (spec #846, issues #865, #866
/// and #917): the stored image presets — each row the preset's name, its
/// composition summary (the Catalogue toolchains and services it picks, the
/// free apt packages and sources on top; GLOSSARY: Image preset, Catalogue,
/// Toolchain) and its references (the projects whose image default names
/// it, issue #864) — over the same bridge API the agent's `orb_presets`
/// tool writes from (`GET`/`POST`/`PUT`/`DELETE /api/orb/presets`): the UI
/// and the tool are clients of one boundary, and the UI's calls carry no
/// session (the human is unrestricted — the #819 host-only guard's
/// null/empty rule).
///
/// The eager build's status (issue #935): creating or editing a preset
/// kicks its image build in the background on the bridge, and each row
/// carries the build's indicator beside its name — the **infinite loader**
/// while the build is in flight, the **small red failure badge** (the
/// reason on tap) when the preset's last eager build failed. The indicators
/// read the status surface (`GET /api/orb/preset-builds`) once on load and
/// poll it **only while a build is in flight** (the event-driven read the
/// create/edit kicks — never a standing poll, the repo's anti-polling
/// culture).
///
/// The panel (issue #917) stands in its own bordered surface — the right
/// zone of the Orbs tab's two-zone layout (below the grid when the window
/// is narrow): the header row carries the section's name and the New
/// image preset action, and the rows sit under dividers with their Edit /
/// Delete actions under the row's info — the panel is narrow, so the two
/// buttons sit in a Wrap below the info instead of crowding the name
/// column.
///
/// The CRUD (issue #866): **New image preset** opens the creation flow
/// ([PresetFormDialog]); every row carries **Edit** (the same form
/// pre-filled — the name is the immutable reference key, the descriptor is
/// replaced whole) and **Delete** (a stated confirm; a referenced preset's
/// warning names the projects whose image default still references it —
/// the delete succeeds while referenced). The mutations run through the
/// tab-scoped notifier and the tier reloads; the named refusals
/// (`preset_name_taken`, `invalid_preset`, `toolchain_unknown`,
/// `preset_not_found`) surface as snackbars with their cause. The preset
/// **wizard** (the SOURCE/stack sections, #868–#871) builds on this same
/// surface.
///
/// Riverpod (ADR-0011): the section reads the tab-scoped autoDispose
/// [orbPresetsProvider] — the fetched presets, the load flag and the last
/// error — which the tab keeps alive with a no-op listen and kicks off on
/// its mount, its re-entry re-bind and its refresh (the tab owns the load
/// timing, as it does for the orb grid).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/components/action_button.dart';
import '../../core/ui/components/app_card.dart';
import '../../core/ui/components/section_divider.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../../settings/settings_providers.dart';
import '../model/orb_preset.dart';
import '../orbs_providers.dart';
import 'preset_form_dialog.dart';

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
    // The bordered panel (issue #917): the presets stand in their own
    // surface — the right zone of the Orbs tab's two-zone layout.
    return AppCard(
      key: const ValueKey('image-presets-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.t(AppStringKey.imagePresets),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              // The header action is flex (issue #917): in the narrow panel
              // the button wraps its label instead of overflowing the row —
              // a Row's non-flex child gets no width bound, and the label's
              // natural width (232px at the test font) exceeds the panel's
              // inner width, collapsing the title to zero.
              Flexible(
                child: ActionButton(
                  buttonKey: const ValueKey('new-preset'),
                  variant: ActionButtonVariant.outlined,
                  icon: const Icon(Icons.add, size: 16),
                  compact: true,
                  onPressed: () => _openForm(context, ref),
                  child: Text(l10n.t(AppStringKey.newImagePreset)),
                ),
              ),
            ],
          ),
          const SizedBox(height: mockupSpacing),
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
            for (var index = 0; index < presets.length; index++) ...[
              // The divider between the rows (issue #917): each preset
              // stands under its own line, and the divider's padding — the
              // app's gap unit ([mockupSpacing]) — carries the breathing
              // room, the one rhythm every gap in the app carries (the rows
              // carry no vertical padding of their own, so the gap reads the
              // same as the orb card's danger divider).
              if (index > 0) const SectionDivider(),
              Column(
                key: ValueKey('image-preset-${presets[index].name}'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The name + the eager build's indicator (issue #935):
                  // the infinite loader while the preset's image build is
                  // in flight, the small red failure badge (its reason on
                  // tap) when its last eager build failed — the status
                  // surface answers both per preset; nothing renders for a
                  // preset the surface carries nothing about.
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          presets[index].name,
                          style: const TextStyle(fontWeight: FontWeight.w500),
                        ),
                      ),
                      _PresetBuildIndicator(
                        status: state.builds[presets[index].name],
                        l10n: l10n,
                      ),
                    ],
                  ),
                  Text(
                    presetCompositionSummary(presets[index], l10n),
                    style: TextStyle(fontSize: 12, color: scheme.outline),
                  ),
                  if (presets[index].usedBy.isNotEmpty)
                    Text(
                      '${l10n.t(AppStringKey.presetUsedBy)}: '
                      '${presets[index].usedBy.join(', ')}',
                      style: TextStyle(fontSize: 12, color: scheme.outline),
                    ),
                  // The row actions sit under the info (issue #917): the
                  // two buttons side by side (FR `Modifier` + `Supprimer`
                  // = 240px at the test font) exceed the panel's inner
                  // width, and beside the name column they would starve
                  // it — an end-aligned Wrap keeps them together and lets
                  // them drop to their own line.
                  const SizedBox(height: 4),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: mockupSpacing,
                    children: [
                      ActionButton(
                        buttonKey: ValueKey(
                          'preset-action-${presets[index].name}-Edit',
                        ),
                        variant: ActionButtonVariant.outlined,
                        compact: true,
                        onPressed: () =>
                            _openForm(context, ref, existing: presets[index]),
                        child: Text(l10n.t(AppStringKey.editPreset)),
                      ),
                      // The delete action wears the danger color — the
                      // error scheme the orb card's Force delete reads in
                      // (the #917 follow-up) — while keeping the outlined
                      // shape the row's routine actions carry.
                      ActionButton(
                        buttonKey: ValueKey(
                          'preset-action-${presets[index].name}-Delete',
                        ),
                        variant: ActionButtonVariant.danger,
                        compact: true,
                        onPressed: () =>
                            _confirmDelete(context, ref, presets[index]),
                        child: Text(l10n.t(AppStringKey.deletePreset)),
                      ),
                    ],
                  ),
                ],
              ),
            ],
        ],
      ),
    );
  }

  /// The create/edit flow (issue #866): the form dialog pops with the
  /// action's snackbar message (the success names the preset, a refusal
  /// its named cause) — the section shows it (the app's established
  /// pattern for action results, the orb cards show theirs the same way).
  Future<void> _openForm(
    BuildContext context,
    WidgetRef ref, {
    OrbPresetRecord? existing,
  }) async {
    final message = await showDialog<String>(
      context: context,
      builder: (_) => PresetFormDialog(existing: existing),
    );
    if (message != null && context.mounted) _snackBar(context, message);
  }

  /// The delete (issue #866): a stated confirm — a referenced preset's
  /// warning names the projects whose image default still references it
  /// (the delete succeeds while referenced; the references stay stored,
  /// the consumer-side fallout is the referencing tickets').
  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    OrbPresetRecord preset,
  ) async {
    final l10n = AppLocalizations(
      ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.t(AppStringKey.presetDeleteTitle)),
        content: Text(
          preset.usedBy.isEmpty
              ? l10n.fmt(AppStringKey.presetDeleteBody, {'name': preset.name})
              : l10n.fmt(AppStringKey.presetDeleteReferencedBody, {
                  'name': preset.name,
                  'refs': preset.usedBy.join(', '),
                }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            key: const ValueKey('preset-delete-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.t(AppStringKey.deletePreset)),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await ref
        .read(orbPresetsProvider.notifier)
        .deletePreset(preset.name);
    final message = result.message;
    if (message != null && context.mounted) _snackBar(context, message);
  }

  /// The section's snackbar (the app's established pattern for action
  /// results).
  void _snackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

/// The row's composition summary (issue #865): the Catalogue toolchains
/// and services the preset picks, the free apt packages and sources on
/// top — the non-empty segments only, in the descriptor's field order. A
/// preset without picks says so (the agent tool renders the same fact):
/// the row never renders bare.
///
/// Shared with the preset wizard's SOURCE rows (issue #868): the wizard
/// mirrors the section's row idiom, so both render the same summary from
/// the same function — one composition format, two surfaces.
String presetCompositionSummary(OrbPresetRecord preset, AppLocalizations l10n) {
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
  return parts.isEmpty ? l10n.t(AppStringKey.presetNoPicks) : parts.join(' · ');
}

/// The preset row's eager-build indicator (issue #935): the infinite loader
/// while the preset's image build is in flight (the create/edit kicked it —
/// the status surface reports it until it settles), the small red failure
/// badge when its last eager build failed — the reason on tap (the snackbar
/// carries it; the preset is kept, the lazy path re-tries at the next
/// spawn). `null` or an unknown state renders nothing — a preset the status
/// surface carries nothing about shows no indicator.
class _PresetBuildIndicator extends StatelessWidget {
  const _PresetBuildIndicator({required this.status, required this.l10n});

  /// The preset's eager-build status row (issue #935), or `null` when the
  /// surface carries nothing for it.
  final OrbPresetBuildStatus? status;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final status = this.status;
    if (status == null || (!status.isBuilding && !status.isFailed)) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    // The gap beside the name: the indicator stands apart from the row's
    // text, like the orb card's PR badge stands apart from its name.
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: status.isBuilding
          ? Tooltip(
              message: l10n.t(AppStringKey.presetImageBuilding),
              child: SizedBox(
                key: ValueKey('preset-build-loader-${status.preset}'),
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              ),
            )
          : Tooltip(
              message: l10n.t(AppStringKey.presetImageBuildFailed),
              child: InkWell(
                key: ValueKey('preset-build-failed-${status.preset}'),
                borderRadius: BorderRadius.circular(999),
                onTap: () => _showReason(context, status.reason),
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: scheme.error,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.priority_high,
                    size: 10,
                    color: scheme.onError,
                  ),
                ),
              ),
            ),
    );
  }

  /// The reason on tap (issue #935): the snackbar — the app's established
  /// pattern for action results (the section's own), carrying the failed
  /// build's reason the status surface reported.
  void _showReason(BuildContext context, String? reason) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            l10n.fmt(AppStringKey.presetImageBuildFailedReason, {
              'reason': reason ?? '',
            }),
          ),
        ),
      );
  }
}
