// Reproducible benchmark for issue #443: loopback HTTP vs in-process bridge seam.
//
// Run from the package root:
//
//     dart run bench/loopback_seam_bench.dart
//
// It imports the app's REAL model and SSE seam (session.dart, message.dart,
// event_frame.dart, sse.dart) so the JSON payloads and decode costs are the
// production ones. It measures, at the app's real traffic profile, the pieces
// an in-process seam (app domain services call the bridge's Dart API directly,
// no HTTP) would remove from the server-mode loopback path:
//
//   (A) the JSON (de)serialization cost (bridge jsonEncode, app jsonDecode);
//   (B) the HTTP loopback transport cost, both with the app's ACTUAL client
//       pattern (the one shared kept-open HttpClient per base URL —
//       core/net/client_pool.dart, approved behavior change #1, #453) and
//       with a fresh client per request (the pre-#453 pattern, kept as the
//       reference), so the connect/close cost stays visible against the
//       loopback RTT;
//   (C) the per-event cost of the long-lived SSE stream (the bridge writes
//       `data: <raw>\n\n`, the app re-parses + jsonDecodes each frame);
//   (D) the in-process baseline: the same work with neither serialization nor
//       transport — what a seam leaves behind.
//
// Everything runs in one Dart process, exactly as server mode runs the app +
// bridge. The absolute numbers depend on the host CPU (report yours with the
// run); the *ratios* are the point.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:opencodebridge/sessions/model/event_frame.dart';
import 'package:opencodebridge/sessions/model/message.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/core/net/sse.dart';

// ---------------------------------------------------------------------------
// Build the app's real payloads.
// ---------------------------------------------------------------------------

String repeat(String s, int k) {
  final b = StringBuffer();
  for (var i = 0; i < k; i++) {
    b.write(s);
  }
  return b.toString();
}

List<Session> buildSessions(int n) {
  final rnd = Random(42);
  return List.generate(
    n,
    (i) => Session(
      id: 'ses_${i}_${rnd.nextInt(1 << 30).toRadixString(16)}',
      title:
          'Fix the ${['auth', 'build', 'tests', 'perf', 'CI'][i % 5]} '
          'issue $i',
      project: SessionProject(
        id: 'prj_${i % 3}',
        name: ['payments', 'api', 'web'][i % 3],
      ),
      created: DateTime.now().millisecondsSinceEpoch - i * 3600000,
      location:
          '/home/user/projects/${['payments', 'api', 'web'][i % 3]}'
          '/checkout',
      active: i < 2,
      orb: i % 4 == 0 ? 'orb-${i % 4}' : null,
      waiting: i % 5 == 0,
      pinned: i % 7 == 0,
      archived: false,
    ),
  );
}

List<SessionMessage> buildMessages(int n, {int toolsPer = 2}) {
  final rnd = Random(7);
  return List.generate(n, (i) {
    final role = i.isEven ? 'user' : 'assistant';
    final tools = role == 'assistant'
        ? List.generate(
            toolsPer,
            (t) => ToolCall(
              id: 't_${i}_$t',
              name: ['edit', 'bash', 'read', 'glob'][t % 4],
              status: 'completed',
              input: {
                'path': 'src/lib/mod_$i.dart',
                'content': List.generate(
                  20,
                  (l) => '  int x_$i = $l;',
                ).join('\n'),
              },
              patch:
                  '@@ -0,0 +1,20 @@\n'
                  '+++ b/src/lib/mod_$i.dart\n'
                  '+// module $i\n'
                  '+class Mod$i {\n'
                  ' }',
            ),
          )
        : const <ToolCall>[];
    return SessionMessage(
      id: 'msg_${i}_${rnd.nextInt(1 << 30).toRadixString(16)}',
      role: role,
      text: 'Message body $i. ${repeat('lorem ipsum ', 3 + (i % 5))}tail $i',
      reasoning: role == 'assistant' ? 'thinking about step $i…' : null,
      contextTokens: role == 'assistant' ? 12000 + i * 37 : null,
      tools: tools,
      created: DateTime.now().millisecondsSinceEpoch - i * 60000,
      streamed: role == 'assistant' ? 1 : null,
      completed: 2,
      outputTokens: role == 'assistant' ? 400 + i : null,
      reasoningTokens: role == 'assistant' ? 120 : null,
    );
  });
}

// A realistic opencode SSE `data:` payload (verbatim as the service sends it).
String eventFrame({
  required String ses,
  required int seq,
  String type = 'session.message.updated',
  required Map<String, Object?> data,
}) => jsonEncode({
  'id': 'evt_${ses}_$seq',
  'created': DateTime.now().millisecondsSinceEpoch,
  'type': type,
  'data': data,
  'durable': {'aggregateID': ses, 'seq': seq},
});

Map<String, Object?> mediumEventData(String ses, int seq) => {
  'sessionID': ses,
  'type': 'text',
  'text': 'streamed token chunk $seq. ${repeat('word ', 12)}',
  'tokens': {'output': 12, 'reasoning': 3},
};

// The app's real decoders (sessions_repository.dart) — same logic, inlined here
// so the bench stays free of the client's HTTP/HTTP-client dependencies.
List<Session> decodeSessionList(Object? json) {
  final list = json is List ? json : const <Object?>[];
  return [for (final item in list) Session.fromJson(item)];
}

List<SessionMessage> decodeMessageList(Object? json) {
  final list = json is List ? json : const <Object?>[];
  return [for (final item in list) SessionMessage.fromJson(item)];
}

// ---------------------------------------------------------------------------
// Timing helpers.
// ---------------------------------------------------------------------------

class Result {
  Result(this.n, this.totalUs, this.minUs, this.maxUs, this.bytesIn);
  final int n;
  final double totalUs;
  final double minUs;
  final double maxUs;
  final int bytesIn; // JSON payload bytes per op (for context).

  double get meanUs => totalUs / n;
  void report(String label) {
    stdout.writeln(
      '  ${label.padRight(54)}  ${meanUs.toStringAsFixed(1).padLeft(9)} µs/op '
      '(min ${minUs.toStringAsFixed(1)}, max ${maxUs.toStringAsFixed(1)})',
    );
  }
}

Future<Result> timeIt({
  required int n,
  required int bytesIn,
  required Future<void> Function() fn,
  int warmup = 50,
}) async {
  for (var i = 0; i < warmup; i++) {
    await fn();
  }
  final total = Stopwatch()..start();
  var min = double.infinity;
  var max = 0.0;
  for (var i = 0; i < n; i++) {
    final s = Stopwatch()..start();
    await fn();
    s.stop();
    final u = s.elapsedMicroseconds.toDouble();
    if (u < min) min = u;
    if (u > max) max = u;
  }
  total.stop();
  return Result(n, total.elapsedMicroseconds.toDouble(), min, max, bytesIn);
}

// ---------------------------------------------------------------------------
// A real loopback server, mirroring the bridge's JSON route shape
// (a dart:io HttpServer on 127.0.0.1; the handler jsonEncodes the rows and the
// client jsonDecodes them — exactly _listSessions / SessionsRepository._request).
// ---------------------------------------------------------------------------

Future<HttpServer> startServer(
  List<Session> sessions,
  List<SessionMessage> messages,
) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((req) async {
    final res = req.response;
    res.headers.contentType = ContentType.json;
    final path = req.uri.path;
    try {
      if (path == '/api/sessions') {
        res.statusCode = 200;
        res.write(jsonEncode([for (final s in sessions) s.toJson()]));
      } else if (path == '/api/messages') {
        res.statusCode = 200;
        res.write(jsonEncode([for (final m in messages) m.toJson()]));
      } else if (path == '/api/health') {
        res.statusCode = 200;
        res.write(jsonEncode({'ok': true}));
      } else {
        res.statusCode = 404;
        res.write(jsonEncode({'error': 'not_found'}));
      }
    } catch (_) {
      try {
        res.statusCode = 500;
        res.write('{"error":"boom"}');
      } catch (_) {}
    }
    await res.close();
  });
  return server;
}

// The pre-#453 client pattern: a fresh HttpClient() per request, no
// keep-alive, closed in finally (sessions_repository.dart, before #453).
Future<String> freshGet(Uri uri) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    final res = await req.close();
    return await res.transform(const Utf8Decoder()).join();
  } finally {
    client.close(force: true);
  }
}

// The app's ACTUAL client pattern since #453 (approved behavior change #1):
// one shared, kept-open HttpClient per base URL (core/net/client_pool.dart),
// so the TCP connection is established once and the round trip is a plain
// loopback RTT.
Future<String> warmGet(Uri uri, HttpClient client) async {
  final req = await client.getUrl(uri);
  final res = await req.close();
  return await res.transform(const Utf8Decoder()).join();
}

void main() async {
  const sessionsN = 25; // home-list rows the user typically holds open
  const messagesN = 50; // one page of history (getMessagesPage default limit)
  final sessions = buildSessions(sessionsN);
  final messages = buildMessages(messagesN);

  // The real wire bytes for each shape.
  final sessionsJson = jsonEncode([for (final s in sessions) s.toJson()]);
  final messagesJson = jsonEncode([for (final m in messages) m.toJson()]);

  final server = await startServer(sessions, messages);
  final base = Uri.parse('http://127.0.0.1:${server.port}');

  // Warm up the JSON engine + a few sockets.
  for (var i = 0; i < 10; i++) {
    await freshGet(base.replace(path: '/api/health'));
  }

  stdout.writeln('');
  stdout.writeln(
    'Host CPU: ${Platform.localHostname} (report it with your run; the '
    'ratios are the point)',
  );
  stdout.writeln(
    'Shapes (real app models): $sessionsN sessions = '
    '${sessionsJson.length} bytes; $messagesN messages = '
    '${messagesJson.length} bytes',
  );
  stdout.writeln('');

  // (A) Serialization cost an in-process seam would remove.
  stdout.writeln('(A) JSON (de)serialization — the piece a seam removes:');
  final a1 = await timeIt(
    n: 2000,
    bytesIn: 0,
    fn: () async => jsonEncode([for (final s in sessions) s.toJson()]),
  );
  a1.report('A1  bridge encode: jsonEncode($sessionsN Session rows)');
  final a2 = await timeIt(
    n: 2000,
    bytesIn: sessionsJson.length,
    fn: () async {
      decodeSessionList(jsonDecode(sessionsJson) as List);
    },
  );
  a2.report('A2  app decode: jsonDecode + $sessionsN Session.fromJson');
  final a3 = await timeIt(
    n: 1000,
    bytesIn: 0,
    fn: () async => jsonEncode([for (final m in messages) m.toJson()]),
  );
  a3.report('A3  bridge encode: jsonEncode($messagesN messages)');
  final a4 = await timeIt(
    n: 1000,
    bytesIn: messagesJson.length,
    fn: () async {
      decodeMessageList(jsonDecode(messagesJson) as List);
    },
  );
  a4.report('A4  app decode: jsonDecode + $messagesN SessionMessage.fromJson');

  // (B) Full loopback round trip (transport + both serializations). The
  // fresh-client block runs first — it warms the host the way the pre-#453
  // bench did — so the pool's numbers are measured on a fully warm loopback.
  stdout.writeln('');
  stdout.writeln('(B) Full loopback round trip (transport + encode + decode):');
  final b3 = await timeIt(
    n: 2000,
    bytesIn: sessionsJson.length,
    fn: () async {
      final text = await freshGet(base.replace(path: '/api/sessions'));
      decodeSessionList(jsonDecode(text) as List);
    },
  );
  final b4 = await timeIt(
    n: 1000,
    bytesIn: messagesJson.length,
    fn: () async {
      final text = await freshGet(base.replace(path: '/api/messages'));
      decodeMessageList(jsonDecode(text) as List);
    },
  );
  // The app's actual pattern since #453: the one shared kept-open client.
  final pool = HttpClient();
  for (var i = 0; i < 20; i++) {
    await warmGet(base.replace(path: '/api/health'), pool);
  }
  final b1 = await timeIt(
    n: 2000,
    bytesIn: sessionsJson.length,
    fn: () async {
      final text = await warmGet(base.replace(path: '/api/sessions'), pool);
      decodeSessionList(jsonDecode(text) as List);
    },
  );
  b1.report('B1  loopback GET /api/sessions ($sessionsN rows, kept-open pool)');
  final b2 = await timeIt(
    n: 1000,
    bytesIn: messagesJson.length,
    fn: () async {
      final text = await warmGet(base.replace(path: '/api/messages'), pool);
      decodeMessageList(jsonDecode(text) as List);
    },
  );
  b2.report('B2  loopback GET /api/messages ($messagesN msgs, kept-open pool)');
  b3.report(
    'B3  loopback GET /api/sessions ($sessionsN rows, fresh client — '
    'pre-#453)',
  );
  b4.report(
    'B4  loopback GET /api/messages ($messagesN msgs, fresh client — '
    'pre-#453)',
  );

  // Approved behavior change #1 changed the transport, not the responses:
  // the pooled and the fresh patterns see byte-identical bodies.
  final pooledBody = await warmGet(base.replace(path: '/api/sessions'), pool);
  final freshBody = await freshGet(base.replace(path: '/api/sessions'));
  stdout.writeln(
    '  identical responses (kept-open pool vs fresh client): '
    '${pooledBody == freshBody}',
  );
  pool.close(force: true);

  // (D) In-process baseline: the same logic with no HTTP and no JSON
  // (models built in memory, handed straight over) — what a seam leaves.
  stdout.writeln('');
  stdout.writeln('(D) In-process baseline (no HTTP, no JSON):');
  final d1 = await timeIt(
    n: 2000,
    bytesIn: 0,
    fn: () async {
      // The seam hands the app the model objects directly. Consume the rows
      // the way the UI does (read a field per row); the hand-off is ~free.
      for (final s in sessions) {
        final _ = s.id + s.title;
      }
    },
  );
  d1.report('D1  in-process: consume $sessionsN Session objects');
  final d2 = await timeIt(
    n: 1000,
    bytesIn: 0,
    fn: () async {
      for (final m in messages) {
        final _ = (m.id ?? '') + m.role;
      }
    },
  );
  d2.report('D2  in-process: consume $messagesN message objects');

  // (C) SSE per-event cost: the app side reads the `data:` line (via the
  // shared SSE seam) and jsonDecodes it (parseEventFrame). Compared with the
  // in-process equivalent (the hub hands the parsed BridgeEvent directly).
  stdout.writeln('');
  stdout.writeln('(C) Per-event cost of the long-lived SSE stream:');
  final evt = eventFrame(
    ses: 'ses_1',
    seq: 42,
    data: mediumEventData('ses_1', 42),
  );
  final sseLine = 'data: $evt\n\n';
  final c1 = await timeIt(
    n: 20000,
    bytesIn: evt.length,
    fn: () async {
      final lines = await sseDataLines(Stream.fromIterable([sseLine])).toList();
      for (final p in lines) {
        parseEventFrame(p);
      }
    },
  );
  c1.report('C1  app side: sseDataLines + parseEventFrame (1 event)');
  final c2 = await timeIt(
    n: 20000,
    bytesIn: 0,
    fn: () async {
      // The hub already parsed upstream; a seam hands the object over.
      parseEventFrame(evt);
    },
  );
  c2.report('C2  in-process: pass a pre-parsed BridgeEvent (no re-encode)');

  // Report the transport-only decomposition: the pre-#453 fresh-HttpClient-
  // per-call pattern vs the app's current kept-open pool isolates how much of
  // the "transport" is the per-call connect+close rather than the loopback
  // RTT itself.
  stdout.writeln('');
  stdout.writeln('Transport decomposition (round trip - encode - decode):');
  final tb3 = await timeIt(
    n: 500,
    bytesIn: sessionsJson.length,
    fn: () async {
      final text = await freshGet(base.replace(path: '/api/sessions'));
      decodeSessionList(jsonDecode(text) as List);
    },
    warmup: 50,
  );
  final tenc = await timeIt(
    n: 500,
    bytesIn: 0,
    fn: () async => jsonEncode([for (final s in sessions) s.toJson()]),
    warmup: 50,
  );
  final tdec = await timeIt(
    n: 500,
    bytesIn: sessionsJson.length,
    fn: () async {
      decodeSessionList(jsonDecode(sessionsJson) as List);
    },
    warmup: 50,
  );
  final pool2 = HttpClient();
  for (var i = 0; i < 20; i++) {
    await warmGet(base.replace(path: '/api/health'), pool2);
  }
  final tb1 = await timeIt(
    n: 500,
    bytesIn: sessionsJson.length,
    fn: () async {
      final text = await warmGet(base.replace(path: '/api/sessions'), pool2);
      decodeSessionList(jsonDecode(text) as List);
    },
    warmup: 50,
  );
  pool2.close(force: true);
  stdout.writeln('  sessions (${sessionsJson.length} bytes):');
  stdout.writeln(
    '    round trip (kept-open pool, the app since #453)  '
    '${tb1.meanUs.toStringAsFixed(1)} µs  '
    '=>  transport ≈ ${(tb1.meanUs - tenc.meanUs - tdec.meanUs).toStringAsFixed(1)} µs '
    '(loopback RTT only)',
  );
  stdout.writeln(
    '    round trip (fresh client, pre-#453)              '
    '${tb3.meanUs.toStringAsFixed(1)} µs  '
    '=>  transport ≈ ${(tb3.meanUs - tenc.meanUs - tdec.meanUs).toStringAsFixed(1)} µs '
    '(connect + close + RTT)',
  );
  stdout.writeln(
    '    serialize (encode + decode) ${(tenc.meanUs + tdec.meanUs).toStringAsFixed(1)} µs '
    '  =>  removed by a seam',
  );

  await server.close(force: true);
  stdout.writeln('');
  stdout.writeln('done.');
}
