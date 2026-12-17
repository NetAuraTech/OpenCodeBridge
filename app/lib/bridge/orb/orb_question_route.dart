import 'dart:async';

import '../../sessions/model/event_frame.dart';
import '../../sessions/model/opencode_event_types.dart';
import '../core/http/event_connection.dart';
import 'orb_task_service.dart';

/// The bridge's `form.created` → orb question listener (issue #587): when an
/// orb's agent asks a question via the `question` tool, the calling session
/// (the one that dispatched the task via `orb_spawn`) is notified — the same
/// way it is notified when the task completes.
///
/// Only the `question`-kind forms notify (issue #662): the service emits
/// `form.created` for its own internal forms too — the websearch
/// provider-choice form (`metadata.kind: "websearch.provider"`) and MCP
/// elicitation prompts (`metadata.kind: "mcp-elicitation"`) — which are the
/// service's own business and must not reach the caller.
///
/// A downstream connection on the event hub (a connection on the stream the
/// hub ingests — no second upstream subscription, ADR-0001's
/// one-subscription rule), like the turn tracker and the step speed feed. On
/// every `form.created` event it checks whether the event's session matches a
/// running orb task; if so it calls [OrbTaskService.handleQuestionAsked],
/// which pushes to the caller and injects the question into the caller's
/// session (the same `_pushCompletion` shape, "question asked" instead of
/// "task done").
///
/// The task service is read through a lazy closure, never a direct reference:
/// the bridge may not have built it at start (no host service descriptor),
/// and the completion watcher's re-arm (issue #211) builds it later — a
/// direct reference would miss the re-armed instance (the same reason the
/// route table reads the live `_tasks` per request).
class OrbQuestionRoute implements EventConnection {
  OrbQuestionRoute(this._tasksOf);

  final OrbTaskService? Function() _tasksOf;

  final Completer<void> _done = Completer<void>();

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> write(String rawPayload) async {
    // Parse and filter first: an unrelated event (the hub fans out every
    // event to every connection) never resolves the task service.
    final event = parseEventFrame(rawPayload);
    if (event == null) return;
    if (event.type != OpencodeEventType.formCreated) return;

    // The kind filter (issue #662): only the agent's `question` tool forms
    // notify. The form payload nests the form under `data.form`, and the
    // kind lives at `form.metadata.kind` — the internal forms (the websearch
    // provider choice, MCP elicitation) carry their own kinds and are the
    // service's own business.
    final form = event.data['form'];
    if (form is! Map<String, Object?>) return;
    final metadata = form['metadata'];
    if (metadata is! Map<String, Object?> || metadata['kind'] != 'question') {
      return;
    }

    final tasks = _tasksOf();
    if (tasks == null) return;

    // The session id resolves from `data.form.sessionID` for form events.
    final session = event.sessionId;
    if (session == null) return;

    // The pending question form's id (issue #726): the form payload nests it
    // under `data.form.id` — the same id the sessions answer endpoint and the
    // `orb_answer_question` tool take as `form_id`. A payload without it
    // (a trimmed fixture) notifies as before; the id rides only when present.
    final formId = _extractFormId(event.data);

    // The question text, defensively: the form's fields carry the questions
    // (each a `description`), falling back to the form's title — a fixture or
    // a trimmed payload without either still notifies (the task service
    // summarises it as a question asked).
    final question = _extractQuestion(event.data);

    // Notify the calling session (a best-effort push + injection — a failure
    // here never breaks the event fan-out).
    try {
      await tasks.handleQuestionAsked(
        session: session,
        formId: formId,
        question: question ?? 'a question',
      );
    } catch (_) {
      // The notification is best-effort: a task that already settled between
      // the event and the lookup, or a failing notify seam, must not surface
      // into the hub's write.
    }
  }

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  /// Extract the question text from the `form.created` event payload.
  ///
  /// The form payload nests the session under `data.form`, and the questions
  /// are the form's `fields` array. Each field has a `description` (the
  /// question text) and a `title` (the header). This method extracts the
  /// first question's description, or falls back to the form's title.
  String? _extractQuestion(Map<String, Object?> data) {
    final form = data['form'];
    if (form is! Map<String, Object?>) return null;

    // Try the fields (the questions) first.
    final fields = form['fields'];
    if (fields is List) {
      for (final field in fields) {
        if (field is Map<String, Object?>) {
          final description = field['description'];
          if (description is String && description.isNotEmpty) {
            return description;
          }
        }
      }
    }

    // Fall back to the form's title.
    final title = form['title'];
    if (title is String && title.isNotEmpty) {
      return title;
    }

    return null;
  }

  /// The pending form's id from the `form.created` event payload (issue
  /// #726): the form nests under `data.form` and carries its service-assigned
  /// `id` there (`frm_…`) — the same id the sessions answer endpoint and the
  /// `orb_answer_question` tool take as `form_id`. `null` when the payload
  /// carries none (a trimmed fixture): the notification still fires, the id
  /// simply is not named.
  String? _extractFormId(Map<String, Object?> data) {
    final form = data['form'];
    if (form is! Map<String, Object?>) return null;
    final id = form['id'];
    if (id is String && id.isNotEmpty) return id;
    return null;
  }
}
