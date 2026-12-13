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

Use [literal lookup](../../packages/wayfinder_cli/README.md#look-up-an-identifier-or-a-table-cell)
in the core library and CLI when a caller knows an identifier or an entire
table cell. A live scan keeps complete source lines available even when a
table row spans several embedding chunks. It shares the query scope,
validation and freshness checks. The cost is a scan on every call. Keep
[dense search](retrieve-with-dense-search-only.md) independent so a literal
match cannot displace a conceptual result.
