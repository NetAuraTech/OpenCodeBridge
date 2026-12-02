// The `/` menu and its commands (issues #46/#56/#58): a part of the
// `live_session.dart` library — the `LiveSession` notifier of the structured
// view. The public extension below carries the menu's machinery — the menu
// definitions (the `/` command rows, the `@` skill / file mention rows), the
// menu-open fetches (the project's custom commands, the session's skills),
// and the picked row's dispatch: the project custom commands, the service
// commands (model / agent / variant / compact / undo / redo / fork / rename
// / cd / skills / btw / export / diff / stats / worktrees / stop / sessions /
// usage / mcps / connect / status / pair / reload / plugins), and the local
// commands (clear / timeline / copy / help / settings / themes / debug /
// exit).
//
// The prompt bar's own operations (send, paste, the mode / variant toggles,
// the pending-form replies) live in live_session_prompt.dart; the event
// handling and the turn's heartbeat in live_session_events.dart and
// live_session_turn.dart.
//
// No state is declared here: every field is declared in the `LiveSession`
// class (the same library, through this part).

part of 'live_session.dart';

/// The `/` menu and its commands (the menu definitions, the menu-open
/// fetches, and the picked row's dispatch). No state is declared here —
/// every field lives in the [LiveSession] class (the same library).
extension LiveSessionCommands on LiveSession {
  /// The prompt bar's menus (issue #56), one per trigger.
  List<PromptMenuDefinition> _buildMenus() {
    return [
      PromptMenuDefinition(
        trigger: '/',
        anchoring: MenuAnchoring.anchored,
        emptyLabel: 'No matching command',
        rows: (token) => [
          for (final command in _commands)
            if (command.matches(token)) _commandRow(command),
        ],
      ),
      PromptMenuDefinition(
        trigger: '@',
        anchoring: MenuAnchoring.inline,
        emptyLabel: 'No matching mention',
        rows: (token) => _mentionRows(token),
      ),
    ];
  }

  /// The `@` menu's rows (issue #58).
  Future<List<PromptMenuRow>> _mentionRows(String token) async {
    if (_filesToken != token) {
      _filesToken = token;
      _files = null;
      _filesQuery = _searchFiles(token);
    }
    final files =
        await (_filesQuery ?? Future.value(_files ?? const <String>[]));
    final rows = <PromptMenuRow>[
      for (final skill in _skills)
        if (_skillMatches(skill, token))
          PromptMenuRow(
            name: 'skill:${skill.id}',
            label: '@${skill.id}',
            subtitle: skill.description.isEmpty ? null : skill.description,
            insertion: '@${skill.id}',
            onActivate: (_) => _mentionPicked(isSkill: true, target: skill.id),
          ),
    ];
    for (final path in files) {
      rows.add(
        PromptMenuRow(
          name: 'file:$path',
          label: '@$path',
          insertion: '@$path',
          onActivate: (_) => _mentionPicked(isSkill: false, target: path),
        ),
      );
    }
    return rows;
  }

  /// The service's file search for [token] (one per token, issue #58).
  Future<List<String>> _searchFiles(String token) async {
    final client = _client;
    if (client == null) return const [];
    try {
      final found = await client.findFiles(id, token);
      if (_filesToken == token) _files = found;
      return found;
    } catch (_) {
      if (_filesToken == token) _files = const [];
      return const [];
    }
  }

  /// The skill rows filter client-side on the typed token.
  static bool _skillMatches(SkillOption skill, String token) {
    if (token.isEmpty) return true;
    final needle = token.toLowerCase();
    return skill.id.toLowerCase().contains(needle) ||
        skill.name.toLowerCase().contains(needle);
  }

  /// A mention row was picked (issue #58).
  void _mentionPicked({required bool isSkill, required String target}) {
    _mentions = [
      ..._mentions,
      PromptMention(text: '@$target', isSkill: isSkill, target: target),
    ];
    _notify();
  }

  /// One `/` menu row (issue #56).
  PromptMenuRow _commandRow(SlashCommand command) => PromptMenuRow(
    name: command.name,
    label: '/${command.name}',
    subtitle: command.subtitle == command.name ? null : command.subtitle,
    hint: command.takesArg && command.argHint != null ? command.argHint : null,
    badge: command.family == CommandFamily.custom ? 'custom' : null,
    takesArg: command.takesArg,
    onActivate: (argument) => _runCommand(command, argument),
  );

  /// A menu is open (issue #56): fetch the project's custom commands and, for
  /// the `@` menu, the session's skills.
  void onMenuOpened(bool fresh) {
    final client = _client;
    if (client == null) return;
    if (!_commandsFetched) {
      _commandsFetched = true;
      client
          .listCommands(id)
          .then((commands) {
            if (_alive) {
              _commands = SlashCommands.withCustom(commands);
              _menus = _buildMenus();
              _notify();
            }
          })
          .catchError((Object _) {});
    }
    if (fresh && !_skillsLoaded && !_skillsLoading) {
      _skillsLoading = true;
      final token = _sessionLoadToken;
      client
          .listSkills(id)
          .then((skills) {
            if (token == _sessionLoadToken) _skillsLoading = false;
            if (!_alive || token != _sessionLoadToken) return;
            _skills = skills;
            _skillsLoaded = true;
            _menus = _buildMenus();
            _notify();
          })
          .catchError((Object _) {
            if (token == _sessionLoadToken) _skillsLoading = false;
          });
    }
  }

  /// Runs the row the user picked from the `/` menu (issue #46).
  Future<void> _runCommand(SlashCommand command, String argument) async {
    if (_commandBusy) return;
    _commandBusy = true;
    _notify();
    try {
      await _dispatchCommand(command, argument);
    } finally {
      if (_alive) {
        _commandBusy = false;
        _notify();
      }
    }
  }

  Future<void> _dispatchCommand(SlashCommand command, String argument) async {
    switch (command.family) {
      case CommandFamily.custom:
        await _runCustom(command, argument);
      case CommandFamily.service:
        await _runService(command.name, argument);
      case CommandFamily.local:
        await _runLocal(command.name);
    }
  }

  /// A project custom command (issue #46).
  Future<void> _runCustom(SlashCommand command, String argument) async {
    final client = _client;
    if (client == null) return;
    try {
      await client.runCommand(id, command.name, argument);
      if (_alive) _snackBar('Sent /${command.name} to the session.');
    } on SessionsRepositoryError catch (e) {
      if (_alive) {
        _snackBar('Could not run /${command.name} (${_describe(e)}).');
      }
    } catch (_) {
      if (_alive) _snackBar('Could not run /${command.name}.');
    }
  }

  /// A service command (issue #46): the bridge's command endpoints.
  Future<void> _runService(String name, String argument) async {
    final id = this.id;
    final client = _client;
    if (client == null) return;
    try {
      switch (name) {
        case 'models':
          final models = await client.listModels(id);
          final picked = await _pick(
            'Switch model',
            models,
            (m) => m.name,
            (m) => m.providerId,
          );
          if (picked == null) return;
          await client.setModel(
            id,
            ModelRef(id: picked.id, providerId: picked.providerId),
          );
          if (!_alive) return;
          _snackBar('Model set to ${picked.name}.');
          _normalize();
          return;
        case 'agents':
          final agents = await client.listAgents(id);
          final picked = await _pick(
            'Switch agent',
            agents,
            (a) => a.name,
            (a) => a.description,
          );
          if (picked == null) return;
          await client.setAgent(id, picked.id);
          if (!_alive) return;
          _snackBar('Agent set to ${picked.name}.');
          return;
        case 'variants':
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
          if (model == null || model.variants.isEmpty) {
            if (!_alive) return;
            _snackBar('No variants available.');
            return;
          }
          final variants = model.variants;
          final variant = await _pick<String>(
            'Switch variant',
            variants,
            (v) => current?.variant == v ? '$v (current)' : v,
            null,
          );
          if (variant == null) return;
          await client.setModel(
            id,
            ModelRef(
              id: model.id,
              providerId: model.providerId,
              variant: variant,
            ),
          );
          if (!_alive) return;
          _snackBar('Variant set to $variant.');
          _normalize();
          return;
        case 'compact':
          await client.compact(id);
          _normalize();
          return;
        case 'undo':
          await client.undo(id);
          _normalize();
          return;
        case 'redo':
          await client.redo(id);
          _normalize();
          return;
        case 'fork':
          final forked = await client.fork(id);
          if (!_alive) return;
          _snackBar('Forked the session as $forked.');
          return;
        case 'rename':
          await client.rename(id, argument);
          if (!_alive) return;
          setRouteTitle(argument);
          _snackBar('Renamed the session.');
          return;
        case 'cd':
          await client.move(id, argument);
          if (!_alive) return;
          _snackBar('Working directory: $argument.');
          _normalize();
          return;
        case 'skills':
          final skills = await client.listSkills(id);
          final picked = await _pick(
            'Activate a skill',
            skills,
            (s) => s.name,
            (s) => s.description,
          );
          if (picked == null) return;
          await client.activateSkill(id, picked.id);
          if (!_alive) return;
          _snackBar('Skill activated: ${picked.name}.');
          return;
        case 'btw':
          final answer = await client.btw(id, argument);
          if (!_alive) return;
          _dialog('Side answer', answer);
          return;
        case 'export':
          await _payloadDialog('Export', () => client.exportSession(id));
          return;
        case 'diff':
          await _payloadDialog('Diff', () => client.diff(id));
          return;
        case 'stats':
          await _payloadDialog('Usage statistics', () => client.stats(id));
          return;
        case 'worktrees':
          await _payloadDialog('Worktrees', () => client.worktrees(id));
          return;
        case 'stop':
          await _runStop();
          return;
        case 'sessions':
        case 'new':
        case 'open':
          await _goNewSession();
          return;
        case 'usage':
          await _payloadDialog('Usage', client.usage);
          return;
        case 'mcps':
          await _payloadDialog('MCP servers', client.mcps);
          return;
        case 'connect':
          await _connectFlow();
          return;
        case 'status':
          await _payloadDialog('Status', client.status);
          return;
        case 'pair':
          await _payloadDialog('Pairing code', client.pair);
          return;
        case 'reload':
          await client.reload();
          if (!_alive) return;
          _snackBar('Reloaded the configuration.');
          return;
        case 'plugins':
          await _payloadDialog('Plugins', client.plugins);
          return;
      }
    } on SessionsRepositoryError catch (e) {
      if (_alive) _snackBar('Could not run /$name (${_describe(e)}).');
    } catch (_) {
      if (_alive) _snackBar('Could not run /$name.');
    }
  }

  /// The menu's navigation commands (`/new`, `/sessions`, `/open`, and the
  /// local `/clear`).
  Future<void> _goNewSession() async {
    final onNewSession = _onNewSession;
    if (onNewSession == null) {
      if (!_alive) return;
      _snackBar('Not available from this screen.');
      return;
    }
    await _onClose?.call();
    await onNewSession();
  }

  /// `/connect` (issue #46).
  Future<void> _connectFlow() async {
    final client = _client;
    if (client == null) return;
    final payload = await client.integrations();
    final decoded = jsonDecode(payload);
    final items = decoded is List<Object?> ? decoded : const <Object?>[];
    final options = <(String, String, String, String)>[];
    for (final item in items) {
      if (item is! Map<String, Object?>) continue;
      final integrationId = item['id'] is String ? item['id'] as String : '';
      final integrationName = item['name'] is String
          ? item['name'] as String
          : integrationId;
      final methods = item['methods'];
      for (final method
          in methods is List<Object?> ? methods : const <Object?>[]) {
        if (method is! Map<String, Object?> || method['type'] != 'oauth') {
          continue;
        }
        final methodId = method['id'] is String ? method['id'] as String : '';
        if (methodId.isEmpty) continue;
        options.add((
          integrationId,
          integrationName,
          methodId,
          method['label'] is String
              ? method['label'] as String
              : integrationName,
        ));
      }
    }
    if (options.isEmpty) {
      if (!_alive) return;
      _snackBar('No connectable integration.');
      return;
    }
    final picked = await _pick(
      'Connect an integration',
      options,
      (o) => o.$2,
      (o) => o.$4,
    );
    if (picked == null) return;
    final result = await client.connectIntegration(picked.$1, picked.$3);
    if (!_alive) return;
    _dialog('Connect', result);
  }

  /// The menu's local commands (issue #46).
  Future<void> _runLocal(String name) async {
    switch (name) {
      case 'clear':
        await _goNewSession();
        return;
      case 'timeline':
        if (!_scroll.hasClients) return;
        _stick = false;
        _atBottom = false;
        _notify();
        _scroll.position.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        return;
      case 'copy':
        String? text;
        final list = messages;
        for (var i = list.length - 1; i >= 0; i--) {
          final message = list[i];
          if (message.role == 'assistant' &&
              (message.text ?? '').trim().isNotEmpty) {
            text = message.text;
            break;
          }
        }
        if (text == null) {
          if (!_alive) return;
          _snackBar('No assistant message to copy.');
          return;
        }
        await Clipboard.setData(ClipboardData(text: text));
        if (!_alive) return;
        _snackBar('Copied the last assistant message.');
        return;
      case 'help':
        if (!_alive) return;
        final lines = [
          for (final command in _commands)
            '/${command.name}'
                '${command.aliases.isEmpty ? '' : ' (also ${command.aliases.join(', ')})'}'
                ' — ${command.subtitle}',
        ];
        _dialog('Commands', lines.join('\n'));
        return;
      case 'settings':
        // Close the view, then land on the Settings tab through the app-level
        // navigation provider (issue #469 — no bound callback): the port is
        // an instance member of [LiveSession] (the extension cannot touch
        // the protected `ref`).
        await openSettingsTab();
        return;
      case 'themes':
        final settings = _settings;
        if (settings == null) {
          if (!_alive) return;
          _snackBar('Theme is not available from this screen.');
          return;
        }
        final picked = await _pick<ThemeMode>(
          'Switch theme',
          ThemeMode.values,
          (mode) => _themeLabel(mode, settings.themeMode),
          null,
        );
        if (picked == null) return;
        settings.themeMode = picked;
        // Re-theme the whole app live through the app-level actions
        // (issue #469): `null` is a no-op (the choice stays persisted).
        // The port is an instance member of [LiveSession] (the extension
        // cannot touch the protected `ref`).
        themeModeChanged();
        if (!_alive) return;
        _snackBar('Theme set to ${_themeLabel(picked, null)}.');
        return;
      case 'debug':
        String service = 'unreachable';
        final client = _client;
        if (client != null) {
          try {
            final payload = await client.status();
            try {
              final decoded = jsonDecode(payload);
              service =
                  decoded is Map<String, Object?> || decoded is List<Object?>
                  ? const JsonEncoder.withIndent('  ').convert(decoded)
                  : payload;
            } catch (_) {
              service = payload;
            }
          } on SessionsRepositoryError {
            service = 'unreachable';
          } catch (_) {
            service = 'unavailable';
          }
        }
        if (!_alive) return;
        _dialog(
          'Debug',
          'App: OpenCode Bridge $kAppVersion\n'
              'OS: ${(_osLabel ?? osLabel)()}\n\n'
              'Service:\n$service',
        );
        return;
      case 'exit':
        (_exitApp ?? exitApp)();
    }
  }

  /// A bridge failure in one line, for a snackbar.
  String _describe(SessionsRepositoryError e) =>
      e.statusCode == 0 ? 'unreachable' : 'status ${e.statusCode}';

  /// The label of a theme choice (issue #49).
  String _themeLabel(ThemeMode mode, ThemeMode? current) =>
      (switch (mode) {
        ThemeMode.light => 'Light',
        ThemeMode.dark => 'Dark',
        ThemeMode.system => 'System',
      }) +
      (mode == current ? ' (current)' : '');

  /// The menu's "info" commands: fetch the service's payload, show it.
  Future<void> _payloadDialog(
    String title,
    Future<String> Function() load,
  ) async {
    String payload;
    try {
      payload = await load();
    } on SessionsRepositoryError catch (e) {
      if (!_alive) return;
      _snackBar('Could not load (${_describe(e)}).');
      return;
    } catch (_) {
      if (!_alive) return;
      _snackBar('Could not load.');
      return;
    }
    if (!_alive) return;
    String text = payload;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, Object?> || decoded is List<Object?>) {
        text = const JsonEncoder.withIndent('  ').convert(decoded);
      }
    } catch (_) {
      // A non-JSON payload is shown raw.
    }
    _dialog(title, text, mono: true);
  }
}
