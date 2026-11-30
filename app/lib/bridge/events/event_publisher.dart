/// The events domain's event-publisher contract (v1.0.0 domain-based
/// rearchitecture, ticket #456, ADR-0010): the narrow type every emitting
/// domain depends on to publish a bridge-native event onto the unified
/// stream, instead of depending on the [EventHub] implementation. The
/// composition root wires the hub's [EventHub.emit] in as the concrete; a
/// future publisher is a new implementation, invisible to the emitters.
///
/// The contract is the publish seam only: hand the publisher a verbatim
/// `data:` payload (a bridge-native event built with [bridgeEvent], or an
/// opencode event's [OpencodeEvent.raw]) and it fans it out to every live
/// connection. The hub's downstream-connection side (attach/detach, the SSE
/// lifecycle) is internal to the events domain and is **not** part of this
/// contract — an emitter publishes, it does not attach.
library;

/// The events domain's event-publisher contract (v1.0.0, ticket #456,
/// ADR-0010): the type every emitting domain (the orb, the afk, the docker
/// host watch, the speed feed, the session lifecycle, the opencode booter)
/// depends on, not the [EventHub] implementation. The composition root
/// injects the concrete (the hub's `emit`).
abstract interface class EventPublisher {
  /// Fan out a verbatim `data:` payload to every live connection (the hub
  /// writes `data: <payload>\n\n`). A no-op when there is no stream.
  void emit(String rawPayload);
}

/// An [EventPublisher] over a plain `void Function(String)` sink: the tests'
/// seam (and any ad-hoc emitter) wraps its closure here so a component that
/// takes the [EventPublisher] contract can be handed one without the hub.
class FunctionEventPublisher implements EventPublisher {
  FunctionEventPublisher(this._emit);

  final void Function(String) _emit;

  @override
  void emit(String rawPayload) => _emit(rawPayload);
}
