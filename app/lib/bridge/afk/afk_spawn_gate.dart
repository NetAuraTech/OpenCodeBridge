/// The AFK domain's spawn-gate contract (v1.0.0 domain-based
/// rearchitecture, ticket #461, ADR-0010): the narrow type-only seam the
/// orb domain depends on instead of the AFK implementation, so the
/// inter-domain dependency graph stays acyclic and each domain is testable
/// in isolation. The composition root wires the concrete — it builds the
/// read as the orb task service's `afkGate` closure over the AFK
/// component's `spawnGate()` — and any future producer of the gate value
/// is invisible to the orb.
///
/// This is a **value-type** contract, not a service/repository interface:
/// the spawn boundary reads a snapshot at each spawn, it does not call
/// into the AFK subsystem. The value is produced in the AFK domain (the
/// store's disarming-stable AFK session-id set + the settings'
/// parallel-orbs cap, read live) and consumed by the orb domain's task
/// service, which imports ONLY this file — [AfkSpawnGate] — and no AFK
/// implementation (component, run service, store) ever crosses the edge.
///
/// **No HTTP surface.** The AFK domain has no routes, handlers, or path
/// definitions — there is no `afk/http/` module. AFK settings reach the
/// bridge in-process (the control plane, per ADR-0001's amendment: the
/// named control-plane exceptions, with no HTTP endpoint), and the spawn
/// gate is read in-process at the spawn boundary. Neither is an HTTP
/// endpoint, so the ticket's HTTP AC is vacuous here: documented, not
/// built.
library;

/// The AFK spawn-boundary state (spec #407, T5 — reshaped from #376): what
/// the orb-spawn boundary reads live at the moment an orb is spawned, to
/// enforce the parallel-orbs cap. It is the bridge's **own** attribution
/// fact — not the generic spawn-tree record — so it lives in the AFK
/// subsystem, not on the task record.
///
/// A spawn is **AFK-attributed** when its caller session is **any** AFK
/// session (the session ids the bridge created for the armed agents,
/// persisted in the AFK store per repo). The cap is the **host total**
/// (spec #407): it counts all AFK-attributed orbs in flight across all
/// repos — arming two repos never doubles orbs in flight. Orbs the
/// developer spawns (a caller session not in the set) are never capped,
/// and with no AFK session there are no AFK orbs to count.
class AfkSpawnGate {
  const AfkSpawnGate({required this.sessionIds, required this.cap});

  /// The set of AFK session ids (the store's **disarming-stable** set —
  /// every stored `afk.session.<owner/repo>` id, fresh from the AFK store
  /// on every gate read). A disarm never deletes a stored session id (the
  /// session outlives a disarm), so a repo disarmed while its orb is in
  /// flight keeps its id in the set until that orb settles: the in-flight
  /// fact is the creating task's caller, not the current arming. An empty
  /// set is equivalent to no gate — nothing is AFK-attributed, so the cap
  /// never applies. The caller is [isAfk] by **membership**.
  final Set<String> sessionIds;

  /// The parallel-orbs cap, read live from Settings (effective from the next
  /// spawn, spec #376 "Settings"): the host-wide total across all repos.
  final int cap;

  /// Whether [callerSession] is any armed repo's AFK session — the
  /// attribution fact: a spawn with this caller session is an
  /// AFK-attributed orb, the one the parallel-orbs cap is scoped to and
  /// counted. An empty set attributes nothing.
  bool isAfk(String? callerSession) =>
      callerSession != null &&
      callerSession.isNotEmpty &&
      sessionIds.contains(callerSession);
}
