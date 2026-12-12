---
type: Architecture Decision Record
title: Let storage drivers return the exact nearest rows
description: A registered generation format stores each generation and returns its exact nearest rows, while the core publishes, verifies and computes every final score; plain files stay the default.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: decision-storage-search
    title: Storage and search abstraction
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#storage-and-search-abstraction
---

# Decision

A registered generation format stores each immutable generation and returns its nearest rows. The core keeps publication, the canonical record and its checksum, and computes every final score, so ranking is the same in every format. A driver can avoid a full scan when it can guarantee the exact nearest rows. Plain files stay the default and always open. The core hashes every vector when it publishes, reuses or verifies a generation, not on each search; the cost is that a vector changed on disk after publication goes unnoticed until the next verification.
This amends [Publish indexes as immutable generations](publish-indexes-as-immutable-generations.md). See [Write a storage driver](../../packages/wayfinder_embeddings/README.md#write-a-storage-driver).
