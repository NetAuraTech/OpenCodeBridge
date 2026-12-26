import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/net/connection_monitor.dart';

import '../bridge_profile_switcher.dart';
import '../model/bridge_profile.dart';
import '../settings_repository.dart';

/// The rename dialog: owns its controller and disposes it in [dispose],
/// so the dialog's field never outlives its controller.
class _RenameProfileDialog extends StatefulWidget {
  const _RenameProfileDialog({required this.initialName});

  final String initialName;

  @override
  State<_RenameProfileDialog> createState() => _RenameProfileDialogState();
}

class _RenameProfileDialogState extends State<_RenameProfileDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Rename profile'),
    content: TextField(
      key: const ValueKey('bridge-profile-rename-field'),
      controller: _controller,
      decoration: const InputDecoration(labelText: 'Name'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('bridge-profile-rename-save'),
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: const Text('Save'),
      ),
    ],
  );
}

/// The Settings "Host connection" profile management (issue #774,
/// client mode only): a persisted list of named bridge profiles with a
/// last-used marker, replacing the single tunnel URL field.
///
/// Management — creating, renaming, deleting, and marking the last-used
/// profile — plus switching (issue #775): a Switch action tests the
/// profile's health endpoint first and only then marks it last-used and
/// rebinds the client ([onSwitched]); a failed test switches nothing.
/// Server mode never renders this section (it stays loopback-only).
class BridgeProfilesSection extends StatefulWidget {
  const BridgeProfilesSection({
    super.key,
    required this.settings,
    this.healthProbe,
    this.onSwitched,
  });

  final SettingsRepository settings;

  /// The connection test run before switching; defaults to the existing
  /// health probe ([ConnectionMonitor.probeHealth]).
  final HealthProbe? healthProbe;

  /// Rebinds the client to a profile that passed its test.
  final void Function(BridgeProfile profile)? onSwitched;

  @override
  State<BridgeProfilesSection> createState() => _BridgeProfilesSectionState();
}

class _BridgeProfilesSectionState extends State<BridgeProfilesSection> {
  final _nameController = TextEditingController();
  final _urlController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  void _add() {
    widget.settings.addBridgeProfile(
      BridgeProfile(
        name: _nameController.text.trim(),
        url: _urlController.text.trim(),
      ),
    );
    _nameController.clear();
    _urlController.clear();
    setState(() {});
  }

  bool _switching = false;

  Future<void> _switch(BridgeProfile profile) async {
    if (_switching) return;
    setState(() => _switching = true);
    final ok = await BridgeProfileSwitcher(
      settings: widget.settings,
      probe: widget.healthProbe ?? ConnectionMonitor.probeHealth,
      onSwitched: widget.onSwitched,
    ).switchTo(profile);
    if (!mounted) return;
    setState(() => _switching = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Could not reach "${profile.name}" — staying on the '
            'current profile.',
          ),
        ),
      );
    }
  }

  Future<void> _rename(BridgeProfile profile) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _RenameProfileDialog(initialName: profile.name),
    );
    if (result == null || !mounted) return;
    widget.settings.renameBridgeProfile(profile.name, result);
    setState(() {});
  }

  Future<void> _delete(BridgeProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete profile?'),
        content: Text(
          'This deletes the "${profile.name}" bridge profile. '
          'It cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('bridge-profile-delete-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    widget.settings.deleteBridgeProfile(profile.name);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final profiles = widget.settings.bridgeProfiles;
    final lastUsed = widget.settings.lastUsedBridgeProfile;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const ValueKey('bridge-profile-name-field'),
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'Profile name'),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('bridge-profile-url-field'),
            controller: _urlController,
            decoration: const InputDecoration(
              labelText: 'Tailnet URL',
              hintText: 'https://test-host.tailnet-test.ts.net',
              helperMaxLines: 4,
              helperText:
                  'The serve URL of the host on your tailnet '
                  '(https://<host>.<tailnet>.ts.net). Add an existing '
                  'name to update its URL.',
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const ValueKey('bridge-profile-add'),
              onPressed: _add,
              child: const Text('Add profile'),
            ),
          ),
          if (profiles.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No bridge profiles yet.'),
            )
          else
            for (final profile in profiles)
              ListTile(
                key: ValueKey('bridge-profile:${profile.name}'),
                title: Text(profile.name),
                subtitle: Text(profile.url),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (lastUsed?.name == profile.name)
                      const Padding(
                        padding: EdgeInsets.only(right: 8),
                        child: Text(
                          'Last used',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    IconButton(
                      key: ValueKey('bridge-profile-switch:${profile.name}'),
                      tooltip: 'Switch to this profile',
                      icon: const Icon(Icons.swap_horiz),
                      onPressed: _switching ? null : () => _switch(profile),
                    ),
                    IconButton(
                      key: ValueKey(
                        'bridge-profile-mark-last-used:${profile.name}',
                      ),
                      tooltip: 'Mark as last used',
                      icon: const Icon(Icons.history),
                      onPressed: () {
                        widget.settings.markBridgeProfileAsLastUsed(
                          profile.name,
                        );
                        setState(() {});
                      },
                    ),
                    IconButton(
                      key: ValueKey('bridge-profile-rename:${profile.name}'),
                      tooltip: 'Rename',
                      icon: const Icon(Icons.edit),
                      onPressed: () => _rename(profile),
                    ),
                    IconButton(
                      key: ValueKey('bridge-profile-delete:${profile.name}'),
                      tooltip: 'Delete',
                      icon: const Icon(Icons.delete),
                      onPressed: () => _delete(profile),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
