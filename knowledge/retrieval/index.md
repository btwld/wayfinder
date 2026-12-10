# Architecture Decision Record

* [Add a document's second passage to search context](add-a-second-passage-to-search-context.md) - A document contributes its second-best passage when it scores within 0.03 of its best; the context limit still counts documents.
* [Bound ingestion and cite resolved sources](bound-ingestion-and-cite-resolved-sources.md) - Search Markdown shows the shared resolver's source decisions, encoder failure is attributed at its own calls, and ingestion is bounded by digests and a temporary spool.
* [Embed with a verified local model](embed-with-a-local-model.md) - Verified local Arctic Embed XS Q8_0 weights, chosen on size and cost.
* [Let storage drivers return the exact nearest rows](let-storage-drivers-return-exact-nearest-rows.md) - A registered generation format stores each generation and returns its exact nearest rows, while the core publishes, verifies and computes every final score; plain files stay the default.
* [Publish indexes as immutable generations](publish-indexes-as-immutable-generations.md) - Snapshot and vector generations with an atomically replaced pointer, readable during refresh, in which every storage format returns the same exact nearest rows; plus the model lookup order.
* [Query live concepts exactly](query-live-concepts-exactly.md) - Read-only structured queries in the core project library, shared by CLI and MCP, with saved query ids in `<project>/.wayfinder/queries/`.
* [Retrieve with dense search only](retrieve-with-dense-search-only.md) - Library, CLI, MCP and evaluation searches are dense, with no lexical or hybrid mode and no implicit fallback.
* [Ship ObjectBox as an optional store](ship-objectbox-as-an-optional-store.md) - The persistent BaseStore driver and its native dependency live in wayfinder_objectbox, tuned so HNSW returns the exact top 10; application indexes do not use it.
* [Store CLI and MCP generations in SQLite](store-cli-and-mcp-generations-in-sqlite.md) - CLI and MCP generations are one SQLite file searched natively with sqlite-vec and an exact fallback, and a verified plain-file index is republished without inference.
