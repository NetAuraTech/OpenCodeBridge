/// The preset's repeated apt rows (issue #902): one row per entry — a text
/// field with an "×" remove button at its end — stacked vertically, with an
/// **Add** button below the rows appending an empty row. Both preset
/// surfaces carry their free apt lists (**packages**, **sources**) through
/// this one widget — a single implementation, not two copies: the
/// single-line comma-separated field it replaces (#866's idiom) hid the
/// list's structure, made a typo a rewrite of the whole line, and offered
/// no per-entry removal.
///
/// The rows are the field's own state: **create starts with one empty row**,
/// **edit pre-fills one row per existing entry** (the form's
/// `existing.packages` / `existing.sources`); rows are removable down to
/// zero — the Add button remains. The widget exposes the **raw rows**
/// ([PresetRowsFieldState.values]: each row's current text, untrimmed, in
/// render order) through the [GlobalKey] its surface holds; the SUBMIT drops
/// trim-empty rows — today's trim/empty-drop rule, applied per row — so the
/// wire shape is unchanged (`createPreset` / `editPreset` keep taking flat
/// lists).
///
/// The content rules stay where they are — the bridge validates the
/// descriptor authoritatively: the sources' strict https deb/deb-src shape
/// (#850's contract, consumed by the build per #891) and the packages'
/// free-apt-token rule. The rows change the input shape, not the
/// vocabulary, and the validation messaging stays per entry as today.
///
/// Client half only (ADR-0010): an orbs presentation widget adopted by the
/// image-presets form dialog and by the wizard's composition section (#901
/// gates that section to the new pick — the rows live inside it, and the
/// wizard's preview reads the raw rows on every rebuild).
library;

import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';

/// The repeated apt rows of one preset list (packages or sources): the
/// section heading (the existing `presetPackages` / `presetSources` words
/// stay the heading above the rows), one row per entry — a text field plus
/// its "×" remove button — and the Add button below appending an empty row.
class PresetRowsField extends StatefulWidget {
  const PresetRowsField({
    super.key,
    required this.l10n,
    required this.heading,
    required this.initialValues,
    required this.rowKeyPrefix,
    this.onChanged,
  });

  /// The locale the rows render in — the surfaces resolve it like every
  /// other presentation widget (the app settings' choice).
  final AppLocalizations l10n;

  /// The section heading's key: the existing `presetPackages` /
  /// `presetSources` words stay as the heading above the rows.
  final AppStringKey heading;

  /// The rows the field pre-fills — one per existing entry (the form's edit
  /// flow, `existing.packages` / `existing.sources`). Empty — the create
  /// flow, or an edit whose list is empty — starts with one empty row.
  final List<String> initialValues;

  /// The ValueKey prefix of the rendered controls: each row's field is
  /// `<prefix>-row-<index>`, its remove button `<prefix>-remove-<index>`,
  /// the Add button `<prefix>-add`.
  final String rowKeyPrefix;

  /// Fires on every mutation — a row's text change, an added row, a removed
  /// row — so a surface that reads the rows live rebuilds: the wizard's
  /// preview (#870's live summary). Optional: the form dialog reads the rows
  /// only at submit.
  final VoidCallback? onChanged;

  @override
  PresetRowsFieldState createState() => PresetRowsFieldState();
}

/// The rows field's state: the row controllers, and the raw-values read the
/// submitting surfaces take through the widget's [GlobalKey] (the form's
/// submit, the wizard's preview and confirm).
class PresetRowsFieldState extends State<PresetRowsField> {
  late final List<TextEditingController> _rows;

  /// The raw rows: each row's current text, **untrimmed**, in render order.
  /// The SUBMIT drops trim-empty rows (the surfaces' mapping — today's
  /// trim/empty-drop rule applied per row); the wire shape is unchanged.
  List<String> get values => [for (final row in _rows) row.text];

  @override
  void initState() {
    super.initState();
    _rows = [
      for (final value in widget.initialValues)
        TextEditingController(text: value),
      // One empty row to start: the create flow, and an edit whose list is
      // empty (rows are removable down to zero either way).
      if (widget.initialValues.isEmpty) TextEditingController(),
    ];
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  /// Appends an empty row (the Add button below the rows).
  void _addRow() {
    setState(() => _rows.add(TextEditingController()));
    widget.onChanged?.call();
  }

  /// Removes the row at [index] — rows go down to zero, the Add button
  /// remains. The removed controller disposes with its row: the row's field
  /// unmounts on this rebuild, and the notifier seam allows
  /// `removeListener` on a disposed instance, so the unmount cleans up
  /// without touching a live controller.
  void _removeRow(int index) {
    setState(() => _rows.removeAt(index).dispose());
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.t(widget.heading),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < _rows.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  key: ValueKey('${widget.rowKeyPrefix}-row-$i'),
                  controller: _rows[i],
                  textCapitalization: TextCapitalization.none,
                  autocorrect: false,
                  onChanged: (_) => widget.onChanged?.call(),
                ),
              ),
              IconButton(
                key: ValueKey('${widget.rowKeyPrefix}-remove-$i'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18),
                tooltip: l10n.t(AppStringKey.presetRowsRemove),
                onPressed: () => _removeRow(i),
              ),
            ],
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: ValueKey('${widget.rowKeyPrefix}-add'),
            onPressed: _addRow,
            child: Text(l10n.t(AppStringKey.presetRowsAdd)),
          ),
        ),
      ],
    );
  }
}
