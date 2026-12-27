import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/events/bridge_event.dart';
import 'package:opencodebridge/notify/center_notification.dart';
import 'package:opencodebridge/notify/deep_link.dart';
import 'package:opencodebridge/notify/notify_kind.dart';
import 'package:opencodebridge/sessions/model/event_frame.dart';
import 'package:opencodebridge/sessions/model/opencode_event_types.dart';

/// The notification center's event mapping (issue #782): recent permission,
/// turn, Docker, and AFK events become center entries carrying the existing
/// deep links; non-notification stream events (text deltas, usage, …) do not.
void main() {
  BridgeEvent event({
    required String id,
    required String type,
    required Map<String, Object?> data,
    int created = 1000,
    Durable? durable,
  }) => BridgeEvent(
    id: id,
    created: created,
    type: type,
    data: data,
    durable: durable,
  );

  group('centerNotificationFromEvent', () {
    test('permission.asked maps to a session deep link', () {
      final entry = centerNotificationFromEvent(
        event(
          id: 'evt_perm',
          type: OpencodeEventType.permissionAsked,
          data: {'sessionID': 'ses_1'},
        ),
      );
      expect(entry?.kind, NotifyKind.permissionAsked);
      expect(entry?.title, 'Permission requested');
      expect(entry?.body, 'ses_1');
      expect(entry?.deepLink, DeepLink.session('ses_1'));
      expect(entry?.id, 'evt_perm');
      expect(entry?.created, 1000);
    });

    test('terminal turn events map to session deep links by outcome', () {
      final cases = {
        OpencodeEventType.sessionExecutionSucceeded: 'Turn finished',
        OpencodeEventType.sessionExecutionFailed: 'Turn failed',
        OpencodeEventType.sessionExecutionInterrupted: 'Turn interrupted',
        BridgeEventType.turnCancelled: 'Turn stopped',
      };
      for (final entry in cases.entries) {
        final mapped = centerNotificationFromEvent(
          event(
            id: 'evt_${entry.key}',
            type: entry.key,
            data: {'sessionID': 'ses_2'},
          ),
        );
        expect(mapped?.kind, NotifyKind.turnEnded, reason: entry.key);
        expect(mapped?.title, entry.value, reason: entry.key);
        expect(mapped?.deepLink, DeepLink.session('ses_2'), reason: entry.key);
      }
    });

    test('docker stopped/crashed map to container deep links', () {
      final stopped = centerNotificationFromEvent(
        event(
          id: 'evt_d1',
          type: BridgeEventType.dockerContainerStopped,
          data: {'name': 'postgres'},
        ),
      );
      expect(stopped?.kind, NotifyKind.dockerContainer);
      expect(stopped?.title, 'Container stopped');
      expect(stopped?.deepLink, DeepLink.container('postgres'));

      final crashed = centerNotificationFromEvent(
        event(
          id: 'evt_d2',
          type: BridgeEventType.dockerContainerCrashed,
          data: {'name': 'postgres', 'exitCode': 137},
        ),
      );
      expect(crashed?.title, 'Container crashed');
      expect(crashed?.body, 'postgres (exit 137)');
      expect(crashed?.deepLink, DeepLink.container('postgres'));
    });

    test('afk.pr_open maps to the external PR deep link', () {
      final entry = centerNotificationFromEvent(
        event(
          id: 'evt_afk1',
          type: BridgeEventType.afkPrOpen,
          data: {
            'repo': 'o/r',
            'issueNumber': 41,
            'title': 'Fix thing',
            'prNumber': 7,
            'prUrl': 'https://github.com/o/r/pull/7',
          },
        ),
      );
      expect(entry?.kind, NotifyKind.afkRun);
      expect(entry?.body, 'Fix thing · #41');
      expect(
        entry?.deepLink,
        DeepLink.external('https://github.com/o/r/pull/7'),
      );
    });

    test('afk.failed appears with no link when no session is resolvable', () {
      final entry = centerNotificationFromEvent(
        event(
          id: 'evt_afk2',
          type: BridgeEventType.afkFailed,
          data: {
            'repo': 'o/r',
            'issueNumber': 41,
            'title': 'Fix thing',
            'reason': 'agent failed',
          },
        ),
      );
      expect(entry?.kind, NotifyKind.afkRun);
      expect(entry?.title, 'AFK run failed');
      expect(entry?.body, 'Fix thing · #41 — needs-triage');
      expect(entry?.deepLink, isNull);
    });

    test('session-scoped events without a session id are ignored', () {
      expect(
        centerNotificationFromEvent(
          event(
            id: 'evt_x',
            type: OpencodeEventType.permissionAsked,
            data: const {},
          ),
        ),
        isNull,
      );
    });

    test('docker events without a name are ignored', () {
      expect(
        centerNotificationFromEvent(
          event(
            id: 'evt_x',
            type: BridgeEventType.dockerContainerStopped,
            data: const {},
          ),
        ),
        isNull,
      );
    });

    test('afk.pr_open without a PR URL is ignored', () {
      expect(
        centerNotificationFromEvent(
          event(
            id: 'evt_x',
            type: BridgeEventType.afkPrOpen,
            data: {'issueNumber': 41, 'title': 'Fix thing'},
          ),
        ),
        isNull,
      );
    });

    test('non-notification stream events are ignored', () {
      expect(
        centerNotificationFromEvent(
          event(
            id: 'evt_t',
            type: OpencodeEventType.sessionTextDelta,
            data: {'sessionID': 'ses_1'},
          ),
        ),
        isNull,
      );
      expect(
        centerNotificationFromEvent(
          event(
            id: 'evt_s',
            type: OpencodeEventType.sessionExecutionStarted,
            data: {'sessionID': 'ses_1'},
          ),
        ),
        isNull,
      );
    });

    test('an event without an id gets a deterministic identity', () {
      final first = centerNotificationFromEvent(
        event(
          id: '',
          type: OpencodeEventType.permissionAsked,
          data: {'sessionID': 'ses_1'},
          created: 42,
        ),
      );
      final second = centerNotificationFromEvent(
        event(
          id: '',
          type: OpencodeEventType.permissionAsked,
          data: {'sessionID': 'ses_1'},
          created: 42,
        ),
      );
      expect(first?.id, isNotEmpty);
      expect(second?.id, first?.id);
    });
  });
}
