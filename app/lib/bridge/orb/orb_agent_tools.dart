import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../core/host/host_path_join.dart';
import '../../core/host/host_platform_adapter.dart';
import '../../core/host/host_platform_adapter_selector.dart';

/// The spawn surface's global opencode agent tools (issue #99, spec §8.1):
/// the TypeScript file behind `orb_spawn` and `orb_wait`, embedded in the
/// binary and materialized into the global plugins dir
/// `~/.config/opencode/plugins/` at bridge startup — the same "app-owned
/// files" pattern as the orb build context (§5.2), with the plugin's own
/// refresh contract (see [materialize], issue #141).
///
/// opencode v2 loads agent tools through **plugins** (a file exporting
/// `{ id, setup }` whose `setup` registers tools through
/// `ctx.tool.transform`); the v1 `tools/` file convention it replaced is not
/// loaded by v2 servers (verified against opencode v2.1.4), so the surface is
/// one small dependency-free plugin, not per-tool `tool()` files.
///
/// Global placement is the point: nothing is committed to any repo, and
/// every orb's opencode inherits the plugin through the host config copied at
/// every start (§6.2). Issue #819: inside an orb the plugin registers the
/// **host-contact surface only** (`orb_notify`) — an orb's agent does not
/// manage orbs, it keeps contacting its host; the host keeps the full
/// surface. The policy is the complementary layer: the bridge refuses the
/// forbidden tools for an orb-hosted caller at runtime regardless (403
/// `orb_host_only`), so a stale plugin copy cannot resurrect them. The tools
/// call only the bridge's HTTP API (§8.1: never docker): from the host that
/// is `http://127.0.0.1:<bridge-port>`; from inside an orb the tools read the
/// `bridgeUrl` the bridge writes into the container-local config at every
/// copy (`http://host.docker.internal:<port>`, §6.2/§8.5).
abstract class OrbAgentTools {
  /// The plugin dir name inside the opencode config dir (opencode v2's
  /// auto-discovered global plugins location).
  static const String pluginDirName = 'plugins';

  /// The global plugins dir, `~/.config/opencode/plugins/` — inherited by
  /// every orb through the config copy. [host] is the host-platform adapter
  /// (issue #537) the home resolves through; when absent, the ambient
  /// adapter (issue #605, the #596 pattern) — never the raw `$HOME` env
  /// read.
  static Directory hostDir([HostPlatformAdapter? host]) => Directory(
    joinUnderHome(
      (host ?? hostPlatformAdapter()).homeDirectory,
      '.config/opencode/$pluginDirName',
    ),
  );

  /// The plugin sources, keyed by file name.
  static const Map<String, String> files = {
    'opencodebridge_orbs.ts': _spawnPlugin,
  };

  /// The SHA-256 hex digests of the bytes of **every previous embedded
  /// version** of each plugin file, keyed by file name (issue #141). A file
  /// on disk matching one of these byte-for-byte is a stale copy of a past
  /// materialization the user never touched — [materialize] refreshes it.
  ///
  /// The digests (not the old sources) travel in the binary: enough to
  /// recognize a stale copy, nothing to ship. Add the digest of the version
  /// you are replacing in every commit that edits [files]: the digest of a
  /// committed version is `sha256` over the file's UTF-8 bytes, computable
  /// from `OrbAgentTools.files` at that commit.
  static const Map<String, Set<String>> previousDigests = {
    'opencodebridge_orbs.ts': {
      // 5c1e71a (#116): the first spawn surface (orb_spawn / orb_wait).
      'bf90b21445ed3fb7620f4ab0415fb34eb3647652acf9716a601a0496c7a6d3bd',
      // b5816f9 (#119): targeting, seed, the spawn-tree controls.
      'c15fe3b8cf7f13c6a732db5eb9fac81598f3b2162b9fb8e403b1e4a076bca4f8',
      // 32ba4bd (#143): spawn dedup and the bounded blocking wait.
      '11e7ed02129156d42fe69cd3c4dd4d03bbd81d4ec64e2f73a0c73a51431319dc',
      // 8fb5c3f (#151): dispatch identity by raw text and caller.
      '2ae304dec4069537e38e58c9e878514d0cd5596e2699af2e19dd38a7835977e9',
      // 1d0629e (#149): the no_shell refusal and the refused-task answer.
      'badb87680f080459dfeffc3839128c3334883859ac059ff12a7c7d0aade2ec26',
      // acbc8d7 (#169/#170): async-by-default spawn, the bounded orb_wait.
      // The version every install holds when #141's fix ships.
      '6f6f7f6c1b62fc3d083eb1e5fe840f5646393a2cd9f6590d16d402dbed1af2e0',
      // 5bdd8c5 (#174): the direct-tool (non-Code-Mode) registrations. The
      // bytes every #174-era install materialized (the digest #354's branch
      // recorded for this version was miscomputed — see the #351 merge note).
      '58872b1d3aaeda688746c42dc583b9bb1ad6c2ba07969358c727ec93f9878281',
      // 8a29af6 (#354): the spawn answer lists the sandbox toolchain.
      'bcfda267b5fc28455e7942aaef34ec764fb19d6575571b31175d19e80c54b218',
      // c795196 (#351): the busy-orb refusal (a second task is refused, not
      // stacked). The version every install holds when the one branch
      // contract (#353) ships.
      '8ff9503b181fd649f05ca88a246f774499b24631af0948d877d014ffd22d2235',
      // The #352 branch point: the busy-orb refusal as the push-verification
      // change (#352) shipped from it — kept in the union so an install
      // holding that exact version also refreshes (#352). The digest was
      // computed from a t352-branch state the squash merge (fd8d324)
      // absorbed — no commit in the clone reproduces the bytes, so no
      // reference can certify them (forensics live in
      // tool/check_plugin_digests.dart, kUnverifiableDigest, which skips
      // this digest by name, printed — never silently). The entry stays a
      // BARE digest: a prefixed marker here could never match a real
      // install's on-disk digest (the #352 freeze class this ticket guards).
      '61460da818441d5f866993f4fc7708967e5478d38c315ec54237e668ac524e70',
      // 72b22e1~1 (#495): the model-unavailable settle gains its
      // recovery-path render line. The version every install holds before
      // this change.
      '8d5dc90a80a2892592bd70fa8ed1559fc0c34321fc407977c29851f8661557d2',
      // The #588-era entry be9158c0… (computed over the pre-#588 plugin's
      // SOURCE SPAN — the leading newline included — by #598) was removed by
      // issue #624: no install ever holds source-span bytes, so it was inert;
      // the runtime-convention digest a6f9578f… below (added by #616) is the
      // one pre-#588 installs actually hold and must refresh on.
      // 32b0e7f~1 (#615): the pre-#588 plugin's runtime value (parsed,
      // no leading newline) — the bytes pre-#588 bridges materialized;
      // installs holding it must refresh.
      'a6f9578f432c58ebd5862b87e9784fae265f842de069bcd9ff9cae972ba63182',
      // 8d38ef4~1 (#613): the orb_answer_question tool (Part 2 of #587).
      // The version every install holds before this change.
      '4ed6830d0f42765de2e41d602fc89e817eb19329e3d75846d29080809c3b47b5',
      // 8d38ef4 (#613): the orb_answer_question tool as it shipped (the
      // version every install holds before the #672 messaging tools). The
      // bytes are the ones 8d38ef4 introduced — the literal is untouched
      // by the commits between it and this change (only previousDigests
      // itself moved), so the ref certifies them.
      '18fc8c21aa76e7409bd96e2e423bfe2cd2c40a9cbabd99f5c0725d4381364ddc',
      // 0010ee8 (#726): the plugin as this change's base (origin/main)
      // ships it — the #672-era orb_message / orb_notify version the
      // orb_sessions tool replaces. The literal is untouched by the commits
      // between 8d38ef4 and this base, so 8d38ef4's ref certifies the same
      // bytes; this entry names the version every install holds before the
      // orb_sessions tool lands.
      '3e58b43294eb0eecd9ed817bb76368a7572e02965e3d1c6f3a6246645d80add1',
      // 1264730 (#819): the plugin as origin/main ships it — the #726-era
      // full surface (the nine tools, orb_sessions included). The version
      // every install holds before this change's in-orb tool policy: inside
      // an orb the plugin now registers the host-contact surface only
      // (orb_notify), and the bridge refuses the forbidden tools for an
      // orb-hosted caller at runtime regardless (issue #819).
      'ebcdcad9248ddb97a719585a5c0d2fdf4486562984a82de6516540660e11e323',
      // c165d3d (#863): the plugin as this change's base ships it — the
      // #819-era surface (the nine tools, the in-orb host-contact-only
      // policy). The version every install holds before the orb_presets
      // tool lands.
      'a96025b85b00bedece7ff992742c99ca4ae72c425b784d726a56ef61114c5698',
      // 15f2fe3 (#853): the plugin as this change's base ships it — the
      // #863-era surface (the ten tools, orb_presets included), as the
      // spec/846-orb-image-presets integration branch merges it. The
      // version every install holds before the orb_spawn image parameter
      // lands.
      '82d42d03b69f1a8b3d04bb7b23a780b916343852785b2ec1764534992821f698',
      // 463d87b (#856): the plugin as this change's base ships it — the
      // #853-era surface (the orb_spawn image parameter included), as the
      // spec/846-orb-image-presets integration branch merges it. The
      // version every install holds before the image-default fallback
      // lands.
      'c3b6c33d34cc91467a443cd03262c07e49c3cde1132cec384c68b962d8431ca1',
      // beeb3e8 (#864): the plugin as this change's base ships it — the
      // #856-era surface (the ten tools, orb_presets' list/create and the
      // orb_spawn image-default fallback included), as the
      // spec/846-orb-image-presets integration branch merges it. The
      // version every install holds before the orb_presets edit/delete
      // actions land.
      '026c7cca328a875ee66e02c5134535a40d53c7c0f4953ca4acb6cc36a5cecc0f',
      // 02841c4 (#880): the plugin as this change's base ships it — the
      // #864-era surface (the ten tools, orb_presets' edit/delete included),
      // as the spec/846-orb-image-presets integration branch merges it. The
      // version every install holds before the image_required refusal
      // renders.
      '85c655c0d68d9024faea4a388eba5d12f21e4ee798f0f09b969c37200c35577c',
    },
  };

  /// Materialize the embedded plugin into [into] (the global plugins dir,
  /// [hostDir], by default). Safe to call at every startup. Three classes of
  /// on-disk state (issue #141):
  ///
  /// - **missing** — write the embedded copy.
  /// - **byte-identical to a previous materialization** (its digest is in
  ///   [previousDigests]) — refresh it in place to the embedded copy. The
  ///   former blanket create-if-missing froze the fix out of every existing
  ///   install exactly like #145's frozen entrypoint: a machine holding the
  ///   stale plugin never received the Code Mode opt-out.
  /// - **anything else** — the user's copy (a tuning, or a file they wrote):
  ///   left untouched, the on-disk copy wins. Reset = delete the file, the
  ///   next startup re-materializes it.
  ///
  /// A copy already at the embedded bytes is not rewritten (no churn).
  static Future<void> materialize({
    Directory? into,
    HostPlatformAdapter? host,
  }) async {
    final dir = into ?? hostDir(host);
    await dir.create(recursive: true);
    for (final entry in files.entries) {
      final file = File(joinUnderHome(dir.path, entry.key));
      if (!file.existsSync()) {
        await file.writeAsString(entry.value);
        continue;
      }
      final onDisk = sha256.convert(file.readAsBytesSync()).toString();
      if (onDisk == _digestOf(entry.value)) continue; // Already current.
      if (previousDigests[entry.key]?.contains(onDisk) ?? false) {
        // A stale, untouched materialization: the app's own old bytes —
        // not a copy the user chose — follow the app.
        await file.writeAsString(entry.value);
      }
      // Otherwise the on-disk copy wins.
    }
  }

  /// The SHA-256 hex digest of an embedded plugin source as written
  /// ([writeAsString]'s UTF-8 bytes).
  static String _digestOf(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  /// One plugin registering the spawn-surface tools (spec §8.2/§8.3/§8.4):
  /// `orb_spawn` wakes-or-creates the targeted orb and dispatches the task
  /// (project never an argument — the tool passes its session id and the
  /// bridge resolves the project from the session row), `orb_wait` blocks
  /// until a dispatched task completes and returns the structured result,
  /// `orb_stop`/`orb_delete`/`orb_export` are the spawn-tree-scoped orb
  /// controls (issue #100 — the bridge scopes every call to the caller's
  /// tree; the human is unrestricted), `orb_answer_question` answers a
  /// pending question form on an orb session through the composite routing
  /// (issue #613, Part 2 of #587 — the notification, Part 1, shipped in
  /// #597), and `orb_message`/`orb_notify` are the orb ↔ host messaging
  /// pair (issue #672): `orb_message` sends a prompt to an existing orb
  /// session of the caller's spawn tree (the composite's `prompt` — resume
  /// a settled orb with its context, steer a running one), `orb_notify`
  /// flags something to the host mid-task from inside an orb (injected into
  /// the calling session — the `handleQuestionAsked` mechanism). Both
  /// orbs and host agents see both tools. `orb_presets` is the
  /// image-preset management tool (issues #863/#864 — spec #846): the
  /// preset tier's `list` (presets with their usedBy, and the catalogue in
  /// one call), `create`, `edit` (a full replacement with no rename) and
  /// `delete` (succeeds while referenced — the answer warns), host-only
  /// like the rest of the management surface. Issue #819's tool
  /// policy: the plugin rides the host config copy (§6.2) into every orb,
  /// but inside an orb it registers the **host-contact surface only**
  /// (`orb_notify`) — an orb's agent does not manage orbs, it keeps
  /// contacting its host; the host registers the full surface. The policy
  /// is the complementary layer: the bridge refuses the forbidden tools for
  /// an orb-hosted caller at runtime regardless (403 `orb_host_only`), so
  /// a stale plugin copy cannot resurrect them.
  static const String _spawnPlugin = r'''
import fs from "fs"
import os from "os"
import path from "path"

// Resolve the bridge's URL (spec §6.2/§8.5): the env override, then the
// `bridgeUrl` the bridge writes into the opencode config at every copy
// (present inside every orb, where localhost is not the host), then the
// host loopback default with the bridge's pinned port.
function bridgeUrl() {
  const override = process.env.OPENCODEBRIDGE_URL
  if (override) return override.replace(/\/+$/, "")
  for (const name of ["opencode.jsonc", "opencode.json"]) {
    try {
      const text = fs.readFileSync(path.join(os.homedir(), ".config", "opencode", name), "utf8")
      const match = text.match(/"bridgeUrl"\s*:\s*"([^"]+)"/)
      if (match) return match[1].replace(/\/+$/, "")
    } catch {}
  }
  return "http://127.0.0.1:48201"
}

function describe(row) {
  const lines = []
  lines.push(`Orb ${row.orbName} (${row.orb}) — task ${row.id}`)
  lines.push(`Status: ${row.status}`)
  // Issue #352: the artifact is the remote-verified value the bridge read from
  // the remote at settle (branch + sha), not the agent's claim. The sha is
  // present once the settle verified the push; a push that never reached the
  // remote settles `push_unverified` and carries the ls-remote evidence in the
  // summary (already rendered below), never a `succeeded` with a phantom tip.
  if (row.sha) lines.push(`Branch: ${row.branch} @ ${row.sha}`)
  else lines.push(`Branch: ${row.branch}`)
  if (Array.isArray(row.toolchain) && row.toolchain.length > 0) {
    // Issue #354: the sandbox image's toolchain, read off the row the
    // bridge stamps from the image definition (the Dockerfile ARGs) at
    // dispatch — the driver decides what can run in an orb without a probe
    // orb. Never a list hardcoded here: an image pin change must move the
    // answer with it.
    lines.push(`Toolchain: ${row.toolchain.join(", ")}`)
  }
  if (row.summary) lines.push("", row.summary)
  if (row.pr) lines.push("", `PR: ${row.pr}`)
  if (row.status === "refused") {
    // Issue #149: the orb exists but its agent cannot execute — nothing ran,
    // and the reason (the boot's own) is the answer.
    lines.push("", "Refused: this orb cannot run commands, so no work happened there.")
  } else if (row.status === "model_unavailable") {
    // Ticket #495: the model the task requested could not be applied to the
    // orb's session, so nothing ran — the summary already carries the cause
    // and the recovery path; name the actionable next step, not a bare fail.
    lines.push("", "Model unavailable: the task was not dispatched. To recover, re-dispatch with a model the orb serves (or wake the orb first, if its service is down).")
  } else if (row.status === "running") {
    lines.push("", `Still running — no need to poll: this session receives a message when the task completes. To check in the same turn, call orb_wait with task_id "${row.id}".`)
  }
  return lines.join("\n")
}

// Issue #819: the bridge's host-only refusal — the caller lives on an orb
// and called a management tool. The bridge carries the canonical
// task-steering reason in `details` (the identity steer — you are the
// dispatched orb, the task is yours — plus the task steer and the
// host-contact steer); render it, with a fallback steer of the same shape
// when the body carries no details.
function hostOnlyRefusal(row) {
  const fallback =
    "You are the dispatched orb — this task is yours: do it here, on your contract branch. " +
    "Orb lifecycle management is host-only; to reach the host use orb_notify or your question tool."
  return "Refused (orb_host_only): " + (row && row.details ? row.details : fallback)
}

// The bridge's structured task row (spec §8.3), rendered for the agent.
const output = { type: "object", properties: { output: { type: "string" } }, required: ["output"] }

// The recent tasks of this session's project (issue #143), newest first: the
// bridge's /api/orb/tasks, asked by the directory the tool runs in. Read after
// a spawn whose transport failed, so the caller learns whether the dispatch
// landed instead of guessing "unreachable". No project -> no tasks. Only this
// session's own dispatches count (issue #147): another session's running task
// is never reported as this one's.
async function recentTasks(directory, session) {
  try {
    const response = await fetch(bridgeUrl() + "/api/orb/tasks", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ directory, session }),
    })
    if (!response.ok) return []
    const row = await response.json()
    const tasks = row && Array.isArray(row.tasks) ? row.tasks : []
    return tasks.slice(0, 5)
  } catch {
    return []
  }
}

// The task text as the bridge receives and dispatches it: the caller's words,
// followed by the bridge's return contract — commit (a post-commit hook pushes
// to the orb's branch), then open the PR (head = the orb's branch, base = the
// branch the clone started from) once the work is done, and end with the PR
// URL. A retry of this exact text is the same dispatch (issue #143/#147: the
// bridge dedups the raw text per calling session).
function fullySpecified(task) {
  return task + "\n\n" +
    "(Orb task: work in this workspace and commit your changes — a post-commit hook pushes them. " +
    "When the whole piece of work is done, open the PR with `gh pr create`. " +
    "One PR per orb, later tasks push to the same branch.)"
}

// The bridge's JSON-body request. Issue #864: the method is a parameter —
// the presets surface rides POST (create), PUT (edit) and DELETE (delete)
// on one path, the method being part of the route; every other caller
// keeps the default POST.
async function post(pathname, body, method) {
  const response = await fetch(bridgeUrl() + pathname, {
    method: method || "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  })
  // Issue #588: keep the raw body text alongside the parsed row. A 2xx
  // answer whose body is not the task record (an empty body, or non-JSON —
  // a proxy page, a truncated response) parses to a null row, and the raw
  // text is the only diagnostic left for what the bridge actually sent.
  const raw = await response.text().catch(() => "")
  let row = null
  if (raw) {
    try {
      row = JSON.parse(raw)
    } catch {
      row = null
    }
  }
  return { ok: response.ok, status: response.status, row, raw }
}

// The bridge's read answer (GET): the same null-row convention as post()
// (issue #588) — a 2xx body that is not JSON parses to null, the raw text
// stays the diagnostic. The preset tool's reads (issue #863) ride it: the
// preset tier and the catalogue are GETs.
async function getJson(pathname) {
  const response = await fetch(bridgeUrl() + pathname)
  const raw = await response.text().catch(() => "")
  let row = null
  if (raw) {
    try {
      row = JSON.parse(raw)
    } catch {
      row = null
    }
  }
  return { ok: response.ok, status: response.status, row, raw }
}

// The preset error ladder (issue #863): the family's named errors render
// with the bridge's reason and the recovery path — the shape every other
// tool's error ladder carries (a named refusal, never a bare code). The
// host-only refusal (issue #819) rides the shared helper: the caller lives
// on an orb, the management surface is host-only.
function presetError(result, action) {
  const row = result.row
  const code = row && row.error ? row.error : "http_" + result.status
  if (code === "orb_host_only") {
    return hostOnlyRefusal(row)
  }
  if (code === "preset_name_taken") {
    return 'Orb presets create refused (preset_name_taken): the name "' + (row.name || "") + '" is taken — the name is the globally unique reference key. Pick another name, or run action "list" to reuse a stored preset.'
  }
  if (code === "invalid_preset") {
    return "Orb presets refused (invalid_preset): " + (row.details || "the descriptor is invalid — the name must be a path-safe lowercase slug and the picks must sit in the right catalogue-kind field") + "."
  }
  if (code === "toolchain_unknown") {
    return 'Orb presets refused (toolchain_unknown): "' + (row.pick || "") + '" is not a catalogue entry — ' + (row.details || "a pick must be a catalogue name") + '. Run action "list" to see every entry an image preset can pick.'
  }
  if (code === "preset_not_found") {
    return 'Orb presets refused (preset_not_found): no image preset "' + (row.name || "") + '" — the tier does not carry it (action "list" lists what it does).'
  }
  return "Orb presets " + action + " failed: " + code + (row && row.details ? " — " + row.details : "")
}

// Issue #588's null-row guard, the preset surface's copy: a 2xx answer
// whose body carries no record is an error answer, never a render crash —
// the raw body (when it carried text) is the diagnostic left.
function presetNullRow(result, action) {
  const detail = result.raw && result.raw.trim() ? " — body: " + result.raw.trim().slice(0, 200) : ""
  return { output: "Orb presets " + action + " failed: the bridge answered HTTP " + result.status + " without a record (the body carried no JSON row)." + detail }
}

export default {
  id: "opencodebridge.spawn",
  async setup(ctx) {
    // Issue #819: an orb's agent must not manage orbs — the management
    // surface (orb_spawn / orb_wait / orb_stop / orb_delete / orb_export /
    // orb_sessions / orb_message / orb_presets) is host-only. Inside an orb
    // (the container's own env marker, ORB_ID — set at container create on
    // every orb, never carried by the host) the plugin registers the
    // host-contact surface only (orb_notify); the question flow rides
    // opencode's native question tool, and the bridge relays it to the
    // host, which answers.
    // The policy is the complementary layer: the bridge refuses the
    // forbidden tools for an orb-hosted caller at runtime regardless (403
    // orb_host_only — the authoritative layer; a stale copy of this plugin
    // can drift, the refusal holds either way).
    const orbHosted = Boolean(process.env.ORB_ID)
    ctx.tool.transform((editor) => {
      const add = (tool) => {
        if (!orbHosted || tool.name === "orb_notify") editor.add(tool)
      }
      add({
        name: "orb_spawn",
        description:
          "Dispatch a task to an orb (the Docker sandbox workspace): wakes the targeted or " +
          "project's single orb, creates one when none exists, or creates the additional orb " +
          "when the given name is not taken yet. Sends the task to its agent and returns the " +
          "task as soon as the dispatch lands — the work runs in the background, and this " +
          "session receives a message when it completes (do not poll; end your turn and the " +
          "completion will wake you). Pass wait: true to hold this call briefly for a quick " +
          "task (the hold is bounded; a still-running task answers as running). The work lands " +
           "on the branch the task names (issue #353, the one branch contract): pass branch for " +
           "a named branch (e.g. a ticket branch) and the orb's git state lives there, its agent " +
           "commits, and the post-commit hook pushes it after every commit — the completion " +
           "report carries exactly that one branch as its artifact. Omit branch and the orb " +
           "falls back to its internal default. The project is not an argument: this session's " +
           "project is used. The answer lists the sandbox image's toolchain (the pinned versions it " +
           "installs, read from the image definition) — check it to decide whether a task can " +
           "run in an orb, without a probe orb.",
        input: {
          type: "object",
          properties: {
            task: { type: "string", description: "Free text given to the orb's agent" },
            model: {
              type: "string",
              description: 'Model as "provider/model" (e.g. "zhipu/glm-4.7"); default = this session\'s model',
            },
            wait: {
              type: "boolean",
              description:
                "Hold the call briefly for a quick task (bounded); default false — the dispatch " +
                "answers immediately and the completion message wakes this session later. A " +
                "retried spawn of the very same task (the identical text from the same session, e.g. after " +
                "a timeout) returns the already-running task — it is not duplicated. A different task " +
                "text on an orb that already runs a task is refused (it is never stacked behind it): " +
                "spawn with a distinct \"orb\" name for parallel work, or wait for the task to finish.",
            },
            orb: {
              type: "string",
              description:
                "Name of the target orb: an existing orb's name wakes-or-uses it; an unused name creates " +
                "that additional orb (fresh clone, fresh branch). Omitted: the project's single orb — when " +
                "several exist the tool refuses and lists them, so retry with an explicit name.",
            },
            seed: {
              type: "string",
              description:
                "Name of an orb to clone from: the new orb's clone starts from the seed's pushed branch tip " +
                "(git state only, read from the remote — the seed may be stopped), and its PR stacks on the " +
                "seed's branch instead of the default branch. Only parameterizes a creation — pass it with a " +
                "new orb name.",
            },
             branch: {
               type: "string",
               description:
                 "The branch the work lands on (issue #353, the one branch contract): the orb's git state " +
                 "lives there, its agent commits, and the post-commit hook pushes it after every commit. The " +
                 "completion report carries exactly this one branch as its artifact. Omitted: the orb's " +
                 "internal default. Parameterizes a creation — an existing (woken) orb keeps its own branch.",
             },
             image: {
               type: "string",
               description:
                 "Name of an image preset (spec #846): the catalogue-composed sandbox image the new orb is " +
                 "created on — built lazily when missing, and its resolved toolchain pins are stamped on the " +
                 "answer. Unknown names are refused (preset_not_found). Parameterizes a creation — a woken " +
                 "orb keeps its own image. Omitted: the project's image default — the preset the project's " +
                 "spawns fall back to — when the project carries one; a project without one is refused " +
                 "(image_required) with the available preset list — there is no implicit fallback image.",
             },
          },
          required: ["task"],
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          let model
          if (args.model) {
            const slash = args.model.indexOf("/")
            if (slash <= 0 || slash === args.model.length - 1) {
              return { output: 'Invalid model "' + args.model + '": expected "provider/model".' }
            }
            model = { providerID: args.model.slice(0, slash), id: args.model.slice(slash + 1) }
          }
          let result
          try {
            result = await post("/api/orb/spawn", {
              task: fullySpecified(args.task),
              model,
              wait: args.wait ?? false,
              orb: args.orb,
              seed: args.seed,
               branch: args.branch,
              image: args.image,
              session: context?.sessionID,
            })
          } catch (e) {
            // The fetch failed (issue #143): a blocking spawn holds the
            // response for the task, which commonly outlives the caller's
            // timeout while the bridge dispatches on. Ask for the project's
            // recent tasks before declaring the bridge unreachable: the
            // dispatch usually landed, and a blind error invites a duplicate
            // retry (the bridge dedups identical running tasks, but the
            // caller should not rely on it).
            const recent = await recentTasks(context?.directory, context?.sessionID)
            if (recent.length > 0) {
              return {
                output:
                  "Orb spawn: the call failed before an answer arrived (" +
                  e +
                  "), but the bridge took the dispatch. Its recent tasks:\n\n" +
                  recent.map((row) => `${row.id} — ${row.orbName} — ${row.status} — ${row.task}`).join("\n") +
                  "\n\nDo not call orb_spawn again for the same task. Use orb_wait with the matching task_id.",
              }
            }
            return { output: "Orb spawn failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
          }
          if (!result.ok) {
            const row = result.row
            const code = row && row.error ? row.error : "http_" + result.status
            if (code === "orb_host_only") {
              // Issue #819: the caller lives on an orb — refused before any
              // dispatch; the answer carries the bridge's task-steering reason.
              return { output: hostOnlyRefusal(row) }
            }
            if (code === "orb_ambiguous") {
              return {
                output:
                  "Several orbs exist in this project: " +
                  (row.orbs || []).join(", ") +
                  '. Retry orb_spawn with the "orb" argument set to one of these names.',
              }
            }
            if (code === "project_unknown") {
              return { output: "Orb spawn refused: this session's project is unknown to the bridge." }
            }
            if (code === "not_running") {
              return { output: "Orb spawn refused: the project's orb is broken. Fix or delete it from the app's Orbs tab." }
            }
            if (code === "no_shell") {
              // Issue #149: the orb exists, but its agent cannot run a
              // command — no commit, no push, no PR can come out of a task
              // dispatched onto it. Say so instead of dispatching.
              return {
                output:
                  "Orb spawn refused (no_shell): no task was dispatched — the orb's agent cannot run a shell " +
                  "command, so it cannot commit, push or open the PR. The boot reported: " +
                  (row.details || "no usable shell") +
                  " Nothing is running there. Do the work in this session instead, or fix the orb (delete and " +
                  "re-create it) from the app's Orbs tab.",
              }
            }
            if (code === "seed_not_found" || code === "seed_not_pushed" || code === "seed_conflict") {
              return { output: "Orb spawn refused (" + code + "): " + (row.details || "see the seed rules, spec §3.3.") }
            }
            if (code === "orb_busy") {
              // Issue #351: the target orb already runs a task. Nothing was
              // stacked — the dispatch was refused up front, and the answer
              // names the busy orb / running task and the positive path.
              return {
                output:
                  "Orb spawn refused (orb_busy): no task was dispatched — the orb is already " +
                  "running a task. " +
                  (row.details || "Wait for the task to complete, or spawn with a distinct \"orb\" name for parallel work.") +
                  " This is not a queue: a second task on the same orb would be serialized, not parallel.",
              }
            }
            if (code === "image_required") {
              // Issue #880 (contract A): the spawn named no image and the
              // project carries no default — refused up front with the
              // tier's available names; nothing was dispatched onto an
              // implicit fallback image.
              return {
                output:
                  "Orb spawn refused (image_required): no task was dispatched — " +
                  (row.details || "Name one via the \"image\" argument, or bind the project's image default from the app's Orbs tab wizard.") +
                  ((row.presets || []).length > 0 ? " Available presets: " + row.presets.join(", ") + "." : ""),
              }
            }
            return { output: "Orb spawn failed: " + code + (result.row && result.row.details ? " — " + result.row.details : "") }
          }
          // Issue #588: a 2xx answer whose body is not the task record (an
          // empty or non-JSON body parses to null) used to crash describe()
          // on "row.orbName" — the answer names the HTTP status and, when
          // the body carried text, that text (the only diagnostic left).
          if (!result.row) {
            const detail =
              result.raw && result.raw.trim()
                ? " — body: " + result.raw.trim().slice(0, 200)
                : ""
            return {
              output:
                "Orb spawn failed: the bridge answered HTTP " +
                result.status +
                " without a task record (the body carried no task row)." +
                detail,
            }
          }
          return { output: describe(result.row) }
        },
      })
      add({
        name: "orb_wait",
        description:
          "Ask once whether an orb task dispatched by orb_spawn has completed, holding " +
          "briefly for it (the hold is bounded): returns the structured result — status, " +
          "summary, the artifacts (branch, PR URL once the work has a PR) — or the task as " +
          "running. Prefer finishing your turn without waiting: the completion message wakes " +
          "this session by itself; call this only when you must answer in the same turn, and " +
          "a running answer means call it again later, not that the bridge is down.",
        input: {
          type: "object",
          properties: {
            task_id: { type: "string", description: 'The task id orb_spawn returned ("task_…")' },
          },
          required: ["task_id"],
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          let result
          try {
            result = await post("/api/orb/wait", { id: args.task_id, session: context?.sessionID })
          } catch (e) {
            return { output: "Orb wait failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
          }
          if (!result.ok) {
            const row = result.row
            const code = row && row.error ? row.error : "http_" + result.status
            if (code === "orb_host_only") {
              // Issue #819: the caller lives on an orb — refused; it monitors
              // no tasks of its own (the completion notification still
              // arrives at the settle).
              return { output: hostOnlyRefusal(row) }
            }
            if (code === "not_found") {
              return { output: 'No orb task "' + args.task_id + '". The bridge persists its tasks — check the id orb_spawn returned.' }
            }
            if (code === "permission_denied") {
              return { output: "Orb wait refused: that task's orb is outside this session's spawn tree." }
            }
            return { output: "Orb wait failed: " + code }
          }
          // Issue #588: same null-row guard as orb_spawn — a 2xx answer with
          // no task record is an error answer, never a describe() crash. The
          // raw body (when it carried text) is surfaced as the diagnostic.
          if (!result.row) {
            const detail =
              result.raw && result.raw.trim()
                ? " — body: " + result.raw.trim().slice(0, 200)
                : ""
            return {
              output:
                "Orb wait failed: the bridge answered HTTP " +
                result.status +
                " without a task record (the body carried no task row)." +
                detail,
            }
          }
          return { output: describe(result.row) }
        },
      })
      // The spawn-tree controls (spec §8.4): stop / delete / export of the
      // orbs inside this session's spawn tree — never another agent's orb,
      // never the orb this session runs inside. The bridge scopes every
      // call; the human's own controls are the app's, not these tools.
      const orbRefInput = {
        type: "object",
        properties: {
          orb: { type: "string", description: "Name of the orb (or its id)" },
          force: { type: "boolean", description: "orb_delete only: override the deletion guard (discard the prototype without committing)" },
        },
        required: ["orb"],
      }
      const control = async (verb, doneWord, pathname, args, context) => {
        let result
        try {
          result = await post(pathname, { orb: args.orb, force: args.force === true, session: context?.sessionID })
        } catch (e) {
          return { output: "Orb " + verb + " failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
        }
        if (!result.ok) {
          const row = result.row
          const code = row && row.error ? row.error : "http_" + result.status
          if (code === "orb_host_only") {
            // Issue #819: the caller lives on an orb — refused before the
            // lifecycle operation; no orb is stopped/deleted/exported.
            return { output: hostOnlyRefusal(row) }
          }
          if (code === "permission_denied") {
            return { output: "Refused: orb \"" + args.orb + "\" is outside this session's spawn tree (an agent controls only the orbs it spawned)." }
          }
          if (code === "deletion_refused") {
            return {
              output:
                "Orb delete refused — uncommitted or unpushed changes: " +
                (row.reasons || []).join("; ") +
                ". Commit and let the push finish, or pass force: true to discard the work deliberately.",
            }
          }
          if (code === "not_found") {
            return { output: 'No orb "' + args.orb + '" in this project.' }
          }
          return { output: "Orb " + verb + " failed: " + code + (result.row && result.row.details ? " — " + result.row.details : "") }
        }
        if (verb === "export") {
          const path = result.row && result.row.path
          return { output: "Orb " + args.orb + " exported." + (path ? " Archive: " + path : "") }
        }
        return { output: "Orb " + args.orb + " " + doneWord + "." }
      }
      add({
        name: "orb_stop",
        description:
          "Stop an orb of this session's spawn tree (the sessions it holds move to the host). " +
          "Wake it again with orb_spawn targeting its name.",
        input: orbRefInput,
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          return control("stop", "stopped", "/api/orb/stop", args, context)
        },
      })
      add({
        name: "orb_delete",
        description:
          "Delete an orb of this session's spawn tree (container, volumes, state). Refused while " +
          "changes are uncommitted or unpushed; force: true discards them deliberately (the losing " +
          "prototype variant — the intended force case).",
        input: orbRefInput,
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          return control("delete", "deleted", "/api/orb/delete", args, context)
        },
      })
      add({
        name: "orb_export",
        description:
          "Export an orb of this session's spawn tree: a tar.gz of the whole workspace (uncommitted " +
          "state included) placed next to the project's checkout on the host.",
        input: orbRefInput,
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          return control("export", "exported", "/api/orb/export", args, context)
        },
      })
      // The pending-question answer (issue #613, Part 2 of #587 — the
      // notification, Part 1, shipped in #597): answer the question form an
      // orb's agent is waiting on, through the composite routing (the orb's
      // own service, not the host's). Spawn-tree-scoped like the spawn-tree
      // controls (issue #100, spec §8.4): the bridge scopes the call to the
      // caller's spawn tree; the human's answer is the sessions endpoint.
      // The form id is the one the notification names (the question panel's
      // form); the answers are one entry per question, in field order (the
      // selected option labels, or the typed text for a free-text question) —
      // the same shape the sessions answer endpoint accepts.
      add({
        name: "orb_answer_question",
        description:
          "Answer a pending question form on an orb session of this session's spawn tree, " +
          "unblocking the orb's agent: the tool an agent uses after the 'orb is asking' " +
          "notification to decide the answer (or to relay a human's). " +
          "orb_session is the orb's session id where the question is pending (the one the " +
          "notification names), form_id is the question form id, and answers has one entry per " +
          "question in the form's field order — each entry the list of selected option labels, or " +
          "the typed text for a free-text question. An orb outside this session's spawn tree is " +
          "refused; a form that is not pending answers as not found.",
        input: {
          type: "object",
          properties: {
            orb_session: {
              type: "string",
              description: 'The orb\'s session id where the question is pending ("ses_…")',
            },
            form_id: {
              type: "string",
              description: 'The question form id ("frm_…")',
            },
            answers: {
              type: "array",
              description:
                "One entry per question, in the form's field order: each entry is the list of " +
                "selected option labels, or the typed text for a free-text question.",
              items: {
                oneOf: [
                  { type: "string" },
                  { type: "array", items: { type: "string" } },
                ],
              },
            },
          },
          required: ["orb_session", "form_id", "answers"],
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          let result
          try {
            result = await post("/api/orb/answer-question", {
              orb_session: args.orb_session,
              form_id: args.form_id,
              answers: args.answers,
              session: context?.sessionID,
            })
          } catch (e) {
            return { output: "Orb answer-question failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
          }
          if (!result.ok) {
            const row = result.row
            const code = row && row.error ? row.error : "http_" + result.status
            if (code === "permission_denied") {
              return { output: "Refused: that orb session is outside this session's spawn tree (an agent answers only the questions of the orbs it spawned)." }
            }
            if (code === "not_found") {
              return { output: 'No pending question form "' + args.form_id + '" on session "' + args.orb_session + '". The form may have been answered or dismissed — re-check the orb session\'s pending questions.' }
            }
            if (code === "invalid_body") {
              return { output: "Orb answer-question refused: the answers body is not one entry per question (each entry a list of option labels, or the typed text for a free-text question)." }
            }
            return { output: "Orb answer-question failed: " + code + (result.row && result.row.details ? " — " + result.row.details : "") }
          }
          return { output: "Question answered: the orb's agent on " + args.orb_session + " is unblocked with " + args.answers.length + " answer" + (args.answers.length === 1 ? "" : "s") + "." }
        },
      })
      // The host → orb message (issue #672): send a prompt to an existing
      // orb session of this session's spawn tree through the composite
      // routing — the tool-shaped way to resume a settled orb with its
      // context (a premature settle, e.g. push_unverified while the agent is
      // still exploring) instead of a fresh orb_spawn that loses the
      // session's exploration. Spawn-tree-scoped like orb_answer_question
      // (issue #100, spec §8.4): the bridge refuses an orb outside the
      // caller's tree.
      add({
        name: "orb_message",
        description:
          "Send a prompt to an existing orb session of this session's spawn tree: resumes the " +
          "orb's session with its context (a task that settled prematurely — e.g. push_unverified " +
          "while the agent is still exploring — can be resumed here instead of re-spawning with a " +
          "fresh context), or steers a running one mid-turn (the message queues as a mid-turn " +
          "prompt when the orb is running, or starts a new turn when idle). Use it to tell an orb " +
          "to continue, correct course, or finish — not to dispatch a new task (that is orb_spawn). " +
          "An orb outside this session's spawn tree is refused; an unknown session answers as " +
          "not found.",
        input: {
          type: "object",
          properties: {
            orb_session: {
              type: "string",
              description: 'The orb\'s session id to message ("ses_…")',
            },
            text: {
              type: "string",
              description: "The prompt to send to the orb's agent",
            },
          },
          required: ["orb_session", "text"],
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          let result
          try {
            result = await post("/api/orb/message", {
              orb_session: args.orb_session,
              text: args.text,
              session: context?.sessionID,
            })
          } catch (e) {
            return { output: "Orb message failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
          }
          if (!result.ok) {
            const row = result.row
            const code = row && row.error ? row.error : "http_" + result.status
            if (code === "orb_host_only") {
              // Issue #819: the caller lives on an orb — refused before any
              // orb session is messaged (orb_message is the continuation
              // channel of delegation, not host contact).
              return { output: hostOnlyRefusal(row) }
            }
            if (code === "permission_denied") {
              return { output: "Refused: that orb session is outside this session's spawn tree (an agent messages only the orbs it spawned)." }
            }
            if (code === "not_found") {
              return { output: 'No orb session "' + args.orb_session + '": the session is unknown, or it is not on a running orb (a host session, or an orb whose service has stopped). Check the orb\'s session id with orb_sessions.' }
            }
            return { output: "Orb message failed: " + code + (result.row && result.row.details ? " — " + result.row.details : "") }
          }
          return { output: "Message sent: the orb's agent on " + args.orb_session + " received the prompt (queued mid-turn if it is running, a new turn if idle)." }
        },
      })
      // The orb → host notify (issue #672, the extension's symmetrical
      // direction): an orb's agent flags something to the host BEFORE its
      // run ends — the injection lands in the calling session (the one that
      // dispatched this orb's task via orb_spawn), the same mechanism as the
      // completion/question notifications. The orb continues its task; the
      // host is notified mid-run. Issue #819 keeps this the orb's
      // host-contact channel: inside an orb it is the only tool the plugin
      // registers (the management surface is host-only).
      add({
        name: "orb_notify",
        description:
          "Notify the host mid-task, before this run ends: the message is injected into the " +
          "calling session (the one that dispatched this orb's task), which receives it while " +
          "the task is still running. Use it to flag something the orchestrator must know now " +
          "but that must not end the run — e.g. \"the commit is done but the push failed\", " +
          "\"the ticket is ambiguous, I'm proceeding with an assumption\". This is best-effort: " +
          "a failing notification never breaks this run (a dead caller drops the message; the " +
          "task's completion notification still arrives when the task settles) — do not retry " +
          "to \"fix\" the run. For a question that must be answered before continuing, use the " +
          "question tool instead (it blocks for the answer).",
        input: {
          type: "object",
          properties: {
            message: {
              type: "string",
              description: "The text to flag to the host (injected into the calling session)",
            },
          },
          required: ["message"],
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          let result
          try {
            result = await post("/api/orb/notify", {
              message: args.message,
              session: context?.sessionID,
            })
          } catch (e) {
            // Best-effort: an unreachable bridge drops the notification, the
            // run continues — say so instead of inviting a retry.
            return { output: "Orb notify: the OpenCodeBridge is unreachable (" + e + ") — the notification is dropped, but this run continues; the task's completion notification still arrives when the task settles." }
          }
          if (!result.ok) {
            const row = result.row
            const code = row && row.error ? row.error : "http_" + result.status
            if (code === "not_found") {
              return { output: "Orb notify: no running task matches this session — the notify rides the orb's task identity (a session not dispatched via orb_spawn owes no notification). The run continues; nothing was delivered." }
            }
            if (code === "opencode_unreachable") {
              return { output: "Orb notify: the message could not be injected into the calling session (it may be gone) — the notification is dropped best-effort. This run continues; the task's completion notification still arrives when the task settles. Do not retry to \"fix\" the run." }
            }
            return { output: "Orb notify: the notification was not delivered (" + code + ") — this run continues; the task's completion notification still arrives when the task settles." }
          }
          return { output: "Notification delivered: the calling session (the one that dispatched this orb's task) received the message. Continue the task." }
        },
      })
      // The orb-session discovery read (issue #726): list the sessions of
      // this session's orbs so orb_message / orb_answer_question can target
      // one by name — the ids the "orb is asking" notification carries, and
      // the listing that finds them when the notification did not (a delayed
      // or missed one). Spawn-tree-scoped like every other tool here (issue
      // #100, spec §8.4): the bridge answers an agent only its own orbs'
      // sessions.
      add({
        name: "orb_sessions",
        description:
          "List the sessions of the orbs of this session's spawn tree — the discovery surface " +
          "that names a session for orb_message (target it with its orb_session) or " +
          "orb_answer_question (the orb_session the 'orb is asking' notification names). Each " +
          "row carries the session id (\"ses_…\"), the orb it lives on (id + name), whether its " +
          "turn is active, and whether it is waiting on a question or permission. An orb " +
          "outside this session's spawn tree is not listed.",
        input: {
          type: "object",
          properties: {},
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          let result
          try {
            result = await post("/api/orb/sessions", {
              session: context?.sessionID,
            })
          } catch (e) {
            return { output: "Orb sessions failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
          }
          if (!result.ok) {
            const row = result.row
            const code = row && row.error ? row.error : "http_" + result.status
            if (code === "orb_host_only") {
              // Issue #819: the caller lives on an orb — refused before the
              // discovery read (the management surface's listing).
              return { output: hostOnlyRefusal(row) }
            }
            return { output: "Orb sessions failed: " + code }
          }
          const sessions = result.row && Array.isArray(result.row.sessions) ? result.row.sessions : []
          if (sessions.length === 0) {
            return { output: "No orb sessions: no orb of this session's spawn tree is running (a stopped orb's sessions are not listed — wake it with orb_spawn targeting its name first)." }
          }
          const lines = []
          lines.push("Orb sessions (" + sessions.length + "):")
          for (const s of sessions) {
            const orbLabel = s.orbName ? s.orbName + " (" + s.orb + ")" : s.orb
            const state = s.waiting ? "waiting on a question/permission" : (s.active ? "running" : "idle")
            lines.push("- " + s.session + " — orb " + orbLabel + " — " + state)
          }
          lines.push("", "Target orb_message / orb_answer_question with one of these session ids.")
          return { output: lines.join("\n") }
        },
      })
      // The image-preset management (issues #863/#864, spec #846): the
      // preset tier's list/create/edit/delete through the bridge HTTP API
      // — the tool the spawning agent manages compositions with (the UI's
      // Image presets section is the other thin client of the same
      // boundary). `list` answers the stored presets (each with its
      // usedBy — the projects whose image default names it) and the
      // catalogue in one call; `create` stores a new descriptor; `edit`
      // replaces a stored descriptor in full — the name is the immutable
      // reference key, no rename; `delete` removes one, succeeding while
      // referenced (the answer warns the referencing projects).
      // Host-only like the rest of the management surface (issue #819):
      // inside an orb the plugin does not register it, and the bridge
      // refuses an orb-hosted caller at runtime (403 orb_host_only — the
      // authoritative layer, so a stale plugin copy cannot resurrect the
      // tool's work).
      add({
        name: "orb_presets",
        description:
          "Manage the app's image presets — the catalogue-composed definitions of what an " +
          "orb image installs (toolchain and service picks from the app's Catalogue, plus " +
          "free apt packages and sources). action \"list\" answers the stored presets and " +
          "the Catalogue in one call — the picks an image can carry, at their pinned " +
          "versions, and which projects reference each preset (usedBy); action \"create\" " +
          "stores a new preset: name (a path-safe lowercase slug, globally unique, the " +
          "\"base\" prefix reserved) plus the flat pick fields — toolchains and services " +
          "(Catalogue names; \"list\" answers the catalogue) and packages and sources " +
          "(free apt additions). action \"edit\" replaces a stored preset's descriptor in " +
          "full (the name is the immutable reference key — no rename; pick fields the " +
          "edit does not carry become empty lists). action \"delete\" removes a stored " +
          "preset — it succeeds while referenced, and the answer warns the projects whose " +
          "image default names it (their spawns fall back to the deleted name and refuse). " +
          "Host-only: an orb-hosted caller is refused (orb_host_only).",
        input: {
          type: "object",
          properties: {
            action: {
              type: "string",
              enum: ["list", "create", "edit", "delete"],
              description:
                "\"list\" answers the stored presets (each with its usedBy) and the " +
                "Catalogue in one call; \"create\" stores a new preset; \"edit\" replaces " +
                "a stored preset in full (no rename); \"delete\" removes one (usedBy warns " +
                "while it is referenced).",
            },
            name: {
              type: "string",
              description:
                "create/edit/delete: the preset's name — a path-safe lowercase slug " +
                "(^[a-z0-9][a-z0-9-]*$, at most 64 characters), globally unique, the " +
                "\"base\" prefix reserved for the base tag. For \"edit\" it is the " +
                "reference key of the stored preset being replaced (an edit never " +
                "renames); for \"delete\" the stored preset being removed.",
            },
            toolchains: {
              type: "array",
              items: { type: "string" },
              description:
                "create/edit: Catalogue toolchain names the image installs — a \"list\" " +
                "call answers the catalogue with its entries and their pinned versions.",
            },
            services: {
              type: "array",
              items: { type: "string" },
              description:
                "create/edit: Catalogue service names the image carries — a \"list\" " +
                "call answers the catalogue with its entries and their pinned versions.",
            },
            packages: {
              type: "array",
              items: { type: "string" },
              description:
                "create/edit: free apt packages on top of the catalogue picks (bare " +
                "Debian tokens).",
            },
            sources: {
              type: "array",
              items: { type: "string" },
              description:
                "create/edit: free apt sources on top of the catalogue picks (strict " +
                "https deb/deb-src shape).",
            },
          },
          required: ["action"],
        },
        output,
        // Issue #141: opencode v2's registry defaults every registered tool
        // into Code Mode; without this opt-out the plain name the model sees
        // is a decoy whose first direct call always fails ("No tool named").
        options: { codemode: false },
        async execute(args, context) {
          const action = args.action
          if (action !== "list" && action !== "create" && action !== "edit" && action !== "delete") {
            return { output: 'orb_presets: unknown action "' + String(args.action) + '" — use "list", "create", "edit" or "delete".' }
          }
          const session = context?.sessionID
          if (action === "list") {
            // One call, two reads, in this order: the preset tier first —
            // the guarded surface, carrying the caller's session (the
            // #819 guard's fact: an orb-hosted caller is refused here,
            // 403 orb_host_only, before the catalogue read runs) — then
            // the catalogue, the picks an image can carry at their pinned
            // versions.
            const sessionQuery = session ? "?session=" + encodeURIComponent(session) : ""
            let presetsResult
            try {
              presetsResult = await getJson("/api/orb/presets" + sessionQuery)
            } catch (e) {
              return { output: "Orb presets list failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
            }
            if (!presetsResult.ok) return { output: presetError(presetsResult, "list") }
            if (!presetsResult.row) return presetNullRow(presetsResult, "list")
            let catalogueResult
            try {
              catalogueResult = await getJson("/api/orb/catalogue")
            } catch (e) {
              return { output: "Orb presets list failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
            }
            if (!catalogueResult.ok) return { output: presetError(catalogueResult, "list") }
            if (!catalogueResult.row) return presetNullRow(catalogueResult, "list")
            const presets = Array.isArray(presetsResult.row.presets) ? presetsResult.row.presets : []
            const entries = Array.isArray(catalogueResult.row.entries) ? catalogueResult.row.entries : []
            const lines = []
            if (presets.length === 0) {
              lines.push("No image presets yet: the tier is empty.")
            } else {
              lines.push("Image presets (" + presets.length + "):")
              for (const p of presets) {
                const parts = []
                if (Array.isArray(p.toolchains) && p.toolchains.length > 0) parts.push("toolchains: " + p.toolchains.join(", "))
                if (Array.isArray(p.services) && p.services.length > 0) parts.push("services: " + p.services.join(", "))
                if (Array.isArray(p.packages) && p.packages.length > 0) parts.push("packages: " + p.packages.join(", "))
                if (Array.isArray(p.sources) && p.sources.length > 0) parts.push("sources: " + p.sources.join(", "))
                // Issue #864: the reference side — the projects whose image
                // default names this preset (what a delete would orphan).
                const usedBy = Array.isArray(p.usedBy) ? p.usedBy : []
                if (usedBy.length > 0) parts.push("used by: " + usedBy.join(", "))
                lines.push("- " + p.name + (parts.length > 0 ? " — " + parts.join(" — ") : " (empty — no picks)"))
              }
            }
            lines.push("", "Catalogue (" + entries.length + " entries — what an image preset can pick, at its pinned version):")
            for (const e of entries) {
              lines.push("- " + e.name + " (" + e.kind + ") @ " + e.version)
            }
            lines.push("", "Manage with action \"create\" (a new preset), \"edit\" (full replacement, no rename) or \"delete\" (warns while referenced): name, then toolchains/services (Catalogue names) and packages/sources (free apt additions).")
            return { output: lines.join("\n") }
          }
          // edit/delete carry the name guard like create: the name is the
          // action's anchor — without it there is nothing to resolve (the
          // bridge stays the validation authority for the descriptor
          // itself; this guard saves the round trip).
          if (action === "edit" || action === "delete") {
            if (typeof args.name !== "string" || args.name.length === 0) {
              return { output: 'Orb presets ' + action + ' needs a "name": the stored preset\'s name — a path-safe lowercase slug (^[a-z0-9][a-z0-9-]*$, at most 64 characters), the reference key "edit" replaces and "delete" removes.' }
            }
          }
          if (action === "edit") {
            // Issue #864: the full replacement over PUT — the same presets
            // path, the method part of the route. The bridge resolves the
            // name (an unknown name is preset_not_found — edit never
            // creates) and replaces the descriptor whole: absent pick
            // fields become empty lists, no merge.
            let result
            try {
              result = await post("/api/orb/presets", {
                name: args.name,
                toolchains: args.toolchains,
                services: args.services,
                packages: args.packages,
                sources: args.sources,
                session,
              }, "PUT")
            } catch (e) {
              return { output: "Orb presets edit failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
            }
            if (!result.ok) return { output: presetError(result, "edit") }
            if (!result.row) return presetNullRow(result, "edit")
            // Issue #588's null-row convention: the 2xx answer renders the
            // replaced row (the same JSON the descriptor file holds) — the
            // name the immutable reference key (no rename), the picks
            // named, and the lazy build named: an edit never builds, and
            // running orbs keep their image.
            const row = result.row
            const lines = []
            lines.push('Image preset "' + row.name + '" edited — the descriptor is replaced in full (the name is the immutable reference key: an edit never renames).')
            if (Array.isArray(row.toolchains) && row.toolchains.length > 0) lines.push("Toolchains: " + row.toolchains.join(", "))
            if (Array.isArray(row.services) && row.services.length > 0) lines.push("Services: " + row.services.join(", "))
            if (Array.isArray(row.packages) && row.packages.length > 0) lines.push("Packages: " + row.packages.join(", "))
            if (Array.isArray(row.sources) && row.sources.length > 0) lines.push("Sources: " + row.sources.join(", "))
            lines.push("", "The image builds lazily at the next spawn that needs it — an edit never builds, and running orbs keep their image.")
            return { output: lines.join("\n") }
          }
          if (action === "delete") {
            // Issue #864: the delete over DELETE — it succeeds while the
            // preset is referenced; the answer carries usedBy (the
            // projects whose image default named it), and the warning
            // names the fallout: those defaults now name a deleted
            // preset, so a spawn that names no image falls back to it
            // and refuses (preset_not_found).
            let result
            try {
              result = await post("/api/orb/presets", {
                name: args.name,
                session,
              }, "DELETE")
            } catch (e) {
              return { output: "Orb presets delete failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
            }
            if (!result.ok) return { output: presetError(result, "delete") }
            if (!result.row) return presetNullRow(result, "delete")
            const row = result.row
            const lines = []
            lines.push('Image preset "' + row.name + '" deleted — the descriptor is removed from the tier.')
            const usedBy = Array.isArray(row.usedBy) ? row.usedBy : []
            if (usedBy.length > 0) {
              lines.push("", "Warning: " + usedBy.length + " project" + (usedBy.length === 1 ? "" : "s") + " reference this preset as their image default: " + usedBy.join(", ") + ". Their defaults now name a deleted preset — a spawn that names no image falls back to it and is refused (preset_not_found) until the project carries another default.")
            }
            return { output: lines.join("\n") }
          }
          // create: the name is the action's anchor — without it there is
          // nothing to store (the bridge stays the validation authority for
          // the descriptor itself; this guard saves the round trip).
          if (typeof args.name !== "string" || args.name.length === 0) {
            return { output: 'Orb presets create needs a "name": the preset\'s name — a path-safe lowercase slug (^[a-z0-9][a-z0-9-]*$, at most 64 characters), globally unique, the "base" prefix reserved for the base tag.' }
          }
          let result
          try {
            result = await post("/api/orb/presets", {
              name: args.name,
              toolchains: args.toolchains,
              services: args.services,
              packages: args.packages,
              sources: args.sources,
              session,
            })
          } catch (e) {
            return { output: "Orb presets create failed: the OpenCodeBridge is unreachable at " + bridgeUrl() + " (" + e + ")." }
          }
          if (!result.ok) return { output: presetError(result, "create") }
          if (!result.row) return presetNullRow(result, "create")
          // Issue #588: the 2xx answer renders the stored row (the same
          // JSON the descriptor file holds) — the picks named, and the lazy
          // build named: creating a preset never builds an image.
          const row = result.row
          const lines = []
          lines.push('Image preset "' + row.name + '" created — the descriptor is stored under the app-owned config dir, the name the reference key.')
          if (Array.isArray(row.toolchains) && row.toolchains.length > 0) lines.push("Toolchains: " + row.toolchains.join(", "))
          if (Array.isArray(row.services) && row.services.length > 0) lines.push("Services: " + row.services.join(", "))
          if (Array.isArray(row.packages) && row.packages.length > 0) lines.push("Packages: " + row.packages.join(", "))
          if (Array.isArray(row.sources) && row.sources.length > 0) lines.push("Sources: " + row.sources.join(", "))
          lines.push("", "The image builds lazily at the next spawn that needs it — creating a preset never builds.")
          return { output: lines.join("\n") }
        },
      })
    })
  },
}
''';
}
