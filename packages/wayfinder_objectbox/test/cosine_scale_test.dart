@Tags(['native'])
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';
import 'package:wayfinder_objectbox/wayfinder_objectbox.dart';

void main() {
  group('ObjectBox cosine scores', () {
    for (final (scale, queryScale) in [
      (1.0, 1.0),
      (1e-30, 1e-30),
      (1e30, 1e30),
      (1.0, 1e-30),
      (1e30, 1.0),
    ]) {
      test(
        'all returned axes have the same cosine scores at $scale vs $queryScale',
        () async {
          final dir = await Directory.systemTemp.createTemp('wayfinder-axes-');
          addTearDown(() => dir.delete(recursive: true));
          final store = ObjectBoxStore.open(dir.path);
          addTearDown(store.close);
          List<double> axis(double x, double y) => [
            x,
            y,
            ...List.filled(382, 0.0),
          ];
          Embedding row(String id, List<double> vector) => Embedding(
            chunkId: id,
            source: 's',
            modelName: 'm',
            vector: vector,
          );
          await store.storeBatch(
            chunks: [
              for (final id in ['a', 'b', 'c'])
                Chunk(
                  id: id,
                  sourcePath: id,
                  lineStart: 1,
                  lineEnd: 1,
                  type: 'text',
                  content: id,
                ),
            ],
            embeddings: [
              row('a', axis(-scale, 0)),
              row('b', axis(0, scale)),
              row('c', axis(scale, 0)),
            ],
          );
          for (final limit in [1, 3, 4]) {
            final hits = await store.findSimilar(
              axis(queryScale, 0),
              's',
              'm',
              limit: limit,
            );
            expect(
              hits.map((hit) => (hit.chunk.id, hit.similarity)),
              [('c', 1.0), ('b', 0.0), ('a', -1.0)].take(limit),
              reason: 'limit=$limit',
            );
          }
        },
      );
    }
  }, skip: Platform.environment['WAYFINDER_REQUIRE_NATIVE'] != '1');
}
