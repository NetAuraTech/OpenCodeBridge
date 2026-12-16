/// The on-demand root-elevation contract (ADR-0014, ticket #655): the
/// "ask for root, with explicit consent" mechanism the tailscale-serve
/// configuration (#655) and the install flow (#657) drive. A
/// `*_contract.dart` file — the two-halves guard's shared-contract rule: the
/// domain's fulfillment (the Linux `pkexec` mechanism, `root_elevation.dart`)
/// and the client-half install flow (#657's `tailscale_setup.dart`) both
/// import this file, the contract only.
///
/// The model (ADR-0014, *On-demand root elevation*): serve configuration
/// changes and daemon control need root on Linux (`tailscaled` is a root
/// system service; the probe measured the "Access denied: serve config
/// denied" path). The app **never holds root silently and never requires it
/// up front** — elevation happens at the action that needs it, behind an
/// explicit user consent. This contract is that mechanism's type: the action
/// that needs root names what it is for and the command to run elevated; the
/// fulfilled seam obtains the consent and runs it.
///
/// The platform mechanism is injectable: the default fulfillment is
/// [PkexecRootElevator] (Linux — `pkexec`'s polkit dialog **is** the
/// explicit consent: the user authenticates, the app never sees or holds
/// the root credential, and a `sudo` is never run silently). macOS/Windows
/// fulfill it with their own platform mechanism where one is needed; the
/// seam stays platform-abstract — consumers depend on the [RootElevator]
/// contract, never on a platform binary.
library;

import 'tunnel_cli_contract.dart';

/// Why root is needed and what to run elevated: one elevation request, the
/// unit the fulfilled seam acts on.
class RootElevationRequest {
  const RootElevationRequest({
    required this.reason,
    required this.argv,
    this.timeout,
  });

  /// The human-readable reason the action needs root (shown to the user, or
  /// carried to the platform mechanism's dialog): e.g.
  /// `configure tailscale serve for the bridge (port 48201)`.
  final String reason;

  /// The command to run elevated, **without** the elevation wrapper (the
  /// fulfillment prepends its own: `pkexec` on Linux). E.g.
  /// `['tailscale', 'serve', '--bg', '--https=443', '--yes', '48201']`.
  final List<String> argv;

  /// How long **this** elevated action may run, or `null` to let the
  /// fulfillment use its own default. The install action (#681) sets a longer
  /// one: Tailscale's official install script adds the distribution's repo and
  /// downloads the package, which can exceed the fulfillment's two-minute
  /// default on a slow link. The other actions (serve configuration, daemon
  /// control) leave it `null` and keep the default.
  final Duration? timeout;
}

/// How an elevation request settled.
enum RootElevationOutcome {
  /// The user gave explicit consent and the command ran under it — [run]
  /// carries the command's own exit code and output (the consent was given;
  /// the command may still have failed on its own merits).
  granted,

  /// The user withheld the consent (the platform dialog was dismissed or the
  /// authentication failed).
  denied,

  /// The platform mechanism is not available on this host (no `pkexec` on a
  /// non-Linux host, the elevation helper missing): the action falls back to
  /// its guidance path.
  unavailable,
}

/// The result of one elevation request: the [outcome], plus the elevated
/// command's [run] when consent was granted (the caller parses the run's own
/// outcome — the elevation only mediates the consent, it does not interpret
/// the command).
class RootElevationResult {
  const RootElevationResult({required this.outcome, this.run});

  /// How the request settled.
  final RootElevationOutcome outcome;

  /// The elevated command's run — present exactly when [outcome] is
  /// [RootElevationOutcome.granted].
  final CliRun? run;
}

/// The root-elevation contract: request root for [request] with explicit
/// consent. The domain depends on this interface; the composition root
/// fulfils it with the platform mechanism ([PkexecRootElevator] on Linux,
/// the platform mechanism on macOS/Windows), and the tests inject a fake.
///
/// An interface (not a function typedef) so a class fulfills it with
/// [RootElevator.request] — the install flow (#657) receives the same
/// instance the serve controller drives.
abstract interface class RootElevator {
  /// Requests root for [request] with explicit consent: the fulfilled
  /// mechanism obtains the user's consent (the platform dialog) and runs
  /// [RootElevationRequest.argv] elevated under it.
  Future<RootElevationResult> request(RootElevationRequest request);
}
