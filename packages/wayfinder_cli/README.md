# Wayfinder

Search the current project's configured local OKF bundles. Resolve a configured
Profile source with `get` before read-only validation:

```bash
wayfinder get .
wayfinder validate ./knowledge
wayfinder upgrade .
wayfinder graph ./knowledge --output mermaid
wayfinder index
wayfinder search "How do I regain account access?"
wayfinder search "How do I regain account access?" --bundle knowledge
```

Project search/index discover the nearest `wayfinder.json` from the current
folder and use its `applies_to` paths. Without one, a conventional `knowledge/`
directory is supported. Discovery stops at a Git repository boundary. Bundle
filters use folder names; ambiguous names require an explicit path. These
commands do not fetch Profile sources or install bundles.

`get` and `upgrade` also copy the bundles of the project's
[knowledge sources](../../docs/wayfinder-configuration.md#knowledge-from-other-repositories)
into `.wayfinder/knowledge/`. Project search, index, lookup and query read
those copies, named `<source id>/<folder name>`, and warn on stderr about a
source without a current copy. A source that `get` cannot fetch does not stop
the rest, and the command exits with 2.

Search ranks matches across all selected bundles with one query embedding and
one global `--limit`. Project JSON adds `bundles`, plus `bundle` and `bundlePath`
on each hit; text citations include the project-relative bundle path. Source
paths, line numbers, status, and relationship context remain available. A missing
or stale selected index fails the search, rather than silently returning a subset,
except while another command refreshes it: then search serves the last completed
index with notices (see [Local storage](#local-storage)).

The explicit `index <path>` and `search <path> "<query>"` forms retain their
single-bundle JSON shape and ignore neighboring configuration. Background
indexing (`--detach`) continues to require an explicit path.

Index and search always use local embeddings. Validation runs the existing
OKF and the Profile checks its `wayfinder.json` selects and retains their output and exit
codes. Validation never assesses the judgment a Profile's skill asks for.
For projects with direct Git Profile sources, `get` writes or reuses
`wayfinder.lock`; `upgrade` refreshes a branch or tag. Git runs without
prompts or hooks and stops a command that writes nothing for five minutes. It
ignores inherited `GIT_*` variables except those that choose Git's
configuration files or SSH command (`GIT_CONFIG_GLOBAL`, `GIT_SSH_COMMAND`,
`GIT_SSH` and their siblings), and runs your SSH command, `core.sshCommand`
included, in batch mode when it is OpenSSH. Configure credentials in an SSH
agent, `~/.ssh/config`, `core.sshCommand` or a Git credential helper. A second
`get` on the same project fails at once while the first runs. CLI and MCP
`validate` use a current lock and may restore a missing package snapshot
from local Git objects. Neither fetches or changes the lock. An unresolved
Profile leaves the independent OKF result available. When the selected
chain has a `matches-generated` rule, `validate --fix` first writes okf's
generated indexes, then validates, holding okf's bundle lock while it
writes. Taking that lock leaves `.okf.lock` at the bundle root, as okf's own
writes do; add `.okf.lock` to the project's `.gitignore`. `index` and
`search` ignore it. `--fix` never writes a bundle without a selected Profile
or one that fails OKF. A bundle with no `wayfinder.json`
above it reports `wayfinder/config-missing`. `graph`, `index`, and `search`
do not resolve Profile sources. See the
[configuration guide](https://github.com/btwld/wayfinder/blob/main/docs/wayfinder-configuration.md).

## Native installation

For indexing and search without a Dart SDK, install the complete runtime from
[the installation guide](https://github.com/btwld/wayfinder/blob/main/docs/install.md).
It includes Wayfinder with OKF and Profile validation, the embedding model and required native libraries.
The GitHub repository hosts the source, plugin and native release archives.

## Dart installation

Requires Dart 3.11.0 or later. Unversioned activation installs the latest
compatible stable release.

```bash
dart pub global activate wayfinder_cli
wayfinder validate ./knowledge
```

Add the Dart pub cache's `bin` directory to your `PATH` if `wayfinder` is not found.
Validation and MCP discovery work without model weights. Indexing and search
also require the verified embedding model and native libraries; pub.dev does
not distribute these assets with this package. Use the native installer above, or the source preparation and bundle build
below, for the complete retrieval installation.

## Source development and packaging

From the workspace root:

```bash
dart pub get
dart run melos run wayfinder_embeddings:prepare
dart run wayfinder_cli:wayfinder get examples/bitwild
dart run wayfinder_cli:wayfinder validate examples/bitwild/knowledge
dart run wayfinder_cli:wayfinder index examples/bitwild/knowledge
dart run wayfinder_cli:wayfinder search examples/bitwild/knowledge "How is reporting implemented?"
dart run tool/build_wayfinder.dart --offline
```

The build creates `build/wayfinder/bundle/bin/wayfinder` with native libraries and
the pinned 46.22 MB Arctic XS F16 model. Distribute the whole `bundle/` directory.
Model size is only part of the installation size. `--offline` requires staged
or cached model weights; native build hooks have their own cache.

Preparation downloads and verifies model weights. It generates no document
embeddings. Runtime inference loads verified local weights through llamadart;
there is no model download command or external embedding service.
Source runs resolve the prepared embedding package's model/library. Packaged
runs resolve their own assets independently of the current working directory.

## Embedding lifecycle

| Action | Embedding work |
| --- | --- |
| `validate` | None |
| First `index` | Fit passages to the tokenizer, embed them and persist a completed snapshot |
| Repeat `index`, nothing changed | None; returns without loading the model |
| Repeat `index` after edits | Reuse compatible vectors; encode changed/new inputs and remove deleted passages |
| `index --force` | Discard the saved index and re-embed every passage |
| `search` | Read the last completed generation and encode only the query; an index running meanwhile is not waited for |

Titles/headings are part of document embedding inputs. Other metadata and
citation-only updates can refresh without inference. Passage shifts can change
IDs and cause additional re-encoding. An unchanged index in the preferred
format needs no new generation. `--force` rebuilds from scratch
into a new generation, which replaces the old one only when it completes;
searches meanwhile keep reading the old one.

Use `wayfinder index --progress` to see foreground progress on stderr, even
with `--output=json`. For example, `Progress [2/3] embedding 32/33` means the
second of three selected bundles has embedded 32 of 33 inputs that need
new vectors. An unchanged index may report only `scanning`. A format
conversion can go from `scanning` to `publishing` without loading the model.
Wait for the command's result and exit code to determine success.
`--detach` ignores `--progress`.

`--detach` returns at once and indexes in a background process only when the
bundle changed; the refresh hooks use it. One background index runs per
machine: while one runs, `--detach` reports it and starts nothing. A background
index stops after 30 minutes, or as soon as its bundle directory disappears;
index a large bundle for the first time in the foreground.

### Oversized-input recovery and warnings

Indexing losslessly subdivides oversized passages, including long separators and
identifiers, using the actual tokenizer. If a derived title/heading prefix
prevents fitting, indexing retries that original chunk without the prefix.
Source files are never edited; fitted fragments reconstruct each pre-fit passage,
not the entire document. Metadata and source citations remain available. An
irreducible body-only input or a tokenizer/inference error still fails indexing.

Completed and current foreground index results include `warnings` (an empty
array when none). Each warning has `code`, `sourcePath`, `lineStart`, `lineEnd`,
and `affectedChunks`, counting original chunks once per code and enclosing their
line ranges. Codes are `oversized_segment_split` and
`embedding_context_omitted`; ordinary whitespace splitting is silent. Warnings
are sorted by source path, then code.

Human-readable indexing prints warnings to stderr with single-line escaped paths.
CLI JSON and MCP return the same structured warnings in their existing payload;
MCP still uses one JSON text block. Successful recovery keeps exit status 0.
Saved warnings replay on current-index calls without loading the model. Detached
launch/current/running acknowledgements keep their status-only shape; once a
background index completes, the next foreground call reports its saved warnings.
Consumers enforcing a closed JSON response shape must allow the new `warnings`
field. The CLI warns about unindexed assets, and foreground JSON and MCP results
list their paths in `unindexedFiles`.

This changes application index configuration to version 4 (excluding
`Attested Computation` body passages from embedding while retaining their
metadata and graph relationships). Run
`wayfinder index <bundle>` once to rebuild even if source bytes are unchanged;
subsequent unchanged calls reuse the index. Snapshot version 1 remains readable
with additive recovery fields. No bundle migration, Profile release, model change,
or storage schema change is required. New fragment boundaries or omitted context
can change retrieval results. Failed rebuilds preserve the previous generation,
but search still rejects stale or configuration-incompatible indexes; there is
no automatic fallback to old vectors.

Index configuration version 5 names the llama.cpp runtime it was built
with, `llamadart-native` v0.7.0-2 through llamadart 0.15. Its vectors differ
slightly from earlier runtimes', so an index from an earlier configuration is
not read, and `wayfinder index <bundle>` builds it once.

When upgrading from Arctic XS Q8_0, install the F16 bundle or repeat the
[source preparation](#source-development-and-packaging). Update any model
override to point to F16. Run `wayfinder index <bundle>` once per bundle.
Wayfinder keeps the previous index separate and never mixes the two models'
vectors.

Native first-use initialization remains variable. Reusing document vectors
does not remove model startup or the first query's inference cost; later
launches are faster.

After editing knowledge files, run `wayfinder index` again. Search detects an
absent, stale or incompatible index and reports the indexing command; it does
not silently change retrieval methods or update document embeddings.

`graph` reads the live bundle and projects the ordinary OKF relationship
graph, plus each concept's typed `relationships` entries ([engine contract §5.5](../../implementation/okf-implementation-guide.md#55-vocabulary-and-frontmatter-keys))
beside it: JSON keeps every okf key and adds them as `field_edges`, and Mermaid
and DOT label each one with its relationship name. Search expansion follows
the same typed relationships. It does not open the search index or model.
`--output` is `json` (default), `mermaid`, or `dot`. Mermaid and DOT are text for an
external preview such as mermaid.live; they are not a rendered picture.
Repeatable `--type`, `--path-prefix` and `--resolution` select an induced
subgraph, matching `okf graph`. Load findings print the OKF report and
refuse a graph.

The validate, index and search commands accept `--output=json`. Validate
also accepts `--output=sarif`, a SARIF 2.1.0 log of the same findings for
code scanning upload; a location inside the working directory is relative to
the `WORKINGDIR` base the log records, and one outside it is an absolute
file URI. A `--fix` that cannot write a file marks the invocation
unsuccessful and records the reason as a tool execution notification.
Search also accepts `--limit=1..100`
(default 5). Query text is one quoted argument. Results include original paths,
line ranges, metadata, similarity, context inclusion reasons, and notices for links and source paths that do not resolve.
All lifecycle states remain eligible and status is displayed. Ranked passages
are candidates; verify the supporting text before answering.

Validation exits 0 for gate `PASS`, 1 for `FAIL` and 2 for `INCOMPLETE`, which
covers usage and I/O errors and any run with an error diagnostic. With
`--output json` or `--output sarif`, a run that stops still prints a result
carrying the `wayfinder/internal-error` diagnostic. Index/search return 0 on success and 2 when they
cannot complete, including stale indexes, an index another command is running
and missing model assets.
An empty result set is a successful search. Graph returns 0 on success, 1 when
load findings refuse a graph, and 2 for usage or I/O failure.

### Embedding model lookup

Set `WAYFINDER_EMBEDDING_MODEL` to select a verified local model file. An
invalid explicit setting fails instead of selecting another model: `index`,
including `index <bundle> --detach`, checks it even when the saved index is
current. Without it, the command uses the first model it finds in the
installed bundle's `models/`, in `models/` under the current directory, in
the `wayfinder_embeddings` package during source development, and then the
model an application installed with `EmbeddingModelCache` in the data
directory (`models/arctic-embed-xs-f16/embedding.gguf`, under
`WAYFINDER_DATA_DIR` when it is set). It uses that cached copy only when its
size and SHA-256 match the pinned model. When it finds none, the failure
lists each location it searched, in order, and what puts a model there; a
cached copy that fails the check is reported as such rather than as missing.

Native builds include the embedding runtime, model, SQLite and sqlite-vec.

## MCP server

```bash
wayfinder mcp
```

Configure a local MCP host to launch the packaged executable. For hosts using
the common `mcpServers` configuration shape:

```json
{
  "mcpServers": {
    "wayfinder": {
      "command": "/absolute/path/to/bundle/bin/wayfinder",
      "args": ["mcp"]
    }
  }
}
```

Launch from the consuming project. With no bundle argument, MCP uses the same
project discovery as CLI search/index: all `applies_to` paths in the nearest
`wayfinder.json`, or the conventional `knowledge/` fallback. It reads configuration
on each call without resolving Profile sources. No per-query bundle list is needed.
Search ranks across these bundles with one query embedding and a global limit;
its Markdown output (`## Matches` and `## Related Context`) is the same as
project CLI text search, including bundle-aware `<path>:<lineStart>-<lineEnd>`
citations, essential metadata, and resolved local source links.
Index refreshes them all. Validate and graph return a `bundles` array containing
each bundle's independent report with `name` and project-relative `path`;
each validation report retains its own gate and `exit_code`.

`wayfinder mcp <bundle>` still binds every tool to that single bundle. With no
positional argument, a nonblank `WAYFINDER_KNOWLEDGE_DIR` also selects one
explicit bundle. Unset that variable to search all configured bundles. The
process serves stdio; stdout is reserved for JSON-RPC.
Five tools are available.

- `validate` and `index` take no arguments. They return JSON with one report
  per project bundle, or the selected bundle's result directly. Validation
  findings and the gate are part of a completed report.
- `search` takes `query`, an optional `limit` (1–100, default 5) and optional
  `statuses` and `includeCoverage`. It returns one Markdown text block.
- `query` takes a live query or a saved ID. It returns top-level `rows` or
  `groups`, totals and a single page across bundles.
- `graph` accepts `types`, `path_prefixes` and `resolutions`. It returns
  versioned graph JSON per bundle. Mermaid and DOT are CLI formats.

For invalid tool arguments, check the [MCP error behavior by protocol
version](../../docs/queries.md#mcp-and-dart).

Use `index` explicitly before the first search and after source edits. It saves
document embeddings in the same local app-data directory used by the CLI.
Discovery and validation work without a model. Search reports missing/stale
indexes, except while a refresh runs, and never indexes implicitly. The host can require approval for index's
local writes. There is no per-call bundle override. Search uses dense retrieval
only; a verified local encoder is required. Unsupported request fields, including
retired `mode`, are rejected.

To receive `notifications/progress` for `index`, give each active
`tools/call` a distinct string or integer `params._meta.progressToken`.
Leave `arguments` empty. The sequence increases across bundles, with no
total. Messages identify the bundle by number. Updates can be skipped,
so use the tool response to determine success. A later bundle can fail
after an earlier one has been indexed.

The server keeps one lazily opened encoder across index/search calls; they use
it one call into the model at a time (a batch of passages or one query), so a
search runs between an index's batches instead of after it. The CLI delegates
MCP retrieval ownership to the server, so `wayfinder mcp` uses this persistent
lifetime. An explicit Dart `knowledge` factory override keeps the caller's
chosen lifetime. Each call still checks source freshness. An encoder failure
evicts that encoder. A busy refusal or cancellation alone leaves it available.
Disconnect drains accepted calls and disposes the encoder. The service also
retains parsed snapshots in an
LRU cache bounded by 64 MiB of UTF-8 JSON text across bundles. Every call rereads
the pointer and snapshot text; reuse requires the same canonical index directory,
generation, and complete text. Changed, missing, or invalid records, failed
retrievals, and disconnect clear the affected entry (or cache on dispose). Larger
records bypass the cache. This avoids repeated parsing and graph reconstruction
for unchanged snapshots across multi-bundle searches; it retains no open store or
search response and skips no source freshness check. One-shot CLI commands do not
cache snapshots and still load their own model. Configure the host's
tool timeout for first-use startup and the size of the corpus. A second `index`
of a bundle while one runs returns a busy error; `search` meanwhile serves the
last completed index with a `refresh-in-progress` notice, as the command does.
A `search` the client cancels stops before its next step, such as encoding
the query or scoring passages, and so does one still running when the client
disconnects. On disconnect, other active operations finish, an `index`
included, and release their resources; cancellation does not roll back
indexing. The
server projects the ordinary OKF graph and does not expose upstream OKF's
concept-authoring write tools. See [Project the ordinary OKF graph](../../knowledge/architecture/project-the-ordinary-okf-graph.md).

The `mcp_dart` stdio transport defaults to a 10 MiB incoming frame limit;
oversized client requests close the transport.

Tool argument contracts use Ack through `ack_mcp_dart`; versions are in the
[package manifest](pubspec.yaml). The adapter applies the search
default and normalizes integral JSON numbers before the callback. It preserves
the advertised nonblank query, 1–100 limit and closed-object constraints.

See [Serve MCP over the CLI's services](../../knowledge/architecture/serve-mcp-over-shared-services.md) for the MCP adapter's
decision rationale.

### Skills over MCP

A complete native runtime also serves the five generic Wayfinder skills over
the [MCP Skills extension (SEP-2640, beta)](https://skills.extensions.modelcontextprotocol.io/specification/beta/skills).
Both project and single-bundle servers offer the same catalog. No model,
index or project configuration is needed to discover it.

1. Check `server/discover` for `capabilities.extensions["io.modelcontextprotocol/skills"]`
   and `resources`. Use MCP 2026-07-28 request metadata.
2. Use `skills/list` for the catalog or `skills/get` with the full entry URI,
   such as `skill://wayfinder/use-wayfinder/SKILL.md`. Each entry gives the
   frontmatter, byte sizes and SHA-256 digests. The family fits on one page.
3. Review and approve each skill in the host. Read the selected instructions
   and supporting files via `resources/read` as needed. Verify bytes against
   the manifest and keep approvals separate for each server and skill.
   For example, the operations reference is
   `skill://wayfinder/use-wayfinder/references/operations.md`.

The server snapshots the bundled files on startup. Restart after updating.
Only the shipped files are addressable. Project files, installed Profile
skills and user skill directories stay outside this catalog. Loading guidance
grants no additional tools or write access.

Hosts without the extension can use ordinary MCP resources or the installed
skills. Reading a resource alone does not activate a skill. If the runtime
lacks a complete skill family (including Dart-only installs), the five tools
remain available. Use the native bundle for MCP skill discovery.

## Agent skills, project setup and updates

```bash
wayfinder skills install [--agent=all|claude|agents]
wayfinder skills status
wayfinder setup [<project>] [--bundle=<path>] [--hooks] [--session-hooks]
wayfinder update [--check | --version=<version>] [--bundle=<path>]
wayfinder cleanup [--dry-run]
```

Native installers keep the active and previous working releases and clean up
obsolete runtimes with recorded ownership and no running processes. Run
`wayfinder cleanup --dry-run` to see what would be removed and why other
entries are kept. Run `wayfinder cleanup` to apply those checks, including
after stopping an older MCP server. Installations from older scripts remain
unmanaged. Use `update --bundle <path>` to inspect a bundle's index after
activation. For rollback, model changes and Profile migration, see the
[installation guide](../../docs/install.md#upgrade-and-troubleshoot).

Native bundles include the skill family. `skills install` uses the `wayfinder`
Claude Code plugin when the `claude` CLI is available, otherwise copies the
skills to `~/.claude/skills`. It also copies them to `~/.agents/skills` for Codex
and other Agent Skills clients. It marks its copies and never replaces or
removes a skill it did not install. `setup` adds project-wide `wayfinder mcp` to a
project's `.mcp.json` and preserves other servers; `--bundle=<path>` instead
binds it to one bundle. To replace an existing single-bundle entry, run
`wayfinder setup --force`, unset `WAYFINDER_KNOWLEDGE_DIR`, and restart the host.
Run `setup --hooks` at the Git root. It refreshes the selected bundle after
pulls, branch switches, rebases and amendments affecting it. File checkouts
and new worktrees do not trigger indexing. With project-wide MCP the hooks
target `knowledge`. For other layouts, index explicitly or pass
`--bundle=<path>` to restrict **both** hooks and MCP to that one bundle.
Nested setup leaves the parent hooks path unchanged.

Setup checks the requested files and existing hooks before writing.
`--force` authorizes replacing only the Wayfinder entry in `.mcp.json`.
Move customized hook scripts aside deliberately or integrate them manually.
Setup removes only recognized historical Stop commands, preserves unrelated
groups, and reports files that it could not safely restore after a failure.
Use `update --check` for stable discovery and `update --version=<version>`
for an explicit install. Combining the two returns exit 2.

`setup --session-hooks` separately installs context-only `SessionStart` hooks
for Claude, Codex, and Gemini, plus a managed `AGENTS.md` pointer for Grok, whose
startup hooks ignore stdout. The short message prompts loading `use-wayfinder`
and its references to the author, adopt, and assess skills. Install the skills
first, then review/trust the local hooks in the client. Startup does no indexing
or update checks. See the [installation guide](../../docs/install.md#agent-skills-and-mcp).

`update` reruns the release's verified installer for installer-managed
runtimes, then refreshes the skills and plugin. A Dart installation prints its
upgrade command instead. The Homebrew formula was removed, so a Homebrew
installation is told to reinstall with the install script. Interactive commands also print a one-line
stderr notice when a newer stable release exists. That check is the only
network request Wayfinder makes on its own: at most once a day it reads the
GitHub Releases API and sends no bundle content. It skips `mcp`, `query`, `lookup`,
`prune` and `session-context`, non-interactive stderr, and environments with
`CI` or `WAYFINDER_NO_UPDATE_CHECK` set.

## Local storage

Wayfinder stores each index under a hash of the canonical absolute bundle
path, then a hash of the index configuration: chunking, snapshot and vector
encoding, and the model's identity. Separate worktrees get separate indexes;
symlink aliases resolve to the same root. Moving a bundle requires indexing its
new location, and a release that changes the configuration builds each index
once in a directory of its own.

- macOS: `~/Library/Application Support/Wayfinder/indexes/bundles/<bundle-key>/<configuration-key>/`
- Linux: `$XDG_DATA_HOME/wayfinder/indexes/bundles/<bundle-key>/<configuration-key>/`,
  defaulting to `~/.local/share/wayfinder/indexes/bundles/<bundle-key>/<configuration-key>/`
- Windows: `%LOCALAPPDATA%/Wayfinder/indexes/bundles/<bundle-key>/<configuration-key>/`

An index directory holds `writer.lock`, a `current` pointer and immutable
generations, each with one `generation-<id>/index.sqlite` containing the index
record and its float32 vectors. The first `index` after upgrading republishes
a current, verified plain-file generation without embedding. Older CLI
releases rebuild a SQLite index from sources when asked to index, which
embeds the passages again. See the [storage driver](../wayfinder_drift/README.md).

`wayfinder status <bundle> [--output=json]` checks the saved record and every
vector against its checksum without loading a model. It reports `missing`,
`current`, `stale`, `incompatible`, or `refreshing`. Search checks the saved
record and vector shape but does not verify the full checksum.

Wayfinder 0.2 kept one index per bundle directly under `indexes/<bundle-key>/`,
with a different bundle key, and earlier 0.3 builds kept ObjectBox databases in
`indexes/<bundle-key>/<configuration-key>/`. This version never reads, changes
or deletes either, so the first `index` after upgrading builds the index again;
delete those directories by hand to reclaim their space. The index lifecycle is
the `wayfinder_embeddings` knowledge store library
([its guide](../wayfinder_embeddings/README.md#knowledge-store)).

`WAYFINDER_DATA_DIR` overrides the app-data root for isolated runs. It must be
outside the knowledge bundle. The model is shared by the installation; query
vectors and history are not written to disk. The saved snapshot holds a complete
copy of the indexed bundle text with its metadata, so `wayfinder index` places that
knowledge in per-user application data on every machine that runs it. Nothing
leaves the machine; deleting the index directory removes the copy, and indexing
rebuilds it from the original bundle.

An installed `wayfinder` loads the model from its own bundle. A source checkout's
`wayfinder_embeddings:prepare`, and an application that embeds
`wayfinder_embeddings`, download it once into `models/<model-id>/` under the
same app-data root; deleting that directory costs one download.

`get` can read committed objects directly from the project's own repository.
Other Git sources use bare mirrors under `profiles/`. Package snapshots under
`profiles/packages/` support offline validation. A cache from Wayfinder 0.2 has
no package files. In that case `validate`
copies a missing one out of its source's mirror once, without fetching, and
runs no Git after that. `profiles/<source>.lock` lets one `get` at a time
refresh or read a source, and others wait up to two minutes;
`projects/<project>.get.lock` records the project it guards.
`background-index.lock` lets one `index --detach` run at a time. These locks
hold across processes and isolates; keep the data directory on a local disk.

Run `wayfinder prune --dry-run` to inspect Profile mirrors and owned clone staging
in this user's data directory. Add `--output json` for automation. The command
requires `--dry-run`. It creates no locks or usage records, contacts no remote
and leaves indexes, models, packages, skills and Git objects untouched.

The report lists entries unused for 30 days, missing local sources confirmed
by listing the parent, pending deletion retries and old staging directories.
Each key names an entry under `profiles/`. The `kind` field distinguishes
`mirror` from `cloneStaging`. An inspection without an existing
lock is provisional. Busy entries are skipped. Inspection errors return exit 2
with the affected keys. Size estimates count regular file lengths, omit links
and can be unknown for large or unreadable trees. Shared objects can make the
space reclaimed smaller.

Treat every candidate as a request for review. Matching refs cannot prove that
another copy holds a locked commit. Evicting a mirror leaves snapshots and
installed skills in place, but reinstalling a skill can fail even after a fetch.

For saved indexes, only writers lock. `index` holds the bundle's `writer.lock` for its whole run, so
a second `index` of the bundle fails with `Index is busy`. `search` holds no lock:
it reads the generation `current` names, which never changes, so it keeps working
while an index runs. To tell whether an index runs, it probes `writer.lock` for
an instant, which a starting `index` waits out rather than report as busy.
Indexing writes a complete new generation and replaces `current` atomically, so
a search reads either the old generation or the new one, never a partial one;
on Windows the replacement waits for searches that have `current` open. A
failed index preserves the previous generation.
While another command holds `writer.lock`, `search` serves the last completed
generation even when files changed since: the output adds a `refresh-in-progress`
notice, and for edited files a `source-changed` notice, and marks their passages
`source changed` (`"sourceChanged": true` in JSON); reread those lines in the
files. With no index running, a stale index is refused as before. A superseded
generation stays for ten minutes after the index that replaced it, so a search
that started just before still finds it; a later index deletes it. A search
that loses that race reads `current` again.

Source-content rechecks detect observed edits; they are not an OS filesystem
snapshot. The adapter scores eligible vectors exactly, so work increases with
corpus size. There is no background watcher or navigation-file generation.

## Verification

```bash
# From this package:
dart test
# From the workspace root, after building:
python3 tool/verify_wayfinder.py build/wayfinder/bundle --output=build/wayfinder-checks.json
python3 tool/verify_wayfinder_mcp.py build/wayfinder/bundle --output=build/wayfinder-mcp-checks.json
```

The native check copies the bundle to a temporary location and uses fresh
processes for indexing/search, vector reuse, updates/deletions, missing/corrupt
models, cross-process locking, searching while another process indexes, and
crash-lock recovery. It checks validation
without a model and preserves the old index after an indexing failure.
The checked-in fixture is generic; it is not a conformant profile template or
independent model-quality benchmark. The [CI workflow](../../.github/workflows/ci.yml)
runs these checks on the supported native targets.

See [Run explicit local operations from one CLI](../../knowledge/architecture/run-explicit-local-operations.md) for the application decision
and [Embed with a verified local model](../../knowledge/retrieval/embed-with-a-local-model.md) for model and
ranking limitations.

CLI and MCP search share the ACK query, limit, and default contract. The CLI
converts integer argument text before validation; MCP accepts JSON integers,
including integral JSON numbers such as `2.0`. Invalid arguments fail before
opening retrieval resources. Whitespace-only queries include Unicode NEXT LINE
(`U+0085`), preserving the CLI rule in MCP as well.

## Filter search by frontmatter

```sh
wayfinder search "navigation" --tag routing --require-tag mobile --type Guide
wayfinder search "navigation" --description-contains "deep links" --status stable
```

`--tag`, `--type`, `--status`, and `--path-prefix` accept comma-separated or repeated values;
any value within one field may match. Every `--require-tag` must match.
Different fields combine with AND. Tags, types, and statuses match exact,
case-sensitive identifiers; absent status matches `stable`, and custom statuses
are preserved. `--title-contains` and `--description-contains` match literal,
case-insensitive substrings. Missing or non-string fields do not match text
filters. Empty filter values are errors.

Filters apply before ranking and also constrain relationship context. They work
with project search, `--bundle`, and explicit bundle paths. They do not change
ranking, write the index, or generate document embeddings. The query is still
required. For MCP, pass a nonempty list of distinct statuses such as
`"statuses":["stable"]` to filter by effective status before ranking. Omit
it to retain historical matches. The other metadata flags are CLI options.
`"includeCoverage":true` appends the count of visible assets excluded from
the served index per bundle, or `unknown` if unavailable. The report names
up to ten bundles, without listing assets. During refresh, counts describe
the previous generation. Coverage is independent of status filtering.
Project JSON context now includes `relationship` on typed links, as in
single-bundle JSON. Strict consumers should allow this optional field.

## Look up an identifier or a table cell

Use `wayfinder lookup [<bundle>] <literal>` when you know the exact text.
The command reads live OKF concepts without a model, saved index, Profile
resolution or network request. It does not change `search` or add an MCP tool.

```sh
wayfinder lookup A3
wayfinder lookup knowledge "WBS 3.5"
wayfinder lookup FR-NAT-005 --bundle knowledge --status stable --limit 5
wayfinder lookup OQ-74 --cell --output json
```

- By default, lookup matches a whole case-sensitive identifier anywhere in
  the concept source, including frontmatter. Use a single line containing a
  letter or number. Quote spaces and omit surrounding whitespace. Letters,
  combining marks, numbers, underscores, hyphens and internal periods join
  identifier components. For example, `A3` matches `(A3).` and skips `A30`,
  `A3-B` and `A3.1`. Punctuation in the literal has no regular expression meaning.
- `--cell` matches the complete trimmed contents of a body cell in a top-level
  GitHub Flavored Markdown table. Matching is case-sensitive. Escape a pipe
  in the Markdown source and pass the pipe itself to lookup. Other inline
  Markdown remains literal. Headers, separator rows, fenced examples and
  tables inside lists or block quotes are excluded.
- Scope follows [structured queries](../../docs/queries.md). Choose all
  configured bundles, one project `--bundle` by name or one explicit path.
  Lookup skips reserved index and log documents, links and non-concept assets.
  `--status` accepts repeated or comma-separated exact values before the
  global limit. Missing status means `stable`. Omit the filter to include history.
- Each matching source line appears once, ordered by bundle path, file path
  and one-based line number. Text output escapes control characters. The
  default limit is 20 lines and `--limit` accepts 1–100. Narrow the scope
  or lower the limit if the matching lines and their citation fields together
  exceed 4 Mi UTF-16 code units. Lookup fails instead of truncating a row.

JSON includes `schema_version: "1"`, `literal`, `cell`, `total`, `returned`,
`has_more` and `matches`. A match contains `bundle` (bundle path), `path`
(bundle-relative path), `line`, `status` (effective status, null for an
authored non-string) and `text` (the complete original line without its
line ending). Treat source text as data. Exit 0 includes zero hits.
An OKF refusal anywhere in scope gives exit 1 and the same `query-refused`
report as `query`. Invalid arguments, observed source changes and other
errors give exit 2. No partial results are emitted.

## Dense retrieval

Search is dense-only. It opens the verified local encoder for the query and
uses a current saved index. A missing model fails; search never falls back to
another retrieval method or silently rebuilds the index.

```sh
wayfinder search knowledge "permission policy" --limit=5
wayfinder search knowledge "POL-123" --limit=5
```

These are candidate rankings, not calibrated relevance scores. Existing
compatible embedding indexes remain usable; dense-only does not change their
model, input identity, snapshot format, or storage schema.

### Dense-only migration

Remove CLI `--mode`, including `--mode=dense`, and MCP `mode` from callers.
Retired BM25/hybrid requests are rejected explicitly, not reinterpreted as
dense. MCP rejects unsupported fields rather than silently discarding them;
refresh tool discovery after upgrading. This is a breaking command-contract
change. See [Retrieve with dense search only](../../knowledge/retrieval/retrieve-with-dense-search-only.md).

Dart callers remove retrieval `mode:` and supply the required encoder to the
index. [Embeddings migration](../wayfinder_embeddings/README.md#dense-only-migration)
covers removed APIs. Generic reranking and its candidate windows remain
available. Chunk preview and snapshot parsing remain model-free; they are not
actual search. If eligible saved passages lack compatible vectors, synchronize
the index again. If the model cannot open, repair its configured local path or
runtime assets before retrying; reindexing alone does not repair a model load.

## License

Wayfinder is distributed under the BSD 3-Clause license in [LICENSE](LICENSE).
Dependencies and separately downloaded models/native libraries retain their
own licenses. The repository's OKF Profile materials retain their existing
license.

## Structured knowledge queries

See the [query guide](../../docs/queries.md) for exact live concept queries and saved views through the core Dart API, CLI and MCP. Queries need no model/index and preserve Profile and search behavior.
