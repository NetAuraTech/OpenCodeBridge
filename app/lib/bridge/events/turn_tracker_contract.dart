/// The sessions domain's view of the events domain's per-session turn state
/// (v1.0.0 domain-based rearchitecture, ticket #463, the P8b DAG audit,
/// ADR-0010): the **narrow read seam** [SessionLifecycle] (in the sessions
/// domain) takes instead of the events domain's concrete [TurnTracker], so
/// the sessions domain depends on the events domain's *contract* — not its
/// implementation — and the inter-domain dependency graph stays acyclic.
///
/// This is the same seam shape the rearchitecture already established
/// (`OrbUpstreamSource`, `AfkSpawnGate`, `OrbMoveContract`): a sibling domain
/// that reads a fact another domain owns reads it through a contract that
/// lives beside the implementation, and the composition root wires the
/// concrete. The producer — the [TurnTracker], which re-derives the running
/// turn and the in-flight message id from the unified event stream — is the
/// events domain's (`turn_tracker.dart`); it implements this contract. The
/// sessions domain's [SessionLifecycle] imports ONLY this file, never the
/// [TurnTracker] implementation.
library;

/// The per-session turn-state read the sessions domain's cancel outcome needs
/// (issue #158/#164): is [sessionID] running a turn, and — while one is —
/// which assistant message id is in flight.
///
/// Implemented by the events domain's [TurnTracker] (the state is re-derived
/// from the unified event stream); the composition root builds it and passes
/// it to [SessionLifecycle].
abstract interface class TurnTrackerContract {
  /// Whether [sessionID] is running a turn right now.
  bool isRunning(String sessionID);

  /// The assistant message id in flight for [sessionID]'s running turn, or
  /// `null` when the session is idle or no message has been named yet.
  String? inFlightMessageID(String sessionID);
}
