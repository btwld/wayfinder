# Unreleased

- Require `wayfinder_embeddings` 0.6.0. The driver still needs ObjectBox 6
  and remains in beta.

# 0.1.0-beta.1

- Rescore returned candidates at extreme vector scales with scaled cosine.
  Native candidate selection remains approximate. Align the workspace
  generator and runtime at `6.0.0-preview.6` without changing the database
  model or published dependency ranges.
- Move `ObjectBoxStore` and its native setup from `wayfinder_embeddings`.
  Existing databases retain their schema and open from the same directory.
- Index vectors with 64 neighbors per node and an indexing search count of
  100, and raise the default `minimumSearchCandidates` from 50 to 200, so
  `findSimilar` results match exact ranking far more closely at about three
  times the query cost. Existing databases open as before; ObjectBox rebuilds
  their vector index once.
