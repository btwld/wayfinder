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


Native installer activation uses a verified archive and changes the command
only after preparing its new target. The command target commits activation.
The installer records history before it switches the target so an interrupted
installation can be reconciled from the live command. Cleanup retains the
active target and the previous complete activation. It serializes with
activation and needs recorded ownership, intact files and an exclusive
process lease to retire an older runtime. Older executables cannot vouch for
their own activity and remain unmanaged.

The new runtime can report index status for a configured project or an
explicit bundle. A missing index is scoped to the active model and storage
key. Recovery uses explicit indexing and Profile migration commands.
Application data and project files remain outside runtime maintenance.

# Rejected

* Retain every prior native bundle indefinitely. Recorded activations and
  lifetime process leases let the installer reclaim obsolete owned releases.
