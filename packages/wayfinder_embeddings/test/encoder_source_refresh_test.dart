import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:wayfinder_embeddings/okf_knowledge.dart';
import 'package:wayfinder_embeddings/src/storage/embedding_key.dart';
import 'package:wayfinder_embeddings/testing.dart';
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';

void main() {
  test('source and model delimiters cannot alias input hashes', () {
    const model = 'shared:okf-context-v2';
    final key = embeddingInputKey('service::dev', model);
    expect(key, isNot(embeddingInputKey('service', 'dev::$model')));
    expect(key, isNot(endsWith(':okf-context-v2')));
    expect(key, isNot(endsWith(':okf-body-v1')));
  });

  test(
    'a legacy model-only hash misses once even if the input still matches',
    () async {
      final store = MemoryStore();
      addTearDown(store.close);
      final embedder = DeterministicTestEmbedder();
      final index = KnowledgeIndex(store: store, embedder: embedder);
      final snapshot = KnowledgeSnapshot.fromSources({
        'a.md': '---\ntype: Guideline\ntitle: Example\n---\n\nExample body.\n',
      }, bundleId: 'one');
      final chunk = snapshot.chunks.single;
      final model = index.embeddingModelName;
      final text = snapshot.textFor(chunk, includeContext: true);
      final hash = sha256.convert(utf8.encode(text)).toString();
      await store.storeChunk(
        chunk.copyWith(
          metadata: {
            ...chunk.metadata,
            'okfEmbeddingInputs': {model: hash},
          },
        ),
      );
      await store.storeEmbedding(
        Embedding(
          chunkId: chunk.id,
          source: embedder.sourceName,
          modelName: model,
          vector: List.filled(embedder.dimension, -1),
        ),
      );
      expect((await index.synchronize(snapshot)).embeddedChunks, 1);
      expect(
        (await store.getEmbedding(chunk.id))!.vector,
        DeterministicTestEmbedder.wordVector(text),
      );
      final unchanged = await index.synchronize(snapshot);
      expect((unchanged.embeddedChunks, unchanged.writtenChunks), (0, 0));
    },
  );
}
