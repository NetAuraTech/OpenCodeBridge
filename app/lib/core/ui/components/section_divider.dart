import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// The app's section divider (issue #926): the hairline rule between rows and
/// sections, breathing at the app's gap unit ([mockupSpacing]) — the one
/// rhythm every gap in the app carries. It replaces the copy-paste the
/// surfaces drew by hand: the `Padding` at the gap unit around a
/// `Divider` at the hairline weight in the outline color.
class SectionDivider extends StatelessWidget {
  const SectionDivider({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: mockupSpacing),
    child: Divider(
      height: 1,
      thickness: 1,
      color: Theme.of(context).colorScheme.outlineVariant,
    ),
  );
}
