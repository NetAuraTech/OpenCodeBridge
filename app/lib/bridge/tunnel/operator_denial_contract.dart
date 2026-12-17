/// The operator-denial fact of the tunnel domain (ADR-0014, ticket #704):
/// the one owner of the Linux operator-gating denial test and of the
/// operator-fix remedy it triggers. A `*_contract.dart` file — the
/// two-halves guard's shared-contract rule: the bridge reader (the serve
/// controller, `tailscale_serve.dart`) and the client reader (the install
/// flow's login leg, `tailscale_setup.dart`) both import this file, the
/// contract only, so the denial test and its remedy cannot drift per
/// consumer.
///
/// The fact (ADR-0014, *On-demand root elevation*; the probe's measured
/// denial shapes — `docs/research/tailscale-serve-probe.md` §1.1 for the
/// serve gate, #683 for the login gate): the tailscale CLI gates the
/// actions that need the daemon's root service behind the **operator
/// role**. On a gated host the CLI answers "Access denied: serve config
/// denied" (serve) or "Access denied: checkprefs access denied" (login),
/// each plus the hint naming the one-time fix (`sudo tailscale set
/// --operator=$USER`). One test answers "is this the denial?" for both
/// shapes; the remedy is the same command, from one constant.
library;

import 'tunnel_cli_contract.dart';

/// The one-time operator fix's command, as the user runs it (ADR-0014,
/// #655/#683/#704): `sudo tailscale set --operator=$USER` — the exact
/// shell form the CLI's denial hint names and the guidance carries.
const String kOperatorFixCommand = r'sudo tailscale set --operator=$USER';

/// The serve-denial guidance (ADR-0014, #655): the one-time
/// operator-elevation fix — the command the user runs once after the Linux
/// serve-config denial, after which their own `tailscale serve …` works
/// without sudo. Shown verbatim as the guidance of a `TunnelServeState.denied`
/// report; it ends with [kOperatorFixCommand], the one remedy fact.
const String kServeOperatorGuidance =
    'Linux gates the tailscale serve config behind the operator role. Run '
    'the one-time fix, then configure serve again: $kOperatorFixCommand';

/// Whether [run] is the Linux operator-gating denial. The one test both
/// halves read (#704): the union of the two measured shapes — the serve
/// "Access denied: serve config denied" and the login "Access denied:
/// checkprefs access denied" — matched case-insensitively, so a CLI
/// rewording that keeps either fragment still detects. Before this module
/// the serve controller and the login leg each carried their own copy, and
/// a rewording could drift the two apart.
bool isOperatorDeniedRun(CliRun run) {
  final text = '${run.stdout}\n${run.stderr}'.toLowerCase();
  return text.contains('access denied') || text.contains('serve config denied');
}

/// The argv of the one-time operator fix for `user`: `tailscale set
/// --operator=` followed by the user's name — what the on-demand
/// elevation request carries (the fulfillment prepends its own wrapper,
/// `pkexec` on Linux: `tailscale set` requires root). The user's name is
/// resolved **before** the argv is built — never a literal `$USER`: the
/// fix must name the actual user.
List<String> operatorFixArgv(String user) => [
  'tailscale',
  'set',
  '--operator=$user',
];

/// The on-demand elevation reason of the one-time operator fix (the
/// explicit-consent request the client reader's login leg drives): the
/// human-readable name of the action, shown in the platform dialog.
const String kOperatorFixReason = 'set the tailscale operator role (one time)';
