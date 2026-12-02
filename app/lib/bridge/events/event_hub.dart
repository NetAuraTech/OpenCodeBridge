import 'dart:async';

import 'event_publisher.dart';
import 'opencode_event_service.dart';

// The SSE fan-out contract and its HTTP adapter (ticket #463, the P8b DAG
// audit) are transport, not events-domain behavior, so they live in the
// bridge's HTTP core; imported for the hub's own use and re-exported so the
// events domain's surface (and its tests) keeps resolving them through this
// file.
import '../core/http/event_connection.dart';
export '../core/http/event_connection.dart';

/// The bridge's unified event fan-out (spec §8, endpoint 14).
///
/// The hub holds the bridge's **single** upstream [OpencodeEventService]
/// subscription and re-emits every opencode event **verbatim** to any number
/// of downstream [EventConnection]s (the app SSE connections). Bridge-native
/// events (spec §8: `session.closed`, `docker.*`) are multiplexed onto the
/// same stream through [emit]. Every live connection
/// receives an identical frame for every event, so a raw SSE client and the
/// app always see the same stream.
///
/// Implements the events domain's [EventPublisher] contract (v1.0.0, ticket
/// #456): the publish seam every emitting domain depends on instead of this
/// implementation type.
class EventHub implements EventPublisher {
  EventHub({required OpencodeEventService service}) : _service = service {
    _upstream = service.events.listen(_ingest);
  }

  final OpencodeEventService _service;
  late final StreamSubscription<OpencodeEvent> _upstream;
  final Set<EventConnection> _live = {};
  bool _closed = false;

  /// The number of downstream connections currently attached (tests/observability).
  int get connections => _live.length;

  /// Attach a downstream connection to the fan-out. The connection is dropped
  /// automatically when its [EventConnection.done] completes.
  void add(EventConnection connection) {
    if (_closed) {
      unawaited(connection.close());
      return;
    }
    _live.add(connection);
    unawaited(connection.done.then((_) => _live.remove(connection)));
  }

  /// Detaches [connection] from the hub without closing it (the
  /// bridge's notify reload swaps the push dispatcher for a fresh one);
  /// the caller owns the connection's close.
  void remove(EventConnection connection) => _live.remove(connection);

  /// Fan out a verbatim `data:` payload to every live connection.
  @override
  void emit(String rawPayload) {
    if (_closed) return;
    for (final connection in Set.of(_live)) {
      unawaited(_safeWrite(connection, rawPayload));
    }
  }

  Future<void> _safeWrite(EventConnection connection, String payload) async {
    try {
      await connection.write(payload);
    } catch (_) {
      // The client went away; its [EventConnection.done] drops it.
    }
  }

  void _ingest(OpencodeEvent event) => emit(event.raw);

  /// Detach every connection, cancel the upstream subscription, and close
  /// the upstream service.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _upstream.cancel();
    for (final connection in Set.of(_live)) {
      try {
        await connection.close();
      } catch (_) {
        // The client is already gone; closing is best-effort.
      }
    }
    _live.clear();
    await _service.close();
  }
}
