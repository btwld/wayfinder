# 0.2.0 (unreleased)

- Search in the text of documents. `KnowledgeDocumentText` parses a concept once
  into the text a person reads, and `knowledgeTextMatches` gives the sections
  that have every word of a query, each with its heading, its best line and the
  ranges to mark. It needs no index or model. This adds `markdown` as a direct
  dependency.

- Make the graph readable at rest. The selected concept stands out with its
  lines and the concepts at their other end. Pointing at another one moves the
  highlight. Other lines are now 70% of the muted colour, and only highlighted
  lines have arrowheads.
- Names no longer fade. They wrap to two lines and take the side with the least
  line under them. A name covers no dot or other name, and hides when no side
  is free. The side changes only with the layout and the zoom. A name leaves
  room for an arrowhead that can stand between it and its dot.
- A dot is 8 to 16 px, by how many concepts link to it. A whole-bundle layout
  takes the shape of the view once. A later resize only fits it.
- The card of a line has one sentence for each link, with its direction.
- `KnowledgeGraphCanvas` gains `openId` for the ring of the open document,
  `brokenLinksOf`, `showLegend`, `controlsBuilder` and `fitPadding`. Its state
  gains `zoom`, `zoomIn` and `zoomOut`. The theme gains `focusRing` and
  `bodyStyle`. Keyboard focus is now a ring around the selected concept.
- Breaking (unpublished API): `KnowledgeGraphSceneLink.edges` replaces the
  `labels` and `origins` lists, and `backward` and `typed` follow from it. The
  default words of `KnowledgeGraphLabels.linkOrigin` are now lower case, to end
  a sentence. A selected concept has a ring only when it is also `openId`.

- The reader now imports Material widgets from `material_ui` for Flutter 3.50.
  Christiano Higuto proposed this change in
  [#200](https://github.com/btwld/wayfinder/pull/200). It landed in
  [#208](https://github.com/btwld/wayfinder/pull/208).

- Give `KnowledgeGraphCanvas` a visible focus ring on keyboard navigation.
  Arrows select by direction and Page Down and Page Up cycle through every
  node. Enter and Space open the active node. `+`, `-` and `0` zoom and fit.

- Reopen a file selected during refresh from the new lease when present.
  Drain late acquisition and release even when a listener closes the reader
  during the initial refresh notification.

- Build wide file rows on demand, skip superseded graph layouts and reuse
  completed layouts within a bundle and lease.

- Show uncaptured local files with their byte size and capture reason in wide
  and narrow file selection. Oversized documents/attachment bundles no longer
  prevent reading the captured documents; selection retains the inventory.

- Remove unused `KnowledgeFindingSource` and `KnowledgeFinding.source` (including
  the constructor argument); finding grouping/severity helpers retain their
  existing behavior and coverage. The desktop browsing consumer uses neither.

- Reload an active graph after successful refresh without overriding navigation
  away from Graph or an authorized fallback after a refresh error.

- Prefer root `knowledge` over nested namesakes; distinguish project and bundle
  file rows, support graph pointer/semantic selection, and expose an explicit
  reader `maxReadBytes` budget for larger host-approved resources.

- Add shared model-free reader/controller, portable independently leased snapshots,
  retained-byte memory/local backends and a runnable native example.
- Consume portable concepts/graphs, snapshots and memory captures from
  `package:wayfinder/knowledge.dart`, and native loading from `project.dart`.
  Delete the separate reader packages; depend only on `wayfinder` plus Flutter.
  Keep preference/finding presentation models in Flutter's model layer.
  Graph/layout/tree/helper behavior and borrowed ownership remain unchanged.
- Breaking (unpublished API): replace the provisional absolute-root/last-snapshot
  project contract with `refresh()` leases and bundle/resource access. Remove
  provisional mandatory search/index/model APIs and lossy DTOs; no dummy search.
  See `doc/integration.md` for migration and borrowed teardown.
- Observe failed retired-lease cleanup immediately and drain all accepted
  operations/cleanup before reporting the first close error; two controllers
  sharing coalesced capture retain independent snapshot ownership.
- Browsing views do not report validation results or PASS. Hosts can validate
  bundle content separately through the native validator; browsing exposes
  leased raw reads. Search remains separate.

# 0.1.0 (unreleased)

- Initial version, moved from an existing desktop reader: the portable knowledge
  models, file tree and link helpers, and graph layout.
- `KnowledgeGraphCanvas` and `KnowledgeTypePalette` move with them, without a
  design kit: `WayfinderReaderTheme` supplies colours and type,
  `KnowledgeGraphLabels` supplies the words, and hosts can pass the legend's
  icons and tooltip.
- The canvas handles touch, text scaling, right-to-left text, reduced motion and
  screen readers.
- Review fixes keep wheel zoom from fighting Fit, discard pending clicks on
  removed nodes, repaint scaled/directional text, and preserve hover colours
  across label caching. Shared graph targets use their nearest ring; resolved
  attachment IDs use their project-relative path rather than a raw link target.
- Synthetic graph target IDs now start with `/` (for example,
  `/unresolved:gone`) so they cannot collide with valid OKF concept IDs.
  Real concept IDs are unchanged. Hosts storing synthetic IDs must rebuild them
  from the scene; treat IDs as opaque and use node `kind`, `path` and `target`
  for navigation instead of parsing IDs.
- A non-concept link whose written target equals its source concept ID keeps its
  target node and edge; self-link suppression applies only to concept links.
- Graph labels preserve encoded URL path segments with invalid UTF-8 instead of
  aborting scene construction; valid URL segments still display decoded text.
- Live text size, direction and font changes refit an already-fitted canvas while
  preserving manually panned or zoomed views.
- Multiword title searches normalize per-word fallback scores so partial
  title/id/tag matches cannot outrank an exact title or title prefix.
- Search snippets retain the first match inside an unbroken token when moving
  either boundary to a space would exclude it.
- Malformed citations with oversized line numbers return null instead of throwing.
- The graph fills its bounded viewport under loose cross-axis constraints, such
  as an `Expanded` child of a `Column`, rather than collapsing to zero width.
- Graph paint is clipped to its viewport so panned or zoomed nodes, edges and
  labels cannot cover adjacent host content.
- `KnowledgeIndexState` and `KnowledgeIndexProgress` are provisional.
- Flattening a single bundle preserves files and folders with the same displayed
  names as project files, keeping their project-relative IDs and ancestry.
