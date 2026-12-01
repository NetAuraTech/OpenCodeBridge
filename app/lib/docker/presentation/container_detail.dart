import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../bridge/events/bridge_event.dart';
import '../../sessions/events_client.dart';
import '../docker_repository.dart';
import '../model/container.dart';
import 'log_view.dart';

/// The detail for one container (issue #21): the state, the
/// start/stop/restart actions, and the live log stream with the keyword
/// filter. Its state column refreshes from the bridge's native
/// `docker.container.*` events for this container (spec §8).
///
/// One piece of the Docker tab's presentation (issue #465's decomposition):
/// it reads its [DockerRepository] from the caller (the tab) and takes the
/// container it shows plus the tab's unified event stream (a broadcast stream
/// to re-fetch the row's state). Its own in-flight action and its state
/// re-fetch are view-level, so they stay in this widget's [State].
class DockerContainerDetailScreen extends StatefulWidget {
  const DockerContainerDetailScreen({
    super.key,
    required this.repository,
    required this.container,
    this.events,
  });

  final DockerRepository repository;

  final DockerContainer container;

  /// The unified event stream (a broadcast stream from the tab's event
  /// source); `null` when there is no bridge to listen on.
  final Stream<BridgeEvent>? events;

  @override
  State<DockerContainerDetailScreen> createState() =>
      _DockerContainerDetailScreenState();
}

class _DockerContainerDetailScreenState
    extends State<DockerContainerDetailScreen> {
  late DockerContainer _container = widget.container;

  /// The action in flight, if any (its button shows progress).
  DockerAction? _busy;

  StreamSubscription<BridgeEvent>? _sub;

  @override
  void initState() {
    super.initState();
    final events = widget.events;
    if (events != null) {
      _sub = events.listen((event) {
        if (event.type != BridgeEventType.dockerContainerStopped &&
            event.type != BridgeEventType.dockerContainerCrashed) {
          return;
        }
        if (event.data['name'] != _container.name) return;
        _refreshState();
      });
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  /// Re-fetches the container list and keeps this container's row fresh.
  /// The bridge emits a `docker.container.*` event for every stop/crash,
  /// but the detail should not wait for it after its own action.
  Future<void> _refreshState() async {
    final repository = widget.repository;
    final name = _container.name;
    try {
      final rows = await repository.list();
      for (final row in rows) {
        if (row.name == name) {
          if (mounted) setState(() => _container = row);
          return;
        }
      }
    } catch (_) {
      // The bridge went away mid-refresh; the row keeps its last state.
    }
  }

  Future<void> _act(DockerAction action) async {
    final repository = widget.repository;
    if (_busy != null) return;
    final name = _container.name;
    setState(() => _busy = action);
    try {
      await repository.action(name, action);
      if (!mounted) return;
      await _refreshState();
    } on DockerRepositoryError catch (e) {
      if (!mounted) return;
      _snackBar(
        'Could not ${action.wire} the container '
        '(status ${e.statusCode == 0 ? 'unreachable' : '${e.statusCode}'})',
      );
    } catch (_) {
      if (!mounted) return;
      _snackBar('Could not ${action.wire} the container.');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  bool _can(DockerAction action) => switch (action) {
    DockerAction.start => _container.state != DockerState.running,
    DockerAction.stop => _container.state == DockerState.running,
    DockerAction.restart => _container.state == DockerState.running,
  };

  void _snackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final uptime = _container.uptime;
    return Scaffold(
      appBar: AppBar(title: Text(_container.name)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(_container.name, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            _container.image,
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _StateBadge(state: _container.state),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  uptime ?? 'Not running',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              for (final action in DockerAction.values)
                _ActionButton(
                  action: action,
                  busy: _busy == action,
                  enabled: _can(action),
                  onPressed: () => _act(action),
                ),
            ],
          ),
          const SizedBox(height: 24),
          const Text('Logs'),
          const SizedBox(height: 8),
          DockerLogView(repository: widget.repository, name: _container.name),
        ],
      ),
    );
  }
}

/// One start/stop/restart action button (issue #21). Disabled while the
/// container's state does not admit the action or while an action is in
/// flight (then the button shows progress).
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.action,
    required this.busy,
    required this.enabled,
    required this.onPressed,
  });

  final DockerAction action;
  final bool busy;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Padding(
      padding: const EdgeInsets.only(right: 8),
      child: OutlinedButton(
        key: ValueKey('docker-action-${action.wire}'),
        onPressed: busy || !enabled ? null : onPressed,
        child: busy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(action.wire[0].toUpperCase() + action.wire.substring(1)),
      ),
    ),
  );
}

/// The container's state as a color dot: green while running, amber paused,
/// blue while restarting, red on death, grey otherwise.
Color _stateColor(DockerState state) => switch (state) {
  DockerState.running => Colors.green,
  DockerState.paused => Colors.orange,
  DockerState.restarting => Colors.blue,
  DockerState.dead => Colors.red,
  _ => Colors.grey,
};

/// The state badge of the detail: the dot plus the state word on a tinted
/// background.
class _StateBadge extends StatelessWidget {
  const _StateBadge({required this.state});

  final DockerState state;

  @override
  Widget build(BuildContext context) {
    final color = _stateColor(state);
    return Container(
      key: ValueKey('state-${state.wire}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            state.wire,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
