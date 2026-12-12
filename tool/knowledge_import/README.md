# Public-source importer

The importer reads reviewed `sources.json`, resolves `sources.lock.json`, plans
reviewed changes and applies them with precondition checks. Run it with
`dart run tool/knowledge_import/bin/knowledge_import.dart` without arguments
to print the command syntax.

Source IDs are nonblank labels; cache paths hash the structured `[id, repository]`
identity. Existing `<id>/` mirrors from the old layout are no longer read.
After upgrading, the ignored `.wayfinder-import/cache/` directory may be deleted
while no importer is running; the next `resolve` recreates its mirrors. Keep
`sources.json` and `sources.lock.json`, which are outside that disposable cache.

Each source may list a path once. Different sources may list the same path.
`check` validates the manifest and lock structure, the manifest hash and the
set of enabled source IDs. It does not fetch files or authenticate the lock.

`plan` records `source_lock_sha256` over the parsed lock fields, including
adapters and file metadata. Keep that field in the reviewed change set to
bind it to the planned lock. If supplied, `apply` rejects a missing or changed
lock. Older reviewed change sets without the field still work.

`apply` checks all destinations before writing, then rechecks each destination
and its expected hash before replacement. Paths must name files and cannot
duplicate another target or be its parent, even with different casing. Writes
are sequential. If a later write fails, inspect the reported files already
written before preparing another change set.
