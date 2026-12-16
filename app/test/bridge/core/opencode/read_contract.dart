import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/sessions/model/command.dart';

/// The shared JSON-passthrough contract (ticket #716, spec #698): every
/// [OpencodeService] answers [OpencodeService.read] for EVERY family member,
/// and a per-session read carries its session id to the answer it gives.
///
/// The family is one named interface member instead of one member per
/// operation, so the shared claim is one: the member is total over
/// [OpencodeRead] (no value falls through an implementation's switch), and
/// the read it answers is the one asked for — the session id comes back in
/// the payload the fake's answer carries. Both the HTTP transport and the
/// composite run this same contract, so the member's implementation and the
/// composite's delegation are covered by one shared suite rather than
/// hand-written cases.
///
/// [label] is the full, human-readable group title for the suite it runs in
/// (the transport or composite under test, e.g.
/// `OpencodeHttpService read (ticket #716)`).
///
/// [reset] runs before every contract test (fresh call records). [service]
/// builds the [OpencodeService] under test; the suite calls `read` once per
/// member — a per-session read with the session id, a global read without —
/// and asserts the answer is a string. The per-endpoint wire shapes
/// (the envelope unwrap, the query params) stay each implementation's own
/// tests; what this contract pins is the member's totality and its
/// session-id plumbing, which is exactly what a new family member must
/// move through.
void runReadContract(
  String label, {
  required void Function() reset,
  required OpencodeService Function() service,
}) {
  group(label, () {
    setUp(reset);

    for (final read in OpencodeRead.values) {
      test('read(${read.name}) answers through the interface member', () async {
        final answer = await service().read(
          read,
          sessionId: read.perSession ? 'ses_contract' : null,
        );
        expect(answer, isA<String>());
      });
    }

    for (final read in OpencodeRead.values.where((r) => r.perSession)) {
      test(
        'read(${read.name}) carries the session id through to the answer',
        () async {
          // The fake's answer embeds the id it was called with, so the
          // assertion proves the id reached the answer — the plumbing a new
          // family member must move through.
          final answer = await service().read(read, sessionId: 'ses_contract');
          expect(
            answer,
            contains('ses_contract'),
            reason:
                'read(${read.name}) did not carry the session id through to '
                'the answer (ticket #716: the grouped member is the whole '
                'family\'s plumbing)',
          );
        },
      );
    }
  });
}
