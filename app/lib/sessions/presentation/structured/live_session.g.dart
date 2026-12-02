// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'live_session.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(LiveSession)
final liveSessionProvider = LiveSessionFamily._();

final class LiveSessionProvider extends $NotifierProvider<LiveSession, int> {
  LiveSessionProvider._({
    required LiveSessionFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'liveSessionProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$liveSessionHash();

  @override
  String toString() {
    return r'liveSessionProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  LiveSession create() => LiveSession();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(int value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<int>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LiveSessionProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$liveSessionHash() => r'b630dc5d4f8faa6e12dfe92b2094e62e7813e507';

final class LiveSessionFamily extends $Family
    with $ClassFamilyOverride<LiveSession, int, int, int, String> {
  LiveSessionFamily._()
    : super(
        retry: null,
        name: r'liveSessionProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  LiveSessionProvider call(String sessionId) =>
      LiveSessionProvider._(argument: sessionId, from: this);

  @override
  String toString() => r'liveSessionProvider';
}

abstract class _$LiveSession extends $Notifier<int> {
  late final _$args = ref.$arg as String;
  String get sessionId => _$args;

  int build(String sessionId);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<int, int>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<int, int>,
              int,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}
