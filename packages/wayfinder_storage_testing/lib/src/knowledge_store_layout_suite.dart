import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:okf/okf_io.dart' show okfBundleLockFileName;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder_embeddings/knowledge_store.dart';
import 'package:wayfinder_embeddings/testing.dart';

import 'generation_format_harness.dart';
import 'store_support.dart';

/// The index layout on disk, okf's lock file in a bundle, progress,
/// cancellation, and reclaiming indexes, with deterministic vectors only.
void runLayoutSuite(GenerationFormatHarness harness) {
  late Directory temp;
  late Directory data;
  late ProjectBundle bundle;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wayfinder-layout-test-');
    data = Directory(p.join(temp.path, 'data'));
    bundle = await copyStoreBundle(temp);
  });
  tearDown(() => temp.delete(recursive: true));

  WayfinderKnowledgeStore store([WayfinderEncoderProvider? encoder]) =>
      WayfinderKnowledgeStore(
        formats: [harness.format],
        dataDirectory: data,
        encoder: encoder ?? DeterministicEncoderProvider(),
      );

  Directory indexes() => Directory(p.join(data.path, 'indexes', 'bundles'));

  /// Every namespace directory under the data directory.
  List<Directory> namespaces() => [
    if (indexes().existsSync())
      for (final root in indexes().listSync().whereType<Directory>())
        ...root.listSync().whereType<Directory>(),
  ];

  /// A configuration key the way the store derives it from [configuration]
  /// and the deterministic encoder's [model].
  String keyFor(String model, Map<String, Object?> configuration) => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'configuration': jsonEncode(configuration),
            'model': '$model:okf-context-v2',
            'source': DeterministicTestEmbedder.source,
          }),
        ),
      )
      .toString();

  /// The configuration an ObjectBox-backed store (Wayfinder 0.3 before
  /// read-while-index) wrote, before the llama.cpp runtime was named.
  const objectBoxConfiguration = {
    'version': 4,
    'context': 'okf-context-v2',
    'chunkCharacters': 1000,
    'longInput': 'reject',
    'snapshot': 1,
    'store': '384-v1',
    'chunkIds': 'bundle-relative',
  };

  /// The configurations earlier stores wrote that differ from the current one
  /// in one respect each: the ObjectBox store, plain-file generations before
  /// the runtime was named, and an ObjectBox store that named it.
  final earlierConfigurations = <String, Map<String, Object?>>{
    'ObjectBox, version 4': objectBoxConfiguration,
    'plain files, version 4': {...objectBoxConfiguration, 'store': 'f32-v1'},
    'ObjectBox, version 5': {
      'version': 5,
      'runtime': wayfinderLlamaCppRuntime,
      for (final MapEntry(:key, :value) in objectBoxConfiguration.entries)
        if (key != 'version') key: value,
    },
  };

  List<String> generations(Directory namespace) => [
    for (final entry in namespace.listSync().whereType<Directory>())
      p.basename(entry.path),
  ]..sort();

  group('layout', () {
    test('an index lives under its bundle key and configuration key, with '
        'its writer lock, pointer and immutable generations in it', () async {
      final provider = DeterministicEncoderProvider();
      final result = await store(provider).index(bundle);
      final namespace = Directory(result.index);
      final bundleKey = p.basename(namespace.parent.path);
      final configurationKey = p.basename(namespace.path);
      expect(
        p.dirname(namespace.parent.path),
        indexes().resolveSymbolicLinksSync(),
      );
      expect(bundleKey, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(configurationKey, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(
        bundleKey,
        isNot(sha256.convert(utf8.encode(bundle.root)).toString()),
        reason: 'never the key of a 0.2 index directory',
      );
      for (final MapEntry(key: earlier, value: configuration)
          in earlierConfigurations.entries) {
        expect(
          configurationKey,
          isNot(keyFor(provider.model, configuration)),
          reason: 'never the key of an index an earlier store wrote: $earlier',
        );
      }
      expect(jsonDecode(await writerLock(result.index).readAsString()), {
        'root': bundle.root,
      });
      final generation = currentGeneration(result.index);
      expect(
        namespace.listSync().map((entry) => p.basename(entry.path)).toSet(),
        {'current', 'writer.lock', p.basename(generation.path)},
      );
      expect(
        generation.listSync().map((entry) => p.basename(entry.path)).toSet(),
        harness.files,
      );
      final record = jsonDecode(await harness.readRecord(generation)) as Map;
      final configuration = Map<String, Object?>.from(
        jsonDecode(record['configuration'] as String) as Map,
      );
      expect(configuration['store'], 'f32-v1');
      expect(configuration['version'], 5);
      expect(configuration['runtime'], wayfinderLlamaCppRuntime);
      expect(
        keyFor(provider.model, configuration),
        configurationKey,
        reason: 'the key hashes the recorded configuration with the encoder',
      );
      final chunks = ((record['snapshot'] as Map)['chunks'] as List).length;
      final vectors = record['vectors'] as Map;
      expect(vectors, {
        'file': 'vectors.f32',
        'format': 'f32-v1',
        'dimension': 384,
        'count': chunks,
        'sha256': isA<String>(),
        'inputs': hasLength(chunks),
      });
      if (harness.format is PlainFileGenerationFormat) {
        final bytes = await File(
          p.join(generation.path, 'vectors.f32'),
        ).readAsBytes();
        expect(sha256.convert(bytes).toString(), vectors['sha256']);
        expect(bytes.length, 16 + chunks * 384 * 4);
        expect(ascii.decode(bytes.sublist(0, 6)), 'WFVF32');
        expect(bytes.sublist(6, 8), [0, 1]);
        final header = ByteData.sublistView(bytes);
        expect(header.getUint32(8, Endian.little), 384);
        expect(header.getUint32(12, Endian.little), chunks);
      }
      expect(
        await store(provider).verify(bundle),
        isA<KnowledgeIndexCurrent>(),
      );

      final other = await store(
        DeterministicEncoderProvider(model: 'another-model'),
      ).index(bundle);
      expect(p.dirname(other.index), namespace.parent.path);
      expect(other.index, isNot(result.index));
      final before = await treeBytes(namespace);
      await store(
        DeterministicEncoderProvider(model: 'another-model'),
      ).index(bundle, force: true);
      expect(
        await treeBytes(namespace),
        before,
        reason: 'another configuration never touches this one',
      );
      expect(
        await store(provider).status(bundle),
        isA<KnowledgeIndexCurrent>(),
      );
    });

    test('a 0.2.0-layout index is never read, changed or deleted', () async {
      // Build a complete index, then lay it out the way 0.2.0 did:
      // indexes/<sha256(root)>/{command.lock,current,generation-*}.
      final built = await store().index(bundle);
      final generation = p.basename(currentGeneration(built.index).path);
      final legacy = Directory(
        p.join(
          temp.path,
          'legacy-data',
          'indexes',
          sha256.convert(utf8.encode(bundle.root)).toString(),
        ),
      );
      await Directory(p.join(legacy.path, generation)).create(recursive: true);
      for (final file in currentGeneration(
        built.index,
      ).listSync().whereType<File>()) {
        await file.copy(p.join(legacy.path, generation, p.basename(file.path)));
      }
      await File(p.join(legacy.path, 'current')).writeAsString(generation);
      await File(p.join(legacy.path, 'command.lock')).writeAsString('');
      final before = await treeBytes(legacy);
      final listing = legacy.listSync().map((e) => e.path).toSet();

      data = Directory(p.join(temp.path, 'legacy-data'));
      final upgraded = store();
      expect(await upgraded.status(bundle), isA<KnowledgeIndexMissing>());
      await expectLater(
        upgraded.searchBundle(bundle, 'password'),
        throwsA(
          isA<WayfinderException>().having(
            (e) => e.code,
            'code',
            'index-missing',
          ),
        ),
      );
      final rebuilt = await upgraded.index(bundle);
      expect(rebuilt.current, isFalse);
      expect(rebuilt.embeddedChunks, built.embeddedChunks);
      expect(p.isWithin(legacy.path, rebuilt.index), isFalse);
      expect(
        (await upgraded.searchBundle(bundle, 'password')).matches,
        isNotEmpty,
      );
      await upgraded.forget(bundle);
      await upgraded.prune(unusedFor: Duration.zero);
      await Directory(bundle.root).rename('${bundle.root}-moved');
      await upgraded.prune(unusedFor: Duration.zero);
      expect(await treeBytes(legacy), before);
      expect(legacy.listSync().map((e) => e.path).toSet(), listing);
    });

    test('indexes where a generation\'s path reaches 248 characters', () async {
      // Windows refuses to create a directory without the long-path prefix
      // once its path reaches 248 characters, as Directory.createTemp did.
      // The generation's path is set just past that limit, under 260, where
      // Windows still lists the directories above it.
      data = Directory(p.join(temp.path, 'probe'));
      final probe = currentGeneration((await store().index(bundle)).index);
      final below = probe.path.length - data.path.length;
      final padding = 252 - below - temp.path.length - 1;
      data = Directory(p.join(temp.path, 'd' * (padding < 1 ? 1 : padding)));
      final result = await store().index(bundle);
      final generation = currentGeneration(result.index);
      expect(generation.path.length, greaterThanOrEqualTo(248));
      expect(
        p.basename(generation.path),
        matches(RegExp(r'^generation-[0-9a-f]{8}$')),
      );
      expect(
        (await store().searchBundle(bundle, 'password')).matches,
        isNotEmpty,
      );
      final forced = await store().index(bundle, force: true);
      expect(currentGeneration(forced.index).path, isNot(generation.path));
      await store().forget(bundle);
      expect(await Directory(p.dirname(result.index)).exists(), isFalse);
    });
  });

  group('okf lock file', () {
    late Directory scripts;

    setUp(() async {
      scripts = await Directory(p.join(temp.path, 'scripts')).create();
      await File(p.join(scripts.path, 'hold.dart')).writeAsString('''
import 'dart:io';

Future<void> main(List<String> arguments) async {
  final file = await File(arguments.single).open();
  await file.lock(FileLock.shared);
  stdout.writeln('locked');
  await stdin.drain<void>();
  await file.close();
}
''');
      await File(p.join(scripts.path, 'probe.dart')).writeAsString('''
import 'dart:io';

Future<void> main(List<String> arguments) async {
  final file = await File(arguments.single).open(mode: FileMode.append);
  try {
    await file.lock(FileLock.exclusive);
    stdout.write('free');
  } on FileSystemException {
    stdout.write('held');
  } finally {
    await file.close();
  }
}
''');
    });

    Future<String> probe(File lock) async {
      final result = await Process.run(Platform.resolvedExecutable, [
        p.join(scripts.path, 'probe.dart'),
        lock.path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return result.stdout as String;
    }

    test('a bundle whose .okf.lock another process holds indexes and searches, '
        'and the lock stays held', () async {
      final lock = File(p.join(bundle.root, okfBundleLockFileName));
      await lock.writeAsString('');
      final nested = File(p.join(bundle.root, 'guides', okfBundleLockFileName));
      await nested.create(recursive: true);
      final holder = await Process.start(Platform.resolvedExecutable, [
        p.join(scripts.path, 'hold.dart'),
        lock.path,
      ]);
      try {
        final locked = holder.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
        expect(await locked, 'locked');
        expect(await probe(lock), 'held');

        final knowledge = store();
        final result = await knowledge.index(bundle);
        expect(result.current, isFalse);
        expect(result.embeddedChunks, greaterThan(0));
        expect(await knowledge.status(bundle), isA<KnowledgeIndexCurrent>());
        final found = await knowledge.searchBundle(bundle, 'password recovery');
        expect(found.matches.first.sourcePath, 'recovery.md');
        final project = await knowledge.search([bundle], 'password');
        expect(project.matches, isNotEmpty);
        // Neither lock file is an input: writing one changes nothing.
        await nested.writeAsString('touched');
        expect(await knowledge.status(bundle), isA<KnowledgeIndexCurrent>());
        expect((await knowledge.index(bundle)).current, isTrue);

        expect(await probe(lock), 'held', reason: 'the holder kept its lock');
      } finally {
        await holder.stdin.close();
        expect(await holder.exitCode, 0);
      }
      expect(await probe(lock), 'free');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('progress and cancellation', () {
    test('index reports each phase and the embedding count; a current index '
        'only scans', () async {
      final events = <IndexProgress>[];
      List<IndexPhase>? beforeEncoder;
      final opened = <TestEmbedder>[];
      final knowledge = store(
        TestEncoderProvider(
          opened,
          beforeOpen: () async =>
              beforeEncoder = [for (final event in events) event.phase],
        ),
      );
      final result = await knowledge.index(bundle, onProgress: events.add);
      final total = result.embeddedChunks;
      expect(total, greaterThan(0));
      expect(result.toJson(), {
        'bundle': bundle.root,
        'index': result.index,
        'embeddedChunks': opened.single.documents,
        'removedChunks': 0,
        'writtenChunks': total,
        'elapsedMs': result.elapsedMs,
        'current': false,
        'warnings': <Map<String, Object?>>[],
        'unindexedFiles': <String>[],
      });
      expect(beforeEncoder, [
        IndexPhase.scanning,
        IndexPhase.loading,
      ], reason: 'opening the encoder is part of loading');
      expect(events.map((e) => e.phase), [
        IndexPhase.scanning,
        IndexPhase.loading,
        IndexPhase.embedding,
        IndexPhase.embedding,
        IndexPhase.publishing,
      ]);
      expect(
        events
            .where((e) => e.phase == IndexPhase.embedding)
            .map((e) => (e.completed, e.total)),
        [(0, total), (total, total)],
      );
      events.clear();
      expect(
        (await knowledge.index(bundle, onProgress: events.add)).current,
        isTrue,
      );
      expect(events.map((e) => e.phase), [IndexPhase.scanning]);
    });

    test('embedding counts advance across batches and reset on force', () async {
      // Enough inputs for one full batch and a partial one.
      for (var i = 0; i < 33; i++) {
        await File(p.join(bundle.root, 'note-$i.md')).writeAsString(
          '---\ntitle: Note $i\ntype: reference\n---\n# Note $i\n\nDetails.\n',
        );
      }
      final opened = <TestEmbedder>[];
      final knowledge = store(TestEncoderProvider(opened));
      for (final force in [false, true]) {
        final events = <IndexProgress>[];
        final result = await knowledge.index(
          bundle,
          force: force,
          onProgress: (event) {
            if (event.phase == IndexPhase.embedding) {
              expect(event.completed, opened.last.documents);
            }
            events.add(event);
          },
        );
        final total = result.embeddedChunks;
        expect(total, greaterThanOrEqualTo(33));
        expect(total, opened.first.documents);
        expect(result.current, isFalse);
        final counts = events.where((e) => e.phase == IndexPhase.embedding);
        expect(counts.length, greaterThan(2));
        expect(events.map((e) => e.phase), [
          IndexPhase.scanning,
          IndexPhase.loading,
          ...List.filled(counts.length, IndexPhase.embedding),
          IndexPhase.publishing,
        ]);
        expect(counts.first.completed, 0);
        expect(counts.last.completed, total);
        var previous = -1;
        for (final event in counts) {
          expect(event.total, total);
          expect(event.completed, greaterThan(previous));
          previous = event.completed;
        }
      }
    });

    test('an empty bundle publishes after one zero-total count', () async {
      final empty = bundleAt(
        (await Directory(p.join(temp.path, 'empty')).create()).path,
      );
      final events = <IndexProgress>[];
      final result = await store().index(empty, onProgress: events.add);
      expect(events.map((e) => e.phase), [
        IndexPhase.scanning,
        IndexPhase.loading,
        IndexPhase.embedding,
        IndexPhase.publishing,
      ]);
      expect((events[2].completed, events[2].total), (0, 0));
      expect(result.current, isFalse);
      expect(result.embeddedChunks, 0);
      expect(result.writtenChunks, 0);
      expect(await store().verify(empty), isA<KnowledgeIndexCurrent>());
    });

    test(
      'a throwing progress callback fails the call and frees the writer',
      () async {
        final knowledge = store();
        final error = StateError('Progress failed');
        await expectLater(
          knowledge.index(
            bundle,
            onProgress: (event) {
              if (event.phase == IndexPhase.publishing) throw error;
            },
          ),
          throwsA(same(error)),
        );
        expect(await knowledge.status(bundle), isA<KnowledgeIndexMissing>());
        expect((await knowledge.index(bundle)).current, isFalse);
      },
    );

    test('a changed bundle can fail after the last embedding count', () async {
      final events = <IndexProgress>[];
      await expectLater(
        store().index(
          bundle,
          onProgress: (event) {
            events.add(event);
            if (event.phase == IndexPhase.embedding &&
                event.completed == event.total) {
              File(p.join(bundle.root, 'weather.md')).deleteSync();
            }
          },
        ),
        throwsA(
          isA<WayfinderException>().having(
            (e) => e.code,
            'code',
            'bundle-changed',
          ),
        ),
      );
      expect(events.last.phase, IndexPhase.embedding);
      expect(events.last.completed, greaterThan(0));
      expect(await store().status(bundle), isA<KnowledgeIndexMissing>());
    });

    test('cancelling an unchanged scan preserves the publication', () async {
      final opened = <TestEmbedder>[];
      final knowledge = store(TestEncoderProvider(opened));
      final first = await knowledge.index(bundle);
      final generation = currentGeneration(first.index);
      final saved = await treeBytes(generation);
      final cancel = WayfinderCancellationController();
      await expectLater(
        knowledge.index(
          bundle,
          cancel: cancel,
          onProgress: (event) {
            expect(event.phase, IndexPhase.scanning);
            cancel.cancel();
          },
        ),
        throwsA(
          isA<WayfinderException>().having((e) => e.code, 'code', 'cancelled'),
        ),
      );
      expect(currentGeneration(first.index).path, generation.path);
      expect(await treeBytes(generation), saved);
      expect((await knowledge.index(bundle)).current, isTrue);
      expect(opened, hasLength(1));
    });

    test('a cancelled first index writes no generation', () async {
      final opened = <TestEmbedder>[];
      final knowledge = store(TestEncoderProvider(opened));
      final cancel = WayfinderCancellationController();
      List<String>? staged;
      await expectLater(
        knowledge.index(
          bundle,
          cancel: cancel,
          onProgress: (event) {
            if (event.phase == IndexPhase.embedding) {
              staged = generations(namespaces().single);
              cancel.cancel();
            }
          },
        ),
        throwsA(
          isA<WayfinderException>().having((e) => e.code, 'code', 'cancelled'),
        ),
      );
      expect(
        staged,
        isEmpty,
        reason: 'embedding happens in memory; nothing is staged yet',
      );
      expect(generations(namespaces().single), isEmpty);
      expect(
        File(p.join(namespaces().single.path, 'current')).existsSync(),
        isFalse,
      );
      expect(opened.single.isDisposed, isTrue);
      expect(await knowledge.status(bundle), isA<KnowledgeIndexMissing>());
      expect(
        (await knowledge.index(bundle)).current,
        isFalse,
        reason: 'the lock was released',
      );
    });

    test('a cancelled refresh keeps the current generation and writes '
        'nothing', () async {
      final opened = <TestEmbedder>[];
      final knowledge = store(TestEncoderProvider(opened));
      final first = await knowledge.index(bundle);
      final namespace = Directory(first.index);
      final current = File(p.join(namespace.path, 'current'));
      final generation = await current.readAsString();
      final saved = await treeBytes(namespace);
      final recovery = File(p.join(bundle.root, 'recovery.md'));
      await recovery.writeAsString(
        '${await recovery.readAsString()}\nLinks expire after an hour.\n',
      );
      for (final phase in [
        IndexPhase.scanning,
        IndexPhase.loading,
        IndexPhase.embedding,
        IndexPhase.publishing,
      ]) {
        final cancel = WayfinderCancellationController();
        List<String>? seen;
        await expectLater(
          knowledge.index(
            bundle,
            cancel: cancel,
            onProgress: (event) {
              if (event.phase == phase && !cancel.isCancelled) {
                seen = generations(namespace);
                cancel.cancel();
              }
            },
          ),
          throwsA(
            isA<WayfinderException>().having(
              (e) => e.code,
              'code',
              'cancelled',
            ),
          ),
          reason: '$phase',
        );
        expect(seen, isNotNull, reason: '$phase');
        expect(generations(namespace), [generation], reason: '$phase');
        expect(await current.readAsString(), generation);
        expect(await treeBytes(namespace), saved, reason: '$phase');
        expect(opened.every((encoder) => encoder.isDisposed), isTrue);
      }
      expect(await knowledge.status(bundle), isA<KnowledgeIndexStale>());
      final cancelled = WayfinderCancellationController()..cancel();
      await expectLater(
        knowledge.index(bundle, cancel: cancelled),
        throwsA(
          isA<WayfinderException>().having((e) => e.code, 'code', 'cancelled'),
        ),
      );
      expect((await knowledge.index(bundle)).current, isFalse);
      expect(await knowledge.status(bundle), isA<KnowledgeIndexCurrent>());
    });
  });

  group('status', () {
    test('reports missing, current, stale paths and incompatible', () async {
      final knowledge = store();
      expect(await knowledge.status(bundle), isA<KnowledgeIndexMissing>());
      final result = await knowledge.index(bundle);
      expect(await knowledge.status(bundle), isA<KnowledgeIndexCurrent>());
      await File(p.join(bundle.root, 'weather.md')).delete();
      await File(p.join(bundle.root, 'recovery.md')).writeAsString(
        '${await File(p.join(bundle.root, 'recovery.md')).readAsString()}\n'
        'More.\n',
      );
      await File(
        p.join(bundle.root, 'notes', 'new.md'),
      ).create(recursive: true);
      await File(p.join(bundle.root, 'diagram.png')).writeAsString('png');
      expect(
        await knowledge.status(bundle),
        isA<KnowledgeIndexStale>().having(
          (status) => status.changedPaths,
          'changedPaths',
          ['diagram.png', 'notes/new.md', 'recovery.md', 'weather.md'],
        ),
      );
      await harness.rewriteRecord(currentGeneration(result.index), '{}');
      expect(
        await knowledge.status(bundle),
        isA<KnowledgeIndexIncompatible>().having(
          (status) => status.reason,
          'reason',
          'Saved index is incomplete or incompatible.',
        ),
      );
    });
  });

  group('forget and prune', () {
    test('forget deletes every configuration of a bundle, even a removed one, '
        'with their lock files and directories', () async {
      final other = await copyStoreBundle(temp, 'other');
      final first = await store().index(bundle);
      final second = await store(
        DeterministicEncoderProvider(model: 'another'),
      ).index(bundle);
      final kept = await store().index(other);
      final bundleDirectory = Directory(p.dirname(first.index));
      expect(bundleDirectory.listSync(), hasLength(2));
      await Directory(bundle.root).delete(recursive: true);
      await store().forget(bundle);
      expect(await bundleDirectory.exists(), isFalse);
      expect(await Directory(second.index).exists(), isFalse);
      expect(indexes().listSync().map((e) => p.basename(e.path)), [
        p.basename(p.dirname(kept.index)),
      ]);
      expect(currentGeneration(kept.index).existsSync(), isTrue);
      expect(await writerLock(kept.index).exists(), isTrue);
      expect(await store().status(other), isA<KnowledgeIndexCurrent>());
      await store().forget(bundle);
    });

    test('forget keeps the lock file of an index it could not delete entirely, '
        'for a later forget', () async {
      final result = await store().index(bundle);
      final stuck = await Directory(
        p.join(result.index, 'generation-stuck', 'inner'),
      ).create(recursive: true);
      await Process.run('chmod', ['a-w', stuck.parent.path]);
      try {
        await store().forget(bundle);
        expect(await writerLock(result.index).exists(), isTrue);
        expect(File(p.join(result.index, 'current')).existsSync(), isFalse);
        expect(await store().status(bundle), isA<KnowledgeIndexMissing>());
      } finally {
        await Process.run('chmod', ['u+w', stuck.parent.path]);
      }
      await store().forget(bundle);
      expect(await Directory(p.dirname(result.index)).exists(), isFalse);
    }, testOn: '!windows');

    test('forget that cannot remove one pointer deletes nothing', () async {
      final first = await store().index(bundle);
      final second = await store(
        DeterministicEncoderProvider(model: 'another'),
      ).index(bundle);
      final bundleDirectory = Directory(p.dirname(first.index));
      final before = await treeBytes(bundleDirectory, lockContents: false);
      // A directory that refuses the unlink stands in for a reader on
      // Windows who keeps `current` open past the retry. The other
      // configuration's pointer must be put back.
      await Process.run('chmod', ['a-w', second.index]);
      try {
        await expectLater(
          store().forget(bundle),
          throwsA(
            isA<WayfinderException>().having(
              (error) => error.code,
              'code',
              'index-busy',
            ),
          ),
        );
        expect(await treeBytes(bundleDirectory, lockContents: false), before);
        expect(await store().status(bundle), isA<KnowledgeIndexCurrent>());
        expect(
          await store(
            DeterministicEncoderProvider(model: 'another'),
          ).status(bundle),
          isA<KnowledgeIndexCurrent>(),
        );
      } finally {
        await Process.run('chmod', ['u+w', second.index]);
      }
    }, testOn: '!windows');

    test('forget leaves a bundle that is indexed again in a fresh '
        'directory', () async {
      final first = await store().index(bundle);
      await store().forget(bundle);
      expect(await Directory(first.index).exists(), isFalse);
      expect(await store().status(bundle), isA<KnowledgeIndexMissing>());
      final again = await store().index(bundle);
      expect(again.index, first.index);
      expect(again.embeddedChunks, greaterThan(0));
      expect(await store().status(bundle), isA<KnowledgeIndexCurrent>());
      expect(jsonDecode(await writerLock(again.index).readAsString()), {
        'root': bundle.root,
      });
    });

    test(
      'forget finds a removed bundle by a path through a symbolic link',
      () async {
        final real = await Directory(p.join(temp.path, 'real')).create();
        final link = Link(p.join(temp.path, 'linked'));
        await link.create(real.path);
        final resolved = await copyStoreBundle(real, 'worktree');
        final linked = ProjectBundle(
          resolved.name,
          resolved.path,
          p.join(link.path, 'worktree'),
        );
        final result = await store().index(linked);
        expect(result.bundle, resolved.root);
        await Directory(resolved.root).delete(recursive: true);
        await store().forget(linked);
        expect(await Directory(p.dirname(result.index)).exists(), isFalse);
      },
      testOn: '!windows',
    );

    test('forget is refused while an operation holds an index', () async {
      final result = await store().index(bundle);
      final entered = Completer<void>();
      final release = Completer<void>();
      final opened = <TestEmbedder>[];
      final holding = store(
        TestEncoderProvider(
          opened,
          model: DeterministicTestEmbedder.defaultModelName,
          beforeOpen: () async {
            entered.complete();
            await release.future;
          },
        ),
      ).index(bundle, force: true);
      // A failure below must not leave the index held, or the temporary
      // directory cannot be deleted on Windows.
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await holding.then((_) {}, onError: (_) {});
      });
      await entered.future;
      // The held writer.lock refuses reads on Windows, so it counts as
      // present without its bytes.
      final before = await treeBytes(
        Directory(p.dirname(result.index)),
        lockContents: false,
      );
      await expectLater(
        store().forget(bundle),
        throwsA(
          isA<WayfinderException>().having((e) => e.code, 'code', 'index-busy'),
        ),
      );
      expect(
        await treeBytes(
          Directory(p.dirname(result.index)),
          lockContents: false,
        ),
        before,
      );
      release.complete();
      await holding;
      await store().forget(bundle);
      expect(await Directory(p.dirname(result.index)).exists(), isFalse);
      expect(await store().status(bundle), isA<KnowledgeIndexMissing>());
    });

    group('forgetProjectRoot', () {
      late Directory project;
      late ProjectBundle first;
      late ProjectBundle nested;
      late ProjectBundle outside;
      late ProjectBundle sibling;
      late Map<ProjectBundle, List<String>> indexed;

      /// Indexes [bundles], the first with a second encoder as well.
      Future<Map<ProjectBundle, List<String>>> indexAll(
        List<ProjectBundle> bundles,
      ) async => {
        for (final (i, item) in bundles.indexed)
          item: [
            (await store().index(item)).index,
            if (i == 0)
              (await store(
                DeterministicEncoderProvider(model: 'another'),
              ).index(item)).index,
          ],
      };

      setUp(() async {
        project = await Directory(p.join(temp.path, 'project')).create();
        first = await copyStoreBundle(project);
        nested = await copyStoreBundle(
          await Directory(p.join(project.path, 'docs')).create(),
          'kb',
        );
        // Neither inside the project nor its root, though its path starts
        // with the project's.
        sibling = await copyStoreBundle(
          await Directory(p.join(temp.path, 'project-2')).create(),
        );
        outside = bundle;
        indexed = await indexAll([first, nested, sibling, outside]);
      });

      void expectKept(List<ProjectBundle> bundles) {
        for (final kept in bundles) {
          for (final index in indexed[kept]!) {
            expect(currentGeneration(index).existsSync(), isTrue);
            expect(writerLock(index).existsSync(), isTrue);
          }
        }
      }

      test('deletes every index of a removed project, with their lock files '
          'and directories, and keeps the rest', () async {
        final projectPath = project.path;
        await project.delete(recursive: true);
        expect(
          await store().forgetProjectRoot(projectPath),
          [first.root, nested.root]..sort(),
        );
        for (final removed in [first, nested]) {
          expect(
            await Directory(p.dirname(indexed[removed]!.first)).exists(),
            isFalse,
          );
        }
        expect(indexes().listSync().map((e) => p.basename(e.path)).toSet(), {
          for (final kept in [sibling, outside])
            p.basename(p.dirname(indexed[kept]!.single)),
        });
        expectKept([sibling, outside]);
        expect(await store().status(outside), isA<KnowledgeIndexCurrent>());
        expect(await store().status(sibling), isA<KnowledgeIndexCurrent>());
        expect(await store().forgetProjectRoot(projectPath), isEmpty);
      });

      test('deletes the indexes of a project that still exists', () async {
        expect(
          await store().forgetProjectRoot(project.path),
          [first.root, nested.root]..sort(),
        );
        expect(await store().status(first), isA<KnowledgeIndexMissing>());
        expect(await store().status(nested), isA<KnowledgeIndexMissing>());
        expectKept([sibling, outside]);
        // A bundle root is a project root of its own.
        expect(await store().forgetProjectRoot(sibling.root), [sibling.root]);
        expectKept([outside]);
      });

      test(
        'finds a removed project by a path through a symbolic link',
        () async {
          final link = Link(p.join(temp.path, 'linked'));
          await link.create(project.path);
          final linkedPath = link.path;
          await project.delete(recursive: true);
          expect(
            await store().forgetProjectRoot(linkedPath),
            isEmpty,
            reason: 'the link now names nothing, so its target is unknown',
          );
          await link.delete();
          final real = await Directory(p.join(temp.path, 'real')).create();
          await link.create(real.path);
          final linked = await copyStoreBundle(
            await Directory(p.join(linkedPath, 'worktree')).create(),
          );
          final result = await store().index(linked);
          expect(
            p.isWithin(real.resolveSymbolicLinksSync(), result.bundle),
            isTrue,
          );
          await Directory(
            p.join(real.path, 'worktree'),
          ).delete(recursive: true);
          expect(
            await store().forgetProjectRoot(p.join(linkedPath, 'worktree')),
            [result.bundle],
          );
          expect(await Directory(p.dirname(result.index)).exists(), isFalse);
          expectKept([sibling, outside]);
        },
        testOn: '!windows',
      );

      final busy = throwsA(
        isA<WayfinderException>().having((e) => e.code, 'code', 'index-busy'),
      );

      test('is refused, deleting nothing, while an operation holds one of '
          'the indexes', () async {
        final before = await treeBytes(indexes());
        final held = await WayfinderFileLock.tryExclusive(
          writerLock(indexed[nested]!.single),
        );
        try {
          await expectLater(store().forgetProjectRoot(project.path), busy);
        } finally {
          await held!.release();
        }
        // Read once released: Windows reads no held lock file.
        expect(await treeBytes(indexes()), before);
        expect(await store().forgetProjectRoot(project.path), hasLength(2));
      });

      test('is refused, deleting nothing, while an operation holds an index '
          'whose recorded root cannot be read', () async {
        // Another project's bundle, whose note is blank, as while its writer
        // replaces it; on Windows no held note can be read at all.
        final unread = indexed[sibling]!.single;
        await writerLock(unread).writeAsString('');
        final before = await treeBytes(indexes());
        final held = await WayfinderFileLock.tryExclusive(writerLock(unread));
        try {
          await expectLater(store().forgetProjectRoot(project.path), busy);
        } finally {
          await held!.release();
        }
        expect(await treeBytes(indexes()), before);
        expect(
          await store().forgetProjectRoot(project.path),
          [first.root, nested.root]..sort(),
          reason: 'released, an index that records no root is not found',
        );
        expect(currentGeneration(unread).existsSync(), isTrue);
      });

      test('refuses a blank root, which would name the working '
          'directory', () async {
        final before = await treeBytes(indexes());
        for (final blank in ['', '  ']) {
          await expectLater(
            store().forgetProjectRoot(blank),
            throwsArgumentError,
          );
        }
        expect(await treeBytes(indexes()), before);
      });

      test('leaves an index whose lock records no root, which prune keeps '
          'too and forget of its bundle deletes', () async {
        final unnoted = indexed[nested]!.single;
        await writerLock(unnoted).writeAsString('');
        final projectPath = project.path;
        await project.delete(recursive: true);
        expect(await store().forgetProjectRoot(projectPath), [first.root]);
        expect(currentGeneration(unnoted).existsSync(), isTrue);
        final pruned = await store().prune(unusedFor: Duration.zero);
        expect(
          pruned.removed,
          isEmpty,
          reason: "its root is unknown and its configuration is the store's",
        );
        expect(currentGeneration(unnoted).existsSync(), isTrue);
        await store().forget(nested);
        expect(await Directory(p.dirname(unnoted)).exists(), isFalse);
        expectKept([sibling, outside]);
      });
    });

    for (final denied in [false, true]) {
      test(
        'prune skips a ${denied ? 'denied' : 'missing'} parent but removes a missing child',
        () async {
          final parent = await Directory(p.join(temp.path, 'mount')).create();
          final retained = await copyStoreBundle(parent);
          final knowledge = store();
          final kept = await knowledge.index(retained);
          final other = await store(
            DeterministicEncoderProvider(model: 'old'),
          ).index(retained);
          final generation = currentGeneration(kept.index);
          final saved = await treeBytes(generation);
          final gone = await knowledge.index(bundle);
          await Directory(bundle.root).delete(recursive: true);
          if (denied) {
            expect(
              (await Process.run('chmod', ['000', parent.path])).exitCode,
              0,
            );
            addTearDown(() => Process.run('chmod', ['700', parent.path]));
            try {
              await parent.list().toList();
              markTestSkipped('This process can list a mode 000 directory.');
              return;
            } on PathAccessException {
              // The parent is inaccessible.
            }
          } else {
            await parent.rename('${parent.path}-away');
          }
          final result = await knowledge.prune(unusedFor: Duration.zero);
          expect(result.removed.single.directory, gone.index);
          expect(result.unavailableRoots, [retained.root]);
          expect(currentGeneration(other.index).existsSync(), isTrue);
          expect(currentGeneration(kept.index).path, generation.path);
          expect(await treeBytes(generation), saved);
          if (denied) {
            expect(
              (await Process.run('chmod', ['700', parent.path])).exitCode,
              0,
            );
          } else {
            await Directory('${parent.path}-away').rename(parent.path);
          }
          expect(
            await knowledge.status(retained),
            isA<KnowledgeIndexCurrent>(),
          );
        },
        testOn: denied ? '!windows' : null,
      );
    }

    test('prune deletes indexes of missing roots and unused other '
        'configurations, and keeps the rest', () async {
      final gone = await copyStoreBundle(temp, 'gone');
      final own = await store().index(bundle);
      final goneIndex = await store().index(gone);
      final recent = await store(
        DeterministicEncoderProvider(model: 'recent'),
      ).index(bundle);
      final unused = await store(
        DeterministicEncoderProvider(model: 'unused'),
      ).index(bundle);
      await writerLock(
        unused.index,
      ).setLastModified(DateTime.now().subtract(const Duration(days: 40)));
      await writerLock(
        own.index,
      ).setLastModified(DateTime.now().subtract(const Duration(days: 400)));
      await Directory(gone.root).delete(recursive: true);

      final result = await store().prune();
      expect(
        {
          for (final removed in result.removed)
            removed.directory: (removed.root, removed.reason),
        },
        {
          goneIndex.index: (gone.root, 'missing-root'),
          unused.index: (bundle.root, 'other-configuration'),
        },
      );
      expect(result.busy, isEmpty);
      expect(
        Directory(goneIndex.index).listSync().map((e) => p.basename(e.path)),
        ['writer.lock'],
        reason: 'a lock file goes only once unused for the period',
      );
      expect(await Directory(unused.index).exists(), isFalse);
      for (final kept in [own, recent]) {
        expect(currentGeneration(kept.index).existsSync(), isTrue);
        expect(await writerLock(kept.index).exists(), isTrue);
      }
      expect(await store().status(bundle), isA<KnowledgeIndexCurrent>());
      expect((await store().prune()).removed, isEmpty);
      expect(await writerLock(goneIndex.index).exists(), isTrue);

      await writerLock(
        goneIndex.index,
      ).setLastModified(DateTime.now().subtract(const Duration(days: 40)));
      final later = await store().prune();
      expect(later.removed, isEmpty, reason: 'no index was left to remove');
      expect(await Directory(p.dirname(goneIndex.index)).exists(), isFalse);
    });

    test(
      'prune keeps the lock file of an index it could not delete entirely',
      () async {
        final gone = await copyStoreBundle(temp, 'gone');
        final result = await store().index(gone);
        final stuck = await Directory(
          p.join(result.index, 'generation-stuck', 'inner'),
        ).create(recursive: true);
        await Directory(gone.root).delete(recursive: true);
        await Process.run('chmod', ['a-w', stuck.parent.path]);
        try {
          final pruned = await store().prune(unusedFor: Duration.zero);
          expect(pruned.removed.single.reason, 'missing-root');
          expect(await writerLock(result.index).exists(), isTrue);
        } finally {
          await Process.run('chmod', ['u+w', stuck.parent.path]);
        }
        await store().prune(unusedFor: Duration.zero);
        expect(await Directory(p.dirname(result.index)).exists(), isFalse);
      },
      testOn: '!windows',
    );

    test('prune leaves an index an operation holds for later', () async {
      final gone = await copyStoreBundle(temp, 'gone');
      final result = await store().index(gone);
      final held = await WayfinderFileLock.tryExclusive(
        writerLock(result.index),
      );
      try {
        await Directory(gone.root).delete(recursive: true);
        final pruned = await store().prune();
        expect(pruned.removed, isEmpty);
        expect(pruned.busy, [result.index]);
        expect(currentGeneration(result.index).existsSync(), isTrue);
      } finally {
        await held!.release();
      }
      expect((await store().prune()).removed.single.reason, 'missing-root');
    });

    test('prune removes the index of a deleted root that searches used, '
        'and leaves the others searchable', () async {
      final gone = await copyStoreBundle(temp, 'worktree');
      final knowledge = store();
      final removed = await knowledge.index(gone);
      await knowledge.index(bundle);
      expect(
        (await knowledge.searchBundle(gone, 'password')).matches,
        isNotEmpty,
      );
      await Directory(gone.root).delete(recursive: true);
      final result = await knowledge.prune(unusedFor: Duration.zero);
      expect(result.removed.single.directory, removed.index);
      expect(result.removed.single.reason, 'missing-root');
      expect(await Directory(p.dirname(removed.index)).exists(), isFalse);
      expect(
        (await knowledge.searchBundle(bundle, 'password')).matches,
        isNotEmpty,
      );
    });

    test('prune deletes the get locks of deleted project roots once unused, '
        'and reads a note only while its lock is free', () async {
      Future<File> getLock(String root, {bool note = true}) async {
        final lock = (await WayfinderFileLock.tryExclusive(
          File(
            p.join(
              data.path,
              'projects',
              '${sha256.convert(utf8.encode(root))}.get.lock',
            ),
          ),
        ))!;
        if (note) await lock.writeNote('${jsonEncode({'root': root})}\n');
        await lock.release();
        await lock.file.setLastModified(
          DateTime.now().subtract(const Duration(days: 40)),
        );
        return lock.file;
      }

      final project = await Directory(p.join(temp.path, 'project')).create();
      final kept = await getLock(project.resolveSymbolicLinksSync());
      final deleted = await getLock(p.join(temp.path, 'removed-project'));
      final held = await getLock(p.join(temp.path, 'held-project'));
      final unnoted = await getLock(p.join(temp.path, 'unnoted'), note: false);
      final recent = await getLock(p.join(temp.path, 'recent'));
      await recent.setLastModified(DateTime.now());
      final deletedPath = deleted.resolvedPath;
      final heldPath = held.resolvedPath;
      final holder = await WayfinderFileLock.tryExclusive(held);
      try {
        final result = await store().prune();
        expect(result.projectLocks, [deletedPath]);
        expect(await deleted.exists(), isFalse);
        for (final file in [kept, held, unnoted, recent]) {
          expect(await file.exists(), isTrue, reason: file.path);
        }
      } finally {
        await holder!.release();
      }
      expect((await store().prune()).projectLocks, [heldPath]);
    });

    test('prune deletes model downloads abandoned for a day', () async {
      final models = await Directory(
        p.join(data.path, 'models', 'some-model'),
      ).create(recursive: true);
      final abandoned = File(
        p.join(models.path, '.embedding.gguf.0123456789abcdef.part'),
      );
      final active = File(
        p.join(models.path, '.embedding.gguf.fedcba9876543210.part'),
      );
      final model = File(p.join(models.path, 'embedding.gguf'));
      for (final file in [abandoned, active, model]) {
        await file.writeAsString('bytes');
      }
      for (final file in [abandoned, model]) {
        await file.setLastModified(
          DateTime.now().subtract(const Duration(days: 2)),
        );
      }
      final path = abandoned.resolvedPath;
      final result = await store().prune();
      expect(result.downloads, [path]);
      expect(await abandoned.exists(), isFalse);
      expect(await active.exists(), isTrue);
      expect(await model.exists(), isTrue);
    });
  });

  group('store contract', () {
    test(
      'the default deterministic encoder indexes and finds by shared words',
      () async {
        final provider = DeterministicEncoderProvider();
        final knowledge = store(provider);
        await knowledge.index(bundle);
        for (final (query, path) in [
          ('reset my password', 'recovery.md'),
          ('rain this weekend', 'weather.md'),
        ]) {
          final result = await knowledge.search([bundle], query, limit: 1);
          expect(result.matches.single.sourcePath, path, reason: query);
          expect(result.matches.single.bundle, bundle);
          expect(result.matches.single.conceptId, p.withoutExtension(path));
          expect(result.matches.single.type, 'reference');
        }
        expect(
          provider.opened.every((embedder) => embedder.isDisposed),
          isTrue,
        );
      },
    );

    test('chunk IDs do not depend on where a bundle lives', () async {
      final copy = await copyStoreBundle(temp, 'elsewhere');
      final knowledge = store();
      await knowledge.index(bundle);
      await knowledge.index(copy);
      Future<List<String>> ids(ProjectBundle target) async => [
        for (final hit in (await knowledge.searchBundle(
          target,
          'weather',
        )).context)
          hit.chunk.id,
      ];
      expect(await ids(copy), await ids(bundle));
      expect(await ids(bundle), isNotEmpty);
    });

    test('a closed store refuses every operation', () async {
      final knowledge = store();
      await knowledge.dispose();
      for (final operation in <Future<Object?> Function()>[
        () => knowledge.status(bundle),
        () => knowledge.index(bundle),
        () => knowledge.search([bundle], 'password'),
        () => knowledge.searchBundle(bundle, 'password'),
        () => knowledge.forget(bundle),
        () => knowledge.prune(),
      ]) {
        await expectLater(
          operation(),
          throwsA(
            isA<WayfinderException>().having((e) => e.code, 'code', 'closed'),
          ),
        );
      }
    });

    test('search rejects a limit outside 1 to 100', () async {
      final knowledge = store();
      for (final limit in [0, 101]) {
        await expectLater(
          knowledge.search([bundle], 'password', limit: limit),
          throwsArgumentError,
        );
      }
    });
  });

  group('tool inputs', () {
    test('knowledgeMetadataFilterInput parses and converts filters', () {
      final parsed = knowledgeMetadataFilterInput.safeParse({
        'tags': ['accounts'],
        'require_tags': ['mobile', 'flutter'],
        'types': ['Guide'],
        'statuses': ['draft'],
        'path_prefixes': ['guides'],
        'title_contains': 'reset',
        'description_contains': 'access',
      });
      final filter = knowledgeMetadataFilterFromInput(
        Map<String, Object?>.from(parsed.getOrThrow()!),
      );
      expect(filter.tags, {'accounts'});
      expect(filter.requiredTags, {'mobile', 'flutter'});
      expect(filter.types, {'Guide'});
      expect(filter.statuses, {'draft'});
      expect(filter.pathPrefixes, {'guides'});
      expect(filter.titleContains, 'reset');
      expect(filter.descriptionContains, 'access');
      final empty = knowledgeMetadataFilterFromInput(
        Map<String, Object?>.from(
          knowledgeMetadataFilterInput.safeParse({}).getOrThrow()!,
        ),
      );
      expect(empty.tags, isEmpty);
      expect(empty.titleContains, isNull);
      for (final invalid in [
        {
          'tags': [' '],
        },
        {
          'types': ['Guide', 'Guide'],
        },
        {'title_contains': ''},
        {'statuses': 'draft'},
        {'unknown': true},
      ]) {
        expect(
          knowledgeMetadataFilterInput.safeParse(invalid).isOk,
          isFalse,
          reason: '$invalid',
        );
      }
    });

    test('wayfinderSearchInput requires a query and bounds the limit', () {
      expect(
        wayfinderSearchInput.safeParse({'query': 'password'}).getOrThrow(),
        {'query': 'password', 'limit': 5},
      );
      for (final invalid in [
        <String, Object?>{},
        {'query': ' \u0085'},
        {'query': 'x', 'limit': 0},
        {'query': 'x', 'limit': 101},
      ]) {
        expect(wayfinderSearchInput.safeParse(invalid).isOk, isFalse);
      }
    });
  });
}

extension on File {
  /// The path with symbolic links resolved, as the store reports it.
  String get resolvedPath => resolveSymbolicLinksSync();
}
