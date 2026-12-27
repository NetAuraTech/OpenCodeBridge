import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../docker_providers.dart';
import '../docker_repository.dart';
import '../model/compose_project.dart';
import '../model/compose_resources.dart';
import '../model/container.dart';

/// One compose up/stop/down/recreate/pull/prune decision (the project's, or
/// one service's; prune is project-only).
typedef ComposeOnAction = void Function(
  ComposeAction action, {
  String? service,
});

/// The compose section of the Docker tab (issue #21 follow-on): the
/// docker-compose projects detected in the repos opencode lists, each a group
/// of its creatable services. The state of each service and project, and the
/// up/stop/down/recreate/pull/prune actions, are the bridge's `docker
/// compose` endpoints (`down` and `prune` ask for confirmation first).
/// Refreshes via
/// [reload] after its own actions and on pull; [reload] also re-fetches the
/// container list, since the section and the list show the same containers.
///
/// One piece of the Docker tab's presentation (issue #465's decomposition):
/// the projects / loading / error it renders come from the Docker tab's
/// per-tab [DockerTabController] state (watched by the tab and passed in),
/// while its [DockerRepository] is read from the app-level [dockerProvider]
/// for the actions — so no repository is threaded down from the tab.
class DockerComposeSection extends ConsumerStatefulWidget {
  const DockerComposeSection({
    super.key,
    required this.projects,
    required this.loading,
    required this.error,
    required this.reload,
  });

  /// The loaded projects; `null` until the first successful load.
  final List<ComposeProject>? projects;

  /// True while a compose load is in flight.
  final bool loading;

  /// The last compose load failure, if any.
  final String? error;

  /// Re-fetches the container list and the compose projects (the tab's
  /// per-tab loader), keeping the two views of the same containers in sync.
  final Future<void> Function() reload;

  @override
  ConsumerState<DockerComposeSection> createState() =>
      _DockerComposeSectionState();
}

class _DockerComposeSectionState extends ConsumerState<DockerComposeSection> {
  AppLocalizations get _l10n => AppLocalizations(
    ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
  );

  /// The key of the in-flight action (so its button shows progress); `null`
  /// when no action is in flight. While set, all compose buttons are disabled
  /// (one compose action at a time, so they cannot race on a project).
  String? _busy;

  /// The on-request volumes/networks listing per project id (issue #772);
  /// fetched only when its button is tapped, never on load.
  final Map<String, ComposeResources> _resources = {};
  final Set<String> _resourcesLoading = {};
  final Map<String, String> _resourcesErrors = {};

  /// Fetches one project's volumes and networks on explicit user request
  /// (issue #772), read-only.
  Future<void> _loadResources(ComposeProject project) async {
    final repository = ref.read(dockerProvider);
    if (repository == null || _resourcesLoading.contains(project.id)) return;
    setState(() {
      _resourcesLoading.add(project.id);
      _resourcesErrors.remove(project.id);
    });
    try {
      final resources = await repository.composeResources(project.id);
      if (!mounted) return;
      setState(() {
        _resources[project.id] = resources;
        _resourcesLoading.remove(project.id);
      });
    } on DockerRepositoryError catch (e) {
      if (!mounted) return;
      setState(() {
        _resourcesErrors[project.id] = e.statusCode == 0
            ? _l10n.fmt(AppStringKey.composeCouldNotLoadResourcesStatus, {
                'status': _l10n.unreachableOrStatus(e.statusCode),
              })
            : _l10n.fmt(AppStringKey.composeCouldNotLoadResourcesStatus, {
                'status': e.statusCode,
              });
        _resourcesLoading.remove(project.id);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resourcesErrors[project.id] = _l10n.t(
          AppStringKey.composeCouldNotLoadResources,
        );
        _resourcesLoading.remove(project.id);
      });
    }
  }

  Future<void> _act(
    ComposeProject project,
    ComposeAction action, {
    String? service,
  }) async {
    final repository = ref.read(dockerProvider);
    if (repository == null || _busy != null) return;
    // `down` removes containers and networks, so it always asks first.
    if (action == ComposeAction.down &&
        !(await _confirmDown(project, service: service))) {
      return;
    }
    // `prune` removes the project's unused volumes and networks, so it
    // always asks first too.
    if (action == ComposeAction.prune && !(await _confirmPrune(project))) {
      return;
    }
    final key = _actionKey(project.id, action, service);
    setState(() => _busy = key);
    try {
      await repository.composeAction(project.id, action, service: service);
      if (!mounted) return;
      if (action == ComposeAction.prune) {
        // The prune may have removed the listed volumes/networks: drop the
        // cached listing so the next load re-fetches.
        setState(() {
          _resources.remove(project.id);
          _resourcesErrors.remove(project.id);
        });
      }
      await widget.reload();
    } on DockerRepositoryError catch (e) {
      if (!mounted) return;
      _snackBar(
        _l10n.fmt(AppStringKey.composeCouldNotActionStatus, {
          'verb': _l10n.composeActionVerb(action),
          'service': service == null ? '' : ' $service',
          'status': _l10n.unreachableOrStatus(e.statusCode),
        }),
      );
    } catch (_) {
      if (!mounted) return;
      _snackBar(
        _l10n.fmt(AppStringKey.composeCouldNotAction, {
          'verb': _l10n.composeActionVerb(action),
          'service': service == null ? '' : ' $service',
        }),
      );
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// The `down` confirmation (issue #770): names what is removed (the
  /// containers and networks) and what is kept (volumes). `false` when
  /// cancelled or dismissed.
  Future<bool> _confirmDown(ComposeProject project, {String? service}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          service == null
              ? _l10n.t(AppStringKey.composeDownTitleProject)
              : _l10n.fmt(AppStringKey.composeDownTitleService, {
                  'service': service,
                }),
        ),
        content: Text(
          service == null
              ? _l10n.fmt(AppStringKey.composeDownBodyProject, {
                  'project': project.project,
                })
              : _l10n.fmt(AppStringKey.composeDownBodyService, {
                  'service': service,
                }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            key: const ValueKey('compose-down-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(_l10n.composeActionLabel(ComposeAction.down)),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  /// The `prune` confirmation (issue #773): names what is removed (the
  /// project's unused volumes and networks) and that the prune is scoped
  /// to this project only — never a global prune. `false` when cancelled
  /// or dismissed.
  Future<bool> _confirmPrune(ComposeProject project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_l10n.t(AppStringKey.composePruneTitle)),
        content: Text(
          _l10n.fmt(AppStringKey.composePruneBody, {
            'project': project.project,
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            key: const ValueKey('compose-prune-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(_l10n.composeActionLabel(ComposeAction.prune)),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  void _snackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final projects = widget.projects;
    if (widget.loading && projects == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(child: Text(_l10n.t(AppStringKey.dockerLoadingCompose))),
      );
    }
    if (projects == null) {
      final error = widget.error;
      return error == null
          ? const SizedBox.shrink()
          : Padding(padding: const EdgeInsets.all(16), child: Text(error));
    }
    if (projects.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(_l10n.t(AppStringKey.dockerNoComposeProjects)),
        ),
      );
    }
    return Column(
      children: [
        for (final project in projects)
          _ComposeProjectCard(
            l10n: _l10n,
            project: project,
            busy: _busy,
            resources: _resources[project.id],
            resourcesLoading: _resourcesLoading.contains(project.id),
            resourcesError: _resourcesErrors[project.id],
            onLoadResources: () => _loadResources(project),
            onAction: (action, {service}) =>
                _act(project, action, service: service),
          ),
      ],
    );
  }
}

/// The single-segment key of one compose action, for the busy-button lookup.
String _actionKey(String projectId, ComposeAction action, String? service) =>
    service == null
    ? 'proj|$projectId|${action.wire}'
    : 'svc|$projectId|$service|${action.wire}';

/// One compose project: its directory, a per-project start-all / stop-all,
/// and one row per creatable service.
class _ComposeProjectCard extends StatelessWidget {
  const _ComposeProjectCard({
    required this.l10n,
    required this.project,
    required this.busy,
    required this.resources,
    required this.resourcesLoading,
    required this.resourcesError,
    required this.onLoadResources,
    required this.onAction,
  });

  final AppLocalizations l10n;
  final ComposeProject project;
  final String? busy;
  final ComposeResources? resources;
  final bool resourcesLoading;
  final String? resourcesError;
  final VoidCallback onLoadResources;
  final ComposeOnAction onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final running = project.services.where((s) => s.isRunning).length;
    final total = project.services.length;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        project.project,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        project.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: scheme.outline),
                      ),
                    ],
                  ),
                ),
                Text(
                  l10n.composeUpCount(running, total),
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
                const SizedBox(width: 8),
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.up, null),
                  busy: busy,
                  label: l10n.t(AppStringKey.composeStartAll),
                  enabled: project.anyNotRunning,
                  onPressed: () => onAction(ComposeAction.up),
                ),
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.stop, null),
                  busy: busy,
                  label: l10n.t(AppStringKey.composeStopAll),
                  enabled: project.anyRunning,
                  onPressed: () => onAction(ComposeAction.stop),
                ),
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.down, null),
                  busy: busy,
                  label: l10n.t(AppStringKey.composeDownAll),
                  enabled: project.anyCreated,
                  onPressed: () => onAction(ComposeAction.down),
                ),
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.pull, null),
                  busy: busy,
                  label: l10n.t(AppStringKey.composePullAll),
                  enabled: project.services.isNotEmpty,
                  onPressed: () => onAction(ComposeAction.pull),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                OutlinedButton(
                  key: ValueKey('compose-resources-${project.id}'),
                  onPressed: resourcesLoading ? null : onLoadResources,
                  child: resourcesLoading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          resources == null
                              ? l10n.t(AppStringKey.composeVolumesNetworks)
                              : l10n.t(
                                  AppStringKey.composeRefreshVolumesNetworks,
                                ),
                          style: const TextStyle(fontSize: 12),
                        ),
                ),
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.prune, null),
                  busy: busy,
                  label: l10n.composeActionLabel(ComposeAction.prune),
                  enabled: true,
                  onPressed: () => onAction(ComposeAction.prune),
                ),
              ],
            ),
            if (resourcesError != null) ...[
              const SizedBox(height: 4),
              Text(
                resourcesError!,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ],
            if (resources != null) ...[
              const SizedBox(height: 4),
              _ComposeResourceRow(
                key: ValueKey('compose-resources-volumes-${project.id}'),
                label: l10n.t(AppStringKey.dockerVolumes),
                value: l10n.formatInspectList(resources!.volumes),
              ),
              _ComposeResourceRow(
                key: ValueKey('compose-resources-networks-${project.id}'),
                label: l10n.t(AppStringKey.dockerNetworks),
                value: l10n.formatInspectList(resources!.networks),
              ),
            ],
            const SizedBox(height: 4),
            for (final service in project.services)
              _ComposeServiceRow(
                l10n: l10n,
                project: project,
                service: service,
                busy: busy,
                onAction: onAction,
              ),
          ],
        ),
      ),
    );
  }
}

/// One creatable service of a compose project: the state dot, the name, the
/// image (when known), and its own start / stop / down / recreate.
class _ComposeServiceRow extends StatelessWidget {
  const _ComposeServiceRow({
    required this.l10n,
    required this.project,
    required this.service,
    required this.busy,
    required this.onAction,
  });

  final AppLocalizations l10n;
  final ComposeProject project;
  final ComposeService service;
  final String? busy;
  final ComposeOnAction onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 2, bottom: 2),
      child: Row(
        children: [
          _StateDot(state: service.state ?? DockerState.created),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  service.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (service.image != null)
                  Text(
                    service.image!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: scheme.outline),
                  ),
              ],
            ),
          ),
          _ComposeButton(
            actionKey: _actionKey(project.id, ComposeAction.up, service.name),
            busy: busy,
            label: l10n.composeActionLabel(ComposeAction.up),
            enabled: !service.isRunning,
            onPressed: () => onAction(ComposeAction.up, service: service.name),
          ),
          _ComposeButton(
            actionKey: _actionKey(project.id, ComposeAction.stop, service.name),
            busy: busy,
            label: l10n.composeActionLabel(ComposeAction.stop),
            enabled: service.isRunning,
            onPressed: () =>
                onAction(ComposeAction.stop, service: service.name),
          ),
          _ComposeButton(
            actionKey: _actionKey(project.id, ComposeAction.down, service.name),
            busy: busy,
            label: l10n.composeActionLabel(ComposeAction.down),
            enabled: service.isCreated,
            onPressed: () =>
                onAction(ComposeAction.down, service: service.name),
          ),
          _ComposeButton(
            actionKey: _actionKey(
              project.id,
              ComposeAction.recreate,
              service.name,
            ),
            busy: busy,
            label: l10n.composeActionLabel(ComposeAction.recreate),
            enabled: service.isCreated,
            onPressed: () =>
                onAction(ComposeAction.recreate, service: service.name),
          ),
        ],
      ),
    );
  }
}

/// One compose action button. Disabled while its action is inadmissible
/// or while any compose action is in flight; shows progress while it is the
/// in-flight action.
class _ComposeButton extends StatelessWidget {
  const _ComposeButton({
    required this.actionKey,
    required this.busy,
    required this.label,
    required this.enabled,
    required this.onPressed,
  });

  final String actionKey;
  final String? busy;
  final String label;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final inFlight = actionKey == busy;
    final active = enabled && busy == null;
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: OutlinedButton(
        key: ValueKey('compose-btn-$actionKey'),
        onPressed: active ? onPressed : null,
        child: inFlight
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(label, style: const TextStyle(fontSize: 12)),
      ),
    );
  }
}

/// One volumes/networks row of a compose project (issue #772): the label
/// and its names joined, `None` when Docker reported none.
class _ComposeResourceRow extends StatelessWidget {
  const _ComposeResourceRow({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4, top: 2, bottom: 2),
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

/// The compose service's state as a color dot (mirrors the container list's
/// [StateDot]; the compose service's state may be `null` for a never-created
/// service, which is shown as `created`).
class _StateDot extends StatelessWidget {
  const _StateDot({required this.state});

  final DockerState state;

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('state-${state.wire}'),
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      color: _stateColor(state),
      shape: BoxShape.circle,
    ),
  );
}

Color _stateColor(DockerState state) => switch (state) {
  DockerState.running => Colors.green,
  DockerState.paused => Colors.orange,
  DockerState.restarting => Colors.blue,
  DockerState.dead => Colors.red,
  _ => Colors.grey,
};
