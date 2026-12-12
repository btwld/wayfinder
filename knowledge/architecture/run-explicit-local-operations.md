---
type: Architecture Decision Record
title: Run explicit local operations from one CLI
description: One CLI validates, indexes and searches; no command downloads a model or rebuilds an index implicitly.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: adr-0010
    title: "ADR-0010: One CLI validates, indexes, and searches local knowledge"
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#explicit-local-cli-operations-adr-0010
---

# Decision

Provide one CLI for validation, explicit indexing and cited search so retrieval remains inspectable and separate from Profile conformance; runtime commands never download/train models or implicitly rebuild indexes.
This requires users to reindex after edits and retain derived local copies of bundle text; [Publish indexes as immutable generations](../retrieval/publish-indexes-as-immutable-generations.md) permits previous snapshots during refresh, while [the CLI guide](../../packages/wayfinder_cli/README.md) owns current commands.
