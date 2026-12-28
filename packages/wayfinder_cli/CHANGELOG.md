# Unreleased

- `get` and `upgrade` copy the knowledge bundles that `wayfinder.json` names
  in other repositories into `.wayfinder/knowledge/`. A source that fails
  is reported, leaves the others, and makes the command exit with 2.
- `index`, `search`, `lookup`, `query` and the MCP tools read those copies.
  They name each source without a current copy. MCP `validate` covers only
  the project's own bundles.

# 0.5.1

- Native installers record successful activations and keep the current and
  previous working runtime. `wayfinder cleanup --dry-run` previews obsolete
  installations. Cleanup retains legacy, busy, incomplete and redirected
  runtimes.
- Native updates report index status for a configured project or
  `--bundle <path>` and explain explicit recovery for indexes and format 2
  Profiles.

# 0.5.0

- **Breaking change**. Migrate format 2 Profiles and their parents to
  format 3 before validation. Update pinned revisions, run
  `wayfinder upgrade`, and commit the lock and installed skills.
- The native runtime includes Arctic Embed XS F16. Update any Q8_0 model
  override and run `wayfinder index <bundle>` for each bundle. The new
  runtime stores indexes in SQLite. Older releases need to rebuild them.
- Use `lookup` for literal identifiers and `lookup --cell` for table cells.
  Use `index --progress` to follow indexing and `status` to check an index.
- MCP search supports status filters and coverage. Clients can request
  progress notifications when they index a bundle.

# 0.5.0-beta.2

- Bundle Arctic Embed XS F16 for local retrieval. Update model overrides and
  run `wayfinder index <bundle>` once per bundle after upgrading from Q8_0.
- Add `wayfinder lookup` for whole identifiers and `lookup --cell` for exact
  table cells. Both read live sources without a model or saved index.
- Add `wayfinder index --progress` to show foreground progress on stderr.
- Refuse unmanaged hook replacements before setup writes. Preserve custom
  handlers, respect existing Git hook routing and refresh the correct
  changes after amend. `--force` affects only the MCP server entry.
- Report machine-readable validation and query usage errors. Combining
  `update --check` with an explicit version now returns exit 2.
- MCP search accepts optional `statuses` and `includeCoverage`. Default
  Markdown is unchanged. Strict project JSON consumers should allow
  `relationship` on typed context links.
- MCP `index` sends progress notifications when the client supplies a
  `progressToken` in request metadata. Tool arguments and results are unchanged.
- Add `wayfinder prune --dry-run [--output text|json]` to inspect Profile
  mirrors and clone staging offline. The command requires a dry run, skips
  update notices and leaves all entries in place.

- Search context can follow a document's best passage with its second-best
  one when the two score within 0.03, so a path can appear twice in
  `context`; Markdown output shows a matched document's second passage under
  its match. The extra passage takes no other document's place: the documents
  and linked concepts a search returns are unchanged.
- Add `wayfinder status <bundle>` to verify the saved index without loading a
  model.
- CLI and MCP publish SQLite generations and search them through sqlite-vec.
  The first index of an unchanged, verified plain-file generation republishes
  it without opening the encoder or embedding. Older CLI releases cannot read
  a SQLite generation. Reindexing with an older release rebuilds the index and
  embeds the source passages again.

# 0.5.0-beta.1

- Depends on `ack` and `ack_mcp_dart` `^2.0.0-beta.2`, and tests with `okf`
  `^0.7.0-beta.1`.
- Resolve relative paths against the CLI working directory in production and
  embedded use. Hook cleanup preserves bare user-authored `wayfinder index`
  commands; only the two historical generated `cd ... &&` forms are removed.

- Prepare the 0.5 CLI/MCP release. The public compatibility and
  support boundaries are recorded in [the stability contract](../../docs/stability.md).
- Resolve explicit MCP bundle paths and detached indexing against the CLI's
  injected working directory, and pass absolute bundle paths to detached workers.
- **BREAKING:** Validation reads Profile package format 3. Upgrade a selected
  format-2 package and its parent chain, point any pinned source ref at the
  migrated revision, then run `wayfinder upgrade` to refresh the lock and
  installed skills. Old packages are explicitly unsupported,
  not silently evaluated with different facts. OKF graph, index and search
  remain independent of Profile selection.
- Setup removes only Wayfinder's legacy Stop-hook handlers, preserving
  unrelated handlers and metadata in the same group. Commands that merely
  mention `wayfinder index`, similarly named executables/subcommands, and
  non-command handlers are preserved.
- Correct the model lookup order in the ADR record to match the implementation,
  tests and user documentation; no lookup behavior changes. See the
  model-lookup correction in [the decision log](https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#immutable-plain-file-index-generations-adr-0022-adr-0026).
- The Windows public-install verifier restores the user's registry PATH after
  its temporary install, including when verification fails.
- Requires `wayfinder` and `wayfinder_embeddings` `^0.5.0-beta.1`.

# 0.4.0

- Add `query` to CLI and MCP for exact concept metadata views and saved project query IDs. JSON/row/group contracts match the core API, disclose totals and pagination, refuse incomplete source reads and open no embedding model or index. Query performs no update check.

- Every `index`, including `index --force` and one that finds the index
  current, deletes the index generations superseded more than ten minutes
  before, so repeated forced indexes no longer leave `generation-*` folders
  and `.superseded` markers behind until the knowledge changes.
- `search` and the MCP `search` tool no longer report a concept's source
  path, such as `sources: [{resource: ../../lib/billing.dart}]`, as an
  unresolved relationship. A source that exists on disk adds no notice, and
  one that names nothing is reported as `Unresolved source: <path>`
  (`unresolved-source`).
- `index`, `search` and `wayfinder mcp` also find the embedding model that
  `EmbeddingModelCache` installed in the data directory
  (`models/arctic-embed-xs-q8_0/embedding.gguf`), after
  `WAYFINDER_EMBEDDING_MODEL`, the bundle's `models/`, `./models` and the
  source package, and only when its size and SHA-256 match the pin. A
  source-built command used to report the model missing beside a model a
  host such as Stargate had installed. When no model is found, the failure
  now lists every location searched, in order, as absolute paths, says
  that `WAYFINDER_EMBEDDING_MODEL` is not set, and names each remedy:
  setting it, reinstalling the bundle, preparing the model in a source
  checkout, or installing it into the data directory with an application
  that provisions it. It used to name only `models/embedding.gguf`, a
  relative path it had not searched alone. A cached model that fails its size
  or SHA-256 check, with no other copy found, is reported as
  `model-invalid` naming that file, and a `WAYFINDER_EMBEDDING_MODEL` that
  is empty or names no file as `model-missing` naming the setting and the
  path, instead of as a missing model.
- Quote the bundle path in generated git hooks, and reject control characters
  and a leading `-` in `--bundle`, so the path cannot become shell source.
- Fix `wayfinder mcp` command dispatch to use the server's persistent retrieval
  service instead of the one-shot CLI default. Preserve explicit Dart knowledge
  factory overrides and ordinary one-shot command behavior.
- Reuse parsed snapshots across bundles in persistent MCP services when each
  canonical index directory, generation, and reread complete JSON text are
  unchanged. Cap retained JSON at 64 MiB UTF-8 with LRU eviction; larger records
  bypass the cache. Preserve source freshness, per-call store closure, exact
  search output, and one-shot CLI behavior. Failures, missing records, and
  disconnect clear the entry.
- **BREAKING:** Search is dense-only. Remove CLI `--mode` (including dense)
  and MCP `mode`. Retired inputs are rejected explicitly; unsupported MCP fields
  are not silently discarded. Every actual search requires the verified local
  encoder and compatible vectors; there is no model-free fallback. Existing
  compatible saved indexes need no rebuild solely for this cutoff. Model/input
  identity, snapshot format, context behavior, and bundle/Profile rules are unchanged.
- Reuse a lazy encoder across serialized MCP retrieval calls. Preserve source
  freshness and per-bundle locks; evict on failure and dispose on disconnect.
- `get` and `upgrade` refuse a file or symbolic link where a Profile skill
  directory goes, as they refuse a directory without Wayfinder's marker,
  before writing anything; they used to write `wayfinder.lock` and then fail
  while moving the skill into place.
- `get`, `upgrade` and `validate` stop reading a Profile package whose rule
  tests run past ten seconds, as a `pattern` that backtracks without end can
  make them: `get` fails naming the rule, and `validate` reports
  `wayfinder/profile-timeout`, so the gate is `INCOMPLETE` (exit code 2)
  unless OKF failed it, instead of running forever. A package whose parse
  stops on an error, such as a stack overflow in a rule's tests, is reported
  the same way as `wayfinder/profile-invalid` instead of stopping the
  command.
- `get` and `upgrade` stop a Git command that writes more than 64 MiB, and no
  longer wait for a helper, such as an SSH connection master, that holds
  Git's stderr open after the command exits. A helper that holds Git's
  stdout open fails the command ten seconds after it exits, rather than
  holding it forever or reading part of its output.
- `validate` and the MCP `validate` tool warn `wayfinder/profile-skill-stale`
  for a Profile skill whose `.wayfinder-profile` marker cannot be read,
  instead of reporting `wayfinder/profile-unresolved`, so the gate no longer
  turns `INCOMPLETE` (exit code 2) over it. `get` reports such a directory as
  one it did not install, as it does an unmarked one. A marker that is not a
  regular file when checked, such as a named pipe, which made the command
  wait forever, or that is larger than 64 KiB counts the same way, and `get`
  refuses to install the skill of a Profile whose release is too long for
  its marker to stay within 64 KiB.
- `validate --fix` holds okf's exclusive bundle lock while it loads the bundle
  again, writes the generated indexes and validates, so it waits for an okf
  read or write of the bundle in another process instead of interleaving with
  it. One with nothing to write takes no lock, and a lock it cannot take, as
  in a bundle it may not write, is reported as `wayfinder/fix-failed` with
  exit code 1, as a failed write always was.
- Like okf's own writes, a `validate --fix` that writes leaves `.okf.lock` at
  the bundle root. Add `.okf.lock` to the project's `.gitignore`. `index` and
  `search` leave the file out of the bundle inventory they compare, at any
  depth, as okf's loader does; before, a bundle holding one failed `index`
  with `Knowledge changed while loading` and `search` reported the index
  stale.
- Requires `wayfinder` and `wayfinder_embeddings` `^0.4.0`.
- Project discovery, Profile resolution, selection, Profile skills and the
  graph projection now come from `package:wayfinder/project.dart`; the command
  and MCP server keep their output and exit codes.
- `validate` reads each locked package from the file `get` keeps under
  `profiles/packages/` in the data directory and runs no Git. On a cache 0.2
  wrote, which has no such files, `validate` copies each one out of its
  source's cached mirror with `git show` the first time, without fetching, so
  verdicts and exit codes are unchanged.
- **BREAKING:** `get` and `upgrade` ignore inherited `GIT_*` variables other
  than `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM`, `GIT_CONFIG_NOSYSTEM`,
  `GIT_SSH_COMMAND`, `GIT_SSH` and `GIT_SSH_VARIANT`. Move a setting such as
  `GIT_SSL_CAINFO` or `GIT_ASKPASS` into Git's configuration
  (`http.sslCAInfo`, a credential helper).
- `get` and `upgrade` run Git without prompts or hooks. SSH runs the command
  Git would choose (`GIT_SSH_COMMAND`, `core.sshCommand`, `GIT_SSH`, then
  `ssh`) with `-o BatchMode=yes` added for OpenSSH, so it fails instead of
  asking for a passphrase or host key. A Git command that writes nothing for
  five minutes is stopped; clones report progress, so a long clone keeps
  running. A second `get` on the same project fails at once while the first
  runs, and `get`s that share a Profile source wait for each other.
- `index` and `search` come from the `wayfinder_embeddings` knowledge store,
  and the MCP server's tools with them. The CLI finds the model in its
  bundle and passes it in. It does not load ObjectBox. Output and exit codes
  are unchanged except as listed below.
- Errors for an unusable index name what is wrong: `Index is missing`,
  `Index is stale`, `Saved index is incomplete or incompatible`,
  `The saved index has another configuration`, `Index belongs to another
  bundle` or `Embedding configuration changed`, each followed by
  `Run wayfinder index <bundle>.`; `Index is missing, stale or incompatible`
  is gone.
- A bundle that holds okf's `.okf.lock` indexes and searches; before, `index`
  failed with `Knowledge changed while loading`.
- Chunk IDs no longer depend on the bundle's absolute path, so equal scores
  rank the same in every worktree.
- With `WAYFINDER_EMBEDDING_MODEL` set, `index` checks the file before it
  reports a current index, and so can report one; before, it reloaded the
  model on every run. `index <bundle> --detach` checks it first too, and an
  invalid setting fails with the foreground's error and exit code 2; before,
  `--detach` reported `started` and the background run failed.
- Native bundles no longer include the `analyzer` packages or their license
  files. Search and indexing are unchanged; the CLI never chunked Dart source.
- **BREAKING:** `engine.okf` in `validate --output json` and the MCP
  `validate` tool reports the okf release the CLI runs, `0.5.1` or a later
  okf 0.5 release, instead of always `0.5.0`, and `validate --output sarif`
  names the same release in its `okf` tool extension. It no longer equals the
  `version` a Profile's `matches-generated` rule pins, which names okf's index
  generator revision and stays `0.5.0`, so a check that expects `engine.okf`
  to be `0.5.0`, or to equal that `version`, fails.
- Requires `okf` `^0.5.1`. A Profile's `matches-generated` `version` names
  okf's index generator revision, which stays 0.5.0. Index verdicts are
  unchanged, and a Profile that pins `version` to `0.5.0`, such as Bitwild
  2026.3, keeps loading. A `version` that names another revision fails to
  load with a reason that names the revision this wayfinder runs.
- Builds with `llamadart` 0.15 through `wayfinder_embeddings` 0.4.0: native
  bundles carry llama.cpp from `llamadart-native` v0.7.0-2 instead of v0.4.0,
  still CPU only. `licenses/embedding_runtime/` attributes it, and now also
  the cpp-httplib and JSON for Modern C++ code it contains. Index
  configuration version 5 names the new runtime, whose vectors differ
  slightly, so an index an earlier build wrote is not read and `index`
  builds each bundle once. Search results on the judged corpus and the OKF
  evaluation are unchanged.
- `search`, and the MCP server's `search` tool, keep working while another
  command indexes the bundle (#110): they serve the last completed index with
  a `refresh-in-progress` notice. Passages of files edited since are marked
  `source changed` (`"sourceChanged": true` in JSON) and listed in a
  `source-changed` notice. Without an index running, a stale index still
  fails. Only `index` holds a bundle's lock: a second `index` of the bundle
  still fails with `Index is busy`, and `index --detach` reports `running`.
  A search's momentary probe of that lock never makes an `index` busy.
  The MCP server's calls share its encoder one model call at a time, so a
  search no longer waits for a whole index.
- **BREAKING:** indexes are plain files in
  `indexes/bundles/<bundle key>/<configuration key>/generation-*`, and the
  `index` field of `index --output=json` names that directory. The CLI store
  does not use ObjectBox. An index in an earlier layout, Wayfinder 0.2's or
  an ObjectBox database in `indexes/<bundle-key>/`, is never read, changed
  or deleted, so the first `index` after upgrading builds each bundle again;
  delete those directories by hand to reclaim their space. Native bundles
  no longer ship ObjectBox or its license notice.
- The background-index slot, `background-index.lock`, is a `flock` lock
  (`WayfinderFileLock`) like Wayfinder's other lock files, so it excludes
  other isolates as well as other processes. It does not exclude a background
  index of an earlier release.
- The MCP server's `search` stops when the client cancels the call, or
  disconnects while it runs, before it encodes the query or scores passages,
  instead of finishing a search whose result no one reads. An `index` still
  runs to its end. The output of `search`, and of the MCP `search` tool, is
  unchanged.

# 0.2.0

- **BREAKING:** MCP `search` and default CLI text `wayfinder search` now return
  structured Markdown (`## Matches` and `## Related Context`) with
  `<path>:<lineStart>-<lineEnd>` citations, single-line concept metadata, and
  resolved `sources` entries instead of the JSON search payload. Callers that
  require machine-readable JSON must use `wayfinder search --output=json` or
  remain on `0.1.2`.
- `wayfinder mcp` without a bundle now discovers all configured project bundles,
  matching CLI project search/index. Search ranks them together with one query
  embedding, a global limit, and bundle-aware citations; index refreshes them
  all. Validate and graph return independent reports under `bundles`, with
  each validation report keeping its own gate and `exit_code`. No implicit
  indexing or partial search results are introduced. Explicit `mcp <bundle>`
  launches retain their result shapes; `WAYFINDER_KNOWLEDGE_DIR` remains an
  explicit single-bundle override. The plugin and new `setup` entries default
  to project mode. Existing entries need `wayfinder setup --force` and a host
  restart; unset the environment override for project-wide search. Bundles and
  Profile package formats are unchanged.
- Requires `ack` `^1.7.0` and `wayfinder` and `wayfinder_embeddings`
  `^0.2.0`.
- The `wayfinder` and `okfp` Homebrew formulas are removed from
  `btwld/homebrew-tap`. `wayfinder update` tells a Homebrew installation the
  formula was removed and to reinstall with the install script.
- `setup --session-hooks` adds project-local, context-only startup hooks for
  Claude, Codex, and Gemini and an `AGENTS.md` pointer for Grok. The short
  bootstrap prompts loading `use-wayfinder` and its related skills; it performs
  no indexing or network requests. Existing hooks and instructions are preserved.
- `search "<query>"` searches all project bundle paths from `wayfinder.json`;
  `--bundle <folder-name>` optionally filters one. Matches rank across bundles
  with one query embedding and a global limit, preserving bundle-aware citations.
  `index` without a path refreshes the same bundle set. Explicit paths retain
  their existing behavior and JSON; missing/stale selected indexes still fail
  search without implicit indexing or partial results.
- `wayfinder get` and `upgrade` install the skill of every locked package
  that names one in `skill`, from its locked commit, into the project's
  `.claude/skills/<id>/` and `.agents/skills/<id>/` with a
  `.wayfinder-profile` marker, keeping each file's executable bit outside
  Windows. They never replace or remove a directory
  without the marker and fail before writing the lock when one is in the
  way. They remove a marked directory whose Profile no longer ships a skill
  or is no longer locked, and rewrite nothing when every marker is current.
  A skill root that a symbolic link at the root or an ancestor places
  outside the project is never pruned, and it fails `get` before the lock
  is written when a locked Profile ships a skill to install there; the
  message names every such root.
  Text output lists each skill; `--output json` adds `skills` and
  `removed_skills`. `validate` reports a missing or outdated copy as the
  `wayfinder/profile-skill-stale` warning without changing the gate.
- A project names only the Profile it applies; the package names its parent.
  `wayfinder get` follows each package's `extends`, reading a same-revision
  parent from the child's commit, composes every chain before it writes the
  lock, and locks a flat `packages` map with one source per Profile id, its
  `git`, `ref`, and `path`, resolved to one commit. Two chains that describe
  one id with different sources fail `get` naming both sources, even when
  they resolve to the same commit. Run twice with nothing changed, `get`
  fetches nothing and leaves the lock's bytes alone. A lock in the old `profiles` shape is rewritten.
  `get --output json` reports `packages` instead of `profiles` and drops
  `direct`. Validation selects through the resolver's `select`, which never
  fetches and reports each failure as one diagnostic, including a lock whose
  chain, release or parent disagrees with the cached package, or whose
  selected package records another `git`, `ref` or `path` than the
  configuration.
- `wayfinder get` reads each configured source's `wayfinder-profile.json`
  as a format 2 package and composes the chain before writing the lock, so
  a package this engine cannot read, or a chain that does not compose,
  fails `get` with the reason and leaves the lock untouched. A
  `wayfinder.json` key is the package id, in kebab-case, and the package
  must declare that id. Bitwild is `bitwild-profile` at
  `profiles/bitwild`; no chain has to reach it. The runtime archive no
  longer ships `profile/`.
- `wayfinder validate` and MCP validation of a 2026.2 bundle,
  or any bundle with no `wayfinder.json` above it, report
  `wayfinder/config-missing` with the Profile `NOT ASSESSED` and gate
  `INCOMPLETE`, exiting 2. An in-bundle `profile.md` no longer selects a
  Profile. Stay on wayfinder 0.1.x to keep validating a 2026.2 bundle
  unchanged, or migrate it to a `wayfinder.json` binding. The runtime
  archive no longer ships the 2026.2 Profile snapshot. The worked example
  moved to `examples/bitwild`, a `wayfinder.json` project whose bundle is
  `examples/bitwild/knowledge`; run `wayfinder get examples/bitwild` before
  validating it.
- `wayfinder validate` and MCP validation end with one derived gate, `PASS`,
  `FAIL` or `INCOMPLETE`, exiting 0, 1 or 2, and list the engine's
  `wayfinder/*` diagnostics beside the findings. A run that could not assess
  everything, such as an unresolved Profile source or a link graph that
  cannot be built, is `INCOMPLETE` and never `PASS`. JSON drops
  `judgment_rules` and `automated_gate`. With `--output json` or `sarif`, a
  run that stops still prints a result carrying `wayfinder/internal-error`.
- `wayfinder get` decodes the Profile manifest and rule catalog that `git
  show` prints as UTF-8, so a non-ASCII character such as `§` no longer
  comes back as `Â§` on Windows.
- `wayfinder validate` and MCP validation report what Profile 2026.3 permits,
  such as an unresolved planned link, as summary entries: JSON `profile.summary`, a text `Summary:` block, and SARIF
  informational results. They never change the gate or the exit code. The resolver rejects
  a composed binding that declares a tag equal to a type, status, trust tier,
  or relationship name.
- `wayfinder graph` and the MCP `graph` tool add each concept's typed
  `relationships` frontmatter entries beside okf's graph. JSON keeps every
  okf key and adds a `field_edges` array; Mermaid and DOT label each added
  edge with its relationship name, quoted in Mermaid so a name containing
  `|` still parses. Search expansion follows the same
  relationships, before untyped body links, and a context hit reached
  through one carries its `relationship` name. Saved indexes stay
  compatible.
- Project bindings accept `relationships`, declared like `tags`, and the
  resolver composes them through `extends` with the same collision checks.
- `wayfinder validate --fix` writes okf's generated indexes for a Profile
  2026.3 bundle, then validates. It writes only index files that differ,
  never writes a 2026.2 bundle or one that fails OKF, and says which applied.
- `wayfinder validate` and MCP validation recognize configured Bitwild Profile
  2026.3 bundles; CLI validation accepts `--config` for an explicit project
  file. Both validate read-only from a current lock/cache; `get` and
  `upgrade` are the explicit fetching and lock-writing commands. Graph,
  index, and search do not resolve unused Profile sources. Legacy 2026.2
  bundles remain supported.
- `index --detach` runs one background index per machine; while one runs, it
  reports that and starts nothing. A background index stops after 30 minutes
  or once its bundle directory is removed. The git hooks from
  `setup --hooks` skip file checkouts, new clones and worktrees, and changes
  that leave the bundle alone; rerun `wayfinder setup --hooks` to update
  existing hooks.
- `setup --hooks` no longer adds Claude Code and Codex Stop hooks, which
  indexed after every agent turn in every workspace. Rerunning it removes the
  Stop hooks earlier releases added and keeps every other hook; search still
  reports a stale index, and the MCP `index` tool refreshes it.

# 0.1.2

- Refresh the plugin and authoring skills so they copy OKF §5 inline
  frontmatter and refuse a silent Profile release change.
- An unsupported Profile release is reported as `NEEDS HUMAN`, not a 2026.2
  judgment failure. Graph CLI filters match the MCP graph tools.

After upgrading, run `wayfinder update` so the plugin and skills refresh.
Existing 2026.2 bundles stay conformant. Profile validation, the embedding
model, the ObjectBox schema, and index configuration are unchanged.

# 0.1.1

- Recover oversized separators and identifiers without aborting bundle indexing
  or editing source files, using `wayfinder_embeddings` 0.2.0.
- Report oversized-input recoveries as structured `warnings` in completed/current
  CLI JSON and MCP index results, and escaped stderr warnings in text mode.
- Replay persisted warnings without loading the model, including foreground calls
  after detached completion; detached status acknowledgements are unchanged.
- Bump application index configuration to 3 for lossless splitting and conditional
  context omission. Existing indexes require one rebuild; source bundles need no edits.
- Harden the public installers' platform and input validation before network
  access, including an explicit error for unknown Windows architectures.

After upgrading, run `wayfinder index <bundle>` once before searching. JSON
consumers must allow the additive `warnings` field. Profile validation, the
embedding model, and the ObjectBox schema are unchanged.

# 0.1.0

- Report Profile 2026.2 and depend on `okf` ^0.5.0. `wayfinder validate` prints
  `Profile 2026.2` and treats a bundle declaring `2026.1` as an unsupported
  release. Date-only timestamps surface as okf's non-blocking
  `okf/timestamp-without-offset` advisory and leave the gate passing.

# 0.0.4

- `wayfinder graph <bundle>` prints the bundle's OKF relationship graph as JSON,
  Mermaid or DOT, filtered by type, path prefix or link resolution. MCP clients
  get a read-only `graph` tool.
- Native installs also report `sources` paths that resolve to nothing as
  validation advisories, and no longer treat adjacent footnote references
  (`[^a][^b]`) as a missing-source error. The pub.dev package gains both
  with the next `wayfinder` core release.

# 0.0.3

- Homebrew installations are directed to the install script because the formula
  is no longer updated.

- `wayfinder index` returns without loading the model when the saved index
  already matches the bundle, and reports `current` in JSON output.
- `index --force` discards the saved index and re-embeds every passage.
- `index --detach` returns at once and indexes in the background only when the
  bundle changed.
- `wayfinder setup --hooks` refreshes the index after Claude Code and Codex
  turns and after git pulls, checkouts and rebases.

# 0.0.2

- `wayfinder skills install|status|remove` installs the bundled agent skills for
  Claude Code, through the `wayfinder` plugin when the `claude` CLI is available,
  and for `~/.agents/skills` readers such as Codex.
- `wayfinder setup` adds the Wayfinder MCP server to a project's `.mcp.json`.
- `wayfinder update` upgrades installer-managed runtimes and refreshes skills
  and the plugin. Interactive commands mention a newer release at most daily.
- Native bundles include the skill family.

# 0.0.1

Application moves from wayfinder to wayfinder_cli. The executable remains wayfinder, including MCP. Core validation comes from wayfinder; native installs no longer require okfp.

# Changelog

## 0.0.1-dev.1

- Use the `wayfinder_embeddings` package for retrieval.
- Preserve saved indexes across the library rename; write compatible schema markers.
- Support `WAYFINDER_EMBEDDING_MODEL` while retaining the legacy override.
- Align package setup, native builds and documentation with Wayfinder naming.

## 0.0.1-dev.0

- Validates explicit local OKF bundles through the existing OKF Profile checks.
- Indexes and searches bundle passages using verified local embeddings and
  persistent ObjectBox storage, preserving original citations.
- Reuses compatible vectors and rejects stale or incompatible indexes.
- Serves validation, indexing, and search over MCP stdio.
- Keeps contextual Profile judgment explicitly unassessed by automated checks.

Indexing and search require separately prepared model weights and native
libraries. The Dart package does not include the complete native runtime bundle.
