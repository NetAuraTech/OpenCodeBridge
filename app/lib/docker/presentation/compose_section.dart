import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../../settings/settings_providers.dart';
import '../docker_providers.dart';
import '../docker_repository.dart';
import '../model/compose_project.dart';
import '../model/compose_resources.dart';
import '../model/container.dart';
import 'container_list.dart';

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
        padding: const EdgeInsets.all(2 * mockupPadding),
        child: Center(child: Text(_l10n.t(AppStringKey.dockerLoadingCompose))),
      );
    }
    if (projects == null) {
      final error = widget.error;
      return error == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.all(2 * mockupPadding),
              child: Text(error),
            );
    }
    if (projects.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(2 * mockupPadding),
        child: Center(
          child: Text(_l10n.t(AppStringKey.dockerNoComposeProjects)),
        ),
      );
    }
    // The project cards in the tab's responsive grid (issue #918): two
    // columns on a wide surface, one when narrow.
    return LayoutBuilder(
      builder: (context, constraints) => dockerCardGrid(
        maxWidth: constraints.maxWidth,
        cards: [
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
      ),
    );
  }
}

/// The single-segment key of one compose action, for the busy-button lookup.
String _actionKey(String projectId, ComposeAction action, String? service) =>
    service == null
    ? 'proj|$projectId|${action.wire}'
    : 'svc|$projectId|$service|${action.wire}';

/// One compose project card (issue #918's mockup): the project name and its
/// path with the "N/M up" count on the right, the action hierarchy — **Start
/// all** as the filled primary button, **Pull all** outlined, and a **More…**
/// menu carrying the remaining actions (stop-all, down-all, prune,
/// volumes/networks) — the volumes/networks listing where its menu action
/// lands it, and one row per creatable service.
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
      margin: const EdgeInsets.all(dockerGridPadding / 2),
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
            // The card header: the project name and its path, with the up
            // count on the right.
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
                const SizedBox(width: 8),
                Text(
                  l10n.composeUpCount(running, total),
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
              ],
            ),
            const SizedBox(height: mockupSpacing),
            // The action hierarchy (issue #918): the filled primary, the
            // outlined pull, and the More… menu for the rest. The buttons
            // wrap on a narrow card instead of overflowing.
            Wrap(
              spacing: mockupSpacing,
              runSpacing: 6,
              children: [
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.up, null),
                  busy: busy,
                  label: l10n.t(AppStringKey.composeStartAll),
                  enabled: project.anyNotRunning,
                  onPressed: () => onAction(ComposeAction.up),
                  filled: true,
                ),
                _ComposeButton(
                  actionKey: _actionKey(project.id, ComposeAction.pull, null),
                  busy: busy,
                  label: l10n.t(AppStringKey.composePullAll),
                  enabled: project.services.isNotEmpty,
                  onPressed: () => onAction(ComposeAction.pull),
                ),
                _ComposeMoreMenu(
                  l10n: l10n,
                  project: project,
                  busy: busy,
                  resources: resources,
                  resourcesLoading: resourcesLoading,
                  onLoadResources: onLoadResources,
                  onAction: onAction,
                ),
              ],
            ),
            if (resourcesError != null) ...[
              const SizedBox(height: mockupSpacing),
              Text(
                resourcesError!,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ],
            if (resources != null) ...[
              const SizedBox(height: mockupSpacing),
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
            const SizedBox(height: mockupSpacing),
            // One divider between the services (the #918 follow-up): each
            // service stands under its own line, the divider breathing at
            // the app's gap unit ([mockupSpacing]) — the same idiom the orb
            // card's danger divider and the preset rows carry.
            for (var index = 0; index < project.services.length; index++) ...[
              if (index > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: mockupSpacing),
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: scheme.outlineVariant,
                  ),
                ),
              _ComposeServiceRow(
                l10n: l10n,
                project: project,
                service: project.services[index],
                busy: busy,
                onAction: onAction,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The project's More… menu (issue #918's action hierarchy): the remaining
/// project actions — stop-all, down-all, prune, and the volumes/networks
/// listing — regrouped behind one outlined button. The same actions and the
/// same gating as the flat row they replace, none removed; the menu stays
/// closed while any compose action is in flight (one compose action at a
/// time, like the rest of the buttons).
class _ComposeMoreMenu extends StatelessWidget {
  const _ComposeMoreMenu({
    required this.l10n,
    required this.project,
    required this.busy,
    required this.resources,
    required this.resourcesLoading,
    required this.onLoadResources,
    required this.onAction,
  });

  final AppLocalizations l10n;
  final ComposeProject project;
  final String? busy;
  final ComposeResources? resources;
  final bool resourcesLoading;
  final VoidCallback onLoadResources;
  final ComposeOnAction onAction;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    key: ValueKey('compose-more-${project.id}'),
    semanticLabel: l10n.t(AppStringKey.composeMore),
    menuChildren: [
      MenuItemButton(
        key: ValueKey('compose-btn-proj|${project.id}|stop'),
        onPressed: project.anyRunning
            ? () => onAction(ComposeAction.stop)
            : null,
        child: Text(l10n.t(AppStringKey.composeStopAll)),
      ),
      MenuItemButton(
        key: ValueKey('compose-btn-proj|${project.id}|down'),
        onPressed: project.anyCreated
            ? () => onAction(ComposeAction.down)
            : null,
        child: Text(l10n.t(AppStringKey.composeDownAll)),
      ),
      MenuItemButton(
        key: ValueKey('compose-btn-proj|${project.id}|prune'),
        onPressed: () => onAction(ComposeAction.prune),
        child: Text(l10n.composeActionLabel(ComposeAction.prune)),
      ),
      MenuItemButton(
        key: ValueKey('compose-resources-${project.id}'),
        onPressed: resourcesLoading ? null : onLoadResources,
        child: Text(
          resources == null
              ? l10n.t(AppStringKey.composeVolumesNetworks)
              : l10n.t(AppStringKey.composeRefreshVolumesNetworks),
        ),
      ),
    ],
    builder: (context, controller, child) => OutlinedButton(
      onPressed: busy != null
          ? null
          : () {
              if (controller.isOpen) {
                controller.close();
              } else {
                controller.open();
              }
            },
      child: Text(
        l10n.t(AppStringKey.composeMore),
        style: const TextStyle(fontSize: 12),
      ),
    ),
  );
}

/// One creatable service of a compose project (issue #918's rows): the state
/// dot, the name, the image (when known), an outlined **Start** (enabled when
/// the service is not running), and the **…** menu for the rest — stop /
/// down / recreate, the same actions and the same gating as the flat buttons
/// they replace, regrouped.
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
    // A never-created service has no state; the dot reads it as `created`
    // (the idiom the compose rows always used).
    final state = service.state ?? DockerState.created;
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 2, bottom: 2),
      child: Row(
        children: [
          StateDot(key: ValueKey('state-${state.wire}'), state: state),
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
          const SizedBox(width: 8),
          _ComposeButton(
            actionKey: _actionKey(project.id, ComposeAction.up, service.name),
            busy: busy,
            label: l10n.composeActionLabel(ComposeAction.up),
            enabled: !service.isRunning,
            onPressed: () => onAction(ComposeAction.up, service: service.name),
          ),
          // The service's remaining actions (stop / down / recreate) live in
          // its … menu; the menu stays closed while any compose action is in
          // flight (one compose action at a time).
          PopupMenuButton<String>(
            key: ValueKey('compose-more-svc|${project.id}|${service.name}'),
            enabled: busy == null,
            tooltip: l10n.t(AppStringKey.composeMore),
            onSelected: (action) {
              switch (action) {
                case 'stop':
                  onAction(ComposeAction.stop, service: service.name);
                case 'down':
                  onAction(ComposeAction.down, service: service.name);
                case 'recreate':
                  onAction(ComposeAction.recreate, service: service.name);
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                key: ValueKey(
                  'compose-btn-svc|${project.id}|${service.name}|stop',
                ),
                value: 'stop',
                enabled: service.isRunning,
                child: Text(l10n.composeActionLabel(ComposeAction.stop)),
              ),
              PopupMenuItem(
                key: ValueKey(
                  'compose-btn-svc|${project.id}|${service.name}|down',
                ),
                value: 'down',
                enabled: service.isCreated,
                child: Text(l10n.composeActionLabel(ComposeAction.down)),
              ),
              PopupMenuItem(
                key: ValueKey(
                  'compose-btn-svc|${project.id}|${service.name}|recreate',
                ),
                value: 'recreate',
                enabled: service.isCreated,
                child: Text(l10n.composeActionLabel(ComposeAction.recreate)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One compose action button. Disabled while its action is inadmissible or
/// while any compose action is in flight; shows progress while it is the
/// in-flight action. [filled] renders the filled primary variant (the
/// project's Start all — issue #918's action hierarchy); the rest stay
/// outlined.
class _ComposeButton extends StatelessWidget {
  const _ComposeButton({
    required this.actionKey,
    required this.busy,
    required this.label,
    required this.enabled,
    required this.onPressed,
    this.filled = false,
  });

  final String actionKey;
  final String? busy;
  final String label;
  final bool enabled;
  final VoidCallback onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final inFlight = actionKey == busy;
    final active = enabled && busy == null;
    final child = inFlight
        ? const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(label, style: const TextStyle(fontSize: 12));
    return filled
        ? FilledButton(
            key: ValueKey('compose-btn-$actionKey'),
            onPressed: active ? onPressed : null,
            child: child,
          )
        : OutlinedButton(
            key: ValueKey('compose-btn-$actionKey'),
            onPressed: active ? onPressed : null,
            child: child,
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
