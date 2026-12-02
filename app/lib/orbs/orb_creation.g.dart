// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'orb_creation.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The create-orb wizard's tab-scoped state (issue #96, spec §9.3,
/// ADR-0011): the bottom sheet renders it through `ref.watch`, and the create
/// POST is tracked against the tab-scoped controller, so closing the sheet
/// mid-boot keeps the creation alive. The tab keeps this autoDispose provider
/// alive with a no-op listen (tab scope — it outlives the sheet), and the
/// sheet is its only watcher, so the staged boot log updates re-render the
/// sheet alone, not the card grid behind it.

@ProviderFor(OrbCreation)
final orbCreationProvider = OrbCreationProvider._();

/// The create-orb wizard's tab-scoped state (issue #96, spec §9.3,
/// ADR-0011): the bottom sheet renders it through `ref.watch`, and the create
/// POST is tracked against the tab-scoped controller, so closing the sheet
/// mid-boot keeps the creation alive. The tab keeps this autoDispose provider
/// alive with a no-op listen (tab scope — it outlives the sheet), and the
/// sheet is its only watcher, so the staged boot log updates re-render the
/// sheet alone, not the card grid behind it.
final class OrbCreationProvider
    extends $NotifierProvider<OrbCreation, OrbCreationState> {
  /// The create-orb wizard's tab-scoped state (issue #96, spec §9.3,
  /// ADR-0011): the bottom sheet renders it through `ref.watch`, and the create
  /// POST is tracked against the tab-scoped controller, so closing the sheet
  /// mid-boot keeps the creation alive. The tab keeps this autoDispose provider
  /// alive with a no-op listen (tab scope — it outlives the sheet), and the
  /// sheet is its only watcher, so the staged boot log updates re-render the
  /// sheet alone, not the card grid behind it.
  OrbCreationProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'orbCreationProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$orbCreationHash();

  @$internal
  @override
  OrbCreation create() => OrbCreation();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(OrbCreationState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<OrbCreationState>(value),
    );
  }
}

String _$orbCreationHash() => r'02396cf1fd8be3d350dff842911ba6032ebef767';

/// The create-orb wizard's tab-scoped state (issue #96, spec §9.3,
/// ADR-0011): the bottom sheet renders it through `ref.watch`, and the create
/// POST is tracked against the tab-scoped controller, so closing the sheet
/// mid-boot keeps the creation alive. The tab keeps this autoDispose provider
/// alive with a no-op listen (tab scope — it outlives the sheet), and the
/// sheet is its only watcher, so the staged boot log updates re-render the
/// sheet alone, not the card grid behind it.

abstract class _$OrbCreation extends $Notifier<OrbCreationState> {
  OrbCreationState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<OrbCreationState, OrbCreationState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<OrbCreationState, OrbCreationState>,
              OrbCreationState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
