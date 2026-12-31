// The spawn surface's global agent tools (issue #99, spec §8.1): the
// embedded opencode v2 plugin registering orb_spawn and the orb tools,
// materialized
// into the global opencode plugins dir (a stale untouched copy refreshed at
// startup, a user-tuned copy left alone — issue #141).

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/orb/orb_agent_tools.dart';
import 'package:opencodebridge/bridge/orb/orb_embedded.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';

import 'stale_plugin_v1_fixture.dart';
import '../../../tool/plugin_digests.dart';

/// The fake bridge the plugin behavior tests run against (issue #588): a
/// local HTTP server whose every answer is scripted here. The real
/// bridge's spawn contract is exercised by the endpoint tests; what
/// matters to the plugin is only what a response looks like on the wire —
/// in particular a 2xx body that is not the task record, which parses to
/// `null` and used to crash `describe()` on `row.orbName`.
class _FakeBridge {
  _FakeBridge() {
    server = HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.then((s) {
      s.listen((request) async {
        final body = await utf8.decodeStream(request);
        requests.add(body);
        requestUris.add(request.uri);
        requestMethods.add(request.method);
        // Issue #863: a path with a scripted route answers with its own
        // (status, body) — the preset tool's list reads the preset tier
        // and the catalogue in one call, two different answers. A path
        // without a scripted route falls back to the default pair.
        final route = routes[request.uri.path];
        request.response.statusCode = route?.$1 ?? status;
        request.response.headers.contentType = ContentType.json;
        final payload = route != null ? route.$2 : this.body;
        if (payload != null) {
          final text = payload is String ? payload : jsonEncode(payload);
          request.response.write(text);
        }
        await request.response.close();
      });
    });
  }

  late final Future<HttpServer> server;

  /// The scripted answer for the next request: `status` with a JSON `body`
  /// (a Map is encoded, a String is sent raw), or `null` for a 2xx answer
  /// with an empty body (the response.json() the plugin reads as null).
  int status = 200;
  Object? body;

  /// Per-path scripted answers (issue #863): the request path (no query)
  /// to the (status, body) pair the fake answers with. A request whose
  /// path has no scripted route falls back to [status]/[body].
  Map<String, (int, Object?)> routes = {};

  /// The request bodies the plugin sent, in order.
  final List<String> requests = [];

  /// The request URIs the plugin sent, in order (issue #863: the list
  /// action's two reads, with the caller session the tool carries).
  final List<Uri> requestUris = [];

  /// The request methods the plugin sent, in order (issue #864: the edit
  /// action rides PUT and the delete action DELETE on the same presets
  /// path — the method is part of what the tool sends).
  final List<String> requestMethods = [];

  Future<void> dispose() async {
    final s = await server;
    await s.close(force: true);
  }
}

/// Runs [source] (the embedded plugin source) through node as an ES module
/// against the fake bridge, drives one tool call, and returns the `output`
/// the tool answered with. The plugin imports only node builtins
/// (fs/os/path) and fetches `bridgeUrl()` — forced to the fake bridge
/// through OPENCODEBRIDGE_URL, the plugin's own env override. The output
/// crosses the node→Dart boundary as base64 of its UTF-8 bytes — pure
/// ASCII, immune to any console code page: on Windows cp1252 decoded
/// node's UTF-8 bytes and mojibaked the em dash in the #863/#864 renders
/// (the windows-CI failure); on a UTF-8 locale the round-trip is
/// transparent and every caller keeps the same String.
Future<String> _runPluginTool({
  required String source,
  required String tool,
  required Map<String, Object?> args,
  required _FakeBridge bridge,
  required String scenario,
}) async {
  final dir = await Directory.systemTemp.createTemp('orb-plugin-harness');
  try {
    final pluginFile = File('${dir.path}/opencodebridge_orbs.mjs')
      ..writeAsStringSync(source);
    final driverFile = File('${dir.path}/driver.mjs')
      ..writeAsStringSync('''
import plugin from ${jsonEncode(Uri.file(pluginFile.path).toString())}

const tools = {}
const ctx = { tool: { transform: (cb) => cb({ add: (tool) => { tools[tool.name] = tool } }) } }
await plugin.setup(ctx)
const target = tools[${jsonEncode(tool)}]
if (!target) {
  throw new Error('the plugin did not register ${jsonEncode(tool)}')
}
const result = await target.execute(${jsonEncode(args)}, {
  sessionID: 'ses_test',
  directory: '/tmp',
})
process.stdout.write(Buffer.from(String(result?.output ?? ''), 'utf8').toString('base64'))
''');
    final result = await Process.run(
      'node',
      [driverFile.path],
      environment: {
        'PATH': Platform.environment['PATH'] ?? '',
        'HOME': dir.path, // No copied config: the env override wins anyway.
        'OPENCODEBRIDGE_URL': 'http://127.0.0.1:${(await bridge.server).port}',
        // Issue #819: the sandbox exports the orb's env markers (they leak
        // into the child process — AGENTS.md's environment-leak family);
        // blank ORB_ID keeps the harness on the HOST side of the plugin's
        // tool policy (the in-orb policy has its own test below).
        'ORB_ID': '',
      },
    ).timeout(const Duration(seconds: 60));
    expect(
      result.exitCode,
      0,
      reason:
          '$scenario — the plugin run failed (node stderr: '
          '${result.stderr})',
    );
    // The driver answered base64 of the UTF-8 output (the doc above):
    // decode it back. .trim() strips any trailing newline so the strict
    // base64 decoder never sees stray bytes.
    return utf8.decode(base64.decode((result.stdout as String).trim()));
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('orb-agent-tools');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('materialize writes the plugin into the plugins dir', () async {
    await OrbAgentTools.materialize(into: temp);

    final file = File('${temp.path}/opencodebridge_orbs.ts');
    expect(file.existsSync(), isTrue);
    final source = file.readAsStringSync();
    // opencode v2's plugin shape: a default export with an id and setup,
    // registering the tools through ctx.tool.transform (a v1 `tool()` file
    // in tools/ is not loaded by a v2 server).
    expect(source, contains('export default {'));
    expect(source, contains('id: "opencodebridge.spawn"'));
    expect(source, contains('ctx.tool.transform'));
    expect(source, contains('editor.add'));
    // The plugin is dependency-free: no import outside node builtins (an
    // unresolvable import fails the whole plugin load).
    expect(source, isNot(contains('@opencode-ai/plugin')));
    expect(source, contains('from "fs"'));
    // The spawn surface's tools, calling only the bridge HTTP API (§8.1).
    expect(source, contains('name: "orb_spawn"'));
    expect(source, contains('/api/orb/spawn'));
    // Issue #887: the synchronous wait surface is gone — no orb_wait
    // registration, no /api/orb/wait call; the completion notification is
    // the only wake path.
    expect(source, isNot(contains('name: "orb_wait"')));
    expect(source, isNot(contains('/api/orb/wait')));
    // The issue #100 contract: the targeting/seed arguments and the
    // spawn-tree-scoped controls (spec §8.2/§3.3/§8.4).
    expect(source, contains('orb: args.orb'));
    expect(source, contains('seed: args.seed'));
    // Issue #853: the spawn's image parameter (spec #846) — the preset name
    // threaded to the bridge's spawn body.
    expect(source, contains('image: args.image'));
    expect(source, contains('name: "orb_stop"'));
    expect(source, contains('name: "orb_delete"'));
    expect(source, contains('name: "orb_export"'));
    expect(source, contains('/api/orb/stop'));
    expect(source, contains('/api/orb/delete'));
    expect(source, contains('/api/orb/export'));
    // The issue #613 contract: the pending-question answer (Part 2 of #587),
    // spawn-tree-scoped, calling only the bridge HTTP API (§8.1).
    expect(source, contains('name: "orb_answer_question"'));
    expect(source, contains('/api/orb/answer-question'));
    expect(source, contains('orb_session: args.orb_session'));
    expect(source, contains('form_id: args.form_id'));
    // The issue #672 contract: the orb ↔ host messaging pair — orb_message
    // (host → orb, through the composite's prompt) and orb_notify (orb →
    // host, injected into the calling session) — both calling only the
    // bridge HTTP API (§8.1).
    expect(source, contains('name: "orb_message"'));
    expect(source, contains('/api/orb/message'));
    expect(source, contains('text: args.text'));
    expect(source, contains('name: "orb_notify"'));
    expect(source, contains('/api/orb/notify'));
    expect(source, contains('message: args.message'));
    // The issue #726 contract: the orb-session discovery read — orb_sessions
    // lists the sessions of this session's orbs so orb_message /
    // orb_answer_question can target one by name — calling only the bridge
    // HTTP API (§8.1).
    expect(source, contains('name: "orb_sessions"'));
    expect(source, contains('/api/orb/sessions'));
    // The issue #863 contract: the image-preset management tool — list
    // (the stored presets and the catalogue in one call) and create over
    // the preset tier, host-only, calling only the bridge HTTP API (§8.1).
    expect(source, contains('name: "orb_presets"'));
    expect(source, contains('/api/orb/presets'));
    expect(source, contains('/api/orb/catalogue'));
    expect(source, isNot(contains('docker')));
    expect(OrbAgentTools.files.keys, ['opencodebridge_orbs.ts']);
  });

  // The SHA-256 helper, the same convention _digestOf applies to the
  // embedded sources (package:crypto over the UTF-8 bytes of the full
  // string).
  String digestOf(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  // Issue #141: the refresh contract. This change replaces the #597-era
  // plugin (no orb_answer_question) with the one that adds the tool, so the
  // SHA-256 of the replaced version's bytes (as written, over its UTF-8) must
  // be recorded in previousDigests — otherwise a startup never refreshes the
  // copy every existing install holds, and the new tool is frozen out of
  // every install exactly like #145's frozen entrypoint. The digest is the
  // one computed from the file at this change's base (origin/main).
  //
  // The recorded digest is asserted as a member of the set — and the
  // *convention* that computed it is pinned independently, so a wrong digest
  // (e.g. one computed over the source span with its leading newline, or the
  // new version instead of the replaced one) cannot pass silently:
  test(
    'the plugin records the digest of the version it replaces (issue #141)',
    () {
      // The convention itself, in full, against this same helper: a known
      // string's known SHA-256 (the convention literal pair). It pins
      // "full value, UTF-8, no leading newline" — a helper that hashed the
      // source span (with the multiline literal's leading newline) or a
      // trimmed variant would fail this.
      const conventionSample = 'import fs from "fs"';
      expect(
        digestOf(conventionSample),
        '9991fc591614285053a9f653d77175bf9104a4745f7d276859f674105cd423b9',
        reason:
            'the digest convention is SHA-256 over the UTF-8 bytes of the '
            'full value, no leading newline',
      );
      // The premise the recorded digest is computed on: a multiline string
      // literal's first code unit is `x`, not a newline. Dart discards the
      // single newline immediately after the opening ''' delimiter of a
      // multiline string — the #141 digest is over the parsed runtime value
      // (what OrbAgentTools.files holds and materialize writes), not the
      // source span. If this language rule ever changed, the digest
      // convention changes with it.
      const runtimeConventionCheck = '''
x''';
      expect(
        runtimeConventionCheck.startsWith('x'),
        isTrue,
        reason:
            'the runtime value of a multiline literal starts at its first '
            'code unit, not a discarded leading newline',
      );
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          '4ed6830d0f42765de2e41d602fc89e817eb19329e3d75846d29080809c3b47b5',
        ),
        isTrue,
        reason:
            'the #597-era plugin (replaced by the #613 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #672: this change replaces the #613-era plugin (the shipped
      // orb_answer_question version) with the one that adds orb_message and
      // orb_notify, so the SHA-256 of the replaced version's bytes must be
      // recorded too — same contract, same convention (the digest the check
      // re-derives from the named git reference 8d38ef4).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          '18fc8c21aa76e7409bd96e2e423bfe2cd2c40a9cbabd99f5c0725d4381364ddc',
        ),
        isTrue,
        reason:
            'the #613-era plugin (replaced by the #672 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #726: this change replaces the #672-era plugin (the shipped
      // orb_message / orb_notify version) with the one that adds
      // orb_sessions, so the SHA-256 of the replaced version's bytes (the
      // base, 0010ee8) must be recorded — same contract, same convention
      // (the digest the check re-derives from the named git reference).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          '3e58b43294eb0eecd9ed817bb76368a7572e02965e3d1c6f3a6246645d80add1',
        ),
        isTrue,
        reason:
            'the #672-era plugin (replaced by the #726 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #819: this change replaces the #726-era full-surface plugin
      // (the nine tools, as origin/main ships it) with the one whose
      // in-orb policy registers the host-contact surface only, so the
      // SHA-256 of the replaced version's bytes must be recorded — same
      // contract, same convention (the digest the check re-derives from
      // the named git reference 1264730).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          'ebcdcad9248ddb97a719585a5c0d2fdf4486562984a82de6516540660e11e323',
        ),
        isTrue,
        reason:
            'the #726-era full-surface plugin (replaced by the #819 change) '
            'must stay a recognized stale copy so a startup refreshes it '
            'in place',
      );
      // Issue #863: this change replaces the base's plugin (the #819-era
      // surface, as the spec branch ships it) with the one that adds
      // orb_presets, so the SHA-256 of the replaced version's bytes (the
      // base, c165d3d) must be recorded — same contract, same convention
      // (the digest the check re-derives from the named git reference).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          'a96025b85b00bedece7ff992742c99ca4ae72c425b784d726a56ef61114c5698',
        ),
        isTrue,
        reason:
            'the base plugin (replaced by the #863 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #853: this change replaces the base's plugin (the #863-era
      // surface, as the spec branch ships it) with the one that adds the
      // orb_spawn image parameter, so the SHA-256 of the replaced version's
      // bytes (the base, 15f2fe3) must be recorded — same contract, same
      // convention (the digest the check re-derives from the named git
      // reference).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          '82d42d03b69f1a8b3d04bb7b23a780b916343852785b2ec1764534992821f698',
        ),
        isTrue,
        reason:
            'the base plugin (replaced by the #853 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #864: this change replaces the base's plugin (the #856-era
      // surface — the ten tools, orb_presets' list/create and the
      // orb_spawn image-default fallback included — as the
      // spec/846-orb-image-presets integration branch ships it) with the
      // one whose orb_presets tool carries edit, delete and usedBy, so the
      // SHA-256 of the replaced version's bytes (the base, beeb3e8) must be
      // recorded — same contract, same convention (the digest the check
      // re-derives from the named git reference).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          '026c7cca328a875ee66e02c5134535a40d53c7c0f4953ca4acb6cc36a5cecc0f',
        ),
        isTrue,
        reason:
            'the base plugin (replaced by the #864 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #880: this change replaces the base's plugin (the #864-era
      // surface — the ten tools, orb_presets' edit/delete included — as the
      // spec/846-orb-image-presets integration branch ships it) with the
      // one whose orb_spawn render names the image_required refusal, so the
      // SHA-256 of the replaced version's bytes (the base, 02841c4) must be
      // recorded — same contract, same convention (the digest the check
      // re-derives from the named git reference).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          '85c655c0d68d9024faea4a388eba5d12f21e4ee798f0f09b969c37200c35577c',
        ),
        isTrue,
        reason:
            'the base plugin (replaced by the #880 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #887: this change replaces the base's plugin (the #880-era
      // surface — the ten tools, orb_wait included, the image_required
      // rendering included — as the spec/846-orb-image-presets squash merge
      // b006a27 puts it on main) with the one whose spawn answers
      // immediately and whose wait surface is removed, so the SHA-256 of
      // the replaced version's bytes (the base, b006a27) must be recorded —
      // same contract, same convention (the digest the check re-derives
      // from the named git reference).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          'b66a5c3d33c0675848a82bcdb5136d28d8f161b36134d05cb6d44d700e685932',
        ),
        isTrue,
        reason:
            'the base plugin (replaced by the #887 change) must stay a '
            'recognized stale copy so a startup refreshes it in place',
      );
      // Issue #615: the #588-era entry be9158c0 was computed over the
      // source span (the leading newline included) of the pre-#588 plugin —
      // the runtime value the pre-#588 bridges actually materialized has a
      // different digest, so those installs were frozen forever. Its
      // runtime-convention digest must be recognized too (it is re-derived
      // from git 32b0e7f~1 in the head-fixture test below). Issue #624
      // removed the inert source-span outlier itself from the set (no
      // install ever holds source-span bytes); the runtime twin stays.
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          'a6f9578f432c58ebd5862b87e9784fae265f842de069bcd9ff9cae972ba63182',
        ),
        isTrue,
        reason:
            'the runtime value of the pre-#588 plugin (32b0e7f~1) — the '
            'bytes pre-#588 bridges materialized — must stay a recognized '
            'stale copy so a startup refreshes it in place (issue #615)',
      );
      // The other direction of the #351 guard: the recorded set holds the
      // digest of the replaced version, not the current one — recording the
      // new version would leave every install holding the old copy
      // un-refreshable (a copy matching no digest is a user copy).
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          digestOf(OrbAgentTools.files['opencodebridge_orbs.ts']!),
        ),
        isNot(isTrue),
        reason:
            'the digest of the current embedded version must not be '
            'recorded (only the replaced versions are)',
      );
    },
  );

  // The head of the embedded plugin's runtime value, at this change's base
  // (06b458d) — the first ~400 characters of what OrbAgentTools.files holds
  // and materialize writes: it starts with `import fs from "fs"` and carries
  // no leading newline. A source-convention fixture (starting with a
  // newline) would fail the assertion below, so this pins the runtime
  // convention concretely on the bytes that actually ship.
  const pluginRuntimeHead = '''
import fs from "fs"
import os from "os"
import path from "path"

// Resolve the bridge's URL (spec §6.2/§8.5): the env override, then the
// `bridgeUrl` the bridge writes into the opencode config at every copy
// (present inside every orb, where localhost is not the host), then the
// host loopback default with the bridge's pinned port.
function bridgeUrl() {
  const override = process.env.OPENCODEBRIDGE_URL''';

  test('the embedded plugin is the runtime-convention value (issue #141)', () {
    final current = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    expect(
      current.startsWith(pluginRuntimeHead),
      isTrue,
      reason:
          'the embedded value starts with the runtime-convention head '
          '(`import fs from "fs"`, no leading newline) — a source-span '
          'value (leading newline) would fail here',
    );
    // The head is a line-prefix of the runtime value, pinned at 06b458d.
    expect(
      digestOf(pluginRuntimeHead),
      '1187425f2431327c25065dee72f061cd34474158ccfd7df981037418dd696b86',
      reason:
          'the fixture is a byte-exact head of the runtime value (a '
          'truncated source span would hash differently)',
    );
  });

  // Issue #615: the head of the runtime value of the pre-#588 plugin — the
  // embedded `_spawnPlugin` at `32b0e7f~1` (the last commit before the #588
  // change), as parsed by Dart: the first ~400 characters, starting
  // `import fs from "fs"` with no leading newline, cut at a clean line
  // boundary. It is a line-prefix of the head above (the #588 change
  // touched only the tail), so the same bytes the runtime-convention digest
  // a6f9578f… (the full value's, pinned in the #141 convention test above)
  // is computed over — re-derivable from `git show 32b0e7f~1`, not asserted
  // out of thin air.
  const pre588RuntimeHead = '''
import fs from "fs"
import os from "os"
import path from "path"

// Resolve the bridge's URL (spec §6.2/§8.5): the env override, then the
// `bridgeUrl` the bridge writes into the opencode config at every copy
// (present inside every orb, where localhost is not the host), then the
// host loopback default with the bridge's pinned port.
function bridgeUrl() {''';

  test('the pre-#588 plugin (32b0e7f~1) is pinned by its runtime-convention '
      'head, and its runtime digest is recognized (issue #615)', () {
    // Byte-exactness of the fixture: a source-convention variant of this
    // same value (leading newline included) would hash differently, and a
    // re-indentation of the literal would too.
    expect(
      digestOf(pre588RuntimeHead),
      'c8050c7348a7da4c04263358045790f597df2e4d75fa2203805d48ce696b2f29',
      reason:
          'the fixture is the byte-exact head of the pre-#588 runtime '
          'value (pinned at 32b0e7f~1, no leading newline)',
    );
    // The pre-#588 head is still a prefix of the CURRENT runtime value:
    // the #588 change (and everything since) touched only the tail of the
    // plugin, so the bytes the a6f9578f… digest is computed over are
    // recognizable in the value that ships today. A change to this prefix
    // means this fixture (or the value) drifted.
    expect(
      OrbAgentTools.files['opencodebridge_orbs.ts']!.startsWith(
        pre588RuntimeHead,
      ),
      isTrue,
      reason:
          'the pre-#588 head is still a prefix of the current runtime '
          'value (only the tail changed since 32b0e7f~1)',
    );
    // The membership of the version's full runtime digest a6f9578f… in
    // previousDigests is asserted in the #141 convention test above
    // (re-derived from `git show 32b0e7f~1`, no leading newline); the
    // guard that the CURRENT embedded value's digest is NOT in the set
    // is the same test's last assertion — this change only adds a digest
    // for an old version, so both still hold.
  });

  test(
    'the spawn names the branch (issue #353, the one branch contract)',
    () async {
      await OrbAgentTools.materialize(into: temp);
      final source = File('${temp.path}/opencodebridge_orbs.ts')
          .readAsStringSync();
      // The tool input declares a `branch` argument — the named branch the
      // work lands on — and the spawn body passes it to the bridge.
      expect(source, contains('branch: args.branch'));
      // The input property is a string (like the other targeting args).
      expect(source, contains('branch: {'));
      // The description no longer pins the internal `orb/<id>` as the branch:
      // the named branch is the contract, the default is the fallback.
      expect(source, contains('branch the work lands on'));
    },
  );

  test(
    'a failed spawn fetch asks the recent tasks before answering (issue #143)',
    () async {
      await OrbAgentTools.materialize(into: temp);
      final source = File('${temp.path}/opencodebridge_orbs.ts')
          .readAsStringSync();
      // The timeout-aware path: the spawn catch asks the bridge's recent
      // tasks (by the tool's directory), and a non-empty answer points at
      // the dispatched task instead of the blind "unreachable" error.
      expect(source, contains('/api/orb/tasks'));
      // The read is scoped to this session's own dispatches (issue #147).
      expect(
        source,
        contains('recentTasks(context?.directory, context?.sessionID)'),
      );
      expect(
        source,
        contains(
          'Do not call orb_spawn again for the same task: end your turn',
        ),
      );
    },
  );

  test('the dispatched text is the caller task plus the return contract '
      '(issue #147)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The bridge prompts the orb with exactly what the tool sends, so the
    // commit/push and PR contract travels in the tool's own text — not
    // glued on by the bridge.
    expect(source, contains('task: fullySpecified(args.task)'));
    expect(source, contains('function fullySpecified(task)'));
    expect(source, contains('post-commit hook pushes them'));
    expect(source, contains('gh pr create'));
    expect(source, contains('One PR per orb'));
  });

  test(
    'a shell-less orb is refused with its boot reason (issue #149)',
    () async {
      await OrbAgentTools.materialize(into: temp);
      final source = File('${temp.path}/opencodebridge_orbs.ts')
          .readAsStringSync();
      // The spawn surface answers the bridge's no_shell refusal by naming the
      // boot's reason and dispatching nothing — never by falling through to
      // the generic "failed" text.
      expect(source, contains('code === "no_shell"'));
      expect(source, contains('no task was dispatched'));
      expect(source, contains('row.details || "no usable shell"'));
      expect(source, contains('cannot commit, push or open the PR'));
      // And the spawn's render surfaces the refused task as such: the summary
      // it carries is the boot's reason.
      expect(source, contains('row.status === "refused"'));
      expect(source, contains('this orb cannot run commands'));
    },
  );

  test('a busy orb is refused with its running task (issue #351)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The spawn surface answers the bridge's orb_busy refusal by naming the
    // busy orb / running task (carried in row.details) and the positive path,
    // instead of falling through to the generic "failed" text or a plain
    // "running" answer.
    expect(source, contains('code === "orb_busy"'));
    expect(source, contains('no task was dispatched'));
    // The positive path: a distinct orb name for parallel work (the quotes are
    // escaped in the source, so match around them).
    expect(source, contains('name for parallel work'));
    expect(source, contains('Wait for the task to complete'));
    // And the tool doc no longer promises a different text is "always
    // dispatched anew": it says a busy orb refuses, not stacks.
    expect(source, isNot(contains('always dispatched anew, even while')));
  });

  test('a spawn naming no image is refused with the preset list '
      '(issue #880)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The spawn surface answers the bridge's image_required refusal (issue
    // #880, contract A) by naming the refusal and the available presets —
    // never by falling through to the generic "failed" text, and never by
    // dispatching onto an implicit fallback image.
    expect(source, contains('code === "image_required"'));
    expect(source, contains('no task was dispatched'));
    expect(source, contains('Available presets: '));
    // The description no longer promises the all-in-one default image: a
    // project without a default is refused with the preset list.
    expect(source, contains('there is no implicit fallback image'));
    expect(source, isNot(contains('keeps the default orb image')));
  });

  test('the spawn answers immediately — the completion notification is the '
      'only wake path (issue #887)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The dispatch returns as soon as it lands: the completion injection
    // (spec §8.3) is the only wake path, so no tool call is ever held past
    // the agent runtime's own fetch timeout — and the synchronous wait
    // surface is gone entirely (issue #887).
    expect(source, isNot(contains('args.wait')));
    expect(source, isNot(contains('name: "orb_wait"')));
    // The caller is told not to poll: end your turn and the completion
    // wakes you.
    expect(source, contains('do not poll'));
    expect(source, contains('the completion will wake you'));
    // The running answer is a state, not a broken bridge — and it points
    // at ending the turn, not a same-turn check.
    expect(source, contains('no need to poll'));
    expect(source, isNot(contains('not that the bridge is down')));
  });

  test('materialize never overwrites an edited copy (on-disk wins)', () async {
    final file = File('${temp.path}/opencodebridge_orbs.ts')
      ..writeAsStringSync('// tuned by hand');
    await OrbAgentTools.materialize(into: temp);
    expect(file.readAsStringSync(), '// tuned by hand');
  });

  // Issue #141: opencode v2's tool registry defaults every registered tool
  // into Code Mode unless the registration opts out, so the plain names the
  // model sees were guaranteed to fail their first direct call. The nine orb
  // tools must each carry the opt-out.
  test('the nine orb tools register as direct tools, outside Code Mode '
      '(issue #141)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // opencode v2's plugin tool API: `options: { codemode: false }` is
    // what keeps a registered tool a plain callable tool instead of
    // Code-Mode-only.
    expect(
      RegExp(r'options:\s*\{\s*codemode:\s*false\s*\}').allMatches(source),
      hasLength(9),
      reason:
          'one opt-out per orb_spawn / orb_stop / '
          'orb_delete / orb_export / orb_answer_question / '
          'orb_message / orb_notify / orb_sessions / orb_presets registration',
    );
    // Each opt-out belongs to a tool registration: every `editor.add` of
    // an orb tool carries one (each add block holds both strings).
    for (final name in const [
      'orb_spawn',
      'orb_stop',
      'orb_delete',
      'orb_export',
      'orb_answer_question',
      'orb_message',
      'orb_notify',
      'orb_sessions',
      'orb_presets',
    ]) {
      // Issue #819: each registration goes through the setup's `add` gate
      // (inside an orb only orb_notify is added), so the block regex reads
      // the gated form — `add({ name: …`.
      final block = RegExp(
        '\\badd\\(\\{\\s*name: "$name"[\\s\\S]*?\\n      \\}\\)',
      ).firstMatch(source);
      expect(block, isNotNull, reason: 'the $name registration');
      expect(block!.group(0), contains('codemode: false'));
    }
  });

  // Issue #819: the in-orb tool policy — inside an orb (the container's own
  // env marker, ORB_ID) the plugin registers the **host-contact surface
  // only** (orb_notify); the management tools stay registered for the host.
  // The bridge's runtime refusal is the authoritative layer (a stale plugin
  // copy can drift); every forbidden tool renders its refusal.
  test('the plugin carries the #819 in-orb tool policy (issue #819)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The orb detection rides the container's own env marker — the host
    // never carries ORB_ID (docker create sets it on every orb).
    expect(source, contains('const orbHosted = Boolean(process.env.ORB_ID)'));
    // The registration gate: inside an orb only orb_notify is added.
    expect(
      source,
      contains(
        'if (!orbHosted || tool.name === "orb_notify") editor.add(tool)',
      ),
    );
    // The refusal render: the shared helper (the bridge carries the
    // canonical task-steering reason in `details`) + one branch per
    // management error ladder — orb_spawn, the shared control
    // helper (orb_stop / orb_delete / orb_export), orb_message,
    // orb_sessions, orb_presets.
    expect(source, contains('function hostOnlyRefusal(row)'));
    expect(
      source.split('code === "orb_host_only"').length - 1,
      5,
      reason:
          'one refusal branch per management ladder: orb_spawn, '
          'the control helper (orb_stop/orb_delete/orb_export), orb_message, '
          'orb_sessions, orb_presets',
    );
    // The steer is not a bare permission error: the fallback names the
    // identity (the dispatched orb), the task (your contract branch), and
    // the host contact (orb_notify / the question tool).
    expect(source, contains('You are the dispatched orb'));
    expect(source, contains('this task is yours'));
    expect(source, contains('orb_notify or your question tool'));
  });

  // The policy's runtime shape, through node: the registered tool names
  // with and without the container's env marker.
  Future<List<String>> registeredToolNames({
    required String source,
    Map<String, String> environment = const {},
  }) async {
    final dir = await Directory.systemTemp.createTemp('orb-plugin-policy');
    try {
      final pluginFile = File('${dir.path}/opencodebridge_orbs.mjs')
        ..writeAsStringSync(source);
      final driverFile = File('${dir.path}/driver.mjs')
        ..writeAsStringSync('''
import plugin from ${jsonEncode(Uri.file(pluginFile.path).toString())}

const tools = {}
const ctx = { tool: { transform: (cb) => cb({ add: (tool) => { tools[tool.name] = tool } }) } }
await plugin.setup(ctx)
process.stdout.write(JSON.stringify(Object.keys(tools)))
''');
      final result = await Process.run(
        'node',
        [driverFile.path],
        environment: {
          'PATH': Platform.environment['PATH'] ?? '',
          'HOME': dir.path, // No copied config: nothing else resolves.
          // Issue #819: blank ORB_ID neutralizes the sandbox's leaked orb
          // marker (the environment-leak family, AGENTS.md) — the host run
          // reads the policy's host side; the in-orb run overrides it.
          'ORB_ID': '',
          ...environment,
        },
      ).timeout(const Duration(seconds: 60));
      expect(result.exitCode, 0, reason: 'node stderr: ${result.stderr}');
      return List<String>.from(jsonDecode(result.stdout as String) as List);
    } finally {
      await dir.delete(recursive: true);
    }
  }

  test('inside an orb the plugin registers the host-contact surface only; '
      'the host keeps the full surface (issue #819)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }
    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;

    // Inside an orb (ORB_ID — the container's own marker): the host-contact
    // surface only. The question flow rides opencode's native question tool
    // (not this plugin), and the bridge relays it to the host.
    expect(
      await registeredToolNames(
        source: source,
        environment: {'ORB_ID': 'a1b2c3'},
      ),
      ['orb_notify'],
    );

    // The host (no marker): the full surface — spawning, trees, controls,
    // and the image-preset management all behave exactly as before, plus
    // the new tool.
    final host = await registeredToolNames(source: source);
    expect(host, hasLength(9));
    expect(
      host,
      containsAll(const [
        'orb_spawn',
        'orb_stop',
        'orb_delete',
        'orb_export',
        'orb_answer_question',
        'orb_message',
        'orb_notify',
        'orb_sessions',
        'orb_presets',
      ]),
    );
  });

  test('the management tools render the bridge\'s host-only refusal with '
      'the task steer (issue #819)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }
    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;

    // The bridge's 403 refusal (an orb-hosted caller): the tool renders the
    // canonical steer the body carries — identity, task, host contact — and
    // never dispatches anything.
    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 403;
    bridge.body = {
      'error': 'orb_host_only',
      'tool': 'orb_spawn',
      'details':
          'You are the dispatched orb — this task is yours: do it here, on '
          'your contract branch (commit and push; a post-commit hook '
          'pushes). orb_spawn is host-only — an orb does not manage orbs. '
          'To reach your host: orb_notify (mid-task flags to the calling '
          'session), or your question tool.',
    };
    final spawnOutput = await _runPluginTool(
      source: source,
      tool: 'orb_spawn',
      args: {'task': 'delegate it'},
      bridge: bridge,
      scenario: 'host-only spawn refusal',
    );
    expect(spawnOutput, contains('Refused (orb_host_only)'));
    expect(spawnOutput, contains('You are the dispatched orb'));
    expect(spawnOutput, contains('this task is yours'));
    expect(spawnOutput, contains('orb_notify'));

    // The shared control helper (orb_stop / orb_delete / orb_export)
    // renders it too.
    bridge.body = {
      'error': 'orb_host_only',
      'tool': 'orb_stop',
      'details': 'You are the dispatched orb — this task is yours.',
    };
    final stopOutput = await _runPluginTool(
      source: source,
      tool: 'orb_stop',
      args: {'orb': 'worker'},
      bridge: bridge,
      scenario: 'host-only stop refusal',
    );
    expect(stopOutput, contains('Refused (orb_host_only)'));
    expect(stopOutput, contains('You are the dispatched orb'));
  });

  test('orb_spawn renders the image_required refusal with the preset list '
      '(issue #880)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    // The bridge's 400 refusal (issue #880, contract A): the tool renders
    // the reason the body carries and the available presets — and never
    // dispatches anything.
    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 400;
    bridge.body = {
      'error': 'image_required',
      'details':
          'the spawn names no image and the project carries no image '
          'default — name one via the spawn\'s "image" parameter, or bind '
          'one as the project\'s image default (the app\'s Orbs tab wizard); '
          'there is no implicit fallback image.',
      'presets': ['alpha', 'zebra'],
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_spawn',
      args: {'task': 'do the thing'},
      bridge: bridge,
      scenario: 'image_required refusal',
    );

    expect(output, contains('refused (image_required)'));
    expect(output, contains('no task was dispatched'));
    expect(output, contains('Available presets: alpha, zebra.'));
    expect(output, contains('no implicit fallback image'));
  });

  // Issue #141: the create-if-missing contract froze the fix out of every
  // existing install — a machine holding the stale plugin file never
  // received it. Startup refreshes a copy still byte-identical to a
  // previous materialization.
  test(
    'materialize refreshes a stale untouched copy in place (issue #141)',
    () async {
      // A previous bridge materialized exactly these bytes; the user never
      // touched the file.
      final file = File('${temp.path}/opencodebridge_orbs.ts')
        ..writeAsStringSync(stalePluginV1);
      await OrbAgentTools.materialize(into: temp);
      expect(
        file.readAsStringSync(),
        OrbAgentTools.files['opencodebridge_orbs.ts'],
      );
    },
  );

  test('materialize keeps the current copy byte-identical, without rewriting '
      'it (issue #141)', () async {
    final file = File('${temp.path}/opencodebridge_orbs.ts')
      ..writeAsStringSync(OrbAgentTools.files['opencodebridge_orbs.ts']!)
      ..setLastModifiedSync(DateTime(2026, 1, 1));
    await OrbAgentTools.materialize(into: temp);
    expect(file.readAsStringSync(), isNot(stalePluginV1));
    expect(
      file.statSync().modified,
      DateTime(2026, 1, 1), // No touch: the write is a no-op when the
      // on-disk bytes already are the embedded ones.
    );
  });

  test('materialize leaves a copy edited from an old materialization alone '
      '(issue #141)', () async {
    // User-tuned: a previous materialization plus the user's own line.
    // Refreshing it would overwrite the tuning — the on-disk copy wins.
    final tuned = '$stalePluginV1// my tweak\n';
    final file = File('${temp.path}/opencodebridge_orbs.ts')
      ..writeAsStringSync(tuned);
    await OrbAgentTools.materialize(into: temp);
    expect(file.readAsStringSync(), tuned);
  });

  test(
    'the spawn tool resolves the bridge URL from the copied config',
    () async {
      await OrbAgentTools.materialize(into: temp);
      final source = File('${temp.path}/opencodebridge_orbs.ts')
          .readAsStringSync();
      // Inside an orb the bridge is reached through the config key the bridge
      // writes at every copy (host.docker.internal), not localhost (§8.5).
      expect(source, contains('"bridgeUrl"'));
      expect(source, contains('OPENCODEBRIDGE_URL'));
      expect(source, contains('127.0.0.1:48201'));
    },
  );

  test('the spawn answer renders the task toolchain (issue #354)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The driver reads the sandbox toolchain off the spawn answer — no
    // probe orb. The render reads the row the bridge answers with
    // (row.toolchain, stamped from the image definition at dispatch), so
    // an image pin change moves the answer with it: the plugin must never
    // hardcode a toolchain list of its own.
    expect(source, contains('row.toolchain'));
    expect(source, contains('Toolchain'));
    // The plugin's own text carries no pinned version — no second,
    // hand-maintained list to drift from the image definition.
    expect(source, isNot(contains('3.50.1')));
    expect(source, isNot(contains('2.103.3')));
    // And the row the plugin renders from is what the bridge answers:
    // the Dart task row must carry the field the plugin reads.
    expect(OrbEmbedded.toolchain, isNotEmpty);
  });

  test('the spawn answer renders the remote-verified branch sha '
      '(issue #352)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The completion report's artifact is the remote-verified value the
    // bridge read from the remote at settle: the branch, with the sha once the
    // settle verified the push (row.sha, persisted on the task record). The
    // render reads the row the bridge answers with — never a sha the plugin
    // invents of its own.
    expect(source, contains('row.sha'));
    expect(source, contains(r'Branch: ${row.branch} @ ${row.sha}'));
  });

  test('the orb_spawn description names the toolchain sentence exactly once '
      '(review fixup, #353/#354 graft)', () async {
    await OrbAgentTools.materialize(into: temp);
    final source = File('${temp.path}/opencodebridge_orbs.ts')
        .readAsStringSync();
    // The #354 toolchain sentence was once grafted onto the #353 text with a
    // duplicated fragment (a re-concat left the fragment twice, with a dangling
    // "is used." between). A re-concat that corrupts it again must fail here:
    // the stable fragment appears exactly once in the embedded description.
    const fragment = "The answer lists the sandbox image's toolchain";
    expect(
      source.split(fragment).length - 1,
      1,
      reason:
          'the toolchain sentence must appear exactly once in the '
          'orb_spawn description (a duplicated graft is a regression)',
    );
    // No dangling fragment left between two copies: the graft that corrupted
    // the sentence left "pinned versions it" directly followed by a repeated
    // "is used. The answer lists …" — that adjacency cannot occur in the one
    // clean sentence.
    expect(source, isNot(contains("pinned versions it is used.")));
  });

  test('the host dir is the global opencode plugins dir', () {
    // The home is the adapter-owned host fact (issue #540): the assertion
    // routes through the injected adapter's home instead of reading
    // `$HOME` directly, and compares separator-agnostically (the ticket's
    // "helpers free of hardcoded path-separator assumptions") so it holds
    // on POSIX and on the windows-latest job alike.
    String norm(String path) => path.replaceAll(r'\', '/');
    final adapter = FakeHostPlatformAdapter(home: '/home/tester');
    final dir = OrbAgentTools.hostDir(adapter);
    expect(norm(dir.path), '/home/tester/.config/opencode/plugins');
    expect(norm(dir.path), startsWith(norm(adapter.homeDirectory)));
  });

  test('the host dir follows a Windows-shaped injected home (issue #540)', () {
    String norm(String path) => path.replaceAll(r'\', '/');
    final adapter = FakeHostPlatformAdapter(home: r'C:\Users\tester');
    final dir = OrbAgentTools.hostDir(adapter);
    expect(norm(dir.path), startsWith('C:/Users/tester'));
    expect(norm(dir.path), endsWith('/.config/opencode/plugins'));
  });

  // Issue #588: the spawn answer renders a failed bridge result instead
  // of crashing on a null row. These are behavior tests: the embedded plugin
  // source runs through node against a fake HTTP bridge, driving one tool
  // call and checking the `output` it answers with. The tests need node on
  // PATH (the CI test jobs run on ubuntu-latest which has it; the Windows job
  // may not, so the skip guard probes for it).

  test('orb_spawn returns an error, not a crash, when the bridge answers '
      '2xx with no task record (issue #588)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    // A 2xx answer whose body is empty (or non-JSON) parses to null in the
    // plugin's post() — the row is null — and describe() used to crash on
    // "row.orbName". The fix returns a proper error naming the HTTP status
    // and, when the body carried text, that text (the only diagnostic left).
    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server; // Wait for the server to be ready
    bridge.status = 200;
    bridge.body = '<html>proxy error</html>'; // Non-JSON body -> row stays null

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_spawn',
      args: {'task': 'test task'},
      bridge: bridge,
      scenario: 'null-row spawn',
    );

    // The answer is an error, never a crash.
    expect(output, contains('Orb spawn failed'));
    // The error names the HTTP status (the bridge answered 200 but carried
    // no task record — the body was empty or non-JSON).
    expect(output, contains('200'));
    expect(output, contains('without a task record'));
    // The error surfaces the raw body text (the only diagnostic left when
    // the body is not the task record).
    expect(output, contains('proxy error'));
  });

  test('orb_spawn returns the task description when the bridge answers with a '
      'task record (issue #588)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    // The success case: the bridge answers 2xx with a task row, and the
    // tool renders it through describe().
    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server; // Wait for the server to be ready
    bridge.status = 200;
    bridge.body = {
      'orbName': 'test-orb',
      'orb': 'orb-123',
      'id': 'task_abc',
      'status': 'running',
      'branch': 't123-test',
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_spawn',
      args: {'task': 'test task'},
      bridge: bridge,
      scenario: 'success spawn',
    );

    // The answer is the task description (the describe() render).
    expect(output, contains('Orb test-orb (orb-123)'));
    expect(output, contains('task task_abc'));
    expect(output, contains('Status: running'));
    expect(output, contains('Branch: t123-test'));
  });

  // Issue #672: the orb ↔ host messaging pair's behavior tests — the same
  // node-against-a-fake-bridge harness as the #588 tests above, driving one
  // call of each new tool and checking the request body it sent and the
  // `output` it answered with.

  test('orb_message posts the prompt to /api/orb/message with the caller '
      'session (issue #672)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 202; // The sessions prompt endpoint's answer.
    bridge.body = null;

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_message',
      args: {'orb_session': 'ses_orb', 'text': 'reprends, committe et push'},
      bridge: bridge,
      scenario: 'orb_message success',
    );

    // The request: the endpoint, the prompt fields, and the caller's own
    // session (the spawn-tree scoping fact the bridge reads).
    expect(bridge.requests, hasLength(1));
    final sent = jsonDecode(bridge.requests.single) as Map<String, Object?>;
    expect(sent['orb_session'], 'ses_orb');
    expect(sent['text'], 'reprends, committe et push');
    expect(sent['session'], 'ses_test');
    // The answer names the target and the delivery semantics.
    expect(output, contains('Message sent'));
    expect(output, contains('ses_orb'));
  });

  test('orb_message renders the spawn-tree refusal and the unknown session '
      '(issue #672)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;

    // The scoping refusal (the orb_answer_question guard's shape): 403
    // permission_denied → the orb session is outside the caller's tree.
    final denied = _FakeBridge();
    addTearDown(denied.dispose);
    await denied.server;
    denied.status = 403;
    denied.body = {'error': 'permission_denied', 'orb': 'a1b2c3'};
    final deniedOutput = await _runPluginTool(
      source: source,
      tool: 'orb_message',
      args: {'orb_session': 'ses_foreign', 'text': 'hello'},
      bridge: denied,
      scenario: 'orb_message refused',
    );
    expect(deniedOutput, contains('Refused'));
    expect(deniedOutput, contains("outside this session's spawn tree"));

    // The unknown session: 404 not_found → a clear error naming the session.
    final missing = _FakeBridge();
    addTearDown(missing.dispose);
    await missing.server;
    missing.status = 404;
    missing.body = {'error': 'not_found'};
    final missingOutput = await _runPluginTool(
      source: source,
      tool: 'orb_message',
      args: {'orb_session': 'ses_gone', 'text': 'hello'},
      bridge: missing,
      scenario: 'orb_message not found',
    );
    expect(missingOutput, contains('No orb session "ses_gone"'));
  });

  test('orb_notify posts the message to /api/orb/notify with the notifying '
      'orb session (issue #672)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 204; // The injected answer.
    bridge.body = null;

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_notify',
      args: {'message': 'the commit is done but the push failed'},
      bridge: bridge,
      scenario: 'orb_notify success',
    );

    // The request: the endpoint, the message, and the NOTIFYING orb's own
    // session (the task identity the bridge resolves the caller from).
    expect(bridge.requests, hasLength(1));
    final sent = jsonDecode(bridge.requests.single) as Map<String, Object?>;
    expect(sent['message'], 'the commit is done but the push failed');
    expect(sent['session'], 'ses_test');
    expect(output, contains('Notification delivered'));
    expect(output, contains('Continue the task'));
  });

  test('orb_notify is best-effort: every failure answer tells the agent the '
      'run continues (issue #672)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;

    // No running task (a manual session): 404 not_found.
    final notOwed = _FakeBridge();
    addTearDown(notOwed.dispose);
    await notOwed.server;
    notOwed.status = 404;
    notOwed.body = {'error': 'not_found'};
    final notOwedOutput = await _runPluginTool(
      source: source,
      tool: 'orb_notify',
      args: {'message': 'flagging something'},
      bridge: notOwed,
      scenario: 'orb_notify not owed',
    );
    expect(notOwedOutput, contains('no running task'));
    expect(notOwedOutput, contains('run continues'));

    // Dead caller session (the injection failed): 502 opencode_unreachable —
    // the notification is dropped best-effort, the run continues.
    final dead = _FakeBridge();
    addTearDown(dead.dispose);
    await dead.server;
    dead.status = 502;
    dead.body = {'error': 'opencode_unreachable'};
    final deadOutput = await _runPluginTool(
      source: source,
      tool: 'orb_notify',
      args: {'message': 'flagging something'},
      bridge: dead,
      scenario: 'orb_notify injection failed',
    );
    expect(deadOutput, contains('dropped best-effort'));
    expect(deadOutput, contains('run continues'));
    expect(deadOutput, contains('Do not retry'));
  });

  test('orb_sessions posts to /api/orb/sessions with the caller session and '
      'renders the rows (issue #726)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 200;
    bridge.body = {
      'orbs': {'a1b2c3': 'worker'},
      'sessions': [
        {
          'session': 'ses_task',
          'orb': 'a1b2c3',
          'orbName': 'worker',
          'active': true,
          'waiting': false,
        },
        {
          'session': 'ses_idle',
          'orb': 'a1b2c3',
          'orbName': 'worker',
          'active': false,
          'waiting': true,
        },
      ],
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_sessions',
      args: const {},
      bridge: bridge,
      scenario: 'orb_sessions success',
    );

    // The request: the endpoint and the caller's own session (the
    // spawn-tree scoping fact the bridge reads).
    expect(bridge.requests, hasLength(1));
    final sent = jsonDecode(bridge.requests.single) as Map<String, Object?>;
    expect(sent['session'], 'ses_test');
    // The answer: one line per session, the ids the message/answer tools
    // target, and the state words.
    expect(output, contains('Orb sessions (2):'));
    expect(output, contains('ses_task'));
    expect(output, contains('worker (a1b2c3)'));
    expect(output, contains('running'));
    expect(output, contains('ses_idle'));
    expect(output, contains('waiting on a question/permission'));
    expect(output, contains('orb_message'));
  });

  test('orb_sessions renders the empty list (issue #726)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 200;
    bridge.body = {'orbs': <String, String>{}, 'sessions': <Object?>[]};

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_sessions',
      args: const {},
      bridge: bridge,
      scenario: 'orb_sessions empty',
    );

    expect(output, contains('No orb sessions'));
    expect(output, contains('orb_spawn'));
  });

  // Issue #863 (spec #846): the image-preset management tool — the preset
  // tier's list/create through the bridge HTTP API, rendered text like the
  // rest of the spawn surface, the family's named errors rendered, and the
  // host-only boundary (an orb-hosted caller is refused with the canonical
  // steer). The same node-against-a-fake-bridge harness as the #588/#672
  // tests: one tool call, the requests it sent, the `output` it answered.

  test('orb_presets list answers the presets and the catalogue in one call '
      '(issue #863)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.routes = {
      '/api/orb/presets': (
        200,
        {
          'presets': [
            {
              'name': 'dev',
              'toolchains': ['node', 'flutter'],
              'services': ['postgres'],
              'packages': ['build-essential'],
              'sources': <String>[],
            },
            {
              'name': 'bare',
              'toolchains': <String>[],
              'services': <String>[],
              'packages': <String>[],
              'sources': <String>[],
            },
          ],
        },
      ),
      '/api/orb/catalogue': (
        200,
        {
          'entries': [
            {'name': 'node', 'kind': 'toolchain', 'version': '22.14.0'},
            {'name': 'postgres', 'kind': 'service', 'version': '16.4'},
          ],
        },
      ),
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'list'},
      bridge: bridge,
      scenario: 'orb_presets list',
    );

    // One call, two reads, in order: the preset tier first — the guarded
    // surface, carrying the caller's session (the #819 guard's fact) —
    // then the catalogue.
    expect(bridge.requestUris, hasLength(2));
    expect(bridge.requestUris[0].path, '/api/orb/presets');
    expect(bridge.requestUris[0].queryParameters['session'], 'ses_test');
    expect(bridge.requestUris[1].path, '/api/orb/catalogue');
    // The render: one line per stored preset with its picks, one line per
    // catalogue entry with its kind and pinned version — the agent chooses
    // informed, from the answer alone.
    expect(output, contains('Image presets (2):'));
    expect(output, contains('- dev — toolchains: node, flutter'));
    expect(output, contains('services: postgres'));
    expect(output, contains('packages: build-essential'));
    expect(output, contains('- bare (empty — no picks)'));
    expect(output, contains('Catalogue (2 entries'));
    expect(output, contains('- node (toolchain) @ 22.14.0'));
    expect(output, contains('- postgres (service) @ 16.4'));
  });

  test('orb_presets list renders the empty tier (issue #863)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.routes = {
      '/api/orb/presets': (200, {'presets': <Object?>[]}),
      '/api/orb/catalogue': (
        200,
        {
          'entries': [
            {'name': 'node', 'kind': 'toolchain', 'version': '22.14.0'},
          ],
        },
      ),
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'list'},
      bridge: bridge,
      scenario: 'orb_presets list empty',
    );

    expect(output, contains('No image presets yet'));
    // The catalogue still answers: the composition vocabulary is there
    // even when the tier holds nothing yet.
    expect(output, contains('Catalogue (1 entries'));
  });

  test('orb_presets list renders usedBy per preset (issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.routes = {
      '/api/orb/presets': (
        200,
        {
          'presets': [
            {
              'name': 'dev',
              'toolchains': ['node'],
              'services': <String>[],
              'packages': <String>[],
              'sources': <String>[],
              'usedBy': ['prj_1', 'prj_2'],
            },
            {
              'name': 'bare',
              'toolchains': <String>[],
              'services': <String>[],
              'packages': <String>[],
              'sources': <String>[],
              'usedBy': <String>[],
            },
          ],
        },
      ),
      '/api/orb/catalogue': (200, {'entries': <Object?>[]}),
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'list'},
      bridge: bridge,
      scenario: 'orb_presets list usedBy',
    );

    // Issue #864: each preset line carries the projects whose image
    // default references it — the agent sees the reference side of the
    // tier in the same call (what a delete would orphan).
    expect(
      output,
      contains('- dev — toolchains: node — used by: prj_1, prj_2'),
    );
    // A preset no project references carries no used-by line.
    expect(output, contains('- bare (empty — no picks)'));
    expect(output, isNot(contains('used by: bare')));
  });

  test('orb_presets create posts the flat fields and renders the stored '
      'row (issue #863)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 201;
    bridge.body = {
      'name': 'dev',
      'toolchains': ['node'],
      'services': ['postgres'],
      'packages': ['build-essential'],
      'sources': <String>[],
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {
        'action': 'create',
        'name': 'dev',
        'toolchains': ['node'],
        'services': ['postgres'],
        'packages': ['build-essential'],
      },
      bridge: bridge,
      scenario: 'orb_presets create',
    );

    // The request: the endpoint, the flat per-action fields as given, and
    // the caller's own session (the #819 guard's fact).
    expect(bridge.requests, hasLength(1));
    final sent = jsonDecode(bridge.requests.single) as Map<String, Object?>;
    expect(sent['name'], 'dev');
    expect(sent['toolchains'], ['node']);
    expect(sent['services'], ['postgres']);
    expect(sent['packages'], ['build-essential']);
    expect(sent['session'], 'ses_test');
    // The answer renders the stored row: the descriptor is stored, the
    // picks named, and the lazy build named (create never builds).
    expect(output, contains('Image preset "dev" created'));
    expect(output, contains('Toolchains: node'));
    expect(output, contains('Services: postgres'));
    expect(output, contains('Packages: build-essential'));
    expect(output, contains('never builds'));
  });

  test('orb_presets create needs a name (issue #863)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'create'},
      bridge: bridge,
      scenario: 'orb_presets create without a name',
    );

    expect(output, contains('needs a "name"'));
    // The tool answers locally: no request reached the bridge.
    expect(bridge.requests, isEmpty);
  });

  test('orb_presets edit posts PUT and renders the replaced row '
      '(issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 200;
    bridge.body = {
      'name': 'dev',
      'toolchains': ['flutter'],
      'services': <String>[],
      'packages': <String>[],
      'sources': <String>[],
    };

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {
        'action': 'edit',
        'name': 'dev',
        'toolchains': ['flutter'],
      },
      bridge: bridge,
      scenario: 'orb_presets edit',
    );

    // The request: the same presets path over PUT (the method is part of
    // the route), the full replacement fields as given, and the caller's
    // own session (the #819 guard's fact).
    expect(bridge.requests, hasLength(1));
    expect(bridge.requestMethods, ['PUT']);
    final sent = jsonDecode(bridge.requests.single) as Map<String, Object?>;
    expect(sent['name'], 'dev');
    expect(sent['toolchains'], ['flutter']);
    expect(sent['session'], 'ses_test');
    // The answer renders the replaced row: the descriptor is replaced in
    // full (the name the immutable reference key — no rename), the picks
    // named, and the lazy build named: an edit never builds, and running
    // orbs keep their image.
    expect(output, contains('Image preset "dev" edited'));
    expect(output, contains('Toolchains: flutter'));
    expect(output, contains('never renames'));
    expect(output, contains('never builds'));
  });

  test('orb_presets edit needs a name (issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'edit'},
      bridge: bridge,
      scenario: 'orb_presets edit without a name',
    );

    expect(output, contains('needs a "name"'));
    // The tool answers locally: no request reached the bridge.
    expect(bridge.requests, isEmpty);
  });

  test('orb_presets edit of an unknown name is refused and never creates '
      '(issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    // The bridge's named 404: the tier does not carry the name — edit
    // resolves by name, it never creates.
    bridge.status = 404;
    bridge.body = {'error': 'preset_not_found', 'name': 'gone'};

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {
        'action': 'edit',
        'name': 'gone',
        'toolchains': ['node'],
      },
      bridge: bridge,
      scenario: 'orb_presets edit unknown name',
    );

    expect(output, contains('preset_not_found'));
    expect(output, contains('"gone"'));
    // One request, the PUT over the presets path: the refusal is the
    // bridge's — the tool never falls back to a create, so the tier stays
    // exactly as it was.
    expect(bridge.requests, hasLength(1));
    expect(bridge.requestMethods, ['PUT']);
  });

  test('orb_presets delete posts DELETE and renders (issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;
    bridge.status = 200;
    bridge.body = {'name': 'dev', 'usedBy': <String>[]};

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'delete', 'name': 'dev'},
      bridge: bridge,
      scenario: 'orb_presets delete',
    );

    // The request: the same presets path over DELETE, the name and the
    // caller's own session (the #819 guard's fact).
    expect(bridge.requests, hasLength(1));
    expect(bridge.requestMethods, ['DELETE']);
    final sent = jsonDecode(bridge.requests.single) as Map<String, Object?>;
    expect(sent['name'], 'dev');
    expect(sent['session'], 'ses_test');
    // The answer renders the deletion; unreferenced, it carries no warning.
    expect(output, contains('Image preset "dev" deleted'));
    expect(output, isNot(contains('Warning')));
  });

  test(
    'orb_presets delete while referenced warns usedBy (issue #864)',
    () async {
      final nodeAvailable = await Process.run('node', [
        '--version',
      ]).then((r) => r.exitCode == 0, onError: (_) => false);
      if (!nodeAvailable) {
        markTestSkipped('node not found on PATH');
        return;
      }

      final bridge = _FakeBridge();
      addTearDown(bridge.dispose);
      await bridge.server;
      // The delete succeeded while referenced: the answer carries the
      // projects whose image default named the preset.
      bridge.status = 200;
      bridge.body = {
        'name': 'dev',
        'usedBy': ['prj_1', 'prj_2'],
      };

      final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
      final output = await _runPluginTool(
        source: source,
        tool: 'orb_presets',
        args: {'action': 'delete', 'name': 'dev'},
        bridge: bridge,
        scenario: 'orb_presets delete referenced',
      );

      expect(output, contains('Image preset "dev" deleted'));
      // The warning: the referencing projects are named, and the fallout
      // named with them — their defaults now name a deleted preset, so a
      // spawn that names no image falls back to it and refuses.
      expect(output, contains('Warning'));
      expect(output, contains('prj_1, prj_2'));
      expect(output, contains('preset_not_found'));
    },
  );

  test('orb_presets delete needs a name (issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    final output = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'delete'},
      bridge: bridge,
      scenario: 'orb_presets delete without a name',
    );

    expect(output, contains('needs a "name"'));
    // The tool answers locally: no request reached the bridge.
    expect(bridge.requests, isEmpty);
  });

  test('orb_presets renders the family\'s named errors (issue #863)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;

    // The taken name (409): the name is the globally unique reference key —
    // the answer names it and the recovery path (another name, or reuse).
    final taken = _FakeBridge();
    addTearDown(taken.dispose);
    await taken.server;
    taken.status = 409;
    taken.body = {'error': 'preset_name_taken', 'name': 'dev'};
    final takenOutput = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'create', 'name': 'dev'},
      bridge: taken,
      scenario: 'orb_presets name taken',
    );
    expect(takenOutput, contains('preset_name_taken'));
    expect(takenOutput, contains('"dev"'));
    expect(takenOutput, contains('globally unique'));

    // The invalid descriptor (400): the bridge's reason renders verbatim.
    final invalid = _FakeBridge();
    addTearDown(invalid.dispose);
    await invalid.server;
    invalid.status = 400;
    invalid.body = {
      'error': 'invalid_preset',
      'details': 'the "base" prefix is reserved for the base tag',
    };
    final invalidOutput = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'create', 'name': 'base-dev'},
      bridge: invalid,
      scenario: 'orb_presets invalid',
    );
    expect(invalidOutput, contains('invalid_preset'));
    expect(invalidOutput, contains('reserved for the base tag'));

    // The catalogue-unknown pick (400): the pick is named, and the answer
    // points at the catalogue the list action answers.
    final unknown = _FakeBridge();
    addTearDown(unknown.dispose);
    await unknown.server;
    unknown.status = 400;
    unknown.body = {
      'error': 'toolchain_unknown',
      'pick': 'python',
      'details': 'the catalogue carries no "python"',
    };
    final unknownOutput = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {
        'action': 'create',
        'name': 'dev',
        'toolchains': ['python'],
      },
      bridge: unknown,
      scenario: 'orb_presets unknown pick',
    );
    expect(unknownOutput, contains('toolchain_unknown'));
    expect(unknownOutput, contains('python'));
    expect(unknownOutput, contains('list'));

    // The missing preset (404): the family's named 404 renders too (the
    // edit/delete surface raises it — the ladder carries it once).
    final missing = _FakeBridge();
    addTearDown(missing.dispose);
    await missing.server;
    missing.status = 404;
    missing.body = {'error': 'preset_not_found', 'name': 'gone'};
    final missingOutput = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'create', 'name': 'gone'},
      bridge: missing,
      scenario: 'orb_presets not found',
    );
    expect(missingOutput, contains('preset_not_found'));
    expect(missingOutput, contains('"gone"'));
  });

  test(
    'orb_presets renders the bridge\'s host-only refusal (issue #863)',
    () async {
      final nodeAvailable = await Process.run('node', [
        '--version',
      ]).then((r) => r.exitCode == 0, onError: (_) => false);
      if (!nodeAvailable) {
        markTestSkipped('node not found on PATH');
        return;
      }

      // The bridge's 403 refusal (an orb-hosted caller): the tool renders the
      // canonical steer the body carries — identity, task, host contact — and
      // never touches the tier. The list action refuses on the tier read,
      // before the catalogue read runs (fail-fast on the boundary).
      final bridge = _FakeBridge();
      addTearDown(bridge.dispose);
      await bridge.server;
      bridge.status = 403;
      bridge.body = {
        'error': 'orb_host_only',
        'tool': 'orb_presets',
        'details':
            'You are the dispatched orb — this task is yours: do it here, on '
            'your contract branch (commit and push; a post-commit hook '
            'pushes). orb_presets is host-only — an orb does not manage orbs. '
            'To reach your host: orb_notify (mid-task flags to the calling '
            'session), or your question tool.',
      };

      final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
      final createOutput = await _runPluginTool(
        source: source,
        tool: 'orb_presets',
        args: {'action': 'create', 'name': 'dev'},
        bridge: bridge,
        scenario: 'orb_presets host-only create',
      );
      expect(createOutput, contains('Refused (orb_host_only)'));
      expect(createOutput, contains('You are the dispatched orb'));
      expect(createOutput, contains('this task is yours'));
      expect(createOutput, contains('orb_notify'));

      final listOutput = await _runPluginTool(
        source: source,
        tool: 'orb_presets',
        args: {'action': 'list'},
        bridge: bridge,
        scenario: 'orb_presets host-only list',
      );
      expect(listOutput, contains('Refused (orb_host_only)'));
      expect(listOutput, contains('You are the dispatched orb'));

      // Issue #864: the edit and delete actions ride the same boundary —
      // an orb-hosted caller is refused before the tier is touched.
      final editOutput = await _runPluginTool(
        source: source,
        tool: 'orb_presets',
        args: {'action': 'edit', 'name': 'dev'},
        bridge: bridge,
        scenario: 'orb_presets host-only edit',
      );
      expect(editOutput, contains('Refused (orb_host_only)'));
      expect(editOutput, contains('You are the dispatched orb'));

      final deleteOutput = await _runPluginTool(
        source: source,
        tool: 'orb_presets',
        args: {'action': 'delete', 'name': 'dev'},
        bridge: bridge,
        scenario: 'orb_presets host-only delete',
      );
      expect(deleteOutput, contains('Refused (orb_host_only)'));
      expect(deleteOutput, contains('You are the dispatched orb'));

      // Four requests ran — one per call (the refused list's fail-fast
      // tier read, the edit, the delete): every one refused at the
      // boundary, none reached the tier's work, and the refused list
      // never reached the catalogue endpoint.
      expect(bridge.requestUris, hasLength(4));
      expect(
        bridge.requestUris.every((uri) => uri.path == '/api/orb/presets'),
        isTrue,
      );
      expect(bridge.requestMethods, ['POST', 'GET', 'PUT', 'DELETE']);
    },
  );

  test('orb_presets refuses an unknown action and names all four '
      '(issue #864)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);
    await bridge.server;

    final source = OrbAgentTools.files['opencodebridge_orbs.ts']!;
    // Issue #864: edit and delete are implemented — an unknown action is
    // refused by name, listing the four the tool carries.
    final bogus = await _runPluginTool(
      source: source,
      tool: 'orb_presets',
      args: {'action': 'bogus'},
      bridge: bridge,
      scenario: 'orb_presets unknown action',
    );
    expect(bogus, contains('unknown action'));
    expect(bogus, contains('list'));
    expect(bogus, contains('create'));
    expect(bogus, contains('edit'));
    expect(bogus, contains('delete'));
    // No request reached the bridge: the tool answers locally.
    expect(bridge.requests, isEmpty);
  });

  test('the orb_presets tool registers with the issue #863 schema '
      '(issue #863)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    // The schema dump: the registered tool's input schema, as JSON (the
    // same driver shape the #672 schema test uses).
    final dir = await Directory.systemTemp.createTemp('orb-plugin-presets');
    try {
      final pluginFile = File('${dir.path}/opencodebridge_orbs.mjs')
        ..writeAsStringSync(OrbAgentTools.files['opencodebridge_orbs.ts']!);
      final driverFile = File('${dir.path}/driver.mjs')
        ..writeAsStringSync('''
import plugin from ${jsonEncode(Uri.file(pluginFile.path).toString())}

const tools = {}
const ctx = { tool: { transform: (cb) => cb({ add: (tool) => { tools[tool.name] = tool } }) } }
await plugin.setup(ctx)
const tool = tools["orb_presets"]
if (!tool) throw new Error('the plugin did not register orb_presets')
process.stdout.write(JSON.stringify(tool.input))
''');
      final result = await Process.run(
        'node',
        [driverFile.path],
        environment: {
          'PATH': Platform.environment['PATH'] ?? '',
          'HOME': dir.path,
          // Issue #819: neutralize the sandbox's leaked orb marker (the
          // environment-leak family, AGENTS.md) — the schema dump reads the
          // HOST-side surface (orb_presets is host-only).
          'ORB_ID': '',
        },
      ).timeout(const Duration(seconds: 60));
      expect(result.exitCode, 0, reason: 'node stderr: ${result.stderr}');
      final input = jsonDecode(result.stdout as String) as Map<String, Object?>;

      // The required action (all four — list/create/edit/delete, issue
      // #864) and the flat per-action fields.
      expect(input['required'], ['action']);
      final props = input['properties']! as Map<String, Object?>;
      expect(
        props.keys,
        containsAll([
          'action',
          'name',
          'toolchains',
          'services',
          'packages',
          'sources',
        ]),
      );
      final action = props['action']! as Map<String, Object?>;
      expect(action['type'], 'string');
      expect(action['enum'], ['list', 'create', 'edit', 'delete']);
      expect((props['name']! as Map<String, Object?>)['type'], 'string');
      for (final field in const [
        'toolchains',
        'services',
        'packages',
        'sources',
      ]) {
        expect(
          (props[field]! as Map<String, Object?>)['type'],
          'array',
          reason: '$field is a flat list field',
        );
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('the messaging tools register with the issue #672 schemas '
      '(issue #672)', () async {
    final nodeAvailable = await Process.run('node', [
      '--version',
    ]).then((r) => r.exitCode == 0, onError: (_) => false);
    if (!nodeAvailable) {
      markTestSkipped('node not found on PATH');
      return;
    }

    // The schema dump: every registered tool's name + input schema, as JSON
    // (the driver prints what the registry would hand the model).
    final dir = await Directory.systemTemp.createTemp('orb-plugin-schema');
    try {
      final pluginFile = File('${dir.path}/opencodebridge_orbs.mjs')
        ..writeAsStringSync(OrbAgentTools.files['opencodebridge_orbs.ts']!);
      final driverFile = File('${dir.path}/driver.mjs')
        ..writeAsStringSync('''
import plugin from ${jsonEncode(Uri.file(pluginFile.path).toString())}

const tools = {}
const ctx = { tool: { transform: (cb) => cb({ add: (tool) => { tools[tool.name] = tool } }) } }
await plugin.setup(ctx)
const shapes = {}
for (const name of ["orb_message", "orb_notify"]) {
  const tool = tools[name]
  if (!tool) throw new Error('the plugin did not register ' + name)
  shapes[name] = tool.input
}
process.stdout.write(JSON.stringify(shapes))
''');
      final result = await Process.run(
        'node',
        [driverFile.path],
        environment: {
          'PATH': Platform.environment['PATH'] ?? '',
          'HOME': dir.path,
          // Issue #819: neutralize the sandbox's leaked orb marker (the
          // environment-leak family, AGENTS.md) — the schema dump reads the
          // HOST-side surface (orb_message is host-only).
          'ORB_ID': '',
        },
      ).timeout(const Duration(seconds: 60));
      expect(result.exitCode, 0, reason: 'node stderr: ${result.stderr}');
      final shapes =
          jsonDecode(result.stdout as String) as Map<String, Object?>;

      // orb_message: orb_session + text, both required.
      final message = shapes['orb_message']! as Map<String, Object?>;
      final messageProps = message['properties']! as Map<String, Object?>;
      expect(messageProps.keys, containsAll(['orb_session', 'text']));
      expect(message['required'], ['orb_session', 'text']);
      expect(
        (messageProps['orb_session']! as Map<String, Object?>)['type'],
        'string',
      );
      expect((messageProps['text']! as Map<String, Object?>)['type'], 'string');

      // orb_notify: message, required.
      final notify = shapes['orb_notify']! as Map<String, Object?>;
      final notifyProps = notify['properties']! as Map<String, Object?>;
      expect(notifyProps.keys, ['message']);
      expect(notify['required'], ['message']);
      expect(
        (notifyProps['message']! as Map<String, Object?>)['type'],
        'string',
      );
    } finally {
      await dir.delete(recursive: true);
    }
  });

  // Issue #624 (spec #625, finding H1): the digest guard for the plugin's
  // `previousDigests` map, pinned from the test side — the #612
  // app_info_test.dart shape. The check itself (tool/check_plugin_digests.dart,
  // wired into CI's analyze job) re-derives every entry from its named git
  // reference through the SHARED transform (tool/plugin_digests.dart) — the
  // same parse/newline rule `materialize`/`_digestOf` apply. These tests pin
  // the rule and the transform's contract, not git access: a deliberately
  // wrong (source-convention, leading-newline) digest is detected; the correct
  // runtime-convention digest passes.

  /// A synthetic `.dart` source carrying one `_spawnPlugin` literal with the
  /// body [body] (the transform reads the literal, not the file's shape).
  String pluginSource(String body) =>
      '''
abstract class Fake {
  static const String _spawnPlugin = r\'\'\'
$body\'\'\'';
}
''';

  test(
    'the digest transform detects the source-span convention (issue #624)',
    () {
      // The #598 failure mode, reproduced: a digest computed over the SOURCE
      // SPAN (the literal with its leading newline) matches no install — no
      // materialized file ever carries that leading newline. The transform
      // must strip it, so the span digest and the runtime digest differ and
      // the runtime one is the one `materialize` writes.
      const body = 'import fs from "fs"\nconsole.log(1)\n';
      final source = pluginSource(body);
      final runtime = pluginRuntimeValue(source)!;
      expect(runtime, body, reason: 'the runtime value is the literal body');
      expect(
        runtime.startsWith('\n'),
        isFalse,
        reason: 'Dart discards the newline after the opening delimiter',
      );
      // The span digest (leading newline kept) is a DIFFERENT digest — the
      // check must never accept it as the entry's value.
      final spanDigest = digestOf('\n$body');
      expect(
        pluginRuntimeDigest(source),
        isNot(spanDigest),
        reason: 'the source-span digest is not the runtime digest',
      );
      // And the runtime digest equals the digest of the bytes materialize
      // writes (the _digestOf convention over the runtime value).
      expect(pluginRuntimeDigest(source), digestOf(body));
    },
  );

  test('the digest transform passes the correct runtime-convention digest '
      '(issue #624)', () {
    // The positive direction: the runtime value of a literal is hashed
    // whole (UTF-8, no leading newline), so the entry's digest is exactly
    // the digest of the value materialize writes.
    const body = 'import fs from "fs"\nexport default {}\n';
    final source = pluginSource(body);
    expect(pluginRuntimeDigest(source), digestOf(body));
    // A literal whose body already starts with a code unit (no leading
    // newline to discard) is unchanged by the transform.
    const body2 = 'const x = 1\n';
    expect(pluginRuntimeValue(pluginSource(body2)), body2);
  });

  test('the digest transform fails loudly on a source without the literal '
      '(issue #624)', () {
    // A wrong path or an older file shape carries no `_spawnPlugin`
    // literal: the transform returns null so the caller fails with a named
    // reason — never a silent pass over an empty digest.
    expect(pluginRuntimeValue('no literal here'), isNull);
    // A doc comment's triple quotes must not be mistaken for the literal:
    // the transform anchors on the `_spawnPlugin = ` assignment.
    expect(
      pluginRuntimeValue(
        "/// a doc comment with ''' quotes\n"
        "abstract class X {\n"
        "  static const String _spawnPlugin = r'''\n"
        "import fs from \"fs\"\n"
        "''';\n"
        "}\n",
      ),
      'import fs from "fs"\n',
    );
  });

  test(
    'the previousDigests set carries no source-span outlier (issue #624)',
    () {
      // The #598 residue: be9158c0… was the SOURCE-SPAN digest of the
      // pre-#588 plugin (32b0e7f~1) — the runtime twin a6f9578f… (added by
      // #616) is the one installs actually hold. No install ever holds
      // source-span bytes, so the outlier is inert; it must be gone (the
      // guard's first run surfaces it for cleanup).
      const outlier =
          'be9158c067d964de55d37b2908f00ce1c9b4ab09f80808e2930b691be1b7896f';
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          outlier,
        ),
        isNot(isTrue),
        reason:
            'the #598 source-span outlier must not remain in previousDigests '
            '(its runtime twin a6f9578f… is the recognized stale copy)',
      );
      // The runtime twin stays (the #615 repair): the pre-#588 installs
      // refresh on it.
      expect(
        OrbAgentTools.previousDigests['opencodebridge_orbs.ts']?.contains(
          'a6f9578f432c58ebd5862b87e9784fae265f842de069bcd9ff9cae972ba63182',
        ),
        isTrue,
        reason: 'the pre-#588 runtime digest (32b0e7f~1) stays recognized',
      );
    },
  );

  test('every certifiable previousDigests entry re-derives from its named git '
      'reference under the runtime convention (issue #624)', () {
    // The check's core rule, from the test side: each entry that names a
    // git reference must equal the runtime digest of the plugin literal at
    // that reference. The unverifiable entry (#352 branch point — bytes no
    // commit in the clone reproduces) is exempt in the CHECK (it skips that
    // digest by name, tool/check_plugin_digests.dart kUnverifiableDigest)
    // and is a BARE digest in the runtime map here: a marked entry could
    // never match a real install's on-disk digest, which is the #352
    // freeze class the ticket guards (issue #625 review fix F4).
    final digests = OrbAgentTools.previousDigests['opencodebridge_orbs.ts']!;
    var certifiedCount = 0;
    for (final entry in digests) {
      if (entry == kUnverifiableDigest) continue;
      certifiedCount++;
      // The named refs are resolved by the check (tool/check_plugin_digests.dart)
      // through git; here we pin the invariant the check enforces: the
      // current embedded value's digest is NOT in the set, and every
      // certifiable entry is a 64-hex-char sha256 (no empty/malformed
      // value slips through as a silent pass).
      expect(
        entry,
        matches(RegExp(r'^[0-9a-f]{64}$')),
        reason: 'every certifiable entry is a sha256 hex digest',
      );
    }
    expect(
      certifiedCount,
      greaterThanOrEqualTo(10),
      reason: 'the set keeps its historical entries',
    );
    // The unverifiable digest stays in the set as a bare digest — a real
    // install holding the #352 branch point's bytes refreshes on it — and
    // the runtime map carries no `unverifiable:` marker at all (the marker
    // prefix is dead at runtime; the knowledge lives in the check).
    expect(
      digests.contains(kUnverifiableDigest),
      isTrue,
      reason: 'the #352 branch point digest stays recognized (bare)',
    );
    expect(
      digests.any((d) => d.contains(':')),
      isFalse,
      reason: 'no marked entry survives in the runtime map (F4)',
    );
    expect(
      digests.contains(
        digestOf(OrbAgentTools.files['opencodebridge_orbs.ts']!),
      ),
      isNot(isTrue),
      reason: 'the current embedded value\'s digest is not in the set',
    );
  });
}
