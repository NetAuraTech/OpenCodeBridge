import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/docker/docker_providers.dart';
import 'package:opencodebridge/docker/docker_repository.dart';
import 'package:opencodebridge/sessions/events_client.dart';
import 'package:opencodebridge/sessions/sessions_providers.dart';
import 'package:opencodebridge/docker/model/compose_project.dart';
import 'package:opencodebridge/docker/model/compose_resources.dart';
import 'package:opencodebridge/docker/model/container.dart';
import 'package:opencodebridge/docker/model/inspect.dart';
import 'package:opencodebridge/docker/model/stats.dart';
import 'package:opencodebridge/docker/presentation/docker_tab.dart';

/// A scripted [DockerRepository] for the tab tests.
class _FakeDockerClient extends DockerRepository {
  _FakeDockerClient({this.rows = const [], this.composeProjects = const []})
    : super(Uri.parse('http://bridge.test/'));

  /// The rows the client returns; actions mutate them, like a re-fetch
  /// would see.
  final List<DockerContainer> rows;

  /// The compose projects [compose] returns (issue #21 follow-on).
  final List<ComposeProject> composeProjects;

  final List<(String, DockerAction)> actions = [];
  final List<String> logNames = [];
  final List<String> statsNames = [];
  DockerStats statsResult = DockerStats.unknown;
  Object? statsError;
  var statsCalls = 0;
  final List<String> inspectNames = [];
  DockerInspect inspectResult = const DockerInspect();
  Object? inspectError;
  var inspectCalls = 0;

  /// The compose actions taken, as (project id, action, service).
  final List<(String, ComposeAction, String?)> composeActions = [];

  /// The compose resources fetched, by project id (issue #772).
  final List<String> composeResourceIds = [];
  ComposeResources composeResourcesResult = const ComposeResources();
  Object? composeResourcesError;
  var composeResourcesCalls = 0;

  @override
  Future<ComposeResources> composeResources(String id) async {
    composeResourcesCalls++;
    composeResourceIds.add(id);
    final error = composeResourcesError;
    if (error is Object) throw error;
    return composeResourcesResult;
  }

  /// The log lines the log stream yields.
  final StreamController<String> logLines =
      StreamController<String>.broadcast();

  Object? listError;
  Object? actionError;
  Object? composeError;
  Object? composeActionError;
  var listCalls = 0;
  var composeCalls = 0;

  @override
  Future<List<DockerContainer>> list() async {
    listCalls++;
    final error = listError;
    if (error is Object) throw error;
    return rows;
  }

  @override
  Future<void> action(String name, DockerAction action) async {
    final error = actionError;
    if (error is Object) throw error;
    actions.add((name, action));
    final index = rows.indexWhere((r) => r.name == name);
    if (index >= 0) {
      final row = rows[index];
      rows[index] = DockerContainer(
        name: row.name,
        image: row.image,
        state: action == DockerAction.start
            ? DockerState.running
            : DockerState.exited,
        uptime: action == DockerAction.start ? 'less than a second ago' : null,
      );
    }
  }

  @override
  Stream<String> logs(String name, {bool follow = true}) {
    logNames.add(name);
    return logLines.stream;
  }

  @override
  Future<DockerStats> stats(String name) async {
    statsCalls++;
    statsNames.add(name);
    final error = statsError;
    if (error is Object) throw error;
    return statsResult;
  }

  @override
  Future<DockerInspect> inspect(String name) async {
    inspectCalls++;
    inspectNames.add(name);
    final error = inspectError;
    if (error is Object) throw error;
    return inspectResult;
  }

  @override
  Future<List<ComposeProject>> compose() async {
    composeCalls++;
    final error = composeError;
    if (error is Object) throw error;
    return composeProjects;
  }

  @override
  Future<void> composeAction(
    String id,
    ComposeAction action, {
    String? service,
  }) async {
    final error = composeActionError;
    if (error is Object) throw error;
    composeActions.add((id, action, service));
  }
}

/// A scripted [EventSource] for the tab tests (no real SSE connection).
class _FakeEventsSource implements EventSource {
  final _controller = StreamController<BridgeEvent>.broadcast();
  final _gaps = StreamController<SessionGap>.broadcast();

  StreamController<BridgeEvent> get controller => _controller;

  @override
  Stream<BridgeEvent> get events => _controller.stream;

  @override
  Stream<SessionGap> get gaps => _gaps.stream;

  @override
  Stream<void> get reconnected => const Stream.empty();

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {
    await _controller.close();
    await _gaps.close();
  }

  /// How often the tab forced a fresh connection (issue #41, foreground).
  var reconnectCalls = 0;

  @override
  Future<void> reconnect() async {
    reconnectCalls++;
  }
}

BridgeEvent _dockerEvent(String type, Map<String, Object?> data) =>
    BridgeEvent(id: 'evt_1', created: 1, type: type, data: data);

Future<(_FakeDockerClient, _FakeEventsSource)> _pumpTab(
  WidgetTester tester, {
  List<DockerContainer> rows = const [],
  List<ComposeProject> composeProjects = const [],
}) async {
  final client = _FakeDockerClient(
    rows: List.of(rows),
    composeProjects: List.of(composeProjects),
  );
  final events = _FakeEventsSource();
  await _pumpDockerTab(tester, client: client, events: events);
  return (client, events);
}

/// Pumps the Docker tab under a [ProviderScope] that overrides the two
/// providers the tab now reads (ADR-0011, issue #467): the docker repository
/// (the tab's data layer) and the shared event source (one SSE connection for
/// the whole app, owned by the provider — the tab only subscribes). The
/// constructor-injection fakes map one-to-one onto these overrides.
Future<void> _pumpDockerTab(
  WidgetTester tester, {
  DockerRepository? client,
  EventSource? events,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dockerProvider.overrideWithValue(client),
        eventsSourceProvider.overrideWithValue(events ?? _FakeEventsSource()),
      ],
      child: const MaterialApp(home: Scaffold(body: DockerTab())),
    ),
  );
  await tester.pump();
}

const _web = DockerContainer(
  name: 'web',
  image: 'nginx:latest',
  state: DockerState.exited,
  uptime: null,
);

const _db = DockerContainer(
  name: 'db',
  image: 'postgres:16',
  state: DockerState.exited,
  uptime: null,
);

void main() {
  group('DockerTab', () {
    group('tab chrome (issue #918)', () {
      testWidgets('the header and the section titles render', (tester) async {
        await _pumpTab(tester, rows: [_web]);

        // The tab header (the #917 pattern) atop the tab, and the two
        // section titles over the card grids.
        expect(find.text('Docker'), findsOneWidget);
        expect(find.text('Containers'), findsOneWidget);
        expect(find.text('Compose projects'), findsOneWidget);
      });
    });

    group('container list', () {
      testWidgets('shows every container with its state and uptime', (
        tester,
      ) async {
        await _pumpTab(
          tester,
          rows: [
            const DockerContainer(
              name: 'web',
              image: 'nginx:latest',
              state: DockerState.running,
              uptime: '2 hours ago',
            ),
            _db,
          ],
        );

        expect(find.byKey(const ValueKey('container-web')), findsOneWidget);
        expect(find.byKey(const ValueKey('container-db')), findsOneWidget);
        // The state word leads the « state · image » line — the mockup's
        // prefix (the #918 follow-up) — on every card.
        expect(find.text('running · nginx:latest'), findsOneWidget);
        expect(find.text('exited · postgres:16'), findsOneWidget);
        // The running container shows its uptime…
        expect(find.text('2 hours ago'), findsOneWidget);
        // …the state word no longer stands alone anywhere on the card.
        expect(find.text('exited'), findsNothing);
      });

      testWidgets('an empty list says there are no containers', (tester) async {
        await _pumpTab(tester);
        expect(find.text('No containers.'), findsOneWidget);
      });

      testWidgets('an unreachable bridge shows the error with a retry', (
        tester,
      ) async {
        final client = _FakeDockerClient();
        client.listError = const DockerRepositoryError(0, 'refused');
        await _pumpDockerTab(tester, client: client);

        expect(find.text('Cannot reach the bridge.'), findsOneWidget);

        // The bridge comes back; retry loads the list.
        client.listError = null;
        await tester.tap(find.byKey(const ValueKey('docker-retry')));
        await tester.pumpAndSettle();
        expect(client.listCalls, 2);
        expect(find.text('No containers.'), findsOneWidget);
      });

      testWidgets('without a bridge, points at Settings', (tester) async {
        await _pumpDockerTab(tester, client: null);
        expect(
          find.text('No bridge configured. Set the tunnel URL in Settings.'),
          findsOneWidget,
        );
      });
    });

    group('detail', () {
      testWidgets('tapping a row opens the detail with state and actions', (
        tester,
      ) async {
        await _pumpTab(
          tester,
          rows: [
            const DockerContainer(
              name: 'web',
              image: 'nginx:latest',
              state: DockerState.running,
              uptime: '2 hours ago',
            ),
          ],
        );

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('state-running')), findsOneWidget);
        expect(find.text('2 hours ago'), findsOneWidget);
        for (final action in DockerAction.values) {
          expect(
            find.byKey(ValueKey('docker-action-${action.wire}')),
            findsOneWidget,
          );
        }
        // A running container admits stop/restart, not start.
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('docker-action-start')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('docker-action-stop')),
              )
              .onPressed,
          isNotNull,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
      });

      testWidgets('an action posts for the container and refreshes the state', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('docker-action-start')));
        await tester.pumpAndSettle();

        expect(client.actions, [('web', DockerAction.start)]);
        // The re-fetch picked up the started state.
        expect(find.byKey(const ValueKey('state-running')), findsOneWidget);
      });

      testWidgets('an action failure shows a snackbar and keeps the state', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.actionError = const DockerRepositoryError(404, 'gone');

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('docker-action-start')));
        await tester.pumpAndSettle();

        expect(client.actions, isEmpty);
        expect(
          find.textContaining('Could not start the container'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('state-exited')), findsOneWidget);
      });

      testWidgets('closing the detail re-loads the list', (tester) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        final before = client.listCalls;
        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(client.listCalls, before + 1);
      });

      testWidgets('closing the detail re-fetches the compose section too', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(
          tester,
          rows: [_web],
          composeProjects: [
            ComposeProject(
              id: Uri.encodeComponent('/repo'),
              project: 'demo',
              path: '/repo',
              composeFile: '/repo/docker-compose.yml',
              services: [
                const ComposeService(
                  name: 'web',
                  state: DockerState.running,
                  image: 'nginx:latest',
                  container: 'demo-web-1',
                ),
              ],
            ),
          ],
        );

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();

        // The action may have changed a container the compose section also
        // shows, so it re-fetches alongside the list.
        expect(client.listCalls, 2);
        expect(client.composeCalls, 2);
      });
    });

    group('metrics snapshot (issue #768)', () {
      testWidgets('metrics are fetched only on request and rendered', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.statsResult = const DockerStats(
          cpuPercent: 0.15,
          memoryUsageBytes: 12582912,
          memoryLimitBytes: 2147483648,
          memoryPercent: 0.59,
          networkRxBytes: 1024,
          networkTxBytes: 2048,
        );

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        expect(find.text('Metrics'), findsOneWidget);
        expect(client.statsCalls, 0);
        await tester.pump(const Duration(seconds: 5));
        expect(client.statsCalls, 0);

        await tester.tap(find.byKey(const ValueKey('docker-stats-load')));
        await tester.pumpAndSettle();

        expect(client.statsNames, ['web']);
        expect(find.text('0.15%'), findsOneWidget);
        expect(find.text('12 MiB / 2 GiB (0.59%)'), findsOneWidget);
        expect(find.text('↓ 1 KiB · ↑ 2 KiB'), findsOneWidget);
        // The snapshot is on request only: no follow-up poll.
        await tester.pump(const Duration(seconds: 5));
        expect(client.statsCalls, 1);
      });

      testWidgets('unknown metrics are shown explicitly, never zero', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.statsResult = DockerStats.unknown;

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('docker-stats-load')));
        await tester.pumpAndSettle();

        for (final key in const [
          'docker-stats-cpu',
          'docker-stats-memory',
          'docker-stats-network',
        ]) {
          final row = find.byKey(ValueKey(key));
          expect(row, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.textContaining('Unknown')),
            findsOneWidget,
          );
        }
      });

      testWidgets('a metrics failure leaves state and live logs available', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.statsError = const DockerRepositoryError(502, 'unreachable');

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('docker-stats-load')));
        await tester.pumpAndSettle();

        expect(
          find.text('Could not load metrics (status 502).'),
          findsOneWidget,
        );
        // State and the live log stream are unaffected.
        expect(find.byKey(const ValueKey('state-exited')), findsOneWidget);
        client.logLines.add('still alive');
        await tester.pump();
        await tester.pump();
        expect(find.text('still alive'), findsOneWidget);
      });
    });

    group('inspect snapshot (issue #769)', () {
      testWidgets('inspect is fetched only on request and rendered', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.inspectResult = const DockerInspect(
          ports: ['80/tcp -> 0.0.0.0:8080', '443/tcp'],
          volumes: ['web_data -> /data'],
          networks: ['bridge (172.17.0.2)'],
          environment: ['FOO=bar', 'PATH=/usr/bin'],
          command: ['docker-entrypoint.sh', 'nginx'],
        );

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        expect(find.text('Inspect'), findsOneWidget);
        expect(client.inspectCalls, 0);
        await tester.pump(const Duration(seconds: 5));
        expect(client.inspectCalls, 0);

        await tester.tap(find.byKey(const ValueKey('docker-inspect-load')));
        await tester.pumpAndSettle();

        expect(client.inspectNames, ['web']);
        expect(find.text('80/tcp -> 0.0.0.0:8080; 443/tcp'), findsOneWidget);
        expect(find.text('web_data -> /data'), findsOneWidget);
        expect(find.text('bridge (172.17.0.2)'), findsOneWidget);
        // Environment renders one entry per line (the expandable section).
        expect(find.text('FOO=bar'), findsOneWidget);
        expect(find.text('PATH=/usr/bin'), findsOneWidget);
        expect(find.text('docker-entrypoint.sh nginx'), findsOneWidget);
        // The snapshot is on request only: no follow-up poll.
        await tester.pump(const Duration(seconds: 5));
        expect(client.inspectCalls, 1);
      });

      testWidgets('empty inspect sections are shown as None', (tester) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.inspectResult = const DockerInspect();

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('docker-inspect-load')));
        await tester.pumpAndSettle();

        for (final key in const [
          'docker-inspect-ports',
          'docker-inspect-volumes',
          'docker-inspect-networks',
          'docker-inspect-environment',
          'docker-inspect-command',
        ]) {
          final row = find.byKey(ValueKey(key));
          expect(row, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.text('None')),
            findsOneWidget,
          );
        }
      });

      testWidgets('an inspect failure leaves state and live logs available', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);
        client.inspectError = const DockerRepositoryError(502, 'unreachable');

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('docker-inspect-load')));
        await tester.pumpAndSettle();

        expect(
          find.text('Could not load inspect (status 502).'),
          findsOneWidget,
        );
        // State and the live log stream are unaffected.
        expect(find.byKey(const ValueKey('state-exited')), findsOneWidget);
        client.logLines.add('still alive');
        await tester.pump();
        await tester.pump();
        expect(find.text('still alive'), findsOneWidget);
      });
    });

    group('live logs', () {
      testWidgets('the detail streams the container logs', (tester) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();

        expect(client.logNames, ['web']);
        expect(find.text('No log output.'), findsOneWidget);

        client.logLines.add('alpha');
        client.logLines.add('beta');
        await tester.pump();
        await tester.pump();

        expect(find.text('alpha'), findsOneWidget);
        expect(find.text('beta'), findsOneWidget);
      });

      testWidgets('the keyword filter is client-side and case-insensitive', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, rows: [_web]);

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();

        client.logLines.add('error: boom');
        client.logLines.add('all good');
        await tester.pump();
        await tester.pump();
        expect(find.text('error: boom'), findsOneWidget);
        expect(find.text('all good'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('docker-log-filter')),
          'ERROR',
        );
        await tester.pump();
        expect(find.text('error: boom'), findsOneWidget);
        expect(find.text('all good'), findsNothing);

        await tester.enterText(
          find.byKey(const ValueKey('docker-log-filter')),
          '',
        );
        await tester.pump();
        expect(find.text('all good'), findsOneWidget);
      });
    });

    group('events', () {
      testWidgets('a docker event re-fetches the list', (tester) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);

        events.controller.add(
          _dockerEvent('docker.container.stopped', {'name': 'web'}),
        );
        await tester.pump();

        expect(client.listCalls, 2);
      });

      testWidgets('a docker event for another container still re-fetches', (
        tester,
      ) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);

        events.controller.add(
          _dockerEvent('docker.container.crashed', {'name': 'db'}),
        );
        await tester.pump();

        expect(client.listCalls, 2);
      });

      testWidgets('a container event re-fetches the compose section too', (
        tester,
      ) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);
        expect(client.listCalls, 1);
        expect(client.composeCalls, 1);

        events.controller.add(
          _dockerEvent('docker.container.stopped', {'name': 'web'}),
        );
        await tester.pump();

        // A stopped or crashed container changes what the compose section
        // shows as well, so both views re-fetch.
        expect(client.listCalls, 2);
        expect(client.composeCalls, 2);
      });

      testWidgets('non-docker events leave the list alone', (tester) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);

        events.controller.add(
          _dockerEvent('session.closed', {'sessionID': 'ses_1'}),
        );
        await tester.pump();

        expect(client.listCalls, 1);
      });

      testWidgets('a matching event re-fetches the open detail row', (
        tester,
      ) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        final before = client.listCalls;

        events.controller.add(
          _dockerEvent('docker.container.crashed', {'name': 'web'}),
        );
        await tester.pump();

        // The detail re-fetches for its own container (and so does the
        // list behind it).
        expect(client.listCalls, greaterThan(before));
      });

      testWidgets('an event for another container leaves the detail alone', (
        tester,
      ) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);

        await tester.tap(find.byKey(const ValueKey('container-web')));
        await tester.pumpAndSettle();
        final before = client.listCalls;

        events.controller.add(
          _dockerEvent('docker.container.stopped', {'name': 'db'}),
        );
        await tester.pump();

        // Only the list behind the detail re-fetches.
        expect(client.listCalls, before + 1);
      });

      testWidgets('resumed re-fetches both views', (tester) async {
        final (client, events) = await _pumpTab(tester, rows: [_web]);
        expect(client.listCalls, 1);
        expect(client.composeCalls, 1);
        expect(events.reconnectCalls, 0);

        // Android suspends the app and brings it back to the foreground. The
        // event stream's reconnection is the app root's (issue #41); the tab
        // only re-fetches its views.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();

        expect(events.reconnectCalls, 0);
        expect(client.listCalls, 2);
        expect(client.composeCalls, 2);
      });
    });

    group('compose projects (issue #21 follow-on)', () {
      final demo = ComposeProject(
        id: Uri.encodeComponent('/repo'),
        project: 'demo',
        path: '/repo',
        composeFile: '/repo/docker-compose.yml',
        services: [
          const ComposeService(
            name: 'web',
            state: DockerState.running,
            image: 'nginx:latest',
            container: 'demo-web-1',
          ),
          const ComposeService(name: 'db', state: null),
        ],
      );

      testWidgets('shows each project with its services and state', (
        tester,
      ) async {
        await _pumpTab(tester, composeProjects: [demo]);

        expect(find.text('demo'), findsOneWidget);
        expect(find.text('/repo'), findsOneWidget);
        expect(find.text('1/2 up'), findsOneWidget);
        // The created service shows its image…
        expect(find.text('nginx:latest'), findsOneWidget);
        // …the never-created one shows only its name.
        expect(find.text('db'), findsOneWidget);
        // Start all is the card's filled primary action; Stop all moved to
        // the More… menu (issue #918's action hierarchy).
        expect(find.text('Start all'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        expect(find.text('Stop all'), findsOneWidget);
      });

      testWidgets('no compose file in any repo says so', (tester) async {
        await _pumpTab(tester);
        expect(find.text('No compose projects detected.'), findsOneWidget);
      });

      testWidgets('starting a service takes the up action on it', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        await tester.tap(
          find.byKey(ValueKey('compose-btn-svc|${demo.id}|db|up')),
        );
        await tester.pump();

        expect(client.composeActions, [(demo.id, ComposeAction.up, 'db')]);
      });

      testWidgets('Start all takes the up action on the whole project', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|up')),
        );
        await tester.pump();

        expect(client.composeActions, [(demo.id, ComposeAction.up, null)]);
      });

      testWidgets('down requires confirmation before taking the action', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        // Down all lives in the More… menu (issue #918).
        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|down')),
        );
        await tester.pumpAndSettle();

        // The dialog is shown, but nothing has been sent yet.
        expect(find.text('Down this compose project?'), findsOneWidget);
        expect(client.composeActions, isEmpty);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(client.composeActions, isEmpty);
      });

      testWidgets('confirming down takes the down action on the project', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|down')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('compose-down-confirm')));
        await tester.pumpAndSettle();

        expect(client.composeActions, [(demo.id, ComposeAction.down, null)]);
      });

      testWidgets('confirming down takes the down action on one service', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        // The service's Down lives in its … menu (issue #918).
        await tester.tap(
          find.byKey(ValueKey('compose-more-svc|${demo.id}|web')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-svc|${demo.id}|web|down')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Down service "web"?'), findsOneWidget);
        expect(client.composeActions, isEmpty);

        await tester.tap(find.byKey(const ValueKey('compose-down-confirm')));
        await tester.pumpAndSettle();

        expect(client.composeActions, [(demo.id, ComposeAction.down, 'web')]);
      });

      testWidgets('recreating a service takes the recreate action on it', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        // The service's Recreate lives in its … menu (issue #918).
        await tester.tap(
          find.byKey(ValueKey('compose-more-svc|${demo.id}|web')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-svc|${demo.id}|web|recreate')),
        );
        await tester.pump();

        expect(client.composeActions, [
          (demo.id, ComposeAction.recreate, 'web'),
        ]);
      });

      testWidgets('a never-created service has no recreate button action', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        // db has never been created, so its Recreate menu entry is disabled.
        await tester.tap(
          find.byKey(ValueKey('compose-more-svc|${demo.id}|db')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-svc|${demo.id}|db|recreate')),
        );
        await tester.pumpAndSettle();

        expect(client.composeActions, isEmpty);
      });

      testWidgets('Pull all takes the pull action on the whole project', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|pull')),
        );
        await tester.pump();

        expect(client.composeActions, [(demo.id, ComposeAction.pull, null)]);
      });

      testWidgets('prune requires confirmation before taking the action', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        // Prune lives in the More… menu (issue #918).
        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|prune')),
        );
        await tester.pumpAndSettle();

        // The dialog is shown, but nothing has been sent yet.
        expect(find.text('Prune this compose project?'), findsOneWidget);
        expect(client.composeActions, isEmpty);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(client.composeActions, isEmpty);
      });

      testWidgets('confirming prune takes the prune action on the project', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|prune')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('compose-prune-confirm')));
        await tester.pumpAndSettle();

        expect(client.composeActions, [(demo.id, ComposeAction.prune, null)]);
      });

      testWidgets('prune is a project action, not a per-service one', (
        tester,
      ) async {
        await _pumpTab(tester, composeProjects: [demo]);

        // The service's … menu carries no prune…
        await tester.tap(
          find.byKey(ValueKey('compose-more-svc|${demo.id}|web')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('compose-btn-svc|${demo.id}|web|prune')),
          findsNothing,
        );
        // …dismiss it, and the project's More… menu does.
        await tester.tapAt(const Offset(8, 8));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|prune')),
          findsOneWidget,
        );
      });

      testWidgets('prune clears the cached volumes and networks listing', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);
        client.composeResourcesResult = const ComposeResources(
          volumes: ['demo-data'],
          networks: ['demo_default'],
        );

        // The volumes/networks listing is fetched from the More… menu
        // (issue #918).
        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('compose-resources-${demo.id}')));
        await tester.pumpAndSettle();
        expect(client.composeResourcesCalls, 1);

        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|prune')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('compose-prune-confirm')));
        await tester.pumpAndSettle();

        // The cached listing was pruned away: loading again re-fetches.
        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('compose-resources-${demo.id}')));
        await tester.pumpAndSettle();
        expect(client.composeResourcesCalls, 2);
      });

      testWidgets('a never-created service has no down button action', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);

        // db has never been created, so its Down menu entry is disabled.
        await tester.tap(
          find.byKey(ValueKey('compose-more-svc|${demo.id}|db')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('compose-btn-svc|${demo.id}|db|down')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Down service "db"?'), findsNothing);
        expect(client.composeActions, isEmpty);
      });

      testWidgets('a compose load failure shows the error', (tester) async {
        final client = _FakeDockerClient();
        client.composeError = const DockerRepositoryError(502, 'oops');
        await _pumpDockerTab(tester, client: client);

        expect(
          find.text('The bridge could not list compose projects (status 502).'),
          findsOneWidget,
        );
      });

      testWidgets(
        'volumes and networks are fetched only on request and rendered',
        (tester) async {
          final (client, _) = await _pumpTab(tester, composeProjects: [demo]);
          client.composeResourcesResult = const ComposeResources(
            volumes: ['demo-data', 'demo-cache'],
            networks: ['demo_default'],
          );

          expect(client.composeResourcesCalls, 0);
          // The listing is fetched from the More… menu (issue #918).
          await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('compose-resources-${demo.id}')),
          );
          await tester.pumpAndSettle();

          expect(client.composeResourceIds, [demo.id]);
          expect(find.text('demo-data; demo-cache'), findsOneWidget);
          expect(find.text('demo_default'), findsOneWidget);
          // The listing is on request only: no follow-up poll.
          await tester.pump(const Duration(seconds: 5));
          expect(client.composeResourcesCalls, 1);
        },
      );

      testWidgets('empty volumes and networks are shown as None', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);
        client.composeResourcesResult = const ComposeResources();

        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('compose-resources-${demo.id}')));
        await tester.pumpAndSettle();

        for (final key in const [
          'compose-resources-volumes',
          'compose-resources-networks',
        ]) {
          final row = find.byKey(ValueKey('$key-${demo.id}'));
          expect(row, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.text('None')),
            findsOneWidget,
          );
        }
      });

      testWidgets('a volumes/networks failure shows the error', (tester) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);
        client.composeResourcesError = const DockerRepositoryError(
          502,
          'unreachable',
        );

        await tester.tap(find.byKey(ValueKey('compose-more-${demo.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('compose-resources-${demo.id}')));
        await tester.pumpAndSettle();

        expect(
          find.text('Could not load volumes and networks (status 502).'),
          findsOneWidget,
        );
        // The project and its services are unaffected.
        expect(find.text('demo'), findsOneWidget);
      });

      testWidgets('a compose action re-fetches the container list too', (
        tester,
      ) async {
        final (client, _) = await _pumpTab(tester, composeProjects: [demo]);
        expect(client.listCalls, 1);
        expect(client.composeCalls, 1);

        await tester.tap(
          find.byKey(ValueKey('compose-btn-proj|${demo.id}|up')),
        );
        await tester.pumpAndSettle();

        // The container list re-fetches alongside the compose projects, so
        // the two views of the same containers stay in sync.
        expect(client.listCalls, 2);
        expect(client.composeCalls, 2);
      });
    });
  });
}
