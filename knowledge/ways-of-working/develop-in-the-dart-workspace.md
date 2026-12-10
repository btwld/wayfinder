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
25.28 MB model. `dart run melos run wayfinder_embeddings:build` creates a
CLI bundle containing the model and native libraries. The model choice is
recorded in [Embed with a verified local model](../retrieval/embed-with-a-local-model.md). `wayfinder validate` provides
bundle validation; search examples and evaluation commands live in the
[embedding package](../../packages/wayfinder_embeddings/README.md#command-line-entry-points).
