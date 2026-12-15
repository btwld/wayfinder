---
type: Guide
title: Run the contributor checks
description: The core commands, the test lanes, formatting, and the two knowledge commands.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: contributing
    title: Contributing to Wayfinder
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/docs/contributing.md#checks
---

# Checks

From the root, run the core checks used by [CI](../../.github/workflows/ci.yml):

```sh
dart pub get
dart format --output=none --set-exit-if-changed packages/wayfinder/lib packages/wayfinder/test
dart analyze --fatal-infos
(cd packages/wayfinder && dart test --concurrency=2 --exclude-tags stress)
(cd packages/wayfinder && dart test --concurrency=2 --tags stress test/project/file_lock_test.dart)
dart run tool/generate_published_schemas.dart --check
python3 tool/ci/verify-configured-example.py
python3 tool/ci/verify-independent-profile.py
python3 tool/ci/verify-knowledge.py
python3 tool/ci/verify-links.py
```

The quick core lane excludes only `stress`. The explicit stress lane above keeps
all 50 rounds of the real concurrent native flock/errno regression; run it when
locks change. CI runs both lanes on minimum Dart and stable, with the original
stress repetition count and timeout. Plain `dart test` still includes stress.

Embeddings has a separate explicit `native` lane. From
`packages/wayfinder_embeddings`, use:

```sh
dart test --concurrency=2 --exclude-tags native
# After preparing the pinned model:
WAYFINDER_REQUIRE_NATIVE=1 dart test --concurrency=2 --tags native
```

Model/library presence never enables native tests by itself. The requirement
flag enables native inference and makes missing prerequisites fail. Without the
flag, native-tagged cases skip even when assets are installed. The stable
native retrieval job also runs the bundle, integration and judged retrieval
gates, including the OKF fixture gate for the memory and Drift stores and the
160-query comparison fixture gate. The separate stable ObjectBox job runs the
[driver's tests](../../packages/wayfinder_objectbox/README.md#development), the
judged retrieval gate through its HNSW search and the same OKF gate for
ObjectBox. The OKF gates compare each store's `findSimilar` results with exact
ranking against the
[committed baselines](../../packages/wayfinder_embeddings/fixtures/README.md#benchmarks).

The `wayfinder_drift` lane exercises the SQLite generation and mutable store
contracts on minimum Dart and stable without an embedding model:

```sh
(cd packages/wayfinder_drift && dart test --concurrency=2)
```

`dart run melos run lint` checks all workspace packages. Package test runs are
serialized because workspace members share native build-hook output; concurrent
runs can race during library copying or macOS codesigning. Use concurrency 2 for
the commands above and coordinate heavy invocations with other agents on the
machine; separate test invocations do not share that limit. `verify-links.py`
checks every local link and anchor; compare changed wording with its
authoritative source yourself. Report what ran; validation checks conformance,
not the judgment a skill asks for.

`packages/wayfinder_flutter` is outside the workspace and needs Flutter. Its
[README](../../packages/wayfinder_flutter/README.md#development) lists its checks.

# Formatting and documentation

Use Dart 3.11.0 or later for the workspace. **Format with stable**, which
defines CI's canonical style. The minimum SDK can format differently, so use
it only for analysis and tests. Example validation covers conformance. Review
skill judgment separately. See [releasing](release-wayfinder.md) for publication/binaries.

The standalone release tool requires Dart 3.13.0 or later for `cli_pkg` 2.16.1.
The `release-tool` CI job checks Dart 3.13.0 (the native distribution SDK)
and stable. For release-tool changes, run these checks from the repository
root on both SDKs. The tests list the available tasks without deploying anything.

```sh
dart pub -C tool/release get --enforce-lockfile
(cd tool/release && dart analyze --fatal-infos && dart run test)
```

# CI lanes

The `test` matrix analyzes workspace packages and runs model-free tests plus the
full core lock stress on Dart 3.11.0 and stable. The stable-only
`native-retrieval` and `native-objectbox` jobs run model and store integration.
The retrieval job keeps retrieval quality, relocated bundles and installer
verification. A [manual CI run](release-wayfinder.md#native-distribution)
repeats native retrieval on Linux x64, adds macOS ARM64 and Windows x64 source
and native tests, and checks all three archives together. Once the model is
ready, the manual run builds and tests the relocated CLI and MCP server even
if a source test fails. After the knowledge cases pass, it runs the memory,
Drift and comparison benchmarks independently. A failed check still blocks
archive verification. A separate manual release requires both successful
CI runs and the matching application tag.

Windows Dart source checks use a temporary directory with the pinned
`llama.dll` and CPU backend modules. Pointing the runtime at the full package
cache loads a second `ggml.dll`. Its CPU registration is invisible to the
model loader. The packaged CLI and MCP server use their bundled libraries
without the source override.

Select **diagnostics** on the manual run to compare native runtimes. If Windows
source inference fails, a fresh process logs the native loader and tries one
query. After the knowledge cases pass, the retrieval artifacts include
`okf-vectors.json` and `okf-single.json`. They record the synthetic fixture's
document and query vectors at the default thread count and one thread. Match
the model and input hashes before comparing vectors. The regular benchmark
judges the default run.

[Ration hosted runners](ration-hosted-runners.md) says which runner each job uses.

Portable knowledge contracts and native loader regression tests now run in the
core suite (`test/knowledge/` and `test/project/knowledge/`). From `tool/ci`, run
`python3.13 verify-reader-closure.py` after `dart pub get`: it follows the actual
transitive import/export/part closure of `package:wayfinder/knowledge.dart`,
including every conditional branch, and rejects native/OKF/Flutter imports.
The existing `wayfinder.dart` and `project.dart` remain native entries; package
runtime dependencies are not confused with a portable entry's import closure.
The separate Flutter workflow tests the memory/local reader and graph suite
when core/Flutter sources change; Flutter stays outside the root workspace.
See [reader integration](../../packages/wayfinder_flutter/doc/integration.md).
