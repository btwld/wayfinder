---
type: Guide
title: Develop in the Dart workspace
description: Workspace layout, the pinned model and native bundle builds.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: contributing
    title: Contributing to Wayfinder
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/docs/contributing.md#dart-workspace-development
---

# Dart workspace development

Use this checkout's CLI for its format-3 Profile. An installer serving 0.4.0
reads format 2. See the [rollout window](release-wayfinder.md#format-3-rollout-window).
For validation and exact queries, run these from the repository root.

```sh
dart pub get
python3 tool/ci/verify-knowledge.py
dart run wayfinder_cli:wayfinder query knowledge --type Decision
```

For semantic search and MCP, build the native bundle and keep its model and
libraries alongside the executable. Use the executable directly for stdio
because `dart run` can print build messages before the protocol starts.

```sh
dart run tool/build_wayfinder.dart
build/wayfinder/bundle/bin/wayfinder index knowledge
build/wayfinder/bundle/bin/wayfinder mcp knowledge
```

`wayfinder_embeddings` keeps its tests, fixtures, and BSD license in the
package directory. See its [README](../../packages/wayfinder_embeddings/README.md)
for the implementation and evaluation commands.
`python3 tool/ci/verify-embeddings-closure.py` keeps analyzer and ObjectBox
out of its runtime dependency graph. The optional ObjectBox store's setup is in
[`wayfinder_objectbox`'s development notes](../../packages/wayfinder_objectbox/README.md#development).
The committed baseline chunks are the source of truth for the judged retrieval
corpus. Its tools and tests replay the Dart chunks and compare against that
baseline without rewriting it; see its [fixtures README](../../packages/wayfinder_embeddings/fixtures/README.md).

For native semantic retrieval, `dart run melos run wayfinder_embeddings:prepare` stages the pinned
46.22 MB Arctic XS F16 model. `dart run melos run wayfinder_embeddings:build` creates a
CLI bundle containing the model and native libraries. The model choice is
recorded in [Embed with a verified local model](../retrieval/embed-with-a-local-model.md). `wayfinder validate` provides
bundle validation; search examples and evaluation commands live in the
[embedding package](../../packages/wayfinder_embeddings/README.md#command-line-entry-points).
