import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../access/access_providers.dart';
import '../../access/access_service.dart';
import '../../access/access_token_store.dart';
import 'app_mode.dart' as mode;
import 'app_providers.dart';
import '../../bridge/bridge_server.dart';
import '../../bridge/core/http/health_http.dart';
import '../net/authenticated_http.dart';
import '../net/connection_monitor.dart';
import '../net/net_providers.dart';
import '../../notify/deep_link.dart';
import '../../notify/notification_service.dart';
import '../../docker/docker_providers.dart';
import '../../docker/docker_repository.dart';
import '../../fs/fs_providers.dart';
import '../../fs/fs_repository.dart';
import '../../orbs/orbs_providers.dart';
import '../../orbs/orbs_repository.dart';
import '../../sessions/events_client.dart';
import '../../sessions/sessions_providers.dart';
import '../../sessions/sessions_repository.dart';
import '../../tunnel/tunnel_providers.dart';
import '../../tunnel/tunnel_repository.dart';
import '../../settings/settings_providers.dart';
import '../../settings/settings_repository.dart';
import '../../sound/session_sound.dart';
import '../../sound/sound_providers.dart';
import 'tunnel_url.dart';
import '../../notify/deep_link_target.dart';
import 'home_shell.dart';
import 'mode_choice_screen.dart';

import '../ui/theme.dart';

/// The app root.
///
/// Desktop (Linux) launches show the mode choice at every launch; Android
/// (and future client-only desktops) go straight to client mode. Server
/// mode hosts the embedded bridge and points the client at it on loopback;
/// client mode connects to the tunnel URL from Settings.
class OpenCodeBridgeApp extends StatefulWidget {
  const OpenCodeBridgeApp({super.key});

  @override
  State<OpenCodeBridgeApp> createState() => OpenCodeBridgeAppState();
}

class OpenCodeBridgeAppState extends State<OpenCodeBridgeApp>
    with WidgetsBindingObserver {
  SettingsRepository? _settings;
  BridgeServer? _bridge;
  AccessService? _access;
  NotificationService? _notifications;

  /// The app-level connection monitor (issue #469): the kept-alive provider
  /// owns the instance and its lifetime (its polling timer is cancelled in
  /// the provider's [Ref.onDispose] when the container goes away), so the
  /// root reads it through [connectionMonitorProvider] instead of holding a
  /// field.
  ConnectionMonitor get _monitor => _container.read(connectionMonitorProvider);

  /// The app-level Riverpod container (ADR-0011): the kept-alive home of the
  /// settings and the access session, which the presentation reads through
  /// its providers. The root owns it for the app's life (created here,
  /// disposed in [dispose]), and seeds its providers from the objects it
  /// builds imperatively during the boot — the root's collapse to providers
  /// is a later phase.
  late final ProviderContainer _container = ProviderContainer();

  /// The subscription feeding the tapped-notification links into the
  /// one-shot deep-link target (issue #287): the notify layer stays a
  /// source of [DeepLink] values; the one-shot lives on the kept-alive
  /// `deepLinkTargetProvider`, which the shell mounts and disposes freely
  /// (a re-login, a reconnect) re-reads — a target set while the shell was
  /// away stays on the provider. Cleared on every re-entry.
  StreamSubscription<DeepLink>? _deepLinksSub;

  /// The desktop host: server or client at every launch.
  bool get _showsModeChoice => defaultTargetPlatform == TargetPlatform.linux;

  /// Where the bridge's API lives for the client repositories: loopback in
  /// server mode, the tunnel URL from Settings in client mode, or `null` when
  /// the client mode has no tunnel URL yet (the repositories stay unbound).
  Uri? get _bridgeBase {
    final entry = _container.read(appModeProvider);
    if (entry.mode == mode.AppMode.server) {
      return _bridge?.healthUri.replace(path: '/');
    }
    if (entry.mode == mode.AppMode.client) {
      final url = _settings?.tunnelUrl.trim() ?? '';
      if (url.isNotEmpty) return parseTunnelUrl(url);
    }
    return null;
  }

  /// The Access login's header provider for the client repositories; `null`
  /// in server mode (the loopback needs no Authorization header). The
  /// provider re-reads the token on every request, so a repository seeded
  /// before the login completes still authenticates once it does.
  AuthHeaderProvider? get _authHeader {
    final entry = _container.read(appModeProvider);
    if (entry.mode != mode.AppMode.client) return null;
    final access = _access;
    if (access == null) return null;
    return access.authorizationHeader;
  }

  /// (Re)seeds the app-level bridge data-layer providers from the
  /// repositories the root builds at the current bridge base (ADR-0011): the
  /// filesystem (issue #54's "New project" picker), the sessions (issue
  /// #467's home list / detail / actions), the tunnel (issue #22's status /
  /// recheck / start / login / assisted setup), docker (issue #21's container
  /// list / actions / logs / compose), and orbs (issue #93/#96's orb list /
  /// create / lifecycle) are read through their providers, not threaded down
  /// the shell's callback chain; the **one shared SSE source** (issue #467)
  /// is bound the same way, the [eventsSourceProvider] owning the connection's
  /// lifetime, and the desktop session sounds are re-aimed at it. `null` base
  /// (no bridge, or the tunnel URL cleared) clears each binding so no consumer
  /// points at a stale base.
  void _seedBridgeProviders() {
    final base = _bridgeBase;
    final auth = _authHeader;
    if (base != null) {
      _container
          .read(dockerProvider.notifier)
          .bind(DockerRepository(base, auth: auth));
      _container.read(fsProvider.notifier).bind(FsRepository(base, auth: auth));
      _container
          .read(sessionsProvider.notifier)
          .bind(SessionsRepository(base, auth: auth));
      _container
          .read(eventsSourceProvider.notifier)
          .bind(EventsClient(base, auth: auth));
      _container
          .read(tunnelProvider.notifier)
          .bind(TunnelRepository(base, auth: auth));
      _container
          .read(orbsProvider.notifier)
          .bind(OrbsRepository(base, auth: auth));
    } else {
      _container.read(dockerProvider.notifier).bind(null);
      _container.read(fsProvider.notifier).bind(null);
      _container.read(sessionsProvider.notifier).bind(null);
      _container.read(eventsSourceProvider.notifier).bind(null);
      _container.read(tunnelProvider.notifier).bind(null);
      _container.read(orbsProvider.notifier).bind(null);
    }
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
    // The root's imperative app actions (issue #469): bound once, before the
    // boot can trigger a first build. The closures read the root's live
    // fields at call time (a re-entry, a new notifications service), so the
    // binding stays valid for the app's life; the presentation calls them
    // through `ref.watch(appActionsProvider)` instead of a callback chain.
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
              final access = _access;
              if (settings == null || access == null) return;
              _startNotifications(settings, access);
            },
            onServiceAccountCommitted: () {
              // The Settings save already wrote the file; the running bridge
              // picks it up without a restart (issue #24).
              unawaited(_bridge?.reloadNotify());
            },
            onAfkChanged: () {
              // The AFK setting already persisted in the Settings tab; hand the
              // fresh values to the in-process bridge (spec #376, T1) — no
              // restart. The next orb spawn reads the new cap, the next AFK
              // session creation the new model, and a toggle-on (re-)ensures the
              // session (create or reuse the one the service still has).
              final settings = _settings;
              if (settings == null) return;
              unawaited(_bridge?.updateAfKSettings(settings.afk));
            },
            onThemeModeChanged: () {
              // The choice is already persisted by whoever changed it (the
              // Settings tab or the structured view's /themes); the rebuild
              // re-themes from the same settings (issue #49).
              if (mounted) setState(() {});
            },
          ),
        );
    _boot();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Android suspends the app (issue #41): on returning to the foreground,
    // re-probe the bridge now so the indicator does not wait for the next
    // tick, and reconnect the shared event stream — the connection is the
    // app's, so its foreground reconnection is the root's, not a tab's. (If
    // Android killed the process, a fresh launch already runs the full
    // restore: settings, Access login, and connections.)
    if (state == AppLifecycleState.resumed) {
      _monitor.reprobe();
      _reconnectEvents();
    }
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
    // A re-entry makes a new client session: detach from the previous one,
    // and clear the access provider until this entry establishes a session
    // (server mode, or a client with no tunnel URL yet).
    _access?.removeListener(_onAccessState);
    _container.read(accessSessionProvider.notifier).bind(null);
    if (chosen == mode.AppMode.server) {
      try {
        // The bridge is the tunnel's supervisor (ADR-0002): it starts the
        // cloudflared child after the port is bound, so a second instance
        // (detected by the port conflict) never spawns a second tunnel.
        // It is also the host opencode service's booter (issue #153,
        // ADR-0002/ADR-0008): server mode is the on-switch, so the app turns
        // opencode on (attach to a running one, or start one) after the port
        // is bound and before the sessions/events backends are built. A
        // failed boot degrades to `opencode_unavailable` — the bridge still
        // serves, with the tunnel and orbs unchanged.
        final bridge = await BridgeServer.start(
          tunnel: BridgeServer.defaultTunnel(),
          // The automated lifecycle pass (issue #101, spec §2.10): server
          // mode is where the bridge owns orb automation.
          autoLifecyclePass: true,
          // The host opencode service boot (issue #153): the app's own
          // server-mode on-switch.
          bootstrapOpencode: BridgeServer.defaultOpencodeBooter(),
        );
        _bridge = bridge;
        // The AFK settings (spec #376, T1): the bridge is handed the persisted
        // values at startup (in-process; the settings-sync HTTP endpoint of
        // issue #511 drives the same runtime). When the arm is on,
        // this also ensures the AFK session (create or reuse the one the
        // service still has — the bridge's startup re-arm) and stores its id.
        unawaited(bridge.updateAfKSettings(settings.afk));
        // Seed the app-level mode entry (issue #469): a successful server
        // start — the presentation reads the mode and the local bridge URI
        // from the provider instead of the root's fields.
        _container
            .read(appModeProvider.notifier)
            .bind(AppModeEntry(mode: chosen, localBridgeUri: bridge.healthUri));
        _monitor.connect(() => bridge.healthUri);
      } catch (error) {
        // E.g. the bridge port is already held by another instance: the mode
        // choice screen stays up (the mode is `null`) with the failure shown.
        _container
            .read(appModeProvider.notifier)
            .bind(
              AppModeEntry(
                mode: null,
                serverError: 'Could not start the bridge: $error',
              ),
            );
      }
      _access = null;
      _monitor.setAuth(null);
      await _notifications?.stop();
      _notifications = null;
      _clearDeepLinkTarget();
    } else {
      // Seed the app-level mode entry (issue #469): client — the local
      // bridge URI is carried as-is (a previous server bridge's URI when a
      // server entry ran before this one), exactly as the old root field
      // held it.
      _container
          .read(appModeProvider.notifier)
          .bind(AppModeEntry(mode: chosen, localBridgeUri: _bridge?.healthUri));
      final url = settings.tunnelUrl.trim();
      if (url.isEmpty) {
        _monitor.disconnect();
        _access = null;
        _monitor.setAuth(null);
        await _notifications?.stop();
        _notifications = null;
        _clearDeepLinkTarget();
      } else {
        // The session and the monitor read the tunnel URL live: the Settings
        // field writes it on every keystroke, so the login and the health
        // probe follow the URL before it is committed.
        final session = AccessService(
          tunnelBase: () => parseTunnelUrl(settings.tunnelUrl),
          store: await AccessTokenStore.load(),
        );
        _access = session;
        // Seed the app-level access provider (ADR-0011): the presentation
        // reads the session from here. The root keeps its own reprobe
        // listener on the session (issue #41) — the provider only owns the
        // session's app-level lifetime.
        _container.read(accessSessionProvider.notifier).bind(session);
        _monitor.setAuth(session.authorizationHeader);
        _monitor.connect(
          () => parseTunnelUrl(settings.tunnelUrl).replace(path: healthPath),
        );
        // The login finishing must re-probe now, not on the next tick: the
        // browser bounce brought the app to the foreground before the token
        // exchange finished, so the foreground re-probe saw a `401`
        // (issue #41).
        session.addListener(_onAccessState);
        // A restart within the grant session must not re-login (issue #23).
        await session.restore();
        // Push (issue #24): this device registers its FCM token with the
        // bridge behind the tunnel (the registration rides the same
        // `Authorization` header as every other client request). The flow
        // is a no-op off Android (no FCM) and until the Firebase project
        // is pasted in Settings.
        _startNotifications(settings, session);
      }
    }
    // The bridge repositories follow the entry: server mode points at
    // loopback, client mode at the tunnel URL (or stays unbound without one).
    _seedBridgeProviders();
    if (mounted) setState(() {});
  }

  /// The Access login state changed: on logged-in, the token is in hand, so
  /// the connection indicator re-probes immediately rather than on the next
  /// tick (issue #41), and the shared event stream reconnects with the fresh
  /// token now instead of on its next event.
  void _onAccessState(AccessLoginState state) {
    if (state != AccessLoginState.loggedIn) return;
    _monitor.reprobe();
    _reconnectEvents();
  }

  /// Reconnects the app's shared event stream (issue #41): on returning to
  /// the foreground, and when a login finishes, the SSE connection is dropped
  /// (or still carrying the old token), so it reconnects now — with the
  /// current Access token — rather than waiting for the drop to time out.
  /// No-op without a bound source (no bridge).
  void _reconnectEvents() {
    final source = _container.read(eventsSourceProvider);
    if (source != null) unawaited(source.reconnect());
  }

  /// (Re)starts this device's push flow against the bridge behind the tunnel
  /// (issue #24): a fresh [NotificationService] per call, so a Firebase
  /// project saved in Settings re-initializes the flow. The flow is a no-op
  /// off Android (no FCM) and until the project is pasted.
  void _startNotifications(SettingsRepository settings, AccessService session) {
    final old = _notifications;
    _notifications = null;
    unawaited(old?.stop());
    _clearDeepLinkTarget();
    final notifications = NotificationService(
      settings: settings,
      bridgeBase: parseTunnelUrl(settings.tunnelUrl).replace(path: '/'),
      auth: session.authorizationHeader,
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

  /// The app's [MaterialApp] (issue #49): the theme follows the persisted
  /// choice; a changed choice rebuilds here and re-themes the whole app
  /// live (no restart).
  Widget _materialApp(ThemeMode mode, Widget home) =>
      appMaterialApp(mode, home);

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
              // error, issue #469) — the app's container scopes it.
              UncontrolledProviderScope(
                container: _container,
                child: ModeChoiceScreen(onSelected: _choose),
              ),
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
      UncontrolledProviderScope(
        container: _container,
        child: const HomeShell(),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // The deep-link target is consumed from the container, so it runs before
    // the container is disposed (issue #469); the monitor's polling timer and
    // the session-sound detach run in their providers' [Ref.onDispose], so
    // the container's dispose alone tears them down.
    _clearDeepLinkTarget();
    // The app-level providers go with the app (their kept-alive state is
    // dropped with the container).
    _container.dispose();
    unawaited(_notifications?.stop());
    final bridge = _bridge;
    if (bridge != null) bridge.stop();
    super.dispose();
  }
}
