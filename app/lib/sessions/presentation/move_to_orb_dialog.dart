import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/presentation/settings_card.dart';

/// The "Move to orb…" name prompt (issue #97): the target orb's name —
/// created with the full boot when absent, since the bridge blocks for the
/// whole move. Pops the trimmed name, or `null` when cancelled (an empty
/// name is not a confirmation).
class MoveToOrbDialog extends StatefulWidget {
  const MoveToOrbDialog({
    super.key,
    required this.sessionTitle,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final AppLocalizations l10n;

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
      title: Text(widget.l10n.t(AppStringKey.moveToOrbTitle)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.l10n.fmt(AppStringKey.moveToOrbBody, {
              'title': widget.sessionTitle,
            }),
          ),
          const SizedBox(height: 12),
          SettingsField(
            label: widget.l10n.t(AppStringKey.orbName),
            child: TextField(
              key: const ValueKey('move-to-orb-name'),
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: widget.l10n.t(AppStringKey.orbNameExample),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.l10n.t(AppStringKey.cancel)),
        ),
        FilledButton(
          key: const ValueKey('move-to-orb-confirm'),
          onPressed: () {
            final name = _controller.text.trim();
            if (name.isEmpty) return;
            Navigator.of(context).pop(name);
          },
          child: Text(widget.l10n.t(AppStringKey.move)),
        ),
      ],
    );
  }
}
