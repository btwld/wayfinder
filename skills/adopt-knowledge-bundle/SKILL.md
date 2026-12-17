---
name: adopt-knowledge-bundle
description: Set up a new Wayfinder bundle or bind an existing unbound one to a chosen Profile. Use on request to seed OKF files, install locked Profile skills and route project agents.
disable-model-invocation: true
---

# Adopt Knowledge Bundle

Use the selected project-relative path wherever this guide says `<bundle>`.
The default is `knowledge`. Bind that directory to the user's Profile and
route agents to it. The Profile's skill supplies seed conventions;
`author-knowledge-bundle` governs later writes.

Work in the selected project with authorized file and CLI access. Wayfinder
MCP can inspect an existing bundle but cannot bind, install, seed or edit it.
With only MCP access, return the proposed changes and unverified steps.
Hosts can use the adoption library or follow [SEEDING.md](./SEEDING.md).

## 1. Explore

- Inspect the bundle and root `wayfinder.json`. Validate existing bundles with
  `wayfinder validate <bundle> --output json`; report the chain or diagnostic.
  Preserve content and unrelated bindings. If already bound, identify what is
  missing before writing. Changing a Profile or release needs a migration.
- Inspect `AGENTS.md` for `### Knowledge bundle`/`### Wayfinder`. Fold an older
  duplicated `## Documentation` block into the bundle block only if it
  covers the same guidance.
- Check whether root `CLAUDE.md` imports `@AGENTS.md`.

## 2. Choose the Profile

Reuse the user's Profile id and Git source (`git`, `ref`, `path`). Ask only
for unresolved choices. A `wayfinder/profile-unsupported` diagnostic on
format 2 calls for a compatible release or a separate format 3 migration.
Preserve the existing pin until the migration is authorized.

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

Keep working MCP settings. When setup is requested, choose the intended scope.
Install Git hooks only when wanted. Without hooks, index explicitly after edits.

- For `knowledge/` at the Git root, run `wayfinder setup` and optionally add `--hooks`.
- For a custom layout with project-wide MCP, run `wayfinder setup`, then
  `wayfinder index <bundle>` after edits. Default hooks target `knowledge/`.
- Only for single-bundle MCP, use `wayfinder setup --bundle=<bundle>` with optional `--hooks`
  at the Git root. This selects the same bundle for the server and Git hooks.

Review changes to `.mcp.json` and any generated hooks. Preserve existing
custom hooks. Report unavailable flags and any need to index explicitly.
If other docs remain, say which home governs which material.

## 6. Validate and review

For generated indexes, run `wayfinder validate <bundle> --fix`.
Then require a passing whole-bundle validation and the
[Profile assessment](../author-knowledge-bundle/references/profile-assessment.md)
with **Scope: whole bundle**. For MCP, load `author-knowledge-bundle` by
name from this server before reading its assessment reference. Repair clear
seed defects and report unrelated existing defects separately.

## 7. Report

Name seeded/preserved files, binding and Profile skills, the assessment outcome
and any checks still needed. Point to `<bundle>/index.md`,
`author-knowledge-bundle` for future writes and `wayfinder validate <bundle>`
for CI. The tree grows from what the project learns.
