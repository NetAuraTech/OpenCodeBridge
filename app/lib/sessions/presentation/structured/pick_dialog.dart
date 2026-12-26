// The structured view's the menu's picker dialog (models, agents, variants, skills, connect): a title,
// a search field (keyed structured-pick-search) that live-filters the rows by
// label and hint, and the filtered rows. A row tap or Enter on the search field
// resolves the item; closing the dialog resolves null.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _PickDialog - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';

/// The menu's picker dialog (models, agents, variants, skills, connect): a
/// title, a search field (keyed `structured-pick-search`) that live-filters
/// the rows by label and hint, and the filtered rows. A row tap or Enter on
/// the search field (picking the first filtered row) resolves the item;
/// closing the dialog resolves `null`.
class PickDialog<T extends Object> extends StatefulWidget {
  const PickDialog({
    super.key,
    required this.title,
    required this.items,
    required this.label,
    this.hint,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final String title;
  final List<T> items;
  final String Function(T item) label;

  /// The row's secondary line (e.g. the model's provider), or `null`.
  final String? Function(T item)? hint;
  final AppLocalizations l10n;

  @override
  State<PickDialog<T>> createState() => PickDialogState<T>();
}

class PickDialogState<T extends Object> extends State<PickDialog<T>> {
  late final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _search.addListener(_searchChanged);
  }

  @override
  void dispose() {
    _search.removeListener(_searchChanged);
    _search.dispose();
    super.dispose();
  }

  void _searchChanged() => setState(() {});

  /// The rows matching the search: the label or the hint contains the query
  /// (case-insensitive); an empty query matches every row.
  List<T> get _filtered {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return widget.items;
    return [
      for (final item in widget.items)
        if (widget.label(item).toLowerCase().contains(query) ||
            (widget.hint?.call(item) ?? '').toLowerCase().contains(query))
          item,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('structured-pick-search'),
              controller: _search,
              autofocus: true,
              decoration: InputDecoration(
                hintText: widget.l10n.t(AppStringKey.pickSearch),
              ),
              onSubmitted: (_) {
                if (filtered.isNotEmpty) {
                  Navigator.of(context).pop(filtered.first);
                }
              },
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(widget.l10n.t(AppStringKey.noMatch)),
                      )
                    else
                      for (final item in filtered)
                        Builder(
                          builder: (itemContext) {
                            final sub = widget.hint?.call(item);
                            return ListTile(
                              dense: true,
                              title: Text(widget.label(item)),
                              subtitle: (sub == null || sub.isEmpty)
                                  ? null
                                  : Text(sub),
                              onTap: () => Navigator.of(itemContext).pop(item),
                            );
                          },
                        ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
