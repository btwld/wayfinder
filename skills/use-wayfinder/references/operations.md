# Wayfinder operations

## Choose the interface

The native MCP server offers generic skills to clients supporting MCP Skills.
Use the client's skill picker and approval flow. Load a sibling by its own
name and origin before reading its references. References within this skill
are relative to its directory. Standalone resource reads do not activate
skills. On other clients, use the installed skill family. Check the CLI
version with `wayfinder --version` and copies with `wayfinder skills status`.
The project supplies its own Profile skills through `wayfinder get`.

Prefer Wayfinder MCP `search`, `index`, `validate`, `query` and `graph` (usually
`mcp__wayfinder__` or `mcp__plugin_wayfinder_wayfinder__`). Default launches discover
configured `applies_to` bundles or `knowledge/`; explicit launch paths or
`WAYFINDER_KNOWLEDGE_DIR` select one with single-bundle result shapes.
Search takes `{"query": "<question>", "limit": 5}`, uses a local encoder and a
global limit; no bundle list or retired `mode` field. Index refreshes selected
bundles. For current guidance use `"statuses": ["stable"]` when appropriate.
Omit the filter to include historical material. Set `"includeCoverage": true`
to see excluded asset counts for the served generation. A miss says nothing
about those assets. Use `query` for exact metadata or a saved view. Read its
top-level `rows` or `groups` and check pagination. Project validation/graph return independent `bundles` with name/path;
check every gate/exit code. Graph returns OKF JSON plus typed `field_edges` and
accepts `types`, `path_prefixes`, `resolutions` filters.

MCP clients can request `index` progress with a string or integer
`params._meta.progressToken` on `tools/call`. Keep `arguments` empty and use
a distinct token for each active request. The server sends best-effort
`notifications/progress` with a sequence increasing across all bundles and
no total. Messages identify bundles by ordinal. Intermediate updates may
be combined or dropped. Wait for the tool response to determine success.
A later failure or disconnect can leave an earlier bundle indexed.

Otherwise use the **CLI**. Search/index default to all project bundles listed by
the nearest `wayfinder.json`, or conventional `knowledge/` without configuration.
Use `--bundle <folder-name>` to filter; explicit paths still select one bundle.
Both interfaces also read the project's knowledge sources, bundles of other
repositories that `wayfinder get` copies to `.wayfinder/knowledge/<source>/`.
Their names are `<source>/<folder-name>`. Never edit a copy: change the
knowledge in its own repository. Project validation leaves the copies out.

```sh
wayfinder validate <bundle> [--config=wayfinder.json] [--fix] [--output=json|sarif]
wayfinder graph <bundle> [--output=json|mermaid|dot] [--type TYPE] [--path-prefix PREFIX] [--resolution STATE]
wayfinder lookup [<bundle>] "<identifier>" [--cell] [--limit N] [--output=json]
wayfinder status <bundle> [--output=json]
wayfinder index [<bundle>] [--bundle NAME] [--progress] [--output=json]
wayfinder search [<bundle>] "<one quoted query>" [--bundle NAME] [--limit N] [--output=json]
```

Project search (CLI or MCP) ranks across selected bundles with a global limit.
Its JSON adds `bundles` and annotates each match/context hit with `bundle` and
`bundlePath`; combine that path with `chunk.sourcePath` for project-relative
citations. A stale selected index fails the whole search: run `wayfinder index`
and retry. While another Wayfinder command indexes a bundle, search (CLI or MCP)
instead returns that bundle's last completed index with a `refresh-in-progress`
notice. Passages from files edited since are marked `source changed` (JSON
`"sourceChanged": true`) and named in a `source-changed` notice: read those
files directly before citing them, or search again once the index finishes.
Explicit paths preserve the single-bundle JSON shape. Do not combine a path and
`--bundle`.

CLI `lookup` checks live concepts without the model. Default matching uses a
whole case-sensitive identifier. `--cell` matches a complete trimmed body cell
in a top-level Markdown table. The default is 20 lines, maximum 100. Narrow by
bundle or `--status` when `has_more` is true. For long indexing jobs use
`--progress` to follow progress on stderr.

For **graph**, `--type`, `--path-prefix` and `--resolution` are repeatable and match the MCP
`types`, `path_prefixes` and `resolutions` filters.

Use CLI `--output=json` for programmatic results. MCP returns JSON for
`validate`, `index`, `query` and `graph`, and Markdown for `search`. If neither the tools nor the
`wayfinder` command exist, say so and see [Troubleshooting](#troubleshooting)
rather than silently falling back to grep-only answers.

For invalid tool arguments, check for `isError: true` or, on older clients,
JSON-RPC `-32602`. Pass exactly one of `query` or `saved`.

## Validate

Run validation before saying a bundle conforms, and after editing one.
`validate` uses the current lock. It may restore missing package snapshots
from locally available Git objects. It never fetches or rewrites the lock.
Only CLI validation with `--fix` can change the bundle. When a rule in the
selected chain uses `matches-generated`, it first writes okf's generated
indexes, then validates. Otherwise it writes nothing and reports
`wayfinder/fix-not-applied`, as it does for a bundle with no selected
Profile or one OKF rejects. A fix that writes takes okf's bundle lock and
leaves `.okf.lock` at the bundle root; it is not knowledge, so keep it out of
commits and expect the project's `.gitignore` to list it. A bundle with no `wayfinder.json` above it
reports `wayfinder/config-missing`. A missing or stale lock still leaves an
independent OKF result. For a read-only check, report the diagnostic.
When setup is authorized, run `wayfinder get` to resolve the declared source.
Use `wayfinder upgrade` only when intentionally advancing a ref.
`graph`, `index`, and `search` do not need Profile-source resolution.

The gate combines OKF, Profile findings and run diagnostics (`wayfinder/` IDs).

| Exit / Gate | Meaning / report |
| --- | --- |
| 0 / PASS | OKF passed, every selected rule ran, no error finding. Advisories, summary notes and note/warning diagnostics remain information; mention relevant ones without calling them failures. |
| 1 / FAIL | OKF or a Profile rule failed. Report each error's id, path and message. |
| 2 / INCOMPLETE | Not everything was assessed. Name the diagnostic and remedy, e.g. `profile-unresolved` needs `get`; do not claim a pass. Stopped JSON runs still report `wayfinder/internal-error`. |

Read `profile.summary`/text `Summary:` for permitted cases, and JSON `diagnostics`
or text `Diagnostics:` for run problems, not bundle findings.

Validation covers only the deterministic rules; contextual judgment
is a separate review. Route by task:

| Need | Use |
| --- | --- |
| Fix findings or write any file under the bundle | [author-knowledge-bundle](../../author-knowledge-bundle/SKILL.md) |
| Whole-bundle audit with a Profile Review Report | [assess-knowledge-bundle](../../assess-knowledge-bundle/SKILL.md) |
| Seed a bundle in a repository that has none | [adopt-knowledge-bundle](../../adopt-knowledge-bundle/SKILL.md) |

## Runtime maintenance

Use `wayfinder update --check` for stable release discovery. When asked to
upgrade, run `wayfinder update`, verify the active version and skill status,
then restart the MCP client. Use `wayfinder status <bundle>` to check index
freshness. Reindex affected bundles as needed. The native installer keeps the
current and previous working runtime. Preview extra cleanup with
`wayfinder cleanup --dry-run` before applying requested cleanup.

A `wayfinder/profile-unsupported` diagnostic for format 2 requires a compatible
engine or migration to a format 3 package and parents. Reindexing cannot
change a binding. Keep the current pin unless migration is in scope.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `wayfinder` not found; MCP server missing from `/mcp` | Not installed or not on the `PATH` the agent was launched with. Install the complete runtime (see the Wayfinder install guide), or set `WAYFINDER_EXECUTABLE` for the plugin. `wayfinder setup` adds the server to a project's `.mcp.json`. Restart the client after installing. |
| Tools search only one bundle | Check the launch path and `WAYFINDER_KNOWLEDGE_DIR`. For a requested switch to project mode, start `wayfinder mcp` without either override from the project. Use `wayfinder setup --force` only to replace a reviewed Wayfinder entry in `.mcp.json`, then restart the host. |
| No project bundles found | Start the host from the consuming project and check `wayfinder.json`'s `applies_to` paths, or the conventional `knowledge/` directory. Discovery never fetches bundles. |
| `Knowledge source <id>: ...` (a CLI warning, or `unread_sources` in MCP results) | The results leave that source out. Do what the message says, usually `wayfinder get`, and rerun. |
| `Index is missing` / `Index is stale` / `Saved index is incomplete or incompatible` / `The saved index has another configuration` / `Index belongs to another bundle` / `Embedding configuration changed` (each ends `Run wayfinder index <bundle>.`) | Run `index` on the same bundle, then search again. The first `index` after upgrading from Wayfinder 0.2 rebuilds every bundle. |
| `Knowledge changed while indexing` / `during search` | Files changed mid-command. Let edits finish and rerun. |
| `Index is busy` | Another Wayfinder command is indexing this bundle or deleting its index. Search still works meanwhile; retry the index after it finishes. |
| `The index is being built` | The bundle's first index, or one replacing an unusable index, is still running. Retry the search after it finishes. |
| `refresh-in-progress` / `source-changed` notices | Results come from the last completed index while another command indexes. Verify passages marked `source changed` against their files. |
| `Another wayfinder get is changing <project>` | A second `get` or `upgrade` ran while one was resolving the project. Retry after it finishes. |
| `wayfinder/profile-unresolved`: a package `has no package file in the local cache` | The cache keeps each locked package file for validation, and `validate` restores one from the cached source when it can. Run `wayfinder get`; it fetches nothing while the cached source holds the locked commit. |
| `wayfinder/profile-timeout`, or `get` failing with `did not finish within 10 seconds` | Reading a package of the chain ran its rule tests past the engine's bound, as a `pattern` that backtracks without end can. No rule ran. Report it to the Profile's author; retrying does not help. |
| Embedding model missing, unreadable or failing verification | The message lists each location searched, in order, and whether `WAYFINDER_EMBEDDING_MODEL` is set; check those paths and assets. Reinstall the complete runtime when incomplete; copying only the executable is insufficient. Reindexing alone cannot repair a model-load failure. |
| Dense search reports missing compatible passage vectors | Repair the encoder if needed, then index the same bundle and retry. There is no alternate retrieval fallback. |
| CLI `--mode` or MCP `mode` rejected after upgrade | Remove the retired field, including an explicit dense value. Refresh MCP tool discovery. |
| `Wayfinder data must be outside the knowledge bundle` | `WAYFINDER_DATA_DIR` points inside the bundle. Point it elsewhere. |
