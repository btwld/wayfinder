import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder_embeddings/knowledge_store.dart';
import 'package:wayfinder_storage_testing/wayfinder_storage_testing.dart';

void main() {
  test(
    'reads the pinned plain generation and returns its recorded search',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'wayfinder-plain-fixture-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final bundle = await copyStoreBundle(temp);
      final store = WayfinderKnowledgeStore(
        dataDirectory: Directory(p.join(temp.path, 'data')),
        encoder: TestEncoderProvider([]),
      );
      addTearDown(store.dispose);
      final indexed = await store.index(bundle);
      final expected = await installPlainGenerationFixture(
        currentGeneration(indexed.index),
        bundle.root,
      );
      expect(await store.verify(bundle), isA<KnowledgeIndexCurrent>());
      final actual = await store.searchBundle(bundle, 'password recovery');
      expect(actual.toJson()..remove('elapsedMs'), expected);

      // The published record already names its source. A metadata-only
      // refresh imports its hashes without re-embedding or rewriting it.
      final old = currentGeneration(indexed.index);
      final before = await treeBytes(old);
      final file = File(p.join(bundle.root, 'recovery.md'));
      await file.writeAsString(
        (await file.readAsString()).replaceFirst(
          'status: stable',
          'status: draft',
        ),
      );
      final refresh = await store.index(bundle);
      expect(refresh.current, isFalse);
      expect(refresh.embeddedChunks, 0);
      expect(currentGeneration(indexed.index).path, isNot(old.path));
      expect(await treeBytes(old), before);
      expect(await store.verify(bundle), isA<KnowledgeIndexCurrent>());
    },
  );

  for (final (filter, step, expectedReads) in [
    ('broad', 4, 1),
    ('sparse', 20, 5),
  ]) {
    test(
      'plain-file nearest uses $expectedReads reads for a $filter filter',
      () async {
        final folder = await Directory.systemTemp.createTemp(
          'wayfinder-reads-',
        );
        addTearDown(() => folder.delete(recursive: true));
        const format = PlainFileGenerationFormat();
        final vectors = [
          for (var ordinal = 0; ordinal < 100; ordinal++)
            Float32List.fromList([1, ordinal.toDouble()]),
        ];
        await format.write(folder, GenerationData('{}', vectors, dimension: 2));
        final query = Float32List.fromList([1, 12]);
        final allowed = {
          for (var ordinal = 0; ordinal < vectors.length; ordinal += step)
            ordinal,
        };
        final reads = _CountingReads(
          p.join(folder.path, IndexGeneration.vectorsFile),
        );
        await IOOverrides.runWithIOOverrides(() async {
          final reader = await format.open(folder);
          try {
            final headerReads = reads.count;
            final found = await reader.nearest(query, 5, allowed: allowed);
            expect(reads.count - headerReads, expectedReads);
            expect(
              found.map((row) => row.ordinal),
              exactNearestRows(
                vectors,
                query,
                5,
                allowed: allowed,
              ).map((row) => row.ordinal),
            );
          } finally {
            await reader.close();
          }
        }, reads);
      },
    );
  }
}

final class _CountingReads extends IOOverrides {
  _CountingReads(this.path);

  final String path;
  int count = 0;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == this.path ? _CountingFile(file, this) : file;
  }
}

final class _CountingFile implements File {
  _CountingFile(this.file, this.reads);

  final File file;
  final _CountingReads reads;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _CountingHandle(await file.open(mode: mode), reads);

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingHandle implements RandomAccessFile {
  _CountingHandle(this.handle, this.reads);

  final RandomAccessFile handle;
  final _CountingReads reads;

  @override
  Future<Uint8List> read(int count) {
    reads.count++;
    return handle.read(count);
  }

  @override
  Future<int> length() => handle.length();

  @override
  Future<RandomAccessFile> setPosition(int position) =>
      handle.setPosition(position);

  @override
  Future<void> close() => handle.close();

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
