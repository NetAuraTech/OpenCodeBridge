/// The TaskHandler of the Path A prototype (issue #950): the foreground
/// service's task isolate owns the SSE connection — no Riverpod, no shared
/// UI state (the issue's scope rule).
///
/// The plugin runs the handler in its own FlutterEngine with NO plugins
/// registered, so the connection cannot post notifications itself: every
/// received event is forwarded to the main isolate via
/// [FlutterForegroundTask.sendDataToMain], which owns
/// flutter_local_notifications (lib/main.dart).
library;

import 'dart:async';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'sse_connection.dart';

/// The data key the main isolate saves the SSE URL under before starting the
/// service (the task isolate reads it in onStart).
const String sseUrlDataKey = 'sseUrl';

/// The URL the task isolate dials when none was saved.
const String defaultSseUrl = 'http://127.0.0.1:8090/events';

class SseTaskHandler extends TaskHandler {
  SseConnection? _connection;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    final savedUrl = await FlutterForegroundTask.getData<String>(
      key: sseUrlDataKey,
    );
    final url = Uri.parse(savedUrl ?? defaultSseUrl);
    _connection = SseConnection(
      url: url,
      onEvent: (event) => FlutterForegroundTask.sendDataToMain({
        'kind': 'event',
        ...event.toJson(),
      }),
      onLog: (message) => FlutterForegroundTask.sendDataToMain({
        'kind': 'log',
        'message': message,
      }),
    );
    // Fire-and-forget: the loop runs until onDestroy stops it; onStart must
    // return so the plugin can finish starting the service.
    unawaited(_connection!.run());
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Not used: the connection loop drives itself; the plugin's repeat event
    // is left for a future heartbeat.
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _connection?.stop();
    _connection = null;
  }
}
