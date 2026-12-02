import 'package:material_ui/material_ui.dart';

/// The "Move to orb…" name prompt (issue #97): the target orb's name —
/// created with the full boot when absent, since the bridge blocks for the
/// whole move. Pops the trimmed name, or `null` when cancelled (an empty
/// name is not a confirmation).
class MoveToOrbDialog extends StatefulWidget {
  const MoveToOrbDialog({super.key, required this.sessionTitle});

  /// The title of the session being moved (the dialog's copy).
  final String sessionTitle;

  @override
  State<MoveToOrbDialog> createState() => _MoveToOrbDialogState();
}

class _MoveToOrbDialogState extends State<MoveToOrbDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Move to an orb?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '"${widget.sessionTitle}" will be moved onto the orb named '
            'below. The orb is created with a full boot when absent, and '
            'the move runs to completion before the list refreshes.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('move-to-orb-name'),
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Orb name',
              hintText: 'e.g. dev',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('move-to-orb-confirm'),
          onPressed: () {
            final name = _controller.text.trim();
            if (name.isEmpty) return;
            Navigator.of(context).pop(name);
          },
          child: const Text('Move'),
        ),
      ],
    );
  }
}
