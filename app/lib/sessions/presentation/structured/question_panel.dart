import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';
import '../../../core/ui/theme.dart';
import '../../model/question.dart';

/// The TUI-style question panel for the agent's `question` tool (issue #50).
/// One card per pending [QuestionForm], each rendering its questions in the
/// form's field order. The service's internal `q0`/`q1` field keys never
/// appear here — the panel collects the answers per question (the selected
/// option labels, or a typed free text) and hands them to [onSubmit] in the
/// form's order.
///
/// A multi-question form walks its questions one at a time (a tab per
/// question, Next / Back between them) and ends on a recap of the answers
/// before the Submit; a single-question form submits it directly. Enter in
/// the free-text field does the same as the card's primary button: the next
/// question, or the submission on the last one.
///
/// Mirrors [PermissionBanner] (spec §6): kept live by the `form.created` /
/// `form.replied` / `form.cancelled` events. The structured view places it in
/// the chat region's layout flow, between the chat list and the prompt bar
/// (issue #205): it occupies its own space and the list shrinks from the
/// bottom to make room, rather than floating over the list. The TUI semantics
/// are kept — the prompts sit above the input bar; the anchor is the prompt
/// bar, not the page.
class QuestionPanel extends StatelessWidget {
  const QuestionPanel({
    super.key,
    required this.pending,
    required this.onSubmit,
    required this.onDismiss,
    this.busyId,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// The forms awaiting an answer (or a dismissal); empty renders nothing.
  final List<QuestionForm> pending;

  /// Submit the answers to [form] (one entry per question, in the form's
  /// field order).
  final Future<void> Function(QuestionForm form, List<List<String>> answers)
  onSubmit;

  /// Dismiss [form] (the agent continues without an answer).
  final Future<void> Function(QuestionForm form) onDismiss;

  /// The form with an action in flight: its card shows progress instead of
  /// the Submit / Dismiss buttons.
  final String? busyId;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    if (pending.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('question-banner'),
      margin: const EdgeInsets.fromLTRB(
        2 * mockupPadding,
        mockupSpacing,
        2 * mockupPadding,
        mockupSpacing,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final form in pending)
            _QuestionFormCard(
              l10n: l10n,
              key: ValueKey('question-row-${form.id}'),
              form: form,
              busy: busyId == form.id,
              onSubmit: (answers) => onSubmit(form, answers),
              onDismiss: () => onDismiss(form),
            ),
        ],
      ),
    );
  }
}

class _QuestionFormCard extends StatefulWidget {
  const _QuestionFormCard({
    super.key,
    required this.form,
    required this.busy,
    required this.onSubmit,
    required this.onDismiss,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final QuestionForm form;
  final bool busy;
  final void Function(List<List<String>> answers) onSubmit;
  final VoidCallback onDismiss;

  final AppLocalizations l10n;

  @override
  State<_QuestionFormCard> createState() => _QuestionFormCardState();
}

class _QuestionFormCardState extends State<_QuestionFormCard> {
  /// The visible question when the form has more than one (a tab per
  /// question, Android/touch friendly); `questions.length` is the recap
  /// screen. `0` when the form is a single question.
  int _tab = 0;

  /// Per question, the selected option labels: a single selection for a
  /// single-select question, an accumulating set for a multiple-select one.
  late List<Set<String>> _selections;

  /// Per question, the free-text controller (used only for `custom`
  /// questions); index-aligned with [widget.form.questions].
  late List<TextEditingController> _controllers;

  @override
  void initState() {
    super.initState();
    final questions = widget.form.questions;
    _selections = [for (var i = 0; i < questions.length; i++) <String>{}];
    _controllers = [
      for (var i = 0; i < questions.length; i++) TextEditingController(),
    ];
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _select(int i, String label) {
    if (widget.busy) return;
    setState(() {
      if (widget.form.questions[i].multiple) {
        final set = _selections[i];
        if (set.contains(label)) {
          set.remove(label);
        } else {
          set.add(label);
        }
      } else {
        _selections[i] = {label};
      }
    });
  }

  /// What Enter in the free-text field does: the same as the card's primary
  /// button — the next question when one follows, the form's submission on
  /// the last question (or the only one).
  void _onTextSubmitted() {
    if (widget.busy) return;
    if (_tab < widget.form.questions.length - 1) {
      setState(() => _tab++);
    } else {
      widget.onSubmit(_answers());
    }
  }

  /// The form's answers, one entry per question in field order. A
  /// single-select question answers with its free text when present (custom),
  /// else its selected option, else nothing; a multiple-select question
  /// answers with its selected option labels (option order) plus its free
  /// text when present.
  List<List<String>> _answers() {
    final answers = <List<String>>[];
    final questions = widget.form.questions;
    for (var i = 0; i < questions.length; i++) {
      final q = questions[i];
      final free = q.custom ? _controllers[i].text.trim() : '';
      if (q.multiple) {
        final labels = <String>[
          for (final o in q.options)
            if (_selections[i].contains(o.label)) o.label,
        ];
        if (q.custom && free.isNotEmpty) labels.add(free);
        answers.add(labels);
      } else if (free.isNotEmpty) {
        answers.add([free]);
      } else if (_selections[i].isNotEmpty) {
        answers.add([_selections[i].first]);
      } else {
        answers.add(const <String>[]);
      }
    }
    return answers;
  }

  /// The recap screen, shown instead of the questions when a multi-question
  /// form reaches its end: it lists every answer and carries the Submit.
  bool get _recap =>
      widget.form.questions.length > 1 && _tab == widget.form.questions.length;

  /// The answer of question [i] as the recap displays it: the selected
  /// option labels (option order) plus the free text, joined by a comma;
  /// `null` when the question is left blank.
  String? _recapAnswer(int i) {
    final q = widget.form.questions[i];
    final free = q.custom ? _controllers[i].text.trim() : '';
    if (q.multiple) {
      final parts = <String>[
        for (final o in q.options)
          if (_selections[i].contains(o.label)) o.label,
      ];
      if (q.custom && free.isNotEmpty) parts.add(free);
      return parts.isEmpty ? null : parts.join(', ');
    }
    if (free.isNotEmpty) return free;
    if (_selections[i].isNotEmpty) return _selections[i].first;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final questions = widget.form.questions;
    final title = widget.form.title.isNotEmpty
        ? widget.form.title
        : (questions.isNotEmpty
              ? questions.first.header
              : widget.l10n.t(AppStringKey.question));
    final multi = questions.length > 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (multi) ...[
            _TabStrip(
              labels: [
                for (var i = 0; i < questions.length; i++)
                  questions[i].header.isNotEmpty
                      ? questions[i].header
                      : widget.l10n.fmt(AppStringKey.questionNumber, {
                          'number': i + 1,
                        }),
              ],
              selected: _recap ? -1 : _tab,
              enabled: !widget.busy,
              onSelect: (i) => setState(() => _tab = i),
            ),
            const SizedBox(height: mockupSpacing),
          ],
          if (_recap)
            _RecapColumn(
              l10n: widget.l10n,
              formId: widget.form.id,
              questions: questions,
              answers: [
                for (var i = 0; i < questions.length; i++) _recapAnswer(i),
              ],
              onEdit: (i) => setState(() => _tab = i),
            )
          else
            _QuestionBody(
              l10n: widget.l10n,
              question: questions[_tab],
              index: _tab,
              formId: widget.form.id,
              selections: _selections[_tab],
              controller: _controllers[_tab],
              enabled: !widget.busy,
              onSelect: (label) => _select(_tab, label),
              onTextSubmitted: _onTextSubmitted,
            ),
          Row(
            children: [
              if (widget.form.title.isNotEmpty && questions.isNotEmpty)
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              const Spacer(),
              if (widget.busy)
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else ...[
                TextButton(
                  key: ValueKey('question-dismiss-${widget.form.id}'),
                  onPressed: widget.onDismiss,
                  child: Text(widget.l10n.t(AppStringKey.dismiss)),
                ),
                if (multi) ...[
                  if (_tab > 0)
                    TextButton(
                      key: ValueKey('question-back-${widget.form.id}'),
                      onPressed: () => setState(() => _tab--),
                      child: Text(widget.l10n.t(AppStringKey.back)),
                    ),
                  if (_recap)
                    FilledButton(
                      key: ValueKey('question-submit-${widget.form.id}'),
                      onPressed: () => widget.onSubmit(_answers()),
                      child: Text(widget.l10n.t(AppStringKey.submit)),
                    )
                  else
                    FilledButton(
                      key: ValueKey('question-next-${widget.form.id}'),
                      onPressed: () => setState(() => _tab++),
                      child: Text(widget.l10n.t(AppStringKey.next)),
                    ),
                ] else
                  FilledButton(
                    key: ValueKey('question-submit-${widget.form.id}'),
                    onPressed: () => widget.onSubmit(_answers()),
                    child: Text(widget.l10n.t(AppStringKey.submit)),
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({
    required this.labels,
    required this.selected,
    required this.enabled,
    required this.onSelect,
  });

  final List<String> labels;
  final int selected;
  final bool enabled;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: mockupSpacing,
      runSpacing: 4,
      children: [
        for (var i = 0; i < labels.length; i++)
          InkWell(
            key: ValueKey('question-tab-$i'),
            onTap: enabled ? () => onSelect(i) : null,
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: i == selected
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                labels[i],
                style: TextStyle(
                  fontWeight: i == selected ? FontWeight.w600 : FontWeight.w400,
                  color: i == selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _RecapColumn extends StatelessWidget {
  const _RecapColumn({
    required this.formId,
    required this.questions,
    required this.answers,
    required this.onEdit,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final String formId;
  final List<Question> questions;
  final List<String?> answers;
  final ValueChanged<int> onEdit;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.t(AppStringKey.recap),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: mockupSpacing),
        for (var i = 0; i < questions.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: InkWell(
              key: ValueKey('question-recap-$formId-$i'),
              onTap: () => onEdit(i),
              borderRadius: BorderRadius.circular(6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    questions[i].header.isNotEmpty
                        ? questions[i].header
                        : l10n.fmt(AppStringKey.questionNumber, {
                            'number': i + 1,
                          }),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    answers[i] ?? '—',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _QuestionBody extends StatelessWidget {
  const _QuestionBody({
    required this.question,
    required this.index,
    required this.formId,
    required this.selections,
    required this.controller,
    required this.enabled,
    required this.onSelect,
    required this.onTextSubmitted,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final Question question;
  final int index;
  final String formId;
  final Set<String> selections;
  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String> onSelect;
  final VoidCallback onTextSubmitted;

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (question.question.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              question.question,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        for (var j = 0; j < question.options.length; j++)
          _OptionRow(
            key: ValueKey('question-option-$formId-$index-$j'),
            option: question.options[j],
            selected: selections.contains(question.options[j].label),
            enabled: enabled,
            onTap: () => onSelect(question.options[j].label),
          ),
        if (question.custom)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: TextField(
              key: ValueKey('question-text-$formId-$index'),
              controller: controller,
              enabled: enabled,
              maxLines: 1,
              // Enter confirms like the primary button: next question, or
              // submit on the last one. The keyboard action is the platform's
              // submit action (Done / Go), not a line break — a multi-line
              // answer stays a no-go here (maxLines: 1).
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => onTextSubmitted(),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.t(AppStringKey.orTypeAnswer),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
      ],
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.option,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final QuestionOption option;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 20,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(option.label),
                  if (option.description != null &&
                      (option.description!.isNotEmpty))
                    Text(
                      option.description!,
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
