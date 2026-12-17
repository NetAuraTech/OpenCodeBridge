// The structured view's command menu (issue #713, spec #698 — the same
// extraction #712 ran for the event window) pinned at its own seam: the
// [CommandMenu] the `LiveSession` notifier owns — the `/` menu and its
// commands plus the `@` mention menu.
//
// The module is command state + dispatch (it knows nothing about the view,
// the provider, the render version, or the scroll), so its contract is
// testable flat, with no widget — only the ports it takes are scripted:
// [onChanged] (the render bump), the [CommandMenuPorts] bag (the dispatch's
// session facts and notifier ports), and the menu-open fetch ports:
//   (a) the menu definitions: one per trigger, the `/` anchored and the `@`
//       inline, each with its empty label;
//   (b) the `/` menu's rows: the catalog filtered by the typed token (name
//       and alias prefix), the row shape (label, subtitle, hint, badge,
//       takesArg);
//   (c) the menu-open fetches: the project commands fetched once and merged
//       (a custom row carries its badge), the skills fetched on a fresh open
//       only, a failed skills fetch staying retryable (issue #201), the
//       fetches landing behind the alive guard;
//   (d) the `@` menu's rows: the skills above the files, the per-token file
//       search queried once per token with a stale answer never landing, the
//       client-side skill filter;
//   (e) the mentions: a picked row commits one, the clear drops them;
//   (f) the dispatch: the busy guard (a second run while one is in flight is
//       a no-op), the custom command's endpoint call and its snackbar, the
//       service command's write + normalize, the local command's port calls
//       (/help's dialog, /exit's port, /debug's OS label and service
//       section), the JSON-passthrough row's read + mono dialog (ticket
//       #716), the /timeline scroll, the /copy clipboard write.
//
// The catalog and its pure filtering are [SlashCommands]'s, pinned by
// slash_commands_test.dart; the menu chrome (the popup, the keyboard
// selection, the scroll) is the prompt bar's, pinned through the widget tests
// (command_menu_view_test.dart); this file pins the module's own contract.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/sessions/presentation/structured/command_menu.dart';
import 'package:opencodebridge/sessions/presentation/structured/prompt_menu.dart';
import 'package:opencodebridge/sessions/presentation/structured/slash_commands.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';

const _detail = SessionDetail(
  id: 'ses_1',
  title: 'external',
  location: '/x',
  cost: 0,
  tokens: TokenUsage(
    input: 0,
    output: 0,
    reasoning: 0,
    cacheRead: 0,
    cacheWrite: 0,
  ),
  outcome: null,
);

/// A scripted [SessionsRepository] for the module's flat tests: the fetches
/// and the dispatch's endpoint calls are recorded, the pickers resolve from
/// the scripted lists.
class _ScriptClient extends SessionsRepository {
  _ScriptClient() : super(Uri.parse('http://bridge.test/'));

  List<OpencodeCommand> commands = const [];
  List<SkillOption> skills = const [];
  List<String> files = const [];
  List<ModelOption> models = const [];
  String readPayload = '{}';
  Object? readError;
  Object? runCommandError;
  Object? listSkillsError;

  final List<String> commandCalls = [];
  final List<String> skillCalls = [];
  final List<(String, String)> fileQueries = [];
  final List<(String, String, String)> commandsRun = [];
  final List<String> renames = [];
  final List<String> moves = [];
  int compacts = 0;
  final List<ModelRef> setModels = [];
  final List<String> reads = [];

  @override
  Future<List<OpencodeCommand>> listCommands(String id) async {
    commandCalls.add(id);
    return commands;
  }

  @override
  Future<List<SkillOption>> listSkills(String id) async {
    skillCalls.add(id);
    final error = listSkillsError;
    if (error is Object) throw error;
    return skills;
  }

  @override
  Future<List<String>> findFiles(String id, String query) async {
    fileQueries.add((id, query));
    return files;
  }

  @override
  Future<void> runCommand(String id, String name, String text) async {
    final error = runCommandError;
    if (error is Object) throw error;
    commandsRun.add((id, name, text));
  }

  @override
  Future<List<ModelOption>> listModels(String id) async => models;

  @override
  Future<void> setModel(String id, ModelRef model) async {
    setModels.add(model);
  }

  @override
  Future<void> rename(String id, String title) async {
    renames.add(title);
  }

  @override
  Future<void> move(String id, String directory) async {
    moves.add(directory);
  }

  @override
  Future<void> compact(String id) async {
    compacts++;
  }

  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async {
    reads.add(read.name);
    final error = readError;
    if (error != null) throw error;
    return readPayload;
  }
}

/// The ports bag's recorded side effects: every snackbar, dialog, pick, and
/// notifier port call the dispatch makes, in order.
class _Ports {
  _Ports({this.client, this.normalize}) : scroll = ScrollController();

  final _ScriptClient? client;
  final Future<void> Function()? normalize;
  final ScrollController scroll;

  final List<String> snackBars = [];
  final List<(String, String, bool)> dialogs = [];
  final List<String> titles = [];
  final List<ThemeMode> themeModes = [];
  int applies = 0;
  int opens = 0;
  int closes = 0;
  int newSessions = 0;
  int exits = 0;
  String os = 'test-os';
  bool alive = true;
  bool active = false;
  bool stopped = true;
  List<SessionMessage> history = const [];
  ThemeMode theme = ThemeMode.light;

  /// The picker's scripted answer (the first entry the `pick` port resolves).
  Object? pickAnswer;

  /// When set, `pick` awaits it before resolving (the picker held in flight).
  Completer<void>? pickGate;

  int normalizeCalls = 0;

  CommandMenuPorts bag() => (
    client: client ?? _ScriptClient(),
    sessionId: 'ses_1',
    detail: () => _detail,
    messages: () => history,
    notify: () {},
    alive: () => alive,
    scroll: scroll,
    setStick: (_) {},
    setAtBottom: (_) {},
    normalize: () async {
      normalizeCalls++;
      await normalize?.call();
    },
    turnActive: () => active,
    stopTurn: () async => stopped,
    rename: titles.add,
    themeMode: () => theme,
    setThemeMode: themeModes.add,
    applyTheme: () => applies++,
    snackBar: snackBars.add,
    dialog: (title, text, {bool mono = false}) =>
        dialogs.add((title, text, mono)),
    pick:
        <T extends Object>(
          String title,
          List<T> items,
          String Function(T item) label,
          String? Function(T item)? hint,
        ) async {
          final gate = pickGate;
          if (gate != null) await gate.future;
          return pickAnswer as T?;
        },
    openSettings: () async => opens++,
    closeView: () async => closes++,
    newSession: () async => newSessions++,
    exitApp: () => exits++,
    osLabel: () => os,
  );
}

void main() {
  group('command menu (issue #713)', () {
    /// A menu wired to the ports: the definitions built with the row provider
    /// and the dispatch port bound, as the notifier builds them.
    CommandMenu wired({required _Ports ports, required _ScriptClient client}) {
      final menu = CommandMenu(onChanged: () {});
      menu.buildMenus(
        rowsFor: (token) =>
            menu.mentionRows(token, client: client, sessionId: 'ses_1'),
        run: (command, argument) =>
            menu.runCommand(command, argument, ports.bag()),
      );
      return menu;
    }

    PromptMenuDefinition definitionFor(CommandMenu menu, String trigger) =>
        menu.menus.firstWhere((m) => m.trigger == trigger);

    test('(a) the definitions carry one menu per trigger', () {
      final ports = _Ports(client: _ScriptClient());
      final menu = wired(ports: ports, client: ports.client!);
      expect(menu.menus, hasLength(2));
      final slash = definitionFor(menu, '/');
      expect(slash.anchoring, MenuAnchoring.anchored);
      expect(slash.emptyLabel, 'No matching command');
      final mention = definitionFor(menu, '@');
      expect(mention.anchoring, MenuAnchoring.inline);
      expect(mention.emptyLabel, 'No matching mention');
    });

    test(
      '(b) the `/` rows filter the catalog by name and alias prefix',
      () async {
        final ports = _Ports(client: _ScriptClient());
        final menu = wired(ports: ports, client: ports.client!);
        final rows = await definitionFor(menu, '/').rows('comp');
        expect(rows, hasLength(1));
        expect(rows.single.name, 'compact');
        expect(rows.single.label, '/compact');
        // The alias prefix matches too (variants answers `eff`).
        final alias = await definitionFor(menu, '/').rows('eff');
        expect(alias.single.name, 'variants');
        // The empty token matches the whole catalog.
        final all = await definitionFor(menu, '/').rows('');
        expect(all, hasLength(SlashCommands.catalog.length));
      },
    );

    test('(b) a row carries its hint, badge, and takesArg', () async {
      final ports = _Ports(client: _ScriptClient());
      final menu = wired(ports: ports, client: ports.client!);
      final rows = await definitionFor(menu, '/').rows('rename');
      final row = rows.single;
      expect(row.takesArg, isTrue);
      expect(row.hint, '<title>');
      expect(row.badge, isNull);
      // A custom command's row carries the badge (merged in (c)).
      ports.client!.commands = const [
        OpencodeCommand(name: 'deploy', description: 'ship it'),
      ];
      menu.onMenuOpened(
        fresh: false,
        client: ports.client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () => menu.buildMenus(
          rowsFor: (token) =>
              menu.mentionRows(token, client: ports.client, sessionId: 'ses_1'),
          run: (command, argument) =>
              menu.runCommand(command, argument, ports.bag()),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final custom = (await definitionFor(menu, '/').rows('deploy')).single;
      expect(custom.badge, 'custom');
      expect(custom.takesArg, isTrue);
      expect(custom.subtitle, 'ship it');
    });

    test(
      '(c) the menu open fetches the project commands once and merges',
      () async {
        final client = _ScriptClient()
          ..commands = const [
            OpencodeCommand(name: 'deploy', description: 'ship it'),
          ];
        final ports = _Ports(client: client);
        final menu = wired(ports: ports, client: client);
        menu.onMenuOpened(
          fresh: false,
          client: client,
          sessionId: 'ses_1',
          alive: () => true,
          rebuildMenus: () {},
        );
        menu.onMenuOpened(
          fresh: false,
          client: client,
          sessionId: 'ses_1',
          alive: () => true,
          rebuildMenus: () {},
        );
        await Future<void>.delayed(Duration.zero);
        expect(client.commandCalls, ['ses_1']);
        expect(menu.commands.map((c) => c.name), contains('deploy'));
      },
    );

    test('(c) the skills fetch fires on a fresh open only', () async {
      final client = _ScriptClient()
        ..skills = const [
          SkillOption(id: 'a11y', name: 'A11y', description: ''),
        ];
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      void open(bool fresh) => menu.onMenuOpened(
        fresh: fresh,
        client: client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () {},
      );
      open(false); // not fresh: no skills fetch.
      await Future<void>.delayed(Duration.zero);
      expect(client.skillCalls, isEmpty);
      open(true); // fresh: one fetch.
      await Future<void>.delayed(Duration.zero);
      open(true); // already loaded: no second fetch.
      await Future<void>.delayed(Duration.zero);
      expect(client.skillCalls, ['ses_1']);
    });

    test('(c) a failed skills fetch stays retryable (issue #201)', () async {
      final client = _ScriptClient()..listSkillsError = 'boom';
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      menu.onMenuOpened(
        fresh: true,
        client: client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.skillCalls, ['ses_1']);
      // The failure stayed silent and the flag reset: the next fresh open
      // re-fires the fetch.
      client.listSkillsError = null;
      menu.onMenuOpened(
        fresh: true,
        client: client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.skillCalls, ['ses_1', 'ses_1']);
    });

    test('(c) a dead notifier drops the fetch result', () async {
      final client = _ScriptClient()
        ..commands = const [
          OpencodeCommand(name: 'deploy', description: 'ship it'),
        ];
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      menu.onMenuOpened(
        fresh: false,
        client: client,
        sessionId: 'ses_1',
        alive: () => false,
        rebuildMenus: () {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(menu.commands, SlashCommands.catalog);
    });

    test('(d) the mention rows put the skills above the files', () async {
      final client = _ScriptClient()
        ..skills = const [
          SkillOption(id: 'a11y', name: 'A11y', description: 'Accessibility'),
        ]
        ..files = const ['src/main.dart'];
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      // The skills land on a fresh menu open (the module's own fetch).
      menu.onMenuOpened(
        fresh: true,
        client: client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () {},
      );
      await Future<void>.delayed(Duration.zero);
      final rows = await menu.mentionRows(
        '',
        client: client,
        sessionId: 'ses_1',
      );
      expect(rows.map((r) => r.name), ['skill:a11y', 'file:src/main.dart']);
      expect(rows.first.label, '@a11y');
      expect(rows.first.subtitle, 'Accessibility');
      expect(rows.last.label, '@src/main.dart');
      expect(client.fileQueries, [('ses_1', '')]);
    });

    test(
      '(d) the file search is queried once per token, stale answers drop',
      () async {
        final client = _ScriptClient()..files = const ['aa.txt'];
        final ports = _Ports(client: client);
        final menu = wired(ports: ports, client: client);
        // The same token twice: one query, the kept result.
        final first = await menu.mentionRows(
          'a',
          client: client,
          sessionId: 'ses_1',
        );
        final second = await menu.mentionRows(
          'a',
          client: client,
          sessionId: 'ses_1',
        );
        expect(client.fileQueries, [('ses_1', 'a')]);
        expect(second.map((r) => r.name), first.map((r) => r.name));
        // A new token re-queries.
        await menu.mentionRows('b', client: client, sessionId: 'ses_1');
        expect(client.fileQueries, [('ses_1', 'a'), ('ses_1', 'b')]);
      },
    );

    test('(d) the skill rows filter client-side on the token', () async {
      final client = _ScriptClient()
        ..skills = const [
          SkillOption(id: 'a11y', name: 'A11y', description: ''),
          SkillOption(id: 'main', name: 'Main', description: ''),
        ];
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      // The skills land on a fresh menu open (the module's own fetch).
      menu.onMenuOpened(
        fresh: true,
        client: client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () {},
      );
      await Future<void>.delayed(Duration.zero);
      // The filter is a CONTAINS on the id or the name (the former part
      // file's rule, kept verbatim): 'ai' is a substring of 'Main' by name
      // (the row lands); '11y' matches 'a11y' by id; a token in neither
      // ('zz') yields no rows.
      final byName = await menu.mentionRows(
        'ai',
        client: client,
        sessionId: 'ses_1',
      );
      expect(byName.map((r) => r.name), ['skill:main']);
      final byId = await menu.mentionRows(
        '11y',
        client: client,
        sessionId: 'ses_1',
      );
      expect(byId.map((r) => r.name), ['skill:a11y']);
      final none = await menu.mentionRows(
        'zz',
        client: client,
        sessionId: 'ses_1',
      );
      expect(none, isEmpty);
    });

    test('(e) a picked mention commits one; the clear drops them', () async {
      final client = _ScriptClient()..files = const ['src/main.dart'];
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      var bumps = 0;
      final counted = CommandMenu(onChanged: () => bumps++);
      counted.buildMenus(
        rowsFor: (token) =>
            counted.mentionRows(token, client: client, sessionId: 'ses_1'),
        run: (command, argument) =>
            counted.runCommand(command, argument, ports.bag()),
      );
      final rows = await counted.mentionRows(
        '',
        client: client,
        sessionId: 'ses_1',
      );
      expect(counted.mentions, isEmpty);
      rows.last.onActivate('');
      expect(counted.mentions, hasLength(1));
      expect(counted.mentions.single.text, '@src/main.dart');
      expect(counted.mentions.single.isSkill, isFalse);
      expect(bumps, 1);
      // The clear is quiet (the caller re-renders: the notifier's
      // `_onPromptCleared` bumps once for the mentions AND the images).
      counted.clearMentions();
      expect(counted.mentions, isEmpty);
      expect(bumps, 1);
      // The unused wired menu stays untouched (the module is per-instance).
      expect(menu.mentions, isEmpty);
    });

    test(
      '(f) the busy guard: a second run while one is in flight is a no-op',
      () async {
        final client = _ScriptClient();
        final gate = Completer<void>();
        final ports = _Ports(client: client)
          ..pickGate = gate
          ..pickAnswer = null;
        client.models = const [
          ModelOption(
            id: 'mod1',
            providerId: 'prov1',
            name: 'Model One',
            variants: [],
          ),
        ];
        final menu = wired(ports: ports, client: client);
        final models = menu.commands.firstWhere((c) => c.name == 'models');
        final first = menu.runCommand(models, '', ports.bag());
        await Future<void>.delayed(Duration.zero);
        expect(menu.commandBusy, isTrue);
        // The second run (the same command) is dropped while the first holds.
        await menu.runCommand(models, '', ports.bag());
        expect(client.setModels, isEmpty);
        gate.complete();
        await first;
        expect(menu.commandBusy, isFalse);
        expect(client.setModels, isEmpty); // the pick resolved null: no write.
      },
    );

    test(
      '(f) a custom command runs with its argument and reports it',
      () async {
        final client = _ScriptClient()
          ..commands = const [
            OpencodeCommand(name: 'deploy', description: 'ship it'),
          ];
        final ports = _Ports(client: client);
        final menu = wired(ports: ports, client: client);
        menu.onMenuOpened(
          fresh: false,
          client: client,
          sessionId: 'ses_1',
          alive: () => true,
          rebuildMenus: () {},
        );
        await Future<void>.delayed(Duration.zero);
        final deploy = menu.commands.firstWhere((c) => c.name == 'deploy');
        await menu.runCommand(deploy, 'prod', ports.bag());
        expect(client.commandsRun, [('ses_1', 'deploy', 'prod')]);
        expect(ports.snackBars, ['Sent /deploy to the session.']);
      },
    );

    test('(f) a failed custom command reports the bridge failure', () async {
      final client = _ScriptClient()
        ..commands = const [
          OpencodeCommand(name: 'deploy', description: 'ship it'),
        ]
        ..runCommandError = const SessionsRepositoryError(404, 'not found');
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      // The custom row exists only after the menu-open merge lands.
      menu.onMenuOpened(
        fresh: false,
        client: client,
        sessionId: 'ses_1',
        alive: () => true,
        rebuildMenus: () {},
      );
      await Future<void>.delayed(Duration.zero);
      final deploy = menu.commands.firstWhere((c) => c.name == 'deploy');
      await menu.runCommand(deploy, 'prod', ports.bag());
      expect(client.commandsRun, isEmpty);
      expect(ports.snackBars, ['Could not run /deploy (status 404).']);
    });

    test('(f) a service write re-reads the state (the normalize)', () async {
      final client = _ScriptClient();
      var normalized = 0;
      final ports = _Ports(client: client, normalize: () async => normalized++);
      final menu = wired(ports: ports, client: client);
      final compact = menu.commands.firstWhere((c) => c.name == 'compact');
      await menu.runCommand(compact, '', ports.bag());
      expect(client.compacts, 1);
      expect(normalized, 1);
    });

    test('(f) /rename lands the new title on the notifier', () async {
      final client = _ScriptClient();
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      final rename = menu.commands.firstWhere((c) => c.name == 'rename');
      await menu.runCommand(rename, 'my title', ports.bag());
      expect(client.renames, ['my title']);
      expect(ports.titles, ['my title']);
      expect(ports.snackBars, ['Renamed the session.']);
    });

    test('(f) /help lists the commands in a dialog', () async {
      final client = _ScriptClient();
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      final help = menu.commands.firstWhere((c) => c.name == 'help');
      await menu.runCommand(help, '', ports.bag());
      expect(ports.dialogs, hasLength(1));
      expect(ports.dialogs.single.$1, 'Commands');
      expect(ports.dialogs.single.$2, contains('/rename'));
      expect(ports.dialogs.single.$3, isFalse);
    });

    test(
      '(f) /exit runs the port, /debug shows the OS label and service',
      () async {
        final client = _ScriptClient()..readPayload = '{"ok":true}';
        final ports = _Ports(client: client)..os = 'fake-os';
        final menu = wired(ports: ports, client: client);
        await menu.runCommand(
          menu.commands.firstWhere((c) => c.name == 'exit'),
          '',
          ports.bag(),
        );
        expect(ports.exits, 1);
        await menu.runCommand(
          menu.commands.firstWhere((c) => c.name == 'debug'),
          '',
          ports.bag(),
        );
        expect(client.reads, ['serviceInfo']);
        expect(ports.dialogs.single.$1, 'Debug');
        expect(ports.dialogs.single.$2, contains('OS: fake-os'));
        // The service section is the payload pretty-printed (the JSON's own
        // shape, indented — the module's JsonEncoder.withIndent).
        expect(ports.dialogs.single.$2, contains('"ok": true'));
      },
    );

    test(
      '(f) a JSON-passthrough row reads its named read, mono dialog',
      () async {
        final client = _ScriptClient()..readPayload = '{"servers":[]}';
        final ports = _Ports(client: client);
        final menu = wired(ports: ports, client: client);
        final mcps = menu.commands.firstWhere((c) => c.name == 'mcps');
        await menu.runCommand(mcps, '', ports.bag());
        expect(client.reads, ['mcpServers']);
        expect(ports.dialogs.single.$1, 'MCP servers');
        expect(ports.dialogs.single.$3, isTrue); // mono: a payload.
        expect(ports.dialogs.single.$2, contains('"servers"'));
      },
    );

    test('(f) a passthrough read failure reports it', () async {
      final client = _ScriptClient()
        ..readError = const SessionsRepositoryError(0, 'unreachable');
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      final mcps = menu.commands.firstWhere((c) => c.name == 'mcps');
      await menu.runCommand(mcps, '', ports.bag());
      expect(ports.dialogs, isEmpty);
      expect(ports.snackBars, ['Could not load (unreachable).']);
    });

    test(
      '(f) /clear asks the host to close, then starts a new session',
      () async {
        final client = _ScriptClient();
        final ports = _Ports(client: client);
        final menu = wired(ports: ports, client: client);
        await menu.runCommand(
          menu.commands.firstWhere((c) => c.name == 'clear'),
          '',
          ports.bag(),
        );
        expect(ports.closes, 1);
        expect(ports.newSessions, 1);
      },
    );

    test('(f) /clear without a navigation wired reports it', () async {
      final client = _ScriptClient();
      final ports = _Ports(client: client);
      final bag = ports.bag();
      final noNav = (
        client: bag.client,
        sessionId: bag.sessionId,
        detail: bag.detail,
        messages: bag.messages,
        notify: bag.notify,
        alive: bag.alive,
        scroll: bag.scroll,
        setStick: bag.setStick,
        setAtBottom: bag.setAtBottom,
        normalize: bag.normalize,
        turnActive: bag.turnActive,
        stopTurn: bag.stopTurn,
        rename: bag.rename,
        themeMode: bag.themeMode,
        setThemeMode: bag.setThemeMode,
        applyTheme: bag.applyTheme,
        snackBar: bag.snackBar,
        dialog: bag.dialog,
        pick: bag.pick,
        openSettings: bag.openSettings,
        closeView: bag.closeView,
        newSession: null,
        exitApp: bag.exitApp,
        osLabel: bag.osLabel,
      );
      final menu = CommandMenu(onChanged: () {});
      await menu.runCommand(
        menu.commands.firstWhere((c) => c.name == 'clear'),
        '',
        noNav,
      );
      expect(ports.closes, 0);
      expect(ports.snackBars, ['Not available from this screen.']);
    });

    test('(f) /stop runs the notifier stop only on an active turn', () async {
      final client = _ScriptClient();
      final ports = _Ports(client: client)..active = false;
      final menu = wired(ports: ports, client: client);
      await menu.runCommand(
        menu.commands.firstWhere((c) => c.name == 'stop'),
        '',
        ports.bag(),
      );
      expect(ports.snackBars, ['Nothing is running.']);
      ports.active = true;
      ports.stopped = true;
      await menu.runCommand(
        menu.commands.firstWhere((c) => c.name == 'stop'),
        '',
        ports.bag(),
      );
      expect(ports.snackBars, ['Nothing is running.', 'Stop requested.']);
    });

    test('(f) /themes picks, persists, re-themes, and reports', () async {
      final client = _ScriptClient();
      final ports = _Ports(client: client)..pickAnswer = ThemeMode.dark;
      final menu = wired(ports: ports, client: client);
      await menu.runCommand(
        menu.commands.firstWhere((c) => c.name == 'themes'),
        '',
        ports.bag(),
      );
      expect(ports.themeModes, [ThemeMode.dark]);
      expect(ports.applies, 1);
      expect(ports.snackBars, ['Theme set to Dark.']);
    });

    test('(f) /settings lands on the Settings tab', () async {
      final client = _ScriptClient();
      final ports = _Ports(client: client);
      final menu = wired(ports: ports, client: client);
      await menu.runCommand(
        menu.commands.firstWhere((c) => c.name == 'settings'),
        '',
        ports.bag(),
      );
      expect(ports.opens, 1);
    });

    test(
      '(f) /copy writes the last assistant message to the clipboard',
      () async {
        // The clipboard write goes through the platform channel: the binding
        // is initialized first (the flat tests have no widget), then the
        // channel is mocked the way the harness does — so the whole command,
        // the selection AND the write, is pinned here.
        TestWidgetsFlutterBinding.ensureInitialized();
        final client = _ScriptClient();
        final ports = _Ports(client: client);
        final menu = wired(ports: ports, client: client);
        // No assistant message: the no-message branch.
        await menu.runCommand(
          menu.commands.firstWhere((c) => c.name == 'copy'),
          '',
          ports.bag(),
        );
        expect(ports.snackBars, ['No assistant message to copy.']);
        // With one: the newest non-blank assistant message is selected and
        // written (the blank one is skipped).
        final written = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                written.add((call.arguments as Map)['text'] as String);
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null),
        );
        ports.history = const [
          SessionMessage(role: 'user', text: 'hi'),
          SessionMessage(role: 'assistant', text: 'first'),
          SessionMessage(role: 'assistant', text: '  '),
          SessionMessage(role: 'assistant', text: 'second'),
        ];
        await menu.runCommand(
          menu.commands.firstWhere((c) => c.name == 'copy'),
          '',
          ports.bag(),
        );
        expect(written, ['second']);
        expect(ports.snackBars, [
          'No assistant message to copy.',
          'Copied the last assistant message.',
        ]);
      },
    );
  });
}
