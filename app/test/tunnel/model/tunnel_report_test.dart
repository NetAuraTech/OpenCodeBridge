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

  group('TunnelServeStateJson', () {
    test('parses the wire values', () {
      expect(
        TunnelServeStateJson.fromWire('inactive'),
        TunnelServeState.inactive,
      );
      expect(TunnelServeStateJson.fromWire('active'), TunnelServeState.active);
      expect(TunnelServeStateJson.fromWire('denied'), TunnelServeState.denied);
    });

    test('an unknown value is inactive', () {
      expect(TunnelServeStateJson.fromWire('weird'), TunnelServeState.inactive);
      expect(TunnelServeStateJson.fromWire(null), TunnelServeState.inactive);
    });

    test('the wire values match the contract', () {
      expect(TunnelServeState.inactive.toWire(), 'inactive');
      expect(TunnelServeState.active.toWire(), 'active');
      expect(TunnelServeState.denied.toWire(), 'denied');
    });
  });

  group('TunnelDiagnosticCategory (#777)', () {
    test('wire values and fixed guidance are stable', () {
      expect(TunnelDiagnosticCategory.cliMissing.toWire(), 'cli_missing');
      expect(
        TunnelDiagnosticCategory.malformedOutput.toWire(),
        'malformed_output',
      );
      expect(TunnelDiagnosticCategory.nonzeroExit.toWire(), 'nonzero_exit');
      expect(TunnelDiagnosticCategory.timedOut.toWire(), 'probe_timeout');
      expect(
        TunnelDiagnosticCategoryJson.fromWire('cli_missing'),
        TunnelDiagnosticCategory.cliMissing,
      );
      expect(
        TunnelDiagnosticCategoryJson.fromWire('malformed_output'),
        TunnelDiagnosticCategory.malformedOutput,
      );
      expect(
        TunnelDiagnosticCategoryJson.fromWire('nonzero_exit'),
        TunnelDiagnosticCategory.nonzeroExit,
      );
      expect(
        TunnelDiagnosticCategoryJson.fromWire('probe_timeout'),
        TunnelDiagnosticCategory.timedOut,
      );
      expect(TunnelDiagnosticCategoryJson.fromWire('weird'), isNull);
      expect(TunnelDiagnosticCategoryJson.fromWire(null), isNull);
      expect(
        TunnelDiagnosticCategory.cliMissing.guidance,
        'Tailscale CLI not found. Install Tailscale, then check again.',
      );
      expect(
        TunnelDiagnosticCategory.malformedOutput.guidance,
        'The Tailscale probe returned output that could not be understood. '
        'Check the Tailscale installation, then check again.',
      );
      expect(
        TunnelDiagnosticCategory.nonzeroExit.guidance,
        'The Tailscale probe failed. Start Tailscale, then check again.',
      );
      expect(
        TunnelDiagnosticCategory.timedOut.guidance,
        'The Tailscale probe timed out. Check that Tailscale is running, '
        'then check again.',
      );
    });

    test('diagnostic fields round-trip through the wire format', () {
      const report = TunnelReport(
        status: TunnelStatus.notInstalled,
        diagnosticCategory: TunnelDiagnosticCategory.cliMissing,
        diagnosticGuidance:
            'Tailscale CLI not found. Install Tailscale, '
            'then check again.',
      );
      expect(report.toJson()['diagnostic_category'], 'cli_missing');
      expect(
        report.toJson()['diagnostic_guidance'],
        'Tailscale CLI not found. Install Tailscale, then check again.',
      );
      expect(TunnelReport.fromJson(report.toJson()), report);
    });

    test('a missing guidance derives from the category on decode', () {
      final decoded = TunnelReport.fromJson({
        'status': 'not_installed',
        'diagnostic_category': 'nonzero_exit',
      });
      expect(decoded.diagnosticCategory, TunnelDiagnosticCategory.nonzeroExit);
      expect(
        decoded.diagnosticGuidance,
        TunnelDiagnosticCategory.nonzeroExit.guidance,
      );
    });
  });

  group('TunnelReport', () {
    const report = TunnelReport(
      status: TunnelStatus.connected,
      magicDnsName: 'test-host.tailnet-test.ts.net',
      tailnetIp: '100.100.100.100',
    );

    const serveReport = TunnelReport(
      status: TunnelStatus.connected,
      magicDnsName: 'test-host.tailnet-test.ts.net',
      tailnetIp: '100.100.100.100',
      serve: TunnelServeState.active,
      serveUrl: 'https://test-host.tailnet-test.ts.net',
    );

    const deniedReport = TunnelReport(
      status: TunnelStatus.connected,
      magicDnsName: 'test-host.tailnet-test.ts.net',
      tailnetIp: '100.100.100.100',
      serve: TunnelServeState.denied,
      serveGuidance:
          'Linux gates the tailscale serve config behind the operator role. '
          r'Run the one-time fix, then configure serve again: '
          r'sudo tailscale set --operator=$USER',
    );

    test('round-trips through the wire format', () {
      final decoded = TunnelReport.fromJson(report.toJson());
      expect(decoded, report);
    });

    test('the serve state round-trips too (#655)', () {
      expect(TunnelReport.fromJson(serveReport.toJson()), serveReport);
      expect(TunnelReport.fromJson(deniedReport.toJson()), deniedReport);
    });

    test('a report without the optional fields round-trips too', () {
      const none = TunnelReport(status: TunnelStatus.notConfigured);
      expect(TunnelReport.fromJson(none.toJson()), none);
      // The serve state defaults to inactive (the not-fronted state).
      expect(none.serve, TunnelServeState.inactive);
      expect(none.serveUrl, isNull);
      expect(none.serveGuidance, isNull);
    });

    test('the serving bridge version round-trips (#776)', () {
      const versioned = TunnelReport(
        status: TunnelStatus.connected,
        magicDnsName: 'test-host.tailnet-test.ts.net',
        tailnetIp: '100.100.100.100',
        bridgeVersion: '1.2.3',
      );
      expect(versioned.toJson()['bridge_version'], '1.2.3');
      expect(TunnelReport.fromJson(versioned.toJson()), versioned);
      expect(versioned.bridgeVersion, '1.2.3');
    });

    test('a report without bridge_version reads as no version (#776)', () {
      final decoded = TunnelReport.fromJson({
        'status': 'not_configured',
        'bridge_version': null,
      });
      expect(decoded.bridgeVersion, isNull);
      expect(
        TunnelReport(status: TunnelStatus.notConfigured)
            .toJson()['bridge_version'],
        isNull,
      );
    });

    test('a non-map body is an empty not_installed report', () {
      final decoded = TunnelReport.fromJson('nope');
      expect(decoded.status, TunnelStatus.notInstalled);
      expect(decoded.magicDnsName, isNull);
      expect(decoded.tailnetIp, isNull);
      expect(decoded.serve, TunnelServeState.inactive);
      expect(decoded.bridgeVersion, isNull);
    });

    test('a report without the serve fields reads as inactive (#655: an old '
        'bridge answers the #654 shape)', () {
      final decoded = TunnelReport.fromJson({
        'status': 'connected',
        'magic_dns_name': 'test-host.tailnet-test.ts.net',
        'tailnet_ip': '100.100.100.100',
      });
      expect(decoded.serve, TunnelServeState.inactive);
      expect(decoded.serveUrl, isNull);
      expect(decoded.serveGuidance, isNull);
    });

    test('the wire keys are the Tailscale lifecycle shape (no cloudflared '
        'fields)', () {
      final json = report.toJson();
      expect(
        json.keys,
        containsAll(<String>[
          'status',
          'magic_dns_name',
          'tailnet_ip',
          'serve',
          'serve_url',
          'serve_guidance',
          'bridge_version',
          'diagnostic_category',
          'diagnostic_guidance',
        ]),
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
