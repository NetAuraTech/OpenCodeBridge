import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../bridge/events/bridge_event.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../../sessions/events_client.dart';
import '../docker_repository.dart';
import '../model/container.dart';
import '../model/inspect.dart';
import '../model/stats.dart';
import 'log_view.dart';

/// The header action order (the #918 follow-up's mockup): start, restart,
/// stop — the destructive action last, drawn in the danger idiom.
const List<DockerAction> _actionOrder = [
  DockerAction.start,
  DockerAction.restart,
  DockerAction.stop,
];

/// The width at which the detail switches from the stacked layout to the
/// two-column one (the metrics and inspect cards on the left, the tall
/// Journaux card on the right); below it everything stacks in one column.
const double _twoColumnMinWidth = 720;

/// The log area's height inside the detail's tall Journaux card.
const double _detailLogHeight = 460;

/// The detail card titles (Metrics / Inspect / Journaux): the mockup's
/// semibold heading.
const TextStyle _cardTitleStyle = TextStyle(
  fontSize: 15,
  fontWeight: FontWeight.w600,
);

/// The card footer buttons (load/refresh): the mockup's compact label.
const TextStyle _cardButtonStyle = TextStyle(fontSize: 12);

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
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final DockerRepository repository;

  final DockerContainer container;

  /// The unified event stream (a broadcast stream from the tab's event
  /// source); `null` when there is no bridge to listen on.
  final Stream<BridgeEvent>? events;

  final AppLocalizations l10n;

  @override
  State<DockerContainerDetailScreen> createState() =>
      _DockerContainerDetailScreenState();
}

class _DockerContainerDetailScreenState
    extends State<DockerContainerDetailScreen> {
  AppLocalizations get _l10n => widget.l10n;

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
        _l10n.fmt(AppStringKey.dockerCouldNotActionStatus, {
          'verb': _l10n.dockerActionVerb(action),
          'status': _l10n.unreachableOrStatus(e.statusCode),
        }),
      );
    } catch (_) {
      if (!mounted) return;
      _snackBar(
        _l10n.fmt(AppStringKey.dockerCouldNotAction, {
          'verb': _l10n.dockerActionVerb(action),
        }),
      );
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
            ? _l10n.t(AppStringKey.cannotReachBridge)
            : _l10n.fmt(AppStringKey.dockerCouldNotLoadMetricsStatus, {
                'status': e.statusCode,
              });
        _statsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _statsError = _l10n.t(AppStringKey.dockerCouldNotLoadMetrics);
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
            ? _l10n.t(AppStringKey.cannotReachBridge)
            : _l10n.fmt(AppStringKey.dockerCouldNotLoadInspectStatus, {
                'status': e.statusCode,
              });
        _inspectLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _inspectError = _l10n.t(AppStringKey.dockerCouldNotLoadInspect);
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
    final scheme = Theme.of(context).colorScheme;
    final uptime = _container.uptime;
    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(2 * mockupPadding),
        children: [
          // The header (the #918 follow-up's mockup): back, the name with
          // its state pill and the image with the uptime below it (joined
          // by a middle dot), and the action buttons on the right of the
          // row.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              BackButton(),
              const SizedBox(width: mockupSpacing),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          _container.name,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(width: mockupSpacing),
                        _StateBadge(state: _container.state, l10n: _l10n),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            _container.image,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: scheme.outline,
                            ),
                          ),
                        ),
                        Text(
                          ' · ',
                          style: TextStyle(fontSize: 13, color: scheme.outline),
                        ),
                        Text(
                          uptime ?? _l10n.t(AppStringKey.dockerNotRunning),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: scheme.outline),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 2 * mockupPadding),
              // The action buttons, on the right of the header row: start,
              // restart, stop at natural widths with the mockup's 8px
              // gaps; stop carries the danger idiom.
              Row(
                children: [
                  for (var i = 0; i < _actionOrder.length; i++) ...[
                    if (i > 0) const SizedBox(width: mockupSpacing),
                    _actionButton(_actionOrder[i]),
                  ],
                ],
              ),
            ],
          ),
          const SizedBox(height: mockupSpacing),
          // The body: two columns when the window is wide enough (metrics
          // and inspect on the left, the tall log card on the right),
          // stacked below that width.
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= _twoColumnMinWidth) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _metricsCard(),
                          const SizedBox(height: mockupSpacing),
                          _inspectCard(),
                        ],
                      ),
                    ),
                    const SizedBox(width: mockupSpacing),
                    Expanded(child: _logCard()),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _metricsCard(),
                  const SizedBox(height: mockupSpacing),
                  _inspectCard(),
                  const SizedBox(height: mockupSpacing),
                  _logCard(),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// One header action button, bound to the container's state gate.
  Widget _actionButton(DockerAction action) => _ActionButton(
    action: action,
    busy: _busy == action,
    enabled: _can(action),
    onPressed: () => _act(action),
    l10n: _l10n,
  );

  /// The metrics card (issue #768): the three cells side by side once a
  /// snapshot has landed, the load/refresh button at the bottom.
  Widget _metricsCard() {
    final scheme = Theme.of(context).colorScheme;
    final stats = _stats;
    return _DetailCard(
      title: _l10n.t(AppStringKey.dockerMetrics),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stats != null) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _MetricCell(
                    key: const ValueKey('docker-stats-cpu'),
                    label: _l10n.t(AppStringKey.dockerCpu),
                    value: _l10n.formatPercent(stats.cpuPercent),
                  ),
                ),
                const SizedBox(width: mockupSpacing),
                Expanded(
                  child: _MetricCell(
                    key: const ValueKey('docker-stats-memory'),
                    label: _l10n.t(AppStringKey.dockerMemory),
                    value: _formatMemory(_l10n, stats),
                  ),
                ),
                const SizedBox(width: mockupSpacing),
                Expanded(
                  child: _MetricCell(
                    key: const ValueKey('docker-stats-network'),
                    label: _l10n.t(AppStringKey.dockerNetwork),
                    value: _formatNetwork(_l10n, stats),
                  ),
                ),
              ],
            ),
            const SizedBox(height: mockupSpacing),
          ],
          if (_statsError != null) ...[
            Text(
              _statsError!,
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
            const SizedBox(height: mockupSpacing),
          ],
          OutlinedButton(
            key: const ValueKey('docker-stats-load'),
            onPressed: _statsLoading ? null : _loadStats,
            style: OutlinedButton.styleFrom(textStyle: _cardButtonStyle),
            child: _statsLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    _stats == null
                        ? _l10n.t(AppStringKey.dockerLoadMetrics)
                        : _l10n.t(AppStringKey.dockerRefreshMetrics),
                  ),
          ),
        ],
      ),
    );
  }

  /// The inspect card (issue #769): ports, networks, and command as flat
  /// rows; volumes and environment as expandable sections (open by
  /// default, the mockup's list-with-dividers idiom). The load/refresh
  /// button at the bottom.
  Widget _inspectCard() {
    final scheme = Theme.of(context).colorScheme;
    final inspect = _inspect;
    return _DetailCard(
      title: _l10n.t(AppStringKey.dockerInspect),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (inspect != null) ...[
            _StatsRow(
              key: const ValueKey('docker-inspect-ports'),
              label: _l10n.t(AppStringKey.dockerPorts),
              value: _l10n.formatInspectList(inspect.ports),
            ),
            _StatsRow(
              key: const ValueKey('docker-inspect-networks'),
              label: _l10n.t(AppStringKey.dockerNetworks),
              value: _l10n.formatInspectList(inspect.networks),
            ),
            _StatsRow(
              key: const ValueKey('docker-inspect-command'),
              label: _l10n.t(AppStringKey.dockerCommand),
              value: _l10n.formatInspectList(inspect.command, ' '),
            ),
            _InspectExpandable(
              key: const ValueKey('docker-inspect-volumes'),
              label: _l10n.t(AppStringKey.dockerVolumes),
              entries: inspect.volumes,
              l10n: _l10n,
            ),
            _InspectExpandable(
              key: const ValueKey('docker-inspect-environment'),
              label: _l10n.t(AppStringKey.dockerEnvironment),
              entries: inspect.environment,
              l10n: _l10n,
            ),
            const SizedBox(height: mockupSpacing),
          ],
          if (_inspectError != null) ...[
            Text(
              _inspectError!,
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
            const SizedBox(height: mockupSpacing),
          ],
          OutlinedButton(
            key: const ValueKey('docker-inspect-load'),
            onPressed: _inspectLoading ? null : _loadInspect,
            style: OutlinedButton.styleFrom(textStyle: _cardButtonStyle),
            child: _inspectLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    _inspect == null
                        ? _l10n.t(AppStringKey.dockerLoadInspect)
                        : _l10n.t(AppStringKey.dockerRefreshInspect),
                  ),
          ),
        ],
      ),
    );
  }

  /// The tall Journaux card (the #918 follow-up): the log view at the
  /// detail's fixed log height.
  Widget _logCard() => _DetailCard(
    title: _l10n.t(AppStringKey.dockerLogs),
    child: DockerLogView(
      repository: widget.repository,
      name: _container.name,
      logHeight: _detailLogHeight,
      l10n: _l10n,
    ),
  );
}

/// One start/stop/restart action button (issue #21). Disabled while the
/// container's state does not admit the action or while an action is in
/// flight (then the button shows progress). Natural width with the
/// button family's compact 12px label; the stop action carries the danger
/// idiom (the #918 follow-up's mockup).
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.action,
    required this.busy,
    required this.enabled,
    required this.onPressed,
    required this.l10n,
  });

  final DockerAction action;
  final bool busy;
  final bool enabled;
  final VoidCallback onPressed;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final danger = action == DockerAction.stop;
    return OutlinedButton(
      key: ValueKey('docker-action-${action.wire}'),
      onPressed: busy || !enabled ? null : onPressed,
      style: danger
          ? OutlinedButton.styleFrom(
              textStyle: const TextStyle(fontSize: 12),
              foregroundColor: scheme.error,
              side: BorderSide(color: scheme.error),
            )
          : OutlinedButton.styleFrom(textStyle: const TextStyle(fontSize: 12)),
      child: busy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(l10n.dockerActionLabel(action)),
    );
  }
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

/// If Docker reported none of the memory fields the whole value is `Unknown`;
/// a partially reported memory snapshot names each unknown part explicitly.
String _formatMemory(AppLocalizations l10n, DockerStats stats) {
  if (stats.memoryUsageBytes == null &&
      stats.memoryLimitBytes == null &&
      stats.memoryPercent == null) {
    return l10n.t(AppStringKey.dockerUnknown);
  }
  return '${l10n.formatBytes(stats.memoryUsageBytes)} / '
      '${l10n.formatBytes(stats.memoryLimitBytes)} '
      '(${l10n.formatPercent(stats.memoryPercent)})';
}

String _formatNetwork(AppLocalizations l10n, DockerStats stats) {
  if (stats.networkRxBytes == null && stats.networkTxBytes == null) {
    return l10n.t(AppStringKey.dockerUnknown);
  }
  return '↓ ${l10n.formatBytes(stats.networkRxBytes)} · '
      '↑ ${l10n.formatBytes(stats.networkTxBytes)}';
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

/// The state badge of the detail: the approved orb pill idiom — a low-tint
/// background at full radius, the state word in its color, no dot (the
/// #918 follow-up).
class _StateBadge extends StatelessWidget {
  const _StateBadge({required this.state, required this.l10n});

  final DockerState state;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final color = _stateColor(state);
    return Container(
      key: ValueKey('state-${state.wire}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        l10n.dockerState(state),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: color,
        ),
      ),
    );
  }
}

/// The detail's card shell (the #918 follow-up): the same surface as the
/// tab's cards — low surface, hairline border, 12px radius — with the
/// mockup's semibold title over the content.
class _DetailCard extends StatelessWidget {
  const _DetailCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.5 * mockupPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: _cardTitleStyle),
            const SizedBox(height: mockupSpacing),
            child,
          ],
        ),
      ),
    );
  }
}

/// One metrics cell (the mockup): the label over the value, in a third of
/// the card's row. The value keeps the exact format strings the tests pin.
class _MetricCell extends StatelessWidget {
  const _MetricCell({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.outline,
        ),
      ),
      const SizedBox(height: 2),
      Text(value, style: const TextStyle(fontSize: 13)),
    ],
  );
}

/// One expandable inspect section (the mockup's Volumes/Environnement):
/// a tappable header carrying the label and the entry count, then the
/// entries one per line, split by the app's divider idiom. Open by
/// default — an empty section's `None` stays visible without a tap.
class _InspectExpandable extends StatefulWidget {
  const _InspectExpandable({
    super.key,
    required this.label,
    required this.entries,
    required this.l10n,
  });

  final String label;
  final List<String> entries;
  final AppLocalizations l10n;

  @override
  State<_InspectExpandable> createState() => _InspectExpandableState();
}

class _InspectExpandableState extends State<_InspectExpandable> {
  bool _open = true;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(mockupButtonRadius),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Text(
                  '${widget.label} (${widget.entries.length})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: scheme.outline,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _open ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: scheme.outline,
                ),
              ],
            ),
          ),
        ),
        if (_open)
          if (widget.entries.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
              child: Text(
                widget.l10n.t(AppStringKey.dockerNone),
                style: const TextStyle(fontSize: 13),
              ),
            )
          else
            for (var i = 0; i < widget.entries.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: mockupSpacing),
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: scheme.outlineVariant,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
                child: Text(
                  widget.entries[i],
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
      ],
    );
  }
}
