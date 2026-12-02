import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'settings_repository.dart';

part 'settings_providers.g.dart';

/// The app-level, kept-alive home of the persisted app settings (ADR-0011):
/// the plain [SettingsRepository] (the SharedPreferences-backed data layer)
/// lives for the app's life, **seeded by the app root** after its async load —
/// the root keeps its imperative orchestration of the boot in this phase (the
/// root collapse to providers is a later phase). The settings presentation
/// reads it through `ref.watch(appSettingsProvider)` instead of receiving it
/// down the shell's callback chain.
///
/// **Replaces the hand-rolled settings threading** (ADR-0011): the settings
/// object is no longer a field passed down the shell's callback chain; it is
/// the provider's state, and `ref.onDispose` drops the reference when the
/// kept-alive provider goes away (the container tearing down at app exit).
///
/// A test's constructor-injection fake maps one-to-one onto an override:
/// `appSettingsProvider.overrideWithValue(fake)`.
@Riverpod(keepAlive: true)
class AppSettings extends _$AppSettings {
  SettingsRepository? _bound;

  /// The loaded repository, or `null` until the root seeds it.
  SettingsRepository? get repository => _bound;

  @override
  SettingsRepository? build() {
    // Structural disposal: drop the reference when the kept-alive provider
    // goes away (the container tears down at app exit).
    ref.onDispose(() => _bound = null);
    return null;
  }

  /// Seeds the provider from the settings the app root loaded (once, after
  /// the async load). The presentation then reads them live.
  void bind(SettingsRepository settings) {
    _bound = settings;
    state = settings;
  }
}
