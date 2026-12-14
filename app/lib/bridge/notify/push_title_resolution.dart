/// The notify domain's push-title resolution (spec #617 finding F5, issue
/// #623, ADR-0010: the root holds construction order, environment defaults,
/// the route-table concatenation, and the deferred-backend recovery — and
/// nothing else): the push body's session label, as the notify domain's own
/// module.
///
/// **Why this seam (F5).** The label resolver — the light single-session
/// identity read the push body's title comes from — lived in the composition
/// root's default notify construction as a local closure. It is notify-domain
/// knowledge (the body the [PushDispatcher] sends), so it lives here and the
/// root passes contracts, not closures that carry domain logic.
///
/// The read is the light identity probe ([OpencodeService.probe] — issue
/// #272's one targeted request), not a home-list read: a push is the
/// cheapest of the bridge's reads, so it never re-executes the home-list
/// composition's per-session waiting lookups (issue #288).
library;

import '../core/opencode/opencode_service.dart';
import '../sessions/sessions_repository_contract.dart';

/// The push body's session label (issue #24, shaped by #272/#288): [id]
/// resolved to the session's title through the light identity read
/// ([OpencodeService.probe] — the same `GET /api/session/{id}` the detail
/// answers from, without composing the costs, token usage, or the
/// model-registry context limit). One targeted request, no per-session
/// waiting lookups: resolving one id to a title must not re-execute the
/// home-list composition (the slice's most expensive read).
///
/// [backend] is a getter (the notify reload re-points the backend under a
/// running bridge, so the resolver reads it per call, not once at build).
///
/// The label degrades to the id — the body fallback — when there is no
/// backend (no shared opencode service), the session is gone (a 404), or the
/// service is unreachable: a push never crashes or empties out. The
/// [PushDispatcher] additionally catches a throw from this resolver and falls
/// back to the id, so the degradation is belt-and-braces.
Future<String> pushSessionLabel(
  SessionsRepositoryContract? Function() backend,
  String id,
) async {
  final current = backend();
  if (current == null) return id;
  try {
    final session = await current.service.probe(id);
    return session.title.isEmpty ? id : session.title;
  } catch (_) {
    // The session is gone or the service is unreachable: the id is the
    // body fallback.
  }
  return id;
}

/// The [PushDispatcher.sessionLabel] seam over [backend]: the injectable
/// closure the composition root hands the dispatcher (both at start and
/// through the notify reload).
Future<String> Function(String sessionID) pushTitleResolver(
  SessionsRepositoryContract? Function() backend,
) =>
    (id) => pushSessionLabel(backend, id);
