/// A prompt sent while the bridge was unreachable (issue #778): persisted
/// client-side so it survives the disconnect, shown as pending per session,
/// and cancellable before any replay (#779).
///
/// [files] and [skills] are the prompt's committed `@` attachments, exactly
/// as [SessionsRepository.prompt] would have sent them, so a replay re-sends
/// the prompt the user typed — not a stripped copy.
class PendingPrompt {
  const PendingPrompt({
    required this.id,
    required this.sessionId,
    required this.text,
    required this.queuedAt,
    this.files,
    this.skills,
  });

  /// The queue entry's identity (unique per enqueue).
  final String id;

  /// The session the prompt was sent to.
  final String sessionId;

  /// The prompt text, trimmed as sent.
  final String text;

  /// When the prompt was queued (epoch millis).
  final int queuedAt;

  /// The `@` file attachments, or `null` when none were committed.
  final List<Map<String, Object?>>? files;

  /// The `@` skill attachments, or `null` when none were committed.
  final List<Map<String, Object?>>? skills;

  Map<String, Object?> toJson() => {
    'id': id,
    'sessionId': sessionId,
    'text': text,
    'queuedAt': queuedAt,
    if (files != null) 'files': files,
    if (skills != null) 'skills': skills,
  };

  /// Parses a stored entry, or `null` when it is not a well-formed pending
  /// prompt (not a map, or a blank/missing id, session id, or text): tolerant
  /// reads degrade per-entry rather than failing the whole list.
  static PendingPrompt? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final sessionId = raw['sessionId'];
    final text = raw['text'];
    if (id is! String || sessionId is! String || text is! String) return null;
    if (id.trim().isEmpty || sessionId.trim().isEmpty || text.isEmpty) {
      return null;
    }
    final queuedAt = raw['queuedAt'];
    return PendingPrompt(
      id: id,
      sessionId: sessionId,
      text: text,
      queuedAt: queuedAt is int ? queuedAt : 0,
      files: _attachments(raw['files']),
      skills: _attachments(raw['skills']),
    );
  }

  static List<Map<String, Object?>>? _attachments(Object? raw) {
    if (raw is! List) return null;
    final attachments = <Map<String, Object?>>[];
    for (final entry in raw) {
      if (entry is Map) {
        attachments.add(Map<String, Object?>.from(entry));
      }
    }
    return attachments.isEmpty ? null : attachments;
  }

  @override
  bool operator ==(Object other) =>
      other is PendingPrompt &&
      other.id == id &&
      other.sessionId == sessionId &&
      other.text == text &&
      other.queuedAt == queuedAt &&
      _listEquals(other.files, files) &&
      _listEquals(other.skills, skills);

  static bool _listEquals(
    List<Map<String, Object?>>? a,
    List<Map<String, Object?>>? b,
  ) {
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].length != b[i].length) return false;
      for (final key in a[i].keys) {
        if (a[i][key] != b[i][key]) return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(id, sessionId, text, queuedAt);

  @override
  String toString() => 'PendingPrompt(id: $id, sessionId: $sessionId)';
}
