---
type: Architecture Decision Record
title: Keep dependencies compatible with hosts
description: Wayfinder supports hosts on Ack 1 and Ack 2. The optional ObjectBox driver needs the ObjectBox 6 preview for analyzer compatibility.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: decision-ack-analyzer-objectbox
    title: Ack 2, analyzer 13 and ObjectBox 6 preview
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/ARCHITECTURE.md#ack-2-analyzer-13-and-objectbox-6-preview
---

# Decision

Support Ack 1.7.1 with `okf` 0.6 and Ack 2 with `okf` 0.7. A fresh CLI
installation can resolve stable packages. Hosts that require Ack 2 can
retain it. Both paths support Dart 3.11 with compatible package versions.

The engine calls `importWithFormats` in
[`published_schemas.dart`](../../packages/wayfinder/lib/src/published_schemas.dart)
for published schemas and Profile rules. Ack 1 checks date-time values by
default. Ack 2 requires `assertFormats: true`. Test both combinations when
changing these ranges. Check the [OKF review](engine-compatibility-with-okf.md)
before accepting a different generator revision.

Drift needs analyzer 13 or later. The ObjectBox 5 generator requires a
version below 11. Keep the optional ObjectBox driver in beta until ObjectBox
6 stabilizes. Update the generator, runtime, installer and manifest together.
Preserve every entity ID and UID. The CLI uses
[SQLite generation storage](../retrieval/store-cli-and-mcp-generations-in-sqlite.md).

# Rejected

- Requiring Ack 2 would make a stable CLI installation depend on prerelease
  packages. Requiring Ack 1 alone would exclude hosts that use Ack 2.
