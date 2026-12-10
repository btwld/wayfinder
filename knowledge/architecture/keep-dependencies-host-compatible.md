---
type: Architecture Decision Record
title: Keep dependencies compatible with hosts
description: Ack 2 and analyzer 13 are adopted for host compatibility, which moves ObjectBox to its 6 preview until the first stable 6 release.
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

Adopt Ack 2 and analyzer 13 for host dependency compatibility. Supporting analyzer 13 in this workspace also moves the ObjectBox generator and its paired Dart and native runtime to 6 preview/beta. This accepts prerelease risk and requires ObjectBox 5 consumers to upgrade. Move the override, installer and manifest to the first stable ObjectBox 6 release while keeping every entity ID and UID. CLI knowledge indexes use [SQLite generation storage](../retrieval/store-cli-and-mcp-generations-in-sqlite.md).
