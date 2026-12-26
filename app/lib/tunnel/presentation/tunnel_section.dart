/// The Settings tab's tunnel section (issue #22, reshaped for the Tailscale
/// pivot — ADR-0014, issue #656), now the tunnel domain's presentation
/// (issue #709, spec #698): the bridge's Tailscale report (the lifecycle
/// state — ADR-0014 / #654 — plus the `tailscale serve` state and the
/// remote-access URL — ADR-0014 / #655), the daemon lifecycle controls
/// (start/stop the tailscale daemon, **never the bridge**), and the
/// re-configure control that re-runs the whole install/configure flow
/// (#657 binds it to the Tailscale flow). The status is fetched when the tab
/// is built and after every action (the bridge has no tunnel events, so this
/// does not poll).
///
/// The section owns every seam it touches — all inside this domain: the
/// bridge's tunnel repository through the app-level kept-alive
/// [tunnelProvider] (ADR-0011), and the root's re-configure hook through
/// [appActionsProvider]. A change to the tunnel concern stays inside one
/// domain (the demo this ticket exists for): the settings tab renders the
/// section, and nothing about its behavior lives in the settings domain.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app/app_providers.dart' hide AppMode;
import '../model/tunnel_report.dart';
import '../tunnel_providers.dart';
import '../tunnel_repository.dart';
import 'tailscale_setup.dart';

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
class TunnelSection extends ConsumerStatefulWidget {
  const TunnelSection({super.key});

  @override
  ConsumerState<TunnelSection> createState() => _TunnelSectionState();
}

class _TunnelSectionState extends ConsumerState<TunnelSection> {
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
    } else if (mounted) {
      // A non-completed flow may still have changed the tailnet state:
      // re-fetch the report (#777 — refresh after lifecycle actions, never
      // polling).
      await _load();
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
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This host does not run a tunnel.'),
            if (report.bridgeVersion != null) ...[
              const SizedBox(height: 4),
              Text(
                'Bridge version: ${report.bridgeVersion}',
                key: const ValueKey('tunnel-bridge-version'),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            ],
          ],
        ),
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
          // Diagnostics (#776): every lifecycle state shows the same
          // diagnostic fields — MagicDNS name and tailnet IP (when the node
          // is connected, `—` otherwise), the serve state, and the serving
          // bridge version (when the bridge reported one).
          const SizedBox(height: 4),
          Text(
            'MagicDNS: ${report.magicDnsName ?? '—'}',
            key: const ValueKey('tunnel-magic-dns'),
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          Text(
            'Tailnet IP: ${report.tailnetIp ?? '—'}',
            key: const ValueKey('tunnel-tailnet-ip'),
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          Text(
            'Serve: ${report.serve.toWire()}',
            key: const ValueKey('tunnel-serve-state'),
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          if (report.bridgeVersion != null)
            Text(
              'Bridge version: ${report.bridgeVersion}',
              key: const ValueKey('tunnel-bridge-version'),
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
          // Diagnostics (#777): the bounded, sanitized guidance for a
          // failing probe (a fixed sentence per category — never raw CLI
          // output), when the report carries one.
          if (report.diagnosticGuidance != null) ...[
            const SizedBox(height: 4),
            Text(
              report.diagnosticGuidance!,
              key: const ValueKey('tunnel-diagnostic-guidance'),
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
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
          // Explicit refresh (#777): "Check now" is available in every
          // lifecycle state (connected included); the daemon control follows
          // the state (start when down, stop when up). No polling: the
          // report re-fetches only on this tap or after a lifecycle action.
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
              if (!connected)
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
              if (connected)
                OutlinedButton(
                  key: const ValueKey('tunnel-daemon-stop'),
                  onPressed: _checking || _daemonBusy
                      ? null
                      : () => _daemon(false),
                  child: _daemonBusy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Stop Tailscale'),
                ),
            ],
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
