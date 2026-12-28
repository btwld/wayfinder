---
type: Architecture Decision Record
title: Read knowledge from other repositories
description: A project names knowledge bundles of other repositories in `wayfinder.json`, `wayfinder.lock` pins each repository to one commit, and `get` copies the bundles into the project.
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

`get` writes a copy of the chosen bundles inside the project, and
every reader uses that copy.

- The copy is in the project, so an agent finds the files with its ordinary
  tools and a sandbox limited to the project can read them.
- Git ignores the copies one by one. A `*` rule would also hide them from a
  search that starts inside the directory.
- A marker names the source, commit and bundles of a copy. Readers skip a
  copy that differs from the lock, because answers from another commit would
  look current.
- One unreachable repository does not stop the Profiles or the other
  sources. The result names the source and the reason.
- Adding, updating or removing a source never resolves a Profile, so a
  person can change the knowledge of a project whose Profiles do not resolve.

# Rejected

- A second file for knowledge sources would split one contract over two
  places that can disagree.
- Reading the bundles from the shared Git cache would put them outside the
  project, where an agent's search does not look.
- Committing the copies would let a project edit knowledge that another
  repository owns.
- Dropping the conventional `knowledge/` directory once `wayfinder.json`
  exists would make a project lose its own bundle when it adds its first
  source. Without `profiles`, that directory still counts.
