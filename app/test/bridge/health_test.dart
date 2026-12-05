import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/health.dart';

void main() {
  group('HealthReport', () {
    test('serializes to the wire statuses', () {
      const report = HealthReport(
        bridge: ComponentStatus.ok,
        opencode: ComponentStatus.unreachable,
        docker: ComponentStatus.notConfigured,
      );
      expect(report.toJson(), {
        'bridge': 'ok',
        'opencode': 'unreachable',
        'docker': 'not_configured',
      });
    });

    test('round-trips from JSON', () {
      const report = HealthReport(
        bridge: ComponentStatus.ok,
        opencode: ComponentStatus.unreachable,
        docker: ComponentStatus.notConfigured,
      );
      final decoded = HealthReport.fromJson(report.toJson());
      expect(decoded, report);
      expect(decoded.bridge, ComponentStatus.ok);
      expect(decoded.opencode, ComponentStatus.unreachable);
      expect(decoded.docker, ComponentStatus.notConfigured);
    });

    test('parses from a plain map as sent over HTTP', () {
      const json = {
        'bridge': 'ok',
        'opencode': 'unreachable',
        'docker': 'not_configured',
      };
      final report = HealthReport.fromJson(json);
      expect(report.toJson(), json);
    });

    test('the version marker is optional: absent when unstamped, present '
        'when stamped (issue #514)', () {
      // The unstamped bridge (a dev run, the in-process default): the wire
      // payload carries no `version` key — the shape is unchanged from before
      // the marker existed.
      const unstamped = HealthReport(
        bridge: ComponentStatus.ok,
        opencode: ComponentStatus.notConfigured,
        docker: ComponentStatus.notConfigured,
      );
      expect(unstamped.toJson().containsKey('version'), isFalse);
      expect(unstamped.version, isNull);

      // The stamped bridge (the release build's compiled child): the payload
      // carries the version — the freshness marker a packaged bundle serves.
      const stamped = HealthReport(
        bridge: ComponentStatus.ok,
        opencode: ComponentStatus.notConfigured,
        docker: ComponentStatus.notConfigured,
        version: '1.2.3',
      );
      expect(stamped.toJson()['version'], '1.2.3');
      expect(HealthReport.fromJson(stamped.toJson()), stamped);
      // The marker participates in equality: a different marker is a
      // different report.
      expect(stamped == unstamped, isFalse);
      const otherMarker = HealthReport(
        bridge: ComponentStatus.ok,
        opencode: ComponentStatus.notConfigured,
        docker: ComponentStatus.notConfigured,
        version: '9.9.9',
      );
      expect(stamped == otherMarker, isFalse);
      expect(stamped.hashCode == otherMarker.hashCode, isNot(true));
    });
  });
}
