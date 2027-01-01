import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/net/connection_monitor.dart';
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/core/ui/theme.dart';

import '../bridge_profile_switcher.dart';
import '../model/bridge_profile.dart';
import '../settings_repository.dart';
import 'settings_card.dart';

/// The rename dialog: owns its controller and disposes it in [dispose],
/// so the dialog's field never outlives its controller.
class _RenameProfileDialog extends StatefulWidget {
  const _RenameProfileDialog({required this.initialName, required this.l10n});

  final String initialName;
  final AppLocalizations l10n;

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
    title: Text(widget.l10n.t(AppStringKey.profileRenameTitle)),
    content: SettingsField(
      label: widget.l10n.t(AppStringKey.profileNameLabel),
      child: TextField(
        key: const ValueKey('bridge-profile-rename-field'),
        controller: _controller,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(widget.l10n.t(AppStringKey.cancel)),
      ),
      FilledButton(
        key: const ValueKey('bridge-profile-rename-save'),
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: Text(widget.l10n.t(AppStringKey.save)),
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
  AppLocalizations get _l10n => AppLocalizations(widget.settings.locale);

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
            _l10n.fmt(AppStringKey.profileSwitchFailed, {'name': profile.name}),
          ),
        ),
      );
    }
  }

  Future<void> _rename(BridgeProfile profile) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) =>
          _RenameProfileDialog(initialName: profile.name, l10n: _l10n),
    );
    if (result == null || !mounted) return;
    widget.settings.renameBridgeProfile(profile.name, result);
    setState(() {});
  }

  Future<void> _delete(BridgeProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_l10n.t(AppStringKey.profileDeleteTitle)),
        content: Text(
          _l10n.fmt(AppStringKey.profileDeleteBody, {'name': profile.name}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_l10n.t(AppStringKey.cancel)),
          ),
          FilledButton(
            key: const ValueKey('bridge-profile-delete-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_l10n.t(AppStringKey.profileDelete)),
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
    final scheme = Theme.of(context).colorScheme;
    // The mockup's card: the profile list first, then the divider and the
    // add form below it — the list is what the user reads, the form is what
    // they edit.
    return SettingsCard(
      title: _l10n.t(AppStringKey.hostConnection),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (profiles.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_l10n.t(AppStringKey.profileNone)),
            )
          else
            for (final profile in profiles)
              ListTile(
                key: ValueKey('bridge-profile:${profile.name}'),
                contentPadding: EdgeInsets.zero,
                title: Row(
                  children: [
                    // The name yields (ellipsizes) when the action buttons
                    // take the row's width — the row never overflows.
                    Flexible(
                      child: Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (lastUsed?.name == profile.name) ...[
                      const SizedBox(width: 6),
                      Text(
                        _l10n.t(AppStringKey.profileLastUsed),
                        key: ValueKey(
                          'bridge-profile-last-used:${profile.name}',
                        ),
                        style: TextStyle(fontSize: 12, color: scheme.outline),
                      ),
                    ],
                  ],
                ),
                subtitle: Text(profile.url),
                // The mockup's action buttons: bordered (outlined), the
                // delete outlined in the error color — the same danger
                // idiom as the container detail's stop/delete actions.
                trailing: Wrap(
                  spacing: mockupSpacing,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton(
                      key: ValueKey('bridge-profile-switch:${profile.name}'),
                      onPressed: _switching ? null : () => _switch(profile),
                      child: Text(_l10n.t(AppStringKey.profileSwitchAction)),
                    ),
                    OutlinedButton(
                      key: ValueKey(
                        'bridge-profile-mark-last-used:${profile.name}',
                      ),
                      onPressed: () {
                        widget.settings.markBridgeProfileAsLastUsed(
                          profile.name,
                        );
                        setState(() {});
                      },
                      child: Text(_l10n.t(AppStringKey.profileHistoryAction)),
                    ),
                    OutlinedButton(
                      key: ValueKey('bridge-profile-rename:${profile.name}'),
                      onPressed: () => _rename(profile),
                      child: Text(_l10n.t(AppStringKey.profileEditAction)),
                    ),
                    OutlinedButton(
                      key: ValueKey('bridge-profile-delete:${profile.name}'),
                      onPressed: () => _delete(profile),
                      // The danger action: outlined in the error color.
                      style: OutlinedButton.styleFrom(
                        foregroundColor: scheme.error,
                        side: BorderSide(color: scheme.error),
                      ),
                      child: Text(_l10n.t(AppStringKey.profileDelete)),
                    ),
                  ],
                ),
              ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: mockupSpacing),
            child: Divider(
              height: 1,
              thickness: 1,
              color: scheme.outlineVariant,
            ),
          ),
          // The field idiom: label above, outlined box (the mockup).
          SettingsField(
            label: _l10n.t(AppStringKey.profileNameFieldLabel),
            child: TextField(
              key: const ValueKey('bridge-profile-name-field'),
              controller: _nameController,
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: settingsFieldFill(context),
                border: settingsFieldBorder(context),
                enabledBorder: settingsFieldBorder(context),
                focusedBorder: settingsFieldBorder(context),
              ),
            ),
          ),
          const SizedBox(height: mockupSpacing),
          SettingsField(
            label: _l10n.t(AppStringKey.profileUrlFieldLabel),
            child: TextField(
              key: const ValueKey('bridge-profile-url-field'),
              controller: _urlController,
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: settingsFieldFill(context),
                border: settingsFieldBorder(context),
                enabledBorder: settingsFieldBorder(context),
                focusedBorder: settingsFieldBorder(context),
                helperMaxLines: 4,
                helperText: _l10n.t(AppStringKey.profileUrlHelper),
              ),
            ),
          ),
          const SizedBox(height: mockupSpacing),
          FilledButton(
            key: const ValueKey('bridge-profile-add'),
            onPressed: _add,
            child: Text(_l10n.t(AppStringKey.profileAdd)),
          ),
        ],
      ),
    );
  }
}
