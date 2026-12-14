/// The opencode wire codec (issue #622, spec #617 finding F4): the pure
/// decode of the opencode service's message, tool-call, and question-form
/// shapes — raw JSON in, the existing contract types out.
///
/// This is the part of the old HTTP client that churns every time opencode
/// moves a field. It was interleaved with request-building in the client; it
/// lives here alone now: no transport, no mutable state, no dependency on
/// the client (or on any service). A field rename is a one-file change with
/// unit tests at fixture speed — no socket, no server.
///
/// The decode is behavior-preserving: the same service rows decode to the
/// same [SessionMessage]s and [QuestionForm]s the client used to compose.
/// The tool-state patch/answers ride the model's one tool-state decoder
/// ([ToolCall.fromToolState], issue #285), so the history path (this module)
/// and the live events path keep sharing the same decode.
library;

import '../../../sessions/model/message.dart';
import '../../../sessions/model/question.dart';
import '../../../sessions/model/session_detail.dart';

/// One service history item (a `Session.Message.Info` row of the
/// `GET /api/session/{id}/message` pages) to its [SessionMessage] contract.
/// Returns `null` for the non-conversational kinds the structured view does
/// not render (system, synthetic, shell, …).
SessionMessage? sessionMessageFromItem(Map<String, Object?> item) {
  final type = item['type'] as String?;
  final id = item['id'] is String ? item['id'] as String : null;
  if (type == 'user') {
    final text = item['text'] is String ? item['text'] as String : null;
    return SessionMessage(
      id: id,
      role: 'user',
      text: text,
      created: messageCreated(item),
    );
  }
  if (type == 'idle') {
    // The marker closing a turn (issue #121): the turn-stats window walks
    // back to it. It carries no content, but it carries the turn verdict
    // (`outcome`) and, for a failed turn, the failure (issue #155) — the
    // probe found the terminal error on the idle row (no assistant row) for
    // the non-retryable failure.
    return SessionMessage(
      id: id,
      role: 'idle',
      outcome: item['outcome'] is String ? item['outcome'] as String : null,
      error: item['error'] is Map<String, Object?>
          ? StructuredError.fromJson(item['error'])
          : null,
    );
  }
  if (type == 'compaction') {
    // The item's `summary` is the text the compaction wrote; a running
    // compaction carries none yet. Its `tokens` describe the summary
    // model call, not the session's context, so no contextTokens here.
    final summary = item['summary'] is String
        ? item['summary'] as String
        : null;
    return SessionMessage(
      id: id,
      role: 'compaction',
      text: summary,
      created: messageCreated(item),
    );
  }
  if (type != 'assistant') return null;
  final content = item['content'];
  final texts = <String>[];
  final reasonings = <String>[];
  final tools = <ToolCall>[];
  if (content is List) {
    for (final part in content) {
      if (part is! Map<String, Object?>) continue;
      final partType = part['type'] as String?;
      final t = part['text'] is String ? part['text'] as String : '';
      if (partType == 'text') {
        if (t.isNotEmpty) texts.add(t);
      } else if (partType == 'reasoning') {
        if (t.isNotEmpty) reasonings.add(t);
      } else if (partType == 'tool') {
        tools.add(toolCallFromPart(part));
      }
    }
  }
  return SessionMessage(
    id: id,
    role: 'assistant',
    text: texts.isEmpty ? null : texts.join('\n'),
    reasoning: reasonings.isEmpty ? null : reasonings.join('\n'),
    contextTokens: TokenUsage.contextTokensFrom(item['tokens']),
    tools: tools,
    created: messageCreated(item),
    streamed: messageTime(item, 'streamed'),
    completed: messageTime(item, 'completed'),
    outputTokens: tokenField(item['tokens'], 'output'),
    reasoningTokens: tokenField(item['tokens'], 'reasoning'),
    // The service's retry / terminal-failure facts, carried field-for-field
    // (issue #155): the in-flight provider retry and the terminal error
    // (never both set on one message).
    retry: item['retry'] is Map<String, Object?>
        ? MessageRetry.fromJson(item['retry'])
        : null,
    error: item['error'] is Map<String, Object?>
        ? StructuredError.fromJson(item['error'])
        : null,
  );
}

/// Chronological order for the history items: the service's
/// `time.created`, the id (a time-stamped id) breaking ties.
int messageOrder(Object? a, Object? b) {
  final ta = messageCreated(a);
  final tb = messageCreated(b);
  if (ta != null && tb != null && ta != tb) return ta.compareTo(tb);
  final sa = a is Map<String, Object?> && a['id'] is String
      ? a['id'] as String
      : '';
  final sb = b is Map<String, Object?> && b['id'] is String
      ? b['id'] as String
      : '';
  return sa.compareTo(sb);
}

/// One history item's `time.created`, or `null` when the item carries none.
int? messageCreated(Object? item) {
  final map = item is Map<String, Object?> ? item : null;
  return messageTime(map, 'created');
}

/// One of an item's `time` timestamps (`created`, `streamed`,
/// `completed`), or `null` when the service carries none.
int? messageTime(Map<String, Object?>? item, String field) {
  final time = item?['time'];
  return time is Map<String, Object?> ? (time[field] as num?)?.toInt() : null;
}

/// One field of the service's `TokenUsage.Info`, or `null` when the item
/// carries no tokens (the field's absence and a zero token count are
/// distinct: a step without tokens cannot feed the turn's throughput).
int? tokenField(Object? json, String field) {
  final map = json is Map<String, Object?> ? json : null;
  return (map?[field] as num?)?.toInt();
}

/// One assistant tool part (the service's `Session.Message.Assistant.Tool`)
/// flattens to a contract [ToolCall]; the error text is the structured
/// error's `message`. The tool-state patch/answers are decoded by the
/// model's one tool-state decoder ([ToolCall.fromToolState], issue #285), so
/// the history path and the live events path share the same decode.
ToolCall toolCallFromPart(Map<String, Object?> part) {
  final state = part['state'] is Map<String, Object?>
      ? part['state'] as Map<String, Object?>
      : const <String, Object?>{};
  final status = state['status'] as String? ?? '';
  String? error;
  if (status == 'error') {
    final e = state['error'];
    if (e is Map<String, Object?> && e['message'] is String) {
      error = e['message'] as String;
    }
  }
  final name = part['name'] as String? ?? '';
  return ToolCall(
    id: part['id'] is String ? part['id'] as String : null,
    name: name,
    status: status,
    input: state['input'],
    error: error,
    // The service's unified diff (or, for a `write` which the service
    // returns only as the file's content, the synthesized "new file" diff).
    patch:
        ToolCall.patchFrom(state) ??
        (name == 'write' ? ToolCall.writePatch(state['input']) : null),
    answers: ToolCall.answersFromState(state),
  );
}

// The structured view's question forms (issue #50): the agent's `question`
// tool surfaces its questions as service forms with
// `metadata.kind == "question"`. The bridge filters those forms, hides the
// service's internal `q0`/`q1` field keys, and rebuilds them on answer —
// the app only ever sees per-question answers in the form's field order.

/// Whether a service form map is one of the agent's question forms (its
/// `metadata.kind == "question"`): the filter the pending-forms read keeps,
/// over the raw form list.
bool isQuestionForm(Map<String, Object?> form) {
  final metadata = form['metadata'];
  return metadata is Map<String, Object?> && metadata['kind'] == 'question';
}

/// One question form (the service's form map) to its [QuestionForm]
/// contract: the questions are the form's `fields`, in field order.
QuestionForm questionFormFrom(Map<String, Object?> form) {
  final rawFields = form['fields'];
  final fields = <Map<String, Object?>>[
    if (rawFields is List)
      for (final f in rawFields)
        if (f is Map<String, Object?>) f,
  ];
  return QuestionForm(
    id: form['id'] as String? ?? '',
    title: form['title'] is String && (form['title'] as String).isNotEmpty
        ? form['title'] as String
        : 'Questions',
    questions: [for (final f in fields) questionFrom(f)],
  );
}

/// One form field (the service's field map) to its [Question] contract, with
/// the internal `q${i}` key hidden.
Question questionFrom(Map<String, Object?> field) {
  final rawOptions = field['options'];
  final options = <QuestionOption>[
    if (rawOptions is List)
      for (final o in rawOptions)
        if (o is Map<String, Object?>)
          QuestionOption(
            label: o['label'] is String ? o['label'] as String : '',
            description: o['description'] is String
                ? o['description'] as String
                : null,
          ),
  ];
  return Question(
    header: field['title'] as String? ?? '',
    question: field['description'] as String? ?? '',
    multiple: field['type'] == 'multiselect',
    custom: field['custom'] == true,
    options: options,
  );
}

/// The service's `answer` record for a form: [answers] (one entry per
/// question, in the form's field order) mapped back onto the form's `q0`/
/// `q1` field keys. A multiselect field takes its entry's list; a string
/// field takes the first selected label, or `''` when the question left no
/// option selected. A missing entry is treated as an empty selection.
Map<String, Object?> questionAnswerRecord(
  List<Map<String, Object?>> fields,
  List<List<String>> answers,
) {
  final record = <String, Object?>{};
  for (var i = 0; i < fields.length; i++) {
    final field = fields[i];
    final key = field['key'] is String ? field['key'] as String : 'q$i';
    final selected = i < answers.length ? answers[i] : const <String>[];
    if (field['type'] == 'multiselect') {
      record[key] = [for (final label in selected) label];
    } else {
      record[key] = selected.isNotEmpty ? selected.first : '';
    }
  }
  return record;
}
