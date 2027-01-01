// The structured view's one tool call card (endpoint 6): the tool name, its state, its input, and its
// error when it failed - the content is the one derivation (ToolCardContent,
// issue #265), so the copy path and the card cannot drift.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _ToolCard - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:material_ui/material_ui.dart';

import '../../../core/ui/theme.dart';
import '../../model/message.dart';
import 'diff_view.dart';
import 'tool_card_content.dart';

/// One tool call card (endpoint 6): the tool name, its state, its input, and
/// its error when it failed. The card's content — the header, the patch
/// (path + diff), the question lines, the one-line input summary (or the raw
/// input), the error — is the one derivation ([ToolCardContent], issue
/// #265): the copy path renders the same values, so the two cannot drift.
/// The card keeps its own two gates over those values: the diff renders
/// while `tool.patch != null` (a hand-composed write without a state patch
/// shows its raw input here, while the copy shows the synthesized diff), and
/// the patch's path line needs no `isNotEmpty` check.
class ToolCard extends StatelessWidget {
  const ToolCard({super.key, required this.tool});

  final ToolCall tool;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = ToolCardContent.derive(tool);
    final questions = content.questions;
    final body = content.bodyText;
    final (icon, iconColor) = switch (tool.status) {
      'streaming' || 'running' => (Icons.pending, Colors.orange),
      'completed' => (Icons.check_circle, Colors.green),
      'error' => (Icons.error, scheme.error),
      _ => (Icons.build_outlined, scheme.outline),
    };
    return Container(
      key: ValueKey('tool-${tool.name}-${tool.status}'),
      margin: const EdgeInsets.only(left: 4, top: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: iconColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  content.header,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (tool.patch != null) ...[
            if (content.patchPath != null)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 24),
                child: Text(
                  content.patchPath!,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: scheme.outline,
                  ),
                ),
              ),
            // The file diff, like the terminal: the removed lines, the added
            // lines, and the context, in the TUI's diff colors.
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 24),
              child: DiffView(patch: content.patch!),
            ),
          ] else if (questions != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < questions.length; i++) ...[
                    Text(
                      questions[i].question,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    if (questions[i].answers != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2, left: 8),
                        child: Text(
                          questions[i].answers!.isEmpty
                              ? '—'
                              : questions[i].answers!.join(', '),
                          style: TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                            color: scheme.outline,
                          ),
                        ),
                      ),
                    if (i + 1 < questions.length)
                      const SizedBox(height: mockupSpacing),
                  ],
                ],
              ),
            )
          else if (body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 24),
              child: Text(
                body,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: scheme.outline,
                ),
              ),
            ),
          if (tool.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 24),
              child: Text(
                tool.error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ),
        ],
      ),
    );
  }
}
