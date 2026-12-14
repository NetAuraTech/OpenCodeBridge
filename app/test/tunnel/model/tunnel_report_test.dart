import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

void main() {
  group('TunnelStatusJson', () {
    test('parses the wire values', () {
      expect(
        TunnelStatusJson.fromWire('not_installed'),
        TunnelStatus.notInstalled,
      );
      expect(
        TunnelStatusJson.fromWire('installed_not_running'),
        TunnelStatus.installedNotRunning,
      );
      expect(
        TunnelStatusJson.fromWire('running_not_connected'),
        TunnelStatus.runningNotConnected,
      );
      expect(TunnelStatusJson.fromWire('connected'), TunnelStatus.connected);
      expect(
        TunnelStatusJson.fromWire('not_configured'),
        TunnelStatus.notConfigured,
      );
    });

    test('an unknown value is not_installed', () {
      expect(TunnelStatusJson.fromWire('weird'), TunnelStatus.notInstalled);
      expect(TunnelStatusJson.fromWire(null), TunnelStatus.notInstalled);
    });

    test('the wire values match the contract', () {
      expect(TunnelStatus.notInstalled.toWire(), 'not_installed');
      expect(
        TunnelStatus.installedNotRunning.toWire(),
        'installed_not_running',
      );
      expect(
        TunnelStatus.runningNotConnected.toWire(),
        'running_not_connected',
      );
      expect(TunnelStatus.connected.toWire(), 'connected');
      expect(TunnelStatus.notConfigured.toWire(), 'not_configured');
    });
  });

  group('TunnelReport', () {
    const report = TunnelReport(
      status: TunnelStatus.connected,
      magicDnsName: 'test-host.tailnet-test.ts.net',
      tailnetIp: '100.100.100.100',
    );

    test('round-trips through the wire format', () {
      final decoded = TunnelReport.fromJson(report.toJson());
      expect(decoded, report);
    });

    test('a report without the optional fields round-trips too', () {
      const none = TunnelReport(status: TunnelStatus.notConfigured);
      expect(TunnelReport.fromJson(none.toJson()), none);
    });

    test('a non-map body is an empty not_installed report', () {
      final decoded = TunnelReport.fromJson('nope');
      expect(decoded.status, TunnelStatus.notInstalled);
      expect(decoded.magicDnsName, isNull);
      expect(decoded.tailnetIp, isNull);
    });

    test('the wire keys are the Tailscale lifecycle shape (no cloudflared '
        'fields)', () {
      final json = report.toJson();
      expect(
        json.keys,
        containsAll(<String>['status', 'magic_dns_name', 'tailnet_ip']),
      );
      // The old cloudflared report fields are gone from the shape (#654).
      expect(json.keys, isNot(contains('running')));
      expect(json.keys, isNot(contains('connections')));
      expect(json.keys, isNot(contains('port')));
      expect(json.keys, isNot(contains('hostname')));
      expect(json.keys, isNot(contains('missing')));
      expect(json.keys, isNot(contains('details')));
    });
  });
}
