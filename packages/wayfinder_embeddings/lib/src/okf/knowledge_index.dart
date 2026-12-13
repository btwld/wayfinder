import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:okf/okf.dart';
import 'package:wayfinder/project.dart'
    show
        ProjectBundle,
        WayfinderException,
        WayfinderCancellation,
        throwIfCancelled,
        KnowledgeMetadataFilter;
import 'package:wayfinder/wayfinder.dart'
    show OkfFieldEdge, pathTargetDisplay, resolvePathTarget;

import '../embedding/base_embedder.dart';
import '../models/chunk.dart';
import '../models/embedding.dart';
import '../models/search_result.dart';
import '../storage/base_store.dart';
import '../storage/embedding_key.dart';
import '../store/generation_format.dart';
import '../util/float32.dart';
import '../util/similarity.dart';
import 'knowledge_snapshot.dart';

export 'package:wayfinder/project.dart' show KnowledgeMetadataFilter;

/// The [KnowledgeSearchPolicy.secondPassageMargin] of knowledge store
/// searches, selected on the development split of the 160-query comparison
/// fixture.
const knowledgeSecondPassageMargin = 0.03;

/// Explicit consumer policy, never written into an OKF document.
class KnowledgeSearchPolicy {
  KnowledgeSearchPolicy({
    this.currentOnly = false,
    this.metadataFilter,
    this.asOf,
    Set<OkfLifecycleStatus>? statuses,
    Set<String> conceptTypes = const {},
    Set<String> pathPrefixes = const {},
    this.expandRelationships = false,
    Map<String, String> governingSources = const {},
    this.secondPassageMargin,
  }) : statuses = statuses == null ? null : Set.unmodifiable(statuses),
       conceptTypes = Set.unmodifiable(conceptTypes),
       pathPrefixes = Set.unmodifiable(pathPrefixes),
       governingSources = Map.unmodifiable(governingSources) {
    if (currentOnly && asOf == null) {
      throw ArgumentError('currentOnly requires an explicit asOf date.');
    }
    if (secondPassageMargin case final margin?
        when !margin.isFinite || margin < 0) {
      throw ArgumentError.value(
        margin,
        'secondPassageMargin',
        'must be finite and nonnegative',
      );
    }
    for (final start in governingSources.keys) {
      final visited = <String>{};
      String? path = start;
      while (path != null) {
        if (!visited.add(path)) {
          throw ArgumentError('Cyclic governing sources: $start');
        }
        path = governingSources[path];
      }
    }
  }

  /// Additional frontmatter restrictions, combined with the policy below.
  final KnowledgeMetadataFilter? metadataFilter;

  /// Excludes deprecated/stale concepts, while retaining drafts and unverified
  /// material. Use [statuses] for an explicitly historical or narrower query.
  final bool currentOnly;
  final DateTime? asOf;
  final Set<OkfLifecycleStatus>? statuses;
  final Set<String> conceptTypes;
  final Set<String> pathPrefixes;
  final bool expandRelationships;

  /// Lower-authority concept path -> governing concept path. No inference from
  /// concept type, link label, verification tier, or similarity establishes it.
  final Map<String, String> governingSources;

  /// Also returns a document's second-best passage, after its best one, when
  /// it scores within this margin of it. The context limit counts documents,
  /// so the extra passage never displaces one. Null keeps one passage per
  /// document.
  final double? secondPassageMargin;

  bool allows(KnowledgeSnapshot snapshot, String path) {
    final metadata = snapshot.metadataFor(path);
    return (metadataFilter?.allows(metadata.raw, path) ?? true) &&
        (!currentOnly ||
            (metadata.status != OkfLifecycleStatus.deprecated &&
                !metadata.isStale(asOf))) &&
        (statuses?.contains(metadata.status) ?? true) &&
        (conceptTypes.isEmpty || conceptTypes.contains(metadata.type)) &&
        (pathPrefixes.isEmpty ||
            pathPrefixes.any(OkfConceptId.fromDocumentPath(path).isWithin));
  }
}

/// A cited passage selected as a match, governing source, or related context.
class KnowledgeContextHit {
  const KnowledgeContextHit(
    this.result,
    this.reason, {
    this.viaPath,
    this.edge,
    this.fieldEdge,
  });
  final SearchResult result;
  final String reason;
  final String? viaPath;

  /// The okf graph edge a `relationship` hit was reached through, or
  /// [fieldEdge] when a frontmatter link field declared it.
  final OkfGraphEdge? edge;
  final OkfFieldEdge? fieldEdge;
}

/// What a [KnowledgeNotice] reports. [wireValue] is the stable code a host
/// matches; a later release may add codes, so a `switch` over them keeps a
/// default.
enum KnowledgeNoticeCode {
  /// A match links, through a typed `relationships` entry or a body link, to
  /// a target that resolves to no concept of the bundle.
  unresolvedRelationship('unresolved-relationship'),

  /// A match's `resource`, `sources[].resource`, `computation`,
  /// `executor.resource` or `attester.resource` is a path that names no file
  /// or directory, in the bundle or, for one that leaves the bundle, on
  /// disk. These fields cite what a concept rests on; they are not
  /// relationships.
  unresolvedSource('unresolved-source'),

  /// A governing source the search policy names is excluded by the policy or
  /// has no passage, so it could not be added as context.
  governingSourceUnavailable('governing-source-unavailable'),

  /// Another operation was refreshing the index, and the search served the
  /// last published generation (`StaleIndexPolicy.serveWhileRefreshing`).
  refreshInProgress('refresh-in-progress'),

  /// Files changed after the served generation was built, so passages cited
  /// from them may no longer match the files.
  sourceChanged('source-changed');

  const KnowledgeNoticeCode(this.wireValue);

  /// The kebab-case code, such as `unresolved-relationship`.
  final String wireValue;
}

/// Something a search reports besides its passages: a stable [code], the
/// sentence [message], and the [paths] it concerns.
///
/// A host tells notices apart by [code], never by their text. [text] is what
/// `wayfinder search` prints after `Notice: ` and lists under `notices` in its
/// JSON.
final class KnowledgeNotice {
  KnowledgeNotice(
    this.code,
    this.message, {
    Iterable<String> paths = const [],
    this.target,
    this.bundle,
  }) : paths = List.unmodifiable(paths);

  final KnowledgeNoticeCode code;

  /// The sentence for a reader, without the code or the name of the bundle
  /// it concerns, such as `An index refresh is running; these results come
  /// from the last completed index.`
  final String message;

  /// Bundle-relative paths it concerns, sorted:
  ///
  /// - [KnowledgeNoticeCode.unresolvedRelationship]: the matched concepts
  ///   whose link to [target] did not resolve;
  /// - [KnowledgeNoticeCode.unresolvedSource]: the matched concepts whose
  ///   source path [target] names nothing;
  /// - [KnowledgeNoticeCode.governingSourceUnavailable]: the governing
  ///   source;
  /// - [KnowledgeNoticeCode.sourceChanged]: every file added, removed or
  ///   edited since the served generation was built, while [message] names
  ///   at most ten;
  /// - [KnowledgeNoticeCode.refreshInProgress]: none.
  final List<String> paths;

  /// The link target or source path as written, for
  /// [KnowledgeNoticeCode.unresolvedRelationship] and
  /// [KnowledgeNoticeCode.unresolvedSource]; otherwise null.
  final String? target;

  /// The bundle it concerns, in the notices of a project search, which ranks
  /// several bundles together; null in one bundle's own response.
  final ProjectBundle? bundle;

  /// The line `wayfinder search` prints after `Notice: ` and lists under
  /// `notices` in its JSON: [message], after its code and a colon for
  /// `refresh-in-progress` and `source-changed`, as the command has always
  /// printed them, and after the [bundle]'s name and a colon when it has one.
  String get text {
    final line = switch (code) {
      KnowledgeNoticeCode.refreshInProgress ||
      KnowledgeNoticeCode.sourceChanged => '${code.wireValue}: $message',
      KnowledgeNoticeCode.unresolvedRelationship ||
      KnowledgeNoticeCode.unresolvedSource ||
      KnowledgeNoticeCode.governingSourceUnavailable => message,
    };
    return switch (bundle) {
      final bundle? => '${bundle.name}: $line',
      null => line,
    };
  }

  /// This notice, about [bundle].
  KnowledgeNotice about(ProjectBundle bundle) => KnowledgeNotice(
    code,
    message,
    paths: paths,
    target: target,
    bundle: bundle,
  );

  @override
  String toString() => text;
}

/// What a search collects for one notice sentence before it reports it.
typedef _NoticeFacts = ({
  KnowledgeNoticeCode code,
  String? target,
  Set<String> paths,
});

class KnowledgeSearchResponse {
  KnowledgeSearchResponse({
    required List<SearchResult> matches,
    required List<KnowledgeContextHit> context,
    required List<KnowledgeNotice> notices,
    Map<String, Map<String, String?>> sourcePaths = const {},
  }) : matches = List.unmodifiable(matches),
       context = List.unmodifiable(context),
       notices = List.unmodifiable(notices),
       sourcePaths = Map.unmodifiable({
         for (final entry in sourcePaths.entries)
           entry.key: Map<String, String?>.unmodifiable(entry.value),
       });

  /// Per-document source decisions from the same resolver that emits notices.
  /// Values are bundle-relative display paths, or null to retain the raw label.
  final Map<String, Map<String, String?>> sourcePaths;

  /// Query-ranked matches, one best passage per concept.
  final List<SearchResult> matches;

  /// Bounded context after applying explicit governing and relationship policy.
  final List<KnowledgeContextHit> context;

  /// Missing/excluded governing context and unresolved links, one notice per
  /// sentence, in the order first found.
  final List<KnowledgeNotice> notices;
}

Future<KnowledgeSearchResponse> searchStoredGeneration({
  required KnowledgeSnapshot snapshot,
  required GenerationReader reader,
  required BaseEmbedder embedder,
  required String bundleRoot,
  required String query,
  required int limit,
  int? contextLimit,
  KnowledgeSearchPolicy? policy,
  WayfinderCancellation? cancel,
}) =>
    KnowledgeIndex._fromGeneration(
      snapshot: snapshot,
      reader: reader,
      embedder: embedder,
      bundleRoot: bundleRoot,
    ).search(
      query,
      limit: limit,
      contextLimit: contextLimit,
      policy: policy,
      cancel: cancel,
    );

/// Synchronizes one bundle and searches an explicit eligible concept set.
///
/// The caller owns the store and embedder. Synchronization must not
/// overlap searches on this instance. Separate instances should coordinate
/// writes to the same bundle. Search reads the eligible stored vectors and
/// scores them exactly.
class KnowledgeIndex {
  /// Opens the snapshot and store from the same completed index generation.
  ///
  /// The caller verifies snapshot/configuration identity and owns the store and
  /// embedder. No synchronization, token fitting or document encoding occurs.
  /// Semantic search checks that every eligible passage has a compatible vector.
  KnowledgeIndex.fromSnapshot({
    required KnowledgeSnapshot snapshot,
    required BaseStore store,
    required this.embedder,
    this.includeContext = true,
    this.bundleRoot,
  }) : _store = store,
       _reader = null,
       countTokens = null,
       maxTokens = null,
       _snapshot = snapshot;

  KnowledgeIndex._fromGeneration({
    required KnowledgeSnapshot snapshot,
    required GenerationReader reader,
    required this.embedder,
    this.bundleRoot,
  }) : _store = null,
       _reader = reader,
       includeContext = true,
       countTokens = null,
       maxTokens = null,
       _snapshot = snapshot;

  KnowledgeIndex({
    required BaseStore store,
    required this.embedder,
    this.includeContext = true,
    this.countTokens,
    this.maxTokens,
    this.bundleRoot,
  }) : _store = store,
       _reader = null {
    if ((countTokens == null) != (maxTokens == null) ||
        (maxTokens != null && maxTokens! <= 0)) {
      throw ArgumentError(
        'Supply a tokenizer and positive maxTokens together.',
      );
    }
  }
  final BaseStore? _store;
  final GenerationReader? _reader;
  BaseStore get store => _store!;
  final BaseEmbedder embedder;

  /// Whether each passage is embedded with its title, description and section
  /// context (`okf-context-v2`) instead of its body alone (`okf-body-v1`).
  ///
  /// An index built with one setting cannot search vectors written with the
  /// other.
  final bool includeContext;
  final Future<int> Function(String)? countTokens;
  final int? maxTokens;

  /// The bundle's directory on disk, where a source path that leaves the
  /// bundle, such as `../../lib/billing.dart`, is looked up. Without it such
  /// a path is never reported as [KnowledgeNoticeCode.unresolvedSource]:
  /// the snapshot alone cannot tell whether it exists.
  final String? bundleRoot;
  KnowledgeSnapshot? _snapshot;
  bool _synchronizing = false;
  int _searches = 0;
  final _queryCache = <String, List<double>>{};

  String get embeddingModelName =>
      '${embedder.modelName}:okf-${includeContext ? 'context-v2' : 'body-v1'}';

  /// Embeds missing/changed inputs before one atomic replacement. Failed loads
  /// or inference leave the prior store/index usable. Other bundles are retained.
  ///
  /// [onEmbedded] reports the inputs embedded so far and the total, before
  /// the first batch of 32 and after each one. [cancel] is checked before
  /// each batch and before the store is written; a cancelled call throws
  /// `WayfinderException.cancelled()` and leaves the store as it was.
  Future<({int embeddedChunks, int removedChunks, int writtenChunks})>
  synchronize(
    KnowledgeSnapshot input, {
    void Function(int embedded, int total)? onEmbedded,
    WayfinderCancellation? cancel,
  }) async {
    if (_synchronizing || _searches > 0) {
      throw StateError(
        'Await active searches/synchronization before updating.',
      );
    }
    if (_snapshot != null && _snapshot!.bundleId != input.bundleId) {
      throw ArgumentError('Create a separate index for a different bundle ID.');
    }
    _synchronizing = true;
    try {
      final snapshot = countTokens == null
          ? input
          : await input.fitInputs(
              countTokens: countTokens!,
              maxTokens: maxTokens!,
              includeContext: includeContext,
            );
      final previous = {
        for (final chunk in await store.getAllChunks()) chunk.id: chunk,
      };
      final ids = snapshot.chunks.map((chunk) => chunk.id).toSet();
      final removed = previous.values
          .where(
            (chunk) =>
                (chunk.metadata['okf'] as Map?)?['bundleId'] ==
                    snapshot.bundleId &&
                !ids.contains(chunk.id),
          )
          .map((chunk) => chunk.id)
          .toSet();
      final model = embeddingModelName;
      final source = embedder.sourceName;
      final key = embeddingInputKey(source, model);
      final cached = (await store.getEmbeddingsForChunks(
        ids,
        source: source,
        modelName: model,
      )).map((item) => item.chunkId).toSet();
      final pending = <({Chunk chunk, String text})>[];
      final writes = <Chunk>[];
      for (final chunk in snapshot.chunks) {
        final inputHashes = <String, Object?>{
          ...?previous[chunk.id]?.metadata['okfEmbeddingInputs']
              as Map<String, Object?>?,
        };
        final text = snapshot.textFor(chunk, includeContext: includeContext);
        final hash = sha256.convert(utf8.encode(text)).toString();
        if (!cached.contains(chunk.id) || inputHashes[key] != hash) {
          pending.add((chunk: chunk, text: text));
        }
        inputHashes.remove(model); // The legacy key cannot identify a source.
        inputHashes[key] = hash;
        final updated = chunk.copyWith(
          metadata: {...chunk.metadata, 'okfEmbeddingInputs': inputHashes},
        );
        if (previous[chunk.id] != updated) writes.add(updated);
      }
      final vectors = <Embedding>[];
      onEmbedded?.call(0, pending.length);
      for (var offset = 0; offset < pending.length; offset += 32) {
        throwIfCancelled(cancel);
        final batch = pending.skip(offset).take(32).toList();
        final encoded = await embedder.generateEmbeddings(
          batch.map((item) => item.text).toList(),
        );
        if (encoded.length != batch.length ||
            encoded.any((vector) => vector.length != embedder.dimension)) {
          throw StateError('Embedder returned an invalid batch shape.');
        }
        for (var i = 0; i < batch.length; i++) {
          vectors.add(
            Embedding(
              chunkId: batch[i].chunk.id,
              source: source,
              modelName: model,
              vector: encoded[i],
            ),
          );
        }
        onEmbedded?.call(offset + batch.length, pending.length);
      }
      throwIfCancelled(cancel);
      if (writes.isNotEmpty || vectors.isNotEmpty || removed.isNotEmpty) {
        await store.replaceChunks(
          chunks: writes,
          embeddings: vectors,
          removeChunkIds: removed,
        );
      }
      _snapshot = snapshot;
      return (
        embeddedChunks: pending.length,
        removedChunks: removed.length,
        writtenChunks: writes.length,
      );
    } finally {
      _synchronizing = false;
    }
  }

  /// Ranks the eligible passages by their similarity to [query] and adds the
  /// [policy]'s context.
  ///
  /// [cancel] is checked before the query is encoded and again before the
  /// passages are scored; a cancelled call throws
  /// `WayfinderException.cancelled()`. A query vector being encoded is not
  /// interrupted.
  Future<KnowledgeSearchResponse> search(
    String query, {
    KnowledgeSearchPolicy? policy,
    int limit = 5,
    int? contextLimit,
    WayfinderCancellation? cancel,
  }) async {
    final snapshot = _snapshot;
    if (snapshot == null || _synchronizing) {
      throw StateError('Synchronize the index before searching.');
    }
    throwIfCancelled(cancel);
    final budget = contextLimit ?? limit;
    if (query.trim().isEmpty || limit <= 0 || budget <= 0) {
      return KnowledgeSearchResponse(matches: [], context: [], notices: []);
    }
    final effective = policy ?? KnowledgeSearchPolicy();
    final eligible = _eligibleChunks(snapshot, effective);
    _searches++;
    try {
      final dense = <SearchResult>[];
      if (eligible.isNotEmpty) {
        if (_reader case final reader?) {
          final vector = await _queryVector(query);
          throwIfCancelled(cancel);
          return await _searchGeneration(
            reader,
            snapshot,
            eligible,
            vector,
            policy: effective,
            limit: limit,
            budget: budget,
            cancel: cancel,
          );
        }
        final stored = await store.getEmbeddingsForChunks(
          eligible.keys.toSet(),
          source: embedder.sourceName,
          modelName: embeddingModelName,
        );
        if (stored.length != eligible.length) {
          throw StateError(
            'Dense search requires compatible embeddings for every eligible '
            'passage in the $embeddingModelName space. Synchronize the index '
            'again, or open it with the includeContext setting and model that '
            'built it.',
          );
        }
        final vector = await _queryVector(query);
        throwIfCancelled(cancel);
        for (final embedding in stored) {
          dense.add(
            SearchResult(
              chunk: eligible[embedding.chunkId]!,
              embedding: embedding,
              similarity: cosineSimilarity(vector, embedding.vector),
            ),
          );
        }
        dense.sort(_compareHits);
      }
      return _contextForEligible(
        snapshot,
        eligible,
        dense,
        policy: effective,
        limit: limit,
        budget: budget,
      );
    } finally {
      _searches--;
    }
  }

  /// The query embedding, kept for the 100 most recent queries.
  Future<List<double>> _queryVector(String query) async {
    final key = query.trim();
    final vector =
        _queryCache.remove(key) ?? await embedder.generateQueryVector(key);
    _queryCache[key] = vector;
    if (_queryCache.length > 100) {
      _queryCache.remove(_queryCache.keys.first);
    }
    return vector;
  }

  static int _compareHits(SearchResult left, SearchResult right) {
    final score = right.similarity.compareTo(left.similarity);
    if (score != 0) return score;
    final path = left.chunk.sourcePath.compareTo(right.chunk.sourcePath);
    return path == 0 ? left.chunk.id.compareTo(right.chunk.id) : path;
  }

  Future<KnowledgeSearchResponse> _searchGeneration(
    GenerationReader reader,
    KnowledgeSnapshot snapshot,
    Map<String, Chunk> eligible,
    List<double> query, {
    required KnowledgeSearchPolicy policy,
    required int limit,
    required int budget,
    required WayfinderCancellation? cancel,
  }) async {
    final chunks = snapshot.chunks;
    final allowed = <int>{
      for (final (ordinal, chunk) in chunks.indexed)
        if (eligible.containsKey(chunk.id)) ordinal,
    };
    final (:vector, :scoreError) = _nearestQuery(query);
    SearchResult score(int ordinal, Float32List row) {
      if (row.length != query.length || row.any((value) => !value.isFinite)) {
        throw const FormatException(
          'A vector has the wrong dimension or values.',
        );
      }
      final chunk = chunks[ordinal];
      return SearchResult(
        chunk: chunk,
        embedding: Embedding(
          chunkId: chunk.id,
          source: embedder.sourceName,
          modelName: embeddingModelName,
          vector: row,
        ),
        similarity: cosineSimilarity(query, row),
      );
    }

    var count = math.min(limit + 1, allowed.length);
    late List<SearchResult> ranked;
    late double boundary;
    while (true) {
      final near = await reader.nearest(
        vector,
        count,
        allowed: allowed.length == chunks.length ? null : allowed,
      );
      throwIfCancelled(cancel);
      if (near.length != count) {
        throw WayfinderException(
          'index-incompatible',
          'The generation reader returned ${near.length} nearest rows; expected $count.',
        );
      }
      final seen = <int>{};
      ranked = [];
      boundary = double.infinity;
      for (final row in near) {
        if (!allowed.contains(row.ordinal) || !seen.add(row.ordinal)) {
          throw const WayfinderException(
            'index-incompatible',
            'The generation reader returned an excluded or duplicate row.',
          );
        }
        final hit = score(row.ordinal, row.vector);
        ranked.add(hit);
        boundary = math.min(
          boundary,
          scoreError == 0
              ? hit.similarity
              : cosineSimilarity(vector, row.vector),
        );
      }
      ranked.sort(_compareHits);
      if (count == allowed.length) break;
      final paths = <String>{};
      final cutoff = ranked
          .where((hit) => paths.add(hit.chunk.sourcePath))
          .take(limit)
          .last;
      if (paths.length == limit && cutoff.similarity > boundary + scoreError) {
        break;
      }
      count = math.min(count * 2, allowed.length);
    }

    final response = _contextForEligible(
      snapshot,
      eligible,
      ranked,
      policy: policy,
      limit: limit,
      budget: budget,
    );
    if (count == allowed.length) return response;
    // Unscored rows score at most boundary + scoreError. Reading the rest of a
    // document in context only when one of them could be its best passage or
    // within the margin of it gives the passages of a complete ranking. The
    // context limit counts documents, so assembling again cannot add one or
    // change a match.
    final margin = policy.secondPassageMargin ?? 0;
    final best = <String, double>{};
    for (final hit in ranked) {
      best.putIfAbsent(hit.chunk.sourcePath, () => hit.similarity);
    }
    final paths = {
      for (final hit in response.context)
        if ((best[hit.result.chunk.sourcePath] ?? double.negativeInfinity) -
                margin <=
            boundary + scoreError)
          hit.result.chunk.sourcePath,
    };
    final scored = {for (final hit in ranked) hit.chunk.id};
    final ordinals = [
      for (final ordinal in allowed)
        if (paths.contains(chunks[ordinal].sourcePath) &&
            !scored.contains(chunks[ordinal].id))
          ordinal,
    ];
    if (ordinals.isEmpty) return response;
    final rows = await reader.rows(ordinals);
    throwIfCancelled(cancel);
    if (rows.length != ordinals.length) {
      throw const WayfinderException(
        'index-incompatible',
        'The generation reader did not return every requested context row.',
      );
    }
    return _contextForEligible(
      snapshot,
      eligible,
      [
        ...ranked,
        for (final (index, ordinal) in ordinals.indexed)
          score(ordinal, rows[index]),
      ]..sort(_compareHits),
      policy: policy,
      limit: limit,
      budget: budget,
    );
  }

  /// Bounds the score change from passing a float32 query to the reader.
  /// The difference of unit query vectors bounds their dot-product difference
  /// with any unit row. Expanding an ambiguous cutoff also preserves ties.
  static ({Float32List vector, double scoreError}) _nearestQuery(
    List<double> query,
  ) {
    final scale = vectorScale(query, 'query');
    var vector = Float32List.fromList(query);
    if (scale == 0 ||
        query.indexed.every((entry) => entry.$2 == vector[entry.$1])) {
      return (vector: vector, scoreError: 0);
    }
    final scaled = [for (final value in query) value / scale];
    if (vector.any((value) => !value.isFinite) ||
        vector.every((value) => value == 0)) {
      vector = Float32List.fromList(scaled);
    }
    final roundedScale = vectorScale(vector);
    final rounded = [for (final value in vector) value / roundedScale];
    double norm(List<double> values) =>
        math.sqrt(values.fold(0.0, (sum, value) => sum + value * value));
    final originalNorm = norm(scaled);
    final roundedNorm = norm(rounded);
    final error = norm([
      for (final (index, value) in scaled.indexed)
        value / originalNorm - rounded[index] / roundedNorm,
    ]);
    return (vector: vector, scoreError: error + query.length * 1e-14);
  }

  /// Applies the same eligibility and context policy to externally ranked hits.
  /// Unknown or excluded chunk IDs are ignored. Scores do not establish authority.
  KnowledgeSearchResponse contextForMatches(
    Iterable<SearchResult> ranked, {
    KnowledgeSearchPolicy? policy,
    int limit = 5,
    int? contextLimit,
  }) {
    final snapshot = _snapshot;
    if (snapshot == null || _synchronizing) {
      throw StateError('Synchronize the index before assembling context.');
    }
    final budget = contextLimit ?? limit;
    if (limit <= 0 || budget <= 0) {
      return KnowledgeSearchResponse(matches: [], context: [], notices: []);
    }
    final effective = policy ?? KnowledgeSearchPolicy();
    return _contextForEligible(
      snapshot,
      _eligibleChunks(snapshot, effective),
      ranked,
      policy: effective,
      limit: limit,
      budget: budget,
    );
  }

  Map<String, Chunk> _eligibleChunks(
    KnowledgeSnapshot snapshot,
    KnowledgeSearchPolicy policy,
  ) {
    final paths = snapshot.conceptPaths;
    for (final path in [
      ...policy.governingSources.keys,
      ...policy.governingSources.values,
    ]) {
      if (!paths.contains(path)) {
        throw ArgumentError('Unknown governing concept: $path');
      }
    }
    return {
      for (final chunk in snapshot.chunks)
        if (policy.allows(snapshot, chunk.sourcePath)) chunk.id: chunk,
    };
  }

  KnowledgeSearchResponse _contextForEligible(
    KnowledgeSnapshot snapshot,
    Map<String, Chunk> eligible,
    Iterable<SearchResult> ranked, {
    required KnowledgeSearchPolicy policy,
    required int limit,
    required int budget,
  }) {
    final best = <String, SearchResult>{};
    for (final hit in ranked) {
      if (eligible[hit.chunk.id] case final chunk?) {
        best.putIfAbsent(
          chunk.sourcePath,
          () => SearchResult(
            chunk: chunk,
            embedding: hit.embedding,
            similarity: hit.similarity,
          ),
        );
      }
    }
    final matches = best.values.take(limit).toList();
    final second = <String, SearchResult>{};
    if (policy.secondPassageMargin case final margin?) {
      for (final hit in ranked) {
        final chunk = eligible[hit.chunk.id];
        final top = chunk == null ? null : best[chunk.sourcePath];
        if (chunk == null ||
            top == null ||
            top.chunk.id == chunk.id ||
            hit.similarity < top.similarity - margin) {
          continue;
        }
        // Like the best passage, cite the stored chunk, never the caller's.
        second.putIfAbsent(
          chunk.sourcePath,
          () => SearchResult(
            chunk: chunk,
            embedding: hit.embedding,
            similarity: hit.similarity,
          ),
        );
      }
    }
    final byPath = <String, Chunk>{};
    for (final chunk in eligible.values) {
      byPath.putIfAbsent(chunk.sourcePath, () => chunk);
    }
    final context = <KnowledgeContextHit>[];
    final seen = <String>{};
    var documents = 0;
    // One notice per sentence, in the order first found, with every path
    // that led to it.
    final notices = <String, _NoticeFacts>{};
    void notice(
      KnowledgeNoticeCode code,
      String message, {
      required String path,
      String? target,
    }) => notices
        .putIfAbsent(
          message,
          () => (code: code, target: target, paths: <String>{}),
        )
        .paths
        .add(path);
    void add(
      String path,
      String reason, {
      String? via,
      OkfGraphEdge? edge,
      OkfFieldEdge? fieldEdge,
    }) {
      if (documents >= budget || seen.contains(path)) return;
      final governor = policy.governingSources[path];
      if (governor != null) {
        if (!byPath.containsKey(governor)) {
          notice(
            KnowledgeNoticeCode.governingSourceUnavailable,
            'Governing source excluded or has no passage: $governor',
            path: governor,
          );
        } else {
          add(governor, 'governing', via: path);
        }
      }
      if (documents >= budget || !seen.add(path)) return;
      final chunk = byPath[path];
      if (chunk == null) return;
      documents++;
      for (final hit in [
        best[path] ??
            SearchResult(chunk: chunk, embedding: null, similarity: 0),
        ?second[path],
      ]) {
        context.add(
          KnowledgeContextHit(
            hit,
            reason,
            viaPath: via,
            edge: edge,
            fieldEdge: fieldEdge,
          ),
        );
      }
    }

    void follow(
      String source, {
      required OkfConceptId? targetConcept,
      required OkfGraphResolution resolution,
      required String rawTarget,
      OkfGraphEdge? edge,
      OkfFieldEdge? fieldEdge,
    }) {
      final target = targetConcept?.documentPath;
      if (target != null && byPath.containsKey(target)) {
        add(
          target,
          'relationship',
          via: source,
          edge: edge,
          fieldEdge: fieldEdge,
        );
      } else if (resolution == OkfGraphResolution.unresolved ||
          resolution == OkfGraphResolution.invalid) {
        notice(
          KnowledgeNoticeCode.unresolvedRelationship,
          'Unresolved relationship: $rawTarget',
          path: source,
          target: rawTarget,
        );
      }
    }

    for (final match in matches) {
      final source = match.chunk.sourcePath;
      add(source, 'match');
      if (!policy.expandRelationships) continue;
      for (final edge in snapshot.fieldEdges.where(
        (edge) => edge.source.documentPath == source,
      )) {
        follow(
          source,
          targetConcept: edge.targetConcept,
          resolution: edge.resolution,
          rawTarget: edge.rawTarget,
          fieldEdge: edge,
        );
      }
      for (final edge in snapshot.graph.edges.where(
        (edge) => edge.source.documentPath == source,
      )) {
        if (edge.origin == OkfGraphEdgeOrigin.bodyLink) {
          follow(
            source,
            targetConcept: edge.targetConcept,
            resolution: edge.resolution,
            rawTarget: edge.rawTarget,
            edge: edge,
          );
          continue;
        }
        // A path-valued field cites a source. One that names a concept is
        // still context; one that names nothing is a source problem.
        final target = edge.targetConcept?.documentPath;
        if (target != null && byPath.containsKey(target)) {
          add(target, 'relationship', via: source, edge: edge);
        } else if (resolvePathTarget(
          edge,
          inBundle: snapshot.inventoryPaths.contains,
          rootPath: bundleRoot,
        ).missing) {
          notice(
            KnowledgeNoticeCode.unresolvedSource,
            'Unresolved source: ${edge.rawTarget}',
            path: source,
            target: edge.rawTarget,
          );
        }
      }
    }
    return KnowledgeSearchResponse(
      matches: matches,
      context: context,
      sourcePaths: _sourcePaths(snapshot),
      notices: [
        for (final MapEntry(key: message, :value) in notices.entries)
          KnowledgeNotice(
            value.code,
            message,
            paths: value.paths.toList()..sort(),
            target: value.target,
          ),
      ],
    );
  }

  Map<String, Map<String, String?>> _sourcePaths(KnowledgeSnapshot snapshot) {
    final paths = <String, Map<String, String?>>{};
    for (final edge in snapshot.graph.edges) {
      if (edge.origin == OkfGraphEdgeOrigin.bodyLink) continue;
      final resolved = resolvePathTarget(
        edge,
        inBundle: snapshot.inventoryPaths.contains,
        rootPath: bundleRoot,
      );
      (paths[edge.source.documentPath] ??= {})[edge.rawTarget] =
          pathTargetDisplay(resolved, edge);
    }
    return paths;
  }
}
