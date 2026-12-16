/// The desktop Tailscale setup flow (ADR-0014, ticket #657): the
/// lifecycle-piloting model, implemented. The app pilots the Tailscale
/// lifecycle **on user request** — it drives, but does not own the process:
///
/// - **First launch (desktop)**: when the bridge's report says the tailscale
///   binary is not installed, the install prompt asks whether the user wants
///   to install it. Skipping leaves the app fully usable in local mode, and
///   the prompt never nags again until the flow is re-triggered from
///   Settings (#656's control calls the same [TailscaleSetupFlow]).
/// - **Accepted**: the installation runs through the injectable process seam
///   (the same `CliSpawner`/`CliRun` shape #654/#655 drive), requesting root
///   elevation on demand when the installer needs it — #655's
///   [RootElevator] seam, explicit consent, never silent.
/// - **Browser login**: `tailscale up` opens the SSO login in the user's
///   browser; the app drives it and the user signs in — nothing
///   account-shaped is stored by the app.
/// - **Configuration**: once connected, the app completes the rest without
///   further user action — #655's serve controller through the bridge's
///   `POST /api/tunnel/serve` endpoint (reuse, not a second implementation)
///   — then reports the finished state: "remote access is live at
///   https://… — open this on your phone".
/// - **Already installed**: the flow detects the existing installation (and
///   its login state) and skips the installer; if already connected and
///   served, it reports the finished state.
///
/// No Cloudflare dashboard step and no cloudflared-driving step exists in
/// this flow: the ADR-0003 vocabulary (tunnel name, hostname, pasted
/// credentials, the dashboard deep links) is gone with the cloudflared path
/// (the cleanup ticket #659 removed it).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/tunnel/cli_run_contract.dart';
import '../../bridge/tunnel/operator_denial_contract.dart';
import '../../bridge/tunnel/root_elevation_contract.dart';
import '../../bridge/tunnel/tunnel_cli_contract.dart';
import '../../core/net/browser_opener.dart';
import '../model/tunnel_report.dart';
import '../tunnel_providers.dart';
import '../tunnel_repository.dart';

/// How one [TailscaleSetupFlow.run] pass settled.
enum TailscaleSetupResult {
  /// The tailnet is configured (or was already): the flow's [FlowOutcome.report]
  /// carries the finished state — the tailnet HTTPS URL when the serve edge
  /// is active ("remote access is live at https://… — open this on your
  /// phone").
  completed,

  /// The user skipped (the prompt's "Later", or the dialog's dismissal):
  /// local mode stays fully usable and the prompt never nags again until
  /// the flow is re-triggered from Settings.
  skipped,

  /// The flow failed: [FlowOutcome.message] explains what went wrong, shown
  /// as-is with a Retry from the same prompt.
  failed,
}

/// The outcome of one [TailscaleSetupFlow.run] pass: the [result], the
/// finished state's [report] (when [TailscaleSetupResult.completed]), and
/// the failure's [message] (when [TailscaleSetupResult.failed]).
class FlowOutcome {
  const FlowOutcome._(this.result, this.report, this.message);

  /// How the pass settled.
  final TailscaleSetupResult result;

  /// The finished state's report, present exactly when [result] is
  /// [TailscaleSetupResult.completed].
  final TunnelReport? report;

  /// The failure explanation, present exactly when [result] is
  /// [TailscaleSetupResult.failed].
  final String? message;

  /// The completed outcome carrying [report].
  factory FlowOutcome.completed(TunnelReport report) =>
      FlowOutcome._(TailscaleSetupResult.completed, report, null);

  /// The skipped outcome.
  const FlowOutcome.skipped()
    : result = TailscaleSetupResult.skipped,
      report = null,
      message = null;

  /// The failed outcome carrying [message].
  const FlowOutcome.failed(this.message)
    : result = TailscaleSetupResult.failed,
      report = null;
}

/// The flow's host-process seams (ADR-0014, #657): the installation and the
/// browser login run as host children through the injectable spawner (the
/// `CliSpawner` shape #654/#655 drive), the on-demand root elevation rides
/// #655's [RootElevator], and the state detection plus the serve
/// configuration ride the bridge's tunnel endpoints. A test injects fakes
/// for every seam; the production defaults drive the real host and the
/// bridge.
///
/// The seams are the three contracts the acceptance criteria name —
/// "installation through the injectable process seam", "root elevation on
/// demand", "the app-driven login flow" — so the flow (the user-visible
/// choreography) is exactly what the widget tests pin, and every host
/// detail stays behind one of them.
class TailscaleSetupSeams {
  const TailscaleSetupSeams({
    this.spawner = hostCliSpawn,
    this.elevator,
    this.browserOpener,
    this.timeout = const Duration(minutes: 5),
  });

  /// Spawns the host CLI child (tests inject a fake — the same seam the
  /// detection, the serve controller, and the elevation fulfillment drive).
  final CliSpawner spawner;

  /// The on-demand root-elevation seam (#655's [RootElevator]): `null`
  /// skips the elevation offer — the installer falls back to its own
  /// consent path (the package manager prompts on its own). The production
  /// wiring passes the same instance the bridge's serve controller drives:
  /// the explicit-consent request, never a silent privilege escalation.
  final RootElevator? elevator;

  /// The app-process browser opener (issue #686): `null` falls back to
  /// [defaultBrowserOpener] — the login flow opens the `tailscale up` URL
  /// through it when the CLI's own `xdg-open` cannot reach the desktop (the
  /// bridge child has no desktop-session context). Tests inject a fake that
  /// records the opened URL.
  final BrowserOpener? browserOpener;

  /// How long one driven CLI invocation may run: generous, because the
  /// login waits for the user's browser consent (the cloudflared login's
  /// five minutes was the same reasoning, issue #37).
  final Duration timeout;
}

/// The desktop Tailscale setup flow (ADR-0014, #657), as **one
/// re-triggerable code path**: the first-launch prompt and Settings'
/// control (#656) both run this — the same choreography, no second
/// implementation.
///
/// The flow is a plain class over the seams ([TailscaleSetupSeams]) and the
/// bridge's tunnel repository (the report — the lifecycle state and the
/// serve state): the presentation ([TailscaleSetupDialog]) owns the
/// user-visible steps and drives it; the tests drive it through the dialog
/// with faked seams, exactly as the first-run/mode-choice prior art drives
/// its screens.
class TailscaleSetupFlow {
  TailscaleSetupFlow({
    required this.seams,
    required this.repository,
    this.loginTimeout,
    this.currentUser,
  });

  /// The host-process seams (spawner, elevation, timeout).
  final TailscaleSetupSeams seams;

  /// The bridge's tunnel repository: the lifecycle report (the state
  /// detection, #654) and the serve configuration endpoint (#655's
  /// controller behind it).
  final TunnelRepository repository;

  /// The login's own timeout override (the seam's [TailscaleSetupSeams.timeout]
  /// is the default); `null` uses the seam's.
  final Duration? loginTimeout;

  /// The current user's name resolver (#683, the one-time fix's
  /// `--operator=` value): `null` falls back to the environment probe
  /// (`$USER`, then `LOGNAME`, then `USERNAME`). Tests inject a fixed name
  /// (the environment is not theirs to pin).
  final String? Function()? currentUser;

  /// Runs one pass of the flow.
  ///
  /// The choreography (the ADR's lifecycle-piloting model):
  /// 1. Read the current state. **Already connected and served** → the
  ///    finished state, reported (the already-installed shortcut's
  ///    endpoint — no reinstall, no re-login, no re-serve).
  /// 2. **Not installed** → the installation through the process seam, with
  ///    the on-demand elevation request when the installer needs root.
  /// 3. **Not connected** (installed) → the browser SSO login
  ///    (`tailscale up` — the CLI opens the browser and waits).
  /// 4. **Connected but not served** → the serve configuration through the
  ///    bridge's endpoint (#655's controller, reuse — its own denial
  ///    guidance surfaces on the fresh report).
  /// 5. The fresh report — the finished state.
  ///
  /// A skipped pass never happens inside [run] (the caller decides to skip
  /// before invoking it — [skip] is the caller's shortcut); a failure is
  /// the [FlowOutcome.failed] with the explanation, never a throw.
  Future<FlowOutcome> run() async {
    // 1. The current state: the finished-state shortcut first.
    final TunnelReport current;
    try {
      current = await repository.report();
    } on TunnelRepositoryError {
      return const FlowOutcome.failed(
        'Cannot reach the bridge — start the server first, then run the '
        'Tailscale setup again.',
      );
    }
    if (_isFinished(current)) return FlowOutcome.completed(current);

    // 2. The installation half: not installed → install through the
    // process seam, elevation on demand when it needs root.
    if (current.status == TunnelStatus.notInstalled) {
      final installed = await _install();
      if (!installed) {
        return const FlowOutcome.failed(
          'The Tailscale installation did not complete. Install Tailscale '
          'from tailscale.com/download (or your distribution\'s package '
          'manager), then run the setup again.',
        );
      }
    }

    // 3. The login half: not connected → the browser SSO login.
    final TunnelReport afterInstall;
    try {
      afterInstall = await repository.report();
    } on TunnelRepositoryError {
      return const FlowOutcome.failed(
        'Cannot reach the bridge — start the server first, then run the '
        'Tailscale setup again.',
      );
    }
    if (afterInstall.status == TunnelStatus.runningNotConnected ||
        afterInstall.status == TunnelStatus.installedNotRunning) {
      final loggedIn = await _login();
      if (!loggedIn) {
        // The guidance names the one-time operator fix (#683, the guidance
        // and its remedy read from the operator-denial contract, #704): the
        // denial path (the fix denied or failed) lands here, and the same
        // guidance answers the browser sign-in's own failure — mirroring
        // the serve controller's denial guidance (#655).
        return FlowOutcome.failed(
          'The Tailscale sign-in did not complete. Finish it in the browser '
          '(or run `tailscale up` in a terminal), then run the setup again. '
          'If the tailscale CLI denies access, run the one-time fix: '
          '$kOperatorFixCommand',
        );
      }
    }

    // 4. The configuration half: connected but not served → the serve
    // configuration through the bridge's endpoint (#655's controller). A
    // failed configure is not a flow failure: the controller's denial
    // guidance (the operator one-time fix) rides the fresh report, which
    // the finished state answers.
    final TunnelReport connected;
    try {
      connected = await repository.report();
    } on TunnelRepositoryError {
      return const FlowOutcome.failed(
        'Cannot reach the bridge — start the server first, then run the '
        'Tailscale setup again.',
      );
    }
    if (connected.status == TunnelStatus.connected &&
        connected.serve != TunnelServeState.active) {
      try {
        await repository.configureServe();
      } on TunnelRepositoryError {
        // The bridge's serve endpoint failed (its own denial memory answers
        // the next report with the guidance): the flow answers the state it
        // finds, never a raw error.
      }
    }

    // 5. The finished state: the fresh report.
    try {
      return FlowOutcome.completed(await repository.report());
    } on TunnelRepositoryError {
      return const FlowOutcome.failed(
        'Cannot reach the bridge — start the server first, then run the '
        'Tailscale setup again.',
      );
    }
  }

  /// The installation half on its own (the accepted prompt's action): the
  /// auto-install through the process seam, with the on-demand elevation
  /// request when the installer needs root (#655's seam — explicit consent,
  /// never silent). Answers whether the installation completed — **based on
  /// the post-install detection** (the binary now resolves), not the install
  /// command's exit code (#681).
  Future<bool> install() => _install();

  /// The auto-install argv (#681): Tailscale's official cross-distro install
  /// script — `sh -c 'curl -fsSL https://tailscale.com/install.sh | sh'`. The
  /// script detects the distribution and package manager from `/etc/os-release`,
  /// adds Tailscale's repo where the distribution does not ship it (Ubuntu,
  /// Debian, openSUSE — only Arch and Fedora do), installs `tailscale`, and
  /// enables/starts `tailscaled`. When run as root (under `pkexec`) it skips
  /// `sudo` entirely — no tty wait.
  ///
  /// This replaces the old `['tailscale', 'install']`, which could never work
  /// on Linux: the `tailscale` binary does not exist when Tailscale is not
  /// installed (the spawn fails), and `install` is not a Linux `tailscale`
  /// subcommand at all (it exists only as a sub-subcommand of `configure
  /// mac-vpn`/`sysext` on macOS).
  static const List<String> _installArgv = [
    'sh',
    '-c',
    'curl -fsSL https://tailscale.com/install.sh | sh',
  ];

  /// How long the install action may run (#681): Tailscale's official script
  /// adds the distribution's repo and downloads the package, which can exceed
  /// the elevator's two-minute default on a slow link. The other actions (the
  /// login, the serve configuration) keep their own timeouts.
  static const Duration _installTimeout = Duration(minutes: 10);

  Future<bool> _install() async {
    final elevator = seams.elevator;
    if (elevator != null) {
      // The installer may need root: the on-demand elevation request names
      // the action and the command; the fulfilled seam obtains the
      // explicit consent (the platform dialog) and runs it under it — the
      // app never holds root silently (ADR-0014). A denied or unavailable
      // consent falls back to the plain install (the script's own sudo path —
      // the package manager prompts on its own).
      //
      // The install carries a longer timeout (#681): the official script adds
      // the distribution's repo and downloads the package, which can exceed
      // the elevator's two-minute default on a slow link.
      final result = await elevator.request(
        RootElevationRequest(
          reason: 'install Tailscale (the tailscale system service)',
          argv: _installArgv,
          timeout: _installTimeout,
        ),
      );
      if (result.outcome == RootElevationOutcome.granted) {
        // The consent was given and the script ran; whether the installation
        // succeeded is answered by the post-install detection below, not by
        // the script's exit code (the script may exit 0 while the binary does
        // not resolve, or vice versa — the detection is the truth).
        return await _verifyInstalled();
      }
    }
    // The plain install through the process seam (the seam's spawner — the
    // same `CliSpawner` shape the detection, the serve controller, and the
    // elevation fulfillment drive). The official script runs under the
    // process seam's own timeout. Its exit code is **not** the success
    // signal (#681): the script may exit non-zero while the binary did
    // install (e.g. a `systemctl enable` warning in a container without
    // systemd), or exit 0 while the binary does not resolve (a failed repo
    // add) — so the post-install detection below answers, not the exit code.
    await _runCli(_installArgv);
    return await _verifyInstalled();
  }

  /// The post-install verification (#681): whether the `tailscale` binary now
  /// resolves on this host. Probes `tailscale version` through the spawner
  /// seam — exit 0 means the binary exists and runs; a spawn failure (the
  /// binary is not on the PATH) or a non-zero exit means it does not. This is
  /// the install's success signal, independent of the install command's exit
  /// code: the script may exit 0 while the binary does not resolve (a failed
  /// repo add), or exit non-zero while the binary did install (a daemon
  /// warning).
  Future<bool> _verifyInstalled() async {
    final run = await _runCli(const ['tailscale', 'version']);
    return run != null && run.success;
  }

  /// The operator-gate denial shape of `tailscale up` (#683, measured on
  /// Tailscale 1.106.6): "Access denied: checkprefs access denied / Use
  /// `sudo tailscale up`. / To not require root, use `sudo tailscale set
  /// --operator=$USER` once." The test is the operator-denial contract's
  /// (#704) — the same fact the serve's denial reads, so a CLI rewording
  /// cannot drift the two consumers apart.
  static bool _isLoginDenied(CliRun run) => isOperatorDeniedRun(run);

  /// The login half (#683): `tailscale up` **direct** first (the CLI opens
  /// the browser on the SSO consent page and waits for the sign-in; the node
  /// is connected when it exits 0 — nothing account-shaped is stored). A
  /// direct success changes nothing — no elevation is ever offered when the
  /// host does not gate the login.
  ///
  /// The login URL is captured from the run's output and opened through the
  /// app's [BrowserOpener] seam (#686): the bridge child's own `xdg-open`
  /// fails silently (no desktop-session context), so the app — which has the
  /// desktop context — opens the URL instead. See [_runLoginCli].
  ///
  /// On the operator-gate denial (the fresh-install "Access denied:
  /// checkprefs access denied" shape) the one-time operator fix is offered:
  /// the on-demand elevation ([RootElevator] — explicit consent, never a
  /// silent privilege escalation) runs the fix argv ([operatorFixArgv] —
  /// the contract's one remedy, `tailscale set --operator=<user>`) under
  /// pkexec (`tailscale set` requires root), and the login is then retried
  /// **without root** — the operator role lets the user's own
  /// `tailscale up` work (ADR-0014: elevation at the action that needs it,
  /// behind explicit consent). When the fix is denied (the polkit dialog was
  /// dismissed) or fails, or the retry still fails, the answer is the
  /// failure — the caller's guidance names the one-time fix.
  Future<bool> _login() async {
    final run = await _runLoginCli();
    if (run != null && run.success) return true;
    if (run == null || !_isLoginDenied(run)) return false;

    // The operator gate denied the login: offer the one-time fix. The
    // username is resolved from the environment before the argv is built
    // (the argv is free-form — never a literal `$USER`: the fix must name
    // the actual user).
    final user = _currentUser();
    if (user == null) return false;
    final fix = await seams.elevator?.request(
      RootElevationRequest(
        reason: kOperatorFixReason,
        argv: operatorFixArgv(user),
      ),
    );
    if (fix?.outcome != RootElevationOutcome.granted) return false;
    if (fix!.run != null && !fix.run!.success) return false;

    // The fix ran under the granted consent: retry the login **without
    // root** — the operator role now lets the user's own `tailscale up`
    // work.
    final retry = await _runLoginCli();
    return retry != null && retry.success;
  }

  /// The login URL shape (#686, measured on Tailscale 1.106.6): the first
  /// `https://` URL on the run's output — `Log in at:
  /// https://login.tailscale.com/a/…`, or "To authenticate, visit:" / "To
  /// authorize, use this link:" followed by the URL on its own line. The
  /// trailing `\S+` stops at the next whitespace (the URL always ends at a
  /// line break or a space).
  static final RegExp _loginUrlPattern = RegExp(r'https://\S+');

  /// The `tailscale up` run of the login leg, with the browser-open seam
  /// (#686): `tailscale up` **blocks until the user signs in**, so the
  /// login URL must be captured **mid-run** — both output streams are read
  /// streaming, and the first `https://` URL is opened through the app's
  /// [BrowserOpener] seam the moment it appears on either (the CLI's own
  /// `xdg-open` fails silently in the bridge child's context — no
  /// desktop-session context; the app's opener runs in the Flutter process,
  /// which has it). The URL's stream is **measured, not assumed** (1.106.6):
  /// the interactive login writes it to **stderr** ("To authenticate, visit:
  /// …" — stdout stays empty), so both must be scanned; one `opened` guard
  /// keeps the open to a single URL whichever stream carries it. A run that
  /// prints no URL (an already-signed-in host exits straight away) simply
  /// never opens; a throwing opener is swallowed (the CLI's own attempt may
  /// have worked, or the user can open the URL by hand — the failure
  /// guidance names it). The exit code still awaits under the login
  /// timeout, so an unsigned-in run fails exactly as before.
  ///
  /// The child is **not killed on timeout** (#700): `tailscale up` blocks
  /// until the user signs in through the browser — killing the child on
  /// timeout would cancel the sign-in mid-flight. A hung login child
  /// survives until the user completes the browser consent (or closes the
  /// window, which exits the CLI non-zero).
  Future<CliRun?> _runLoginCli() async {
    try {
      final stdoutBuffer = StringBuffer();
      final stderrBuffer = StringBuffer();
      var opened = false;
      void scanForLoginUrl(StringBuffer buffer) {
        if (opened) return;
        final match = _loginUrlPattern.firstMatch(buffer.toString());
        if (match == null) return;
        opened = true;
        _openLoginUrlQuietly(
          seams.browserOpener ?? defaultBrowserOpener(),
          Uri.parse(match.group(0)!),
        );
      }

      // The run-to-completion module (#699/#700) with streaming capture
      // (runStreaming): the callbacks observe the output as it arrives, and
      // the first `https://` URL opens through the app's opener the moment
      // it appears. The child is not killed on timeout (killOnTimeout:
      // false) — the login path waits for the user's browser consent.
      final runner = CliRunRunner(
        spawner: seams.spawner,
        timeout: seams.timeout,
        killOnTimeout: false,
      );
      return await runner.runStreaming(
        const ['tailscale', 'up'],
        onStdout: (chunk) {
          stdoutBuffer.write(chunk);
          scanForLoginUrl(stdoutBuffer);
        },
        onStderr: (chunk) {
          stderrBuffer.write(chunk);
          scanForLoginUrl(stderrBuffer);
        },
      );
    } on TimeoutException {
      return null;
    } catch (e) {
      return null;
    }
  }

  /// Opens [url] fire-and-forget through [opener] (#686), swallowing a
  /// failure: the browser opens, the user signs in, `tailscale up` exits 0
  /// — the run's exit code decides the login's fate, never the opener (a
  /// host with no browser can still reach the URL by hand).
  void _openLoginUrlQuietly(BrowserOpener opener, Uri url) {
    unawaited(opener(url).catchError((Object _) {}));
  }

  /// The current user's name (the one-time fix's `--operator=` value,
  /// #683): the injected resolver when one exists, otherwise the
  /// environment probe (`$USER`, then `LOGNAME`, then `USERNAME`). `null`
  /// when none resolves — the caller skips the offer (a literal `$USER`
  /// would set the wrong operator role).
  String? _currentUser() {
    final resolver = currentUser;
    if (resolver != null) return resolver();
    for (final key in const ['USER', 'LOGNAME', 'USERNAME']) {
      final value = Platform.environment[key];
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  /// Runs the CLI through the run-to-completion module (#699/#700),
  /// answering its run — `null` when the spawn failed or it timed out (the
  /// CLI could not run at all). The child is **not killed on timeout**
  /// (killOnTimeout: false): the install flow's timeout is generous (five
  /// minutes), and a hung install script or probe survives rather than being
  /// interrupted mid-run.
  Future<CliRun?> _runCli(List<String> argv) async {
    try {
      final runner = CliRunRunner(
        spawner: seams.spawner,
        timeout: seams.timeout,
        killOnTimeout: false,
      );
      return await runner.run(argv);
    } on TimeoutException {
      return null;
    } catch (e) {
      return null;
    }
  }

  /// Whether the state is the finished one: connected to the tailnet **and**
  /// served (the tailnet HTTPS URL live).
  bool _isFinished(TunnelReport report) =>
      report.status == TunnelStatus.connected &&
      report.serve == TunnelServeState.active;
}

/// The desktop install/login/configure dialog (ADR-0014, #657): the
/// user-visible flow — the first-launch prompt ("Install Tailscale?",
/// install / skip) and the progress it drives into (installing → the
/// browser sign-in → configuring → done, "remote access is live at
/// https://… — open this on your phone").
///
/// The dialog is the flow's presentation, not a second implementation:
/// every step is the [TailscaleSetupFlow] over the injected seams. The
/// first-launch check and the Settings control (#656) both go through
/// [TailscaleSetupController] — the same code path.
class TailscaleSetupDialog extends ConsumerStatefulWidget {
  const TailscaleSetupDialog({
    super.key,
    required this.flow,
    this.prompt = true,
  });

  /// The flow the dialog drives (injected: the first-launch path and the
  /// Settings control build the same flow over their seams).
  final TailscaleSetupFlow flow;

  /// Whether the first-launch prompt shows before the flow runs: `true`
  /// for the first-launch path (the prompt is the point), `false` for the
  /// re-triggered path (the user already asked for it from Settings — the
  /// flow runs straight away, no second prompt).
  final bool prompt;

  /// Shows the dialog; completes with the flow's [FlowOutcome] (`null`
  /// collapsed to the skipped outcome — a dismissal is a skip).
  static Future<FlowOutcome?> show(
    BuildContext context, {
    required TailscaleSetupFlow flow,
    bool prompt = true,
  }) => showDialog<FlowOutcome>(
    context: context,
    barrierDismissible: true,
    builder: (context) => TailscaleSetupDialog(flow: flow, prompt: prompt),
  );

  /// Shows the dialog on a captured [Navigator] (the caller's context is
  /// not held across an async gap — the first-launch check awaits the
  /// report before showing the prompt).
  static Future<FlowOutcome?> showOn(
    NavigatorState navigator, {
    required TailscaleSetupFlow flow,
    bool prompt = true,
  }) => showDialog<FlowOutcome>(
    context: navigator.context,
    barrierDismissible: true,
    builder: (context) => TailscaleSetupDialog(flow: flow, prompt: prompt),
  );

  @override
  ConsumerState<TailscaleSetupDialog> createState() =>
      _TailscaleSetupDialogState();
}

class _TailscaleSetupDialogState extends ConsumerState<TailscaleSetupDialog> {
  /// The user accepted the prompt (or the re-triggered path is running):
  /// `null` until the answer on the prompt shape.
  bool _accepted = false;

  /// True while a flow pass is running.
  bool _busy = false;

  /// The finished pass's outcome (`null` until one lands).
  FlowOutcome? _outcome;

  /// The last failure message, shown as-is (the Retry re-runs the flow).
  String? _error;

  @override
  void initState() {
    super.initState();
    // The re-triggered path (Settings' control): the user already asked —
    // no prompt, straight into the flow.
    if (!widget.prompt) {
      _accepted = true;
      _run();
    }
  }

  /// The user accepted the prompt: run the flow.
  void _accept() {
    setState(() => _accepted = true);
    _run();
  }

  /// The user skipped (or dismissed): the app stays fully usable in local
  /// mode and the prompt never nags again until re-triggered from Settings.
  void _skip() => Navigator.of(context).pop(const FlowOutcome.skipped());

  Future<void> _run() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final outcome = await widget.flow.run();
      if (!mounted) return;
      if (outcome.result == TailscaleSetupResult.completed) {
        setState(() {
          _outcome = outcome;
          _busy = false;
        });
      } else if (outcome.result == TailscaleSetupResult.failed) {
        setState(() {
          _busy = false;
          _error = outcome.message;
        });
      } else {
        Navigator.of(context).pop(outcome);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'The Tailscale setup could not complete.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final outcome = _outcome;
    if (outcome != null) {
      // The finished state (AC: "remote access is live at https://… — open
      // this on your phone").
      final url = outcome.report?.serveUrl;
      return Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Remote access is live',
                  key: const ValueKey('tailscale-setup-done-title'),
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                if (url != null) ...[
                  const Text('Open this on your phone:'),
                  const SizedBox(height: 4),
                  SelectableText(
                    url,
                    key: const ValueKey('tailscale-setup-url'),
                  ),
                ] else ...[
                  const Text(
                    'The tailnet is configured; open the bridge from your '
                    'phone through its tailnet URL.',
                  ),
                ],
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    key: const ValueKey('tailscale-setup-close'),
                    onPressed: () => Navigator.of(context).pop(outcome),
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (!_accepted) {
      // The first-launch prompt (AC: install / skip; skipping leaves the
      // app fully usable and does not re-prompt).
      return Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Install Tailscale?',
                  key: const ValueKey('tailscale-prompt-title'),
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Tailscale was not detected on this machine. Remote access '
                  'runs on your private tailnet: the app can install it, '
                  'open the sign-in in your browser, and configure the rest '
                  'automatically. You can also skip — the app stays fully '
                  'usable in local mode, and you can set this up later from '
                  'Settings.',
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      key: const ValueKey('tailscale-prompt-skip'),
                      onPressed: _busy ? null : _skip,
                      child: const Text('Later'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('tailscale-prompt-install'),
                      onPressed: _busy ? null : _accept,
                      child: _busy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Install'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    // The progress shape: the flow is running (installing / the browser
    // sign-in / configuring), or failed (the Retry re-runs the flow from
    // the same prompt).
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Setting up Tailscale',
                key: const ValueKey('tailscale-progress-title'),
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              if (_busy) ...[
                const Text(
                  'Installing, then the sign-in opens in your browser — '
                  'sign in there and the app configures the rest.',
                ),
                const SizedBox(height: 16),
                const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ] else ...[
                Text(
                  _error ?? 'The setup did not settle.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      key: const ValueKey('tailscale-progress-cancel'),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('tailscale-progress-retry'),
                      onPressed: _run,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The kept-alive home of the desktop Tailscale setup flow's entry points
/// (ADR-0014, #657): the first-launch check and the Settings control (#656)
/// both go through here — **the same code path, not a second
/// implementation** (the AC).
///
/// The controller holds the flow's construction (the seams over the bridge's
/// tunnel repository) and the two entry points:
///
/// - [firstLaunchPrompt]: the desktop first-launch check — shows the prompt
///   only when the report says the tailscale binary is **not installed**
///   (so it never nags users who already have it), and only until the user
///   answers (skipping never re-prompts within the launch; the decision is
///   recorded here for the app's life).
/// - [rerunFromSettings]: the re-triggered path (#656's control) — the same
///   flow, straight into the run (no prompt; the user already asked).
///
/// The seams are injected (the test override maps one-to-one, the
/// constructor-injection-fake pattern): [configure] builds the production
/// seams over a repository; a test overrides the whole controller with a
/// fake that counts its calls.
class TailscaleSetupController extends Notifier<TailscaleSetupState> {
  TailscaleSetupSeams? _seams;

  @override
  TailscaleSetupState build() => const TailscaleSetupState();

  /// Configures the controller's host-process seams (issue #681's on-demand
  /// elevation rides here). The bridge's tunnel repository is **not** held:
  /// the first-launch check and the re-triggered path both read it through
  /// the app-level [tunnelProvider] (issue #708 — the root's single re-entry
  /// seed feeds both paths, no second repository the controller could hold
  /// stale).
  void configure({required TailscaleSetupSeams seams}) {
    _seams = seams;
  }

  /// The desktop first-launch check (ADR-0014, #657): when the report says
  /// Tailscale is not installed and the user has not answered yet, shows
  /// the install prompt ([TailscaleSetupDialog] with [TailscaleSetupDialog.prompt]
  /// true) and returns its outcome; otherwise answers the current state
  /// without prompting (already installed — the flow goes straight to
  /// configuration when invoked — or already answered this launch).
  Future<FlowOutcome?> firstLaunchPrompt(BuildContext context) async {
    // The repository is read through the app-level [tunnelProvider] (issue
    // #708): the one the root's re-entry seeded (a `null` binding keeps the
    // controller inert — the first-launch check answers "no prompt").
    final repository = ref.read(tunnelProvider);
    if (repository == null) return null;
    if (state.answered) return null;
    // The navigator is captured BEFORE the report's await, so the dialog
    // shows on it after the gap without a context use across it.
    final navigator = Navigator.of(context);
    final TunnelReport report;
    try {
      report = await repository.report();
    } on TunnelRepositoryError {
      // The bridge is unreachable at first launch: no prompt (the
      // first-launch check never blocks the app), and the question stays
      // unanswered for a later trigger.
      return null;
    }
    if (report.status != TunnelStatus.notInstalled) return null;
    final outcome = await TailscaleSetupDialog.showOn(
      navigator,
      flow: _buildFlow(repository),
    );
    // Any answer (install, skip, or dismissal) ends the first-launch
    // prompt for this launch: the prompt never nags again (AC).
    state = state.copyWith(answered: true);
    return outcome;
  }

  /// The re-triggered path (#656's control): the same flow, straight into
  /// the run — no prompt, no first-launch gate (the user asked for it).
  ///
  /// The repository is read through the app-level [tunnelProvider] (issue
  /// #708) — the same repository the Settings tab reads; a `null` binding
  /// (no bridge) answers `null` without a flow.
  Future<FlowOutcome?> rerunFromSettings(BuildContext context) {
    final repository = ref.read(tunnelProvider);
    if (repository == null) return Future.value(null);
    return TailscaleSetupDialog.show(
      context,
      flow: _buildFlow(repository),
      prompt: false,
    );
  }

  TailscaleSetupFlow _buildFlow(TunnelRepository repository) =>
      TailscaleSetupFlow(
        seams: _seams ?? const TailscaleSetupSeams(),
        repository: repository,
      );
}

/// The controller's state: whether the first-launch prompt has been
/// answered this launch (the skip's "never nags again" memory — per
/// launch, by design: a later launch re-checks the report, which is the
/// "not detected" condition the AC names).
class TailscaleSetupState {
  const TailscaleSetupState({this.answered = false});

  /// Whether the first-launch prompt was answered (accepted or skipped)
  /// this launch.
  final bool answered;

  TailscaleSetupState copyWith({bool? answered}) =>
      TailscaleSetupState(answered: answered ?? this.answered);
}

/// The app-level, kept-alive home of the desktop Tailscale setup controller
/// (ADR-0014, #657): the first-launch prompt and Settings' control (#656)
/// both read it through this provider. A test's constructor-injection fake
/// maps one-to-one onto an override of the notifier:
/// `tailscaleSetupControllerProvider.overrideWith(() => fake)`.
final tailscaleSetupControllerProvider =
    NotifierProvider<TailscaleSetupController, TailscaleSetupState>(
      TailscaleSetupController.new,
    );
