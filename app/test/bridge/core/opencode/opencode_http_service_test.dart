import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_http_service.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/sessions/model/command.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/permission.dart';
import 'package:opencodebridge/sessions/model/question.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

import 'read_contract.dart';

import '../../sessions/cancel_contract.dart';

/// A stand-in for the shared opencode service: it serves the four endpoints
/// the bridge needs, checks Basic auth, and paginates `GET /api/session` in
/// small pages to exercise the client's cursor loop.
void main() {
  const password = 'secret';
  // The service's `order=desc` (newest first) page order. `ses_3` carries the
  // service's `time.archived` fact (issue #234, the research's raw list item):
  // a number while archived; absent or `null` when not.
  final allSessions = [
    {
      'id': 'ses_3',
      'title': 'c',
      'projectID': 'p2',
      'time': {'created': 300, 'archived': 301},
      'location': {'directory': '/c'},
    },
    {
      'id': 'ses_2',
      'title': 'b',
      'projectID': 'p1',
      'time': {'created': 200},
      'location': {'directory': '/b'},
    },
    {
      'id': 'ses_1',
      'title': 'a',
      'projectID': 'p1',
      'time': {'created': 100},
      'location': {'directory': '/a'},
    },
  ];
  final projects = [
    {'id': 'p1', 'canonical': '/proj/one'},
    {'id': 'p2', 'canonical': '/proj/two', 'name': 'Two'},
  ];
  final active = <String, Object?>{
    'ses_2': {'type': 'running'},
  };
  const pageSize = 2;

  // The service's `Session.Info` for `ses_1` (the detail endpoint).
  final detailInfo = {
    'id': 'ses_1',
    'title': 'one',
    'projectID': 'p1',
    'cost': 1.5,
    'tokens': {
      'input': 100,
      'output': 50,
      'reasoning': 5,
      'cache': {'read': 10, 'write': 2},
    },
    'outcome': 'succeeded',
    'location': {'directory': '/one'},
    'time': {'created': 100, 'updated': 200},
    'model': {'id': 'mod1', 'providerID': 'prov1', 'variant': 'v1'},
    'agent': 'plan',
    // The session's per-session permission rules as the service reports them
    // (the `Session.Info.permissions` the create call's `permissions` field
    // is reported back on, spec #420).
    'permissions': [
      {'action': 'shell', 'resource': 'git push --force *', 'effect': 'deny'},
      {'action': 'shell', 'resource': 'gh pr merge *', 'effect': 'deny'},
    ],
  };

  // The detail of `ses_2`: the model is unknown to the registry, so the
  // context limit must fall back to `null`.
  final detailInfo2 = {
    'id': 'ses_2',
    'title': 'two',
    'cost': 0,
    'tokens': {
      'input': 0,
      'output': 0,
      'reasoning': 0,
      'cache': {'read': 0, 'write': 0},
    },
    'location': {'directory': '/two'},
    'model': {'id': 'unknown-model', 'providerID': 'prov2'},
  };

  // The service's model registry (the `limit.context` context windows, and
  // the model / variant picker's `name` + `variants`).
  final modelRegistry = [
    {
      'id': 'mod1',
      'modelID': 'mod1',
      'providerID': 'prov1',
      'name': 'Model One',
      'limit': {'context': 123456},
      'variants': [
        {'id': 'v1'},
        {'id': 'v2'},
      ],
    },
  ];

  // The detail of `ses_3`: no model, no projectID (the command menu's
  // `currentModel` null and `worktrees` no-project paths).
  final detailInfo3 = {
    'id': 'ses_3',
    'title': 'three',
    'cost': 0,
    'tokens': {
      'input': 0,
      'output': 0,
      'reasoning': 0,
      'cache': {'read': 0, 'write': 0},
    },
    'location': {'directory': '/three'},
  };

  // The service's `Session.Message.Info` history for `ses_1` (endpoint 6).
  // The fake serves it newest-first in pages of at most 200 (the service's
  // pagination), and the 200 `synthetic` filler items push the history past
  // one full page so the client's loop is exercised. The `system` item must
  // be skipped by the client.
  final historyMessages = <Map<String, Object?>>[
    {
      'type': 'user',
      'id': 'm1',
      'time': {'created': 1},
      'text': 'do the thing',
    },
    {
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
        {
          'type': 'tool',
          'id': 't1',
          'name': 'bash',
          'time': {'created': 3},
          'state': {
            'status': 'running',
            'input': {'command': 'ls'},
          },
        },
        {'type': 'reasoning', 'text': 'hmm'},
        {
          'type': 'tool',
          'id': 't2',
          'name': 'write',
          'time': {'created': 4},
          'state': {
            'status': 'error',
            'input': {'path': '/x'},
            'error': {'type': 'fail', 'message': 'denied'},
          },
        },
        {
          'type': 'tool',
          'id': 't3',
          'name': 'edit',
          'time': {'created': 5},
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
        },
        {
          'type': 'tool',
          'id': 't4',
          'name': 'write',
          'time': {'created': 6},
          'state': {
            'status': 'completed',
            'input': {'path': '/w.txt', 'content': 'hello\nworld\n'},
            'metadata': {'truncated': false},
          },
        },
        {
          'type': 'tool',
          'id': 't5',
          'name': 'question',
          'time': {'created': 7},
          'state': {
            'status': 'completed',
            'input': {
              'questions': [
                {'question': 'Ship it?'},
                {'question': 'Which environment?'},
              ],
            },
            'metadata': {
              'kind': 'question',
              'answers': [
                ['Yes'],
                ['Staging'],
              ],
            },
          },
        },
      ],
    },
    {
      'type': 'compaction',
      'id': 'm4',
      'time': {'created': 3},
      'status': 'completed',
      'reason': 'manual',
      'summary': 'the compressed context',
    },
    {
      // The marker closing the turn (issue #121): mapped to the contract's
      // `idle` role, the turn stats' boundary.
      'type': 'idle',
      'id': 'm5',
      'time': {'created': 4},
      'outcome': 'succeeded',
    },
    {
      'type': 'system',
      'id': 'm3',
      'time': {'created': 5},
      'text': 'boot',
    },
    for (var i = 0; i < 200; i++)
      {
        'type': 'synthetic',
        'id': 'f$i',
        'time': {'created': 100 + i},
        'text': 'filler $i',
      },
  ];

  // The service's pending `Permission.Request` list for `ses_1`.
  final pendingPerms = [
    {
      'id': 'per_1',
      'sessionID': 'ses_1',
      'action': 'shell',
      'resources': ['ls'],
    },
  ];

  // The service's pending form list for `ses_1` (issue #50): a question form
  // (the agent's `question` tool) plus a non-question form the client must
  // filter out.
  final pendingForms = [
    {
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
    },
    {
      'id': 'form_todo',
      'sessionID': 'ses_1',
      'title': 'Todos',
      'metadata': {'kind': 'todo'},
      'fields': <Object?>[],
    },
  ];

  final createBodies = <Map<String, Object?>>[];
  final promptBodies = <Map<String, Object?>>[];
  final replyBodies = <Map<String, Object?>>[];
  final repliedRequestIDs = <String>[];
  final messageOffsets = <int>[];
  final formReplyBodies = <Map<String, Object?>>[];
  final dismissedFormPaths = <String>[];

  // The captured service row(s) (issue #155's probe fixtures) served verbatim
  // by `GET /api/session/ses_155/message` to replay through the real parser:
  // `null` when the replay route is not under test.
  Object? replayMessages;

  // How many times the replay route was read (a second walk would be a
  // double-page bug in `getMessages`).
  var replayMessagesReads = 0;

  // The command-menu (issue #46) registries and recorded request bodies.
  final projectCommands = [
    {'name': 'deploy', 'description': 'ship it'},
    {'name': 'review'}, // no description: the client must default to ''.
  ];
  final agentRegistry = [
    {'id': 'build', 'name': 'Build', 'description': 'the builder'},
    {'id': 'plan'}, // no name/description: the client defaults to the id.
  ];
  final skillRegistry = [
    {'id': 'orbs', 'name': 'Orbs', 'description': 'manage orbs'},
  ];
  final commandBodies = <Map<String, Object?>>[];
  final setModelBodies = <Map<String, Object?>>[];
  final setAgentBodies = <Map<String, Object?>>[];
  final skillActivations = <Map<String, Object?>>[];
  final revertStages = <Map<String, Object?>>[];
  final moveBodies = <Map<String, Object?>>[];
  final generateBodies = <Map<String, Object?>>[];
  final connectBodies = <Map<String, Object?>>[];
  final renameBodies = <Map<String, Object?>>[];
  final archivedBodies = <Map<String, Object?>>[];
  final deletedPaths = <String>[];
  // Cancel-a-turn (issue #158): the recorded `/api/session/{id}/interrupt`
  // paths, in request order.
  final interruptedPaths = <String>[];
  // Issue #160: when false the fake service withholds the interrupt route
  // (every `POST /api/session/{id}/interrupt` is a 404, like an old service
  // binary). Mutable so one client instance can be re-tested after the
  // service "restarts upgraded" (the re-probe path).
  bool interruptRouteAvailable = true;
  // The recorded detail reads: the disambiguation a transport with an
  // unproven interrupt route makes after an interrupt 404. A remembered
  // `supported` must never add one (no second probe request).
  final detailReads = <String>[];
  final statsQueries = <String?>[];
  final worktreeQueries = <String?>[];
  // The `@` menu's file search (issue #58): the recorded `/api/fs/find`
  // query params, in request order.
  final fsFindQueries = <Map<String, String>>[];
  // The `/` menu's command registry and the `@` menu's skill registry
  // (issue #610): the recorded `/api/command` / `/api/skill` query params,
  // in request order — the project scoping rides the deepObject param.
  final commandQueries = <Map<String, String>>[];
  final skillQueries = <Map<String, String>>[];

  late HttpServer server;
  late Uri base;

  setUp(() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    base = Uri.parse('http://127.0.0.1:${server.port}/');
    server.listen((req) async {
      final resp = req.response;
      resp.headers.contentType = ContentType.json;
      final auth = req.headers.value(HttpHeaders.authorizationHeader);
      final expected =
          'Basic ${base64Encode(utf8.encode('opencode:$password'))}';
      if (auth != expected) {
        resp.statusCode = HttpStatus.unauthorized;
        await resp.close();
        return;
      }
      final path = req.uri.path;
      if (path == '/api/session' && req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        final decoded = jsonDecode(body) as Map<String, Object?>;
        createBodies.add(decoded);
        final location = decoded['location'] as Map<String, Object?>?;
        final directory = location?['directory'] as String?;
        // Echo the created session, bound to the project of the directory.
        final projectId = directory == '/proj/two'
            ? 'p2'
            : directory == '/proj/one'
            ? 'p1'
            : 'p1';
        // The real service wraps the created session in a `data` envelope
        // (like the list endpoint); echo that shape to pin the unwrap.
        resp.write(
          jsonEncode({
            'data': {
              'id': 'ses_new',
              'title': 'new',
              'projectID': projectId,
              'time': {'created': 400},
              'location': {'directory': directory ?? ''},
            },
          }),
        );
      } else if (path == '/api/session') {
        final cursor = req.uri.queryParameters['cursor'];
        final offset = cursor == null ? 0 : int.parse(cursor);
        final nextOffset = offset + pageSize;
        resp.write(
          jsonEncode({
            'data': allSessions.skip(offset).take(pageSize).toList(),
            'cursor': {
              'next': nextOffset < allSessions.length ? '$nextOffset' : null,
              'previous': null,
            },
          }),
        );
      } else if (path == '/api/project') {
        resp.write(jsonEncode(projects));
      } else if (path == '/api/session/active') {
        resp.write(jsonEncode({'data': active}));
      } else if (path == '/api/session/ses_1/message' && req.method == 'GET') {
        final cursor = req.uri.queryParameters['cursor'];
        final limit = int.parse(req.uri.queryParameters['limit'] ?? '50');
        // The real service serves the history newest-first by cursor, the
        // cursor skipping `offset` of the newest items (opaque here: an
        // integer, like the session list fake).
        final offset = cursor == null ? 0 : int.parse(cursor);
        messageOffsets.add(offset);
        final newestFirst = historyMessages.reversed.toList();
        final page = newestFirst.skip(offset).take(limit).toList();
        resp.write(
          jsonEncode({
            'data': page,
            'cursor': {
              'next': offset + limit < historyMessages.length
                  ? '${offset + limit}'
                  : null,
              'previous': null,
            },
          }),
        );
      } else if (path == '/api/session/ses_155/message' &&
          req.method == 'GET') {
        // Issue #155's captured service rows, served verbatim (the client's
        // parser is the unit under test): the fixture body carries its own
        // data/cursor and the client re-paginates from it.
        replayMessagesReads++;
        final decoded = jsonDecode(replayMessages as String);
        final data = (decoded is Map<String, Object?>)
            ? (decoded['data'] as List)
            : <Object?>[];
        resp.write(
          jsonEncode({
            'data': data,
            'cursor': {'next': null, 'previous': null},
          }),
        );
      } else if (path == '/api/session/ses_1/permission' &&
          req.method == 'GET') {
        resp.write(jsonEncode({'data': pendingPerms}));
      } else if (path == '/api/session/ses_1/prompt' && req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        final decoded = jsonDecode(body) as Map<String, Object?>;
        promptBodies.add(decoded);
        // The service rejects an unreadable file attachment with a 400
        // naming the offending field (the TUI's @-mention failure mode).
        final files = decoded['files'];
        final unreadable =
            files is List &&
            files.any(
              (item) =>
                  item is Map<String, Object?> &&
                  ((item['uri'] as String?) ?? '').endsWith('/missing.txt'),
            );
        if (unreadable) {
          resp.statusCode = HttpStatus.badRequest;
          resp.write(jsonEncode({'error': 'files: no such file'}));
        } else {
          resp.write(jsonEncode({'data': {}}));
        }
      } else if (path.startsWith('/api/session/ses_1/permission/') &&
          path.endsWith('/reply') &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        replyBodies.add(jsonDecode(body) as Map<String, Object?>);
        repliedRequestIDs.add(
          path.substring(
            '/api/session/ses_1/permission/'.length,
            path.length - '/reply'.length,
          ),
        );
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_1/form' && req.method == 'GET') {
        resp.write(jsonEncode({'data': pendingForms}));
      } else if (path.startsWith('/api/session/ses_1/form/') &&
          path.endsWith('/reply') &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        formReplyBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path.startsWith('/api/session/ses_1/form/') &&
          req.method == 'DELETE') {
        dismissedFormPaths.add(path);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_1' && req.method == 'GET') {
        detailReads.add(path);
        resp.write(jsonEncode({'data': detailInfo}));
      } else if (path == '/api/session/ses_2' && req.method == 'GET') {
        resp.write(jsonEncode({'data': detailInfo2}));
      } else if (path == '/api/model') {
        resp.write(jsonEncode({'data': modelRegistry}));
      } else if (path.startsWith('/api/session/') && req.method == 'DELETE') {
        deletedPaths.add(path);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/command') {
        commandQueries.add(Map<String, String>.of(req.uri.queryParameters));
        resp.write(jsonEncode({'data': projectCommands}));
      } else if (path == '/api/session/ses_1/command' && req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        commandBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.write(jsonEncode({'data': {}}));
      } else if (path == '/api/session/ses_1/model' && req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        setModelBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/agent') {
        resp.write(jsonEncode({'data': agentRegistry}));
      } else if (path == '/api/session/ses_1/agent' && req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        setAgentBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/skill') {
        skillQueries.add(Map<String, String>.of(req.uri.queryParameters));
        resp.write(jsonEncode({'data': skillRegistry}));
      } else if (path == '/api/experimental/session/ses_1/skill' &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        skillActivations.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_1/compact' && req.method == 'POST') {
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_1/interrupt' &&
          req.method == 'POST' &&
          interruptRouteAvailable) {
        interruptedPaths.add(path);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_1/revert/stage' &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        revertStages.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_1/fork' && req.method == 'POST') {
        resp.write(
          jsonEncode({
            'data': {'id': 'ses_forked'},
          }),
        );
      } else if (path == '/api/session/ses_1' && req.method == 'PATCH') {
        final body = await utf8.decodeStream(req);
        final decoded = jsonDecode(body) as Map<String, Object?>;
        // The service's single PATCH verb carries either `title` (rename) or
        // `archived` (issue #234); the fake records each by its own field.
        if (decoded.containsKey('archived')) {
          archivedBodies.add(decoded);
        } else {
          renameBodies.add(decoded);
        }
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_orb_archived' &&
          req.method == 'PATCH') {
        final body = await utf8.decodeStream(req);
        archivedBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/session/ses_unknown' && req.method == 'PATCH') {
        resp.statusCode = HttpStatus.notFound;
      } else if (path == '/api/session/ses_1/move' && req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        moveBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/experimental/session/ses_1/export') {
        resp.write(
          jsonEncode({
            'data': {'sessionID': 'ses_1', 'messages': []},
          }),
        );
      } else if (path == '/api/session/ses_1/generate' &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        generateBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.write(
          jsonEncode({
            'data': {'text': 'a side answer'},
          }),
        );
      } else if (path == '/api/session/ses_1/diff') {
        resp.write(
          jsonEncode({
            'data': {'diffs': true},
          }),
        );
      } else if (path == '/api/experimental/session/stats') {
        statsQueries.add(req.uri.queryParameters['sessionID']);
        resp.write(
          jsonEncode({
            'data': {'stats': true},
          }),
        );
      } else if (path == '/api/worktree') {
        worktreeQueries.add(req.uri.queryParameters['projectID']);
        resp.write(
          jsonEncode({
            'data': {'worktrees': true},
          }),
        );
      } else if (path == '/api/fs/find' && req.method == 'GET') {
        // The `@` menu's file search (issue #58): the deepObject `location`
        // param arrives as the bracketed key the client percent-encodes.
        fsFindQueries.add(Map<String, String>.of(req.uri.queryParameters));
        resp.write(
          jsonEncode({
            'location': {'directory': '/one'},
            'data': [
              {'path': 'src/main.dart', 'type': 'file'},
              {'path': 'pubspec.yaml', 'type': 'file'},
            ],
          }),
        );
      } else if (path == '/api/experimental/usage/limits') {
        resp.write(
          jsonEncode({
            'data': {'limits': true},
          }),
        );
      } else if (path == '/api/mcp') {
        resp.write(
          jsonEncode({
            'data': [
              {
                'id': 'mcp1',
                'state': {'status': 'connected'},
              },
            ],
          }),
        );
      } else if (path == '/api/integration') {
        resp.write(
          jsonEncode({
            'data': [
              {
                'id': 'gitlab',
                'name': 'GitLab',
                'methods': [
                  {'type': 'oauth', 'id': 'oauth1', 'label': 'OAuth'},
                ],
              },
            ],
          }),
        );
      } else if (path == '/api/integration/gitlab/connect/oauth' &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        connectBodies.add(jsonDecode(body) as Map<String, Object?>);
        resp.write(
          jsonEncode({
            'data': {'url': 'http://auth'},
          }),
        );
      } else if (path == '/api/info') {
        // A bare info payload (no `data` envelope): the pass-through path.
        resp.write(jsonEncode({'version': '2.1.4'}));
      } else if (path == '/api/pair' && req.method == 'POST') {
        resp.write(
          jsonEncode({
            'data': {'code': 'abc', 'expires_in': 300},
          }),
        );
      } else if (path == '/api/location/reload' && req.method == 'POST') {
        resp.statusCode = HttpStatus.noContent;
      } else if (path == '/api/plugin') {
        resp.write(
          jsonEncode({
            'data': [
              {
                'id': 'plug1',
                'source': {'type': 'local'},
              },
            ],
          }),
        );
      } else if (path == '/api/session/ses_3' && req.method == 'GET') {
        resp.write(jsonEncode({'data': detailInfo3}));
      } else if (path == '/api/session/ses_3/message' && req.method == 'GET') {
        resp.write(jsonEncode({'data': []}));
      } else {
        resp.statusCode = HttpStatus.notFound;
      }
      await resp.close();
    });
  });

  tearDown(() async {
    replayMessages = null;
    replayMessagesReads = 0;
    await server.close(force: true);
  });

  group('OpencodeHttpService', () {
    test(
      'listSessions paginates through every page, service order kept',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final list = await service.listSessions();
        expect(list.map((s) => s.id).toList(), ['ses_3', 'ses_2', 'ses_1']);
        expect(list.first.id, 'ses_3');
        expect(list.first.title, 'c');
        expect(list.first.projectId, 'p2');
        expect(list.first.created, 300);
        expect(list.first.location, '/c');
        // The archived fact rides the row (issue #234): ses_3 carries
        // `time.archived` in the fake's raw list; the other two do not.
        expect(list.map((s) => s.archived).toList(), [true, false, false]);
      },
    );

    test('listSessions derives archived from time.archived '
        '(issue #234: set -> true, absent or null -> false)', () async {
      // Replay the research's raw list items (unreshaped service JSON)
      // through the real parser, one item per shape:
      //  - `time.archived` set (a number) -> archived (v2.1.4 shape);
      //  - `time.archived: null` -> not archived (the v2.2.7 shape, the
      //    service's explicit null after an unarchive);
      //  - `time` without an `archived` key -> not archived (the common
      //    shape);
      //  - no `time` at all -> not archived (tolerance).
      final rawSessions = [
        {
          'id': 'ses_arch_set',
          'title': 'archived',
          'projectID': 'p1',
          'time': {'created': 100, 'archived': 1794581973085},
          'location': {'directory': '/a'},
        },
        {
          'id': 'ses_arch_null',
          'title': 'null',
          'projectID': 'p1',
          'time': {'created': 200, 'archived': null},
          'location': {'directory': '/b'},
        },
        {
          'id': 'ses_arch_absent',
          'title': 'absent',
          'projectID': 'p1',
          'time': {'created': 300},
          'location': {'directory': '/c'},
        },
        {'id': 'ses_arch_notime', 'title': 'no time', 'projectID': 'p1'},
      ];
      final pageServer = await HttpServer.bind('127.0.0.1', 0);
      pageServer.listen((req) async {
        final resp = req.response;
        resp.headers.contentType = ContentType.json;
        if (req.uri.path == '/api/session') {
          resp.write(
            jsonEncode({
              'data': rawSessions,
              'cursor': {'next': null},
            }),
          );
        } else {
          resp.statusCode = HttpStatus.notFound;
        }
        await resp.close();
      });
      try {
        final service = OpencodeHttpService(
          baseUrl: Uri.parse('http://127.0.0.1:${pageServer.port}/'),
          password: password,
        );
        final list = await service.listSessions();
        expect(list.map((s) => (s.id, s.archived)).toList(), [
          ('ses_arch_set', true),
          ('ses_arch_null', false),
          ('ses_arch_absent', false),
          ('ses_arch_notime', false),
        ]);
      } finally {
        await pageServer.close(force: true);
      }
    });

    test('projectNames derives names from canonical when absent', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      expect(await service.projectNames(), {'p1': 'one', 'p2': 'Two'});
    });

    test('projects returns id, display name, and canonical', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      final list = await service.projects();
      expect(list.map((p) => p.id).toList(), ['p1', 'p2']);
      expect(list.map((p) => p.name).toList(), ['one', 'Two']);
      expect(list.map((p) => p.canonical).toList(), ['/proj/one', '/proj/two']);
    });

    test(
      'createSession posts the project canonical as the session location',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final session = await service.createSession('p2');
        expect(session.id, 'ses_new');
        expect(session.title, 'new');
        expect(session.projectId, 'p2');
        expect(session.created, 400);
        expect(session.location, '/proj/two');
      },
    );

    test('createSession of an unknown project is a 404', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await expectLater(
        service.createSession('p_missing'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test(
      'createSessionInDirectory posts the directory as-is as the location',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final session = await service.createSessionInDirectory('/proj/two');
        expect(session.id, 'ses_new');
        expect(session.title, 'new');
        expect(session.projectId, 'p2');
        expect(session.created, 400);
        expect(session.location, '/proj/two');
      },
    );

    test(
      'createSessionInDirectory posts the pinned model ref as model',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        // The records list is shared with the create tests above.
        createBodies.clear();
        await service.createSessionInDirectory(
          '/proj/two',
          model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
        );
        // `ModelRef.toJson()` with no variant: the pinned ref travels in the
        // create body, not a follow-up `POST …/model`.
        expect(createBodies, [
          {
            'location': {'directory': '/proj/two'},
            'model': {'id': 'glm-4.7', 'providerID': 'zhipu'},
          },
        ]);
      },
    );

    test(
      'createSessionInDirectory posts no model key without a model',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        createBodies.clear();
        await service.createSessionInDirectory('/proj/two');
        // No `model` key at all: an inherited default is the absence, not an
        // empty ref.
        expect(createBodies, [
          {
            'location': {'directory': '/proj/two'},
          },
        ]);
      },
    );

    test('createSessionInDirectory posts the permissions array in the create '
        'body', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      createBodies.clear();
      const denials = [
        {'action': 'shell', 'resource': 'git push --force *', 'effect': 'deny'},
        {'action': 'shell', 'resource': 'gh pr merge *', 'effect': 'deny'},
      ];
      await service.createSessionInDirectory(
        '/proj/two',
        model: const ModelRef(id: 'glm-4.7', providerId: 'zhipu'),
        permissions: denials,
      );
      // The per-session permission rules (spec #420) ride the create body
      // alongside the model — the enforcement point.
      expect(createBodies, [
        {
          'location': {'directory': '/proj/two'},
          'model': {'id': 'glm-4.7', 'providerID': 'zhipu'},
          'permissions': [
            {
              'action': 'shell',
              'resource': 'git push --force *',
              'effect': 'deny',
            },
            {'action': 'shell', 'resource': 'gh pr merge *', 'effect': 'deny'},
          ],
        },
      ]);
    });

    test('createSessionInDirectory posts no permissions key without '
        'permissions', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      createBodies.clear();
      await service.createSessionInDirectory(
        '/proj/two',
        permissions: const [],
      );
      // An empty list is the absence: an ordinary session carries no
      // `permissions` key (and no `model` key either).
      expect(createBodies, [
        {
          'location': {'directory': '/proj/two'},
        },
      ]);
    });

    test('sessionPermissions reads the session\'s permission rules back from '
        'the detail read (the reported enforcement fact)', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      expect(await service.sessionPermissions('ses_1'), [
        {'action': 'shell', 'resource': 'git push --force *', 'effect': 'deny'},
        {'action': 'shell', 'resource': 'gh pr merge *', 'effect': 'deny'},
      ]);
    });

    test('sessionPermissions of a session with no permission field answers an '
        'empty list', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      expect(await service.sessionPermissions('ses_2'), isEmpty);
    });

    test('activeSessionIds returns the active set', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      expect(await service.activeSessionIds(), {'ses_2'});
    });

    test('deleteSession issues a DELETE and accepts 204', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await service.deleteSession('ses_1'); // no throw on 204
    });

    test(
      'getDetail flattens the service Session.Info into the contract',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final detail = await service.getDetail('ses_1');
        expect(detail.id, 'ses_1');
        expect(detail.title, 'one');
        expect(detail.location, '/one');
        expect(detail.cost, 1.5);
        expect(detail.outcome, 'succeeded');
        expect(
          detail.tokens,
          const TokenUsage(
            input: 100,
            output: 50,
            reasoning: 5,
            cacheRead: 10,
            cacheWrite: 2,
          ),
        );
        expect(
          detail.model,
          const ModelRef(id: 'mod1', providerId: 'prov1', variant: 'v1'),
        );
        expect(detail.agent, 'plan');
      },
    );

    test(
      'getDetail leaves model and agent null when the service omits them',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final detail = await service.getDetail('ses_3');
        expect(detail.model, isNull);
        expect(detail.agent, isNull);
      },
    );

    test(
      'getDetail resolves the context limit from the model registry',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final detail = await service.getDetail('ses_1');
        expect(detail.contextLimit, 123456);
      },
    );

    test('getDetail carries no context limit for a model the registry does '
        'not know', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      final detail = await service.getDetail('ses_2');
      expect(detail.id, 'ses_2');
      expect(detail.contextLimit, isNull);
    });

    test('getDetail of an unknown session is a 404', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await expectLater(
        service.getDetail('ses_missing'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    // The light identity read (issue #272): one `GET /api/session/{id}` —
    // no paginated list, no model registry — and the same 404 the detail
    // answers for an unknown id.
    test(
      'probe answers the identity from one session read (issue #272)',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final session = await service.probe('ses_1');
        expect(session.id, 'ses_1');
        expect(session.title, 'one');
        expect(session.projectId, 'p1');
        expect(session.created, 100);
        expect(session.location, '/one');
        expect(session.archived, isFalse);
      },
    );

    test(
      'probe of an unknown session is a 404, like the detail (issue #272)',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        await expectLater(
          service.probe('ses_missing'),
          throwsA(
            isA<OpencodeServiceError>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      },
    );

    test('getMessages walks the paginated history and maps the turns', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      final messages = await service.getMessages('ses_1');
      // The 200 synthetic fillers are skipped, leaving the two turns, the
      // compaction marker and the idle marker, back in chronological order
      // despite the newest-first pages.
      expect(messages, hasLength(4));
      expect(
        messages[0],
        const SessionMessage(
          id: 'm1',
          role: 'user',
          text: 'do the thing',
          created: 1,
        ),
      );
      final assistant = messages[1];
      expect(assistant.id, 'm2');
      expect(assistant.role, 'assistant');
      expect(assistant.text, 'working');
      expect(assistant.reasoning, 'hmm');
      // The turn stats' timestamps and billed tokens (issue #121).
      expect(assistant.created, 2);
      expect(assistant.streamed, 8);
      expect(assistant.completed, 9);
      expect(assistant.outputTokens, 50);
      expect(assistant.reasoningTokens, 12);
      expect(assistant.tools, hasLength(5));
      // The tool input is a map, so compare fields (deep) not by ==.
      expect(assistant.tools[0].id, 't1');
      expect(assistant.tools[0].name, 'bash');
      expect(assistant.tools[0].status, 'running');
      expect(assistant.tools[0].input, {'command': 'ls'});
      expect(assistant.tools[0].error, isNull);
      expect(assistant.tools[0].patch, isNull);
      expect(assistant.tools[1].id, 't2');
      expect(assistant.tools[1].name, 'write');
      expect(assistant.tools[1].status, 'error');
      expect(assistant.tools[1].error, 'denied');
      expect(assistant.tools[1].patch, isNull);
      // The edit's file patch (the service's metadata.files unified diff)
      // is carried for the structured view's diff render.
      expect(assistant.tools[2].id, 't3');
      expect(assistant.tools[2].name, 'edit');
      expect(assistant.tools[2].status, 'completed');
      expect(
        assistant.tools[2].patch,
        '--- a.dart\n+++ a.dart\n@@ -1 +1 @@\n-a\n+b\n',
      );
      // A write carries no service patch; the bridge synthesizes the "new
      // file" diff from the content for the same diff render.
      expect(assistant.tools[3].id, 't4');
      expect(assistant.tools[3].name, 'write');
      expect(assistant.tools[3].status, 'completed');
      expect(
        assistant.tools[3].patch,
        'Index: /w.txt\n'
        '===================================================================\n'
        '--- /dev/null\n'
        '+++ /w.txt\n'
        '@@ -0,0 +1,2 @@\n'
        '+hello\n'
        '+world\n',
      );
      // The agent's `question` tool (issue #50): the user's answers come off
      // the tool state's metadata, one list per question in form order, for
      // the structured view's question/answer render.
      expect(assistant.tools[4].id, 't5');
      expect(assistant.tools[4].name, 'question');
      expect(assistant.tools[4].status, 'completed');
      expect(assistant.tools[4].answers, [
        ['Yes'],
        ['Staging'],
      ]);
      // The context gauge: the model call's total input (100 + 5000 + 10).
      expect(assistant.contextTokens, 5110);
      // The compaction marker keeps the summary the compaction wrote.
      expect(
        messages[2],
        const SessionMessage(
          id: 'm4',
          role: 'compaction',
          text: 'the compressed context',
          created: 3,
        ),
      );
      // The idle marker maps to the turn-boundary role, no content; its
      // `outcome` (the turn verdict) is carried now (issue #155).
      expect(
        messages[3],
        const SessionMessage(id: 'm5', role: 'idle', outcome: 'succeeded'),
      );
      // The client walked the pages: a full first page, then the rest.
      expect(messageOffsets, [0, 200]);
    });

    test('getMessagesPage fetches exactly one page, chronologically', () async {
      // Issue #124's bounded read at the service seam: one request per page
      // (counted against the fake opencode server), no full walk — the
      // newest raw items are served newest-first and the page comes back
      // chronological, with the cursor to the older page.
      messageOffsets.clear();
      final service = OpencodeHttpService(baseUrl: base, password: password);
      // The 200 synthetic fillers are the newest raw items: a small newest
      // page maps to nothing the view renders, but it is still exactly one
      // request and the cursor promises the older pages.
      final newest = await service.getMessagesPage('ses_1', limit: 3);
      expect(messageOffsets, [0]);
      expect(newest.messages, isEmpty);
      expect(newest.nextCursor, '3');
      // Past the fillers sits the turn's content: one page, back in
      // chronological order despite the newest-first service, the `system`
      // item dropped, the cursor exhausted at the oldest page.
      final turn = await service.getMessagesPage(
        'ses_1',
        limit: 200,
        cursor: '200',
      );
      expect(messageOffsets, [0, 200]);
      expect(turn.messages.map((m) => m.id), ['m1', 'm2', 'm4', 'm5']);
      expect(turn.nextCursor, isNull);
    });

    test('prompt posts the text with delivery steer', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await service.prompt('ses_1', 'hello');
      expect(promptBodies, [
        {'text': 'hello', 'delivery': 'steer'},
      ]);
    });

    test(
      'prompt posts files and skills with the text and delivery steer',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        // The records list is shared with the test above.
        promptBodies.clear();
        await service.prompt(
          'ses_1',
          'read the notes',
          files: const [
            {
              'uri': 'file:///proj/one/notes.md',
              'name': 'notes.md',
              'description': 'field notes',
              'source': {'path': '/proj/one/notes.md'},
              'mention': {'start': 0, 'end': 12},
            },
          ],
          skills: const [
            {'id': 'orbs'},
          ],
        );
        expect(promptBodies, [
          {
            'text': 'read the notes',
            'delivery': 'steer',
            'files': [
              {
                'uri': 'file:///proj/one/notes.md',
                'name': 'notes.md',
                'description': 'field notes',
                'source': {'path': '/proj/one/notes.md'},
                'mention': {'start': 0, 'end': 12},
              },
            ],
            'skills': [
              {'id': 'orbs'},
            ],
          },
        ]);
      },
    );

    test('prompt maps the service 400 for an unreadable file to a 400 '
        'OpencodeServiceError', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await expectLater(
        service.prompt(
          'ses_1',
          'read it',
          files: const [
            {'uri': 'file:///proj/one/missing.txt', 'name': 'missing.txt'},
          ],
        ),
        throwsA(
          isA<OpencodeServiceError>()
              .having((e) => e.statusCode, 'statusCode', 400)
              .having((e) => e.message, 'message', contains('files')),
        ),
      );
    });

    test('pendingPermissions maps the service requests', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      final perms = await service.pendingPermissions('ses_1');
      expect(perms, [
        const PermissionRequest(
          id: 'per_1',
          action: 'shell',
          resources: ['ls'],
        ),
      ]);
    });

    test('replyPermission posts the decision and accepts 204', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await service.replyPermission('ses_1', 'per_1', PermissionReply.always);
      expect(replyBodies, [
        {'decision': 'always'},
      ]);
      expect(repliedRequestIDs, ['per_1']);
    });

    test(
      'pendingQuestions maps the question forms without the q-keys',
      () async {
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final forms = await service.pendingQuestions('ses_1');
        expect(forms, [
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
        ]);
      },
    );

    test('answerQuestion rebuilds the q0/q1 answer record', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await service.answerQuestion('ses_1', 'form_q', [
        ['Yes'],
        ['A', 'B'],
      ]);
      expect(formReplyBodies, [
        {
          'answer': {
            'q0': 'Yes',
            'q1': ['A', 'B'],
          },
        },
      ]);
    });

    test('answerQuestion empties unselected questions', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      // The records list is shared with the test above.
      formReplyBodies.clear();
      // No selection for either question: the string field answers with the
      // empty option value, the multiselect with the empty list.
      await service.answerQuestion('ses_1', 'form_q', [[], []]);
      expect(formReplyBodies, [
        {
          'answer': {'q0': '', 'q1': <String>[]},
        },
      ]);
      // A missing entry is treated as an empty selection too.
      await service.answerQuestion('ses_1', 'form_q', [
        ['No'],
      ]);
      expect(formReplyBodies.last, {
        'answer': {'q0': 'No', 'q1': <String>[]},
      });
    });

    test('answerQuestion throws 404 for an unknown form', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await expectLater(
        service.answerQuestion('ses_1', 'form_missing', [
          ['Yes'],
        ]),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('dismissQuestion deletes the form', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await service.dismissQuestion('ses_1', 'form_q');
      expect(dismissedFormPaths, ['/api/session/ses_1/form/form_q']);
    });

    test('a bad password surfaces a 401 OpencodeServiceError', () async {
      final bad = OpencodeHttpService(baseUrl: base, password: 'wrong');
      await expectLater(
        bad.activeSessionIds(),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            401,
          ),
        ),
      );
    });

    test('an unreachable service surfaces a 0-status error', () async {
      // A port nothing listens on.
      final dead = OpencodeHttpService(
        baseUrl: Uri.parse('http://127.0.0.1:1/'),
        password: password,
      );
      await expectLater(
        dead.activeSessionIds(),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            0,
          ),
        ),
      );
    });

    test('fromHost reads url + password from the descriptor', () async {
      final dir = await Directory.systemTemp.createTemp('opencode-service');
      final file = File('${dir.path}/service.json');
      await file.writeAsString(
        jsonEncode({
          'url': base.toString(),
          'password': password,
          'pid': 1,
          'id': 'x',
        }),
      );
      try {
        final fromHost = await OpencodeHttpService.fromHost(
          statePath: file.path,
        );
        expect((await fromHost.listSessions()).length, allSessions.length);
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('fromHost connects a 0.0.0.0 descriptor through the loopback form '
        '(issue #591)', () async {
      // The url the opencode CLI (v2.5.1) records: the LISTEN address.
      // Connecting to 0.0.0.0 is invalid on Windows (errno 10057), so the
      // client must aim at 127.0.0.1 — the loopback form of the wildcard.
      final dir = await Directory.systemTemp.createTemp('opencode-service');
      final file = File('${dir.path}/service.json');
      await file.writeAsString(
        jsonEncode({
          'url': 'http://0.0.0.0:${server.port}',
          'password': password,
          'pid': 1,
          'id': 'x',
        }),
      );
      try {
        final fromHost = await OpencodeHttpService.fromHost(
          statePath: file.path,
        );
        expect((await fromHost.listSessions()).length, allSessions.length);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('OpencodeHttpService message retry replay (issue #155)', () {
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

    SessionMessage messageById(List<SessionMessage> messages, String id) =>
        messages.firstWhere((m) => m.id == id);

    test('an in-flight 429 retry (attempt 2, captured fixture)', () async {
      replayMessages = await File(
        'test/fixtures/retry/message_429_inflight_attempt_2.json',
      ).readAsString();
      final service = OpencodeHttpService(baseUrl: base, password: password);
      final messages = await service.getMessages('ses_155');

      // The client walked exactly one page (the fixture has no next cursor).
      expect(replayMessagesReads, 1);
      // The turn chronology: the user prompt, then the assistant mid-retry.
      expect(messages.map((m) => m.id), [
        'msg_1c68f428f001S3dFNmh3LTTnuU',
        'msg_1c68f42c7001H8MgETik6BH3y4',
      ]);
      final assistant = messageById(messages, 'msg_1c68f42c7001H8MgETik6BH3y4');
      expect(assistant.role, 'assistant');
      // No content yet: a retried turn has produced nothing.
      expect(assistant.text, isNull);
      expect(assistant.tools, isEmpty);
      expect(assistant.created, 1794332639945);
      // The in-flight retry, field-for-field (the nested wire response.body
      // flattened to the contract's error.body).
      expect(
        assistant.retry,
        const MessageRetry(
          attempt: 2,
          at: 1794332643505,
          error: rateLimitError,
        ),
      );
      // Exactly one of retry / error on the message (the service never
      // carries both); no verdict on an assistant row.
      expect(assistant.error, isNull);
      expect(assistant.outcome, isNull);
    });

    test(
      'the same message row re-read at attempt 3 (in-place climb)',
      () async {
        replayMessages = await File(
          'test/fixtures/retry/message_429_inflight_attempt_3.json',
        ).readAsString();
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final messages = await service.getMessages('ses_155');

        // Q1: the retry climbs in place on the one assistant row (not one row
        // per attempt) — same id, a higher attempt.
        final assistant = messageById(
          messages,
          'msg_1c68f42c7001H8MgETik6BH3y4',
        );
        expect(
          assistant.retry,
          const MessageRetry(
            attempt: 3,
            at: 1794332647492,
            error: rateLimitError,
          ),
        );
        expect(assistant.error, isNull);
        expect(assistant.outcome, isNull);
      },
    );

    test('a retried-then-succeeded message (no retry, no error)', () async {
      replayMessages = await File(
        'test/fixtures/retry/message_429_succeeded.json',
      ).readAsString();
      final service = OpencodeHttpService(baseUrl: base, password: password);
      final messages = await service.getMessages('ses_155');

      final assistant = messageById(messages, 'msg_1c68f42c7001H8MgETik6BH3y4');
      // The retry landed: the same assistant message reads back clean, with
      // the content it streamed.
      expect(assistant.retry, isNull);
      expect(assistant.error, isNull);
      expect(assistant.text, '\n\none');
      expect(
        assistant.reasoning,
        'The user is asking me to reply with exactly "one". This is a simple instruction to output exactly that text. There\'s no need to call any tool.\n',
      );
      expect(assistant.created, 1794332647500);
      expect(assistant.streamed, 1794332650175);
      expect(assistant.completed, 1794332650176);
      expect(assistant.contextTokens, 9549);
      expect(assistant.outputTokens, 37);
      expect(assistant.reasoningTokens, 34);
      // Q2: equal to an untouched message composed with no retry/error state.
      expect(
        assistant,
        const SessionMessage(
          id: 'msg_1c68f42c7001H8MgETik6BH3y4',
          role: 'assistant',
          text: '\n\none',
          reasoning: 'The user is asking me to reply with exactly "one". This is a simple instruction to output exactly that text. There\'s no need to call any tool.\n',
          contextTokens: 9549,
          created: 1794332647500,
          streamed: 1794332650175,
          completed: 1794332650176,
          outputTokens: 37,
          reasoningTokens: 34,
        ),
      );
      // The turn's verdict carries on the idle boundary row (not the
      // assistant).
      final idle = messageById(messages, 'msg_1c68f6ac1001IhNVGv7ax9XhHS');
      expect(idle.role, 'idle');
      expect(idle.outcome, 'succeeded');
      expect(idle.error, isNull);
    });

    test(
      'an exhausted / failed turn (terminal error on the idle row)',
      () async {
        replayMessages = await File(
          'test/fixtures/retry/message_failed_model_unavailable.json',
        ).readAsString();
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final messages = await service.getMessages('ses_155');

        // Q3: the non-retryable failure writes no assistant row — the terminal
        // error lands on the idle row (outcome failed) instead.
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
      },
    );

    test(
      'the paged read surfaces the same retry / terminal / verdict',
      () async {
        // `getMessages` and `getMessagesPage` parse through the same
        // `_messageFrom`, so the paged read cannot disagree with the full walk.
        replayMessages = await File(
          'test/fixtures/retry/message_429_inflight_attempt_2.json',
        ).readAsString();
        final service = OpencodeHttpService(baseUrl: base, password: password);
        final page = await service.getMessagesPage('ses_155');

        final assistant = messageById(
          page.messages,
          'msg_1c68f42c7001H8MgETik6BH3y4',
        );
        expect(
          assistant.retry,
          const MessageRetry(
            attempt: 2,
            at: 1794332643505,
            error: rateLimitError,
          ),
        );

        replayMessages = await File(
          'test/fixtures/retry/message_failed_model_unavailable.json',
        ).readAsString();
        final failedPage = await service.getMessagesPage('ses_155');
        final idle = messageById(
          failedPage.messages,
          'msg_1c692fbae0017m3RHjuXe6ewTR',
        );
        expect(idle.outcome, 'failed');
        expect(
          idle.error,
          const StructuredError(
            type: 'provider.no-route',
            message: 'Model unavailable: amd/qwen3.8-flash-next',
          ),
        );
      },
    );
  });

  group('OpencodeHttpService `/` command menu (issue #46)', () {
    late OpencodeHttpService service;

    setUp(() {
      service = OpencodeHttpService(baseUrl: base, password: password);
    });

    test('listCommands parses the project commands (data envelope)', () async {
      expect(await service.listCommands('ses_1'), [
        const OpencodeCommand(name: 'deploy', description: 'ship it'),
        const OpencodeCommand(name: 'review', description: ''),
      ]);
    });

    test('listCommands scopes the read to the session working directory '
        '(issue #610)', () async {
      // The recorder spans tests (the file's `final` convention): take
      // only the queries this test's call adds.
      final before = commandQueries.length;
      await service.listCommands('ses_1');
      // The registry read carries the session's `location.directory` as
      // the deepObject `location[directory]` param (the `findFiles`
      // mechanism), so the service answers the open project's commands
      // instead of its default location's.
      expect(commandQueries.sublist(before), [
        {'location[directory]': '/one'},
      ]);
    });

    test(
      'listCommands of an unknown session is a 404, like every per-session op',
      () async {
        await expectLater(
          service.listCommands('ses_missing'),
          throwsA(
            isA<OpencodeServiceError>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      },
    );

    test('runCommand posts the name, text, and delivery steer', () async {
      await service.runCommand('ses_1', 'deploy', 'prod');
      expect(commandBodies, [
        {'name': 'deploy', 'text': 'prod', 'delivery': 'steer'},
      ]);
    });

    test('runCommand of an unknown session is a 404', () async {
      await expectLater(
        service.runCommand('ses_missing', 'deploy', 'prod'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test(
      'listModels parses the registry (modelID, providerID, name, variants)',
      () async {
        expect(await service.listModels(), [
          const ModelOption(
            id: 'mod1',
            providerId: 'prov1',
            name: 'Model One',
            variants: ['v1', 'v2'],
          ),
        ]);
      },
    );

    test('currentModel parses the session model ref', () async {
      expect(
        await service.currentModel('ses_1'),
        const ModelRef(id: 'mod1', providerId: 'prov1', variant: 'v1'),
      );
    });

    test('currentModel is null for a session without a model', () async {
      expect(await service.currentModel('ses_3'), isNull);
    });

    test('currentModel of an unknown session is a 404', () async {
      await expectLater(
        service.currentModel('ses_missing'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('setModel posts the model ref (variant optional)', () async {
      await service.setModel(
        'ses_1',
        const ModelRef(id: 'mod1', providerId: 'prov1', variant: 'v1'),
      );
      await service.setModel(
        'ses_1',
        const ModelRef(id: 'mod1', providerId: 'prov1'),
      );
      expect(setModelBodies, [
        {
          'model': {'id': 'mod1', 'providerID': 'prov1', 'variant': 'v1'},
        },
        {
          'model': {'id': 'mod1', 'providerID': 'prov1'},
        },
      ]);
    });

    test('setModel of an unknown session is a 404', () async {
      await expectLater(
        service.setModel(
          'ses_missing',
          const ModelRef(id: 'mod1', providerId: 'prov1'),
        ),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test(
      'listAgents parses the agent registry (name falls back to id)',
      () async {
        expect(await service.listAgents(), [
          const AgentOption(
            id: 'build',
            name: 'Build',
            description: 'the builder',
          ),
          const AgentOption(id: 'plan', name: 'plan', description: ''),
        ]);
      },
    );

    test('setAgent posts the agent id', () async {
      await service.setAgent('ses_1', 'build');
      expect(setAgentBodies, [
        {'agent': 'build'},
      ]);
    });

    test('listSkills parses the skill registry', () async {
      expect(await service.listSkills('ses_1'), [
        const SkillOption(id: 'orbs', name: 'Orbs', description: 'manage orbs'),
      ]);
    });

    test('listSkills scopes the read to the session working directory '
        '(issue #610)', () async {
      final before = skillQueries.length;
      await service.listSkills('ses_2');
      // Same deepObject mechanism as `listCommands` (issue #610): the
      // `@` menu lists the open project's skills.
      expect(skillQueries.sublist(before), [
        {'location[directory]': '/two'},
      ]);
    });

    test(
      'activateSkill posts the skill id to the experimental endpoint',
      () async {
        await service.activateSkill('ses_1', 'orbs');
        expect(skillActivations, [
          {'id': 'orbs'},
        ]);
      },
    );

    test('compact posts the compact request and accepts 204', () async {
      await service.compact('ses_1'); // no throw on 204
    });

    test('cancelTurn posts the interrupt and accepts 204', () async {
      await service.cancelTurn('ses_1'); // no throw on 204
      expect(interruptedPaths, ['/api/session/ses_1/interrupt']);
    });

    test('cancelTurn of an unknown session is a 404', () async {
      await expectLater(
        service.cancelTurn('ses_missing'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('undo without a user message stages nothing', () async {
      await service.undo('ses_3');
      expect(revertStages, isEmpty);
    });

    test('undo stages a revert at the last user message', () async {
      await service.undo('ses_1');
      expect(revertStages, [
        {'messageID': 'm1'},
      ]);
    });

    test('redo discards the staged revert with a DELETE', () async {
      await service.redo('ses_1');
      expect(deletedPaths.last, '/api/session/ses_1/revert');
    });

    test('fork returns the forked session id', () async {
      expect(await service.fork('ses_1'), 'ses_forked');
    });

    test('rename patches the session title', () async {
      await service.rename('ses_1', 'the new title');
      expect(renameBodies, [
        {'title': 'the new title'},
      ]);
    });

    test(
      'archive PATCHes the session with the single-verb body (issue #234)',
      () async {
        archivedBodies.clear();
        await service.archive('ses_1', true);
        expect(archivedBodies, [
          {'archived': true},
        ]);
      },
    );

    test(
      'unarchive PATCHes the session with `archived: false` (issue #234)',
      () async {
        archivedBodies.clear();
        await service.archive('ses_orb_archived', false);
        expect(archivedBodies, [
          {'archived': false},
        ]);
      },
    );

    test('archive on an unknown session propagates the service 404', () async {
      await expectLater(
        service.archive('ses_unknown', true),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            HttpStatus.notFound,
          ),
        ),
      );
    });

    test('move posts the new directory', () async {
      await service.move('ses_1', '/new/dir');
      expect(moveBodies, [
        {'directory': '/new/dir'},
      ]);
    });

    test(
      'read(exportTranscript) returns the unwrapped transcript payload',
      () async {
        expect(
          jsonDecode(
            await service.read(
              OpencodeRead.exportTranscript,
              sessionId: 'ses_1',
            ),
          ),
          {'sessionID': 'ses_1', 'messages': []},
        );
      },
    );

    test('generate posts the prompt and returns the side answer', () async {
      expect(
        await service.generate('ses_1', 'a side question'),
        'a side answer',
      );
      expect(generateBodies, [
        {'prompt': 'a side question'},
      ]);
    });

    test('read(diff) returns the unwrapped diffs payload', () async {
      expect(
        jsonDecode(
          await service.read(OpencodeRead.fileDiffs, sessionId: 'ses_1'),
        ),
        {'diffs': true},
      );
    });

    test(
      'read(stats) sends the sessionID query and returns the payload',
      () async {
        expect(
          jsonDecode(
            await service.read(
              OpencodeRead.usageStatistics,
              sessionId: 'ses_1',
            ),
          ),
          {'stats': true},
        );
        expect(statsQueries, ['ses_1']);
      },
    );

    test('read(worktrees) resolves the project from the session', () async {
      expect(
        jsonDecode(
          await service.read(OpencodeRead.projectWorktrees, sessionId: 'ses_1'),
        ),
        {'worktrees': true},
      );
      // A session without a project id short-circuits to an empty list
      // without hitting the worktree endpoint.
      expect(
        await service.read(OpencodeRead.projectWorktrees, sessionId: 'ses_3'),
        '[]',
      );
      expect(worktreeQueries, ['p1']);
    });

    test(
      'findFiles resolves the session working dir and lists files',
      () async {
        final paths = await service.findFiles('ses_1', 'main');
        expect(paths, ['src/main.dart', 'pubspec.yaml']);
        // The service resolves the working directory from the session, so the
        // request carries it as the deepObject `location[directory]` param
        // and restricts the search to files.
        expect(fsFindQueries, [
          {'query': 'main', 'type': 'file', 'location[directory]': '/one'},
        ]);
      },
    );

    test('findFiles of an unknown session is a 404', () async {
      await expectLater(
        service.findFiles('ses_missing', 'main'),
        throwsA(
          isA<OpencodeServiceError>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('read(usageLimits) returns the unwrapped limits payload', () async {
      expect(jsonDecode(await service.read(OpencodeRead.usageLimits)), {
        'limits': true,
      });
    });

    test('read(mcps) returns the unwrapped MCP payload', () async {
      expect(jsonDecode(await service.read(OpencodeRead.mcpServers)), [
        {
          'id': 'mcp1',
          'state': {'status': 'connected'},
        },
      ]);
    });

    test(
      'read(integrations) returns the unwrapped integrations payload',
      () async {
        expect(jsonDecode(await service.read(OpencodeRead.integrations)), [
          {
            'id': 'gitlab',
            'name': 'GitLab',
            'methods': [
              {'type': 'oauth', 'id': 'oauth1', 'label': 'OAuth'},
            ],
          },
        ]);
      },
    );

    test(
      'connectIntegration posts the methodID and returns the flow payload',
      () async {
        expect(
          await service.connectIntegration('gitlab', 'oauth1'),
          '{"url":"http://auth"}',
        );
        expect(connectBodies, [
          {'methodID': 'oauth1'},
        ]);
      },
    );

    test('read(serviceInfo) returns the bare info payload', () async {
      expect(jsonDecode(await service.read(OpencodeRead.serviceInfo)), {
        'version': '2.1.4',
      });
    });

    test('read(pairing) returns the pairing payload', () async {
      expect(jsonDecode(await service.read(OpencodeRead.pairing)), {
        'code': 'abc',
        'expires_in': 300,
      });
    });

    test('reload posts the location reload and accepts 204', () async {
      await service.reload();
    });

    test('read(plugins) returns the unwrapped plugins payload', () async {
      expect(jsonDecode(await service.read(OpencodeRead.plugins)), [
        {
          'id': 'plug1',
          'source': {'type': 'local'},
        },
      ]);
    });
  });

  group('OpencodeHttpService cancel (issue #160)', () {
    setUp(() {
      interruptedPaths.clear();
      detailReads.clear();
      interruptRouteAvailable = true;
    });

    test('an unsupported service (404 on /interrupt) refuses with '
        'CancelUnsupportedError, not a 404', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      // The service has no interrupt route: it 404s the POST the way an
      // old binary answers an unknown route (not the way a real route
      // answers an unknown session).
      interruptRouteAvailable = false;
      await expectLater(
        service.cancelTurn('ses_1'),
        throwsA(isA<CancelUnsupportedError>()),
      );
      // The 404 was disambiguated by reading the session (which exists), so
      // the missing route is the reportable fact.
      expect(detailReads, ['/api/session/ses_1']);
    });

    test('a supported service (204) cancels and a repeated cancel adds no '
        'second probe request', () async {
      final service = OpencodeHttpService(baseUrl: base, password: password);
      await service.cancelTurn('ses_1'); // the first cancel proves the route
      await service.cancelTurn('ses_1'); // the remembered yes: no detail read
      expect(interruptedPaths, [
        '/api/session/ses_1/interrupt',
        '/api/session/ses_1/interrupt',
      ]);
      // Neither cancel fell into the disambiguation: no detail reads.
      expect(detailReads, isEmpty);
    });

    runCancelContract(
      'probe & remember (shared contract)',
      reset: () {
        interruptedPaths.clear();
        detailReads.clear();
        interruptRouteAvailable = true;
      },
      setInterruptRoute: (available) {
        interruptRouteAvailable = available;
      },
      service: () => OpencodeHttpService(baseUrl: base, password: password),
    );
  });

  group('OpencodeHttpService read (ticket #716)', () {
    // The shared JSON-passthrough contract (ticket #716) run over a fake
    // service that echoes the asked read and the session id it was called
    // with: the contract pins the interface member's totality and the
    // session-id plumbing — the same claims the HTTP implementation's
    // per-endpoint tests above prove against the real fake service.
    late _ReadEchoService fake;

    setUp(() {
      fake = _ReadEchoService();
    });

    runReadContract(
      'the interface member (shared contract)',
      reset: () {},
      service: () => fake,
    );

    test(
      'the HTTP implementation answers every member through its switch',
      () async {
        // The transport-side totality: every member of the family reaches a
        // served endpoint (the fake service's routes above), and the answers
        // are the unwrapped payloads — a member missing from the switch would
        // throw here (an unhandled enum value or a fake-route 404).
        final service = OpencodeHttpService(baseUrl: base, password: password);
        expect(
          jsonDecode(
            await service.read(
              OpencodeRead.exportTranscript,
              sessionId: 'ses_1',
            ),
          ),
          {'sessionID': 'ses_1', 'messages': []},
        );
        expect(
          jsonDecode(
            await service.read(OpencodeRead.fileDiffs, sessionId: 'ses_1'),
          ),
          {'diffs': true},
        );
        expect(
          jsonDecode(
            await service.read(
              OpencodeRead.usageStatistics,
              sessionId: 'ses_1',
            ),
          ),
          {'stats': true},
        );
        expect(
          jsonDecode(
            await service.read(
              OpencodeRead.projectWorktrees,
              sessionId: 'ses_1',
            ),
          ),
          {'worktrees': true},
        );
        expect(jsonDecode(await service.read(OpencodeRead.usageLimits)), {
          'limits': true,
        });
        expect(jsonDecode(await service.read(OpencodeRead.mcpServers)), [
          {
            'id': 'mcp1',
            'state': {'status': 'connected'},
          },
        ]);
        expect(jsonDecode(await service.read(OpencodeRead.integrations)), [
          {
            'id': 'gitlab',
            'name': 'GitLab',
            'methods': [
              {'type': 'oauth', 'id': 'oauth1', 'label': 'OAuth'},
            ],
          },
        ]);
        expect(jsonDecode(await service.read(OpencodeRead.serviceInfo)), {
          'version': '2.1.4',
        });
        expect(jsonDecode(await service.read(OpencodeRead.pairing)), {
          'code': 'abc',
          'expires_in': 300,
        });
        expect(jsonDecode(await service.read(OpencodeRead.plugins)), [
          {
            'id': 'plug1',
            'source': {'type': 'local'},
          },
        ]);
      },
    );
  });
}

/// A minimal [OpencodeService] whose [read] echoes the asked read's name and
/// the session id it was called with — the shared read contract's answerer:
/// the contract's session-id assertion reads the id back out of the answer.
class _ReadEchoService implements OpencodeService {
  @override
  Future<String> read(OpencodeRead read, {String? sessionId}) async =>
      '{"read":"${read.name}","sessionID":${sessionId == null ? 'null' : '"$sessionId"'}}';

  // The rest of the interface is unused by the contract; the fake serves no
  // other operation.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
