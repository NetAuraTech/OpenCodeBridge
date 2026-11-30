// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'settings_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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

@ProviderFor(AppSettings)
final appSettingsProvider = AppSettingsProvider._();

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
final class AppSettingsProvider
    extends $NotifierProvider<AppSettings, SettingsRepository?> {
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
  AppSettingsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'appSettingsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$appSettingsHash();

  @$internal
  @override
  AppSettings create() => AppSettings();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(SettingsRepository? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<SettingsRepository?>(value),
    );
  }
}

String _$appSettingsHash() => r'bf2827447fa16b065f8bb4e67acc4eb71256ab45';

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

abstract class _$AppSettings extends $Notifier<SettingsRepository?> {
  SettingsRepository? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<SettingsRepository?, SettingsRepository?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<SettingsRepository?, SettingsRepository?>,
              SettingsRepository?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
