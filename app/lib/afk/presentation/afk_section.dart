/// The Settings tab's AFK agent section (spec #376, T1 — the arming toggle,
/// the parallel-orbs cap, the model; reshaped by spec #407: per-repo arming,
/// the shared settings keep only the host-wide cap and the model), now the
/// afk domain's presentation (issue #711, spec #698) — the afk domain's
/// first presentation directory: the parallel-orbs cap (numeric, 1–10,
/// default 5) and the model (free text `provider/model[#variant]`; empty =
/// no pin = the service's default). Server mode only — the AFK system runs
/// on the host that owns the bridge.
///
/// The section owns every seam it touches: the persisted settings through
/// the app-level kept-alive [appSettingsProvider] (ADR-0011), the root's
/// on-change hook through [appActionsProvider], and the server-mode branch
/// on [appModeProvider]. A change to the afk concern stays inside one
/// domain (the demo this ticket exists for): the settings tab renders the
/// section, and nothing about its behavior lives in the settings domain.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

// Hide the `AppMode` notifier class: this file only wants the enum.
import '../../core/app/app_providers.dart' hide AppMode;
import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../model/afk_settings.dart';

/// The AFK agent section (spec #407, T1): the parallel-orbs cap (numeric,
/// 1–10, default 5) and the model (free text `provider/model[#variant]`;
/// empty = no pin = the service's default). Server mode only — the AFK system
/// runs on the host that owns the bridge. Every change persists to the
/// app-level kept-alive settings provider and calls the root's on-change
/// hook so the app hands the updated values to the in-process bridge (the
/// next spawn reads the new cap; the next session creation the new model).
///
/// Now the afk domain's presentation (issue #711): it reads the persisted
/// settings from [appSettingsProvider] (ADR-0011) and the root's hook from
/// [appActionsProvider] instead of receiving them down the shell's callback
/// chain; the constructor-injection fakes the tests used map one-to-one onto
/// overrides of those providers. The server-mode branch of the section
/// (client mode has no bridge to arm it on) is the settings tab's render
/// seam, unchanged from before the move.
///
/// The global arming toggle is gone (spec #407): arming is now **per repo
/// identity** — a project arms from its own row (a later ticket, T6), and the
/// shared settings keep only the host-wide cap and the model. The push
/// toggle for the AFK run lives in the Notifications group (unchanged).
class AfkSection extends ConsumerStatefulWidget {
  const AfkSection({super.key});

  @override
  ConsumerState<AfkSection> createState() => _AfkSectionState();
}

class _AfkSectionState extends ConsumerState<AfkSection> {
  late final TextEditingController _capController;
  late final TextEditingController _modelController;

  // One focus node per field: a focus loss commits the typed value, so a
  // value entered and blurred without Enter still persists (issue #419).
  late final FocusNode _capFocusNode = FocusNode();
  late final FocusNode _modelFocusNode = FocusNode();

  /// The cap's last commit problem (an out-of-bounds / non-numeric value).
  String? _capProblem;

  /// The model's last commit problem (a malformed `provider/model`).
  String? _modelProblem;

  // Guards a commit fired by a focus change reported while a node tears
  // down: a dead state must not persist a value after dispose.
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    // Seed the controllers' initial text from the app-level settings
    // provider (ADR-0011): read once at mount. The provider is seeded by
    // the app root before the shell (and this tab) is built; an unseeded
    // provider reads as null, which the tab gates on before rendering (the
    // loading state), so the controllers are not reached in that window.
    final settings = ref.read(appSettingsProvider);
    _capController = TextEditingController(
      text: '${settings?.afkParallelOrbs ?? AfkSettings.defaultParallelOrbs}',
    );
    _modelController = TextEditingController(
      text: settings?.afkModel ?? AfkSettings.defaultModel,
    );
    // A [FocusNode] reports focus changes to its listeners; commit on blur.
    _capFocusNode.addListener(_onCapFocusChanged);
    _modelFocusNode.addListener(_onModelFocusChanged);
  }

  @override
  void dispose() {
    _disposed = true;
    _capFocusNode.removeListener(_onCapFocusChanged);
    _modelFocusNode.removeListener(_onModelFocusChanged);
    _capFocusNode.dispose();
    _modelFocusNode.dispose();
    _capController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  @override
  void deactivate() {
    super.deactivate();
    // The settings tab's section is leaving the tree. Release the fields'
    // focus now, while the element is still active, instead of letting
    // `FocusNode.dispose` fire the unfocus from `detach` later, deep in the
    // unmount sweep: the change is marked only and lands in a microtask
    // after the frame, when the focus scope's dependent bookkeeping is
    // already consistent (issue #429 — the
    // `InheritedElement.notifyClients` "descendant" assert, the
    // focus/notification overlap). A no-op when a field holds no focus and
    // no request is pending.
    _capFocusNode.unfocus(
      disposition: UnfocusDisposition.previouslyFocusedChild,
    );
    _modelFocusNode.unfocus(
      disposition: UnfocusDisposition.previouslyFocusedChild,
    );
  }

  void _onCapFocusChanged() {
    if (!_capFocusNode.hasFocus && !_disposed) _commitCap();
  }

  void _onModelFocusChanged() {
    if (!_modelFocusNode.hasFocus && !_disposed) _commitModel();
  }

  void _commitCap() {
    // The persisted settings, read live from the app-level kept-alive
    // provider (ADR-0011) — not threaded down the shell's callback chain.
    // `null` only while the app root is still loading them (the settings
    // tab gates on that before rendering, so this is not reached in
    // practice).
    final settings = ref.read(appSettingsProvider);
    if (settings == null) return;
    final raw = _capController.text.trim();
    final value = int.tryParse(raw);
    final l10n = AppLocalizations(
      ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    if (value == null) {
      setState(() => _capProblem = l10n.t(AppStringKey.afkCapNotWhole));
      return;
    }
    if (value < AfkSettings.minParallelOrbs ||
        value > AfkSettings.maxParallelOrbs) {
      setState(
        () => _capProblem = l10n.fmt(AppStringKey.afkCapOutOfRange, {
          'min': AfkSettings.minParallelOrbs,
          'max': AfkSettings.maxParallelOrbs,
        }),
      );
      return;
    }
    final changed = settings.afkParallelOrbs != value;
    settings.afkParallelOrbs = value;
    setState(() => _capProblem = null);
    if (changed) ref.read(appActionsProvider).onAfkChanged?.call();
  }

  void _commitModel() {
    final settings = ref.read(appSettingsProvider);
    if (settings == null) return;
    final raw = _modelController.text.trim();
    if (!isValidAfkModel(raw)) {
      final l10n = AppLocalizations(
        ref.read(appSettingsProvider)?.locale ?? AppLocale.english,
      );
      setState(() => _modelProblem = l10n.t(AppStringKey.afkModelProblem));
      return;
    }
    final changed = settings.afkModel != raw;
    settings.afkModel = raw;
    setState(() => _modelProblem = null);
    if (changed) ref.read(appActionsProvider).onAfkChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.t(AppStringKey.afkParallelOrbs),
                  style: const TextStyle(fontSize: 14),
                ),
              ),
              SizedBox(
                width: 96,
                child: TextField(
                  key: const ValueKey('afk-parallel-orbs'),
                  controller: _capController,
                  focusNode: _capFocusNode,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: l10n.t(AppStringKey.afkCapRange),
                  ),
                  onSubmitted: (_) => _commitCap(),
                  onEditingComplete: _commitCap,
                ),
              ),
            ],
          ),
        ),
        if (_capProblem != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(
              _capProblem!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: TextField(
            key: const ValueKey('afk-model'),
            controller: _modelController,
            focusNode: _modelFocusNode,
            decoration: InputDecoration(
              labelText: l10n.t(AppStringKey.afkModelLabel),
              hintText: l10n.t(AppStringKey.afkModelHint),
              helperText: l10n.t(AppStringKey.afkModelHelper),
            ),
            onSubmitted: (_) => _commitModel(),
            onEditingComplete: _commitModel,
          ),
        ),
        if (_modelProblem != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(
              _modelProblem!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }
}
