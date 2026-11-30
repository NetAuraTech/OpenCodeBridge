import 'package:material_ui/material_ui.dart';

import '../model/container.dart';

/// One row of the container list (issue #21): the name, the image, the state
/// dot, and the uptime (the state word when the container is not running).
///
/// One piece of the Docker tab's presentation (issue #465's decomposition):
/// a pure row widget — the tab wires the tap (opening the detail) and reads
/// the rows from the tab's per-tab state.
class DockerContainerRow extends StatelessWidget {
  const DockerContainerRow({
    super.key,
    required this.container,
    required this.onTap,
  });

  final DockerContainer container;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        key: ValueKey('container-${container.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            StateDot(state: container.state),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    container.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    container.image,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              container.uptime ?? container.state.wire,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The container's state as a color dot: green while running, amber paused,
/// blue while restarting, red on death, grey otherwise.
class StateDot extends StatelessWidget {
  const StateDot({super.key, required this.state});

  final DockerState state;

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('state-${state.wire}'),
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: stateColor(state), shape: BoxShape.circle),
  );
}

/// The shared state→color mapping of the Docker tab's presentation (the row
/// dot and the detail badge agree on it).
Color stateColor(DockerState state) => switch (state) {
  DockerState.running => Colors.green,
  DockerState.paused => Colors.orange,
  DockerState.restarting => Colors.blue,
  DockerState.dead => Colors.red,
  _ => Colors.grey,
};

/// A centered, padded message — the Docker tab's empty and "no bridge"
/// states.
class CenteredMessage extends StatelessWidget {
  const CenteredMessage({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}

/// The Docker tab's load-failure state: the message and a retry button.
class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('docker-retry'),
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    ),
  );
}
