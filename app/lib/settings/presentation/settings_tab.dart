import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../afk/model/afk_settings.dart';
import '../../core/app/app_info.dart';
import '../../core/app/app_mode.dart';
// Hide the `AppMode` notifier class: this file only wants the enum.
import '../../core/app/app_providers.dart' hide AppMode;
import '../../notify/firebase_project.dart';
import '../../notify/model/firebase_service_account.dart';
import '../../tunnel/model/tunnel_report.dart';
import '../../tunnel/presentation/tailscale_setup.dart';
import '../../tunnel/tunnel_providers.dart';
import '../../tunnel/tunnel_repository.dart';
import '../settings_providers.dart';
import '../settings_repository.dart';

/// The Settings tab (spec: section 13, reshaped for the Tailscale pivot —
/// ADR-0014, issue #656), now the settings domain's presentation: the theme
/// choice (issue #49: Light, Dark, or System), host connection (client mode:
/// the tailnet URL), the tunnel status (issue #22 — the Tailscale lifecycle
/// state plus the `tailscale serve` state and the remote-access URL), the
/// daemon lifecycle controls (start/stop the tailscale daemon, never the
/// bridge), the re-configure control, the push setup (issue #24: the Firebase
/// project pasted once, and the per-event toggles), the desktop
/// session-sound toggle (issue #246), and the app version. The "Connect"
/// login section is gone: on a tailnet it can never succeed.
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
        _TunnelSection(),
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

/// The tunnel section (issue #22, reshaped for the Tailscale pivot —
/// ADR-0014, issue #656): the bridge's Tailscale report (the lifecycle
/// state — ADR-0014 / #654 — plus the `tailscale serve` state and the
/// remote-access URL — ADR-0014 / #655), the daemon lifecycle controls
/// (start/stop the tailscale daemon, **never the bridge**), and the
/// re-configure control that re-runs the whole install/configure flow
/// (#657 binds it to the Tailscale flow). The status is fetched when the tab is built and
/// after every action (the bridge has no tunnel events, so this does not
/// poll).
///
/// Now the tunnel domain's presentation: it reads the bridge's tunnel
/// repository from the app-level kept-alive [tunnelProvider] (ADR-0011)
/// instead of receiving a `TunnelClient` down the callback chain, and the
/// root's re-configure hook from [appActionsProvider]. The
/// constructor-injection fakes the tests used map one-to-one onto overrides
/// of those providers.
///
/// The re-configure control is mode-agnostic (issue #670): the flow drives
/// the bridge's endpoints through the seeded repository, so a client device
/// can re-run it too (the host's tailnet changed, the serve config broke).
class _TunnelSection extends ConsumerStatefulWidget {
  const _TunnelSection();

  @override
  ConsumerState<_TunnelSection> createState() => _TunnelSectionState();
}

class _TunnelSectionState extends ConsumerState<_TunnelSection> {
  /// The base the section last pointed at; re-initialising the section's
  /// state when the bridge's base moves (the tunnel URL committed, or a
  /// re-entry). Comparing against the repository's base (not the repository
  /// identity) keeps the section from re-loading on every fresh instance the
  /// app root seeds at the same base.
  Uri? _base;

  /// The fetched report, `null` until the first successful load.
  TunnelReport? _report;

  /// The last load failure, if any.
  String? _error;

  /// True while the initial load is in flight.
  bool _loading = false;

  /// True while the report re-fetch is in flight (its button shows
  /// progress).
  bool _checking = false;

  /// True while a daemon lifecycle action is in flight (its button shows
  /// progress).
  bool _daemonBusy = false;

  @override
  void initState() {
    super.initState();
    // The section's initial state: the repository is read from the provider
    // (the app root seeds it before the shell — and this tab — is built);
    // `null` reads as "no bridge".
    _init(ref.read(tunnelProvider));
  }

  void _init(TunnelRepository? repository) {
    final base = repository?.base;
    _base = base;
    _report = null;
    _error = null;
    _loading = repository != null;
    _load();
  }

  Future<void> _load() async {
    final repository = ref.read(tunnelProvider);
    if (repository == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final report = await repository.report();
      if (!mounted) return;
      setState(() {
        _report = report;
        _loading = false;
      });
    } on TunnelRepositoryError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.statusCode == 0
            ? 'Cannot reach the bridge.'
            : 'The bridge could not report the tunnel '
                  '(status ${e.statusCode}).';
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load the tunnel status.';
        _loading = false;
      });
    }
  }

  /// Re-fetches the bridge's fresh report (the "Check now" action): the
  /// report is a live probe of the tailnet state, so re-reading it is the
  /// recheck; a failed action re-fetches instead.
  Future<void> _act() async {
    final repository = ref.read(tunnelProvider);
    if (repository == null || _checking || _daemonBusy) return;
    setState(() => _checking = true);
    try {
      final report = await repository.report();
      if (!mounted) return;
      setState(() => _report = report);
    } on TunnelRepositoryError catch (e) {
      if (!mounted) return;
      _snackBar(
        'Could not recheck the tunnel '
        '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
      await _load();
    } catch (_) {
      if (!mounted) return;
      _snackBar('Could not recheck the tunnel.');
      await _load();
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
        });
      }
    }
  }

  /// Drives the tailscale daemon lifecycle (ADR-0014, ticket #656): start
  /// (`tailscale up`) or stop (`tailscale down`), then adopts the bridge's
  /// fresh report. **Stop stops only the daemon** — the bridge and the app
  /// keep running, the tailnet goes down with the daemon; the confirmation
  /// dialog states it (and the possible elevation prompt) before firing. A
  /// failed action re-fetches the status instead.
  Future<void> _daemon(bool start) async {
    final repository = ref.read(tunnelProvider);
    if (repository == null || _checking || _daemonBusy) return;
    if (!start && !await _confirmStop()) return;
    if (!mounted) return;
    setState(() => _daemonBusy = true);
    try {
      final report = start
          ? await repository.daemonStart()
          : await repository.daemonStop();
      if (!mounted) return;
      setState(() => _report = report);
    } on TunnelRepositoryError catch (e) {
      if (!mounted) return;
      _snackBar(
        'Could not ${start ? 'start' : 'stop'} Tailscale '
        '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'}).',
      );
      await _load();
    } catch (_) {
      if (!mounted) return;
      _snackBar('Could not ${start ? 'start' : 'stop'} Tailscale.');
      await _load();
    } finally {
      if (mounted) {
        setState(() {
          _daemonBusy = false;
        });
      }
    }
  }

  /// The stop confirmation (issue #656): states the stop semantics ADR-0014
  /// records — only the tailscale daemon stops, the bridge and the app keep
  /// running (local mode is unaffected), the tailnet goes down with the
  /// daemon — and the possible elevation prompt. `false` when cancelled.
  Future<bool> _confirmStop() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop Tailscale?'),
        content: const Text(
          'This stops only the Tailscale daemon — the bridge and the app '
          'keep running, and local mode is unaffected. The tailnet goes '
          'down with the daemon: remote access stops until Tailscale is '
          'started again. Stopping may ask for elevation.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('tunnel-daemon-stop-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Stop Tailscale'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  /// Re-runs the whole install/login/configure flow (issues #656 + #657,
  /// both modes — issue #670): the root's [AppActionsBag.onTailscaleReconfigure]
  /// hook
  /// when a flow is bound there; otherwise this tab drives the same flow
  /// directly (#657's [TailscaleSetupDialog] — the flow the hook falls back
  /// to when it is not bound). On a flow
  /// completion takes the flow's fresh report.
  Future<void> _reconfigure() async {
    if (ref.read(tunnelProvider) == null) return;
    final hook = ref.read(appActionsProvider).onTailscaleReconfigure;
    if (hook != null) {
      hook();
      return;
    }
    // The re-triggered path runs through the controller (#656/#657): the same
    // flow **and the same seams the root configured** (the on-demand elevation
    // on Linux, #681) — not a second flow construction with bare seams (which
    // would skip the elevation offer the first-launch path gets).
    final outcome = await ref
        .read(tailscaleSetupControllerProvider.notifier)
        .rerunFromSettings(context);
    final report =
        outcome != null && outcome.result == TailscaleSetupResult.completed
        ? outcome.report
        : null;
    if (report != null && mounted) {
      setState(() => _report = report);
    }
  }

  void _snackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    // The bridge's tunnel repository, from the app-level kept-alive provider
    // (ADR-0011): `null` when there is no bridge to point at. Watching it
    // also re-points the section when a re-entry moves the base (a new tunnel
    // URL, a new server bridge) — deferred out of the build phase, since the
    // re-initialisation below calls [setState]. Re-seeding at the same base
    // (the root re-enters) keeps the current report.
    final repository = ref.watch(tunnelProvider);
    final base = repository?.base;
    if (_base != base) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Re-read in case the base moved again before the callback ran;
        // only re-point if it still differs from where we last pointed.
        final current = ref.read(tunnelProvider);
        if (_base != current?.base) _init(current);
      });
    }
    if (repository == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('No bridge configured.'),
      );
    }
    if (_loading && _report == null) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: Text('Loading the tunnel status…')),
      );
    }
    final report = _report;
    if (report == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_error ?? 'Could not load the tunnel status.'),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey('tunnel-retry'),
              onPressed: _load,
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    if (report.status == TunnelStatus.notConfigured) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text('This host does not run a tunnel.'),
      );
    }
    // The tailnet lifecycle state (ADR-0014, ticket #654): the states along
    // the Tailscale lifecycle, the MagicDNS name when connected, and the
    // `tailscale serve` state (ticket #655, rendered here per ticket
    // #656): the remote-access URL when serve is active, the one-time-fix
    // guidance when the serve config was denied, or the not-fronted note.
    final connected = report.status == TunnelStatus.connected;
    final hostname = report.magicDnsName;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: connected ? Colors.green : Colors.red,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                switch (report.status) {
                  TunnelStatus.connected => 'Tunnel up',
                  TunnelStatus.notInstalled => 'Tailscale not installed',
                  TunnelStatus.installedNotRunning =>
                    'Tailscale installed, daemon not running',
                  TunnelStatus.runningNotConnected =>
                    'Tailscale running, not connected',
                  TunnelStatus.notConfigured => 'Tunnel down',
                },
                key: const ValueKey('tunnel-status'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (hostname != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hostname,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            switch (report.status) {
              TunnelStatus.connected =>
                'connected to the tailnet'
                    '${report.tailnetIp == null ? '' : ' (${report.tailnetIp})'}',
              TunnelStatus.notInstalled =>
                'install Tailscale to enable remote access',
              TunnelStatus.installedNotRunning =>
                'start the Tailscale daemon to enable remote access',
              TunnelStatus.runningNotConnected =>
                'sign in to the tailnet to enable remote access',
              TunnelStatus.notConfigured => '',
            },
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          // The serve state (ADR-0014, ticket #655): the remote-access URL
          // when serve fronts the bridge's port, the one-time-fix guidance
          // when the Linux operator gating denied the config, or the
          // not-fronted note when there is no serve config yet.
          if (report.serve == TunnelServeState.active &&
              report.serveUrl != null) ...[
            const SizedBox(height: 4),
            Text(
              'Remote access: ${report.serveUrl} (serve active)',
              key: const ValueKey('tunnel-serve-url'),
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ] else if (report.serve == TunnelServeState.denied &&
              report.serveGuidance != null) ...[
            const SizedBox(height: 4),
            Text(
              report.serveGuidance!,
              key: const ValueKey('tunnel-serve-guidance'),
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ] else if (connected) ...[
            const SizedBox(height: 4),
            Text(
              'Remote access is not fronted yet — configure the serve edge '
              'with Re-configure.',
              key: const ValueKey('tunnel-serve-inactive'),
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
          ],
          if (!connected)
            Row(
              children: [
                OutlinedButton(
                  key: const ValueKey('tunnel-check'),
                  onPressed: _checking || _daemonBusy ? null : _act,
                  child: _checking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Check now'),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('tunnel-daemon-start'),
                  onPressed: _checking || _daemonBusy
                      ? null
                      : () => _daemon(true),
                  child: _daemonBusy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Start Tailscale'),
                ),
              ],
            ),
          if (connected)
            OutlinedButton(
              key: const ValueKey('tunnel-daemon-stop'),
              onPressed: _checking || _daemonBusy ? null : () => _daemon(false),
              child: _daemonBusy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Stop Tailscale'),
            ),
          // The re-configure control (issue #670): available in both modes —
          // the flow drives the bridge's endpoints through the seeded
          // repository, mode-agnostic (a client device re-runs it when the
          // host's tailnet changed or the serve config broke).
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('tunnel-reconfigure'),
            onPressed: _checking || _daemonBusy ? null : _reconfigure,
            child: const Text('Re-configure'),
          ),
        ],
      ),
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
