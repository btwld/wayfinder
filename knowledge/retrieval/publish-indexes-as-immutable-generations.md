---
type: Architecture Decision Record
title: Publish indexes as immutable generations
description: Snapshot and vector generations with an atomically replaced pointer, readable during refresh, in which every storage format returns the same exact nearest rows; plus the model lookup order.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: adr-0022
    title: "ADR-0022: Keep indexes as plain-file generations"
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#immutable-plain-file-index-generations-adr-0022-adr-0026
  - id: adr-0026
    title: "ADR-0026: Find a host's model, and match source paths to the builtin"
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#immutable-plain-file-index-generations-adr-0022-adr-0026
---

# Decision

Replace application ObjectBox indexes with immutable snapshot/vector generations and an atomically replaced current pointer so readers can use the previous publication during refresh without a writer lock. Each format returns the same exact nearest rows from the eligible set. The plain-file implementation finds them by scanning that set. See [Let storage drivers return the exact nearest rows](let-storage-drivers-return-exact-nearest-rows.md).
Search exposes refresh/source-change notices and refuses stale snapshots outside refresh, while every index/prune collects expired generations; duplicate storage during staging, rebuilds on upgrade, deferred Windows deletion and filesystem-dependent locking remain costs.
[Storage and source notices](../../packages/wayfinder_cli/README.md#local-storage) remain operational docs, and [model lookup](../../packages/wayfinder_cli/README.md#embedding-model-lookup) uses explicit override, installed bundle, working/source development models, then verified cache, correcting the former order.

A cancellation before publication leaves the current pointer intact,
including on a no-change scan. After publication, failed cleanup can be
retried. Explicit pruning retains roots whose absence cannot be confirmed
under an accessible parent and reports those separately from busy roots.
