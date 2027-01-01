// Copyright 2026 OpenCodeBridge Authors
// SPDX-License-Identifier: Apache-2.0

// Cold-start deep links land on the right tab and are consumed exactly
// once (the #451 shell-threading contract). These tests mirror the shell's
// provider-based deep-link wiring — the one-time cold-start read plus the
// live `ref.listen` in the shell, each tab opening its target from the
// provider and clearing it through `consume` — with scripted clients, and
// check that the back arrow of the opened view returns to the list
// underneath.
//
// The shell pumps under ONE test-owned container — the flat single-container
// shape of the production app: the tab-scoped controllers are global
// providers, so the source overrides must live on the same container they
// read from.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:opencodebridge/docker/docker_providers.dart';
import 'package:opencodebridge/docker/docker_repository.dart';
import 'package:opencodebridge/docker/model/compose_project.dart';
import 'package:opencodebridge/docker/model/container.dart';
import 'package:opencodebridge/docker/presentation/docker_tab.dart';
import 'package:opencodebridge/notify/deep_link.dart';
import 'package:opencodebridge/notify/deep_link_target.dart';
import 'package:opencodebridge/orbs/model/project.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';
import 'package:opencodebridge/sessions/presentation/sessions_tab.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/sessions/sessions_repository.dart';

/// The scripted bridge API for the cold-start tests (issue #24).
final _bridge = Uri.parse('http://bridge.test/');

class _FakeSessionsRepository extends SessionsRepository {
  _FakeSessionsRepository() : super(_bridge);

  @override
  Future<List<Session>> list() async => const [
    Session(
      id: 'ses_1',
      title: 'fix the flaky test',
      project: SessionProject(id: 'p1', name: 'app'),
      created: 100,
      location: '/code/app',
      active: false,
    ),
  ];

  @override
  Future<List<Project>> projects() async => const [];

  @override
  Future<SessionDetail> getDetail(String id) async => SessionDetail(
    id: id,
    title: 'fix the flaky test',
    location: '/code/app',
    cost: 0,
    tokens: const TokenUsage(
      input: 1,
      output: 2,
      reasoning: 0,
      cacheRead: 0,
      cacheWrite: 0,
    ),
    outcome: null,
  );

  @override
  Future<List<SessionMessage>> getMessages(String id) async => const [
    SessionMessage(id: 'm1', role: 'user', text: 'hello'),
  ];

  @override
  Future<List<PermissionRequest>> getPermissions(String id) async => const [];

  @override
  Future<List<QuestionForm>> getQuestions(String id) async => const [];

  @override
  Future<void> answerQuestion(
    String id,
    String formID,
    List<List<String>> answers,
  ) async {}

  @override
  Future<void> dismissQuestion(String id, String formID) async {}
}

class _FakeDockerClient extends DockerRepository {
  _FakeDockerClient() : super(_bridge);

  @override
  Future<List<DockerContainer>> list() async => const [
    DockerContainer(
      name: 'probe',
      image: 'alpine',
      state: DockerState.exited,
      uptime: null,
    ),
  ];

  @override
  Future<List<ComposeProject>> compose() async => const [];
}

class _FakeEventsSource implements EventSource {
  final _controller = StreamController<BridgeEvent>.broadcast();
  final _gaps = StreamController<SessionGap>.broadcast();

  @override
  Stream<BridgeEvent> get events => _controller.stream;

  @override
  Stream<SessionGap> get gaps => _gaps.stream;

  @override
  Stream<void> get reconnected => const Stream.empty();

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> reconnect() async {}
}

/// The shell's deep-link wiring (the app's one, issue #287): the app holds
/// the [deepLinkTargetProvider] notifier (the stable owner) and feeds it
/// from the service's stream (`links.listen(target.apply)`); the shell
/// listens to the provider to switch the tab, and each tab reads its target
/// from the provider and clears it through [DeepLinkTarget.consume] when it
/// opens it.
class _Shell extends ConsumerStatefulWidget {
  const _Shell({required this.links});

  final Stream<DeepLink> links;

  @override
  ConsumerState<_Shell> createState() => _ShellState();
}

class _ShellState extends ConsumerState<_Shell> {
  int _tab = 0;

  StreamSubscription<DeepLink>? _links;

  @override
  void initState() {
    super.initState();
    // The app's wiring: the service's stream feeds the notifier.
    _links = widget.links.listen(
      ref.read(deepLinkTargetProvider.notifier).apply,
    );
    // The shell's cold-start wiring: one-time read of a buffered link.
    final coldStart = ref.read(deepLinkTargetProvider);
    if (coldStart != null) _tab = coldStart.isSession ? 0 : 1;
  }

  @override
  void dispose() {
    _links?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The shell's live wiring: the provider's change switches the tab.
    ref.listen(deepLinkTargetProvider, (previous, next) {
      if (next == null) return;
      setState(() => _tab = next.isSession ? 0 : 1);
    });
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: const [SessionsTab(), DockerTab()],
      ),
    );
  }
}

void main() {
  testWidgets(
    'a session link opened from cold: opens the session in the detail pane '
    'while the list stays visible (issue #131)',
    (tester) async {
      final links = StreamController<DeepLink>();
      final container = ProviderContainer(
        overrides: [
          sessionsProvider.overrideWithValue(_FakeSessionsRepository()),
          dockerProvider.overrideWithValue(_FakeDockerClient()),
          eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(home: _Shell(links: links.stream)),
        ),
      );
      links.add(DeepLink.session('ses_1'));
      await tester.pumpAndSettle();

      // The targeted session opens in the detail pane (no navigator push):
      // the list stays visible, and there is no back navigation to the list.
      expect(find.byKey(const ValueKey('sessions-list')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sessions-detail-panel')),
        findsOneWidget,
      );
      expect(find.text('fix the flaky test'), findsWidgets);
      expect(find.text('1 session'), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      container.dispose();
    },
  );

  testWidgets('a container link opened from cold: back returns to the list', (
    tester,
  ) async {
    final links = StreamController<DeepLink>();
    final container = ProviderContainer(
      overrides: [
        sessionsProvider.overrideWithValue(_FakeSessionsRepository()),
        dockerProvider.overrideWithValue(_FakeDockerClient()),
        eventsSourceProvider.overrideWithValue(_FakeEventsSource()),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: _Shell(links: links.stream)),
      ),
    );
    links.add(DeepLink.container('probe'));
    await tester.pumpAndSettle();

    // The container detail is up, on top of the list.
    expect(find.text('probe'), findsWidgets);

    // The back arrow returns to the list underneath.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    // The back arrow returns to the list underneath: the card's
    // « state · image » line carries the image (the #918 follow-up's
    // compact card), so the list shows the combined line.
    expect(find.text('exited · alpine'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });
}
