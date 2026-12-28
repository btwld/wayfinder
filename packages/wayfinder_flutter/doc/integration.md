# Integrating the model-free Flutter reader

The shared `KnowledgeReaderController` and `KnowledgeReader` consume portable
`KnowledgeProject` leases. The same widgets run against
[`MemoryKnowledgeProject`](../../wayfinder/README.md#portable-retained-knowledge) and
[`LocalKnowledgeProject`](../../wayfinder/README.md#read-only-filesystem-loader). Hosts retain
sign-in, project selection, source grants, app chrome and lifecycle ownership.
No embedding model, search index or retrieval package is needed.

The controller has a separate per-file read/copy budget, `maxReadBytes` (16 MiB
by default). If a host raises local capture limits and wants larger files to
open in the UI, explicitly raise this controller budget too. Direct snapshot
callers retain their own `read(maxBytes: ...)` limit; inventory size never
silently increases the UI's memory budget. File labels distinguish project
configuration from bundle-relative content even when filenames match.

```dart
final controller = KnowledgeReaderController(project: project);
await controller.refresh();
final page = KnowledgeReader(controller: controller); // under MaterialApp
// After detaching the page:
await controller.close();
controller.dispose();
await project.close(); // host owns it, not the controller
```

Use [the native example](../example/README.md) for local or memory composition.
It is intentionally a minimal browsing surface: bundle/file selection, concept
body, exact raw source or bounded binary hex preview, graph, and honest
validation-unavailable. It renders no invented attachment or Markdown content,
loads no network images and follows no external URL implicitly. Existing file
tree projections, link helpers and graph widgets remain available for custom UI.

## Identity, revision and controller state

Project/bundle IDs are opaque source-scoped identities, never paths. Bundle
summaries carry project-relative display paths; concept IDs remain OKF
bundle-relative IDs. Resource handles carry a revision and safe path relative to
their bundle, or explicit project scope for config/lock. Do not construct native
paths from display labels or synthetic graph IDs. Full lease revisions identify
retained content and uncaptured file facts; the summary integer is only a compact
display/cache fingerprint.
The retained-capture backends currently use the project-wide revision for each
bundle. Changes to another bundle or project config/lock may invalidate it too;
this conservative revision is not independent per-bundle versioning.

Every refresh caller owns a distinct lease. Releasing one controller cannot
invalidate another controller sharing the project. Bundle views borrow their
parent lease. Refresh publishes only after acquisition succeeds, then releases
the old lease. If the user selects a file while refresh is pending, the reader
reopens its bundle ID (or project scope) and relative path from the new inventory
under the same `maxReadBytes` budget. A missing file clears the selection.
Transient refresh errors retain authorized content. Grant revocation clears
content immediately. Generation checks prevent late reads and layouts from
replacing newer selections or repopulating revoked or closed views.

The controller drains accepted work and releases its leases even when a listener
calls `close()` during the first refresh notification. The host retains ownership
of the borrowed project. Every cleanup is attempted
and accepted work drains even when an adapter's cancellation/release fails.
Background retirement failures are observed immediately and carried to awaited
`close()`, which rethrows the first cleanup error with its original stack after
all cleanup drains. Dispose-initiated failure is reported through Flutter.

Local capture retains bounded Markdown/config bytes. Attachments and documents
that exceed capture budgets remain listed with size and a `captureFailure`;
the reader shows the same capture reason in the file label and on selection.
Their `digest` is null and reads refuse without live I/O.
Their revision identity uses bundle/path, media type, size, modification instant
and refusal code, excluding refusal wording. A same-size edit with restored mtime
is not detected; captured document edits remain byte-identified. Changed captures
compare two inventory manifests.
See the [core loader README](../../wayfinder/README.md#capture-and-access-limits)
for limits and nontransactional filesystem guarantees. A remote backend
must supply the same revision-conditioned/retained-byte semantics; no remote
transport/provider is supplied here.

## Graph fidelity and presentation

The local backend builds `OkfGraph.fromBundle` and
`okfFieldEdges(bundle, [relationshipsLinkField])` from captured documents, not
independent reload calls. It preserves ordinary and field edges, origins,
resolutions and relationship labels. Concept targets use their canonical IDs;
nonconcept targets retain their written value. Node/edge display paths prefix
the project-relative bundle path exactly once. Malformed Markdown refuses the
graph while leaving captured raw files readable. Uncaptured Markdown also refuses
its bundle graph rather than returning a partial success. The refusal's `paths`
lists every document that caused it, relative to the project root.

`layOutKnowledgeGraph`, `knowledgeGraphScene`, canvas, painter, palette, theme,
labels and helpers keep their canonical paths/behavior. Layout owns focus,
depth, scope and layers, not source I/O. Local scope defaults to depth 1 and
clamps to 1–3; Whole bundle is opt-in. Attachment/external/unresolved layers stay
hidden unless requested. Synthetic scene IDs are opaque `/<kind>:...` values;
resolve them through scene nodes, never as concept IDs. The bundled reader opens
the whole graph only when Graph is selected. It reuses a completed layout for
the current bundle and lease. A bundle switch, successful refresh, revocation
or close discards that layout. Custom hosts can keep their own toolbar, query
controls and cached scenes.

### Keyboard navigation

Click or Tab to focus the canvas. A ring in the theme's `focusRing` colour marks
the selected concept, or the whole canvas when none is selected. Tab and Shift+Tab move focus out normally.
The host must update `activeId` when `onSelect` fires. The canvas pans to reveal
an accepted keyboard selection without changing zoom.

- Arrow keys favor nodes within 45 degrees of the requested direction and
  give more weight to alignment than distance.
- Page Down and Page Up cycle forward and backward through all nodes in scene
  order, including disconnected nodes. With no active node they select the
  first and last nodes respectively. Modified Page keys stay available to the host.
- Enter and Space call `onOpen` for the active node.
- `+` and `-` zoom. `0` fits the graph. Escape dismisses a visible hover card.

The canvas leaves Ctrl, Cmd and Alt shortcuts to the host.

## Explicitly unavailable, not successful

Browsing views return `KnowledgeValidationUnavailable`; the UI says **not
assessed**, never PASS. Snapshots expose leased raw reads for browsing.
Conformance validation remains a separate native operation; this reader has no
validation execution or bundle-conversion surface. Core reports and
OKF → engine → Profile authority are unchanged.

The reader has no search: no mandatory search/index/status/model stubs or
synthetic readiness states. A host that offers one can match titles with
`knowledgeTitleMatches` and the text of documents with `knowledgeTextMatches`;
both read captured concepts and need no index. Keep one `KnowledgeDocumentText`
for each concept while its snapshot is open: making one parses the document.
Optional semantic search belongs at a future controller
injection seam after pinned-query provenance and the prepared index changes are
integrated. That future work must preserve context, statuses, notices and source
provenance, not reuse the removed lossy provisional DTOs. Remote providers,
alternate vector persistence, sync and authoring are deferred.

## Migration from unpublished 0.1

0.2 replaces provisional `KnowledgeProject.root`, `snapshot`, project-level
`concept`/`graph`/`validation`, mandatory search/index/status and
`KnowledgeSearchModel` APIs. Use `project.refresh()`, select a bundle on the
returned lease, then read concepts/graph or revision-bound raw handles. Close
borrowed ownership explicitly. `KnowledgeException` becomes typed `KnowledgeFailure` with stable failure codes.
Provisional index/search/model DTOs were removed;
there is no compatibility shim or second backend contract.

Portable concept/graph/source values now live in `wayfinder/knowledge.dart` and are
re-exported from `wayfinder_flutter` and the existing model import paths. Existing
graph/helper consumers do not need import-path changes. Existing presentation
file-entry/tree models remain projections, not an alternative source backend.
Preferred-bundle policy and finding display values live in Flutter.
The two unpublished reader package directories were removed with no aliases.
Native hosts import `wayfinder/project.dart` for the read-only filesystem loader;
widgets and controllers use only `wayfinder/knowledge.dart`.
The package remains unpublished; local development overrides only core, as the
example shows. No validation/Health feature or execution framework is added.
