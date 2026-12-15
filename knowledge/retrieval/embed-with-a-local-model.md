---
type: Architecture Decision Record
title: Embed with a verified local model
description: Arctic Embed XS F16 keeps the handoff result consistent on macOS and Linux ARM64.
status: stable
generated:
  by: claude-code/fable-5
  at: 2026-11-18T14:26:03Z
sources:
  - id: adr-0009
    title: "ADR-0009: Use Arctic Embed XS for local knowledge embeddings"
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#local-embeddings-with-arctic-xs-adr-0009
---

# Decision

Use verified Arctic Embed XS F16 weights for local retrieval. The model uses
384 dimensions and a 512-token context. The download takes 46.22 MB.
The [model specification](../../packages/wayfinder_embeddings/lib/src/embedding/embedding_model_spec.dart)
pins the file, its digest and the query prefix. Prepare the F16 file and
rebuild each index once. The encoder identity separates the old and new indexes.

On the [synthetic fixtures](../../packages/wayfinder_embeddings/fixtures/README.md),
F16 ranked ownership above triage for the handoff question on macOS and Linux
ARM64. Both systems returned the correct first passage for 52 of 60 answerable
test questions with context. The development question `leases-follow` still
produced different first passages. These results do not guarantee identical
vectors or rankings across platforms.

Local inference requires disk space and model startup time. Omitting footnote
definitions beside ordinary body passages reduces citation competition but
can hide useful support. Reconsider this choice if other corpora show regressions.
See [Retrieve with dense search only](retrieve-with-dense-search-only.md).

# Rejected

- Arctic XS Q8_0 reduced the download to 25.28 MB. On macOS ARM64, it ranked
  triage above ownership for the same handoff question and missed the retrieval
  thresholds. The benchmark tool retains Q8_0 for comparisons.
