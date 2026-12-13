# Seeding a knowledge bundle

The generic parts of an adoption seed. The selected Profile's skill supplies
the rest: its own root-file templates and any agent-instruction lines.
Replace placeholders with project facts. For a different bundle, substitute
its project-relative path for `knowledge` in the binding, ignore rule and
agent instructions. For project-wide MCP with a custom path, replace the final
setup paragraph with `Run wayfinder setup once per clone, then run wayfinder
index <bundle> after edits.` Use `setup --bundle=<bundle> --hooks` only for
single-bundle MCP at the Git root. In shell commands, pass the path as one
argument. For example, use `wayfinder index 'Team Notes'` for a space in the
name and `wayfinder index ./-notes` for a leading dash.

The fenced blocks mirror `KnowledgeSeeds` in `package:wayfinder/adoption.dart`;
a parity test keeps their bytes equal. Adoption fills project facts, the
package's declared id, resolved ref/commit, OKF release and date. Its plan returns
agent instructions for the host to place.

## `wayfinder.json`

At the project root:

```json
{
  "version": 1,
  "profiles": {
    "<profile-id>": {
      "source": {
        "git": "<repository URL>",
        "ref": "<release tag, branch, or commit>",
        "path": "<package directory in that repository>"
      },
      "applies_to": ["./knowledge"]
    }
  }
}
```

The key is the Profile id. Add project `types`, `tags`, `relationships`, and
`actors` to the entry only when a concept needs them. Never copy the
Profile's own vocabulary into this file. Run `wayfinder get` and commit
`wayfinder.lock` with the installed skill directories. `validate` never
fetches or updates them.

## OKF root files

Use these only when the Profile's skill gives no root files of its own.

`knowledge/index.md`:

````markdown
---
okf_version: "<OKF release the Profile implements>"
---

# Bundle

* [Knowledge Log](log.md)
````

`knowledge/log.md`:

````markdown
# Knowledge Log

## <YYYY-MM-DD>

* **Initialization**: Established the knowledge bundle.
````

For generated-index rules, handwrite this index only while there are no concepts.
The first Profile-aware concept write, or `wayfinder validate knowledge --fix`,
generates indexes; okf's generated root omits the seed's `log.md` link. Never edit
generated indexes. Otherwise maintain them per OKF §8.

## `.gitignore`

okf creates its lock file, `.okf.lock`, at the bundle root when it first
writes the bundle. Add this line to the project's `.gitignore` unless
`.gitignore` already lists it:

```gitignore
knowledge/.okf.lock
```

## Agent instructions

Add both blocks to `AGENTS.md` under `## Agent skills`. Append the lines the
Profile's adoption guidance gives to the end of `### Knowledge bundle`.

```markdown
### Knowledge bundle

Durable project documentation and knowledge live in the OKF bundle at
`knowledge/`. `wayfinder.json` binds it to a Profile, and `wayfinder get`
installs each Profile's skill under `.claude/skills/` and `.agents/skills/`.
Start at `knowledge/index.md` and follow links to the relevant directory index or concept.

Follow the `author-knowledge-bundle` skill before writing anything under
`knowledge/`, including before creating a directory there. It loads the
skill of each Profile in the bundle's chain.

### Wayfinder

Search the bundle before answering questions about the project's decisions,
requirements, conventions, ownership or prior analysis. Use the `wayfinder` MCP
server's `search` tool, or `wayfinder search knowledge "<question>"` when MCP is
unavailable. During a refresh, search can return the previous index with
notices. Verify changed sources and cited passages before relying on them.
On a stale-index error, run `index` and search again. Run `validate` before
claiming the bundle conforms. See the `use-wayfinder` skill for details.

Run `wayfinder setup --hooks` at the Git root once per clone to register
the MCP server and refresh the index when Git updates the bundle.
```
