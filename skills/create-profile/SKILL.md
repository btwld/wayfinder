---
name: create-profile
description: Design, revise and test a Wayfinder Profile package and its judgment skill. Use on request to turn team conventions into enforceable rules, review guidance or a format 3 migration.
disable-model-invocation: true
---

# Create a Profile

Turn author-ratified conventions into `wayfinder-profile.json` (machine rules)
and `skill/` (contextual judgment). Both extend OKF without redefining it. Write
for an engine and an agent that never saw this conversation.

Distinguish editing the package from selecting a released Profile in a
consumer. Keep changes to the requested package. Wayfinder MCP can inspect
configured bundles and validate them. Package edits, fixture repositories
and `wayfinder get` need separate local access. Report an untested draft
when only inspection is possible.

## 1. Ground in the author's corpus

Read before asking. Look at the bundles the Profile will govern, the
project's contributor docs, ADRs, review comments, and any existing agent
instructions. For a revision, also read the package, its `CHANGELOG.md`, its
skill, and recent `wayfinder validate --output json` results and Profile
Review reports from projects that use it.

Draft an answer to the enforcement question in
[references/questions.md](references/questions.md), and to each checklist
question the corpus speaks to, with the evidence that suggests it, as
`path:line`. The corpus shows what authors did, not what they intended. A
pattern in the corpus is a candidate answer, never a ratified one.

## 2. Interview the author

Start with decisions the author already approved. Clarify what a machine
must enforce and what is judgment. That answer can be the whole Profile. Then offer the checklist questions, in any order, and
ask only the ones the author wants to answer. For each question, show your
draft answer and its evidence, and ask the author to ratify, correct, or
reject it. Never write an answer the author has not ratified. "The Profile
says nothing here" is a valid answer to every checklist question. OKF then
governs. For a revision, ask only the questions the change touches, and
confirm the rest still hold.

Classify each ratified answer:

- **Vocabulary.** Names the package declares (types, tags, relationship
  names, frontmatter keys).
- **Rule.** A statement a machine can decide from the bundle alone. Prefer a
  schema rule over subject facts. Use a builtin only when
  [references/builtins.md](references/builtins.md) admits it. A check
  neither can express is judgment, or a request for a new engine capability.
- **Judgment.** A decision that needs context. It goes in the skill, with a
  check in the review map.
- **OKF.** OKF already settles it. Write nothing.

One answer often splits. "Every concept type must be declared" is a rule;
"choose `Decision` over `Analysis` when a choice was made" is judgment.

## 3. Write the package

Follow [references/package-format.md](references/package-format.md). It
lists every field, the subject facts, and the package layout.

- Write package format 3. For a format 2 revision, review every use of
  `sibling_directory`: it now includes every same-stem sibling directory in
  the loaded inventory, without directory-name exceptions. Put any chosen
  placement exemptions in this Profile's own rule, not in a generic engine
  fact. Follow the Profile's release process and move project bindings and
  pinned parent refs to that migrated revision before refreshing their locks.
- If the package extends another, prove inherited vocabulary checks with
  the child's additions too. Every rule uses the whole chain's and project's
  vocabulary; adding a name can change an inherited finding without changing
  the inherited rule's definition or severity.
- Give every schema rule `tests` with at least one valid and one invalid
  example. The engine runs them at parse, so a rule whose examples disagree
  with its check never loads. Parsing normally has a ten-second isolate bound
  (`wayfinder/profile-timeout`); synchronous fallback has no bound. See
  [parser limits](references/package-format.md#tests).
- Give every rule id a heading in `README.md`, because each finding links
  to `docs#<rule-id>`.
- When the Profile has judgment answers, write `skill/SKILL.md` with `name`
  equal to the Profile id. Agent Skills requires the name to match the
  installed directory. `get` installs the skill under both
  `.claude/skills/<id>/` and `.agents/skills/<id>/`.
- Give the skill a review map: one check per judgment answer, each with an
  id, a force (required, recommended, or permitted), and a link to the
  guidance it judges. The generic assessment flow reads it. One table row
  per check works:

  ```markdown
  | ID | Check | Force | Guide |
  | --- | --- | --- | --- |
  | R1 | Every Runbook holds steps someone follows. | Required | [When a page is a Runbook](#when-a-page-is-a-runbook) |
  ```
- Give the skill an adoption reference when projects need a seed: the
  `wayfinder.json` entry, root-file templates, the first log entry, and any
  lines for the agent instructions.
- Keep vocabulary in the package. When the skill shows a vocabulary table
  for readers, copy it from the package and keep both in step.
- Do not repeat what the rules already enforce as judgment, and do not
  restate OKF. Say where the skill is silent: OKF governs there.

## 4. Prove it

A package that was never resolved and validated is a draft. In a scratch
directory:

1. Commit the package and any `skill/` in a disposable local Git repository.
2. Create a project whose `wayfinder.json` points at that repository by
   absolute path, with `ref` set to the commit, and create the empty bundle
   directory it applies to. Run `wayfinder get`. It
   parses the package and runs the rules' `tests`. If a skill is declared,
   check the installed `SKILL.md` under both agent directories.
   For self-hosting projects, see [source resolution](https://github.com/btwld/wayfinder/blob/main/docs/wayfinder-configuration.md)
   for committed reads with `"git": "."`; commit edits before `get` and use
   `upgrade` to move an existing pin.
3. Write a small valid sample bundle that uses the Profile's vocabulary. Run
   `wayfinder validate <bundle> --fix`, then `wayfinder validate <bundle>`.
   The gate must be `PASS`.
4. For each rule, copy the sample and break exactly that rule. The run must
   report that rule's finding id, `<id>/<rule-id>`, and no other new error.
   A rule no fixture can trigger is wrong or unreachable. Fix it. Two traps
   hide a finding. A change can also stale a generated file, so run
   `--fix` on the fixture when the rule under test is not the generated-file
   rule. A change OKF itself rejects blocks every Profile rule, so keep each
   fixture valid OKF.
5. For a Profile with judgment checks, plant one defect in a copy of the sample, such as a concept
   that fails a required review-map check. When independent testing is
   available and authorized, give a fresh agent only the generic Wayfinder
   skills and installed Profile skill and ask it to assess that copy. It must report
   the defect with the right check id. If it misses the defect or cites the
   wrong check, the skill is unclear. Fix the skill and run this step again.

## 5. Release it

Add a `CHANGELOG.md` entry for the release: what changed, which rule ids were
added, changed, or removed, and the migration impact on bundles that passed
the previous release. Tag or publish only when authorized.
For a pinned ref, consumers must first select the new revision. Refresh the
lock and installed skills with `wayfinder upgrade` during that migration.
Never change a published release in place.

A revision that changes a rule's meaning or removes a rule id is a breaking
change for projects that pass today. Say so in the changelog and in the
release name if the author's scheme marks breaking changes.

## 6. Maintain it

For rule/vocabulary changes or recurring uncovered judgments, re-interview only
affected questions. Compare every skill vocabulary table and cited rule with the
package: withdrawn guidance can still produce files that validate. Repeat the
proof and prepare a new `release` and migration changelog.
