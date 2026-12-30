/// The image preset create/edit form dialog (spec #846, issue #866): the
/// composition fields over the same wire shape the agent's `orb_presets`
/// tool writes — the name (the globally-unique reference key, read-only in
/// edit: the edit is a full replacement with no rename) and the four pick
/// lists as comma-separated tokens (the Catalogue toolchains and services
/// the image picks, the free apt packages and sources on top; GLOSSARY:
/// Image preset, Catalogue, Toolchain).
///
/// The dialog submits through the tab-scoped [orbPresetsProvider]'s
/// notifier — the repository behind it is the app-level [orbsProvider], the
/// same bridge API the tool writes from — and pops with the action's
/// snackbar message (the success names the preset, a refusal its named
/// cause); the section shows it. The bridge half stays plain Dart and
/// validates the descriptor authoritatively: the refusals (`preset_name_taken`,
/// `invalid_preset`, `toolchain_unknown`, `preset_not_found`) arrive as the
/// notifier's message.
///
/// Riverpod (ADR-0011): the client half's form — the locale comes from the
/// app settings, the mutation from the tab-scoped notifier.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../model/orb_preset.dart';
import '../orbs_providers.dart';

class PresetFormDialog extends ConsumerStatefulWidget {
  const PresetFormDialog({super.key, this.existing});

  /// The preset being edited; `null` is the create flow. Edit replaces the
  /// descriptor whole under the immutable name (the name is the reference
  /// key — no rename).
  final OrbPresetRecord? existing;

  @override
  ConsumerState<PresetFormDialog> createState() => _PresetFormDialogState();
}

class _PresetFormDialogState extends ConsumerState<PresetFormDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _toolchains;
  late final TextEditingController _services;
  late final TextEditingController _packages;
  late final TextEditingController _sources;

  /// True while the write is in flight: submit and close are disabled and
  /// the submit carries the busy label.
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _toolchains = TextEditingController(text: _csv(existing?.toolchains));
    _services = TextEditingController(text: _csv(existing?.services));
    _packages = TextEditingController(text: _csv(existing?.packages));
    _sources = TextEditingController(text: _csv(existing?.sources));
  }

  @override
  void dispose() {
    _name.dispose();
    _toolchains.dispose();
    _services.dispose();
    _packages.dispose();
    _sources.dispose();
    super.dispose();
  }

  /// The pick lists pre-fill as comma-separated tokens (the wire shape's
  /// flat lists, edited inline).
  static String _csv(List<String>? values) =>
      values == null || values.isEmpty ? '' : values.join(', ');

  /// The comma-separated field back to the wire's flat list: trimmed, empty
  /// tokens dropped.
  static List<String> _parseCsv(String value) => [
    for (final part in value.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  Future<void> _submit() async {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    setState(() => _busy = true);
    final existing = widget.existing;
    final name = _name.text.trim();
    final toolchains = _parseCsv(_toolchains.text);
    final services = _parseCsv(_services.text);
    final packages = _parseCsv(_packages.text);
    final sources = _parseCsv(_sources.text);
    final notifier = ref.read(orbPresetsProvider.notifier);
    final result = existing == null
        ? await notifier.createPreset(
            name: name,
            toolchains: toolchains,
            services: services,
            packages: packages,
            sources: sources,
          )
        : await notifier.editPreset(
            name: name,
            toolchains: toolchains,
            services: services,
            packages: packages,
            sources: sources,
          );
    if (!mounted) return;
    Navigator.of(context).pop(result.message);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final editing = widget.existing != null;
    return Dialog(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    editing
                        ? l10n.t(AppStringKey.editPresetTitle)
                        : l10n.t(AppStringKey.newImagePreset),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    key: const ValueKey('preset-name-field'),
                    controller: _name,
                    readOnly: editing,
                    textCapitalization: TextCapitalization.none,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: l10n.t(AppStringKey.presetName),
                    ),
                    validator: (value) => (value ?? '').trim().isEmpty
                        ? l10n.t(AppStringKey.presetNameRequired)
                        : null,
                  ),
                  const SizedBox(height: 12),
                  _pickField(
                    l10n,
                    key: 'preset-toolchains-field',
                    controller: _toolchains,
                    label: l10n.t(AppStringKey.presetToolchains),
                  ),
                  _pickField(
                    l10n,
                    key: 'preset-services-field',
                    controller: _services,
                    label: l10n.t(AppStringKey.presetServices),
                  ),
                  _pickField(
                    l10n,
                    key: 'preset-packages-field',
                    controller: _packages,
                    label: l10n.t(AppStringKey.presetPackages),
                  ),
                  _pickField(
                    l10n,
                    key: 'preset-sources-field',
                    controller: _sources,
                    label: l10n.t(AppStringKey.presetSources),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        key: const ValueKey('preset-form-close'),
                        onPressed: _busy
                            ? null
                            : () => Navigator.of(context).pop(),
                        child: Text(l10n.t(AppStringKey.cancel)),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const ValueKey('preset-form-submit'),
                        onPressed: _busy ? null : _submit,
                        child: Text(
                          _busy
                              ? l10n.t(
                                  editing
                                      ? AppStringKey.presetSaving
                                      : AppStringKey.creating,
                                )
                              : l10n.t(
                                  editing
                                      ? AppStringKey.save
                                      : AppStringKey.create,
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One composition field: the wire's flat pick list, edited as
  /// comma-separated tokens.
  Widget _pickField(
    AppLocalizations l10n, {
    required String key,
    required TextEditingController controller,
    required String label,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        key: ValueKey(key),
        controller: controller,
        textCapitalization: TextCapitalization.none,
        autocorrect: false,
        decoration: InputDecoration(labelText: label),
      ),
    );
  }
}
