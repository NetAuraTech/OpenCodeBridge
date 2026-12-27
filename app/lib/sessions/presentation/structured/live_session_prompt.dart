// The prompt bar's operations and the pending-form replies (issue #468): a
// part of the `live_session.dart` library — the `LiveSession` notifier of
// the structured view. The public extension below carries what the prompt
// bar and the pending panels call: the send (endpoint 7) with its committed
// attachments, the Ctrl+V paste (issue #72), the Tab mode toggle, the Ctrl+T
// variant cycle, and the reply / answer / dismiss of the pending permission
// and question forms (issues #62/#50).
//
// Each is the user-initiated half of a request–response: a busy flag, the
// endpoint call, the list re-fetch, and the snackbar on failure. The turn's
// heartbeat (what the sends trigger) lives in live_session_turn.dart; the
// event handling (what streams back) in live_session_events.dart.
//
// No state is declared here: every field is declared in the `LiveSession`
// class (the same library, through this part).

part of 'live_session.dart';

/// The prompt bar's operations (send, paste, mode, variant) and the
/// pending-form replies. No state is declared here — every field lives in
/// the [LiveSession] class (the same library).
extension LiveSessionPrompt on LiveSession {
  /// Sends the prompt (endpoint 7), enabled at any time.
  Future<void> sendPrompt() async {
    final raw = _prompt.text;
    final text = raw.trim();
    if (text.isEmpty || _promptBusy) return;
    final token = _sessionLoadToken;
    final sessionId = id;
    final client = _client;
    final (files, skills) = _attachments(raw);
    if (client == null) {
      // No bridge bound (issue #778): queue instead of dropping the prompt.
      _queuePendingPrompt(sessionId, text, files, skills);
      return;
    }
    _promptBusy = true;
    _notify();
    try {
      await client.prompt(sessionId, text, files: files, skills: skills);
      if (!_alive || token != _sessionLoadToken) return;
      _prompt.clear();
      final alreadyPresent =
          messages.isNotEmpty &&
          messages.last.role == 'user' &&
          messages.last.text == text;
      if (alreadyPresent) return;
      final oldScroll = _scroll.hasClients ? _scroll.position.pixels : 0.0;
      final oldMax = _scroll.hasClients
          ? _scroll.position.maxScrollExtent
          : 0.0;
      final now = DateTime.now().millisecondsSinceEpoch;
      _window.append(SessionMessage(role: 'user', text: text, created: now));
      _notify();
      _compensateGrow(oldScroll, oldMax);
      if (_atBottom) _window.evict();
    } on SessionsRepositoryError catch (e) {
      if (_alive && token == _sessionLoadToken) {
        if (e.statusCode == 0) {
          // Bridge unreachable (issue #778): persist the prompt as pending
          // instead of losing it — the delivery (steer) semantics on a
          // reachable bridge are unchanged. Other failures keep the text
          // in the field for a retry, as before.
          _queuePendingPrompt(sessionId, text, files, skills);
          return;
        }
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotSendMessageStatus, {
            'status': e.statusCode,
          }),
        );
      }
    } catch (_) {
      if (_alive && token == _sessionLoadToken) {
        _snackBar(_l10n.t(AppStringKey.couldNotSendMessage));
      }
    } finally {
      if (_alive && token == _sessionLoadToken) {
        _promptBusy = false;
        _notify();
      }
    }
  }

  /// Queues an undelivered prompt (issue #778): persists it client-side,
  /// shows it as pending for this session, and clears the field — the
  /// pending panel now carries the prompt, so a retry is a cancel-and-retype
  /// or the #779 replay, not a duplicate send.
  void _queuePendingPrompt(
    String sessionId,
    String text,
    List<Map<String, Object?>>? files,
    List<Map<String, Object?>>? skills,
  ) {
    final queuedAt = DateTime.now().millisecondsSinceEpoch;
    final queued = PendingPrompt(
      id: '$queuedAt-${++_pendingPromptSeq}',
      sessionId: sessionId,
      text: text,
      queuedAt: queuedAt,
      files: files,
      skills: skills,
    );
    _pendingPrompts = [..._pendingPrompts, queued];
    _settings?.enqueuePendingPrompt(queued);
    _prompt.clear();
    _snackBar(_l10n.t(AppStringKey.promptQueued));
    _notify();
  }

  /// Cancels a pending prompt (issue #778): removes it from this session's
  /// pending list and from the persisted store, before any replay.
  void cancelPendingPrompt(String promptId) {
    if (!_pendingPrompts.any((prompt) => prompt.id == promptId)) return;
    _removePendingPrompt(promptId);
    _notify();
  }

  /// Removes one pending prompt from this session's list and from the
  /// persisted store (shared by cancellation and a successful replay).
  void _removePendingPrompt(String promptId) {
    _pendingPrompts = _pendingPrompts
        .where((prompt) => prompt.id != promptId)
        .toList();
    _settings?.cancelPendingPrompt(promptId);
  }

  /// Replays the queued prompts (issue #779) through the existing prompt
  /// send path, in queue order, when the bridge answers again. Idempotent:
  /// a replay already in flight is not started again, a prompt removed from
  /// the queue (cancelled, or already delivered) is never re-sent, and a
  /// prompt whose send fails stays queued for the next reconnection instead
  /// of being re-enqueued. A prompt the bridge already accepted — the
  /// authoritative history's newest message is that user prompt — is
  /// dropped from the queue without a second send.
  Future<void> replayPendingPrompts() async {
    if (_promptBusy || _replayingPendingPrompts || _pendingPrompts.isEmpty) {
      return;
    }
    final client = _client;
    if (client == null) return;
    _replayingPendingPrompts = true;
    try {
      final sessionId = id;
      final queue = [..._pendingPrompts];
      final last = messages.isNotEmpty ? messages.last : null;
      final alreadyAccepted = last != null && last.role == 'user'
          ? last.text
          : null;
      var alreadyAcceptedConsumed = false;
      for (final pending in queue) {
        if (!_alive) return;
        // Cancelled (or already replayed) while this replay ran.
        if (!_pendingPrompts.any((prompt) => prompt.id == pending.id)) {
          continue;
        }
        if (!alreadyAcceptedConsumed && pending.text == alreadyAccepted) {
          alreadyAcceptedConsumed = true;
          _removePendingPrompt(pending.id);
          continue;
        }
        try {
          await client.prompt(
            sessionId,
            pending.text,
            files: pending.files,
            skills: pending.skills,
          );
        } on SessionsRepositoryError catch (e) {
          if (e.statusCode == 0) break; // Still unreachable: keep the rest.
          continue; // Keep this one queued; try the next.
        } catch (_) {
          continue;
        }
        if (!_alive) return;
        _removePendingPrompt(pending.id);
        // Show the delivered prompt at once, as a live send does.
        final oldScroll = _scroll.hasClients ? _scroll.position.pixels : 0.0;
        final oldMax = _scroll.hasClients
            ? _scroll.position.maxScrollExtent
            : 0.0;
        _window.append(
          SessionMessage(
            role: 'user',
            text: pending.text,
            created: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        _notify();
        _compensateGrow(oldScroll, oldMax);
        if (_atBottom) _window.evict();
      }
    } finally {
      _replayingPendingPrompts = false;
    }
    if (_alive) _notify();
  }

  /// The prompt's committed attachments, in text order.
  (List<Map<String, Object?>>?, List<Map<String, Object?>>?) _attachments(
    String text,
  ) {
    final images = [..._images]
      ..sort(
        (a, b) =>
            b.label.toString().length.compareTo(a.label.toString().length),
      );
    final mentions = [..._menu.mentions]
      ..sort((a, b) => b.text.length.compareTo(a.text.length));
    final files = <Map<String, Object?>>[];
    final skills = <Map<String, Object?>>[];
    var index = 0;
    while (index < text.length) {
      PromptPendingImage? image;
      for (final pending in images) {
        final token = '[Image ${pending.label}]';
        if (text.startsWith(token, index)) {
          image = pending;
          break;
        }
      }
      if (image != null) {
        files.add({
          'uri': 'data:${image.mime};base64,${base64Encode(image.bytes)}',
          'name': 'clipboard',
        });
        index += '[Image ${image.label}]'.length;
        continue;
      }
      PromptMention? found;
      for (final mention in mentions) {
        if (text.startsWith(mention.text, index)) {
          found = mention;
          break;
        }
      }
      if (found == null) {
        index++;
        continue;
      }
      if (found.isSkill) {
        skills.add({'id': found.target});
      } else {
        final location = _detail?.location ?? '';
        files.add({'uri': Uri.file('$location/${found.target}').toString()});
      }
      index += found.text.length;
    }
    return (files.isEmpty ? null : files, skills.isEmpty ? null : skills);
  }

  /// The prompt was cleared (Esc, a `/` command, a send): its committed
  /// mentions and pending images are gone with it.
  void _onPromptCleared() {
    if (_prompt.text.isEmpty &&
        (_menu.mentions.isNotEmpty || _images.isNotEmpty)) {
      _menu.clearMentions();
      _images = const [];
      _notify();
    }
  }

  /// Ctrl+V in the prompt bar (issue #72): the clipboard's image wins.
  Future<void> pasteFromClipboard() async {
    ClipboardImageRead read;
    try {
      read = await (_imageReader ?? () => readClipboardImage(l10n: _l10n))();
    } catch (_) {
      read = const ClipboardImageRead();
    }
    final image = read.image;
    if (image == null) {
      await _pasteClipboardText();
      final message = read.failureMessage;
      if (message != null && _alive) _snackBar(message);
      return;
    }
    if (image.bytes.length > kMaxClipboardImageBytes) {
      if (_alive) _snackBar(_l10n.t(AppStringKey.imageOverLimit));
      return;
    }
    if (!_alive) return;
    int? label;
    for (final pending in _images) {
      if (_sameBytes(pending.bytes, image.bytes)) {
        label = pending.label;
        break;
      }
    }
    if (label == null) {
      var next = 1;
      for (final pending in _images) {
        if (pending.label + 1 > next) next = pending.label + 1;
      }
      label = next;
      final pending = PromptPendingImage(
        label: label,
        bytes: image.bytes,
        mime: image.mime,
      );
      _images = [..._images, pending];
    }
    _insertImageToken(label);
    _notify();
  }

  /// The no-image half of a Ctrl+V paste (issue #72).
  Future<void> _pasteClipboardText() async {
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      text = null;
    }
    if (text == null || text.isEmpty || !_alive) return;
    final value = _prompt.value;
    final selection = value.selection;
    _prompt.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, text),
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  /// Inserts a committed image's token at the caret, followed by a space.
  void _insertImageToken(int label) {
    final token = '[Image $label] ';
    final value = _prompt.value;
    final offset = value.selection.end;
    final text = value.text;
    _prompt.value = TextEditingValue(
      text: text.replaceRange(offset, offset, token),
      selection: TextSelection.collapsed(offset: offset + token.length),
    );
  }

  /// Whether two image byte lists are identical (issue #72).
  bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Tab in the prompt (the menu closed): toggles the session's mode.
  Future<void> toggleMode() async {
    if (_promptBusy || commandBusy) return;
    final client = _client;
    if (client == null) return;
    final next = _detail?.agent == 'plan' ? 'build' : 'plan';
    try {
      await client.setAgent(id, next);
      if (!_alive) return;
      _snackBar(_l10n.fmt(AppStringKey.modeSet, {'mode': next}));
      _normalize();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotSwitchModeDetail, {
            'detail': _describe(e),
          }),
        );
      }
    } catch (_) {
      if (_alive) _snackBar(_l10n.t(AppStringKey.couldNotSwitchMode));
    }
  }

  /// Ctrl+T in the prompt (the menu closed): cycles the current model's
  /// variants (the reasoning effort).
  Future<void> cycleVariant() async {
    if (_promptBusy || commandBusy) return;
    final client = _client;
    if (client == null) return;
    final id = this.id;
    try {
      final current = await client.currentModel(id);
      ModelOption? model;
      if (current != null) {
        for (final m in await client.listModels(id)) {
          if (m.id == current.id && m.providerId == current.providerId) {
            model = m;
            break;
          }
        }
      }
      if (model == null) {
        if (!_alive) return;
        _snackBar(_l10n.t(AppStringKey.noModelSet));
        return;
      }
      final named = [
        for (final v in model.variants)
          if (v != 'default') v,
      ];
      if (named.isEmpty) {
        if (!_alive) return;
        _snackBar(_l10n.t(AppStringKey.noVariants));
        return;
      }
      final variant = _nextVariant(current?.variant, named);
      await client.setModel(
        id,
        ModelRef(id: model.id, providerId: model.providerId, variant: variant),
      );
      if (!_alive) return;
      _snackBar(
        variant == null
            ? _l10n.t(AppStringKey.variantSetNone)
            : _l10n.fmt(AppStringKey.variantSet, {'variant': variant}),
      );
      _normalize();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotCycleVariantDetail, {
            'detail': _describe(e),
          }),
        );
      }
    } catch (_) {
      if (_alive) _snackBar(_l10n.t(AppStringKey.couldNotCycleVariant));
    }
  }

  /// The TUI's `cycleModelVariant` on the named variants.
  static String? _nextVariant(String? current, List<String> named) {
    if (named.isEmpty) return null;
    final value = current == 'default' ? null : current;
    if (value == null) return named.first;
    final index = named.indexOf(value);
    if (index == -1 || index == named.length - 1) return null;
    return named[index + 1];
  }

  /// Applies the decision to a pending request (endpoint 9) and re-fetches.
  Future<void> reply(PermissionRequest request, PermissionReply reply) async {
    if (_replyBusyId != null) return;
    final client = _client;
    if (client == null) return;
    _replyBusyId = request.id;
    _notify();
    try {
      await client.replyPermission(id, request.id, reply);
      await _refreshPermissions();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotReplyPermissionStatus, {
            'status': _l10n.unreachableOrStatus(e.statusCode),
          }),
        );
      }
    } catch (_) {
      if (_alive) _snackBar(_l10n.t(AppStringKey.couldNotReplyPermission));
    } finally {
      if (_alive) {
        _replyBusyId = null;
        _notify();
      }
    }
  }

  /// Submits the answers to a pending question form (issue #50).
  Future<void> submitAnswers(
    QuestionForm form,
    List<List<String>> answers,
  ) async {
    if (_answerBusyId != null) return;
    final client = _client;
    if (client == null) return;
    _answerBusyId = form.id;
    _notify();
    try {
      await client.answerQuestion(id, form.id, answers);
      await _refreshQuestions();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotSubmitAnswerStatus, {
            'status': _l10n.unreachableOrStatus(e.statusCode),
          }),
        );
      }
    } catch (_) {
      if (_alive) _snackBar(_l10n.t(AppStringKey.couldNotSubmitAnswer));
    } finally {
      if (_alive) {
        _answerBusyId = null;
        _notify();
      }
    }
  }

  /// Dismisses a pending question form (issue #50).
  Future<void> dismissQuestion(QuestionForm form) async {
    if (_answerBusyId != null) return;
    final client = _client;
    if (client == null) return;
    _answerBusyId = form.id;
    _notify();
    try {
      await client.dismissQuestion(id, form.id);
      await _refreshQuestions();
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar(
          _l10n.fmt(AppStringKey.couldNotDismissQuestionStatus, {
            'status': _l10n.unreachableOrStatus(e.statusCode),
          }),
        );
      }
    } catch (_) {
      if (_alive) _snackBar(_l10n.t(AppStringKey.couldNotDismissQuestion));
    } finally {
      if (_alive) {
        _answerBusyId = null;
        _notify();
      }
    }
  }
}
