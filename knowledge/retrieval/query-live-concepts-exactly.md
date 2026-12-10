---
type: Architecture Decision Record
title: Query live concepts exactly
description: Read-only structured queries in the core project library, shared by CLI and MCP, with saved query ids in `<project>/.wayfinder/queries/`.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: decision-exact-queries
    title: Exact queries over live concepts
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#exact-queries-over-live-concepts
---

# Decision

Add read-only structured queries to the core project library and share their contract through CLI/MCP, so reusable metadata views need neither a per-project renderer script nor semantic ranking. Saved query IDs resolve versioned local JSON in the consuming project, under `<project>/.wayfinder/queries/`; the existing metadata predicate remains available to embeddings consumers, and no OKF/Profile semantics change. Every query scans/fingerprints live sources and refuses partial data, paying filesystem cost without promising a transactional snapshot or computation attestation; see [queries](../../docs/queries.md).
