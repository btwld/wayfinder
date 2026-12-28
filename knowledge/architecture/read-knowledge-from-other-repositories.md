---
type: Architecture Decision Record
title: Read knowledge from other repositories
description: A project names knowledge bundles of other repositories in `wayfinder.json`, and `wayfinder.lock` pins each repository to one commit.
status: stable
generated:
  by: claude-code/opus-5-6
  at: 2026-12-28T21:27:14Z
---

# Decision

A team can keep its knowledge in one repository and its code in others. A
project then names that repository under `knowledge_sources` in
`wayfinder.json`: its `git` address, the `ref` it follows and the bundles to
read. `wayfinder.lock` holds the exact commit. The
[configuration guide](../../docs/wayfinder-configuration.md#knowledge-from-other-repositories)
owns the format.

- The list is in the project's own files, so everyone who opens the project
  reads the same knowledge, and a change to it is reviewed like code.
- Profiles and knowledge sources share one configuration file and one lock,
  and each keeps its commits when the other changes. A lock without sources
  has no new member, so existing locks keep their bytes.
- The project's Profiles do not apply to a source's bundles. The repository
  that owns them validates them.
- An older Wayfinder refuses the file. Reading it without the sources would
  hide missing knowledge.
- A lock that does not match the configured sources is a `source-changed`
  lock change that names the source in its reason. A new kind would break
  hosts that switch over every kind.

Wayfinder does not fetch the bundles yet. `get` refuses a source that has no
commit in the lock and leaves the lock as it was.

# Rejected

- A second file for knowledge sources would split one contract over two
  places that can disagree.
- Dropping the conventional `knowledge/` directory once `wayfinder.json`
  exists would make a project lose its own bundle when it adds its first
  source. Without `profiles`, that directory still counts.
