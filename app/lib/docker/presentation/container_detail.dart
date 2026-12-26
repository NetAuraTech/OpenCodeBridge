import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../bridge/events/bridge_event.dart';
import '../../sessions/events_client.dart';
import '../docker_repository.dart';
import '../model/container.dart';
import '../model/inspect.dart';
import '../model/stats.dart';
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

  /// The last on-request metrics snapshot; `null` until the user asks for it
  /// (issue #768). Never polled.
  DockerStats? _stats;

  /// True while the on-request metrics snapshot is in flight.
  bool _statsLoading = false;

  /// The last metrics snapshot failure, if any; state and live logs stay
  /// available regardless.
  String? _statsError;

  /// The last on-request, read-only inspect snapshot; `null` until the user
  /// asks for it (issue #769). Never polled.
  DockerInspect? _inspect;

  /// True while the on-request inspect snapshot is in flight.
  bool _inspectLoading = false;

  /// The last inspect snapshot failure, if any; state and live logs stay
  /// available regardless.
  String? _inspectError;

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

  /// Fetches one metrics snapshot on explicit user request (issue #768).
  Future<void> _loadStats() async {
    final repository = widget.repository;
    if (_statsLoading) return;
    setState(() {
      _statsLoading = true;
      _statsError = null;
    });
    try {
      final stats = await repository.stats(_container.name);
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _statsLoading = false;
      });
    } on DockerRepositoryError catch (e) {
      if (!mounted) return;
      setState(() {
        _statsError = e.statusCode == 0
            ? 'Cannot reach the bridge.'
            : 'Could not load metrics (status ${e.statusCode}).';
        _statsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _statsError = 'Could not load metrics.';
        _statsLoading = false;
      });
    }
  }

  /// Fetches one read-only inspect snapshot on explicit user request
  /// (issue #769).
  Future<void> _loadInspect() async {
    final repository = widget.repository;
    if (_inspectLoading) return;
    setState(() {
      _inspectLoading = true;
      _inspectError = null;
    });
    try {
      final inspect = await repository.inspect(_container.name);
      if (!mounted) return;
      setState(() {
        _inspect = inspect;
        _inspectLoading = false;
      });
    } on DockerRepositoryError catch (e) {
      if (!mounted) return;
      setState(() {
        _inspectError = e.statusCode == 0
            ? 'Cannot reach the bridge.'
            : 'Could not load inspect (status ${e.statusCode}).';
        _inspectLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _inspectError = 'Could not load inspect.';
        _inspectLoading = false;
      });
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
          const Text('Metrics'),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton(
                key: const ValueKey('docker-stats-load'),
                onPressed: _statsLoading ? null : _loadStats,
                child: _statsLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_stats == null ? 'Load metrics' : 'Refresh metrics'),
              ),
            ],
          ),
          if (_statsError != null) ...[
            const SizedBox(height: 8),
            Text(
              _statsError!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          if (_stats != null) ...[
            const SizedBox(height: 8),
            _StatsRow(
              key: const ValueKey('docker-stats-cpu'),
              label: 'CPU',
              value: _formatPercent(_stats!.cpuPercent),
            ),
            _StatsRow(
              key: const ValueKey('docker-stats-memory'),
              label: 'Memory',
              value: _formatMemory(_stats!),
            ),
            _StatsRow(
              key: const ValueKey('docker-stats-network'),
              label: 'Network',
              value: _formatNetwork(_stats!),
            ),
          ],
          const SizedBox(height: 24),
          const Text('Inspect'),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton(
                key: const ValueKey('docker-inspect-load'),
                onPressed: _inspectLoading ? null : _loadInspect,
                child: _inspectLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        _inspect == null ? 'Load inspect' : 'Refresh inspect',
                      ),
              ),
            ],
          ),
          if (_inspectError != null) ...[
            const SizedBox(height: 8),
            Text(
              _inspectError!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          if (_inspect != null) ...[
            const SizedBox(height: 8),
            _StatsRow(
              key: const ValueKey('docker-inspect-ports'),
              label: 'Ports',
              value: _formatInspectList(_inspect!.ports),
            ),
            _StatsRow(
              key: const ValueKey('docker-inspect-volumes'),
              label: 'Volumes',
              value: _formatInspectList(_inspect!.volumes),
            ),
            _StatsRow(
              key: const ValueKey('docker-inspect-networks'),
              label: 'Networks',
              value: _formatInspectList(_inspect!.networks),
            ),
            _StatsRow(
              key: const ValueKey('docker-inspect-environment'),
              label: 'Environment',
              value: _formatInspectList(_inspect!.environment),
            ),
            _StatsRow(
              key: const ValueKey('docker-inspect-command'),
              label: 'Command',
              value: _formatInspectList(_inspect!.command, ' '),
            ),
          ],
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

/// One metric row in the container detail (issue #768): the label and its
/// value, with `Unknown` when Docker did not report the metric.
class _StatsRow extends StatelessWidget {
  const _StatsRow({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        ),
        Expanded(child: Text(value, style: const TextStyle(fontSize: 13))),
      ],
    ),
  );
}

/// A percentage metric, or `Unknown` when absent (never a fabricated zero).
String _formatPercent(double? value) {
  if (value == null) return 'Unknown';
  final fixed = value.toStringAsFixed(2);
  final trimmed = fixed.contains('.')
      ? fixed.replaceFirst(RegExp(r'\.?0+$'), '')
      : fixed;
  return '$trimmed%';
}

/// If Docker reported none of the memory fields the whole value is `Unknown`;
/// a partially reported memory snapshot names each unknown part explicitly.
String _formatMemory(DockerStats stats) {
  if (stats.memoryUsageBytes == null &&
      stats.memoryLimitBytes == null &&
      stats.memoryPercent == null) {
    return 'Unknown';
  }
  return '${_formatBytes(stats.memoryUsageBytes)} / '
      '${_formatBytes(stats.memoryLimitBytes)} '
      '(${_formatPercent(stats.memoryPercent)})';
}

String _formatNetwork(DockerStats stats) {
  if (stats.networkRxBytes == null && stats.networkTxBytes == null) {
    return 'Unknown';
  }
  return '↓ ${_formatBytes(stats.networkRxBytes)} · '
      '↑ ${_formatBytes(stats.networkTxBytes)}';
}

/// An inspect list, joined for display; `None` when Docker reported none.
String _formatInspectList(List<String> values, [String separator = '; ']) =>
    values.isEmpty ? 'None' : values.join(separator);

String _formatBytes(int? bytes) {
  if (bytes == null) return 'Unknown';
  if (bytes < 1024) return '$bytes B';
  const units = ['KiB', 'MiB', 'GiB', 'TiB'];
  var value = bytes.toDouble();
  var unit = -1;
  do {
    value /= 1024;
    unit++;
  } while (value >= 1024 && unit < units.length - 1);
  final fixed = value.toStringAsFixed(value >= 100 ? 0 : 2);
  final trimmed = fixed.contains('.')
      ? fixed.replaceFirst(RegExp(r'\.?0+$'), '')
      : fixed;
  return '$trimmed ${units[unit]}';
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
