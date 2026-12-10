---
type: Architecture Decision Record
title: Ship ObjectBox as an optional store
description: The persistent BaseStore driver and its native dependency live in wayfinder_objectbox, tuned so HNSW returns the exact top 10; application indexes do not use it.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: decision-objectbox-store
    title: Optional ObjectBox embedding store
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#optional-objectbox-embedding-store
---

# Decision

Move the persistent `BaseStore` driver and its native dependency to [`wayfinder_objectbox`](../../packages/wayfinder_objectbox/README.md) so retrieval hosts can use the embeddings library without resolving ObjectBox. The saved-generation probe on Linux x64 with ObjectBox 6.0.0-beta2 measured changed `lock.mdb` bytes after a read-only session, and the approximate pool missed exact neighbors on the synthetic corpus, so ship the store only; application indexes use plain-file or [SQLite](store-cli-and-mcp-generations-in-sqlite.md) generations ([saved indexes](../../packages/wayfinder_objectbox/README.md#saved-indexes)).
Its HNSW index uses 64 neighbors per node and searches at least 200 candidates, because on 2,675 real-model passages that returned the exact top 10 for every query where the previous defaults returned 88% of those results; queries cost about 7 ms instead of 2 ms and indexing about twice as long. The [OKF retrieval gate](../../packages/wayfinder_embeddings/fixtures/README.md#benchmarks) compares its `findSimilar` results with exact ranking, but the fixture is too small to exercise the approximation.
