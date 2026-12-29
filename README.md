# Wayfinder

Wayfinder validates and searches project knowledge kept beside code.

## Core concepts

- **A bundle is portable Markdown:** concepts with [OKF](skills/author-knowledge-bundle/references/OKF-0.2.md) YAML metadata, indexes and a log.
- **Authority runs OKF → engine contract → Profile.** Profiles add team rules without redefining OKF. Bitwild is optional; no Profile is a required base.
- **Configuration selects; the lock pins.** `wayfinder.json` chooses the Profile source, `get` pins its Git revision, and validation uses the local lock/cache without fetching.
- **Validation is conformance:** `PASS` (exit 0), `FAIL` (1), or `INCOMPLETE` (2). It does not establish truth, relevance or sound judgment.
- **Search is local and explicitly indexed.** It returns cited evidence, not answers. During refresh it can return the previous snapshot with notices; verify changed sources before relying on them.
- **Source files are authoritative.** Search indexes and graph views are derived and rebuildable.
- **Skills separate mechanics from conventions.** Generic skills handle OKF and Wayfinder; each Profile's skill carries its judgment.
- **Libraries power CLI and MCP.** Public Dart APIs support embedding. Project knowledge belongs in the project's bundle; this repository holds reusable tools, Profiles, illustrative examples and its own bundle, [`knowledge/`](knowledge/index.md).

## Install

On macOS Apple Silicon or Linux x64:

```sh
curl -fsSL https://raw.githubusercontent.com/btwld/wayfinder/main/tool/install.sh | sh
```

For Windows PowerShell, upgrades, plugin setup and troubleshooting, see the
[installation guide](docs/install.md). Native bundles include the local model
and libraries; no Dart SDK or external embedding service is needed.

## Getting started

In a project with a configured `knowledge/` bundle:

```sh
wayfinder get .
wayfinder validate knowledge
wayfinder index knowledge
wayfinder search knowledge "How is reporting implemented?"
wayfinder graph knowledge --output mermaid
wayfinder query --type Guide --output json
```

Reindex after edits; unchanged content reuses vectors. Search never implicitly
rebuilds an index. Without a path, `wayfinder index` and
`wayfinder search "your question"` use all configured project bundles.
Use `validate --output json` or `--output sarif` for automation; `--fix` repairs
stale generated indexes when the selected Profile requires them.

For a new bundle, invoke `/adopt-knowledge-bundle`; it preserves existing bundles
and asks which Profile to use. [Bitwild](profiles/bitwild/README.md) is one option;
[`create-profile`](skills/create-profile/SKILL.md) and the
[two-rule example](examples/profiles/two-rule/README.md) support independent rules.

### Try an example

The root [`knowledge/`](knowledge/index.md) is this repository's own bundle;
the illustrative project is `examples/bitwild`. In a clone, substitute
`examples/bitwild` for the `get` path and `examples/bitwild/knowledge` for the
bundle path in the commands above. See [examples](examples/README.md).

## Use with coding agents

The native MCP server offers the [five Wayfinder skills](skills/README.md)
on demand to clients supporting MCP Skills. Other clients can use the plugin
or installed skill family. Request adoption, assessment and Profile creation
explicitly.
`wayfinder get` installs each Profile's skill into the project, pinned to its lock;
commit those skill directories with the lock.

Run `wayfinder setup` to configure project MCP. `wayfinder mcp` serves
`validate`, `index`, `search`, `query` and `graph` across configured bundles over stdio;
`wayfinder mcp <bundle>` selects one. See the
[MCP guide](packages/wayfinder_cli/README.md#mcp-server).

Exact metadata views and saved query IDs are documented in [structured queries](docs/queries.md).

## Documentation

| Need | Start here |
| --- | --- |
| Install or configure | [Install](docs/install.md), [project configuration](docs/wayfinder-configuration.md) |
| Author, review or adopt knowledge | [Skills](skills/README.md), [examples](examples/README.md) |
| Embed or understand the engine | [API routes](knowledge/architecture/entry-points.md#cli-mcp-and-dart-apis), [contract](implementation/okf-implementation-guide.md), [decisions](knowledge/index.md) |
| Integrate with the prepared packages | [Compatibility and support contract](docs/stability.md) |
| Develop or release | [Contributing](knowledge/ways-of-working/index.md), [releasing](knowledge/ways-of-working/release-wayfinder.md) |

## Repository layout

`packages/` holds core validation/projects and portable/native knowledge entry
points, CLI/MCP, embeddings, the SQLite storage driver, an optional ObjectBox
store, storage driver tests and the Flutter reader SDK.
`profiles/bitwild/` owns Bitwild's rules, skill and history; `skills/` is generic.
`implementation/` and `docs/schemas/` hold the engine contract. `knowledge/` holds
Wayfinder's own decisions, vocabulary and ways of working. `examples/` holds
illustrative bundles; `docs/` holds the user guides; `tool/` holds tooling.

## Contributing

Read [AGENTS.md](AGENTS.md) and the change requirements for the
[engine contract](knowledge/ways-of-working/change-the-engine-contract.md) or
[a Profile](knowledge/ways-of-working/change-a-profile.md).

For the repository's format-3 Profile, follow the [source build instructions](knowledge/ways-of-working/develop-in-the-dart-workspace.md)
if your installed CLI still reads format 2.

## Contributor checks

Run the [core checks](knowledge/ways-of-working/run-contributor-checks.md#checks) and report results.
Development requires Dart 3.11 or later; stable SDK formatting is canonical.
