---
type: Architecture Decision Record
title: Add a document's second passage to search context
description: A document contributes its second-best passage when it scores within 0.03 of its best; the context limit still counts documents.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: decision-two-passages
    title: Two passages per document in search context
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#two-passages-per-document-in-search-context
---

# Decision

Let a document contribute its second-best passage when it scores within 0.03 of its best, because half of the [160-query comparison fixture](../../packages/wayfinder_embeddings/fixtures/README.md#embedding_comparison)'s development recall misses found the right document but chose another of its passages. The margin was selected on development and confirmed on held-out, where context recall@10 rose from 0.917 to 0.967; held-out results informed which kinds of change were kept, so that gain is not an independent estimate, and the OKF held-out split, which no selection used, was already at full recall and did not move. The context limit counts documents, so context can hold up to twice as many passages but never loses a document or linked concept; saved generations read only the rows that can still join a document's passages.
