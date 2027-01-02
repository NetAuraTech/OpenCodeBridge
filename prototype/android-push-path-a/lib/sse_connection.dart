/// The persistent SSE connection the foreground service holds (issue #950,
/// Path A): connect, dispatch events, treat a silent connection as dead,
/// and reconnect with exponential backoff (1s doubling to 60s by default).
///
/// Pure dart:io — no Flutter, no plugin — so the reconnect/dead logic runs
/// against a local fake server in test/sse_connection_test.dart. The
/// foreground-service TaskHandler (lib/task_handler.dart) owns one of these;
/// events are forwarded to the main isolate from there.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'backoff.dart';
import 'notification_payload.dart';
import 'sse_parser.dart';

/// How one connection attempt ended.
enum SseAttempt {
  /// The endpoint answered 200 and the stream ran (until it closed, died,
  /// or was stopped).
  established,

  /// The endpoint refused the attempt (non-200, connect error, timeout).
  rejected,

  /// No traffic for [SseConnectionOptions.deadTimeout] — the connection is
  /// treated as dead and reconnected.
  dead,

  /// [SseConnection.stop] was called.
  stopped,
}

/// One attempt's outcome: how it ended and how long it ran. A connection
/// that ran at least [SseConnectionOptions.backoffBase] counts as healthy
/// and clears the backoff schedule; a flapping one escalates it.
class SseAttemptOutcome {
  const SseAttemptOutcome(this.result, this.duration);

  final SseAttempt result;
  final Duration duration;
}

/// Tunables of the reconnect loop. The gate defaults: dead after 60s without
/// traffic, reconnect backoff 1s doubling to 60s.
class SseConnectionOptions {
  const SseConnectionOptions({
    this.deadTimeout = const Duration(seconds: 60),
    this.backoffBase = const Duration(seconds: 1),
    this.backoffMax = const Duration(seconds: 60),
  });

  /// The connection is dead after this long WITHOUT ANY line (event, comment
  /// ping, or field) from the server.
  final Duration deadTimeout;

  /// The first reconnect delay after a failure.
  final Duration backoffBase;

  /// The reconnect delay cap.
  final Duration backoffMax;
}

/// The connect/reconnect loop. [run] drives it until [stop]; every received
/// event is mapped ([bridgeEventFromData]) and handed to [onEvent], and every
/// state change is narrated through [onLog] (the task isolate forwards both
/// to the main isolate for the UI log and the local notification).
class SseConnection {
  SseConnection({
    required this.url,
    required this.onEvent,
    required this.onLog,
    this.options = const SseConnectionOptions(),
  });

  final Uri url;
  final void Function(BridgeEvent event) onEvent;
  final void Function(String message) onLog;
  final SseConnectionOptions options;

  bool _stopped = false;
  void Function(SseAttempt)? _finishCurrent;
  Completer<void>? _sleepWake;

  /// Run the connect/reconnect loop until [stop] is called. Returns when the
  /// loop ends (stopped) — never throws.
  Future<void> run() async {
    final backoff = ExponentialBackoff(
      base: options.backoffBase,
      max: options.backoffMax,
    );
    while (!_stopped) {
      final outcome = await _connectOnce();
      if (_stopped || outcome.result == SseAttempt.stopped) break;

      final healthy =
          outcome.result == SseAttempt.established &&
          outcome.duration >= options.backoffBase;
      if (healthy) backoff.reset();

      if (_stopped) break;
      final delay = backoff.next();
      onLog(
        'reconnecting in ${delay.inMilliseconds} ms '
        '(failed attempts so far: ${backoff.attempts})',
      );
      await _wait(delay);
    }
    onLog('SSE connection loop stopped');
  }

  /// End the loop: aborts the current attempt and any backoff wait.
  void stop() {
    _stopped = true;
    _finishCurrent?.call(SseAttempt.stopped);
    final wake = _sleepWake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  /// One connection attempt: open, stream, dispatch, until the stream ends,
  /// goes dead, errors, or is stopped.
  Future<SseAttemptOutcome> _connectOnce() async {
    final stopwatch = Stopwatch()..start();
    final parser = SseParser();
    final client = HttpClient();
    final result = Completer<SseAttempt>();
    void finish(SseAttempt attempt) {
      if (!result.isCompleted) result.complete(attempt);
      _finishCurrent = null;
    }

    _finishCurrent = finish;
    Timer? deadTimer;
    StreamSubscription<String>? subscription;

    void armDeadTimer() {
      deadTimer?.cancel();
      deadTimer = Timer(options.deadTimeout, () {
        onLog(
          'no traffic for ${options.deadTimeout.inSeconds}s — '
          'connection dead',
        );
        finish(SseAttempt.dead);
        subscription?.cancel();
      });
    }

    try {
      final request = await client.getUrl(url).timeout(options.deadTimeout);
      if (_stopped) {
        finish(SseAttempt.stopped);
        return _outcome(stopwatch, SseAttempt.stopped);
      }
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final response = await request.close().timeout(options.deadTimeout);
      if (_stopped) {
        finish(SseAttempt.stopped);
        return _outcome(stopwatch, SseAttempt.stopped);
      }
      if (response.statusCode != HttpStatus.ok) {
        onLog('SSE endpoint answered HTTP ${response.statusCode}');
        await response.drain<void>();
        finish(SseAttempt.rejected);
        return _outcome(stopwatch, SseAttempt.rejected);
      }

      onLog('SSE connected: $url');
      armDeadTimer();
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      subscription = lines.listen(
        (line) {
          if (_stopped) return;
          // Any line — event, comment ping, or field — proves liveness.
          armDeadTimer();
          final signal = parser.feedLine(line);
          if (signal is SseEvent) {
            final event = bridgeEventFromData(signal.data);
            if (event == null) {
              onLog(
                'unreadable event payload (not a JSON object) — '
                'skipped, no notification',
              );
            } else {
              onEvent(event);
            }
          }
        },
        onError: (Object error) {
          onLog('SSE stream error: $error');
          finish(SseAttempt.rejected);
        },
        onDone: () {
          onLog('server closed the SSE stream');
          finish(SseAttempt.established);
        },
        cancelOnError: true,
      );

      final attempt = await result.future;
      return _outcome(stopwatch, attempt);
    } on TimeoutException {
      onLog(
        'SSE connect timed out after '
        '${options.deadTimeout.inSeconds}s',
      );
      finish(SseAttempt.rejected);
      return _outcome(stopwatch, SseAttempt.rejected);
    } catch (error) {
      onLog('SSE connect failed: $error');
      finish(SseAttempt.rejected);
      return _outcome(stopwatch, SseAttempt.rejected);
    } finally {
      deadTimer?.cancel();
      await subscription?.cancel();
      client.close(force: true);
      _finishCurrent = null;
    }
  }

  /// A backoff wait that [stop] can cut short.
  Future<void> _wait(Duration delay) {
    final wake = Completer<void>();
    _sleepWake = wake;
    Timer(delay, () {
      if (!wake.isCompleted) {
        _sleepWake = null;
        wake.complete();
      }
    });
    return wake.future;
  }

  SseAttemptOutcome _outcome(Stopwatch stopwatch, SseAttempt attempt) {
    stopwatch.stop();
    return SseAttemptOutcome(attempt, stopwatch.elapsed);
  }
}
