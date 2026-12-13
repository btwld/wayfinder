import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder_drift/src/sqlite_generation_file.dart';
import 'package:wayfinder_drift/wayfinder_drift.dart';
import 'package:wayfinder_embeddings/knowledge_store.dart';

void main() {
  test('Windows file URIs preserve extended drive and UNC names', () {
    for (final entry in {
      r'C:\data\temp\..\folder #1\100%.sqlite':
          r'\\?\C:\data\folder #1\100%.sqlite',
      r'\\server\share\μελέτη\index.sqlite':
          r'\\?\UNC\server\share\μελέτη\index.sqlite',
      r'\\?\C:\alias\index.sqlite': r'\\?\C:\alias\index.sqlite',
    }.entries) {
      final path = windowsGenerationPath(entry.key);
      expect(path, entry.value);
      final uri = immutableGenerationUri(path, windows: true);
      final parts = uri.split('?');
      expect(parts, hasLength(2));
      expect(Uri.decodeComponent(parts.first.substring('file:'.length)), path);
      expect(parts.last, 'immutable=1');
    }
  });

  test(
    'writes and reopens a generation beyond the Windows path limit',
    () async {
      final root = await Directory.systemTemp.createTemp('vec-path-');
      addTearDown(() => root.delete(recursive: true));
      final staged = await Directory(
        p.join(root.path, 'a' * 112, 'b' * 112, 'record #2 % 東京'),
      ).create(recursive: true);
      const format = SqliteGenerationFormat();
      final file = File(p.join(staged.path, format.marker));
      expect(file.absolute.path.length, greaterThan(260));
      await format.write(
        staged,
        GenerationData('round trip', [
          Float32List.fromList([1, 0]),
        ], dimension: 2),
      );
      final before = await file.readAsBytes();
      final reader = await format.open(staged);
      try {
        final rows = await reader.nearest(Float32List.fromList([1, 0]), 1);
        expect(rows.single.ordinal, 0);
      } finally {
        await reader.close();
      }
      expect(await file.readAsBytes(), before);
      // On Windows, listing a long directory needs its extended name even
      // when dart:io can already read the file at its ordinary path.
      final directory = Platform.isWindows
          ? Directory(windowsGenerationPath(staged.absolute.path))
          : staged;
      expect(directory.listSync().map((entry) => p.basename(entry.path)), [
        format.marker,
      ]);
    },
  );
}
