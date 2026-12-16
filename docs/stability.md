# Wayfinder compatibility contract

The prepared release lines are 0.5 for `wayfinder` and `wayfinder_cli`, 0.6
for `wayfinder_embeddings`, and 0.1 for `wayfinder_drift` and
`wayfinder_objectbox`. Each package is independently versioned. On 0.x the
minor version is the breaking-change boundary. For example, `^0.5.0`
excludes 0.6. Profile releases are independent of package releases.
[Release preparation](../knowledge/ways-of-working/release-wayfinder.md)
and exact-source verification still decide whether a candidate can ship.

## Supported surfaces

### Core (`wayfinder`)

[`knowledge.dart`](../packages/wayfinder/lib/knowledge.dart),
[`wayfinder.dart`](../packages/wayfinder/lib/wayfinder.dart),
[`project.dart`](../packages/wayfinder/lib/project.dart),
[`adoption.dart`](../packages/wayfinder/lib/adoption.dart), and
[`authoring.dart`](../packages/wayfinder/lib/authoring.dart), including their
exported types, failure codes, cancellation and host-injection seams. The Git
and file-lock helpers exported by `project.dart` are included.

### Retrieval (`wayfinder_embeddings`)

[`wayfinder_embeddings.dart`](../packages/wayfinder_embeddings/lib/wayfinder_embeddings.dart),
[`okf_knowledge.dart`](../packages/wayfinder_embeddings/lib/okf_knowledge.dart),
[`knowledge_store.dart`](../packages/wayfinder_embeddings/lib/knowledge_store.dart),
[`storage_driver.dart`](../packages/wayfinder_embeddings/lib/storage_driver.dart),
[`model_cache.dart`](../packages/wayfinder_embeddings/lib/model_cache.dart), and
test-only [`testing.dart`](../packages/wayfinder_embeddings/lib/testing.dart).
Custom chunker, encoder, searcher and storage extension points are included.

### Storage drivers

[`wayfinder_drift.dart`](../packages/wayfinder_drift/lib/wayfinder_drift.dart)
exports `DriftStore` and `SqliteGenerationFormat`. The CLI and MCP use the
[latter for saved generations](../packages/wayfinder_drift/README.md#saved-indexes).
[`wayfinder_objectbox.dart`](../packages/wayfinder_objectbox/lib/wayfinder_objectbox.dart)
exports `ObjectBoxStore` for mutable stores. Its approximate search does not
guarantee the exact top results or supply a saved-generation format. See the
[driver's limits](../packages/wayfinder_objectbox/README.md#saved-indexes).

### Application (`wayfinder_cli`)

The documented `wayfinder` commands, options, exit meanings, JSON/SARIF output,
MCP tool names and input/output contracts, installer settings and update
behavior in the [CLI guide](../packages/wayfinder_cli/README.md) and
[installation guide](install.md). This package has no public Dart library
entry point.

Imports under `lib/src`, generated ObjectBox bindings, build/evaluation scripts,
and the illustrative examples are not additional supported Dart entry points.
An example teaches the public API it uses; it does not establish another API.
`testing.dart` exercises mechanisms and does not supply a relevance baseline.

## What compatibility preserves

- **Dart callers:** the public names, signatures, type constraints and documented
  extension/implementation points, and their documented effects, ownership and
  failure semantics. Adding an enum value or a sealed subtype can break an
  exhaustive caller. Public Dart enums and sealed hierarchies are closed
  sets: adding an enum value or sealed subtype requires a breaking release.
  This includes `DiagnosticCode`, `KnowledgeNoticeCode`,
  `AdoptionStepOutcome`, `ProfileBindingState` and the other public enums
  and sealed types exported by the supported entry points. Wire strings
  use the owning output contract; they do not open these Dart types.
- **Machine consumers:** documented command/tool inputs, required output fields
  and their meanings, finding and diagnostic identities, stable failure codes,
  and documented ordering and exit values. Added response fields are compatible
  only where the owning contract permits extension. Closed sets are not silently
  opened. Human-readable wording, timings and floating-point similarity bits
  are not substitutes for the machine identifiers and values.
- **Profile authors:** OKF takes precedence over the engine guide and schemas,
  which take precedence over a Profile package. The guide's package `format`
  dispatch, fact/check meanings, composition and diagnostic rules govern every
  Profile equally. All inherited rules use the effective chain/project
  vocabulary; additions may change findings but cannot override an inherited
  rule's definition or severity. A package interpretation change follows the
  [contract-change process](../knowledge/ways-of-working/change-the-engine-contract.md#engine-contract-changes), including
  a format bump when an existing package would read differently.
- **Agent integrations:** generic skill names and the CLI installation/status
  operations remain part of the application surface. Profile skills are pinned
  to their project's lock. Skills guide judgment, not a second conformance gate;
  their prose may improve without creating a new validator requirement.

A breaking public-surface change needs a breaking package release and a
migration entry naming affected callers or data. A fix, dependency upgrade, or
internal refactor is not evidence of preservation by itself: the relevant
contract and regression checks must still pass. Profile rules and vocabulary change through
that Profile's release process, not through a CLI patch.

The [engine guide](../implementation/okf-implementation-guide.md), package
guides and schemas define details once. This document identifies the stability
boundary; it does not replace those contracts or add a rule to a bundle.

## Host ownership and operational limits

The existing host obligations remain part of the API. Hosts own injected
resources and their documented disposal; model acquisition is explicit.
Project roots bound discovery, plans refuse stale inputs, and host-owned writes
are not silently included in a filesystem transaction. All okf bundle I/O in
one process stays on one isolate; only the documented assessment seam moves
work elsewhere. Respect the serialization and rollback limits in the
[core guide](../packages/wayfinder/README.md) and the index publication/cancellation
limits in the [retrieval guide](../packages/wayfinder_embeddings/README.md).

Search returns candidate passages with citations, not generated answers or a
guarantee of authority, freshness, relevance or deterministic ordering among
equal-scored candidates. The documented freshness policies and notices still
apply. No latency, availability, corpus-size or retention service level is
introduced by these versions.

## SDK and native verification

The prepared packages declare Dart `>=3.11.0 <4.0.0`. The active source matrix
analyzes the workspace on Linux with Dart 3.11.0 and stable and tests the
core, CLI, embeddings, Drift and shared storage helpers on both SDKs. Stable
sets formatting. Stable Linux x64 jobs run the native model, ObjectBox tests,
relocated CLI/MCP probes, judged retrieval and POSIX installer verification.
Native execution on Dart 3.11.0 is outside those jobs.

The [CI workflow](../.github/workflows/ci.yml) is the executable matrix.
Under the [hosted runner policy](../knowledge/ways-of-working/ration-hosted-runners.md),
a manual CI run requires successful push/main CI for the exact commit. On
stable Dart it adds macOS ARM64 and Windows x64 source tests, runs native
retrieval and installer checks on both platforms and Linux x64, and verifies
the three new archives together. Native publication requires a separate
manual dispatch with both successful CI runs for the tagged commit.
See [native verification](../knowledge/ways-of-working/release-wayfinder.md#native-distribution).
The separate
[installer-script workflow](../.github/workflows/installer-scripts.yml) checks
PowerShell 7 and Windows PowerShell 5.1 on installer pull requests; these are
script and architecture-detection tests, not native artifact verification. The
[public installer workflow](../.github/workflows/verify-public-install.yml)
checks the currently published release on Linux automatically and supports
manual macOS/Windows smoke tests. Each native distribution also installs the
published version on all three platforms and checks search and index reuse.

Other native combinations need their own verification before a prebuilt
release is offered. Source SDK constraints do not provision native libraries
or model weights in a consuming application.

A release records the actual tested SDK and runner/platform results. Local
macOS results do not stand in for Linux, Windows or the designated independent
SARIF schema-validation leg. Changes to declared SDK floors or offered native
targets are explicit compatibility decisions with release notes, not silent
changes to this matrix.

## Data and migrations

User knowledge, project configuration, the revision lock and installed Profile
skills are not disposable caches. Keep their documented meaning and ownership;
incompatible format changes need explicit selection/migration and must not
silently rewrite or reinterpret them. An unsupported Profile is not partly
assessed and a missing assessment cannot become `PASS`.

Indexes, downloaded model caches and source mirrors are rebuildable derived
state. This does not authorize deleting user knowledge or ignoring documented
update/repair behavior. A change to model/preprocessing identity, chunk inputs,
runtime identity, index configuration or a storage schema must take the owning
format/identity path: reject incompatible data or rebuild under the documented
new identity, rather than reuse incompatible vectors. A changelog names any
required reindex or reinstall. There is no promise that private cache paths or
all generations are retained forever. An older ObjectBox store's compatibility
is the specific migration the retrieval package documents and tests, not a
promise for every possible future database schema.

Release readiness is established by the [release preflight](../knowledge/ways-of-working/release-wayfinder.md#release-preflight)
and the remaining staged distribution checks, not by this document alone.


## Knowledge entry points and unpublished Flutter milestone

`package:wayfinder/knowledge.dart` is the portable, browser-closed retained-value
and lease entry. `project.dart` owns read-only native browsing capture;
`wayfinder.dart` remains native validation. These entry points share one package,
but only the portable source closure is promised free of native/OKF/Flutter
imports, enforced by the transitive CI guard. Existing validation/project release
obligations are unchanged; no Profile/OKF semantics or package version changed.

The separate `wayfinder_reader`/`wayfinder_reader_local` packages were unpublished
and are deleted, without aliases. Their tests move into core; native callers
update imports to `knowledge.dart` plus `project.dart`. `wayfinder_flutter` 0.2
remains unpublished and intentionally replaces its provisional 0.1 backend/search
API; [its migration guide](../packages/wayfinder_flutter/doc/integration.md#migration-from-unpublished-01)
records the signatures. Validation is a separate native API. Browsing
supplies no implicit conformance or semantic search. Local/memory Linux tests
do not establish mobile, remote-provider or other native-platform support.
