// The structured view's command menu (issue #713, spec #698 — the same
// extraction #712 ran for the event window): the `/` menu and its commands
// plus the `@` mention menu, extracted from the `LiveSession` notifier's
// `live_session_commands.dart` part — which shared every private field, so
// the split bought no depth — into its own module with a small interface and
// its own test surface.
//
// The module owns everything the menus are made of: the merged command
// catalog (the project's custom commands fetched when the menu first opens),
// the `@` menu's rows (the session's skills, the service's file search per
// token), the menu definitions the prompt bar hosts, the committed mentions,
// and the picked row's dispatch: the project custom commands, the service
// commands (model / agent / variant / compact / undo / redo / fork / rename
// / cd / skills / btw / stop / sessions / connect / reload), the
// JSON-passthrough info rows (export / diff / stats / worktrees / usage /
// mcps / status / pair / plugins — the catalog row's `read` names the service
// member, ticket #716), and the local commands (clear / timeline / copy /
// help / settings / themes / debug / exit).
//
// The module is command state + dispatch: it knows nothing about the view,
// the provider, the render version, the scroll, or the notifier's other
// state. The live-state notifier (issue #468) owns a [CommandMenu], routes
// the prompt bar's menu surface to it ([menus], [onMenuOpened], [mentions],
// [commandBusy]), and feeds the dispatch one small port: the
// [CommandMenuPorts] bag (the session's read facts and the notifier's
// private ports), built per dispatch.
//
// The catalog and its pure filtering are [SlashCommands]'s, untouched
// (slash_commands.dart and its own tests); the menu chrome (the popup, the
// live filtering, the keyboard selection, the scroll) is the prompt bar's,
// untouched (prompt_bar.dart); the process-platform ports behind `/exit` and
// `/debug` are process_ports.dart's (the bag's [CommandMenuPorts.exitApp] /
// [CommandMenuPorts.osLabel] carry the view-injected ones). This module
// builds the command-menu contract on top of those three.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart' show Curves, ScrollController;
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../../../core/app/app_info.dart';
import '../../../core/ui/locale.dart';
import '../../../sessions/model/command.dart';
import '../../../sessions/model/message.dart';
import '../../../sessions/model/session_detail.dart';
import '../../../sessions/sessions_repository.dart';
import 'prompt_menu.dart';
import 'slash_commands.dart';

/// The session facts and notifier ports the command dispatch reads and calls
/// (the notifier's private surface — the module never touches the provider or
/// the widget tree itself). One bag, built per dispatch by the notifier:
///
/// - [client] / [sessionId] are the session's repository and its id (every
///   endpoint call carries the id);
/// - [detail] is the loaded session detail (the `/rename` command reports the
///   new title against it — the notifier's own title state);
/// - [notify] / [alive] are the notifier's render bump and disposal guard;
/// - [scroll] / [setStick] / [setAtBottom] are the scroll the `/timeline`
///   command drives;
/// - [normalize] / [turnActive] / [stopTurn] are the turn operations the
///   service commands' writes trigger;
/// - [rename] / [themeMode] / [setThemeMode] / [applyTheme] are the title and
///   theme ports the `/rename` and `/themes` commands land on;
/// - [snackBar] / [dialog] / [pick] / [openSettings] are the view's ports;
/// - [closeView] / [newSession] are the navigation commands' ports;
/// - [exitApp] / [osLabel] are the process ports behind `/exit` and `/debug`
///   (issue #285 — the view-injected ones, defaulting to the real process
///   calls, which the notifier binds).
typedef CommandMenuPorts = ({
  SessionsRepository client,
  String sessionId,
  SessionDetail? Function() detail,
  List<SessionMessage> Function() messages,
  void Function() notify,
  bool Function() alive,
  ScrollController scroll,
  void Function(bool atBottom) setStick,
  void Function(bool atBottom) setAtBottom,
  Future<void> Function() normalize,
  bool Function() turnActive,
  Future<bool> Function() stopTurn,
  void Function(String title) rename,
  ThemeMode? Function() themeMode,
  void Function(ThemeMode mode) setThemeMode,
  void Function() applyTheme,
  void Function(String message) snackBar,
  void Function(String title, String text, {bool mono}) dialog,
  Future<T?> Function<T extends Object>(
    String title,
    List<T> items,
    String Function(T item) label,
    String? Function(T item)? hint,
  )
  pick,
  Future<void> Function() openSettings,
  Future<void> Function() closeView,
  FutureOr<void> Function()? newSession,
  void Function() exitApp,
  String Function() osLabel,
});

/// The structured view's command menu (issue #713): the `/` menu and its
/// commands plus the `@` mention menu.
///
/// Pure command state + dispatch — it owns the merged command catalog, the
/// `@` menu's skill / file rows and their per-token file search, the menu
/// definitions the prompt bar hosts, the committed mentions, and the picked
/// row's dispatch. It knows nothing about the view, the provider, the render
/// version, or the notifier's other state: the one standing port is
/// [onChanged] (the notifier's render bump), invoked at exactly the points
/// the former part-file code called `_notify`; the dispatch runs through the
/// [CommandMenuPorts] bag the notifier builds for it, and the menu-open
/// fetches through the [onMenuOpened] ports argument.
///
/// The lifecycle is the notifier's: [buildMenus] runs where the notifier
/// built its menus (the provider's build) and again whenever the custom
/// commands or the skills land.
class CommandMenu {
  /// [onChanged] is the render bump the notifier watches: it is invoked at
  /// every point a menu fact changes the panel (the former `_notify` call
  /// sites), so the module and the view stay in lockstep without the module
  /// knowing the view exists.
  CommandMenu({required void Function() onChanged})
    // ignore: prefer_initializing_formals
    : _onChanged = onChanged;

  final void Function() _onChanged;

  /// The locale for user-facing messages; set by the notifier before dispatch.
  AppLocalizations l10n = const AppLocalizations(AppLocale.english);

  /// The `/` menu's rows (issue #46): the static catalog until the project's
  /// custom commands land (fetched when the menu first opens).
  List<SlashCommand> _commands = SlashCommands.catalog;

  /// The project's custom commands have been requested already.
  bool _commandsFetched = false;

  /// The prompt bar's menus (issue #56), one per trigger; rebuilt when the
  /// project's custom commands or the session's skills land.
  List<PromptMenuDefinition> _menus = const [];

  /// The `@` menu's skill rows (issue #58): the session's skills, fetched
  /// when a menu first opens.
  List<SkillOption> _skills = const [];

  bool _skillsLoaded = false;
  bool _skillsLoading = false;

  /// The `@` menu's file search results, by the token they were searched for.
  String? _filesToken;
  List<String>? _files;
  Future<List<String>>? _filesQuery;

  /// The mentions committed to the prompt (issue #58), in pick order.
  List<PromptMention> _mentions = const [];

  /// True while a `/` command runs (the prompt bar is disabled).
  bool _commandBusy = false;

  // ── The reads (the view-facing render facts) ──────────────────────────────

  /// The prompt bar's menus (issue #56), one per trigger.
  List<PromptMenuDefinition> get menus => _menus;

  /// The `/` menu's rows (issue #46): the static catalog merged with the
  /// project's custom commands once they have landed.
  List<SlashCommand> get commands => _commands;

  /// The mentions committed to the prompt (issue #58), in pick order.
  List<PromptMention> get mentions => _mentions;

  /// True while a `/` command runs (the prompt bar is disabled).
  bool get commandBusy => _commandBusy;

  // ── The lifecycle (the notifier's build) ──────────────────────────────────

  /// Builds the prompt bar's menus (issue #56), one per trigger. The
  /// notifier calls this on build (its `_buildMenus` site) and again whenever
  /// the custom commands or the skills land. [rowsFor] is the `@` menu's row
  /// provider (the notifier's [CommandMenu.mentionRows] with its file-search
  /// ports bound — the row provider runs inside the prompt bar's build, with
  /// no dispatch in flight to borrow a ports bag from); [run] is the
  /// notifier's `/`-row dispatch port (its `runCommand`: the busy guard, the
  /// render bumps, and the dispatch through the ports bag).
  void buildMenus({
    required Future<List<PromptMenuRow>> Function(String token) rowsFor,
    required Future<void> Function(SlashCommand command, String argument) run,
  }) {
    if (!_commandsFetched) _commands = SlashCommands.catalogFor(l10n.locale);
    _menus = [
      PromptMenuDefinition(
        trigger: '/',
        anchoring: MenuAnchoring.anchored,
        emptyLabel: l10n.t(AppStringKey.noMatchingCommand),
        rows: (token) => [
          for (final command in _commands)
            if (command.matches(token)) _commandRow(command, run),
        ],
      ),
      PromptMenuDefinition(
        trigger: '@',
        anchoring: MenuAnchoring.inline,
        emptyLabel: l10n.t(AppStringKey.noMatchingMention),
        rows: rowsFor,
      ),
    ];
  }

  /// A menu is open (issue #56): fetch the project's custom commands and, for
  /// the `@` menu, the session's skills. [client] is the session's repository
  /// and [sessionId] its id (the notifier's data-layer reads); a `null` client
  /// makes this a no-op. [alive] is the notifier's disposal guard — the
  /// fetches land behind it. [rebuildMenus] rebuilds the menu definitions
  /// after a fetch lands (the notifier's `buildMenus` with its ports bound).
  void onMenuOpened({
    required bool fresh,
    required SessionsRepository? client,
    required String sessionId,
    required bool Function() alive,
    required void Function() rebuildMenus,
  }) {
    if (client == null) return;
    if (!_commandsFetched) {
      _commandsFetched = true;
      client
          .listCommands(sessionId)
          .then((commands) {
            if (alive()) {
              _commands = SlashCommands.withCustom(commands, l10n.locale);
              rebuildMenus();
              _onChanged();
            }
          })
          .catchError((Object _) {});
    }
    if (fresh && !_skillsLoaded && !_skillsLoading) {
      _skillsLoading = true;
      client
          .listSkills(sessionId)
          .then((skills) {
            _skillsLoading = false;
            if (!alive()) return;
            _skills = skills;
            _skillsLoaded = true;
            rebuildMenus();
            _onChanged();
          })
          .catchError((Object _) {
            // A failed fetch stays retryable (issue #201): the next fresh
            // open re-fires it.
            _skillsLoading = false;
          });
    }
  }

  // ── The `@` menu's rows (issue #58) ───────────────────────────────────────

  /// The `@` menu's rows (issue #58): the session's skills, then the service
  /// file search's hits for [token] (one search per token, kept by token).
  /// [client] / [sessionId] are the file search's ports (the notifier's
  /// data-layer reads — the row provider runs inside the prompt bar's build,
  /// with no dispatch in flight to borrow a ports bag from).
  Future<List<PromptMenuRow>> mentionRows(
    String token, {
    required SessionsRepository? client,
    required String sessionId,
  }) async {
    if (_filesToken != token) {
      _filesToken = token;
      _files = null;
      _filesQuery = _searchFiles(token, client, sessionId);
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
  Future<List<String>> _searchFiles(
    String token,
    SessionsRepository? client,
    String sessionId,
  ) async {
    if (client == null) return const [];
    try {
      final found = await client.findFiles(sessionId, token);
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
    _onChanged();
  }

  /// The committed mentions are gone with the prompt (a send, Esc, or a `/`
  /// command cleared the field). Quiet: the caller re-renders (the
  /// notifier's `_onPromptCleared` clears the mentions AND the pending
  /// images in one render bump, exactly as the former part-file code did).
  void clearMentions() {
    _mentions = const [];
  }

  // ── The `/` menu's rows and dispatch (issue #46) ──────────────────────────

  /// One `/` menu row (issue #56). [run] is the notifier's dispatch port
  /// (its `runCommand`: the busy guard, the render bumps, and the dispatch
  /// through the ports bag) — the row's activation routes through it.
  PromptMenuRow _commandRow(
    SlashCommand command,
    Future<void> Function(SlashCommand command, String argument) run,
  ) => PromptMenuRow(
    name: command.name,
    label: '/${command.name}',
    subtitle: command.subtitle == command.name ? null : command.subtitle,
    hint: command.takesArg && command.argHint != null ? command.argHint : null,
    badge: command.family == CommandFamily.custom
        ? l10n.t(AppStringKey.customBadge)
        : null,
    takesArg: command.takesArg,
    onActivate: (argument) => run(command, argument),
  );

  /// Runs the row the user picked from the `/` menu (issue #46). The notifier
  /// routes the prompt bar's activation here, with the session's facts and
  /// its private ports.
  Future<void> runCommand(
    SlashCommand command,
    String argument,
    CommandMenuPorts ports,
  ) async {
    if (_commandBusy) return;
    _commandBusy = true;
    ports.notify();
    try {
      await _dispatchCommand(command, argument, ports);
    } finally {
      if (ports.alive()) {
        _commandBusy = false;
        ports.notify();
      }
    }
  }

  Future<void> _dispatchCommand(
    SlashCommand command,
    String argument,
    CommandMenuPorts ports,
  ) async {
    switch (command.family) {
      case CommandFamily.custom:
        await _runCustom(command, argument, ports);
      case CommandFamily.service:
        final read = command.read;
        if (read != null) {
          // The JSON-passthrough family (ticket #716): the catalog row
          // names the service read, and the screen dispatches it through
          // the interface's grouped member — no hand-maintained switch arm.
          await _payloadDialog(
            command.readTitle ?? command.title,
            () => ports.client.read(read, sessionId: ports.sessionId),
            ports,
          );
          return;
        }
        await _runService(command.name, argument, ports);
      case CommandFamily.local:
        await _runLocal(command.name, ports);
    }
  }

  /// A project custom command (issue #46).
  Future<void> _runCustom(
    SlashCommand command,
    String argument,
    CommandMenuPorts ports,
  ) async {
    try {
      await ports.client.runCommand(ports.sessionId, command.name, argument);
      if (ports.alive()) {
        ports.snackBar(
          l10n.fmt(AppStringKey.sentCommand, {'name': command.name}),
        );
      }
    } on SessionsRepositoryError catch (e) {
      if (ports.alive()) {
        ports.snackBar(
          l10n.fmt(AppStringKey.couldNotRunCommandDetail, {
            'name': command.name,
            'detail': _describe(e),
          }),
        );
      }
    } catch (_) {
      if (ports.alive()) {
        ports.snackBar(
          l10n.fmt(AppStringKey.couldNotRunCommand, {'name': command.name}),
        );
      }
    }
  }

  /// A service command (issue #46): the bridge's command endpoints. The
  /// JSON-passthrough info commands are not here — the catalog row's
  /// [SlashCommand.read] dispatches them through the interface's grouped
  /// member ([_dispatchCommand]); the switch carries only the operations
  /// with bridge-side shape (the pickers, the writes, the flows).
  Future<void> _runService(
    String name,
    String argument,
    CommandMenuPorts ports,
  ) async {
    final id = ports.sessionId;
    final client = ports.client;
    try {
      switch (name) {
        case 'models':
          final models = await client.listModels(id);
          final picked = await ports.pick(
            l10n.t(AppStringKey.switchModel),
            models,
            (m) => m.name,
            (m) => m.providerId,
          );
          if (picked == null) return;
          await client.setModel(
            id,
            ModelRef(id: picked.id, providerId: picked.providerId),
          );
          if (!ports.alive()) return;
          ports.snackBar(
            l10n.fmt(AppStringKey.modelSet, {'name': picked.name}),
          );
          await ports.normalize();
          return;
        case 'agents':
          final agents = await client.listAgents(id);
          final picked = await ports.pick(
            l10n.t(AppStringKey.switchAgent),
            agents,
            (a) => a.name,
            (a) => a.description,
          );
          if (picked == null) return;
          await client.setAgent(id, picked.id);
          if (!ports.alive()) return;
          ports.snackBar(
            l10n.fmt(AppStringKey.agentSet, {'name': picked.name}),
          );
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
            if (!ports.alive()) return;
            ports.snackBar(l10n.t(AppStringKey.noVariants));
            return;
          }
          final variants = model.variants;
          final variant = await ports.pick<String>(
            l10n.t(AppStringKey.switchVariant),
            variants,
            (v) => current?.variant == v
                ? '$v${l10n.t(AppStringKey.currentSuffix)}'
                : v,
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
          if (!ports.alive()) return;
          ports.snackBar(
            l10n.fmt(AppStringKey.variantSet, {'variant': variant}),
          );
          await ports.normalize();
          return;
        case 'compact':
          await client.compact(id);
          await ports.normalize();
          return;
        case 'undo':
          await client.undo(id);
          await ports.normalize();
          return;
        case 'redo':
          await client.redo(id);
          await ports.normalize();
          return;
        case 'fork':
          final forked = await client.fork(id);
          if (!ports.alive()) return;
          ports.snackBar(
            l10n.fmt(AppStringKey.forkedSession, {'name': forked}),
          );
          return;
        case 'rename':
          await client.rename(id, argument);
          if (!ports.alive()) return;
          ports.rename(argument);
          ports.snackBar(l10n.t(AppStringKey.renamedSession));
          return;
        case 'cd':
          await client.move(id, argument);
          if (!ports.alive()) return;
          ports.snackBar(
            l10n.fmt(AppStringKey.workingDirectory, {'dir': argument}),
          );
          await ports.normalize();
          return;
        case 'skills':
          final skills = await client.listSkills(id);
          final picked = await ports.pick(
            l10n.t(AppStringKey.activateSkill),
            skills,
            (s) => s.name,
            (s) => s.description,
          );
          if (picked == null) return;
          await client.activateSkill(id, picked.id);
          if (!ports.alive()) return;
          ports.snackBar(
            l10n.fmt(AppStringKey.skillActivated, {'name': picked.name}),
          );
          return;
        case 'btw':
          final answer = await client.btw(id, argument);
          if (!ports.alive()) return;
          ports.dialog(l10n.t(AppStringKey.sideAnswer), answer);
          return;
        case 'stop':
          await _runStop(ports);
          return;
        case 'sessions':
        case 'new':
        case 'open':
          await _goNewSession(ports);
          return;
        case 'connect':
          await _connectFlow(ports);
          return;
        case 'reload':
          await client.reload();
          if (!ports.alive()) return;
          ports.snackBar(l10n.t(AppStringKey.reloadedConfig));
          return;
      }
    } on SessionsRepositoryError catch (e) {
      if (ports.alive()) {
        ports.snackBar(
          l10n.fmt(AppStringKey.couldNotRunCommandDetail, {
            'name': name,
            'detail': _describe(e),
          }),
        );
      }
    } catch (_) {
      if (ports.alive()) {
        ports.snackBar(
          l10n.fmt(AppStringKey.couldNotRunCommand, {'name': name}),
        );
      }
    }
  }

  /// The menu's navigation commands (`/new`, `/sessions`, `/open`, and the
  /// local `/clear`).
  Future<void> _goNewSession(CommandMenuPorts ports) async {
    final onNewSession = ports.newSession;
    if (onNewSession == null) {
      if (!ports.alive()) return;
      ports.snackBar(l10n.t(AppStringKey.notAvailable));
      return;
    }
    await ports.closeView();
    await onNewSession();
  }

  /// `/connect` (issue #46).
  Future<void> _connectFlow(CommandMenuPorts ports) async {
    final client = ports.client;
    final payload = await client.read(OpencodeRead.integrations);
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
      if (!ports.alive()) return;
      ports.snackBar(l10n.t(AppStringKey.noConnectable));
      return;
    }
    final picked = await ports.pick(
      l10n.t(AppStringKey.connectIntegration),
      options,
      (o) => o.$2,
      (o) => o.$4,
    );
    if (picked == null) return;
    final result = await client.connectIntegration(picked.$1, picked.$3);
    if (!ports.alive()) return;
    ports.dialog(l10n.t(AppStringKey.connectTitle), result);
  }

  /// The menu's local commands (issue #46).
  Future<void> _runLocal(String name, CommandMenuPorts ports) async {
    switch (name) {
      case 'clear':
        await _goNewSession(ports);
        return;
      case 'timeline':
        if (!ports.scroll.hasClients) return;
        ports.setStick(false);
        ports.setAtBottom(false);
        ports.notify();
        ports.scroll.position.animateTo(
          ports.scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        return;
      case 'copy':
        String? text;
        final list = ports.messages();
        for (var i = list.length - 1; i >= 0; i--) {
          final message = list[i];
          if (message.role == 'assistant' &&
              (message.text ?? '').trim().isNotEmpty) {
            text = message.text;
            break;
          }
        }
        if (text == null) {
          if (!ports.alive()) return;
          ports.snackBar(l10n.t(AppStringKey.noAssistantToCopy));
          return;
        }
        await Clipboard.setData(ClipboardData(text: text));
        if (!ports.alive()) return;
        ports.snackBar(l10n.t(AppStringKey.copiedLastAssistant));
        return;
      case 'help':
        if (!ports.alive()) return;
        final lines = [
          for (final command in _commands)
            '/${command.name}'
                '${command.aliases.isEmpty ? '' : l10n.fmt(AppStringKey.helpAlso, {'aliases': command.aliases.join(', ')})}'
                ' — ${command.subtitle}',
        ];
        ports.dialog(l10n.t(AppStringKey.commandsTitle), lines.join('\n'));
        return;
      case 'settings':
        // Close the view, then land on the Settings tab through the
        // app-level navigation provider (issue #469 — no bound callback):
        // the port rides the ports bag.
        await ports.openSettings();
        return;
      case 'themes':
        final current = ports.themeMode();
        if (current == null) {
          if (!ports.alive()) return;
          ports.snackBar(l10n.t(AppStringKey.themeNotAvailable));
          return;
        }
        final picked = await ports.pick<ThemeMode>(
          l10n.t(AppStringKey.switchTheme),
          ThemeMode.values,
          (mode) => _themeLabel(mode, current),
          null,
        );
        if (picked == null) return;
        ports.setThemeMode(picked);
        // Re-theme the whole app live through the app-level actions
        // (issue #469): the bag's no-op when the callback is absent.
        ports.applyTheme();
        if (!ports.alive()) return;
        ports.snackBar(
          l10n.fmt(AppStringKey.themeSet, {'name': _themeLabel(picked, null)}),
        );
        return;
      case 'debug':
        String service = l10n.t(AppStringKey.unreachable);
        try {
          final payload = await ports.client.read(OpencodeRead.serviceInfo);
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
          service = l10n.t(AppStringKey.unreachable);
        } catch (_) {
          service = l10n.t(AppStringKey.unavailable);
        }
        if (!ports.alive()) return;
        ports.dialog(
          l10n.t(AppStringKey.debugTitle),
          '${appDebugVersionLine(ports.osLabel())}\n\n'
          '${l10n.t(AppStringKey.serviceLabel)}\n$service',
        );
        return;
      case 'exit':
        ports.exitApp();
    }
  }

  /// The `/stop` command (issue #163).
  Future<void> _runStop(CommandMenuPorts ports) async {
    if (!ports.turnActive()) {
      if (!ports.alive()) return;
      ports.snackBar(l10n.t(AppStringKey.nothingRunning));
      return;
    }
    final stopped = await ports.stopTurn();
    if (!ports.alive()) return;
    if (stopped) ports.snackBar(l10n.t(AppStringKey.stopRequested));
  }

  /// A bridge failure in one line, for a snackbar.
  String _describe(SessionsRepositoryError e) => e.statusCode == 0
      ? l10n.t(AppStringKey.unreachable)
      : l10n.fmt(AppStringKey.statusLabel, {'status': e.statusCode});

  /// The label of a theme choice (issue #49).
  String _themeLabel(ThemeMode mode, ThemeMode? current) =>
      (switch (mode) {
        ThemeMode.light => l10n.t(AppStringKey.light),
        ThemeMode.dark => l10n.t(AppStringKey.dark),
        ThemeMode.system => l10n.t(AppStringKey.system),
      }) +
      (mode == current ? l10n.t(AppStringKey.currentSuffix) : '');

  /// The menu's "info" commands: fetch the service's payload, show it.
  Future<void> _payloadDialog(
    String title,
    Future<String> Function() load,
    CommandMenuPorts ports,
  ) async {
    String payload;
    try {
      payload = await load();
    } on SessionsRepositoryError catch (e) {
      if (!ports.alive()) return;
      ports.snackBar(
        l10n.fmt(AppStringKey.couldNotLoadDetail, {'detail': _describe(e)}),
      );
      return;
    } catch (_) {
      if (!ports.alive()) return;
      ports.snackBar(l10n.t(AppStringKey.couldNotLoad));
      return;
    }
    if (!ports.alive()) return;
    String text = payload;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, Object?> || decoded is List<Object?>) {
        text = const JsonEncoder.withIndent('  ').convert(decoded);
      }
    } catch (_) {
      // A non-JSON payload is shown raw.
    }
    ports.dialog(title, text, mono: true);
  }
}
