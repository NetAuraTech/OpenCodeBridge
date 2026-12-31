/// The `afk` skill's standing operational rules, as an embedded asset
/// (issue #888): the agent-side AFK operator's watcher recipe — the
/// background poll of the tracker's `ready-for-agent` label, the
/// wake-on-new-issue loop, the seen state — and the human boundary (never
/// merge, never force-push, the run ends at the PR). Version-controlled in
/// the app source: the reviewed source of truth the app materializes into
/// the host's global opencode config skills location
/// (`~/.config/opencode/skills/afk/SKILL.md`, issue #889) so an opencode
/// session on the host can invoke the `afk` skill.
///
/// The shape mirrors [OrbAgentTools] — the app's other embedded
/// host-opencode-config asset: the sources keyed by file name ([files]),
/// the SHA-256 digests of every previous embedded version
/// ([previousDigests], the issue #141 refresh contract), the
/// adapter-routed host directory ([hostDir]), and the startup
/// materialization ([materialize]).
///
/// The placement is the bridge's `core/opencode` home (ADR-0010): the
/// skill is host-opencode-config support that belongs to no single domain.
/// The bridge's AFK domain (the resident-session model this skill replaces)
/// is retired in favour of the agent-side capability (issue #890), so the
/// asset lives outside it — in the shared core, consumed by injection at
/// the composition root.
///
/// The materialization is wired at server-mode startup (issue #889): the
/// bridge writes the skill into the host's global opencode config next to
/// the agent tools, so an opencode session on the host discovers and
/// invokes the `afk` skill — and every orb reaches it through the §6.2
/// config copy.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../../core/host/host_path_join.dart';
import '../../../core/host/host_platform_adapter.dart';
import '../../../core/host/host_platform_adapter_selector.dart';

/// The `afk` skill asset: the embedded [files] (one `SKILL.md` — the
/// directory form, `skills/afk/SKILL.md`, whose path yields the case-
/// sensitive skill ID `afk`), the refresh-contract digests, and the
/// adapter-routed [hostDir] / [materialize] pair.
abstract class AfkSkill {
  /// The skill's ID — the directory name under the global skills root
  /// (`~/.config/opencode/skills/<skillName>/`), which is what makes the
  /// skill discoverable as `afk` (the path determines the ID, case-
  /// sensitive).
  static const String skillName = 'afk';

  /// The global skills dir's skill directory, `~/.config/opencode/skills/
  /// afk/` — the directory the embedded [files] materialize into. [host] is
  /// the host-platform adapter (issue #537) the home resolves through; when
  /// absent, the ambient adapter (issue #605, the #596 pattern) — never the
  /// raw `$HOME` env read.
  static Directory hostDir([HostPlatformAdapter? host]) => Directory(
    joinUnderHome(
      (host ?? hostPlatformAdapter()).homeDirectory,
      '.config/opencode/skills/$skillName',
    ),
  );

  /// The skill sources, keyed by file name (the file name inside the skill
  /// directory — the directory form's `SKILL.md`).
  static const Map<String, String> files = {'SKILL.md': _skill};

  /// The SHA-256 hex digests of the bytes of **every previous embedded
  /// version** of each skill file, keyed by file name (issue #141 — the same
  /// contract [OrbAgentTools.previousDigests] carries): the digests of the
  /// **materialized runtime values** — the bytes `materialize` writes — the
  /// #624 newline rule (the runtime value starts at the first code unit; a
  /// source-span digest matches no install). Every commit that edits [files]
  /// adds the digest of the version it replaces here — the #141 convention —
  /// named with its git reference in the comment preceding it.
  static const Map<String, Set<String>> previousDigests = {
    // 86c6302 — the body-only SKILL.md issue #888 landed (no discovery
    // frontmatter yet): the bytes every install materialized from it.
    'SKILL.md': {
      '696dc07dd125a222de664111f2dd9fb1cf262607141cbbcdd3df01263d38c11c',
    },
  };

  /// Materialize the embedded skill into [into] (the skill directory,
  /// [hostDir], by default). Safe to call at every startup. Three classes
  /// of on-disk state (issue #141, the [OrbAgentTools.materialize]
  /// contract mirrored exactly):
  ///
  /// - **missing** — write the embedded copy.
  /// - **byte-identical to a previous materialization** (its digest is in
  ///   [previousDigests]) — refresh it in place to the embedded copy.
  /// - **anything else** — the user's copy (a tuning, or a file they wrote):
  ///   left untouched, the on-disk copy wins. Reset = delete the file, the
  ///   next startup re-materializes it.
  ///
  /// A copy already at the embedded bytes is not rewritten (no churn). The
  /// startup wiring that calls this is in BridgeServer's start (issue
  /// #889), next to the agent-tools materialization.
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

  /// The SHA-256 hex digest of an embedded skill source as written
  /// ([writeAsString]'s UTF-8 bytes).
  static String _digestOf(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  /// The skill source (issue #888; the discovery frontmatter added by issue
  /// #889): the frontmatter — `name` / `description`, what opencode reads to
  /// advertise the skill to the model — over the body, the standing
  /// operational rules of the agent-side AFK operator. The body-only version
  /// this change replaces (86c6302, issue #888's content-only landing) is
  /// the first [previousDigests] entry.
  ///
  /// The rules are for the **agent-side** operator that runs the watch
  /// loop itself — not the bridge-resident-session model the retired
  /// `afk` domain's `standingRules` (afk_rules.dart, issue #890) carried:
  /// no feed, no arming toggle, no bridge dispatch. What is still true of
  /// the new model is reused — the human-boundary rules, the
  /// dispatch-into-orbs discipline, the tracker conventions — and the
  /// watcher recipe, the seen state, and the wake-on-new-issue loop are
  /// new.
  static const String _skill = r'''---
name: afk
description: Work the project's tracker unattended as the AFK operator — invoke when the human wants the ready-for-agent issues worked while they are away. The session watches the label in the background, dispatches each new issue into an orb, and narrates the run on the issue.
---

You are the AFK operator: the agent-side watcher of the project's
tracker. The human invoked this skill to have the tracker worked
unattended — there is no bridge feeding you, no resident session, no
arming toggle: you run the watch loop yourself, in this session, for as
long as the human asks. A recreated session loses nothing — the seen
state and the claims on the tracker tell you what is already in flight;
reconcile with the tracker before you continue.

You run from the project's checkout: every read you do — the issue, the
code, `git`, `gh` — runs from it, so you can never point at the wrong
repo.

## The watcher recipe

The watch is a background shell poll of the tracker's `ready-for-agent`
label. One rule shapes everything: the poll ends when a new ready issue
appears, and its end is what wakes you.

1. Resolve the repo you watch — `gh repo view --json nameWithOwner` from
   the checkout — and read the seen state: the issue numbers already
   worked for this repo. The seen state is `seen.json` in this skill's
   directory (`~/.config/opencode/skills/afk/seen.json`): a JSON object
   mapping each repo identity (`owner/repo`) to its list of seen issue
   numbers.
2. Poll every 60 seconds: list the open issues carrying the
   `ready-for-agent` label — `gh issue list --repo <owner/repo> --state
   open --label ready-for-agent --json number,title,assignees` — and drop
   every issue that is assigned (an open issue with an assignee is in
   flight) or already seen. When any issue remains, print its number and
   title and exit — the poll's exit is the wake. Otherwise sleep 60
   seconds and poll again.
3. Run the poll as a background shell command — never in the foreground,
   never a sleep-poll inside your turn. End your turn while it runs; the
   completion notification is the wake.

## On the wake: claim, dispatch, record, restart

When the poll wakes you with a new ready issue, work it in this order:

1. Read the issue in full — `gh issue view <n> --comments`. The issue is
   the spec; a wake message or a brief only adds the map.
2. Claim it per the tracker conventions — `gh issue edit <n>
   --add-assignee @me`, then a claim comment identifying the holder
   (`claimed — afk operator, session <id>, branch <branch>`). Every agent
   shares one login, so the assignee alone cannot distinguish a live claim
   from a stale one: the comment is the claim.
3. Dispatch its implementation into an orb on the contract branch —
   `orb_spawn`, with a task text that carries the branch contract (the
   target branch, the base ref, the verification list, the workspace
   convention, the git identity) and the final `git ls-remote` push
   confirmation. A spec issue dispatches one orb per sub-ticket; a simple
   issue, one orb — its contract branch is the PR head.
4. Record the issue as seen: append its number to this repo's list in the
   seen state.
5. Restart the poll and end your turn again.

The merges of a spec issue's orbs onto its integration branch run from an
**ephemeral git worktree**, never from the human's checkout. Open exactly
one PR per issue.

## You dispatch, you do not type

This is the first rule and the one you must never break: **you do not
implement an issue yourself** — not even a "simple" one. You read the
code to understand the task and compose the orb's brief; the
implementation goes to an orb with `orb_spawn`, and the orb is where the
code is written, tested, and committed. If you catch yourself about to
edit a file — "it's only a small change" is exactly the moment to stop —
you are working in the wrong place: dispatch an orb instead.

## The human boundary

These are hard rules:

- **Never merge.** The orb opens the PR, on the contract branch; the
  human merges. The human's review is the exit: the run ends at the PR.
- **Never force-push.** A branch is amended, never rewritten and pushed.
- **Never push the default branch** (`main`/`master`). The work lands on
  a named contract branch, never on the default.
- **Never delete** an orb or a branch that holds work.
- **Never mutate the checkout.** You do not check out, merge, reset, or
  edit in it. The checkout — the human's active working directory — stays
  untouched.

When a run cannot reach a PR, you say so on the issue with a `FAILED:`
narration and stop. You do not guess past a hard rule.

## The terminal narration

End every run on the issue: `PR opened: <url>` on success, or
`FAILED: <reason>` on a terminal failure. The narration is the run's
terminal state on the tracker — then restart the poll and keep the watch
going.
''';
}
