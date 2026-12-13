import 'dart:io';

import 'package:test/test.dart';
import 'package:wayfinder_drift/wayfinder_drift.dart';
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';

void main() {
  test(
    'reordering caller lists cannot mix committed payloads across IDs',
    () async {
      final dir = await Directory.systemTemp.createTemp('wayfinder-pending-');
      addTearDown(() => dir.delete(recursive: true));
      final store = await DriftStore.open(dir.path);
      addTearDown(store.close);
      final chunks = [
        for (final id in ['x', 'y'])
          Chunk(
            id: id,
            sourcePath: id,
            lineStart: 1,
            lineEnd: 1,
            type: 'text',
            content: id,
            metadata: {'key': id},
          ),
      ];
      final embeddings = [
        for (final chunk in chunks)
          Embedding(
            chunkId: chunk.id,
            source: 's',
            modelName: 'm',
            vector: chunk.id == 'x' ? [1.0, 0.0] : [0.0, 1.0, 0.0],
          ),
      ];
      await store.storeChunk(chunks.first.copyWith(id: 'old'));
      final pending = store.storeBatch(chunks: chunks, embeddings: embeddings);
      chunks.setAll(0, chunks.reversed.toList());
      embeddings.setAll(0, embeddings.reversed.toList());
      await pending;
      final removals = {'old'};
      final replacement = store.replaceChunks(
        chunks: const [],
        embeddings: const [],
        removeChunkIds: removals,
      );
      removals
        ..clear()
        ..add(chunks.first.id);
      await replacement;
      await store.close();
      final reopened = await DriftStore.open(dir.path);
      addTearDown(reopened.close);
      expect(await reopened.getChunk('old'), isNull);
      for (final id in ['x', 'y']) {
        final chunk = (await reopened.getChunk(id))!;
        final embedding = (await reopened.getEmbedding(id))!;
        expect((chunk.id, chunk.content, chunk.metadata['key']), (id, id, id));
        expect(embedding.chunkId, id);
        expect(embedding.vector, id == 'x' ? [1.0, 0.0] : [0.0, 1.0, 0.0]);
      }
    },
  );
}
