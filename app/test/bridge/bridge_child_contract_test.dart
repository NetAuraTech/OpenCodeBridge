import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/bridge_child_contract.dart';

void main() {
  group('bridge child contract (issue #512)', () {
    final healthUri = Uri.parse('http://127.0.0.1:48201/api/health');

    test('the ready line is the prefix and the health URI', () {
      expect(
        bridgeReadyLine(healthUri),
        'opencodebridge:bridge-ready http://127.0.0.1:48201/api/health',
      );
    });

    test('a ready line parses back to its health URI', () {
      expect(parseBridgeReadyLine(bridgeReadyLine(healthUri)), healthUri);
    });

    test('a ready line with a trailing newline still parses', () {
      expect(
        parseBridgeReadyLine('${bridgeReadyLine(healthUri)}\n'),
        healthUri,
      );
    });

    test('a line that is not a ready line parses to null', () {
      expect(parseBridgeReadyLine('some bridge log line'), isNull);
      expect(parseBridgeReadyLine(''), isNull);
    });

    test('a ready prefix without a usable absolute URI parses to null', () {
      // `not a uri` carries spaces (unparseable); `foo` would parse as a
      // bare relative path — the contract only accepts a scheme+host URI,
      // the health URI shape the child reports.
      expect(
        parseBridgeReadyLine('opencodebridge:bridge-ready not a uri'),
        isNull,
      );
      expect(parseBridgeReadyLine('opencodebridge:bridge-ready foo'), isNull);
      expect(parseBridgeReadyLine('opencodebridge:bridge-ready'), isNull);
    });
  });
}
