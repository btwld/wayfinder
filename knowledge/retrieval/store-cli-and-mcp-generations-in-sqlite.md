---
type: Architecture Decision Record
title: Store CLI and MCP generations in SQLite
description: CLI and MCP generations are one SQLite file searched natively with sqlite-vec and an exact fallback, and a verified plain-file index is republished without inference.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: decision-sqlite-generations
    title: SQLite generation storage for CLI and MCP
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#sqlite-generation-storage-for-cli-and-mcp
---

# Decision

Use a single SQLite file with sqlite-vec for CLI and MCP generations to move filtered nearest-row selection into native code while preserving the [generation contract](let-storage-drivers-return-exact-nearest-rows.md) and republishing verified plain-file indexes without inference. Float32 distance rounding and the native candidate limit require exact fallback, and the CLI bundle carries the pinned platform extension. See [wayfinder_drift](../../packages/wayfinder_drift/README.md).
