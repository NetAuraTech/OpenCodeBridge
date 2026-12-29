/// The Settings tab's AFK agent section's tests (issue #711, spec #698): the
/// section moved out of the settings widget file into the afk domain's
/// presentation (`lib/afk/presentation/afk_section.dart` — the afk domain's
/// first presentation directory), and its widget tests follow it here — the
/// same seams the settings-tab tests drove (the `appSettingsProvider`
/// override with the persisted settings, the `appActionsProvider` bag's
/// `onAfkChanged` hook), through the `SettingsTab`'s rendering of the section
/// (the server-mode branch is the tab's render seam).
///
/// The section's behavior is pinned exactly as before the move: the cap and
/// the model committing on the done action and on focus loss (issue #419),
/// the cap's 1–10 bounds, the model's `provider/model[#variant]` shape, and
/// the persistence of every committed value. A change to the afk concern now
/// touches one domain's test file, not the settings tab's.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
// `hide AppMode`: the providers file carries a notifier class with the enum's
// name; this file wants the enum only.
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The [FocusNode] of the field carrying [key]: the node a focus loss must
/// release before the field can commit on blur.
///
/// [key] is a [Key], not a [ValueKey]: `ValueKey.==` compares
/// `runtimeType`, so a raw `ValueKey` (i.e. `ValueKey<dynamic>`) never
/// matches the field's const `ValueKey<String>`, and `find.byKey` would
/// come up empty.
FocusNode focusNodeOf(WidgetTester tester, Key key) => tester
    .widget<EditableText>(
      find.descendant(of: find.byKey(key), matching: find.byType(EditableText)),
    )
    .focusNode;

void main() {
  Future<SettingsRepository> pumpSettings(
    WidgetTester tester, {
    AppMode mode = AppMode.client,
    Uri? localBridgeUri,
    VoidCallback? onAfkChanged,
  }) async {
    final settings = await SettingsRepository.load();
    // The section reads its domain inputs from the app-level kept-alive
    // providers (ADR-0011) rather than receiving them as constructor args:
    // the constructor-injection fakes map one-to-one onto these overrides.
    // The mode entry picks the server-mode render branch (the settings tab's
    // seam — client mode has no bridge to arm the AFK system on).
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          appModeProvider.overrideWithValue(
            AppModeEntry(mode: mode, localBridgeUri: localBridgeUri),
          ),
          appActionsProvider.overrideWithValue(
            AppActionsBag(onAfkChanged: onAfkChanged),
          ),
        ],
        child: MaterialApp(home: Scaffold(body: SettingsTab())),
      ),
    );
    await tester.pump();
    if (mode == AppMode.server) {
      // Server mode's AFK section lives on its own Settings tab (issue #804).
      final tab = find.byKey(const ValueKey('settings-tab-afk'));
      await tester.ensureVisible(tab);
      await tester.pumpAndSettle();
      await tester.tap(tab);
      await tester.pumpAndSettle();
    }
    return settings;
  }

  /// The AFK agent section sits mid-list: drag until [target] is built and
  /// visible, re-centred so every scroll-then-interact call lands
  /// comfortably (the settings-tab test's pattern).
  Future<void> scrollSettings(WidgetTester tester, Finder target) async {
    await tester.dragUntilVisible(
      target,
      find.byType(ListView),
      const Offset(0, -200),
    );
    // Element is a BuildContext: re-center [target] in the scrollable.
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pumpAndSettle();
  }

  group('AfkSection (spec #376, T1)', () {
    testWidgets(
      'server mode shows the section with the cap and the model, and no '
      'global arming toggle (arming is per project, a later ticket)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        );

        await scrollSettings(
          tester,
          find.byKey(const ValueKey('afk-parallel-orbs')),
        );
        expect(find.byKey(const ValueKey('afk-parallel-orbs')), findsOneWidget);
        expect(find.byKey(const ValueKey('afk-model')), findsOneWidget);
        // The global arming toggle is gone (arming is per repo identity).
        expect(find.byKey(const ValueKey('afk-enabled')), findsNothing);
      },
    );

    testWidgets('client mode shows no AFK section', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpSettings(tester, mode: AppMode.client);

      // Client mode has no AFK tab at all (issue #804).
      expect(find.byKey(const ValueKey('settings-tab-afk')), findsNothing);
      expect(find.byKey(const ValueKey('afk-enabled')), findsNothing);
      expect(find.byKey(const ValueKey('afk-parallel-orbs')), findsNothing);
      expect(find.byKey(const ValueKey('afk-model')), findsNothing);
    });

    testWidgets('the cap commits a valid value and notifies the bridge', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('afk-parallel-orbs')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('afk-parallel-orbs')),
        '7',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(settings.afkParallelOrbs, 7);
      expect(changes, 1);
      expect((await SettingsRepository.load()).afkParallelOrbs, 7);
    });

    testWidgets('the cap rejects an out-of-bounds value and saves nothing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(
        tester,
        find.byKey(const ValueKey('afk-parallel-orbs')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('afk-parallel-orbs')),
        '11',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      // Out of the 1–10 bounds: a problem is shown, nothing is saved.
      expect(find.textContaining('between 1 and 10'), findsOneWidget);
      expect(settings.afkParallelOrbs, 5);
      expect(changes, 0);
    });

    testWidgets('the model commits a valid value and notifies the bridge', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
      await tester.enterText(
        find.byKey(const ValueKey('afk-model')),
        'zhipu/glm-4.7',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(settings.afkModel, 'zhipu/glm-4.7');
      expect(changes, 1);
      expect((await SettingsRepository.load()).afkModel, 'zhipu/glm-4.7');
    });

    testWidgets('the model rejects a malformed value and saves nothing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );

      await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
      await tester.enterText(
        find.byKey(const ValueKey('afk-model')),
        'no-slash-here',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(find.textContaining('"provider/model"'), findsOneWidget);
      expect(settings.afkModel, '');
      expect(changes, 0);
    });

    testWidgets(
      'the model commits on focus loss (no keypress) and notifies the bridge',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        var changes = 0;
        final settings = await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          onAfkChanged: () => changes++,
        );

        await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
        await tester.enterText(
          find.byKey(const ValueKey('afk-model')),
          'zhipu/glm-4.7',
        );
        final modelFocus = focusNodeOf(tester, const ValueKey('afk-model'));
        expect(modelFocus.hasPrimaryFocus, isTrue);

        // No Enter, no done action: the user moves on to the cap field, and
        // the focus loss is what must commit the typed model (issue #419).
        await tester.tap(find.byKey(const ValueKey('afk-parallel-orbs')));
        await tester.pump();
        expect(modelFocus.hasPrimaryFocus, isFalse);

        expect(settings.afkModel, 'zhipu/glm-4.7');
        expect(changes, 1);
        expect((await SettingsRepository.load()).afkModel, 'zhipu/glm-4.7');
      },
    );

    testWidgets('clearing the model and losing focus removes the pinned key', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {
        'afk.model': 'zhipu/glm-4.7',
      });
      var changes = 0;
      final settings = await pumpSettings(
        tester,
        mode: AppMode.server,
        localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
        onAfkChanged: () => changes++,
      );
      expect(settings.afkModel, 'zhipu/glm-4.7');

      await scrollSettings(tester, find.byKey(const ValueKey('afk-model')));
      await tester.enterText(find.byKey(const ValueKey('afk-model')), '');
      await tester.tap(find.byKey(const ValueKey('afk-parallel-orbs')));
      await tester.pump();

      expect(settings.afkModel, '');
      expect(changes, 1);
      expect((await SettingsRepository.load()).afkModel, '');
    });

    testWidgets(
      'the cap commits on focus loss (no keypress) and notifies the bridge',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        var changes = 0;
        final settings = await pumpSettings(
          tester,
          mode: AppMode.server,
          localBridgeUri: Uri.parse('http://127.0.0.1:48201/'),
          onAfkChanged: () => changes++,
        );

        await scrollSettings(
          tester,
          find.byKey(const ValueKey('afk-parallel-orbs')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('afk-parallel-orbs')),
          '7',
        );
        final capFocus = focusNodeOf(
          tester,
          const ValueKey('afk-parallel-orbs'),
        );
        expect(capFocus.hasPrimaryFocus, isTrue);

        // The user moves on to the model field: the focus loss must commit
        // the typed cap, with no keypress in between (issue #419).
        await tester.tap(find.byKey(const ValueKey('afk-model')));
        await tester.pump();
        expect(capFocus.hasPrimaryFocus, isFalse);

        expect(settings.afkParallelOrbs, 7);
        expect(changes, 1);
        expect((await SettingsRepository.load()).afkParallelOrbs, 7);
      },
    );
  });
}
