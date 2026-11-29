/// The tunnel domain's API contract (v1.0.0 domain-based rearchitecture,
/// ticket #456, ADR-0010): the narrow type sibling domains depend on instead
/// of the [TunnelSupervisor] implementation, so the inter-domain dependency
/// graph stays acyclic and each domain is testable in isolation. The
/// composition root wires the concrete (the host cloudflared supervisor) and
/// any future tunnel backend is a new implementation, invisible to the
/// consumers.
///
/// The contract is the tunnel's read/act surface: the status report and the
/// two actions a sibling drives (the recheck and the manual (re)start). The
/// supervisor's spawn and preconditions seams, and the assisted-setup service
/// (which needs the concrete child it will (re)start), stay internal to the
/// tunnel domain; a sibling that needs the tunnel talks through this type, not
/// the [TunnelSupervisor].
library;

import '../../tunnel/model/tunnel_report.dart';
import 'tunnel_supervisor.dart';

/// The tunnel domain's API contract (v1.0.0, ticket #456, ADR-0010): the type
/// sibling domains (sessions, switched in its own phase) depend on, not the
/// [TunnelSupervisor] implementation. Implemented by [TunnelSupervisor]; the
/// composition root injects the concrete.
abstract interface class TunnelApi {
  /// The current tunnel report (issue #22): liveness, the registered edge
  /// connections, and the setup steps still missing.
  Future<TunnelReport> report();

  /// The recheck (issue #22): re-runs the precondition pass and, when every
  /// step is met, (re)starts the child so the answer already shows the
  /// connected tunnel.
  Future<void> check();

  /// The manual (re)start (issue #22), for after the guided setup or a capped
  /// auto-respawn.
  Future<void> restart();
}
