---
name: adopt-knowledge-bundle
description: Initialize the knowledge bundle in this repository. Bind it to a Profile in wayfinder.json, install that Profile's skill with wayfinder get, seed the selected bundle, and write the AGENTS.md blocks that point agents into the bundle. Use for each new bundle.
disable-model-invocation: true
---

# Adopt Knowledge Bundle

Use the selected project-relative path wherever this guide says `<bundle>`.
The default is `knowledge`. Bind that directory to the user's Profile and
route agents to it. The Profile's skill supplies seed conventions;
`author-knowledge-bundle` governs later writes.

Inspect existing state and apply authorized changes. Ask only about unresolved
choices, conflicting instructions or work outside scope. Hosts can use the
adoption library; [SEEDING.md](./SEEDING.md) documents its generic seed.

## 1. Explore

- Inspect the bundle and root `wayfinder.json`. Validate existing bundles with
  `wayfinder validate <bundle> --output json`; report the chain or diagnostic.
  Preserve their content. Changing a Profile/release is migration, not adoption.
- Inspect `AGENTS.md` for `### Knowledge bundle`/`### Wayfinder`. Fold an older
  duplicated `## Documentation` block into the bundle block.
- Check whether root `CLAUDE.md` imports `@AGENTS.md`.

## 2. Choose the Profile

Use the user's Profile id and Git source (`git`, `ref`, `path`). Ask for missing
choices; never select a Profile on their behalf.

## 3. Bind and install

Create an empty bundle directory if missing (`get` requires it). Write the
binding from [SEEDING.md](./SEEDING.md#wayfinderjson), run `wayfinder get`, and
include the binding, lock and installed `.claude/skills/<id>/` and
`.agents/skills/<id>/` in the change. If resolution fails, report that the Profile
cannot yet be assessed. An unmarked skill directory belongs to someone else;
ask before moving it aside.

Add `<bundle>/.okf.lock` to `.gitignore` unless already covered or the user
prefers committing it. okf leaves this file after writes.

## 4. Seed the bundle

Read installed Profile skills, root first, and follow their adoption guidance.
Seed only what they name. Without guidance, use only OKF's root `index.md` and
`log.md` from [SEEDING.md](./SEEDING.md#okf-root-files). Root files alone are a
complete setup. Never invent project types, tags, relationships or actor IDs.

## 5. Point agents at it

Add/update [the instruction blocks](./SEEDING.md#agent-instructions) under
`## Agent skills` in `AGENTS.md`. Use the selected path in the blocks and add
the Profile's instructions. Preserve user edits and avoid duplicate blocks. `CLAUDE.md` imports `@AGENTS.md`.

Choose the setup that matches the intended MCP scope.

- For `knowledge/` at the Git root, run `wayfinder setup --hooks`.
- For a custom layout with project-wide MCP, run `wayfinder setup`, then
  `wayfinder index <bundle>` after edits. Default hooks target `knowledge/`.
- Only for single-bundle MCP, use `wayfinder setup --bundle=<bundle> --hooks`
  at the Git root. This selects the same bundle for the server and Git hooks.

Review changes to `.mcp.json` and any generated hooks. Preserve existing
custom hooks. Report unavailable flags and any need to index explicitly.
If other docs remain, say which home governs which material.

## 6. Validate and review

For concepts under generated-index rules, run `wayfinder validate <bundle> --fix`;
then require a passing whole-bundle validation and the
[Profile assessment](../author-knowledge-bundle/references/profile-assessment.md)
with **Scope: whole bundle**. Repair clear seed defects; report unrelated existing
defects without expanding into migration.

## 7. Report

Name seeded/preserved files, binding and Profile skills, the assessment outcome
and any checks still needed. Point to `<bundle>/index.md`,
`author-knowledge-bundle` for future writes and `wayfinder validate <bundle>`
for CI. The tree grows from what the project learns.
