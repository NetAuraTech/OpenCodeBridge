import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/net/bridge_base_providers.dart';
import 'package:opencodebridge/docker/docker_providers.dart';
import 'package:opencodebridge/docker/docker_repository.dart';
import 'package:opencodebridge/fs/fs_providers.dart';
import 'package:opencodebridge/fs/fs_repository.dart';
import 'package:opencodebridge/orbs/orbs_providers.dart';
import 'package:opencodebridge/orbs/orbs_repository.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';
import 'package:opencodebridge/tunnel/tunnel_providers.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';

/// The issue #708 provider seams: each domain repository provider builds its
/// repository from the shared base provider on demand (ADR-0011's shape —
/// the provider is the only place that knows how a domain object is built and
/// how long it lives), the root writes the single base value per re-entry, and
/// a re-entry's new base rebuilds every repository at the fresh base (a
/// deferred reader — the shape the #597 `OrbQuestionRoute` lazy closure plays
/// on the bridge half — sees the fresh repository through the same provider).
void main() {
  final baseA = Uri.parse('http://127.0.0.1:48201/');
  final baseB = Uri.parse('http://127.0.0.1:48202/');

  group('bridgeBaseProvider', () {
    test('starts null and holds the single value the root writes', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(bridgeBaseProvider), isNull);

      container.read(bridgeBaseProvider.notifier).bind(baseA);
      expect(container.read(bridgeBaseProvider), baseA);

      // A re-entry replaces the value — never accumulates.
      container.read(bridgeBaseProvider.notifier).bind(baseB);
      expect(container.read(bridgeBaseProvider), baseB);

      // A re-entry without a bridge clears it.
      container.read(bridgeBaseProvider.notifier).bind(null);
      expect(container.read(bridgeBaseProvider), isNull);
    });
  });

  group('the domain repository providers build from the shared base', () {
    late ProviderContainer container;

    setUp(() => container = ProviderContainer());
    tearDown(() => container.dispose());

    test('every repository is null while no base is bound', () {
      expect(container.read(dockerProvider), isNull);
      expect(container.read(fsProvider), isNull);
      expect(container.read(sessionsProvider), isNull);
      expect(container.read(tunnelProvider), isNull);
      expect(container.read(orbsProvider), isNull);
      // The shared SSE source is null too (no connection is opened).
      expect(container.read(eventsSourceProvider), isNull);
    });

    test('each repository is built at the bound base on demand', () {
      container.read(bridgeBaseProvider.notifier).bind(baseA);

      // The provider builds the repository itself — the root never hands one
      // in (issue #708: the construction shape lives with the domain).
      final docker = container.read(dockerProvider);
      final fs = container.read(fsProvider);
      final sessions = container.read(sessionsProvider);
      final tunnel = container.read(tunnelProvider);
      final orbs = container.read(orbsProvider);

      expect(docker, isA<DockerRepository>());
      // Watching consumers share the built instance (kept-alive: one
      // repository per base for the app's life).
      expect(container.read(dockerProvider), same(docker));
      expect(fs, isA<FsRepository>());
      expect(container.read(fsProvider), same(fs));
      expect(sessions, isA<SessionsRepository>());
      expect(container.read(sessionsProvider), same(sessions));
      expect(tunnel, isA<TunnelRepository>());
      expect(container.read(tunnelProvider), same(tunnel));
      expect(orbs, isA<OrbsRepository>());
      expect(container.read(orbsProvider), same(orbs));
      // The shared SSE source: one built instance, shared by every consumer
      // (the whole app listens to this one stream).
      final events = container.read(eventsSourceProvider);
      expect(events, isA<EventsClient>());
      expect(container.read(eventsSourceProvider), same(events));
    });

    test('a re-entry rebuilds every repository at the fresh base', () {
      container.read(bridgeBaseProvider.notifier).bind(baseA);
      final before = container.read(dockerProvider);
      final tunnelBefore = container.read(tunnelProvider);
      final eventsBefore = container.read(eventsSourceProvider);

      container.read(bridgeBaseProvider.notifier).bind(baseB);

      final after = container.read(dockerProvider);
      expect(after, isNotNull);
      expect(after, isNot(same(before)), reason: 'the fresh base rebuilds');
      // The repositories built at the same base are kept-alive: reading them
      // again hands the same instance back.
      expect(container.read(dockerProvider), same(after));
      expect(container.read(tunnelProvider), isNot(same(tunnelBefore)));
      expect(container.read(eventsSourceProvider), isNot(same(eventsBefore)));
    });

    test('a re-entry without a bridge rebuilds every repository to null', () {
      container.read(bridgeBaseProvider.notifier).bind(baseA);
      expect(container.read(dockerProvider), isNotNull);

      container.read(bridgeBaseProvider.notifier).bind(null);

      expect(container.read(dockerProvider), isNull);
      expect(container.read(fsProvider), isNull);
      expect(container.read(sessionsProvider), isNull);
      expect(container.read(tunnelProvider), isNull);
      expect(container.read(orbsProvider), isNull);
      expect(container.read(eventsSourceProvider), isNull);
    });

    test('a deferred reader through a lazy closure sees the fresh repository '
        'after a re-entry (the #597 OrbQuestionRoute shape)', () {
      container.read(bridgeBaseProvider.notifier).bind(baseA);
      // The deferred re-arm reads through the provider, never a captured
      // reference: at seed time it resolves the first repository.
      TunnelRepository? readTunnel() => container.read(tunnelProvider);
      final first = readTunnel();
      expect(first, isNotNull);

      container.read(bridgeBaseProvider.notifier).bind(baseB);

      // The same lazy read now answers the fresh repository — a captured
      // direct reference would have missed the re-armed instance.
      expect(readTunnel(), isNotNull);
      expect(readTunnel(), isNot(same(first)));
    });
  });
}
