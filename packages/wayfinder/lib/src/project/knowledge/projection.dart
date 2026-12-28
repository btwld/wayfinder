import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:okf/okf.dart';
import 'package:path/path.dart' as p;

import '../../bundle_file_kind.dart';
import '../../field_edges.dart';
import '../../knowledge/captured_project.dart';
import '../../knowledge/knowledge_models.dart';
import '../../knowledge/reader.dart';

KnowledgeCapturedBundle projectCapturedBundle({
  required String id,
  required String path,
  required List<KnowledgeCapturedFile> files,
}) {
  final documents = <String, OkfDocument>{};
  final indexes = <String, String>{};
  final logs = <String, String>{};
  final assets = <String>[];
  final failures = <String>[];
  for (final file in files) {
    final kind = classifyBundleFile(file.path);
    final bytes = file.bytes;
    if (kind != BundleFileKind.asset && bytes == null) {
      // A partial document inventory cannot yield an honest complete graph.
      failures.add(file.path);
      continue;
    }
    try {
      switch (kind) {
        case BundleFileKind.asset:
          assets.add(file.path);
        case BundleFileKind.indexDocument:
          indexes[file.path] = utf8.decode(bytes!);
        case BundleFileKind.logDocument:
          logs[file.path] = utf8.decode(bytes!);
        case BundleFileKind.concept:
          // Invalid semantic IDs do not erase the browsing inventory.
          OkfConceptId.fromDocumentPath(file.path);
          documents[file.path] = OkfDocument.parse(
            utf8.decode(bytes!),
            sourcePath: file.path,
          );
      }
    } on FormatException {
      failures.add(file.path);
    }
  }
  final bundle = OkfBundle.fromDocuments(
    documents,
    indexes: indexes,
    logs: logs,
    assets: assets,
  );
  final graph = OkfGraph.fromBundle(bundle);
  final fields = okfFieldEdges(bundle, [relationshipsLinkField]);
  KnowledgeLinkResolution resolution(OkfGraphResolution value) =>
      switch (value) {
        OkfGraphResolution.resolvedConcept =>
          KnowledgeLinkResolution.resolvedConcept,
        OkfGraphResolution.resolvedAsset =>
          KnowledgeLinkResolution.resolvedAsset,
        OkfGraphResolution.external => KnowledgeLinkResolution.external,
        OkfGraphResolution.descriptor => KnowledgeLinkResolution.descriptor,
        OkfGraphResolution.unresolved => KnowledgeLinkResolution.unresolved,
        OkfGraphResolution.invalid => KnowledgeLinkResolution.invalid,
      };
  KnowledgeLinkOrigin origin(OkfGraphEdgeOrigin value) => switch (value) {
    OkfGraphEdgeOrigin.bodyLink => KnowledgeLinkOrigin.body,
    OkfGraphEdgeOrigin.resource => KnowledgeLinkOrigin.resource,
    OkfGraphEdgeOrigin.sourceResource => KnowledgeLinkOrigin.sourceResource,
    OkfGraphEdgeOrigin.computation => KnowledgeLinkOrigin.computation,
    OkfGraphEdgeOrigin.executorResource => KnowledgeLinkOrigin.executorResource,
    OkfGraphEdgeOrigin.attesterResource => KnowledgeLinkOrigin.attesterResource,
  };
  final edges = <KnowledgeGraphEdge>[
    for (final e in graph.edges)
      KnowledgeGraphEdge(
        source: e.source.value,
        target: e.targetConcept?.value ?? e.rawTarget,
        origin: origin(e.origin),
        resolution: resolution(e.resolution),
        path: e.resolvedPath == null ? null : '$path/${e.resolvedPath}',
      ),
    for (final e in fields)
      KnowledgeGraphEdge(
        source: e.source.value,
        target: e.targetConcept?.value ?? e.rawTarget,
        origin: KnowledgeLinkOrigin.relationships,
        resolution: resolution(e.resolution),
        relationship: e.name,
        path: e.resolvedPath == null ? null : '$path/${e.resolvedPath}',
      ),
  ];
  // Preserve graph order and multiplicity. A written source resource
  // resolves relative to the referring concept, even across identical names.
  final related = fields.groupListsBy((edge) => edge.source);
  final backlinks = edges
      .where(
        (edge) => edge.resolution == KnowledgeLinkResolution.resolvedConcept,
      )
      .groupListsBy((edge) => edge.target);
  final reads = <OkfConceptId, List<OkfGraphEdge>>{};
  final sourcePaths = <(OkfConceptId, String), String?>{};
  for (final edge in graph.edges) {
    switch (edge.origin) {
      case OkfGraphEdgeOrigin.sourceResource:
        sourcePaths.putIfAbsent((
          edge.source,
          edge.rawTarget,
        ), () => edge.resolvedPath);
      case OkfGraphEdgeOrigin.computation:
      case OkfGraphEdgeOrigin.executorResource:
      case OkfGraphEdgeOrigin.attesterResource:
      case OkfGraphEdgeOrigin.bodyLink:
        (reads[edge.source] ??= []).add(edge);
      case OkfGraphEdgeOrigin.resource:
        break;
    }
  }
  final concepts = <KnowledgeConcept>[];
  for (final entry in bundle.concepts.entries) {
    final cid = entry.key.value;
    final doc = entry.value;
    final m = doc.metadata;
    final source = doc.sourceText!;
    final physicalLines = const LineSplitter().convert(source).length;
    final lineCount = physicalLines == 0 ? 1 : physicalLines;
    final bodyStart = doc.body.isEmpty
        ? 1
        : (doc.bodyStartLine ?? 1).clamp(1, lineCount);
    final filePath = '$path/${entry.key.documentPath}';
    concepts.add(
      KnowledgeConcept(
        bundle: id,
        id: cid,
        path: filePath,
        citation: '$filePath:$bodyStart-$lineCount',
        title: m.title ?? entry.key.basename,
        description: m.description,
        type: m.type ?? '',
        status: m.status.wireValue,
        tags: m.tags,
        trust: switch (m.trustTier) {
          OkfTrustTier.unverified => KnowledgeTrust.unverified,
          OkfTrustTier.machineConfirmed => KnowledgeTrust.machineConfirmed,
          OkfTrustTier.humanReviewed => KnowledgeTrust.humanReviewed,
        },
        frontmatter: doc.frontmatter,
        sources: [
          for (final s in m.sources)
            KnowledgeSource(
              id: s.id,
              resource: s.resource,
              title: s.title,
              author: s.author,
              path: _projectPath(
                path,
                sourcePaths[(entry.key, s.resource?.trim())],
              ),
            ),
        ],
        relationships: [
          for (final e in related[entry.key] ?? const <OkfFieldEdge>[])
            KnowledgeConceptRelationship(
              relationship: e.name,
              target: e.rawTarget,
              resolution: resolution(e.resolution),
              conceptId: e.targetConcept?.value,
              path: e.resolvedPath == null ? null : '$path/${e.resolvedPath}',
            ),
        ],
        backlinks: [
          for (final e in backlinks[cid] ?? const <KnowledgeGraphEdge>[])
            KnowledgeBacklink(
              conceptId: e.source,
              path: '$path/${e.source}.md',
              title:
                  bundle.concepts[OkfConceptId(e.source)]?.metadata.title ??
                  e.source,
              origin: e.origin,
              relationship: e.relationship,
            ),
        ],
        generated: m.generated == null
            ? null
            : KnowledgeConceptStamp(
                by: m.generated!.by,
                at: m.generated!.at == null
                    ? null
                    : DateTime.tryParse(m.generated!.at!),
                written: m.generated!.at,
              ),
        verified: [
          for (final v in m.verified)
            KnowledgeConceptStamp(
              by: v.by,
              at: v.at == null ? null : DateTime.tryParse(v.at!),
              written: v.at,
            ),
        ],
        staleAfter: m.staleAfter,
        computation: m.type == 'Attested Computation'
            ? KnowledgeComputation(
                runtime: m.runtime,
                reads: [
                  for (final e in reads[entry.key] ?? const <OkfGraphEdge>[])
                    KnowledgeComputationInput(
                      target: e.rawTarget,
                      origin: origin(e.origin),
                      resolution: resolution(e.resolution),
                      conceptId: e.targetConcept?.value,
                      path: _projectPath(path, e.resolvedPath),
                    ),
                ],
              )
            : null,
        body: doc.body,
        lineCount: lineCount,
      ),
    );
  }
  return KnowledgeCapturedBundle(
    id: id,
    summary: KnowledgeBundleSummary(
      name: p.posix.basename(path),
      path: path,
      conceptCount: concepts.length,
    ),
    concepts: concepts,
    graph: failures.isEmpty
        ? KnowledgeGraph(
            bundle: id,
            nodes: [
              for (final n in graph.nodes)
                KnowledgeGraphNode(
                  id: n.id.value,
                  path: '$path/${n.id.documentPath}',
                  title: n.title,
                  type: n.type,
                ),
            ],
            edges: edges,
          )
        : null,
    graphFailure: failures.isEmpty
        ? null
        : KnowledgeFailure(
            KnowledgeFailureCode.graphRefused,
            'graph',
            'Graph refused: uncaptured or malformed Markdown in ${failures.join(', ')}.',
            paths: List.unmodifiable([
              for (final file in failures) '$path/$file',
            ]),
          ),
  );
}

String? _projectPath(String bundle, String? path) =>
    path == null ? null : '$bundle/$path';
