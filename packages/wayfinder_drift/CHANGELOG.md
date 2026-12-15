# 0.1.0

- Use `SqliteGenerationFormat` for immutable saved indexes with filtered
  vector search. Use `DriftStore` for mutable chunks and embeddings.
- The CLI can convert a verified plain-file index without inference when
  its input and model still match. Older clients must rebuild SQLite indexes.
- Windows supports extended paths for the database and rollback journal.

# 0.1.0-beta.1

- Open Windows saved indexes with extended paths, including the staging
  database and its rollback journal. The on-disk format is unchanged.
- Snapshot mutable batches before asynchronous work so caller changes
  cannot pair the wrong metadata, IDs, vectors or removals. No schema change.
- Add `SqliteGenerationFormat` for immutable saved indexes and exact filtered
  search through sqlite-vec v0.1.9.
- Add `DriftStore` for mutable chunk and embedding storage. `findSimilar` is
  an exact full scan of one source and model, scored with sqlite-vec's cosine
  distance function, not a KNN index.
- Report a missing embedding chunk as `ArgumentError` and roll back the batch.
