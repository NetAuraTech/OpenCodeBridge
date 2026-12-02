import 'dart:async';
import 'dart:io';

/// A downstream SSE connection the [EventHub] fans out to (one app
/// `GET /api/events` connection). The hub only ever calls [write] with a
/// verbatim `data:` payload; the connection owns the SSE framing and its
/// keep-alive.
///
/// Core home (ticket #463, the P8b DAG audit): the SSE fan-out contract and
/// its HTTP adapter are transport, not events-domain behavior — they know
/// only `dart:io`, never an event type — so they live with the bridge's
/// other HTTP core (`router.dart`, `health_http.dart`), not in
/// `events/event_hub.dart`. The events domain's `EventHub` implements
/// [EventPublisher] over these; the SSE-streaming routes of the sibling
/// domains (the container log streams, the session-order cleanup, the push
/// dispatcher) take the [EventConnection] contract from here and never
/// import the events domain.
abstract class EventConnection {
  /// Write a verbatim `data:` payload to this connection (the hub writes
  /// `data: <payload>\n\n`).
  Future<void> write(String rawPayload);

  /// Close the connection.
  Future<void> close();

  /// Completes when the connection is gone — closed by the bridge, or the
  /// client disconnected. The hub drops the connection when this completes.
  Future<void> get done;
}

/// An [EventConnection] over one SSE [HttpResponse] — any route that streams
/// `data:` frames at an app or a raw client (`/api/events` is one, the
/// container log streams are the other).
///
/// It owns the whole SSE response: the UTF-8 `text/event-stream` content-type
/// (the response encodes its `write`s with the content-type's charset — the
/// old Latin-1 default threw on any character above U+00FF and one such token
/// used to drop the whole connection), the no-cache and keep-alive headers,
/// the initial `: connected` comment that flushes the response headers on
/// connect, the periodic keep-alive comment (`: keep-alive\n\n`) so an idle
/// tunnel connection is not reaped, and the `data: <payload>\n\n` framing of
/// every [write]. The service's own `: heartbeat` lines are dropped (they
/// never reach the hub), so keep-alive is the bridge's, per client.
class HttpEventConnection implements EventConnection {
  HttpEventConnection(
    this._response, {
    Duration keepAliveInterval = const Duration(seconds: 20),
  }) {
    // The response setup, in this order, before the first byte goes out.
    _response.headers.contentType = ContentType.parse(
      'text/event-stream; charset=utf-8',
    );
    _response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    _response.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
    _response.bufferOutput = false;
    _response.statusCode = HttpStatus.ok;
    // An initial comment flushes the response headers on connect (the client
    // is blocked on them) and marks the stream live: a producer with no
    // output yet would otherwise hold the response open without a single
    // byte.
    _response.write(': connected\n\n');
    _timer = Timer.periodic(keepAliveInterval, (_) => _keepAlive());
    unawaited(_response.done.then((_) => _markGone()));
  }

  final HttpResponse _response;
  late final Timer _timer;
  final Completer<void> _gone = Completer<void>();
  bool _done = false;

  @override
  Future<void> get done => _gone.future;

  @override
  Future<void> write(String rawPayload) async {
    if (_done) return;
    try {
      _response.write('data: $rawPayload\n\n');
    } catch (_) {
      _markGone();
    }
  }

  void _keepAlive() {
    if (_done) return;
    try {
      _response.write(': keep-alive\n\n');
    } catch (_) {
      _markGone();
    }
  }

  void _markGone() {
    if (_done) return;
    _done = true;
    _timer.cancel();
    if (!_gone.isCompleted) _gone.complete();
  }

  @override
  Future<void> close() async {
    if (_done) return;
    _done = true;
    _timer.cancel();
    try {
      await _response.close();
    } catch (_) {
      // The client is already gone; closing is idempotent.
    }
    if (!_gone.isCompleted) _gone.complete();
  }
}
