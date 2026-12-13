---
type: Decision
title: Keep published documents at their paths
description: Keep externally referenced files and anchors reachable. When a published link outlives the original document, keep a pointer to its current owner.
status: stable
generated: { by: claude-code/fable-5, at: "2026-11-18T14:53:18Z" }
sources:
  - resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/README.md#try-an-example
    title: README, "Try an example"
  - resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/AGENTS.md#authority-and-scope
    title: AGENTS.md, "Authority and scope"
---

# Decision

## A published document stays at its path

A document that a reader outside this checkout reaches by its path stays at
that path.

- The engine contract:
  [the guide](../../implementation/okf-implementation-guide.md) and the two
  schemas under [`docs/schemas/`](../../docs/schemas/wayfinder.schema.json).
  Each schema's `$id` is its URL, and every Profile package's `$schema` cites
  it.
- The four user guides: [install](../../docs/install.md),
  [configuration](../../docs/wayfinder-configuration.md),
  [queries](../../docs/queries.md) and [stability](../../docs/stability.md).
  Released binaries print the install guide's URL
  ([`update.dart`](../../packages/wayfinder_cli/lib/src/update.dart)), and
  [`use-wayfinder`](../../skills/use-wayfinder/SKILL.md) links the query guide.
- Each package's `README.md` and `CHANGELOG.md` under
  [`packages/`](../../packages/wayfinder/README.md), which pub.dev publishes.
- Profile packages under `profiles/`. Bitwild's `docs` URI and every help
  link of its findings point at
  [its README](../../profiles/bitwild/README.md).
- The [skill family](../../skills/README.md), which is installed as written,
  and the [examples](../../examples/README.md).
- [`README.md`](../../README.md) and [`AGENTS.md`](../../AGENTS.md).

## docs/ holds user guides, schemas and existing published links

Nothing new lands under `docs/`. Knowledge about how Wayfinder is built,
decided and worked on is a concept under `knowledge/`.

## One concept owns the pointer to each staying document

A concept that needs a fact a staying document owns links the document and
does not restate it. One concept owns the pointer to each staying document.
This concept owns the pointers to `README.md` and `AGENTS.md`.

## The root bundle holds only Wayfinder's own knowledge

The root `knowledge/` is this repository's own bundle: its decisions, its
vocabulary and its ways of working. It holds no client data and no other
project's knowledge. A project's knowledge belongs in that project's bundle.
[`examples/bitwild`](../../examples/README.md) stays the illustrative project.

## Keep a pointer only for a published link

Repoint in-tree readers directly to the owning concept. Remove the old file
unless an external reader still depends on it. The published core, CLI and
embeddings READMEs for 0.4.0 and 0.5.0-beta.1 link to eight decision files
under `docs/adr/` and the host ownership heading in `ARCHITECTURE.md`.
Keep those paths and that heading with links to their owners after migration.
The [link tests](../../tool/ci/test_verify_links.py) check these destinations
without fetching published packages.

[`.github/CONTRIBUTING.md`](../../.github/CONTRIBUTING.md) is not a stub. It is
the file GitHub shows to a person who opens an issue or a pull request, and it
holds only a pointer to `AGENTS.md` and to [ways of working](index.md).

# Why

A released binary, installed skill or published package page cannot be
edited in this checkout. A pointer preserves the reader's route without
copying a decision that could drift from its owner.

# Rejected

- Moving the guide, the schemas and the user guides so that `docs/` and
  `implementation/` disappear. A reader gets one tree, at the price of the
  install URL that released binaries print, two schema `$id`s, and a rewrite
  of a configuration reference that restates the contract.
- A forwarding stub at each deleted path. It keeps a second document per
  subject for an agent to open in place of the owner.
- A rule that fails any new file under `docs/`. Prose holds the rule until
  the first violation shows that a check is needed.
