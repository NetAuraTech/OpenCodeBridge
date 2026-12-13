import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_wire_codec.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/question.dart';

// The wire codec's unit tests (issue #622, spec #617 F4): the pure decode of
// the opencode service's message / tool-call / question-form shapes, tested
// at fixture speed — no transport, no socket, no server (prior art: the
// client half's pure decode-function tests, `events_decode_test.dart`).
//
// These pin the behavior the client's local-server integration tests covered
// through a real HTTP server; that leg stays as the end-to-end regression.
// The retry fixtures are the same captured service rows (issue #155) the
// integration replay serves, decoded here directly.
void main() {
  group('the wire codec — messages (issue #622)', () {
    // The service's `Session.Message.Info` rows of a turn, representative of
    // the kinds the structured view renders (the same shapes the
    // integration test's history serves).
    final userItem = <String, Object?>{
      'type': 'user',
      'id': 'm1',
      'time': {'created': 1},
      'text': 'do the thing',
    };
    final assistantItem = <String, Object?>{
      'type': 'assistant',
      'id': 'm2',
      'time': {'created': 2, 'streamed': 8, 'completed': 9},
      'agent': 'a',
      'model': 'm',
      'tokens': {
        'input': 100,
        'output': 50,
        'reasoning': 12,
        'cache': {'read': 5000, 'write': 10},
      },
      'content': [
        {'type': 'text', 'text': 'working'},
        {'type': 'reasoning', 'text': 'hmm'},
      ],
    };
    final compactionItem = <String, Object?>{
      'type': 'compaction',
      'id': 'm4',
      'time': {'created': 3},
      'status': 'completed',
      'reason': 'manual',
      'summary': 'the compressed context',
    };
    final idleItem = <String, Object?>{
      'type': 'idle',
      'id': 'm5',
      'time': {'created': 4},
      'outcome': 'succeeded',
    };

    test('a user item flattens to the user contract', () {
      expect(
        sessionMessageFromItem(userItem),
        const SessionMessage(
          id: 'm1',
          role: 'user',
          text: 'do the thing',
          created: 1,
        ),
      );
    });

    test('an assistant item carries the text, reasoning, turn stats, and '
        'the context gauge', () {
      final message = sessionMessageFromItem(assistantItem);
      expect(message, isNotNull);
      expect(message!.id, 'm2');
      expect(message.role, 'assistant');
      expect(message.text, 'working');
      expect(message.reasoning, 'hmm');
      // The turn stats' timestamps and billed tokens (issue #121).
      expect(message.created, 2);
      expect(message.streamed, 8);
      expect(message.completed, 9);
      expect(message.outputTokens, 50);
      expect(message.reasoningTokens, 12);
      // The context gauge: the model call's total input (100 + 5000 + 10).
      expect(message.contextTokens, 5110);
      expect(message.tools, isEmpty);
    });

    test('a compaction item keeps the summary the compaction wrote', () {
      expect(
        sessionMessageFromItem(compactionItem),
        const SessionMessage(
          id: 'm4',
          role: 'compaction',
          text: 'the compressed context',
          created: 3,
        ),
      );
    });

    test('an idle item maps to the turn-boundary role with its verdict', () {
      expect(
        sessionMessageFromItem(idleItem),
        const SessionMessage(id: 'm5', role: 'idle', outcome: 'succeeded'),
      );
    });

    test('the non-conversational kinds decode to nothing', () {
      expect(
        sessionMessageFromItem(const {
          'type': 'system',
          'id': 'm3',
          'time': {'created': 5},
          'text': 'boot',
        }),
        isNull,
      );
      expect(
        sessionMessageFromItem(const {
          'type': 'synthetic',
          'id': 'f1',
          'time': {'created': 100},
          'text': 'filler',
        }),
        isNull,
      );
    });

    test('a message with no time or tokens carries nulls, not zeros', () {
      final message = sessionMessageFromItem(const {
        'type': 'assistant',
        'id': 'm6',
        'content': <Object?>[],
      });
      expect(message, isNotNull);
      expect(message!.created, isNull);
      expect(message.streamed, isNull);
      expect(message.completed, isNull);
      expect(message.outputTokens, isNull);
      expect(message.reasoningTokens, isNull);
      expect(message.contextTokens, isNull);
    });

    test(
      'an idle item carries a failed turn\'s terminal error (issue #155)',
      () {
        final message = sessionMessageFromItem(const {
          'type': 'idle',
          'id': 'm7',
          'outcome': 'failed',
          'error': {
            'type': 'provider.no-route',
            'message': 'Model unavailable: amd/qwen3.8-flash-next',
          },
        });
        expect(message!.role, 'idle');
        expect(message.outcome, 'failed');
        expect(
          message.error,
          const StructuredError(
            type: 'provider.no-route',
            message: 'Model unavailable: amd/qwen3.8-flash-next',
          ),
        );
      },
    );
  });

  group('the wire codec — message ordering and time helpers (issue #622)', () {
    test('messageOrder sorts by time.created, the id breaking ties', () {
      final items = [
        <String, Object?>{
          'id': 'b',
          'time': {'created': 2},
        },
        <String, Object?>{
          'id': 'c',
          'time': {'created': 1},
        },
        <String, Object?>{
          'id': 'a',
          'time': {'created': 2},
        },
      ]..sort(messageOrder);
      // `c` first (created 1); the two created-2 rows tie-break by id.
      expect(items.map((i) => i['id']).toList(), ['c', 'a', 'b']);
    });

    test('messageOrder tolerates rows with no time (id-only order)', () {
      // A null `time.created` never wins the time comparison; the rows fall
      // through to the id tie-break, so the no-time rows order by id.
      final items = [
        <String, Object?>{'id': 'b'},
        <String, Object?>{'id': 'a'},
        <String, Object?>{
          'id': 'c',
          'time': {'created': 1},
        },
      ]..sort(messageOrder);
      expect(items.map((i) => i['id']).toList(), ['a', 'b', 'c']);
    });

    test('messageCreated reads time.created, null when absent', () {
      expect(
        messageCreated(const {
          'time': {'created': 42},
        }),
        42,
      );
      expect(
        messageCreated(const {
          'time': {'updated': 1},
        }),
        isNull,
      );
      expect(messageCreated(const {}), isNull);
      expect(messageCreated('not a map'), isNull);
    });

    test('messageTime reads any time stamp, null when absent', () {
      const item = {
        'time': {'created': 1, 'streamed': 2, 'completed': 3},
      };
      expect(messageTime(item, 'created'), 1);
      expect(messageTime(item, 'streamed'), 2);
      expect(messageTime(item, 'completed'), 3);
      expect(messageTime(item, 'archived'), isNull);
      expect(messageTime(null, 'created'), isNull);
    });

    test('tokenField reads one token count, null when absent', () {
      const tokens = {'output': 50, 'reasoning': 12};
      expect(tokenField(tokens, 'output'), 50);
      expect(tokenField(tokens, 'reasoning'), 12);
      expect(tokenField(tokens, 'input'), isNull);
      expect(tokenField(null, 'output'), isNull);
      expect(tokenField('not a map', 'output'), isNull);
    });
  });

  group('the wire codec — tool calls (issue #622)', () {
    test('a running tool part carries its input, no patch or answers', () {
      final call = toolCallFromPart(const {
        'type': 'tool',
        'id': 't1',
        'name': 'bash',
        'state': {
          'status': 'running',
          'input': {'command': 'ls'},
        },
      });
      expect(call.id, 't1');
      expect(call.name, 'bash');
      expect(call.status, 'running');
      expect(call.input, {'command': 'ls'});
      expect(call.error, isNull);
      expect(call.patch, isNull);
      expect(call.answers, isNull);
    });

    test('an errored tool part carries the structured error message', () {
      final call = toolCallFromPart(const {
        'type': 'tool',
        'id': 't2',
        'name': 'write',
        'state': {
          'status': 'error',
          'input': {'path': '/x'},
          'error': {'type': 'fail', 'message': 'denied'},
        },
      });
      expect(call.status, 'error');
      expect(call.error, 'denied');
      // A write with an error state carries no synthesized patch.
      expect(call.patch, isNull);
    });

    test('an edit carries the service-computed file patch', () {
      final call = toolCallFromPart(const {
        'type': 'tool',
        'id': 't3',
        'name': 'edit',
        'state': {
          'status': 'completed',
          'input': {'path': '/a.dart', 'oldString': 'a', 'newString': 'b'},
          'metadata': {
            'files': [
              {
                'file': 'a.dart',
                'patch': '--- a.dart\n+++ a.dart\n@@ -1 +1 @@\n-a\n+b\n',
                'status': 'modified',
                'additions': 1,
                'deletions': 1,
              },
            ],
          },
        },
      });
      expect(call.patch, '--- a.dart\n+++ a.dart\n@@ -1 +1 @@\n-a\n+b\n');
    });

    test('a write synthesizes the "new file" diff from its content', () {
      final call = toolCallFromPart(const {
        'type': 'tool',
        'id': 't4',
        'name': 'write',
        'state': {
          'status': 'completed',
          'input': {'path': '/w.txt', 'content': 'hello\nworld\n'},
          'metadata': {'truncated': false},
        },
      });
      expect(
        call.patch,
        'Index: /w.txt\n'
        '===================================================================\n'
        '--- /dev/null\n'
        '+++ /w.txt\n'
        '@@ -0,0 +1,2 @@\n'
        '+hello\n'
        '+world\n',
      );
    });

    test('the question tool carries the user\'s answers off its state', () {
      final call = toolCallFromPart(const {
        'type': 'tool',
        'id': 't5',
        'name': 'question',
        'state': {
          'status': 'completed',
          'input': {
            'questions': [
              {'question': 'Ship it?'},
            ],
          },
          'metadata': {
            'kind': 'question',
            'answers': [
              ['Yes'],
            ],
          },
        },
      });
      expect(call.answers, [
        ['Yes'],
      ]);
    });

    test('a part with no state decodes to the empty-status contract', () {
      final call = toolCallFromPart(const {'type': 'tool', 'name': 'bash'});
      expect(call.id, isNull);
      expect(call.name, 'bash');
      expect(call.status, '');
      expect(call.input, isNull);
    });

    test('the assistant message carries its tool parts in order', () {
      final message = sessionMessageFromItem(const {
        'type': 'assistant',
        'id': 'm2',
        'content': [
          {'type': 'text', 'text': 'working'},
          {
            'type': 'tool',
            'id': 't1',
            'name': 'bash',
            'state': {
              'status': 'running',
              'input': {'command': 'ls'},
            },
          },
        ],
      });
      expect(message!.tools, hasLength(1));
      expect(message.tools[0].id, 't1');
      expect(message.tools[0].name, 'bash');
    });
  });

  group('the wire codec — the captured retry fixtures (issue #155)', () {
    Future<List<SessionMessage>> fixtureMessages(String name) async {
      final raw = await File('test/fixtures/retry/$name').readAsString();
      final decoded = jsonDecode(raw);
      expect(decoded is Map<String, Object?>, isTrue);
      final data = (decoded as Map<String, Object?>)['data'];
      final rows = data is List ? data : const <Object?>[];
      // The client's composition: sort the (newest-first) service rows
      // chronologically, then decode — the codec decodes, the order is the
      // codec's own `messageOrder`.
      final sorted = [...rows]..sort(messageOrder);
      return [
        for (final row in sorted)
          if (row is Map<String, Object?>) ?sessionMessageFromItem(row),
      ];
    }

    SessionMessage messageById(List<SessionMessage> messages, String id) =>
        messages.firstWhere((m) => m.id == id);

    const rateLimitBody =
        '{"detail":{"error":{"message":"Model API rate limit exceeded; please retry later","type":"rate_limit_error","code":"token_concurrency_rate_limit_exceeded"}}}';
    const rateLimitMessage =
        'Provider request failed with HTTP 429: '
        '{"detail":{"error":{"message":"Model API rate limit exceeded; please retry later","type":"rate_limit_error","code":"token_concurrency_rate_limit_exceeded"}}}';
    const rateLimitError = StructuredError(
      type: 'provider.rate-limit',
      message: rateLimitMessage,
      status: 429,
      body: rateLimitBody,
      retryAfterMs: 1000,
    );

    test(
      'the in-flight 429 retry (attempt 2) decodes field-for-field',
      () async {
        final messages = await fixtureMessages(
          'message_429_inflight_attempt_2.json',
        );
        expect(messages.map((m) => m.id), [
          'msg_1c68f428f001S3dFNmh3LTTnuU',
          'msg_1c68f42c7001H8MgETik6BH3y4',
        ]);
        final assistant = messageById(
          messages,
          'msg_1c68f42c7001H8MgETik6BH3y4',
        );
        expect(assistant.role, 'assistant');
        // No content yet: a retried turn has produced nothing.
        expect(assistant.text, isNull);
        expect(assistant.tools, isEmpty);
        expect(assistant.created, 1794332639945);
        expect(
          assistant.retry,
          const MessageRetry(
            attempt: 2,
            at: 1794332643505,
            error: rateLimitError,
          ),
        );
        // Exactly one of retry / error on the message; no verdict on an
        // assistant row.
        expect(assistant.error, isNull);
        expect(assistant.outcome, isNull);
      },
    );

    test('the same row re-read at attempt 3 climbs in place', () async {
      final messages = await fixtureMessages(
        'message_429_inflight_attempt_3.json',
      );
      final assistant = messageById(messages, 'msg_1c68f42c7001H8MgETik6BH3y4');
      expect(
        assistant.retry,
        const MessageRetry(
          attempt: 3,
          at: 1794332647492,
          error: rateLimitError,
        ),
      );
      expect(assistant.error, isNull);
    });

    test('a retried-then-succeeded message reads back clean', () async {
      final messages = await fixtureMessages('message_429_succeeded.json');
      final assistant = messageById(messages, 'msg_1c68f42c7001H8MgETik6BH3y4');
      expect(assistant.retry, isNull);
      expect(assistant.error, isNull);
      expect(assistant.text, '\n\none');
      expect(assistant.created, 1794332647500);
      expect(assistant.streamed, 1794332650175);
      expect(assistant.completed, 1794332650176);
      expect(assistant.contextTokens, 9549);
      expect(assistant.outputTokens, 37);
      expect(assistant.reasoningTokens, 34);
      // The turn's verdict carries on the idle boundary row.
      final idle = messageById(messages, 'msg_1c68f6ac1001IhNVGv7ax9XhHS');
      expect(idle.role, 'idle');
      expect(idle.outcome, 'succeeded');
      expect(idle.error, isNull);
    });

    test('an exhausted turn\'s terminal error lands on the idle row', () async {
      final messages = await fixtureMessages(
        'message_failed_model_unavailable.json',
      );
      // The non-retryable failure writes no assistant row: the terminal
      // error lands on the idle row instead.
      expect(messages.map((m) => m.id), [
        'msg_1c692fb9800116ZYsWHYV7S4AG',
        'msg_1c692fbae0017m3RHjuXe6ewTR',
      ]);
      final idle = messageById(messages, 'msg_1c692fbae0017m3RHjuXe6ewTR');
      expect(idle.role, 'idle');
      expect(idle.outcome, 'failed');
      expect(
        idle.error,
        const StructuredError(
          type: 'provider.no-route',
          message: 'Model unavailable: amd/qwen3.8-flash-next',
        ),
      );
      expect(idle.retry, isNull);
    });
  });

  group('the wire codec — question forms (issue #622)', () {
    // The service's pending form list: a question form (the agent's
    // `question` tool) plus a non-question form the filter must drop.
    final questionForm = <String, Object?>{
      'id': 'form_q',
      'sessionID': 'ses_1',
      'title': 'Questions',
      'metadata': {'kind': 'question', 'tool': 'question'},
      'fields': [
        {
          'key': 'q0',
          'title': 'Ship it?',
          'description': 'Should I ship it?',
          'type': 'string',
          'custom': true,
          'options': [
            {'value': 'Yes', 'label': 'Yes', 'description': 'ship it'},
            {'value': 'No', 'label': 'No', 'description': 'hold off'},
          ],
        },
        {
          'key': 'q1',
          'title': 'Areas',
          'description': 'Which areas do you want?',
          'type': 'multiselect',
          'options': [
            {'value': 'A', 'label': 'A', 'description': 'area A'},
            {'value': 'B', 'label': 'B', 'description': 'area B'},
          ],
        },
      ],
    };
    final todoForm = <String, Object?>{
      'id': 'form_todo',
      'sessionID': 'ses_1',
      'title': 'Todos',
      'metadata': {'kind': 'todo'},
      'fields': <Object?>[],
    };

    test('isQuestionForm keeps the question kind and drops the rest', () {
      expect(isQuestionForm(questionForm), isTrue);
      expect(isQuestionForm(todoForm), isFalse);
      expect(
        isQuestionForm(const {
          'id': 'f',
          'metadata': {'kind': 'other'},
        }),
        isFalse,
      );
      expect(isQuestionForm(const {'id': 'f'}), isFalse);
    });

    test('questionFormFrom flattens the form without the q-keys', () {
      expect(
        questionFormFrom(questionForm),
        const QuestionForm(
          id: 'form_q',
          title: 'Questions',
          questions: [
            Question(
              header: 'Ship it?',
              question: 'Should I ship it?',
              multiple: false,
              custom: true,
              options: [
                QuestionOption(label: 'Yes', description: 'ship it'),
                QuestionOption(label: 'No', description: 'hold off'),
              ],
            ),
            Question(
              header: 'Areas',
              question: 'Which areas do you want?',
              multiple: true,
              custom: false,
              options: [
                QuestionOption(label: 'A', description: 'area A'),
                QuestionOption(label: 'B', description: 'area B'),
              ],
            ),
          ],
        ),
      );
    });

    test('questionFormFrom defaults an absent title to Questions', () {
      final form = questionFormFrom(const {'id': 'f'});
      expect(form.title, 'Questions');
      expect(form.questions, isEmpty);
    });

    test('questionAnswerRecord rebuilds the q0/q1 answer record', () {
      final fields = [
        for (final f in questionForm['fields']! as List)
          if (f is Map<String, Object?>) f,
      ];
      expect(
        questionAnswerRecord(fields, [
          ['Yes'],
          ['A', 'B'],
        ]),
        {
          'q0': 'Yes',
          'q1': ['A', 'B'],
        },
      );
    });

    test('questionAnswerRecord empties unselected and missing questions', () {
      final fields = [
        for (final f in questionForm['fields']! as List)
          if (f is Map<String, Object?>) f,
      ];
      // No selection for either question: the string field answers with the
      // empty option value, the multiselect with the empty list.
      expect(questionAnswerRecord(fields, [[], []]), {
        'q0': '',
        'q1': <String>[],
      });
      // A missing entry is treated as an empty selection too.
      expect(
        questionAnswerRecord(fields, [
          ['No'],
        ]),
        {'q0': 'No', 'q1': <String>[]},
      );
    });

    test('questionAnswerRecord falls back to the positional q-keys', () {
      // A field with no `key` falls back to `q$i`.
      expect(
        questionAnswerRecord(
          const [
            {'type': 'string'},
            {'type': 'multiselect'},
          ],
          [
            ['x'],
            ['y', 'z'],
          ],
        ),
        {
          'q0': 'x',
          'q1': ['y', 'z'],
        },
      );
    });
  });
}
