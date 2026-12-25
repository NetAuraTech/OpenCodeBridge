// In-view find (issue #767): the pure matching over the loaded window.

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/presentation/structured/in_view_find.dart';

void main() {
  group('findMatchIndices', () {
    final messages = [
      const SessionMessage(role: 'user', text: 'Fix the parser'),
      const SessionMessage(
        role: 'assistant',
        text: 'The parser is ready',
        reasoning: 'thinking about the parser',
      ),
      const SessionMessage(role: 'assistant', text: 'unrelated reply'),
      const SessionMessage(
        role: 'assistant',
        tools: [
          ToolCall(name: 'shell', status: 'error', error: 'parser exploded'),
        ],
      ),
    ];

    test('matches case-insensitively in chronological order', () {
      expect(findMatchIndices(messages, 'PARSER'), [0, 1, 3]);
    });

    test('matches reasoning and tool error text', () {
      expect(findMatchIndices(messages, 'thinking'), [1]);
      expect(findMatchIndices(messages, 'exploded'), [3]);
    });

    test('empty or blank query matches nothing', () {
      expect(findMatchIndices(messages, ''), isEmpty);
      expect(findMatchIndices(messages, '   '), isEmpty);
    });

    test('no match returns empty', () {
      expect(findMatchIndices(messages, 'needle'), isEmpty);
    });

    test('only the supplied (loaded) messages are searched', () {
      // The window bound is the caller's responsibility: a message outside
      // the supplied list can never match, however the query matches it.
      expect(findMatchIndices(messages.sublist(1), 'Fix'), isEmpty);
      expect(findMatchIndices(messages.sublist(1), 'parser'), [0, 2]);
    });
  });

  group('stepFindOrdinal', () {
    test('steps forward and wraps', () {
      expect(stepFindOrdinal([0, 2, 5], 0, 1), 1);
      expect(stepFindOrdinal([0, 2, 5], 2, 1), 0);
    });

    test('steps backward and wraps', () {
      expect(stepFindOrdinal([0, 2, 5], 0, -1), 2);
      expect(stepFindOrdinal([0, 2, 5], 1, -1), 0);
    });

    test('empty matches have no ordinal', () {
      expect(stepFindOrdinal(const [], 0, 1), -1);
    });
  });
}
