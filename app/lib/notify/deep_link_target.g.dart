// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'deep_link_target.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The one-shot deep-link target (issue #287): who a tapped notification
/// should open, and the one-shot's lifecycle — when it is consumed and when
/// it is cleared. One provider owns it; before this extraction the same
/// one-shot was patched in five places (the notify layer's buffer and
/// re-listenable stream, two fields on the shell, a consume callback, and a
/// pending field on each tab), none of them a module.
///
/// The provider is a stable owner: it is kept alive across shell remounts
/// (a re-login, a reconnect), so a target that arrived while the shell was
/// away is still on the provider when the shell comes back — a remounted
/// shell re-reads it (and its tab opens it on its next load) instead of the
/// link being dropped or swallowed into a "quiet" stream.
///
/// The two target kinds — a session id and a container name — are exclusive:
/// a new link replaces whatever was pending, clearing the one of the other
/// kind, so the provider always holds at most one target.
///
/// No widget, no `setState`, no [BuildContext]: the provider is
/// unit-testable flat (set a target, consume it, assert the cleared state),
/// and the shell and the tabs read it exactly as before this extraction.

@ProviderFor(DeepLinkTarget)
final deepLinkTargetProvider = DeepLinkTargetProvider._();

/// The one-shot deep-link target (issue #287): who a tapped notification
/// should open, and the one-shot's lifecycle — when it is consumed and when
/// it is cleared. One provider owns it; before this extraction the same
/// one-shot was patched in five places (the notify layer's buffer and
/// re-listenable stream, two fields on the shell, a consume callback, and a
/// pending field on each tab), none of them a module.
///
/// The provider is a stable owner: it is kept alive across shell remounts
/// (a re-login, a reconnect), so a target that arrived while the shell was
/// away is still on the provider when the shell comes back — a remounted
/// shell re-reads it (and its tab opens it on its next load) instead of the
/// link being dropped or swallowed into a "quiet" stream.
///
/// The two target kinds — a session id and a container name — are exclusive:
/// a new link replaces whatever was pending, clearing the one of the other
/// kind, so the provider always holds at most one target.
///
/// No widget, no `setState`, no [BuildContext]: the provider is
/// unit-testable flat (set a target, consume it, assert the cleared state),
/// and the shell and the tabs read it exactly as before this extraction.
final class DeepLinkTargetProvider
    extends $NotifierProvider<DeepLinkTarget, DeepLink?> {
  /// The one-shot deep-link target (issue #287): who a tapped notification
  /// should open, and the one-shot's lifecycle — when it is consumed and when
  /// it is cleared. One provider owns it; before this extraction the same
  /// one-shot was patched in five places (the notify layer's buffer and
  /// re-listenable stream, two fields on the shell, a consume callback, and a
  /// pending field on each tab), none of them a module.
  ///
  /// The provider is a stable owner: it is kept alive across shell remounts
  /// (a re-login, a reconnect), so a target that arrived while the shell was
  /// away is still on the provider when the shell comes back — a remounted
  /// shell re-reads it (and its tab opens it on its next load) instead of the
  /// link being dropped or swallowed into a "quiet" stream.
  ///
  /// The two target kinds — a session id and a container name — are exclusive:
  /// a new link replaces whatever was pending, clearing the one of the other
  /// kind, so the provider always holds at most one target.
  ///
  /// No widget, no `setState`, no [BuildContext]: the provider is
  /// unit-testable flat (set a target, consume it, assert the cleared state),
  /// and the shell and the tabs read it exactly as before this extraction.
  DeepLinkTargetProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'deepLinkTargetProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$deepLinkTargetHash();

  @$internal
  @override
  DeepLinkTarget create() => DeepLinkTarget();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(DeepLink? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<DeepLink?>(value),
    );
  }
}

String _$deepLinkTargetHash() => r'160f0058061602d72edd41e6c716b8368b8a9c1e';

/// The one-shot deep-link target (issue #287): who a tapped notification
/// should open, and the one-shot's lifecycle — when it is consumed and when
/// it is cleared. One provider owns it; before this extraction the same
/// one-shot was patched in five places (the notify layer's buffer and
/// re-listenable stream, two fields on the shell, a consume callback, and a
/// pending field on each tab), none of them a module.
///
/// The provider is a stable owner: it is kept alive across shell remounts
/// (a re-login, a reconnect), so a target that arrived while the shell was
/// away is still on the provider when the shell comes back — a remounted
/// shell re-reads it (and its tab opens it on its next load) instead of the
/// link being dropped or swallowed into a "quiet" stream.
///
/// The two target kinds — a session id and a container name — are exclusive:
/// a new link replaces whatever was pending, clearing the one of the other
/// kind, so the provider always holds at most one target.
///
/// No widget, no `setState`, no [BuildContext]: the provider is
/// unit-testable flat (set a target, consume it, assert the cleared state),
/// and the shell and the tabs read it exactly as before this extraction.

abstract class _$DeepLinkTarget extends $Notifier<DeepLink?> {
  DeepLink? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<DeepLink?, DeepLink?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<DeepLink?, DeepLink?>,
              DeepLink?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
