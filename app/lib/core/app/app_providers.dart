import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'app_mode.dart' as app_mode;

part 'app_providers.g.dart';

/// The mode's facts (issue #469): the chosen mode ([AppModeEntry.mode],
/// `null` until the root has made a choice — and the mode choice screen is
/// up — or a server-mode start failed and the choice screen stays),
/// [localBridgeUri] (where the embedded bridge listens in server mode;
/// carried as-is in client mode, where it is the previous server bridge's
/// URI if a server entry ran before it), and [serverError] (the last
/// bridge-start failure the mode choice screen shows).
///
/// The enum import is prefixed (`as app_mode`) because this library's
/// notifier class carries the enum's name; the field's own name must not
/// shadow the prefix, so the enum's type goes through it.
class AppModeEntry {
  const AppModeEntry({this.mode, this.localBridgeUri, this.serverError});

  final app_mode.AppMode? mode;
  final Uri? localBridgeUri;
  final String? serverError;
}

/// The app-level, kept-alive home of the app's mode (issue #469): the
/// root's imperative boot seeds the entry when it makes (or re-makes) the
/// choice — server success, server failure, or client entry — and the
/// presentation reads it through `ref.watch(appModeProvider)` instead of
/// receiving the mode down the shell's callback chain. The mode is `null`
/// until the root seeds it: the mode choice screen is up (desktop), or the
/// spinner (client-only platforms).
///
/// **Replaces the hand-rolled mode threading**: the mode, the local bridge
/// URI, and the server error are no longer root fields passed to the shell
/// and the mode choice screen; they are the provider's state, and the
/// [ref.onDispose] drops the entry when the kept-alive provider goes away
/// (the container tearing down at app exit).
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `appModeProvider.overrideWithValue(entry)`.
@Riverpod(keepAlive: true)
class AppMode extends _$AppMode {
  AppModeEntry _bound = const AppModeEntry();

  /// The entry, or the empty one until the root seeds it.
  AppModeEntry get entry => _bound;

  @override
  AppModeEntry build() {
    // Structural disposal: drop the entry when the kept-alive provider goes
    // away (the container tears down at app exit).
    ref.onDispose(() => _bound = const AppModeEntry());
    return const AppModeEntry();
  }

  /// Seeds the provider with the entry of the (re-)entry the root is making:
  /// the chosen mode (`null` on a failed server start), the local bridge
  /// URI, and the server error. Replaces the previous seed, so a re-entry
  /// never leaves a consumer pointed at a stale choice.
  void bind(AppModeEntry entry) {
    _bound = entry;
    state = entry;
  }
}
