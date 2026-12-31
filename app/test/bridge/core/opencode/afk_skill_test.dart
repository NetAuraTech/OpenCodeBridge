// The `afk` skill asset (issues #888/#889): the embedded content — the
// discovery frontmatter over the standing operational rules (the watcher
// recipe, the wake-on-new-issue loop, the seen state, the human boundary)
// — pinned verbatim. The rules are the deliverable: a dropped or reworded
// rule fails here, not just "a string exists". The body wraps its lines, so
// the pins read the rule text whole through [flat] (whitespace runs
// collapsed) — the wrapping does not matter, the words do. The refresh
// contract (issue #141, mirrored from [OrbAgentTools]) is pinned through
// the stale v1 fixture: create / stale-refresh / hand-edited-wins /
// no-churn.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/afk_skill.dart';

import 'stale_afk_skill_v1_fixture.dart';

/// The content with every whitespace run collapsed to one space: the
/// verbatim pins assert on the rule sentences whole.
String flat(String content) => content.replaceAll(RegExp(r'\s+'), ' ');

void main() {
  // The SHA-256 helper, the same convention the asset's materialization
  // applies to the embedded source (package:crypto over the UTF-8 bytes of
  // the full string).
  String digestOf(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('afk-skill');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('the asset carries exactly one file: SKILL.md (issue #888)', () {
    // The directory form: skills/afk/SKILL.md — the path yields the
    // case-sensitive skill ID `afk` (the asset's `skillName`).
    expect(AfkSkill.skillName, 'afk');
    expect(AfkSkill.files.keys, ['SKILL.md']);
    expect(AfkSkill.files['SKILL.md'], isNotEmpty);
  });

  test('the content carries the watcher recipe verbatim (issue #888)', () {
    final content = flat(AfkSkill.files['SKILL.md']!);
    // The poll's subject and shape: a background shell poll of the
    // `ready-for-agent` label that ends when a new ready issue appears.
    expect(
      content,
      contains(
        "The watch is a background shell poll of the tracker's "
        '`ready-for-agent` label.',
      ),
    );
    expect(
      content,
      contains(
        'the poll ends when a new ready issue appears, and its end is '
        'what wakes you.',
      ),
    );
    // The poll's read: the gh listing, the assigned/seen filters, the
    // wake-on-a-remaining-issue exit, and the 60-second pace.
    expect(
      content,
      contains(
        'gh issue list --repo <owner/repo> --state open '
        '--label ready-for-agent --json number,title,assignees',
      ),
    );
    expect(content, contains('an open issue with an assignee is in flight'));
    expect(
      content,
      contains(
        "When any issue remains, print its number and title and exit — "
        "the poll's exit is the wake.",
      ),
    );
    expect(content, contains('sleep 60 seconds and poll again'));
    // The background shape: the turn ends while the poll runs, and the
    // completion notification is the wake.
    expect(
      content,
      contains(
        'Run the poll as a background shell command — never in the '
        'foreground, never a sleep-poll inside your turn.',
      ),
    );
    expect(
      content,
      contains(
        'End your turn while it runs; the completion notification is '
        'the wake.',
      ),
    );
  });

  test('the content carries the seen state and the wake loop verbatim '
      '(issue #888)', () {
    final content = flat(AfkSkill.files['SKILL.md']!);
    // The seen state: the skill directory's seen.json, keyed by repo
    // identity.
    expect(
      content,
      contains(
        "The seen state is `seen.json` in this skill's directory "
        '(`~/.config/opencode/skills/afk/seen.json`)',
      ),
    );
    expect(
      content,
      contains(
        'mapping each repo identity (`owner/repo`) to its list of '
        'seen issue numbers',
      ),
    );
    // The wake order: claim, dispatch, record, restart.
    expect(
      content,
      contains(
        'Read the issue in full — `gh issue view <n> --comments`. The '
        'issue is the spec',
      ),
    );
    expect(
      content,
      contains(
        'Claim it per the tracker conventions — `gh issue edit <n> '
        '--add-assignee @me`',
      ),
    );
    expect(
      content,
      contains('claimed — afk operator, session <id>, branch <branch>'),
    );
    expect(
      content,
      contains(
        'Dispatch its implementation into an orb on the contract '
        'branch — `orb_spawn`',
      ),
    );
    expect(content, contains('the final `git ls-remote` push confirmation'));
    expect(
      content,
      contains(
        'A spec issue dispatches one orb per sub-ticket; a simple '
        'issue, one orb — its contract branch is the PR head.',
      ),
    );
    expect(
      content,
      contains(
        "Record the issue as seen: append its number to this repo's "
        'list in the seen state.',
      ),
    );
    expect(content, contains('Restart the poll and end your turn again.'));
    // The orchestration stays out of the human's checkout, and the
    // issue owns exactly one PR.
    expect(content, contains('Open exactly one PR per issue.'));
    expect(
      content,
      contains("**ephemeral git worktree**, never from the human's checkout."),
    );
  });

  test('the content carries the dispatch discipline (issue #888)', () {
    final content = flat(AfkSkill.files['SKILL.md']!);
    // You dispatch, you do not type: the implementation goes to orbs,
    // never into the operator's own hands.
    expect(
      content,
      contains(
        'you do not implement an issue yourself** — not even a '
        '"simple" one.',
      ),
    );
    expect(
      content,
      contains(
        'the implementation goes to an orb with `orb_spawn`, and the '
        'orb is where the code is written, tested, and committed.',
      ),
    );
    expect(content, contains('If you catch yourself about to edit a file'));
    expect(
      content,
      contains('you are working in the wrong place: dispatch an orb instead.'),
    );
  });

  test('the content carries the human boundary verbatim (issue #888)', () {
    final content = flat(AfkSkill.files['SKILL.md']!);
    // Never merge — the run ends at the PR, the human's review is the
    // exit. Never force-push. Never push the default branch. Never
    // delete work-holding refs. Never mutate the checkout.
    expect(
      content,
      contains(
        '**Never merge.** The orb opens the PR, on the contract branch; '
        'the human merges.',
      ),
    );
    expect(
      content,
      contains("The human's review is the exit: the run ends at the PR."),
    );
    expect(
      content,
      contains(
        '**Never force-push.** A branch is amended, never rewritten and '
        'pushed.',
      ),
    );
    expect(
      content,
      contains('**Never push the default branch** (`main`/`master`).'),
    );
    expect(
      content,
      contains('**Never delete** an orb or a branch that holds work.'),
    );
    expect(content, contains('**Never mutate the checkout.**'));
    expect(
      content,
      contains(
        'When a run cannot reach a PR, you say so on the issue with a '
        '`FAILED:` narration and stop.',
      ),
    );
    expect(content, contains('You do not guess past a hard rule.'));
  });

  test('the content carries the terminal narration (issue #888)', () {
    final content = flat(AfkSkill.files['SKILL.md']!);
    expect(
      content,
      contains(
        'End every run on the issue: `PR opened: <url>` on success, or '
        '`FAILED: <reason>` on a terminal failure.',
      ),
    );
    expect(
      content,
      contains('then restart the poll and keep the watch going.'),
    );
  });

  test('the content is the agent-side operator model, not the bridge feed '
      '(issue #888)', () {
    final content = flat(AfkSkill.files['SKILL.md']!);
    // The new model: an agent-side operator that runs the watch loop
    // itself — no bridge feed, no resident session, no arming toggle —
    // reading every tracker fact from the project's checkout.
    expect(
      content,
      contains(
        "You are the AFK operator: the agent-side watcher of the "
        "project's tracker.",
      ),
    );
    expect(
      content,
      contains(
        'there is no bridge feeding you, no resident session, no '
        'arming toggle',
      ),
    );
    expect(
      content,
      contains('reconcile with the tracker before you continue.'),
    );
    expect(content, contains("You run from the project's checkout"));
  });

  test('the digest convention is SHA-256 over the UTF-8 bytes of the full '
      'value (issue #141)', () {
    // The convention literal pair: a known string's known SHA-256. It
    // pins "full value, UTF-8" — a helper hashing a trimmed or a
    // source-span variant would fail it (the #598 failure class).
    expect(
      digestOf('afk'),
      '528d829bd4dd5110197c18231fc9fefb5d075b2cd1a9149b36c7ee8a8539334d',
    );
  });

  test('previousDigests records the version #889 replaces, and never the '
      'current one (issue #141)', () {
    final digests = AfkSkill.previousDigests['SKILL.md']!;
    // The body-only SKILL.md issue #888 landed (86c6302 — no discovery
    // frontmatter yet): the bytes every install materialized from it. The
    // recorded digest is the runtime value's SHA-256 — the #624 newline
    // rule (the runtime value starts at the first code unit; a source-span
    // digest matches no install). The fixture pins those bytes
    // byte-for-byte, so the membership pin ties the recorded digest to
    // them; the literal ties it to the known value.
    expect(
      digests,
      contains(digestOf(staleAfkSkillV1)),
      reason: 'the replaced version (86c6302, body-only) is recorded',
    );
    expect(
      digests,
      contains(
        '696dc07dd125a222de664111f2dd9fb1cf262607141cbbcdd3df01263d38c11c',
      ),
      reason: 'the recorded digest is the #888 runtime value\'s SHA-256',
    );
    // The convention's other direction: the current embedded version's
    // digest is not recorded — only replaced versions are.
    expect(
      digests.contains(digestOf(AfkSkill.files['SKILL.md']!)),
      isNot(isTrue),
    );
  });

  test('the skill carries the discovery frontmatter (issue #889)', () {
    final content = AfkSkill.files['SKILL.md']!;
    // opencode advertises a skill from its frontmatter: `name` (matching
    // the directory form's path-derived ID) and `description` — what the
    // model reads to decide when to invoke it. The body alone is not
    // advertised.
    expect(content, startsWith('---\nname: afk\n'));
    expect(
      content,
      contains(
        "description: Work the project's tracker unattended as the AFK "
        'operator — invoke when the human wants the ready-for-agent issues '
        'worked while they are away.',
      ),
    );
    // The frontmatter closes before the body's first rule.
    final close = content.indexOf('\n---\n', 4);
    expect(close, isPositive, reason: 'the frontmatter block closes');
    expect(
      content.substring(close + 5).trimLeft(),
      startsWith('You are the AFK operator'),
      reason: 'the body follows the frontmatter',
    );
  });

  test('materialize creates the skill when absent (issue #141)', () async {
    await AfkSkill.materialize(into: temp);

    final file = File('${temp.path}/SKILL.md');
    expect(file.existsSync(), isTrue);
    expect(file.readAsStringSync(), AfkSkill.files['SKILL.md']);
  });

  test(
    'materialize refreshes a stale untouched copy in place (issue #141)',
    () async {
      // The #888 landing materialized exactly the fixture's bytes (the
      // body-only SKILL.md); the user never touched the file. The recorded
      // digest recognizes them, so the frontmatter-riding version replaces
      // it in place — otherwise every install holds the old body-only copy
      // and never discovers the skill (#141's frozen-install class).
      final file = File('${temp.path}/SKILL.md')
        ..writeAsStringSync(staleAfkSkillV1);
      await AfkSkill.materialize(into: temp);
      expect(file.readAsStringSync(), AfkSkill.files['SKILL.md']);
    },
  );

  test('materialize leaves a hand-edited copy alone (issue #141)', () async {
    // User-tuned: the old materialization plus the user's own line.
    // Refreshing it would overwrite the tuning — the on-disk copy wins.
    final tuned = '$staleAfkSkillV1<!-- my tuning -->\n';
    final file = File('${temp.path}/SKILL.md')..writeAsStringSync(tuned);
    await AfkSkill.materialize(into: temp);
    expect(file.readAsStringSync(), tuned);
  });

  test('materialize keeps the current copy byte-identical, without rewriting '
      'it (issue #141)', () async {
    final file = File('${temp.path}/SKILL.md')
      ..writeAsStringSync(AfkSkill.files['SKILL.md']!)
      ..setLastModifiedSync(DateTime(2026, 1, 1));
    await AfkSkill.materialize(into: temp);
    expect(file.readAsStringSync(), AfkSkill.files['SKILL.md']);
    expect(
      file.statSync().modified,
      DateTime(2026, 1, 1), // No touch: the write is a no-op when the
      // on-disk bytes already are the embedded ones.
    );
  });
}
