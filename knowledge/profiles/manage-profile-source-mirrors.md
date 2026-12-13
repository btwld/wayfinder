---
type: Architecture Decision Record
title: Read Profile sources from the project's repository or a managed mirror
description: Committed objects of the project's own repository are borrowed without a mirror, and abandoned mirrors are collected under sibling locks.
status: stable
generated:
  by: claude-code/fable-5
  at: 2026-11-18T14:23:07Z
sources:
  - id: decision-mirror-collection
    title: Collect abandoned Profile mirrors
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#collect-abandoned-profile-mirrors
  - id: decision-borrowed-reads
    title: Borrow committed same-repository Profile objects
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#borrow-committed-same-repository-profile-objects
---

# Decision

## Collect abandoned Profile mirrors

Removed worktrees can leave large mirrors behind (#181). Record successful
use and allow explicit library collection under sibling locks. A readable
parent listing can establish that a local source is missing. Otherwise a
legacy mirror gets an observation period before the age rule can apply.
Keep metadata outside mirrors for partial-deletion retries and require
ownership evidence for staging cleanup. Retain lock files and unknown staging
directories.

Use [`wayfinder prune --dry-run`](../../packages/wayfinder_cli/README.md#local-storage)
to review candidates without writing or fetching. Leave removal under
explicit control. A mirror may hold the only copy of a locked commit even
when the surviving source advertises identical refs. Package snapshots and
installed skills survive eviction, but a later skill reinstall can fail.

## Borrow committed same-repository Profile objects

Borrow committed Profile objects from the project's own repository to avoid
duplicate mirrors across self-hosting checkouts and worktrees (#181).
The cost is extra Git discovery and possible failure if external Git changes
remove objects during resolution; see
[source resolution](../../docs/wayfinder-configuration.md).
