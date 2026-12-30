import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';

import 'app_mode.dart' as mode;
import 'app_providers.dart';
import '../../afk/afk_client.dart';
import '../../afk/model/afk_settings.dart';
import 'bridge_launcher.dart';
import '../../settings/model/bridge_profile.dart';
import '../../bridge/core/http/health_http.dart';
import '../../bridge/tunnel/root_elevation.dart';
import '../net/bridge_base_providers.dart';
import '../net/connection_monitor.dart';
import '../net/net_providers.dart';
import '../../notify/deep_link.dart';
import '../../notify/notify_client.dart';
import '../../notify/notification_service.dart';
import '../../docker/docker_providers.dart';
import '../../fs/fs_providers.dart';
import '../../orbs/orbs_providers.dart';
import '../../sessions/sessions_providers.dart';
import '../../tunnel/tunnel_providers.dart';
import '../../tunnel/presentation/tailscale_setup.dart';
import '../../settings/settings_providers.dart';
import '../../settings/settings_repository.dart';
import '../../sound/session_sound.dart';
import '../../sound/sound_providers.dart';
import 'tunnel_url.dart';
import '../../notify/deep_link_target.dart';
import 'home_shell.dart';
import 'mode_choice_screen.dart';

import '../ui/locale.dart';
import '../ui/theme.dart';

/// The app root.
///
/// Desktop (Linux and Windows, issue #538) launches show the mode choice at
/// every launch — with the phase-1 server gate on hosts that cannot serve
/// (Windows until its server mode lands, spec #536 phase 2); Android goes
/// straight to client mode. Server mode spawns the bridge as an app-owned
/// child process (issue #512, ADR-0013) and points the client at it on
/// loopback; client mode connects to the tunnel URL from Settings.
class OpenCodeBridgeApp extends StatefulWidget {
  const OpenCodeBridgeApp({
    super.key,
    this.launcher,
    this.overrides = const [],
  });

  /// The bridge child process launcher (issue #512, ADR-0013): `null` builds
  /// the real [ProcessBridgeLauncher] at first use (its command resolves at
  /// start — the [kBridgeCommandEnvOverride] is picked up there); the tests
  /// inject a fake.
  final BridgeLauncher? launcher;

  /// Extra provider overrides for the app-level container (test seam): the
  /// tests fake the connection monitor (and anything else they need) without
  /// touching the production wiring.
  final List<Override> overrides;

  @override
  State<OpenCodeBridgeApp> createState() => OpenCodeBridgeAppState();
}

class OpenCodeBridgeAppState extends State<OpenCodeBridgeApp>
    with WidgetsBindingObserver {
  SettingsRepository? _settings;

  /// The health URI of the bridge child process (issue #512, ADR-0013): set
  /// when the launcher's [BridgeLauncher.start] announced it, `null` when no
  /// server entry is running (or it failed). The client repositories read
  /// their base from here (server mode) — the child's whole HTTP surface lives
  /// behind it.
  Uri? _childHealthUri;

  NotificationService? _notifications;

  /// The app-level connection monitor (issue #469): the kept-alive provider
  /// owns the instance and its lifetime (its polling timer is cancelled in
  /// the provider's [Ref.onDispose] when the container goes away), so the
  /// root reads it through [connectionMonitorProvider] instead of holding a
  /// field.
  ConnectionMonitor get _monitor => _container.read(connectionMonitorProvider);

  /// The bridge child process launcher (issue #512, ADR-0013): the injected
  /// one for the tests, the real [ProcessBridgeLauncher] otherwise.
  late final BridgeLauncher _launcher =
      widget.launcher ?? ProcessBridgeLauncher();

  /// The connection monitor's listener driving the bridge-down error surface
  /// (issue #513): attached when a server entry starts, removed on a re-entry
  /// and in [dispose]. The root owns the state (it knows the launcher's
  /// lifecycle); the shell's banner reads it through [bridgeStatusProvider].
  void _onMonitorState() => _syncBridgeDownState();

  /// Whether a manual relaunch is in flight (issue #513): the banner shows
  /// the relaunch's busy state instead of the error while it runs, and a
  /// second tap is ignored (no double respawn).
  bool _relaunching = false;

  /// Whether the launcher is currently bounded-auto-respawning a crashed
  /// child (issue #834): while true the connection monitor's disconnected
  /// flip is not the terminal surface — the launcher's event stream owns the
  /// visible attempt notice until it restarts or exhausts.
  bool _autoRespawning = false;

  /// The launcher's bounded auto-respawn event subscription (issue #834),
  /// created when server mode starts the child and cancelled on client
  /// entry / app relaunch / dispose. Kept lazy so client-only platforms
  /// never construct the real launcher.
  StreamSubscription<BridgeRespawnEvent>? _respawnSub;

  /// Whether the soft app relaunch is in flight (issue #804): a second
  /// request is ignored while the old runtime tears down and the boot
  /// re-runs.
  bool _appRelaunching = false;

  /// The app-level Riverpod container (ADR-0011): the kept-alive home of the
  /// settings, which the presentation reads through its providers. The root
  /// owns it for the app's life (created in [initState], disposed in
  /// [dispose] — and replaced by a fresh container on a soft relaunch,
  /// issue #804), and seeds its providers from the objects it builds
  /// imperatively during the boot — the root's collapse to providers is a
  /// later phase. [widget.overrides] is the test seam (the connection
  /// monitor faked for the child-dies test, for instance).
  late ProviderContainer _container;

  /// The subscription feeding the tapped-notification links into the
  /// one-shot deep-link target (issue #287): the notify layer stays a
  /// source of [DeepLink] values; the one-shot lives on the kept-alive
  /// `deepLinkTargetProvider`, which the shell mounts and disposes freely
  /// (a re-login, a reconnect) re-reads — a target set while the shell was
  /// away stays on the provider. Cleared on every re-entry.
  StreamSubscription<DeepLink>? _deepLinksSub;

  /// The desktop host: server or client at every launch. Android (and any
  /// future client-only platform) goes straight to client mode; the desktop
  /// platforms — Linux and Windows (issue #538) — show the choice. The
  /// phase-1 server gate was removed with the phase-2 server mode
  /// (issue #544): every desktop host serves.
  bool get _showsModeChoice =>
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.windows;

  /// Where the bridge's API lives for the client repositories: the bridge
  /// child's loopback base in server mode, the tunnel URL from Settings in
  /// client mode, or `null` when the server child is not running or the client
  /// mode has no tunnel URL yet (the repositories stay unbound).
  Uri? get _bridgeBase {
    final entry = _container.read(appModeProvider);
    if (entry.mode == mode.AppMode.server) {
      return _childHealthUri?.replace(path: '/');
    }
    if (entry.mode == mode.AppMode.client) {
      final url = _settings?.tunnelUrl.trim() ?? '';
      if (url.isNotEmpty) return parseTunnelUrl(url);
    }
    return null;
  }

  /// Writes the (re-)entry's bridge base to the shared [bridgeBaseProvider]
  /// (issue #708): the root no longer knows the construction shape of the
  /// app-level repositories — each domain provider builds its repository
  /// from the base on demand ([dockerProvider], [fsProvider],
  /// [sessionsProvider], [eventsSourceProvider], [tunnelProvider],
  /// [orbsProvider] all watch [bridgeBaseProvider]), so a re-entry writes a
  /// **single value** and every repository rebuilds at the fresh base. A
  /// `null` base (no bridge, or the tunnel URL cleared) rebuilds them all to
  /// `null`, so no consumer points at a stale base.
  void _seedBridgeProviders() {
    _container.read(bridgeBaseProvider.notifier).bind(_bridgeBase);
    // The Tailscale setup controller's seams (issue #670, #657's controller):
    // configured on every (re)seed. The controller itself is the app-level
    // kept-alive provider the first-launch prompt and Settings' re-configure
    // both read; it reads the tunnel repository through the app-level
    // [tunnelProvider] (issue #708 — the base seeded above feeds it, no
    // second repository is built here). A `null` binding keeps the controller
    // inert (the first-launch check answers "no prompt").
    //
    // The install's on-demand elevation seam (#681): on Linux the install
    // action requests root through `pkexec` (the polkit consent — the
    // explicit-consent request, never a silent privilege escalation); the
    // other platforms (and the opt-out) leave it `null` — the install script
    // then runs through the plain process seam and its own sudo path. The
    // composition root is the documented place that wires the two halves
    // (ADR-0010's gray zone), so the elevator is built here rather than in
    // the client-half flow.
    _container
        .read(tailscaleSetupControllerProvider.notifier)
        .configure(
          seams: TailscaleSetupSeams(
            elevator: defaultTargetPlatform == TargetPlatform.linux
                ? PkexecRootElevator()
                : null,
          ),
        );
    // The desktop session sounds (issue #246): re-aimed at the shared source
    // — `null` (no bridge) is silence; the attach is idempotent per source.
    unawaited(
      _container
          .read(sessionSoundProvider)
          ?.attach(_container.read(eventsSourceProvider)),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _container = ProviderContainer(overrides: widget.overrides);
    _bindAppActions();
    _boot();
  }

  /// Binds the root's imperative app actions (issue #469) onto the
  /// kept-alive [appActionsProvider], before the boot can trigger a first
  /// build. The closures read the root's live fields at call time (a
  /// re-entry, a new notifications service, a fresh container), so the
  /// binding stays valid for the app's life; the presentation calls them
  /// through `ref.watch(appActionsProvider)` instead of a callback chain.
  /// A soft relaunch (issue #804) recreates the container and binds again.
  void _bindAppActions() {
    _container
        .read(appActionsProvider.notifier)
        .bind(
          AppActionsBag(
            onTunnelUrlCommitted: () {
              final settings = _settings;
              if (settings != null) _enter(settings, mode.AppMode.client);
            },
            onNotifyToggled: () {
              unawaited(_notifications?.reregister());
            },
            onPushProjectCommitted: () {
              final settings = _settings;
              if (settings == null) return;
              _startNotifications(settings);
            },
            onServiceAccountCommitted: () {
              // The Settings save already wrote the file; the running bridge
              // child picks it up without a restart (issue #24) — over the
              // notify-reload HTTP endpoint (issue #511), fire-and-forget.
              final uri = _childHealthUri;
              if (uri == null) return;
              unawaited(_reloadNotify(uri));
            },
            onAfkChanged: () {
              // The AFK setting already persisted in the Settings tab; hand the
              // fresh values to the bridge child over the settings-sync HTTP
              // endpoint (issue #511, spec #376 T1) — no restart. The next orb
              // spawn reads the new cap, the next AFK session creation the new
              // model, and a toggle-on (re-)ensures the session (create or
              // reuse the one the service still has).
              final settings = _settings;
              final uri = _childHealthUri;
              if (settings == null || uri == null) return;
              unawaited(_syncAfkSettings(uri, settings.afk));
            },
            onThemeModeChanged: () {
              // The choice is already persisted by whoever changed it (the
              // Settings tab or the structured view's /themes); the rebuild
              // re-themes from the same settings (issue #49).
              if (mounted) setState(() {});
            },
            onLocaleChanged: () {
              // The choice is already persisted by the Settings tab; the
              // rebuild re-localizes from the same settings (issue #784).
              if (mounted) setState(() {});
            },
            onRelaunchApp: () {
              // The language-switch prompt's "Relaunch the app" action
              // (issue #804): re-run the boot from a fresh container so the
              // persisted locale applies to the whole UI.
              unawaited(relaunchApp());
            },
            bridgeProfileHealthProbe: ConnectionMonitor.probeHealth,
            onBridgeProfileSwitched: (BridgeProfile profile) {
              // Issue #775: the profile already passed its connection test
              // and is marked last-used; re-enter client mode so the
              // repositories rebind to its base. Client mode only — a
              // switch in server mode would change the loopback binding.
              if (_container.read(appModeProvider).mode !=
                  mode.AppMode.client) {
                return;
              }
              final settings = _settings;
              if (settings != null) {
                unawaited(_enter(settings, mode.AppMode.client));
              }
            },
          ),
        );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Android suspends the app (issue #41): on returning to the foreground,
    // re-probe the bridge now so the indicator does not wait for the next
    // tick, and reconnect the shared event stream — the connection is the
    // app's, so its foreground reconnection is the root's, not a tab's. (If
    // Android killed the process, a fresh launch already runs the full
    // restore: settings and connections.)
    if (state == AppLifecycleState.resumed) {
      _monitor.reprobe();
      _reconnectEvents();
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    // The window close on Linux (issue #551): the engine asks the observers
    // through [WidgetsBinding.handleRequestAppExit] and kills the process
    // once every answer lands — [State.dispose] never runs on this path (a
    // widget dispose fires on tree removal, not on process exit), so the
    // child stop must happen here. The stop is the ADR-0002 lifecycle the
    // launcher already implements (SIGTERM, bounded grace, SIGKILL), and its
    // tunnel and opencode children go down with it. The engine awaits this
    // future before exiting, so the child is always torn down first; the
    // exit itself always proceeds — a stop failure (the real launcher
    // swallows its own errors, but a fake or a future regression may not) is
    // reported and never blocks the exit.
    try {
      await _launcher.stop();
    } catch (_) {
      // The child is already gone, or stopping it failed; either way the
      // exit proceeds.
    }
    return AppExitResponse.exit;
  }

  Future<void> _boot() async {
    final settings = await SettingsRepository.load();
    if (!mounted) return;
    // The desktop session sounds (issue #246): the toggle is read from the
    // live settings on every event, so a change in Settings applies at once.
    // Bound on the kept-alive provider (issue #469) instead of a root field:
    // its lifetime is the container's, and it is re-aimed by
    // [_seedBridgeProviders] on every (re)seed.
    _container
        .read(sessionSoundProvider.notifier)
        .bind(SessionSoundService.live(() => settings.soundEvents));
    // Seed the app-level settings provider (ADR-0011): the presentation
    // reads it from here instead of the shell threading the object down.
    _container.read(appSettingsProvider.notifier).bind(settings);
    setState(() => _settings = settings);
    if (!_showsModeChoice) {
      await _enter(settings, mode.AppMode.client);
    }
  }

  void _choose(mode.AppMode chosen) {
    _enter(_settings!, chosen);
  }

  Future<void> _enter(SettingsRepository settings, mode.AppMode chosen) async {
    if (chosen == mode.AppMode.server) {
      _autoRespawning = false;
      _ensureRespawnListener();
      _container.read(bridgeStatusProvider.notifier).report(null);
      _container.read(bridgeRespawnProvider.notifier).report(null);
      try {
        // The bridge is an app-owned child process (issue #512, ADR-0013):
        // the launcher starts it and waits for its ready line. The child owns
        // the tunnel lifecycle (the tailscale daemon controls, ADR-0014), the
        // automated lifecycle pass (issue #101, spec §2.10), and the host
        // opencode boot (issue #153, ADR-0002/ADR-0008: server mode is the
        // on-switch; a failed boot degrades to `opencode_unavailable` — the
        // child still serves, with the tunnel and orbs unchanged).
        final healthUri = await _launcher.start();
        _childHealthUri = healthUri;
        // The AFK settings (spec #376, T1): the child is handed the persisted
        // values at startup over the settings-sync HTTP endpoint (issue
        // #511). When the arm is on, this also ensures the AFK session
        // (create or reuse the one the service still has — the bridge's
        // startup re-arm) and stores its id.
        unawaited(_syncAfkSettings(healthUri, settings.afk));
        // Seed the app-level mode entry (issue #469): a successful server
        // start — the presentation reads the mode and the local bridge URI
        // from the provider instead of the root's fields.
        _container
            .read(appModeProvider.notifier)
            .bind(AppModeEntry(mode: chosen, localBridgeUri: healthUri));
        _monitor.connect(() => healthUri);
        // The bridge-down error surface (issue #513): the monitor's link
        // state drives it from here on — a `disconnected` flip in server mode
        // is the child dying (crash, kill, or a stopped port), and the root
        // reports the visible error with the manual relaunch action.
        _monitor.addListener(_onMonitorState);
        _syncBridgeDownState();
      } catch (error) {
        // E.g. the bridge port is already held by another instance, or the
        // child binary is missing: the mode choice screen stays up (the mode
        // is `null`) with the failure shown.
        _childHealthUri = null;
        _container
            .read(appModeProvider.notifier)
            .bind(
              AppModeEntry(
                mode: null,
                serverError: 'Could not start the bridge: $error',
              ),
            );
      }
      await _notifications?.stop();
      _notifications = null;
      _clearDeepLinkTarget();
    } else {
      // The bridge-down and auto-respawn surfaces belong to a server entry
      // (issue #513, #834): a re-entry into client mode detaches the monitor
      // listener, cancels the launcher event subscription, and clears the
      // state — the surface never outlives the entry that raised it, and
      // client mode never respawns a local bridge it does not own.
      _monitor.removeListener(_onMonitorState);
      _autoRespawning = false;
      _cancelRespawnListener();
      _container.read(bridgeStatusProvider.notifier).report(null);
      _container.read(bridgeRespawnProvider.notifier).report(null);
      // Seed the app-level mode entry (issue #469): client — the local
      // bridge URI is carried as-is (a previous server child's URI when a
      // server entry ran before this one), exactly as the old root field
      // held it.
      _container
          .read(appModeProvider.notifier)
          .bind(AppModeEntry(mode: chosen, localBridgeUri: _childHealthUri));
      final url = settings.tunnelUrl.trim();
      if (url.isEmpty) {
        _monitor.disconnect();
        await _notifications?.stop();
        _notifications = null;
        _clearDeepLinkTarget();
      } else {
        // The monitor reads the tunnel URL live: the Settings field writes
        // it on every keystroke, so the health probe follows the URL before
        // it is committed.
        _monitor.connect(
          () => parseTunnelUrl(settings.tunnelUrl).replace(path: healthPath),
        );
        // Push (issue #24): this device registers its FCM token with the
        // bridge behind the tunnel. The flow is a no-op off Android (no FCM)
        // and until the Firebase project is pasted in Settings.
        _startNotifications(settings);
      }
    }
    // The bridge repositories follow the entry: server mode points at
    // loopback, client mode at the tunnel URL (or stays unbound without one).
    _seedBridgeProviders();
    if (mounted) setState(() {});
  }

  /// Hands the AFK settings to the bridge child over the settings-sync HTTP
  /// endpoint (issue #511, spec #376 T1): fire-and-forget — a failed sync
  /// degrades (the child keeps its own persisted values) rather than blocking
  /// the entry or the Settings save.
  Future<void> _syncAfkSettings(Uri healthUri, AfkSettings afk) async {
    try {
      await AfkClient(healthUri.replace(path: '/')).syncSettings(afk);
    } on AfkClientError {
      // The child is unreachable (it died between its ready line and now) or
      // answered an error: the settings stay at the child's own values.
    }
  }

  /// Subscribes to the launcher's bounded auto-respawn events (issue #834)
  /// for a server entry. Idempotent; the subscription is cancelled on client
  /// entry, app relaunch, and dispose.
  void _ensureRespawnListener() {
    _respawnSub ??= _launcher.respawnEvents.listen(_onRespawnEvent);
  }

  void _cancelRespawnListener() {
    final sub = _respawnSub;
    _respawnSub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  /// Surfaces the launcher's bounded auto-respawn attempt (issue #834):
  /// attempts show as a visible notice, a successful restart recovers the
  /// providers/monitor without user action, and exhaustion falls back to the
  /// terminal [BridgeDownError] with the manual relaunch action and the last
  /// failure's diagnostics (#575). Client mode never reacts (there is no
  /// local bridge to restart).
  void _onRespawnEvent(BridgeRespawnEvent event) {
    if (!mounted) return;
    final entry = _container.read(appModeProvider);
    if (entry.mode != mode.AppMode.server) return;
    final l10n = AppLocalizations(_settings?.locale ?? AppLocale.english);
    final notice = _container.read(bridgeRespawnProvider.notifier);
    final status = _container.read(bridgeStatusProvider.notifier);
    switch (event.kind) {
      case BridgeRespawnEventKind.attempting:
        _autoRespawning = true;
        status.report(null);
        notice.report(
          BridgeRespawnNotice(
            message: l10n.fmt(AppStringKey.bridgeRespawning, {
              'attempt': '${event.attempt}',
              'max': '${event.maxAttempts}',
            }),
            attempt: event.attempt,
            maxAttempts: event.maxAttempts,
            isRestarting: true,
          ),
        );
        if (mounted) setState(() {});
      case BridgeRespawnEventKind.restarted:
        _autoRespawning = false;
        status.report(null);
        final healthUri = event.healthUri;
        if (healthUri != null) {
          _recoverServerBridge(healthUri);
        } else {
          _monitor.reprobe();
        }
        notice.report(
          BridgeRespawnNotice(
            message: l10n.fmt(AppStringKey.bridgeRestarted, {
              'attempt': '${event.attempt}',
              'max': '${event.maxAttempts}',
            }),
            attempt: event.attempt,
            maxAttempts: event.maxAttempts,
            isRestarting: false,
          ),
        );
        if (mounted) setState(() {});
      case BridgeRespawnEventKind.exhausted:
        _autoRespawning = false;
        notice.report(null);
        // Stop the health polling until the manual relaunch reconnects it:
        // a later monitor flip must not overwrite the terminal failure with
        // the generic stopped message.
        _monitor.disconnect();
        final error = event.error;
        status.report(
          BridgeDownError(
            message: error == null
                ? l10n.t(AppStringKey.bridgeDownStopped)
                : l10n.fmt(AppStringKey.bridgeDownRestartExhausted, {
                    'attempts': '${event.attempt}',
                    'error': '$error',
                  }),
            onRelaunch: relaunchBridge,
          ),
        );
        if (mounted) setState(() {});
    }
  }

  /// Re-seeds the server-mode binding at a fresh child's [healthUri]
  /// (issue #834: extracted from the manual relaunch, reused by the bounded
  /// auto-respawn on success): the AFK handoff, mode entry, monitor re-point,
  /// and provider re-seed all follow the fresh child.
  void _recoverServerBridge(Uri healthUri) {
    _childHealthUri = healthUri;
    final settings = _settings;
    if (settings != null) {
      unawaited(_syncAfkSettings(healthUri, settings.afk));
    }
    _container
        .read(appModeProvider.notifier)
        .bind(
          AppModeEntry(mode: mode.AppMode.server, localBridgeUri: healthUri),
        );
    _monitor.connect(() => healthUri);
    _seedBridgeProviders();
    if (mounted) setState(() {});
  }

  /// Syncs the bridge-down error surface (issue #513, ADR-0013's crash
  /// policy, amended by #834) from the connection monitor's state: in server
  /// mode, a `disconnected` link (the child was up and is now unreachable —
  /// crashed, killed, or its port stopped answering) reports the
  /// [BridgeDownError] with the manual relaunch action; anything else
  /// (connected, connecting, or a re-entry that re-pointed the monitor)
  /// clears it. While a relaunch or a bounded auto-respawn is in flight the
  /// launcher owns the surface (its notice or terminal exhausted event), and
  /// client mode never reports it — there is no local bridge to relaunch.
  void _syncBridgeDownState() {
    final entry = _container.read(appModeProvider);
    final status = _container.read(bridgeStatusProvider.notifier);
    if (entry.mode != mode.AppMode.server) {
      status.report(null);
      return;
    }
    // The manual relaunch or bounded auto-respawn owns the surface while it
    // runs.
    if (_relaunching || _autoRespawning) return;
    if (_monitor.state == LinkState.disconnected) {
      status.report(
        BridgeDownError(
          message: AppLocalizations(_settings?.locale ?? AppLocale.english)
              .t(AppStringKey.bridgeDownStopped),
          onRelaunch: relaunchBridge,
        ),
      );
    } else {
      status.report(null);
    }
  }

  /// The soft app relaunch (issue #804): re-runs the boot from a fresh
  /// provider container so the whole UI — including const widgets and
  /// pre-translated state — picks up the persisted locale. It mirrors a real
  /// launch closely without exiting the process: tears down the old
  /// runtime (monitor listener, deep links, notifications, bridge child),
  /// drops the old container, then boots again. On desktop the fresh boot
  /// lands on the mode choice screen (every launch does); on the client-only
  /// platforms it enters client mode straight away — each in the newly
  /// persisted locale.
  Future<void> relaunchApp() async {
    if (_appRelaunching) return;
    _appRelaunching = true;
    try {
      final oldContainer = _container;
      oldContainer
          .read(connectionMonitorProvider)
          .removeListener(_onMonitorState);
      _autoRespawning = false;
      _cancelRespawnListener();
      _clearDeepLinkTarget();
      final notifications = _notifications;
      _notifications = null;
      unawaited(notifications?.stop());
      await _launcher.stop();
      if (!mounted) return;
      oldContainer.dispose();
      setState(() {
        _settings = null;
        _childHealthUri = null;
        _relaunching = false;
      });
      _container = ProviderContainer(overrides: widget.overrides);
      _bindAppActions();
      await _boot();
    } finally {
      _appRelaunching = false;
    }
  }

  /// The manual relaunch (issue #513, ADR-0013, amended by #834): spawns a
  /// fresh bridge child through the same launcher seam the first start used,
  /// waits for its health, and re-seeds the providers at the fresh child's
  /// base — the UI recovers without an app restart. Together with the
  /// launcher's bounded auto-respawn (up to 3 attempts; issue #834) this is
  /// the manual fallback after the attempt budget is exhausted; a manual
  /// relaunch also resets the launcher's attempt counter. A failed relaunch
  /// (port held, binary missing) shows the failure and returns to the error
  /// state — no hang, no infinite retry.
  Future<void> relaunchBridge() async {
    if (_relaunching) return;
    final entry = _container.read(appModeProvider);
    if (entry.mode != mode.AppMode.server) return;
    _autoRespawning = false;
    setState(() => _relaunching = true);
    _container.read(bridgeStatusProvider.notifier).report(null);
    _container.read(bridgeRespawnProvider.notifier).report(null);
    try {
      final healthUri = await _launcher.start();
      if (!mounted) return;
      // The startup AFK handoff rides the fresh child too (#511), the mode
      // entry re-seeds with its URI, the monitor re-points and re-probes,
      // and the providers re-seed at the fresh base (sessions, events, orbs,
      // docker, fs, tunnel): the durable SSE seqs make catch-up lossless
      // (ADR-0013's preserved invariant).
      _recoverServerBridge(healthUri);
    } catch (error) {
      // A failed relaunch (the port is held by another instance, the binary
      // is missing): show the failure and return to the error state — no
      // hang, no infinite retry (the user can press Relaunch again).
      if (!mounted) return;
      _container
          .read(bridgeStatusProvider.notifier)
          .report(
            BridgeDownError(
              message: AppLocalizations(_settings?.locale ?? AppLocale.english)
                  .fmt(AppStringKey.bridgeDownRelaunchFailed, {'error': error}),
              onRelaunch: relaunchBridge,
            ),
          );
    } finally {
      if (mounted) setState(() => _relaunching = false);
    }
  }

  /// Asks the bridge child to reload its notify configuration (issue #511):
  /// the Settings save already wrote the service-account file, the child
  /// re-reads it without a restart. Fire-and-forget, same degradation as
  /// [_syncAfkSettings] (the next toggle change re-registers).
  Future<void> _reloadNotify(Uri healthUri) async {
    try {
      await NotifyClient(healthUri.replace(path: '/')).reload();
    } on NotifyClientError {
      // The child is unreachable or answered an error: the saved credential
      // goes live on the child's next reload instead.
    }
  }

  /// Reconnects the app's shared event stream (issue #41): on returning to
  /// the foreground, the SSE connection is dropped (the app was suspended),
  /// so it reconnects now — with the current tunnel URL — rather than waiting
  /// for the drop to time out. No-op without a bound source (no bridge).
  void _reconnectEvents() {
    final source = _container.read(eventsSourceProvider);
    if (source != null) unawaited(source.reconnect());
  }

  /// (Re)starts this device's push flow against the bridge behind the tunnel
  /// (issue #24): a fresh [NotificationService] per call, so a Firebase
  /// project saved in Settings re-initializes the flow. The flow is a no-op
  /// off Android (no FCM) and until the project is pasted.
  void _startNotifications(SettingsRepository settings) {
    final old = _notifications;
    _notifications = null;
    unawaited(old?.stop());
    _clearDeepLinkTarget();
    final notifications = NotificationService(
      settings: settings,
      bridgeBase: parseTunnelUrl(settings.tunnelUrl).replace(path: '/'),
    );
    _notifications = notifications;
    // The one-shot deep-link target (issue #287): the tapped links feed the
    // kept-alive provider — the notify layer stays a source of [DeepLink]
    // values, the one-shot lives on the provider (cleared above by
    // [_clearDeepLinkTarget]).
    final target = _container.read(deepLinkTargetProvider.notifier);
    _deepLinksSub = notifications.deepLinks.listen(target.apply);
    unawaited(notifications.start());
    // The new service has a fresh deep-link target: rebuild HomeShell so it
    // points at it (and the Settings tab's status text picks up the saved
    // project).
    if (mounted) setState(() {});
  }

  /// Tears down this device's deep-link wiring (a re-entry, the tunnel URL
  /// cleared, the app's dispose): the provider's target is consumed, so a
  /// remounted shell never re-opens a stale link.
  void _clearDeepLinkTarget() {
    _deepLinksSub?.cancel();
    _deepLinksSub = null;
    _container.read(deepLinkTargetProvider.notifier).consume();
  }

  /// The desktop first-launch Tailscale prompt (issue #670, #657's
  /// [TailscaleSetupController.firstLaunchPrompt]): shown once per launch on
  /// the desktop platforms (`_showsModeChoice` is the desktop gate:
  /// Linux/Windows) after the mode is chosen, when the bridge's report says
  /// Tailscale is not installed. Skipping leaves the app fully usable (local
  /// mode), and the controller's `answered` state keeps the prompt from
  /// re-nagging within the launch — a re-entry re-checks the report (a
  /// re-entry moves the base), so a still-uninstalled host prompts again
  /// only if the user has not answered yet (they have — `answered` holds
  /// for the launch).
  void _maybeShowTailscaleFirstLaunchPrompt(BuildContext context) {
    if (!_showsModeChoice) return;
    // The controller reads its seams over the seeded repository (the root
    // seeds them in [_seedBridgeProviders]); a `null` repository keeps it
    // inert, so an unbound base is a no-op — the prompt never blocks the
    // app. Fire-and-forget: the controller swallows the repository failure
    // (an unreachable bridge answers "no prompt").
    unawaited(
      _container
          .read(tailscaleSetupControllerProvider.notifier)
          .firstLaunchPrompt(context)
          .catchError((_) => null),
    );
  }

  /// The app's [MaterialApp] (issue #49): the theme follows the persisted
  /// choice; a changed choice rebuilds here and re-themes the whole app
  /// live (no restart).
  ///
  /// The scope hoisting (issue #590): the [UncontrolledProviderScope] wraps
  /// the [MaterialApp], not the home route. A `showDialog`/`showModalBottomSheet`
  /// mounts its route on MaterialApp's **root Navigator** — which sits above
  /// the home route — so a scope inside the home left every Consumer dialog
  /// mounted above the container: its first `ref.read` threw `Bad state: No
  /// ProviderScope found` and the dialog's buttons died silently. Hoisted
  /// here, every route — dialogs and sheets included — renders under the
  /// container.
  Widget _materialApp(ThemeMode mode, Widget home) => UncontrolledProviderScope(
    container: _container,
    child: appMaterialApp(mode, home),
  );

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    if (settings == null) {
      return _materialApp(
        ThemeMode.system,
        const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    final entry = _container.read(appModeProvider);
    final chosen = entry.mode;
    if (chosen == null) {
      return _showsModeChoice
          ? _materialApp(
              settings.themeMode,
              // The mode choice screen reads its inputs from the app-level
              // providers (the persisted settings, the mode entry's server
              // error, issue #469) — the hoisted scope (_materialApp, issue
              // #590) covers it. The phase-1 server gate (issue #538) was
              // removed by the phase-2 server-mode work (issue #544): server
              // mode runs on Windows too, so no host gate stays on the screen.
              ModeChoiceScreen(onSelected: _choose),
            )
          : _materialApp(
              settings.themeMode,
              const Scaffold(body: Center(child: CircularProgressIndicator())),
            );
    }
    return _materialApp(
      settings.themeMode,
      // The shell takes no params (issue #469): its dependencies are the
      // app-level providers, and the root's imperative callbacks ride the
      // kept-alive `appActionsProvider` (bound in `initState`).
      //
      // The desktop first-launch Tailscale prompt (issue #670) hooks in
      // here: the post-frame deferral sits INSIDE the home (below the
      // MaterialApp's root Navigator), so the captured context has a
      // Navigator to show the prompt on; `HomeShell` fires it once per
      // launch (the controller's `answered` state is the per-launch
      // guard).
      _FirstLaunchPromptHost(
        onFirstLaunch: _maybeShowTailscaleFirstLaunchPrompt,
        child: const HomeShell(),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // The bridge-down surface's monitor listener and the bounded auto-respawn
    // event subscription go with the root (issue #513, #834): the monitor
    // itself is disposed by its provider, but the listener is the root's.
    _monitor.removeListener(_onMonitorState);
    _autoRespawning = false;
    _cancelRespawnListener();
    // The deep-link target is consumed from the container, so it runs before
    // the container is disposed (issue #469); the monitor's polling timer and
    // the session-sound detach run in their providers' [Ref.onDispose], so
    // the container's dispose alone tears them down.
    _clearDeepLinkTarget();
    // The app-level providers go with the app (their kept-alive state is
    // dropped with the container).
    _container.dispose();
    unawaited(_notifications?.stop());
    // The bridge child goes down with the app (issue #512, ADR-0002): SIGTERM,
    // bounded grace, SIGKILL — its tunnel and opencode children go down with
    // it.
    unawaited(_launcher.stop());
    super.dispose();
  }
}

/// The first-launch prompt's hook host (issue #670): wraps the entered
/// state (the [HomeShell]) and fires [onFirstLaunch] on the first frame,
/// from a context **inside the home** — below the MaterialApp's root
/// Navigator, so the controller's `Navigator.of(context)` finds the
/// Navigator to show the prompt on. The deferral is per launch: the host
/// fires once (the controller's `answered` state is the per-launch guard —
/// a re-entry rebuilds the host, but the check re-reads the report and the
/// answered state keeps the prompt from re-nagging).
class _FirstLaunchPromptHost extends StatefulWidget {
  const _FirstLaunchPromptHost({
    required this.child,
    required this.onFirstLaunch,
  });

  /// The entered state (the shell).
  final Widget child;

  /// The root's first-launch hook (fires on the first frame).
  final void Function(BuildContext context) onFirstLaunch;

  @override
  State<_FirstLaunchPromptHost> createState() => _FirstLaunchPromptHostState();
}

class _FirstLaunchPromptHostState extends State<_FirstLaunchPromptHost> {
  /// Whether the first-frame hook has fired (once per host instance — a
  /// re-entry rebuilds the host, but the controller's `answered` state is
  /// the per-launch guard).
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _fired) return;
      _fired = true;
      widget.onFirstLaunch(context);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
