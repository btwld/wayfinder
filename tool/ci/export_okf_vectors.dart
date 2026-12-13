import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:wayfinder_embeddings/okf_knowledge.dart';
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';

/// Exports only the synthetic OKF fixture for cross-platform comparisons.
/// Run from packages/wayfinder_embeddings. The regular evaluation is the gate.
Future<void> main(List<String> arguments) async {
  final [output, ...options] = arguments;
  final single = switch (options) {
    [] => false,
    ['--single-thread'] => true,
    _ => throw ArgumentError('Expected OUTPUT [--single-thread]'),
  };
  const fixture = 'fixtures/okf_retrieval';
  final input = await File('$fixture/queries.json').readAsString();
  final data = jsonDecode(input) as Map<String, Object?>;
  final snapshot = await KnowledgeSnapshot.load(
    '$fixture/bundle',
    bundleId: 'evaluation',
  );
  final embedder = await LlamaEmbedder.open(
    loadEngine: single
        ? (model, params) => LlamaEngine.load(
            model,
            params: params.copyWith(
              numberOfThreads: 1,
              numberOfThreadsBatch: 1,
            ),
          )
        : null,
  );
  try {
    final generations = <String, Object?>{};
    for (final context in [false, true]) {
      final store = MemoryStore();
      final index = KnowledgeIndex(
        store: store,
        embedder: embedder,
        includeContext: context,
        countTokens: embedder.countTokens,
        maxTokens: embedder.model.maxTokens,
      );
      await index.synchronize(snapshot);
      final model = index.embeddingModelName;
      final chunks = {
        for (final chunk in await store.getAllChunks()) chunk.id: chunk,
      };
      final vectors = await store.getEmbeddingsForChunks(
        chunks.keys.toSet(),
        source: embedder.sourceName,
        modelName: model,
      );
      generations[context ? 'context' : 'body'] = {
        'modelName': model,
        'documents': [
          for (final vector in vectors)
            {
              'chunkId': vector.chunkId,
              'inputSha256':
                  (chunks[vector.chunkId]!.metadata['okfEmbeddingInputs']!
                          as Map<String, Object?>)
                      .values
                      .single,
              'vector': vector.vector,
            },
        ],
      };
    }
    final queries = <Map<String, Object?>>[];
    for (final row in (data['queries']! as List).cast<Map<String, Object?>>()) {
      final text = (row['query']! as String).trim();
      queries.add({
        'id': row['id'],
        'inputSha256': _digest(text),
        'vector': await embedder.generateQueryVector(text),
      });
    }
    await File(output).writeAsString(
      jsonEncode({
        'abi': Abi.current().toString(),
        'dart': Platform.version,
        'threads': single
            ? 1
            : LlamaEmbedder.threadsFor(Platform.numberOfProcessors),
        'runtime': wayfinderLlamaCppRuntime,
        'model': embedder.modelName,
        'modelSha256': embedder.model.sha256,
        'querySha256': _digest(input),
        'generations': generations,
        'queries': queries,
      }),
    );
  } finally {
    await embedder.dispose();
  }
}

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();
