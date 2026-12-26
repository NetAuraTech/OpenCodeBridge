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

async function post(pathname, body) {
  const response = await fetch(bridgeUrl() + pathname, {
    method: "POST",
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

export default {
  id: "opencodebridge.spawn",
  async setup(ctx) {
    ctx.tool.transform((editor) => {
      editor.add({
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
      editor.add({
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
      editor.add({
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
      editor.add({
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
      editor.add({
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
      editor.add({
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
      editor.add({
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
      // host is notified mid-run. Orbs inherit this tool through the host
      // config copy (§6.2), so nested spawning works the same way.
      editor.add({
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
      editor.add({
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
    })
  },
}
