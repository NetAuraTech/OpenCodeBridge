import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../afk/model/afk_settings.dart';
import '../../core/app/app_info.dart';
import '../../core/app/app_mode.dart';
// Hide the `AppMode` notifier class: this file only wants the enum.
import '../../core/app/app_providers.dart' hide AppMode;
import '../../notify/firebase_project.dart';
import '../../notify/model/firebase_service_account.dart';
import '../../tunnel/presentation/tunnel_section.dart';
import '../settings_providers.dart';
import '../settings_repository.dart';

/// The Settings tab (spec: section 13, reshaped for the Tailscale pivot —
/// ADR-0014, issue #656), now the settings domain's presentation: the theme
/// choice (issue #49: Light, Dark, or System), host connection (client mode:
/// the tailnet URL), the tunnel section — the tunnel domain's own
/// presentation ([TunnelSection], issue #709: the Tailscale lifecycle state,
/// the `tailscale serve` state, the daemon lifecycle controls, the
/// re-configure control), the push setup (issue #24: the Firebase project
/// pasted once, and the per-event toggles), the desktop session-sound toggle
/// (issue #246), and the app version. The "Connect" login section is gone:
/// on a tailnet it can never succeed.
///
/// All of its app-level inputs come from the app-level kept-alive providers
/// (ADR-0011, issue #469) instead of being threaded down the shell's
/// callback chain: the persisted settings from [appSettingsProvider], the
/// mode entry (the mode, the local bridge URI) from [appModeProvider], and
/// the root's imperative actions (the re-configure hook, the push
/// re-registration) from [appActionsProvider].
class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key, this.serviceAccountPath});

  /// Where the service account file lives ([FirebaseServiceAccount.defaultPath]
  /// by default; tests point it at a temp dir).
  final String? serviceAccountPath;

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

/// The Settings tab reads its persisted settings from the app-level kept-alive
/// [appSettingsProvider] (ADR-0011) instead of receiving them down the shell's
/// callback chain: `ref.watch` re-reads the repository live, so a change made
/// in the tab (the tunnel URL, the toggles, the theme) is what the next build
/// shows. `null` until the app root seeds it (the settings still loading).
class _SettingsTabState extends ConsumerState<SettingsTab> {
  late final TextEditingController _urlController;

  @override
  void initState() {
    super.initState();
    // Seed the controller's initial text from the app-level settings provider
    // (ADR-0011): read once at mount. The provider is seeded by the app root
    // before the shell (and this tab) is built; an unseeded provider reads
    // as null, which the client-mode field then fills in on the first edit.
    _urlController = TextEditingController(
      text: ref.read(appSettingsProvider)?.tunnelUrl ?? '',
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The tab's persisted settings, read live from the app-level kept-alive
    // provider (ADR-0011) — not threaded down the shell's callback chain.
    // `null` only while the app root is still loading them.
    final settings = ref.watch(appSettingsProvider);
    if (settings == null) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    // The mode entry (the mode, the local bridge URI) and the root's
    // imperative actions, from the app-level kept-alive providers
    // (issue #469): the sections below read them instead of the shell
    // threading the mode and the callbacks down. `null` mode is the
    // not-chosen state (the screen is up), which the sections' comparisons
    // treat as neither client nor server.
    final entry = ref.watch(appModeProvider);
    final actions = ref.watch(appActionsProvider);
    final mode = entry.mode;
    // The mobile first-launch explanation (issue #656, spec #652): client
    // mode only, shown once until dismissed — the phone cannot install
    // Tailscale itself; the host computer's tailnet is what makes remote
    // access work.
    final showTailscaleExplainer =
        mode == AppMode.client && !settings.tailscaleExplainerDismissed;
    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        if (showTailscaleExplainer)
          _TailscaleExplainerCard(
            onDismiss: () {
              setState(() => settings.tailscaleExplainerDismissed = true);
            },
          ),
        const _SectionLabel('Theme'),
        _ThemeSection(
          settings: settings,
          onChanged: actions.onThemeModeChanged,
        ),
        const SizedBox(height: 8),
        const _SectionLabel('Host connection'),
        if (mode == AppMode.client)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: TextField(
              controller: _urlController,
              key: const ValueKey('tunnel-url-field'),
              decoration: const InputDecoration(
                labelText: 'Tailnet URL',
                hintText: 'https://test-host.tailnet-test.ts.net',
                // Without helperMaxLines the SDK truncates a helperText
                // wider than the field with an ellipsis (one line, cropped
                // on a phone); 4 lines keeps the whole sentence with
                // text-scale headroom (the push-setup prior art above).
                helperMaxLines: 4,
                helperText:
                    'The serve URL of the host on your tailnet '
                    '(https://<host>.<tailnet>.ts.net).',
              ),
              onChanged: (value) => settings.tunnelUrl = value.trim(),
              onSubmitted: (_) => actions.onTunnelUrlCommitted?.call(),
              onEditingComplete: () => actions.onTunnelUrlCommitted?.call(),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('Local bridge: ${entry.localBridgeUri}'),
          ),
        const SizedBox(height: 8),
        // The AFK agent (spec #376, T1): a server-mode-only section (the AFK
        // system runs on the host that owns the bridge; client mode has no
        // bridge to arm it on). It sits after "Host connection" and holds the
        // arming toggle (default off), the parallel-orbs cap (1–10, default 5),
        // and the model (free text; empty = inherit the service's default).
        if (mode == AppMode.server) ...[
          const _SectionLabel('AFK agent'),
          _AfkSection(settings: settings, onChanged: actions.onAfkChanged),
          const SizedBox(height: 8),
        ],
        const _SectionLabel('Tunnel'),
        const TunnelSection(),
        const SizedBox(height: 8),
        const _SectionLabel('Notifications'),
        SwitchListTile(
          key: const ValueKey('notify-permission-asked'),
          title: const Text('Permission requested'),
          value: settings.notifyPermissionAsked,
          onChanged: (value) {
            setState(() => settings.notifyPermissionAsked = value);
            actions.onNotifyToggled?.call();
          },
        ),
        SwitchListTile(
          key: const ValueKey('notify-turn-ended'),
          title: const Text('Turn ended'),
          value: settings.notifyTurnEnded,
          onChanged: (value) {
            setState(() => settings.notifyTurnEnded = value);
            actions.onNotifyToggled?.call();
          },
        ),
        SwitchListTile(
          key: const ValueKey('notify-docker-container'),
          title: const Text('Docker container stopped or crashed'),
          value: settings.notifyDockerContainer,
          onChanged: (value) {
            setState(() => settings.notifyDockerContainer = value);
            actions.onNotifyToggled?.call();
          },
        ),
        // The AFK run's own push toggle (spec #376, T5): its two "look now"
        // moments (PR opened, terminal failure), high priority. Distinct from
        // the AFK arming toggle (the AFK agent section) — armed-but-silenced
        // is a legitimate state.
        SwitchListTile(
          key: const ValueKey('notify-afk-run'),
          title: const Text('AFK run: PR opened or failed'),
          value: settings.notifyAfkRun,
          onChanged: (value) {
            setState(() => settings.notifyAfkRun = value);
            actions.onNotifyToggled?.call();
          },
        ),
        // The desktop session-sound toggle (issue #246): on by default. It is
        // in the Notifications family like the push toggles above it, but it
        // drives the local sounds only — the change needs no push
        // re-registration (the sound service reads the setting live).
        SwitchListTile(
          key: const ValueKey('sound-events'),
          title: const Text('Sound on session events (desktop)'),
          value: settings.soundEvents,
          onChanged: (value) {
            setState(() => settings.soundEvents = value);
          },
        ),
        if (mode == AppMode.client)
          _FirebaseProjectSection(
            settings: settings,
            onCommitted: actions.onPushProjectCommitted,
          )
        else
          _ServiceAccountSection(
            onCommitted: actions.onServiceAccountCommitted,
            path: widget.serviceAccountPath,
          ),
        const SizedBox(height: 8),
        const _SectionLabel('About'),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text('OpenCodeBridge v$kAppVersion'),
        ),
      ],
    );
  }
}

/// The push setup step (issue #24): the user pastes the `google-services.json`
/// of their Firebase project (the Firebase Console downloads it for this
/// app's Android package). It is parsed at runtime, so one build works with
/// any project and switching projects is a Settings edit, not a rebuild;
/// saving calls [onCommitted] so the app re-initializes the push flow with
/// it.
class _FirebaseProjectSection extends StatefulWidget {
  const _FirebaseProjectSection({
    required this.settings,
    required this.onCommitted,
  });

  final SettingsRepository settings;
  final VoidCallback? onCommitted;

  @override
  State<_FirebaseProjectSection> createState() =>
      _FirebaseProjectSectionState();
}

class _FirebaseProjectSectionState extends State<_FirebaseProjectSection> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.settings.firebaseProjectJson,
  );

  /// The last save's validation problem, when it had one.
  String? _problem;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit() {
    final raw = _controller.text.trim();
    if (raw.isNotEmpty && FirebaseProject.parse(raw) == null) {
      setState(() => _problem = 'That is not a valid google-services.json.');
      return;
    }
    widget.settings.firebaseProjectJson = raw;
    setState(() => _problem = null);
    widget.onCommitted?.call();
  }

  @override
  Widget build(BuildContext context) {
    final stored = widget.settings.firebaseProjectJson;
    final storedProject = stored.isEmpty ? null : FirebaseProject.parse(stored);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            storedProject == null
                ? (stored.isEmpty
                      ? 'Firebase project: not configured.'
                      : 'Firebase project: saved value is not valid.')
                : 'Firebase project: ${storedProject.options.projectId}.',
            key: const ValueKey('push-project-status'),
            style: const TextStyle(fontSize: 12),
          ),
          TextField(
            controller: _controller,
            key: const ValueKey('push-project-field'),
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'google-services.json',
              // Without helperMaxLines the SDK truncates a helperText wider
              // than the field with an ellipsis (one line, cropped on a
              // phone); 4 lines keeps the whole sentence with text-scale
              // headroom.
              helperMaxLines: 4,
              helperText:
                  'Paste the JSON from the Firebase Console (Android app); '
                  'it configures push on this device only.',
            ),
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _problem!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const ValueKey('push-project-save'),
              onPressed: _commit,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The host's push setup step (issue #24, server mode): the user pastes the
/// Firebase service account JSON (the Firebase Console's
/// Project settings → Service accounts download), which the app writes to
/// the file the bridge reads at
/// `~/.config/opencodebridge/firebase/service-account.json`. Saving calls
/// [onCommitted] so the app reloads the running bridge's push dispatch
/// with it (the bridge stays up; no restart).
class _ServiceAccountSection extends StatefulWidget {
  const _ServiceAccountSection({required this.onCommitted, this.path});

  final VoidCallback? onCommitted;

  /// Where the service account file lives ([FirebaseServiceAccount.defaultPath]
  /// by default; tests point it at a temp dir).
  final String? path;

  @override
  State<_ServiceAccountSection> createState() => _ServiceAccountSectionState();
}

class _ServiceAccountSectionState extends State<_ServiceAccountSection> {
  late final TextEditingController _controller = TextEditingController();

  /// The installed account, read from the file on init and after each save.
  late FirebaseServiceAccount? _account;

  /// The last save's validation problem, when it had one.
  String? _problem;

  @override
  void initState() {
    super.initState();
    _account = FirebaseServiceAccount.tryLoad(path: widget.path);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() => _problem = 'Paste the service account JSON first.');
      return;
    }
    try {
      final account = FirebaseServiceAccount.install(raw, path: widget.path);
      _controller.clear();
      setState(() {
        _account = account;
        _problem = null;
      });
      widget.onCommitted?.call();
    } on ArgumentError {
      setState(() => _problem = 'That is not a valid service account JSON.');
    } catch (_) {
      setState(() => _problem = 'Could not write the service account file.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            account == null
                ? 'Service account: not configured.'
                : 'Service account: ${account.email}.',
            key: const ValueKey('service-account-status'),
            style: const TextStyle(fontSize: 12),
          ),
          TextField(
            controller: _controller,
            key: const ValueKey('service-account-field'),
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'service-account.json',
              // Without helperMaxLines the SDK truncates a helperText wider
              // than the field with an ellipsis (one line, cropped on a
              // phone); 4 lines keeps the whole sentence with text-scale
              // headroom.
              helperMaxLines: 4,
              helperText:
                  'Paste the JSON from the Firebase Console (Project settings → '
                  'Service accounts); it is saved on this host and lets the '
                  'bridge send push.',
            ),
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _problem!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const ValueKey('service-account-save'),
              onPressed: _commit,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The theme choice (issue #49): Light, Dark, or System (follow the OS).
/// The choice persists on change and re-applies live across the app (no
/// restart), so every screen follows it.
class _ThemeSection extends StatefulWidget {
  const _ThemeSection({required this.settings, required this.onChanged});

  final SettingsRepository settings;

  /// Re-themes the whole app live after the choice is persisted (issue
  /// #49); `null` leaves the choice persisted but unapplied until a relaunch.
  final VoidCallback? onChanged;

  @override
  State<_ThemeSection> createState() => _ThemeSectionState();
}

class _ThemeSectionState extends State<_ThemeSection> {
  late ThemeMode _selected = widget.settings.themeMode;

  @override
  Widget build(BuildContext context) => RadioGroup<ThemeMode>(
    groupValue: _selected,
    onChanged: (value) {
      if (value == null) return;
      setState(() => _selected = value);
      widget.settings.themeMode = value;
      widget.onChanged?.call();
    },
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: const [
        RadioListTile<ThemeMode>(value: ThemeMode.light, title: Text('Light')),
        RadioListTile<ThemeMode>(value: ThemeMode.dark, title: Text('Dark')),
        RadioListTile<ThemeMode>(
          value: ThemeMode.system,
          title: Text('System'),
          subtitle: Text('Follow the OS'),
        ),
      ],
    ),
  );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );
}

/// The mobile first-launch explanation (issue #656, spec #652): client
/// mode only, shown at the top of Settings until dismissed — the phone
/// cannot install Tailscale for the user; the host computer's tailnet is
/// what makes remote access work. The dismiss is persisted
/// ([SettingsRepository.tailscaleExplainerDismissed]), so it shows once.
class _TailscaleExplainerCard extends StatelessWidget {
  const _TailscaleExplainerCard({required this.onDismiss});

  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => Card(
    key: const ValueKey('tailscale-explainer'),
    margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Tailscale is required for remote access',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            'This app connects to your host computer over your private '
            'tailnet. Tailscale must be installed and signed in on that '
            'computer — the app cannot install it on the host for you. '
            'It must also be installed and signed in on this device to '
            'reach the tailnet. Install Tailscale on both the host and '
            'this device, sign them in to your tailnet, then paste its '
            'tailnet URL above.',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const ValueKey('tailscale-explainer-dismiss'),
              onPressed: onDismiss,
              child: const Text('Got it'),
            ),
          ),
        ],
      ),
    ),
  );
}

/// The AFK agent section (spec #407, T1): the parallel-orbs cap (numeric,
/// 1–10, default 5) and the model (free text `provider/model[#variant]`;
/// empty = no pin = the service's default). Server mode only — the AFK system
/// runs on the host that owns the bridge. Every change persists to
/// [SettingsRepository] and calls [onChanged] so the app hands the updated values to
/// the in-process bridge (the next spawn reads the new cap; the next session
/// creation the new model).
///
/// The global arming toggle is gone (spec #407): arming is now **per repo
/// identity** — a project arms from its own row (a later ticket, T6), and the
/// shared settings keep only the host-wide cap and the model. The push
/// toggle for the AFK run lives in the Notifications group (unchanged).
class _AfkSection extends StatefulWidget {
  const _AfkSection({required this.settings, this.onChanged});

  final SettingsRepository settings;

  /// Called on every AFK setting change so the app can notify the in-process
  /// bridge; `null` in client mode.
  final VoidCallback? onChanged;

  @override
  State<_AfkSection> createState() => _AfkSectionState();
}

class _AfkSectionState extends State<_AfkSection> {
  late final TextEditingController _capController = TextEditingController(
    text: '${widget.settings.afkParallelOrbs}',
  );
  late final TextEditingController _modelController = TextEditingController(
    text: widget.settings.afkModel,
  );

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
    final raw = _capController.text.trim();
    final value = int.tryParse(raw);
    if (value == null) {
      setState(() => _capProblem = 'The cap is a whole number, 1 to 10.');
      return;
    }
    if (value < AfkSettings.minParallelOrbs ||
        value > AfkSettings.maxParallelOrbs) {
      setState(
        () => _capProblem =
            'The cap is between ${AfkSettings.minParallelOrbs} '
            'and ${AfkSettings.maxParallelOrbs}.',
      );
      return;
    }
    final changed = widget.settings.afkParallelOrbs != value;
    widget.settings.afkParallelOrbs = value;
    setState(() => _capProblem = null);
    if (changed) widget.onChanged?.call();
  }

  void _commitModel() {
    final raw = _modelController.text.trim();
    if (!isValidAfkModel(raw)) {
      setState(
        () => _modelProblem =
            'A model is "provider/model" (optionally with "#variant"), '
            'or empty to inherit the default.',
      );
      return;
    }
    final changed = widget.settings.afkModel != raw;
    widget.settings.afkModel = raw;
    setState(() => _modelProblem = null);
    if (changed) widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Parallel orbs',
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
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '1–10',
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
          decoration: const InputDecoration(
            labelText: 'Model',
            hintText: 'provider/model[#variant] (empty = inherit)',
            helperText: 'Empty leaves the service default in place.',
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
