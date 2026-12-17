// The structured view's command-menu widget tests (issue #713's split of the
// structured_view_test.dart, following the #712 precedent): the `/` menu and
// its commands plus the `@` mention menu, driven through the REAL widget —
// the live notifier's [CommandMenu] (command_menu.dart) — on the scripted
// fake repository and the fake shared SSE source.
//
// Four groups moved here from structured_view_test.dart, all driven through
// the real view:
//   - the `/` command menu group (issue #46): the menu's open / filter /
//     selection chrome as the view delivers it, the project commands'
//     fetch-and-merge, the picked row's dispatch (the custom commands, the
//     service pickers, the local commands — /help, /clear, /themes, /exit,
//     /debug);
//   - the `@` menu trigger group (issue #56): the trigger's anchoring
//     (the caret-in-token rule, the space / newline close, the cross-trigger
//     non-opening);
//   - the `@` mention menu group (issue #58): the skills + file-search rows,
//     the per-token search and its stale-answer guard, the committed
//     mentions and their send attachments, the fetch retryability
//     (issue #201);
//   - the prompt-menu-taps group (issue #140): a row tap keeps the field
//     focused and lands the cursor where the user types next.
//
// The shared harness (the fakes, the pump helpers, the fixture constants)
// lives in test/support/structured_view_harness.dart; the module's own flat
// contract in command_menu_test.dart.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/sessions/model/event_frame.dart';
import 'package:opencodebridge/core/app/app_info.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/sessions/presentation/structured/structured_session_screen.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/structured_view_harness.dart';

void main() {
  group('StructuredSessionScreen `/` command menu (issue #46)', () {
    testWidgets('typing / at the start opens the menu with the built-ins', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      expect(menuFinder(), findsNothing);
      await typePrompt(tester, '/');
      await tester.pump();

      expect(menuFinder(), findsOneWidget);
      // The menu list is lazy (max 280px): assert the rows in view, the
      // catalog's top.
      expect(commandRowFinder('models'), findsOneWidget);
      expect(commandRowFinder('agents'), findsOneWidget);
      expect(commandRowFinder('compact'), findsOneWidget);
      expect(client.commandCalls, 1);

      // A further keystroke does not re-fetch the project commands.
      await typePrompt(tester, '/mod');
      await tester.pump();
      expect(client.commandCalls, 1);
    });

    testWidgets(
      'the menu renders as a card (background, border, rounded, shadowed)',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        await pump(tester, client: client);
        await typePrompt(tester, '/');
        await tester.pump();

        final card = tester.widget<Container>(
          find.byKey(const ValueKey('structured-command-menu-card')),
        );
        expect(card.decoration, isA<BoxDecoration>());
        final decoration = card.decoration! as BoxDecoration;
        expect(decoration.color, isNotNull);
        expect(decoration.border, isA<Border>());
        expect(decoration.borderRadius, isNotNull);
        expect(decoration.boxShadow, isNotEmpty);
      },
    );

    testWidgets('the empty menu keeps its card and the no-match line', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/zzz');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );
      expect(find.text('No matching command'), findsOneWidget);
    });

    testWidgets('the menu live-filters by name and alias prefix', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/COMP');
      await tester.pump();
      expect(commandRowFinder('compact'), findsOneWidget);
      expect(commandRowFinder('models'), findsNothing);

      await typePrompt(tester, '/eff');
      await tester.pump();
      expect(commandRowFinder('variants'), findsOneWidget);
      expect(commandRowFinder('undo'), findsNothing);
    });

    testWidgets('a slash mid-text does not open the menu', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, 'use a/b');
      await tester.pump();

      expect(menuFinder(), findsNothing);
    });

    testWidgets('a non-matching prefix shows the note and Enter stays put', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/zzz');
      await tester.pump();
      expect(find.text('No matching command'), findsOneWidget);

      await pressEnter(tester);

      expect(client.prompts, isEmpty);
      expect(promptText(tester), '/zzz');
    });

    testWidgets(
      'the project commands are fetched when the menu opens and merged in',
      (tester) async {
        final client = FakeClient(
          details: const [detailIdle],
          commands: const [
            OpencodeCommand(name: 'deploy', description: 'ship it'),
          ],
        );
        await pump(tester, client: client);

        await typePrompt(tester, '/deploy');
        await tester.pump();
        await tester.pump();

        expect(commandRowFinder('deploy'), findsOneWidget);
        expect(find.text('ship it'), findsOneWidget);
        expect(find.text('custom'), findsOneWidget);
      },
    );

    testWidgets('Enter runs the selected command and clears the field', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/compact');
      await tester.pump();
      await pressEnter(tester);

      expect(client.compacts, 1);
      expect(promptText(tester), isEmpty);
    });

    testWidgets('an argument command waits for its argument, then runs', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/rename');
      await tester.pump();
      await pressEnter(tester);

      expect(client.renames, isEmpty);
      expect(promptText(tester), '/rename');

      await typePrompt(tester, '/rename my title');
      await tester.pump();
      await pressEnter(tester);

      expect(client.renames, const [('ses_1', 'my title')]);
      expect(find.text('my title'), findsOneWidget);
    });

    testWidgets('arrow keys move the selection; Enter runs the moved row', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/m');
      await tester.pump();
      expect(commandRowFinder('models'), findsOneWidget);
      expect(commandRowFinder('mcps'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await pressEnter(tester);

      expect(client.mcpsCalls, 1);
      expect(promptText(tester), isEmpty);
      expect(find.text('MCP servers'), findsOneWidget);
    });

    testWidgets(
      'up moves the selection up one row, without jumping to the top',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        await pump(tester, client: client);

        await typePrompt(tester, '/');
        await tester.pump();
        expect(menuFinder(), findsOneWidget);

        // Four downs select `undo` (catalog index 4)…
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
        }
        // …one up returns to `compact` (index 3) — not the top row. The arrows
        // must not move the field's cursor: it stays at the end of the text.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();

        final editable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        expect(
          editable.textEditingValue.selection,
          const TextSelection.collapsed(offset: 1),
          reason: 'the menu owns the arrows; the field cursor stays put',
        );

        await pressEnter(tester);
        await tester.pump();

        expect(
          client.compacts,
          1,
          reason: 'up must land on `compact` (one up)',
        );
        expect(promptText(tester), isEmpty);
      },
    );

    testWidgets('a down after an up moves one row, it is not swallowed', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/');
      await tester.pump();

      // Down to `compact` (index 3), up to `variants` (index 2)…
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
      }
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      // …and a single down returns to `compact`: the first down after an up
      // must not be eaten by the field's cursor moving.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();

      await pressEnter(tester);
      await tester.pump();

      expect(client.compacts, 1, reason: 'the down after the up must run');
      expect(promptText(tester), isEmpty);
    });

    testWidgets('the selection highlight runs edge to edge of the card', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/');
      await tester.pump();

      // The highlight is the row's background: it spans the whole card
      // width, with no padding on either side of it.
      final row = tester.getRect(commandRowFinder('models'));
      final list = tester.getRect(menuFinder());
      expect(
        row.left,
        list.left,
        reason: 'no left padding around the highlight',
      );
      expect(
        row.right,
        list.right,
        reason: 'no right padding around the highlight',
      );
    });

    testWidgets('the menu scrolls to keep the keyboard selection visible', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/');
      await tester.pump();

      // Eight downs select `export` (catalog index 8) — past the visible
      // part of the menu: the list must scroll to keep it on screen.
      for (var i = 0; i < 8; i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.pump(); // the post-frame scroll
      }

      expect(menuScrollPixels(tester), greaterThan(0));

      final row = tester.getRect(commandRowFinder('export'));
      final card = tester.getRect(
        find.byKey(const ValueKey('structured-command-menu-card')),
      );
      expect(row.top, greaterThanOrEqualTo(card.top));
      expect(row.bottom, lessThanOrEqualTo(card.bottom));
    });

    testWidgets('re-typing the token brings the menu back to the top', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        commands: const [
          OpencodeCommand(name: 'zebra', description: 'a'),
          OpencodeCommand(name: 'zoo', description: 'b'),
          OpencodeCommand(name: 'zulu', description: 'c'),
          OpencodeCommand(name: 'zero', description: 'd'),
          OpencodeCommand(name: 'zone', description: 'e'),
          OpencodeCommand(name: 'zoom', description: 'f'),
          OpencodeCommand(name: 'zest', description: 'g'),
          OpencodeCommand(name: 'zip', description: 'h'),
        ],
      );
      await pump(tester, client: client);

      await typePrompt(tester, '/z');
      await tester.pump();
      await tester.pump(); // the custom commands arrive

      for (var i = 0; i < 7; i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.pump();
      }
      expect(menuScrollPixels(tester), greaterThan(0));

      // Back to the bare slash: the selection resets to the top row, and
      // the menu scrolls back with it.
      await typePrompt(tester, '/');
      await tester.pump();
      await tester.pump();
      expect(menuScrollPixels(tester), 0);
    });

    testWidgets('Esc closes the menu by clearing the field', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/models');
      await tester.pump();
      expect(menuFinder(), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(promptText(tester), isEmpty);
      expect(menuFinder(), findsNothing);
    });

    testWidgets('a custom command runs with the typed argument', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        commands: const [
          OpencodeCommand(name: 'deploy', description: 'ship it'),
        ],
      );
      await pump(tester, client: client);

      await typePrompt(tester, '/deploy prod');
      await tester.pump();
      await tester.pump();
      await pressEnter(tester);

      expect(client.commandsRun, const [('ses_1', 'deploy', 'prod')]);
      expect(promptText(tester), isEmpty);
      expect(find.text('Sent /deploy to the session.'), findsOneWidget);
    });

    testWidgets('a failed custom command reports the error', (tester) async {
      final client = FakeClient(
        details: const [detailIdle],
        commands: const [
          OpencodeCommand(name: 'deploy', description: 'ship it'),
        ],
        runCommandError: const SessionsRepositoryError(404, 'not found'),
      );
      await pump(tester, client: client);

      await typePrompt(tester, '/deploy prod');
      await tester.pump();
      await tester.pump();
      await pressEnter(tester);

      expect(client.commandsRun, isEmpty);
      expect(find.text('Could not run /deploy (status 404).'), findsOneWidget);
    });

    testWidgets('`/models` opens the picker; picking sets the model', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        models: const [
          ModelOption(
            id: 'mod1',
            providerId: 'prov1',
            name: 'Model One',
            variants: [],
          ),
        ],
      );
      await pump(tester, client: client);

      await typePrompt(tester, '/models');
      await tester.pump();
      await pressEnter(tester);

      expect(find.text('Switch model'), findsOneWidget);
      await tester.tap(find.text('Model One'));
      await tester.pump();
      await tester.pump();

      expect(client.setModels, const [
        ModelRef(id: 'mod1', providerId: 'prov1'),
      ]);
      expect(find.text('Model set to Model One.'), findsOneWidget);
    });

    testWidgets('the pickers filter their rows with the search field', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        models: const [
          ModelOption(
            id: 'mod1',
            providerId: 'prov1',
            name: 'Model One',
            variants: [],
          ),
          ModelOption(
            id: 'mod2',
            providerId: 'prov2',
            name: 'Model Two',
            variants: [],
          ),
        ],
      );
      await pump(tester, client: client);

      await typePrompt(tester, '/models');
      await tester.pump();
      await pressEnter(tester);

      expect(find.text('Switch model'), findsOneWidget);
      expect(find.text('Model One'), findsOneWidget);
      expect(find.text('Model Two'), findsOneWidget);

      // Typing filters the rows live (the label, case-insensitive).
      await tester.enterText(
        find.byKey(const ValueKey('structured-pick-search')),
        'two',
      );
      await tester.pump();
      expect(find.text('Model One'), findsNothing);
      expect(find.text('Model Two'), findsOneWidget);

      // The hint (the provider) filters too.
      await tester.enterText(
        find.byKey(const ValueKey('structured-pick-search')),
        'prov2',
      );
      await tester.pump();
      expect(find.text('Model One'), findsNothing);
      expect(find.text('Model Two'), findsOneWidget);

      // No match: the rows are replaced by the no-match line.
      await tester.enterText(
        find.byKey(const ValueKey('structured-pick-search')),
        'zzz',
      );
      await tester.pump();
      expect(find.text('Model One'), findsNothing);
      expect(find.text('Model Two'), findsNothing);
      expect(find.text('No match.'), findsOneWidget);
    });

    testWidgets('the picker search picks the first filtered row on Enter', (
      tester,
    ) async {
      final client = FakeClient(
        details: const [detailIdle],
        models: const [
          ModelOption(
            id: 'mod1',
            providerId: 'prov1',
            name: 'Model One',
            variants: [],
          ),
          ModelOption(
            id: 'mod2',
            providerId: 'prov2',
            name: 'Model Two',
            variants: [],
          ),
        ],
      );
      await pump(tester, client: client);

      await typePrompt(tester, '/models');
      await tester.pump();
      await pressEnter(tester);

      expect(find.text('Switch model'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('structured-pick-search')),
        'one',
      );
      await tester.pump();
      await pressEnter(tester);
      await tester.pump();

      expect(client.setModels, const [
        ModelRef(id: 'mod1', providerId: 'prov1'),
      ]);
      expect(find.text('Model set to Model One.'), findsOneWidget);
    });

    testWidgets('`/help` lists the commands', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/help');
      await tester.pump();
      await pressEnter(tester);

      expect(find.text('Commands'), findsOneWidget);
      expect(find.textContaining('/rename'), findsOneWidget);
    });

    testWidgets('`/clear` without a navigation wired reports it', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '/clear');
      await tester.pump();
      await pressEnter(tester);

      expect(find.text('Not available from this screen.'), findsOneWidget);
    });

    testWidgets('`/themes` picks the theme, persists it, and re-themes', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsRepository.load();
      var themeChanges = 0;
      final client = FakeClient(details: const [detailIdle]);
      final events = StreamController<BridgeEvent>.broadcast();

      // The app's root (issue #49): the MaterialApp follows the persisted
      // choice and re-themes in place — the callback re-runs the build,
      // exactly like OpenCodeBridgeApp.
      await tester.pumpWidget(
        ThemedRoot(
          client: client,
          settings: settings,
          events: events.stream,
          onThemeModeChanged: () {
            themeChanges++;
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(
        Theme.of(tester.element(find.text('external session'))).brightness,
        Brightness.light,
      );

      // The alias filters the menu to the one row; Enter runs it.
      await typePrompt(tester, '/theme');
      await tester.pump();
      await pressEnter(tester);
      await tester.pump();

      expect(find.text('Switch theme'), findsOneWidget);
      expect(find.text('Light (current)'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);
      expect(find.text('System'), findsOneWidget);

      await tester.tap(find.text('Dark'));
      await tester.pump();
      await tester.pump();

      // The choice is persisted, the callback fired once...
      expect(settings.themeMode, ThemeMode.dark);
      expect(themeChanges, 1);
      expect(find.text('Theme set to Dark.'), findsOneWidget);
      // ...and it is a local command: nothing reached the shared service,
      // the prompt field is cleared.
      expect(client.commandsRun, isEmpty);
      expect(client.prompts, isEmpty);
      expect(promptText(tester), '');

      // The callback's rebuild re-themes the visible screen live.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        Theme.of(tester.element(find.text('external session'))).brightness,
        Brightness.dark,
      );
    });

    testWidgets('a dark-mode blockquote keeps a readable box', (tester) async {
      // The markdown default boxes quotes in a fixed light color — in dark
      // mode the TUI's light quote color is unreadable on it: the box takes
      // the theme's surface instead, like the code blocks.
      final client = FakeClient(
        details: const [detailIdle],
        messages: const [
          SessionMessage(role: 'assistant', text: 'done\n\n> Note: the note.'),
        ],
      );
      final events = StreamController<BridgeEvent>.broadcast();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionsProvider.overrideWithValue(client),
            eventsSourceProvider.overrideWithValue(
              FakeEventsSource(events.stream),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: StructuredSessionScreen(
              sessionId: 'ses_1',
              title: 'external session',
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final box = tester.widget<DecoratedBox>(
        find.ancestor(
          of: find.textContaining('the note.'),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(
        (box.decoration as BoxDecoration).color,
        ThemeData.dark().colorScheme.surfaceContainerHighest,
      );
    });

    testWidgets(
      '/exit runs the injected exit port, not a hard exit (issue #285)',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        var exited = 0;
        await pump(tester, client: client, exitApp: () => exited++);

        await typePrompt(tester, '/exit');
        await tester.pump();
        await pressEnter(tester);
        await tester.pump();

        // The hard exit is a process concern behind a port: the injected
        // callback ran (and the test process is still alive to observe it,
        // which a real `exit(0)` would have prevented).
        expect(exited, 1);
      },
    );

    testWidgets(
      '/debug shows the injected OS label, not the platform (issue #285)',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        await pump(tester, client: client, osLabel: () => 'fake-os');

        await typePrompt(tester, '/debug');
        await tester.pump();
        await pressEnter(tester);
        await tester.pump();

        // The OS label comes from the injected port, not `Platform`.
        expect(find.textContaining('OS: fake-os'), findsOneWidget);
        // The version line is the stamped app version (issue #285's "App:"
        // line, appDebugVersionLine's home).
        expect(
          find.textContaining('App: OpenCode Bridge $kAppVersion'),
          findsOneWidget,
        );
        // The service section is still rendered from the client's payload.
        expect(find.textContaining('Service:'), findsOneWidget);
      },
    );
  });

  group('StructuredSessionScreen `@` menu trigger (issue #56)', () {
    testWidgets('typing @ at the start opens the menu with no rows', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '@');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );
      // The row provider yields no rows yet: the chrome keeps its card and
      // shows its empty line instead of a list.
      expect(menuFinder(), findsNothing);
      expect(find.text('No matching mention'), findsOneWidget);
      // Opening any menu fetches the project commands once.
      expect(client.commandCalls, 1);
    });

    testWidgets(
      'an @ mid-text opens the menu while the caret is in its token',
      (tester) async {
        final client = FakeClient(details: const [detailIdle]);
        await pump(tester, client: client);

        await typePrompt(tester, 'How is auth handled in @packages/functions');
        await tester.pump();
        // The caret is at the end of the token.
        expect(
          find.byKey(const ValueKey('structured-command-menu-card')),
          findsOneWidget,
        );

        // The caret moves to the middle of the token: the menu stays open.
        setCaret(tester, 'How is auth handled in @pack'.length);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('structured-command-menu-card')),
          findsOneWidget,
        );

        // The caret lands before the token: the menu closes.
        setCaret(tester, 'How is auth handled in '.length);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('structured-command-menu-card')),
          findsNothing,
        );
      },
    );

    testWidgets('a token that does not start with @ does not open the menu', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, 'use a@b');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsNothing,
      );
    });

    testWidgets('a space after the @ closes the menu', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '@ ');
      await tester.pump();

      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsNothing,
      );
    });

    testWidgets('the / menu does not open for @ text and vice versa', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '@');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );
      expect(commandRowFinder('models'), findsNothing);

      await typePrompt(tester, '/');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );
      expect(commandRowFinder('models'), findsOneWidget);
      expect(find.text('No matching mention'), findsNothing);
    });

    testWidgets('Enter with the @ menu open and no rows stays put', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, '@');
      await tester.pump();
      await pressEnter(tester);

      expect(client.prompts, isEmpty);
      expect(promptText(tester), '@');
    });

    testWidgets('a prompt with @ sends the raw text once the menu is closed', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, 'use @x');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );

      // The caret leaves the token: the menu closes, the text stays.
      setCaret(tester, 'use '.length);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsNothing,
      );

      await pressEnter(tester);

      expect(client.prompts, const [('ses_1', 'use @x', null, null)]);
      expect(promptText(tester), isEmpty);
    });

    testWidgets('Esc closes the @ menu by clearing the field', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await typePrompt(tester, 'use @x');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(promptText(tester), isEmpty);
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsNothing,
      );
    });
  });

  group('StructuredSessionScreen `@` mention menu (issue #58)', () {
    FakeClient fakeClient({
      List<SkillOption> skills = const [],
      List<String> files = const [],
      List<OpencodeCommand> commands = const [],
    }) => FakeClient(
      details: const [detailIdle],
      skills: skills,
      filesFound: files,
      commands: commands,
    );

    testWidgets('a bare @ lists the session skills, then the working '
        "directory's files", (tester) async {
      final client = fakeClient(
        skills: const [
          SkillOption(
            id: 'a11y',
            name: 'A11y',
            description: 'Accessibility checks',
          ),
        ],
        files: const ['src/main.dart', 'README.md'],
      );
      await pump(tester, client: client);

      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();

      expect(commandRowFinder('skill:a11y'), findsOneWidget);
      expect(find.text('Accessibility checks'), findsOneWidget);
      expect(commandRowFinder('file:src/main.dart'), findsOneWidget);
      expect(commandRowFinder('file:README.md'), findsOneWidget);
      // The skills sit above the files (the TUI's order).
      expect(
        tester.getTopLeft(commandRowFinder('skill:a11y')).dy,
        lessThan(tester.getTopLeft(commandRowFinder('file:README.md')).dy),
      );
      // The file list is the service's search, queried for the token.
      expect(client.fileQueries, const [('ses_1', '')]);
      expect(client.skillCalls, 1);
    });

    testWidgets(
      'the file rows are re-queried per token, and a stale answer never lands',
      (tester) async {
        final client = fakeClient();
        client.fileResults = const [
          ['zzz.txt'], // the '' token: stale by the end
          ['aa.txt'], // the 'a' token
        ];
        client.findFilesGate = Completer<void>();
        await pump(tester, client: client);

        await typePrompt(tester, '@');
        await tester.pump();

        await typePrompt(tester, '@a');
        await tester.pump();

        client.findFilesGate!.complete();
        await tester.pump();
        await tester.pump();

        expect(client.fileQueries, const [('ses_1', ''), ('ses_1', 'a')]);
        expect(commandRowFinder('file:aa.txt'), findsOneWidget);
        expect(commandRowFinder('file:zzz.txt'), findsNothing);
      },
    );

    testWidgets(
      'late-arriving skills keep the in-flight file rows for the same token',
      (tester) async {
        // The file search for the token is in flight when the session's
        // skills land: the menu re-syncs for the new skills, but the
        // in-flight file rows must still land when their query completes —
        // no re-query for the unchanged token (issue #202).
        final client = fakeClient(
          skills: const [
            SkillOption(
              id: 'main',
              name: 'Main',
              description: 'Accessibility checks',
            ),
          ],
          files: const ['src/main.dart'],
        );
        client.findFilesGate = Completer<void>();
        client.skillGate = Completer<void>();
        await pump(tester, client: client);

        await typePrompt(tester, '@ma');
        await tester.pump();
        await tester.pump();

        // The file search for the token is in flight: the menu keeps its
        // (empty) rows on screen until the rows land.
        expect(find.text('No matching mention'), findsOneWidget);
        expect(client.fileQueries, const [('ses_1', 'ma')]);
        expect(client.skillCalls, 1);

        // The skills land while the search is still in flight: the menu
        // re-syncs for them.
        client.skillGate!.complete();
        await tester.pump();
        await tester.pump();

        // No file rows yet (the search is in flight), and the token was not
        // re-queried by the re-sync.
        expect(commandRowFinder('file:src/main.dart'), findsNothing);
        expect(client.fileQueries, const [('ses_1', 'ma')]);

        // The file search lands: the menu settles on the full rows — the
        // skills above the files — for the same token.
        client.findFilesGate!.complete();
        await tester.pump();
        await tester.pump();

        expect(client.fileQueries, const [
          ('ses_1', 'ma'),
        ], reason: 'the unchanged token must not be re-queried');
        expect(commandRowFinder('skill:main'), findsOneWidget);
        expect(commandRowFinder('file:src/main.dart'), findsOneWidget);
        expect(
          tester.getTopLeft(commandRowFinder('skill:main')).dy,
          lessThan(
            tester.getTopLeft(commandRowFinder('file:src/main.dart')).dy,
          ),
        );
      },
    );

    testWidgets('a menu rebuild while the search is in flight keeps the token '
        'queried once', (tester) async {
      // The project's custom commands (and then the session's skills)
      // land — the bar's menus are rebuilt — while the file search for
      // the token is in flight: each re-sync re-runs the row provider
      // for the same token — the search is awaited, never re-queried,
      // and its rows land (issue #202).
      final client = fakeClient(
        skills: const [
          SkillOption(
            id: 'main',
            name: 'Main',
            description: 'Accessibility checks',
          ),
        ],
        files: const ['src/main.dart'],
        commands: const [
          OpencodeCommand(name: 'deploy', description: 'Deploy the app'),
        ],
      );
      client.findFilesGate = Completer<void>();
      client.commandsGate = Completer<void>();
      client.skillGate = Completer<void>();
      await pump(tester, client: client);

      await typePrompt(tester, '@ma');
      await tester.pump();
      await tester.pump();

      // The search for the token is in flight: the menu keeps its (empty)
      // rows on screen, the token queried once.
      expect(find.text('No matching mention'), findsOneWidget);
      expect(client.fileQueries, const [('ses_1', 'ma')]);
      expect(client.skillCalls, 1);
      expect(client.commandCalls, 1);

      // The commands land: the bar re-syncs for the rebuilt menus.
      client.commandsGate!.complete();
      await tester.pump();
      await tester.pump();

      // The search for the same token was not re-fired...
      expect(client.fileQueries, const [('ses_1', 'ma')]);
      expect(commandRowFinder('file:src/main.dart'), findsNothing);

      // The skills land: the bar re-syncs again — still no re-fire.
      client.skillGate!.complete();
      await tester.pump();
      await tester.pump();
      expect(client.fileQueries, const [('ses_1', 'ma')]);

      // The search completes: the menu settles on the full rows, the
      // skills above the files.
      client.findFilesGate!.complete();
      await tester.pump();
      await tester.pump();

      expect(client.fileQueries, const [
        ('ses_1', 'ma'),
      ], reason: 'the unchanged token must not be re-queried');
      expect(commandRowFinder('skill:main'), findsOneWidget);
      expect(commandRowFinder('file:src/main.dart'), findsOneWidget);
      expect(
        tester.getTopLeft(commandRowFinder('skill:main')).dy,
        lessThan(tester.getTopLeft(commandRowFinder('file:src/main.dart')).dy),
      );
    });

    testWidgets('picking a file row inserts the mention in place of its '
        'token, the cursor after it, the menu closed', (tester) async {
      final client = fakeClient(files: const ['src/main.dart']);
      await pump(tester, client: client);

      await typePrompt(tester, 'please read @sr');
      await tester.pump();
      await tester.pump();

      expect(client.fileQueries, const [('ses_1', 'sr')]);
      await tester.tap(commandRowFinder('file:src/main.dart'));
      await tester.pump();
      await tester.pump();

      // The mention lands with a trailing space (issue #140), the cursor
      // after it.
      expect(promptText(tester), 'please read @src/main.dart ');
      expect(caret(tester), promptText(tester).length);
      // The mention's own tail text is not a filter token: the menu stays
      // closed.
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsNothing,
      );
    });

    testWidgets(
      'a committed mention deletes as one unit, Backspace backward and Delete forward',
      (tester) async {
        final client = fakeClient(files: const ['src/main.dart']);
        await pump(tester, client: client);

        await typePrompt(tester, 'please read @sr');
        await tester.pump();
        await tester.pump();
        await tester.tap(commandRowFinder('file:src/main.dart'));
        await tester.pump();
        await tester.pump();

        // The trailing space (issue #140) goes first, then the mention
        // whole — not one char at a time.
        await tester.showKeyboard(find.byKey(promptInput));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.backspace);
        await tester.pump();
        expect(promptText(tester), 'please read @src/main.dart');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.backspace);
        await tester.pump();
        expect(promptText(tester), 'please read ');

        // Delete from before the mention removes it forward (its trailing
        // space is a plain character and stays).
        await typePrompt(tester, 'please read @sr');
        await tester.pump();
        await tester.pump();
        await tester.tap(commandRowFinder('file:src/main.dart'));
        await tester.pump();
        await tester.pump();
        setCaret(tester, 'please read '.length);
        await tester.showKeyboard(find.byKey(promptInput));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.delete);
        await tester.pump();
        expect(promptText(tester), 'please read  ');
      },
    );

    testWidgets('multiple mentions coexist, and each occurrence sends '
        'one attachment', (tester) async {
      final client = fakeClient(
        skills: const [
          SkillOption(
            id: 'a11y',
            name: 'A11y',
            description: 'Accessibility checks',
          ),
        ],
        files: const ['src/main.dart'],
      );
      await pump(tester, client: client);

      // A skill mention and a file mention in one prompt.
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      await tester.tap(commandRowFinder('skill:a11y'));
      await tester.pump();
      await tester.pump();
      expect(promptText(tester), '@a11y ');

      await typePrompt(tester, '@a11y and @');
      await tester.pump();
      await tester.pump();
      await tester.tap(commandRowFinder('file:src/main.dart'));
      await tester.pump();
      await tester.pump();
      expect(promptText(tester), '@a11y and @src/main.dart ');

      await pressEnter(tester);
      await tester.pump();

      final sent = client.prompts.single;
      expect(sent.$1, 'ses_1');
      expect(sent.$2, '@a11y and @src/main.dart');
      expect(sent.$3, [
        {'uri': 'file:///x/src/main.dart'},
      ]);
      expect(sent.$4, [
        {'id': 'a11y'},
      ]);
      expect(promptText(tester), isEmpty);

      // The same file twice: two file attachments, no skills.
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      await tester.tap(commandRowFinder('file:src/main.dart'));
      await tester.pump();
      await tester.pump();
      await typePrompt(tester, '@src/main.dart and @');
      await tester.pump();
      await tester.pump();
      await tester.tap(commandRowFinder('file:src/main.dart'));
      await tester.pump();
      await tester.pump();

      await pressEnter(tester);
      await tester.pump();

      expect(client.prompts.last.$3, const [
        {'uri': 'file:///x/src/main.dart'},
        {'uri': 'file:///x/src/main.dart'},
      ]);
      expect(client.prompts.last.$4, isNull);
    });

    testWidgets('a first failed skills fetch stays retryable: the @ menu '
        'shows the skills after the next open succeeds (issue #201)', (
      tester,
    ) async {
      final client = fakeClient();
      client.skillResults = const [
        [], // the first open's fetch fails...
        [
          SkillOption(id: 'a11y', name: 'A11y', description: 'Accessibility'),
        ], // ...the re-open's fetch succeeds.
      ];
      client.skillError = SessionsRepositoryError(500, 'skill registry');
      await pump(tester, client: client);

      // The first @ open: the fetch fails. The failure stays silent — no
      // unhandled error, no error state — and the menu shows no skill rows.
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      expect(client.skillCalls, 1);
      expect(find.text('Could not'), findsNothing);
      expect(commandRowFinder('skill:a11y'), findsNothing);
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsOneWidget,
      );

      // The @ leaves its token (a space closes the menu), then a fresh @
      // re-opens it: the failed fetch is retried and the skill rows land.
      await typePrompt(tester, '@ ');
      await tester.pump();
      client.skillError = null;
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      expect(client.skillCalls, 2);
      expect(commandRowFinder('skill:a11y'), findsOneWidget);
    });

    testWidgets('a successful skills fetch keeps its result for the rest of '
        'the visit (issue #201)', (tester) async {
      final client = fakeClient(
        skills: const [
          SkillOption(id: 'a11y', name: 'A11y', description: 'Accessibility'),
        ],
      );
      await pump(tester, client: client);

      // The first @ open fetches and shows the skill rows.
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      expect(client.skillCalls, 1);
      expect(commandRowFinder('skill:a11y'), findsOneWidget);

      // A later @ open (the token closed, then re-typed) shows the kept
      // result: no second fetch.
      await typePrompt(tester, '@ ');
      await tester.pump();
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      expect(client.skillCalls, 1);
      expect(commandRowFinder('skill:a11y'), findsOneWidget);
    });

    testWidgets('while a skills fetch is in flight, further @ opens start no '
        'duplicate fetch (issue #201)', (tester) async {
      final client = fakeClient(
        skills: const [
          SkillOption(id: 'a11y', name: 'A11y', description: 'Accessibility'),
        ],
      );
      client.skillGate = Completer<void>();
      await pump(tester, client: client);

      // The first @ open starts the fetch, held in flight.
      await typePrompt(tester, '@');
      await tester.pump();
      expect(client.skillCalls, 1);
      expect(commandRowFinder('skill:a11y'), findsNothing);

      // The @ leaves its token, then a fresh @ re-opens while the fetch is
      // still in flight: no duplicate fetch starts.
      await typePrompt(tester, '@ ');
      await tester.pump();
      await typePrompt(tester, '@');
      await tester.pump();
      await tester.pump();
      expect(client.skillCalls, 1);

      // The held fetch resolves: the single fetch's result lands on the open
      // menu.
      client.skillGate!.complete();
      await tester.pump();
      await tester.pump();
      expect(client.skillCalls, 1);
      expect(commandRowFinder('skill:a11y'), findsOneWidget);
    });
  });

  group('StructuredSessionScreen prompt menu taps keep the field focused '
      '(issue #140)', () {
    /// The prompt field's own focus node: the node a keystroke must reach.
    FocusNode promptFocus(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).focusNode;

    testWidgets('tapping an @ menu row inserts the mention and the field '
        'keeps the primary focus', (tester) async {
      final client = FakeClient(
        details: const [detailIdle],
        skills: const [
          SkillOption(id: 'a11y', name: 'A11y', description: 'Accessibility'),
        ],
        filesFound: const ['src/main.dart'],
      );
      await pump(tester, client: client);

      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await typePrompt(tester, 'please read @sr');
      await tester.pump();
      await tester.pump();
      expect(menuFinder(), findsOneWidget);
      expect(promptFocus(tester).hasPrimaryFocus, isTrue);

      await tester.tap(commandRowFinder('file:src/main.dart'));
      await tester.pump();
      await tester.pump();

      // The menu closed, the mention landed with its trailing space, and the
      // field never lost focus: the soft keyboard stays up, the next
      // keystroke goes straight into the field.
      expect(menuFinder(), findsNothing);
      expect(promptText(tester), 'please read @src/main.dart ');
      expect(
        promptFocus(tester).hasPrimaryFocus,
        isTrue,
        reason: 'a row tap must not steal the field\'s primary focus',
      );
    });

    testWidgets('tapping an @ skill row keeps the focus and lands the cursor '
        'after the trailing space', (tester) async {
      final client = FakeClient(
        details: const [detailIdle],
        skills: const [
          SkillOption(id: 'a11y', name: 'A11y', description: 'Accessibility'),
        ],
      );
      await pump(tester, client: client);

      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await typePrompt(tester, 'use the @a11');
      await tester.pump();
      await tester.pump();
      expect(menuFinder(), findsOneWidget);

      await tester.tap(commandRowFinder('skill:a11y'));
      await tester.pump();
      await tester.pump();

      expect(promptText(tester), 'use the @a11y ');
      expect(caret(tester), 'use the @a11y '.length);
      expect(promptFocus(tester).hasPrimaryFocus, isTrue);
      // The caret right after the inserted mention (and its space) is not a
      // live filter token: the suppression holds, the menu stays closed.
      expect(
        find.byKey(const ValueKey('structured-command-menu-card')),
        findsNothing,
      );
    });

    testWidgets('the trailing space goes first on Backspace, then the whole '
        'mention', (tester) async {
      final client = FakeClient(
        details: const [detailIdle],
        filesFound: const ['src/main.dart'],
      );
      await pump(tester, client: client);

      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await typePrompt(tester, '@sr');
      await tester.pump();
      await tester.pump();
      await tester.tap(commandRowFinder('file:src/main.dart'));
      await tester.pump();
      await tester.pump();

      // First Backspace: the trailing space. Next: the whole mention.
      await tester.showKeyboard(find.byKey(promptInput));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(promptText(tester), '@src/main.dart');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(promptText(tester), isEmpty);
    });

    testWidgets('tapping a / menu row runs the command, clears the field, '
        'and keeps the focus', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await typePrompt(tester, '/compact');
      await tester.pump();
      expect(menuFinder(), findsOneWidget);

      await tester.tap(commandRowFinder('compact'));
      await tester.pump();
      await tester.pump();

      expect(client.compacts, 1);
      expect(promptText(tester), isEmpty);
      expect(
        promptFocus(tester).hasPrimaryFocus,
        isTrue,
        reason: 'after the command runs, typing goes straight back in',
      );
    });

    testWidgets('tapping a / row that waits for its argument keeps the menu '
        'held and the focus, and the argument types straight in', (
      tester,
    ) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await typePrompt(tester, '/rename');
      await tester.pump();
      expect(menuFinder(), findsOneWidget);

      await tester.tap(commandRowFinder('rename'));
      await tester.pump();
      await tester.pump();

      // The command waits for its argument: the menu holds, the field keeps
      // the focus so the argument is typed without tapping again.
      expect(menuFinder(), findsOneWidget);
      expect(client.renames, isEmpty);
      expect(promptFocus(tester).hasPrimaryFocus, isTrue);

      await typePrompt(tester, '/rename my title');
      await tester.pump();
      await pressEnter(tester);
      expect(client.renames, const [('ses_1', 'my title')]);
    });

    testWidgets('after a row tap the keyboard menu controls behave as if the '
        'row had been picked with Enter', (tester) async {
      final client = FakeClient(details: const [detailIdle]);
      await pump(tester, client: client);

      await tester.tap(find.byKey(promptInput));
      await tester.pump();
      await typePrompt(tester, '/re');
      await tester.pump();
      expect(menuFinder(), findsOneWidget);

      // Tap the `rename` row: the argument is missing, so the menu holds —
      // exactly as Enter on it would.
      await tester.tap(commandRowFinder('rename'));
      await tester.pump();
      await tester.pump();
      expect(menuFinder(), findsOneWidget);

      // The arrows still drive the menu selection (the field owns the keys,
      // the cursor does not move): down lands on `rename`, the second row.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      expect(
        editable.textEditingValue.selection,
        const TextSelection.collapsed(offset: 3),
        reason: 'the menu owns the arrows; the field cursor stays put',
      );
      await pressEnter(tester);
      expect(client.renames, isEmpty); // rename holds: no argument yet
      expect(promptText(tester), '/re');

      // Escape still dismisses the menu by clearing the field.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(promptText(tester), isEmpty);
      expect(menuFinder(), findsNothing);
    });
  });
}
