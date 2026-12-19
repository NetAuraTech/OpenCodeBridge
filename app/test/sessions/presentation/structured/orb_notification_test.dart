// The bridge-injected orb notification detection (issue #754): the user
// message's leading `Orb <name> ` prefix — the three builders' shared
// convention — extracted client-side, with everything that must NOT match.

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/presentation/structured/orb_notification.dart';

void main() {
  group('bridgeInjectedOrbName (issue #754)', () {
    test('the completion prefix extracts the orb name', () {
      const message = SessionMessage(
        role: 'user',
        text:
            'Orb t754-author-label done — work on branch `t754-x`\n'
            '\nStatus: succeeded',
      );
      expect(bridgeInjectedOrbName(message), 't754-author-label');
    });

    test('the question-asked prefix extracts the orb name', () {
      const message = SessionMessage(
        role: 'user',
        text:
            'Orb detail-centering is asking: Which theme? — '
            'answer in its session',
      );
      expect(bridgeInjectedOrbName(message), 'detail-centering');
    });

    test('the mid-task notify prefix extracts the orb name', () {
      const message = SessionMessage(
        role: 'user',
        text:
            'Orb ui-centering reports: the commit is done but the '
            'push failed',
      );
      expect(bridgeInjectedOrbName(message), 'ui-centering');
    });

    test('a name without any known suffix still matches the convention', () {
      // The rule is the leading `Orb <name> ` prefix, not a known verb:
      // the three builders' shapes ride it, but the rule is the convention.
      const message = SessionMessage(role: 'user', text: 'Orb x hello');
      expect(bridgeInjectedOrbName(message), 'x');
    });

    test('ordinary user text never matches', () {
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'user', text: 'fix the tests'),
        ),
        isNull,
      );
    });

    test('a prefix not at the very start never matches', () {
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'user', text: 'see Orb x done'),
        ),
        isNull,
      );
    });

    test('the name token and the trailing space are required', () {
      // No name after `Orb ` …
      expect(
        bridgeInjectedOrbName(const SessionMessage(role: 'user', text: 'Orb ')),
        isNull,
      );
      // … and no space after the name: `OrbX …` is not the convention.
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'user', text: 'OrbX done'),
        ),
        isNull,
      );
      // `Orb` alone (no trailing space, no name) is not the convention.
      expect(
        bridgeInjectedOrbName(const SessionMessage(role: 'user', text: 'Orb')),
        isNull,
      );
      // A newline instead of the space: the builders' convention is a space.
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'user', text: 'Orb\ndone'),
        ),
        isNull,
      );
    });

    test('the prefix is case-sensitive', () {
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'user', text: 'orb x done'),
        ),
        isNull,
      );
    });

    test('an assistant message never matches, whatever its text', () {
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'assistant', text: 'Orb x done'),
        ),
        isNull,
      );
    });

    test('a compaction or idle marker never matches', () {
      expect(
        bridgeInjectedOrbName(
          const SessionMessage(role: 'compaction', text: 'Orb x done'),
        ),
        isNull,
      );
      expect(bridgeInjectedOrbName(const SessionMessage(role: 'idle')), isNull);
    });

    test('a user message with no text never matches', () {
      expect(bridgeInjectedOrbName(const SessionMessage(role: 'user')), isNull);
    });
  });
}
