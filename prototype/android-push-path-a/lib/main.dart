/// The Path A gate prototype (issue #950): a throwaway-minimal Android app
/// that holds a persistent SSE connection in a foreground service
/// (flutter_foreground_task, task isolate) and posts a local notification
/// (flutter_local_notifications, main isolate) on every received event.
///
/// No Riverpod, no shared UI state: the task isolate owns the connection and
/// forwards events/logs through the plugin's task-data port; this isolate
/// only renders the log and drives the buttons. See README.md for the FGS
/// type decision and DEVICE-VERIFICATION.md for the human device pass.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'fake_sse_server.dart';
import 'notification_payload.dart';
import 'task_handler.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Port for the two-way communication between the TaskHandler isolate and
  // the UI isolate (the plugin's contract).
  FlutterForegroundTask.initCommunicationPort();
  runApp(const PrototypeApp());
}

/// The task-isolate entry point (top-level per the plugin's contract):
/// installs the SSE task handler in the service's separate isolate.
@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(SseTaskHandler());
}

class PrototypeApp extends StatelessWidget {
  const PrototypeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Path A prototype (#950)',
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      home: const PrototypePage(),
    );
  }
}

class PrototypePage extends StatefulWidget {
  const PrototypePage({super.key});

  @override
  State<PrototypePage> createState() => _PrototypePageState();
}

class _PrototypePageState extends State<PrototypePage> {
  static const String _eventChannelId = 'bridge_events';
  static const String _eventChannelName = 'Bridge events';

  final TextEditingController _urlController = TextEditingController(
    text: defaultSseUrl,
  );
  final FakeSseServer _fakeServer = FakeSseServer();
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  final List<String> _log = <String>[];
  final ValueNotifier<int> _logVersion = ValueNotifier(0);

  bool _serverRunning = false;
  bool _serviceRunning = false;
  int _notificationId = 0;

  @override
  void initState() {
    super.initState();
    FlutterForegroundTask.addTaskDataCallback(_onTaskData);
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'foreground_service',
        channelName: 'Foreground service',
        channelDescription:
            'The persistent notification of the Path A prototype '
            'foreground service (issue #950).',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        // The connection loop drives itself; the plugin's repeat event is
        // unused. autoRunOnBoot/MyPackageReplaced stay off for the gate —
        // the device pass checks the manual start path first.
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        // The research flags the wake-lock/wifi-lock cost as a device-pass
        // measurement; both stay at the package defaults here.
        allowWakeLock: true,
        allowWifiLock: false,
        allowAutoRestart: true,
      ),
    );
    unawaited(_initNotifications());
    unawaited(_refreshServiceState());
  }

  @override
  void dispose() {
    FlutterForegroundTask.removeTaskDataCallback(_onTaskData);
    _urlController.dispose();
    _logVersion.dispose();
    unawaited(_fakeServer.stop());
    super.dispose();
  }

  Future<void> _initNotifications() async {
    await _notifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (response) {
        // The deep link the notification carried. Routing it to a screen is
        // the app batch's job; the gate verifies the tap arrives with the
        // right payload (DEVICE-VERIFICATION.md, tap check).
        _addLog('notification tapped: payload=${response.payload}');
      },
    );
    await _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(
          const AndroidNotificationChannel(
            _eventChannelId,
            _eventChannelName,
            description:
                'Local notifications for OpenCodeBridge events received '
                'over the SSE connection (issue #950 prototype).',
            importance: Importance.high,
          ),
        );
  }

  /// The task isolate's forwarding: events become local notifications, logs
  /// become log lines. No plugin call ever happens in the task isolate.
  void _onTaskData(Object data) {
    if (data is! Map) {
      _addLog('unexpected task data: $data');
      return;
    }
    if (data['kind'] == 'event') {
      final event = BridgeEvent(
        type: data['type'] as String? ?? 'event',
        title: data['title'] as String? ?? 'OpenCodeBridge',
        body: data['body'] as String? ?? '',
        link: data['link'] as String?,
      );
      _addLog('event received: ${event.type} — ${event.title}');
      unawaited(_showNotification(event));
    } else {
      _addLog('${data['message']}');
    }
  }

  Future<void> _showNotification(BridgeEvent event) async {
    _notificationId++;
    await _notifications.show(
      id: _notificationId,
      title: event.title,
      body: event.body,
      payload: event.link,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _eventChannelId,
          _eventChannelName,
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
    );
  }

  Future<void> _refreshServiceState() async {
    final running = await FlutterForegroundTask.isRunningService;
    if (mounted) setState(() => _serviceRunning = running);
  }

  Future<void> _requestNotificationPermission() async {
    final granted = await _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
    _addLog('notification permission: $granted');
  }

  Future<void> _toggleFakeServer() async {
    if (_serverRunning) {
      await _fakeServer.stop();
      _addLog('fake SSE server stopped');
    } else {
      await _fakeServer.start();
      _urlController.text = _fakeServer.eventsUrl;
      _addLog('fake SSE server started: ${_fakeServer.eventsUrl}');
    }
    if (mounted) setState(() => _serverRunning = _fakeServer.isRunning);
  }

  Future<void> _toggleService() async {
    if (_serviceRunning) {
      final result = await FlutterForegroundTask.stopService();
      _addLog('service stop: ${result is ServiceRequestSuccess}');
    } else {
      await FlutterForegroundTask.saveData(
        key: sseUrlDataKey,
        value: _urlController.text,
      );
      // specialUse: the honest catch-all type (research recommendation).
      // The remoteMessaging alternative is documented in README.md — the
      // device pass confirms which the platform/Play accepts.
      final result = await FlutterForegroundTask.startService(
        serviceId: 1,
        serviceTypes: const [ForegroundServiceTypes.specialUse],
        notificationTitle: 'Path A prototype',
        notificationText: 'Holding the SSE connection',
        callback: startCallback,
      );
      _addLog('service start: $result');
    }
    await _refreshServiceState();
  }

  void _addLog(String message) {
    _log.insert(0, message);
    if (_log.length > 200) _log.removeLast();
    _logVersion.value++;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Path A prototype (#950)')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _urlController,
                      decoration: const InputDecoration(
                        labelText: 'SSE endpoint URL',
                        border: OutlineInputBorder(),
                      ),
                      enabled: !_serviceRunning,
                    ),
                  ),
                ],
              ),
            ),
            Wrap(
              spacing: 8,
              children: [
                ElevatedButton(
                  onPressed: _requestNotificationPermission,
                  child: const Text('Ask notifications'),
                ),
                ElevatedButton(
                  onPressed: _toggleFakeServer,
                  child: Text(
                    _serverRunning ? 'Stop fake server' : 'Start fake server',
                  ),
                ),
                ElevatedButton(
                  onPressed: _serverRunning
                      ? _fakeServer.dropConnections
                      : null,
                  child: const Text('Drop connections'),
                ),
                ElevatedButton(
                  onPressed: _toggleService,
                  child: Text(
                    _serviceRunning ? 'Stop service' : 'Start service',
                  ),
                ),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: _logVersion,
                builder: (context, _, _) => ListView.builder(
                  itemCount: _log.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: Text(
                      _log[index],
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
