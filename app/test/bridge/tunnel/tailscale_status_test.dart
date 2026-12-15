import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/tailscale_status.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_cli_contract.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// A fake CLI child replaying a fixed `tailscale status --json` answer
/// (the `FakeCliProcess` pattern of the tunnel tests): the exit code plus
/// the stdout/stderr payloads.
class FakeTailscaleCliProcess implements CliProcess {
  FakeTailscaleCliProcess({this.code = 0, this.out = '', this.err = ''});

  final int code;
  final String out;
  final String err;

  final Completer<int> _exited = Completer<int>();

  @override
  int get pid => 9101;

  @override
  Future<int> get exitCode {
    Future<void>.delayed(const Duration(milliseconds: 1))
        .then((_) => _exited.complete(code));
    return _exited.future;
  }

  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode(out));

  @override
  Stream<List<int>> get stderr => Stream.value(utf8.encode(err));

  @override
  bool kill() {
    if (!_exited.isCompleted) _exited.complete(code);
    return true;
  }
}

/// A `tailscale status --json` payload for a connected node (the `Self`
/// block carries the MagicDNS name and the tailnet IP). The values are
/// fictional — the real ones live in the probe doc, never in tests.
String connectedStatusJson() => jsonEncode({
  'Version': '1.106.5',
  'BackendState': 'Running',
  'Self': {
    'DNSName': 'test-host.tailnet-test.ts.net.',
    'Addresses': <String>['100.100.100.100', 'fd00::2'],
    'OS': 'linux',
  },
  'Peer': <String, Object>{},
});

void main() {
  late List<List<String>> argvs;

  setUp(() {
    argvs = [];
  });

  TailscaleStatusDetector detectorWith(FakeTailscaleCliProcess child) {
    return TailscaleStatusDetector(
      spawner: (List<String> argv) async {
        argvs.add(argv);
        return child;
      },
      timeout: const Duration(milliseconds: 100),
    );
  }

  test(
    'detect() drives `tailscale status --json` through the spawner seam',
    () async {
      final state = await detectorWith(
        FakeTailscaleCliProcess(out: connectedStatusJson()),
      ).detect();

      expect(argvs, [
        ['tailscale', 'status', '--json'],
      ]);
      expect(state.status, TunnelStatus.connected);
    },
  );

  test(
    'a connected node reports the MagicDNS name and the tailnet IP',
    () async {
      final state = await detectorWith(
        FakeTailscaleCliProcess(out: connectedStatusJson()),
      ).detect();

      expect(state.status, TunnelStatus.connected);
      // The MagicDNS name keeps the trailing dot the CLI emits (the DNS root);
      // the report carries it as the CLI gave it.
      expect(state.magicDnsName, 'test-host.tailnet-test.ts.net.');
      expect(state.tailnetIp, '100.100.100.100');
    },
  );

  test('the connected state maps onto the report shape', () async {
    final report = (await detectorWith(
      FakeTailscaleCliProcess(out: connectedStatusJson()),
    ).detect()).toReport();

    // The report carries the lifecycle state plus the serve-URL raw
    // material (the MagicDNS name and the tailnet IP).
    expect(report.status, TunnelStatus.connected);
    expect(report.magicDnsName, 'test-host.tailnet-test.ts.net.');
    expect(report.tailnetIp, '100.100.100.100');
  });

  test('a spawn failure (no binary on the PATH) is not_installed', () async {
    final detector = TailscaleStatusDetector(
      spawner: (List<String> argv) async {
        argvs.add(argv);
        throw const ProcessException('tailscale', <String>[], 'not found', 2);
      },
    );

    final state = await detector.detect();
    expect(state.status, TunnelStatus.notInstalled);
    expect(state.magicDnsName, isNull);
    expect(state.tailnetIp, isNull);
  });

  test('a non-zero exit with no output is not_installed', () async {
    final state = await detectorWith(FakeTailscaleCliProcess(code: 1)).detect();

    expect(state.status, TunnelStatus.notInstalled);
  });

  test(
    'a non-zero exit with a daemon error is installed_not_running',
    () async {
      final state = await detectorWith(
        FakeTailscaleCliProcess(code: 1, err: 'Tailscale is stopped.'),
      ).detect();

      expect(state.status, TunnelStatus.installedNotRunning);
    },
  );

  test(
    'a running daemon with no Self block is running_not_connected',
    () async {
      final state = await detectorWith(
        FakeTailscaleCliProcess(
          out: jsonEncode({
            'BackendState': 'NeedsLogin',
            'Self': <String, Object>{},
          }),
        ),
      ).detect();

      expect(state.status, TunnelStatus.runningNotConnected);
      expect(state.magicDnsName, isNull);
      expect(state.tailnetIp, isNull);
    },
  );

  test(
    'a Self block without a MagicDNS name is running_not_connected',
    () async {
      final state = await detectorWith(
        FakeTailscaleCliProcess(
          out: jsonEncode({
            'BackendState': 'Running',
            'Self': {
              'Addresses': <String>['100.100.100.100'],
            },
          }),
        ),
      ).detect();

      expect(state.status, TunnelStatus.runningNotConnected);
    },
  );

  test('a Self block without addresses is running_not_connected', () async {
    final state = await detectorWith(
      FakeTailscaleCliProcess(
        out: jsonEncode({
          'BackendState': 'Running',
          'Self': {'DNSName': 'test-host.tailnet-test.ts.net.'},
        }),
      ),
    ).detect();

    expect(state.status, TunnelStatus.runningNotConnected);
  });

  test('malformed JSON is not_installed (the conservative fallback)', () async {
    final state = await detectorWith(
      FakeTailscaleCliProcess(out: 'not json at all'),
    ).detect();

    expect(state.status, TunnelStatus.notInstalled);
  });
}
